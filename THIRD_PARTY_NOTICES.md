# 开放源代码许可

应用内「我的 → 关于 → 开放源代码许可」提供离线原文，包括主体许可与接口调用豁免、SDK 许可、第三方声明及目标平台的 Rust 依赖许可。

- [QSStore](https://github.com/thx853068675-dev/QSStore) 为本项目的上游，基于提交 `2c3f8b2` 改造。感谢 tonghongxiang 和 QuietStart contributors，原 MIT 许可见 [LICENSE.QSStore](LICENSE.QSStore)。
- [Muka Rust HDC](https://github.com/Attect/muka_rust_hdc) 提供设备连接基础，感谢 Attect 和 Qingqi contributors。见 [上游 MIT 许可](native/hdc_transport/LICENSE.upstream)。本项目只提供本机入口。
- [hapsigner-rs](https://github.com/harmony-contrib/hapsigner-rs) 提供 HAP 签名与校验，版本锁定在 `519783f`。见 [许可](native/third_party/LICENSE.hapsigner)。
- libarchive、bzip2、XZ Utils 的来源和随附许可见 [归档组件说明](native/third_party/archive/NOTICE.md)。
- [Octicons](native/entry/src/main/resources/rawfile/licenses/octicons.txt) 与 [Mesh Gradient Generator](native/entry/src/main/resources/rawfile/licenses/mesh-gradient-generator.txt) 采用 MIT 许可。
- [num-bigint-dig](native/third_party/num-bigint-dig/LOCAL_CHANGES.md) 0.8.6 采用 MIT 或 Apache-2.0。随附原始作者、许可、上游文件摘要及本地修改说明。其他 Rust 依赖版本见 [Cargo.lock](native/rust_signer/Cargo.lock)。

安装器主体：[AGPL-3.0-only](LICENSE)；[第 7 条附加许可](ADDITIONAL-PERMISSIONS.md) 仅适用于独立应用对公开接口的调用。SDK 和示例采用 [MIT](sdk/LICENSE)。
