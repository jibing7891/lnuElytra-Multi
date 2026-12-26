# 第三方组件说明

本文件用于记录仓库中直接随源码或构建流程分发的第三方组件。完整依赖清单仍以 `pubspec.lock`、`rust/Cargo.lock` 和各包管理器生成的声明为准。

## rustls-platform-verifier

- 来源：[rustls/rustls-platform-verifier](https://github.com/rustls/rustls-platform-verifier)
- 版本：Rust crate `0.7.0`，Android 内部组件 `0.1.1`
- 许可证：MIT OR Apache-2.0
- 仓库内的 Android AAR：`android/app/libs/rustls-platform-verifier-0.1.1.aar`

该组件的许可证文本可从上游仓库和 crates.io 获取。构建时使用的 Rust crate 缓存包含 `LICENSE-MIT` 和 `LICENSE-APACHE`。本项目不修改该组件。

## Flutter Rust Bridge / Cargokit

仓库内 `rust_builder/cargokit` 的文件来自 Flutter Rust Bridge 的 Cargokit 集成，目录中保留了其许可证文件。使用或再分发时请同时遵守该目录中的声明及对应上游项目的许可证。

## Flutter 和 Dart 依赖

Flutter SDK、Dart SDK 以及 `pubspec.yaml` 中列出的 Dart/Flutter 包由各自项目发布，使用时应遵守其许可证。构建产物中的 `NOTICES.Z` 由 Flutter 构建流程生成。

对应的许可证副本位于 `third_party/rustls-platform-verifier/`。
