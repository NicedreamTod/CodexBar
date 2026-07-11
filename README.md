# Codex Bar

一个轻量的原生 macOS 菜单栏工具，用于快速查看 Codex 的 ChatGPT 套餐额度。

## 功能

- 菜单栏直接显示 5 小时剩余额度百分比
- 查看 5 小时额度、进度条及重置时间
- 查看每周额度、进度条及重置时间
- 每分钟自动更新，也可手动刷新
- 根据剩余额度显示绿色、黄色或红色状态
- 仅读取账户额度，不读取或修改 Codex 会话

## 环境要求

- macOS 14 或更高版本
- 已安装并登录 ChatGPT/Codex Mac 桌面 App
- Swift 6 或更高版本

## 构建

```bash
swift build -c release
```

生成的可执行文件位于：

```text
.build/release/CodexBar
```

若需要组装成 `.app`，创建以下目录结构，并将构建产物和 `Resources/Info.plist` 放入对应位置：

```text
Codex Bar.app/
└── Contents/
    ├── Info.plist
    └── MacOS/
        └── CodexBar
```

本地测试时可使用临时签名：

```bash
codesign --force --deep --sign - "Codex Bar.app"
```

## 数据来源

应用通过 Codex 自带的本地 App Server 调用只读接口：

```text
account/rateLimits/read
```

不会读取提示词、对话内容或任务文件，也不会修改模型和会话设置。

## 项目结构

```text
Package.swift
Resources/Info.plist
Sources/CodexBar/main.swift
```

## 说明

该项目是个人工具，不是 OpenAI 官方产品。Codex 接口或桌面 App 更新后，可能需要同步适配。

