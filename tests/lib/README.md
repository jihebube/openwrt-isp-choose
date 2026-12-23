# tests/lib

## jshn.sh

`jshn.sh` 是从 OpenWrt 的 `libubox` 包中**原样复制**的文件
（`/usr/share/libubox/jshn.sh`），仅用于在非 OpenWrt 构建机（Debian/x86_64）上跑
`tests/selftest.sh`，不作为插件运行时依赖。

- 来源：<https://git.openwrt.org/project/libubox.git>
- libubox 整体使用 ISC 许可（部分组件 GPL-2.0），该文件本身未携带独立的许可声明
- 插件自身的代码是 MITNC-1.0（见仓库根目录 `LICENSE`）

`jshn.sh` 的 `json_*` 函数是纯 shell 实现，但 `json_dump()` 会调用同名的 `jshn`
**二进制**（OpenWrt 自带）。构建机上没有该二进制，因此 `tests/lib/jshn` 是一个
**仅供测试使用的最小 shim**，读 `JSON_*` 环境变量输出 JSON。两者都不打包进插件。

测试中对 JSON 的校验使用 `perl -MJSON::PP` **独立解析**，不使用 shim 自证自明。
