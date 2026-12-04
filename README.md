<div align="center">

<img src="assets/icons/app_icon.png" width="144" alt="小培同学 PeiPal" />

# 小培同学 PeiPal

**开源、免费的全平台聊天式结构化文书工作台**

<a href="https://github.com/xinggue/PeiPal_App/releases"><img src="https://img.shields.io/github/v/release/xinggue/PeiPal_App?include_prereleases&color=76bad9" alt="release"></a>
<a href="https://github.com/xinggue/PeiPal_App/stargazers"><img src="https://img.shields.io/github/stars/xinggue/PeiPal_App?color=76bad9" alt="stars"></a>
<a href="https://github.com/xinggue/PeiPal_App/network/members"><img src="https://img.shields.io/github/forks/xinggue/PeiPal_App?color=76bad9" alt="forks"></a>
<a href="./LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue.svg" alt="license"></a>
<img src="https://img.shields.io/badge/Flutter-3.44+-02569B?logo=flutter&logoColor=white" alt="flutter">
<img src="https://img.shields.io/badge/Dart-3.12+-0175C2?logo=dart&logoColor=white" alt="dart">

<br>

[官网](https://peipal.xinggue.com) ｜
[在线文档](https://peipaldocs.xinggue.com) ｜
[下载（GitHub）](https://github.com/xinggue/PeiPal_App/releases) ｜
[下载（Gitee）](https://gitee.com/xinggue/peipal_app/releases) ｜
[自行构建](#自行构建) ｜
[问题反馈](https://github.com/xinggue/PeiPal_App/issues)

</div>

---

小培同学（PeiPal）基于 Flutter 构建，支持 **Android、iOS、macOS、Windows**。以聊天流的方式采集文字、语音与多页照片，识别整理后，按自定义文书结构与写作模板分阶段生成结构化文书，并支持审阅修订、多包二维码或配套蓝牙模拟键盘录入电脑。

目前最适合的使用场景是医疗临床文书，应用内置开箱即用的病历结构与写作模板；同时核心能力与行业解耦，文书结构、字段、生成流程、写作模板与标准词条库均可自由定制，各类结构化文书与表单录入场景都能胜任。

## 核心功能

- **聊天式多模态采集**：在会话流中直接发送文字、语音与照片；支持多页文档整理（拖拽排序、合并与拆页）、本地离线 OCR（PaddleOCR）与视觉识别、语音转写。
- **可控的分阶段生成**：三步生成向导与常用预设；支持自定义字段类型、条件分支、生成流程图、写作指引与参考示例，支持按次调整推理强度与单字段重生成。
- **可插拔标准词条库**：内置 ICD-10 诊断库（支持拼音与模糊检索），可创建和管理自定义词条库与标签，并在内容模板中直接引用。
- **审阅、校验与留痕**：字段内联编辑、结构化自动校验、每次生成保留完整阶段日志与耗时记录。
- **免装软件的电脑录入**：
  - 配合 [PeiPal Keyboard](https://github.com/xinggue/PeiPal_Keyboard) 模拟 USB 键盘/鼠标向电脑输入，目标电脑无需安装软件、无需联网，也不出现 U 盘设备；支持绕过输入法、自动校正 NumLock/CapsLock、连接自动同步时序与逐条完成回执。
  - 无蓝牙硬件时，可生成单张或多包二维码，配合普通 2D 扫码枪录入。
- **自带密钥与数据自主**：BYOK 模式接入你自己的模型服务（兼容 OpenAI 接口），API Key 与记录保存在本地；支持模板、词条库与全量数据备份导入导出。

## 下载与使用文档

| 渠道 | 地址 |
|---|---|
| 安装包（国内推荐） | [Gitee 发行版](https://gitee.com/xinggue/peipal_app/releases) |
| 安装包（国际） | [GitHub Releases](https://github.com/xinggue/PeiPal_App/releases) |
| 使用手册与进阶教程 | [peipaldocs.xinggue.com](https://peipaldocs.xinggue.com/docs) |
| 隐私政策 | [privacy.md](./privacy.md) |

安装配置、API Key 填写、文书结构与内容模板定制、蓝牙键盘调参等内容已全部整理在 [在线文档](https://peipaldocs.xinggue.com/docs)。

## 相关项目

| 项目 | 说明 | 链接 |
|---|---|---|
| 官网 | 项目介绍与全平台下载入口 | [peipal.xinggue.com](https://peipal.xinggue.com) |
| 在线文档 | 使用指南、模板教程、硬件烧录与协议参考 | [peipaldocs.xinggue.com](https://peipaldocs.xinggue.com) |
| PeiPal Keyboard | ESP32-S3 / ESP32-C3 蓝牙模拟键盘与鼠标固件 | [GitHub](https://github.com/xinggue/PeiPal_Keyboard) / [Gitee](https://gitee.com/xinggue/PeiPal_Keyboard) |

## 自行构建

### 环境要求

- Flutter `3.44+`（Dart `3.12.2+`）
- 对应平台工具链：
  - **Android**：Android SDK（`minSdk 24`）与 JDK 17
  - **iOS / macOS**：Xcode
  - **Windows**：Visual Studio（含「使用 C++ 的桌面开发」工作负载）

### 构建步骤

```bash
git clone https://github.com/xinggue/PeiPal_App.git
cd PeiPal_App

flutter pub get
flutter analyze        # 静态检查
flutter test           # 单元测试

flutter run -d <设备>  # 运行（用 flutter devices 查看可用设备）

flutter build apk --release      # Android（产物在 build/app/outputs/flutter-apk/）
flutter build ios --release      # iOS
flutter build macos --release    # macOS
flutter build windows --release  # Windows
```

> **Android 签名说明**：在 `android/key.properties` 中配置 `storePassword`、`keyPassword`、`keyAlias`、`storeFile` 后，`release` 构建会自动使用正式密钥签名；未配置时自动回退为调试签名。`debug` 构建默认带有 `.debug` 包名后缀，可与正式版在同一台设备共存。

### 目录结构

```text
lib/
├── core/          路由、主题与通用常量
├── data/          本地数据库、仓库与服务（蓝牙、OCR、ASR、生成、二维码、备份）
├── domain/        领域模型、校验器与多阶段生成编排逻辑
├── presentation/  页面与通用组件
└── providers/     Riverpod 状态管理
assets/data/       内置 ICD-10 诊断知识库
```

## 开源协议

本项目基于 [Apache License 2.0](./LICENSE) 开源。

## Star History

<div align="center">

[![Star History Chart](https://api.star-history.com/svg?repos=xinggue/PeiPal_App&type=Date)](https://star-history.com/#xinggue/PeiPal_App&Date)

</div>
