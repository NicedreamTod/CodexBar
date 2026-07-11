import AppKit
import SwiftUI

private let codexBinary = "/Applications/ChatGPT.app/Contents/Resources/codex"

final class AppServerConnection: @unchecked Sendable {
    private let queue = DispatchQueue(label: "CodexBar.AppServer")
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var nextID = 10
    private var callbacks: [Int: (Result<[String: Any], Error>) -> Void] = [:]

    enum ConnectionError: LocalizedError {
        case unavailable, invalidResponse, server(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: "无法连接 Codex"
            case .invalidResponse: "额度数据格式异常"
            case .server(let message): message
            }
        }
    }

    func start() {
        queue.async { [weak self] in self?.startLocked() }
    }

    private func startLocked() {
        guard process == nil, FileManager.default.isExecutableFile(atPath: codexBinary) else { return }
        let task = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        task.executableURL = URL(fileURLWithPath: codexBinary)
        task.arguments = ["app-server"]
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if !data.isEmpty { self?.queue.async { self?.consume(data) } }
        }
        task.terminationHandler = { [weak self] _ in
            self?.queue.async { self?.failAll(ConnectionError.unavailable) }
        }
        do {
            try task.run()
            process = task
            input = stdin.fileHandleForWriting
            writeLocked([
                "method": "initialize", "id": 1,
                "params": [
                    "clientInfo": ["name": "codex_bar", "title": "Codex Bar", "version": "0.2.0"]
                ]
            ])
            writeLocked(["method": "initialized", "params": [:]])
        } catch {
            process = nil
            input = nil
        }
    }

    func request(_ method: String, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.startLocked()
            guard self.process?.isRunning == true else {
                DispatchQueue.main.async { completion(.failure(ConnectionError.unavailable)) }
                return
            }
            self.nextID += 1
            let id = self.nextID
            self.callbacks[id] = { result in DispatchQueue.main.async { completion(result) } }
            self.writeLocked(["method": method, "id": id])
        }
    }

    private func writeLocked(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        try? input?.write(contentsOf: Data(line.utf8))
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[..<newline]
            buffer.removeSubrange(...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = object["id"] as? Int,
                  let callback = callbacks.removeValue(forKey: id) else { continue }
            if let result = object["result"] as? [String: Any] {
                callback(.success(result))
            } else if let error = object["error"] as? [String: Any] {
                callback(.failure(ConnectionError.server(error["message"] as? String ?? "读取额度失败")))
            } else {
                callback(.failure(ConnectionError.invalidResponse))
            }
        }
    }

    private func failAll(_ error: Error) {
        let pending = callbacks.values
        callbacks.removeAll()
        process = nil
        input = nil
        for callback in pending { callback(.failure(error)) }
    }
}

struct LimitWindow {
    var used = 0.0
    var duration = 0
    var reset = Date()
    var remaining: Int { max(0, min(100, Int((100 - used).rounded()))) }
}

@MainActor
final class CodexStore: ObservableObject {
    @Published var fiveHour = LimitWindow()
    @Published var weekly = LimitWindow()
    @Published var isLoading = true
    @Published var errorMessage: String?
    @Published var lastUpdated: Date?

    let server = AppServerConnection()
    private var timer: Timer?

    init() {
        server.start()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        server.request("account/rateLimits/read") { [weak self] result in
            guard let self else { return }
            self.isLoading = false
            switch result {
            case .success(let payload):
                guard let rate = payload["rateLimits"] as? [String: Any] else {
                    self.errorMessage = "未返回额度数据"
                    return
                }
                self.fiveHour = self.parseWindow(rate["primary"] as? [String: Any])
                self.weekly = self.parseWindow(rate["secondary"] as? [String: Any])
                self.errorMessage = nil
                self.lastUpdated = Date()
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func parseWindow(_ value: [String: Any]?) -> LimitWindow {
        guard let value else { return LimitWindow() }
        return LimitWindow(
            used: value["usedPercent"] as? Double ?? Double(value["usedPercent"] as? Int ?? 0),
            duration: value["windowDurationMins"] as? Int ?? 0,
            reset: Date(timeIntervalSince1970: value["resetsAt"] as? Double ?? Double(value["resetsAt"] as? Int ?? 0))
        )
    }
}

struct QuotaRow: View {
    let title: String
    let window: LimitWindow
    let weekly: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("\(window.remaining)%")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                Spacer().frame(width: 16)
                Text(resetText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(window.remaining), total: 100)
                .tint(color)
        }
    }

    private var color: Color {
        window.remaining < 20 ? .red : window.remaining < 50 ? .orange : .green
    }

    private var resetText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = weekly ? "M月d日 HH:mm" : "HH:mm '重置'"
        return formatter.string(from: window.reset)
    }
}

struct PopoverView: View {
    @ObservedObject var store: CodexStore
    let quit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.bottom, 16)
            QuotaRow(title: "5 小时剩余", window: store.fiveHour, weekly: false)
            Divider().padding(.vertical, 15)
            QuotaRow(title: "本周剩余", window: store.weekly, weekly: true)

            if let error = store.errorMessage {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .padding(.top, 12)
            }
        }
        .padding(16)
        .frame(width: 324)
        .background(.ultraThinMaterial)
    }

    private var header: some View {
        HStack {
            Text("Codex 额度").font(.system(size: 17, weight: .bold))
            Spacer()
            Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary)
            Menu {
                Button("立即更新") { store.refresh() }
                Divider()
                Button("退出 Codex Bar") { quit() }
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private var statusText: String {
        if store.isLoading { return "读取中" }
        if store.errorMessage != nil { return "更新失败" }
        return "刚刚更新"
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let store = CodexStore()
    private var cancellable: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "gauge.with.dots.needle.67percent",
                accessibilityDescription: "Codex 额度"
            )
            button.imagePosition = .imageLeading
            button.title = " --%"
            button.target = self
            button.action = #selector(togglePopover)
        }

        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 324, height: 220)
        popover.contentViewController = NSHostingController(
            rootView: PopoverView(store: store) { NSApp.terminate(nil) }
        )

        cancellable = store.$fiveHour.sink { [weak self] window in
            self?.statusItem?.button?.title = " \(window.remaining)%"
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            store.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@main
struct CodexBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene { Settings { EmptyView() } }
}
