# 源码 HDC 传输层

本目录由 [Muka Rust HDC](https://github.com/Attect/muka_rust_hdc) 的 `hdc` 与 `hdc-protocol` 改编，基准提交 `4a2d9c42059b3ff346f4d3f533cf781a5fbe70ba`，采用 MIT 许可。原许可文本保留在 [LICENSE.upstream](LICENSE.upstream)。

本项目把原先的命令行主机改为应用进程内的 TCP 主机：只监听本机回环地址，优先绑定 `127.0.0.1:38710`，端口占用时由系统分配空闲端口，RSA 主机密钥保存在应用沙箱，NAPI 仅允许设备列表、TCP 连接、读取 UDID、查询包版本及安装沙箱内 HAP。安装任务运行时会在设备端核对目标版本。没有从可写目录运行 HDC 可执行文件。

仅独立命令行主机启动 USB 设备监控。安装器内置主机只使用 TCP，不启动 USB 热插拔监听或定时枚举。所有窗口退到后台且当前任务结束后，关闭监听、连接和专用运行时；下次使用时按需启动，保留已保存的调试端口和配对密钥。
