# 构建 HAP调测安装器

用 DevEco Studio 打开本目录，使用 HarmonyOS SDK API 26 和配套 NDK。准备 Rust 工具链并执行 `rustup target add aarch64-unknown-linux-ohos`，确保 DevEco 的 PATH 可以找到 Cargo。用 IDE 同步 OHPM 依赖。默认产品只构建 arm64，签名配置留在本机。

设置 `DEVECO_STUDIO_HOME` 指向 IDE 安装根目录，运行 `python tools/build_unsigned_formal.py`。若已通过 IDE 生成 release 未签名包，可加 `--verify-existing` 单独检查包结构及身份。发布文件输出到仓库根目录的 `dist/<版本>/`。

正式构建会离线核对 HAP 内的许可目录。更新依赖或许可后，在本目录运行 `cargo fetch --locked --manifest-path rust_signer/Cargo.toml --target aarch64-unknown-linux-ohos` 准备依赖，再运行 `python tools/license_catalog.py --write` 重新生成目录并提交。新增无许可文件的组件需先核对上游声明；不带 `--write` 可只检查目录。

在 `rust_signer` 目录中执行 `cargo test --locked` 运行原生测试。ArkTS 主机用例需要支持 `node:sqlite` 的 Node.js 和 `QINGQI_TYPESCRIPT` 指向 DevEco 的 `tools/hvigor/hvigor/node_modules/typescript/lib/typescript.js`。从仓库根目录运行 `node --test native/tests/test_installer_core.cjs native/tests/test_self_install_recovery.cjs native/tests/test_installed_signing_expiry.cjs native/tests/test_hdc_link_state.cjs native/tests/test_wireless_debug_lifecycle.cjs native/tests/test_agc_profile_cache.cjs native/tests/test_agc_profile_lease.cjs native/tests/test_renewal_journal.cjs`。
