# lnuElytra 多账号版

这是一个基于 [`mcitem/lnu_elytra`](https://github.com/mcitem/lnu_elytra) 和
[`mcitem/lnuElytra`](https://github.com/mcitem/lnuElytra) 的非官方衍生版本，面向岭南师范学院正方教务系统的 Flutter 客户端。

本版本于 2026 年 12 月 24 日至 25 日进行二次开发，增加了多账号隔离、独立任务、预约启动、备选课程和本地加密状态保存等功能。它与原作者、岭南师范学院及教务系统官方没有隶属或授权关系。

## 功能

- 管理多个账号，并为每个账号保留独立的登录状态、课程计划、日志和自动任务
- 支持手动选课、自动选课、备选课程和预约启动
- Windows 使用当前用户的 DPAPI 保护本地状态，Android 使用系统密钥库保护本地状态
- 提供 Flutter 客户端和随附的 Rust 核心源码

详细的使用说明和 Windows 构建说明见 [`MULTI_ACCOUNT.md`](MULTI_ACCOUNT.md)。

## 构建

构建环境和命令以 [`MULTI_ACCOUNT.md`](MULTI_ACCOUNT.md) 为准。Windows 构建脚本位于 [`tool/build-multi.ps1`](tool/build-multi.ps1)。源码仓库不包含账号、密码、Cookie、签名密钥或构建机上的本地状态文件。

## 许可和责任

本项目及其修改后的 Rust 核心按 GNU Affero General Public License v3.0（AGPL-3.0）发布，详见 [`LICENSE`](LICENSE)。上游版权和许可证声明继续有效。随附的第三方组件仍受各自许可证约束，见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

请只操作自己有权使用的账号，并遵守学校的选课安排、教务系统使用规则和适用法律。自动任务的结果以教务系统最终记录为准。项目按现状提供，不保证可用性、成功率或不会受到教务系统变更影响。

# lnuElytra

[![Crates.io Version](https://img.shields.io/crates/v/lnu-elytra)](https://crates.io/crates/lnu-elytra)
[![PyPI - Version](https://img.shields.io/pypi/v/lnu_elytra)](https://pypi.org/project/lnu_elytra/)

[lnuElytra](https://github.com/mcitem/lnuElytra) 是适用于[岭南师范学院正方教务系统](http://jw.lingnan.edu.cn)的抢选课工具。

[使用文档](https://lnu-elytra.mcitem.net)

[GUI](https://github.com/mcitem/lnu_elytra)

## 许可证

`AGPL-3.0`
