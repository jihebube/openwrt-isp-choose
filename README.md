# ips-choose — 设备选线

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)
![OpenWrt](https://img.shields.io/badge/OpenWrt-25.12%2B-00B5E2.svg)
![mwan3-nft](https://img.shields.io/badge/mwan3--nft-3.6.x-4CAF50.svg)
![Language](https://img.shields.io/badge/Shell%20%2F%20nftables-POSIX%20sh-orange.svg)
![Arch](https://img.shields.io/badge/Arch-all-lightgrey.svg)

在 LuCI 里找到一台局域网设备，从下拉框选一条 WAN 线路，就能按 MAC 地址固定出口。
新建的 IPv4 连接立即生效，DHCP 换 IP 不影响绑定。

![设备选线界面](docs/screenshot.png)

> 截图待补。

## 🎯 它解决什么问题

家里同时接了电信和联通，平时由 `mwan3` 管理两条线路，但部分设备需要单独固定出口：

- 电视盒子看视频，希望一直走联通。
- NAS 经常下载大文件，想让它走联通，给电信留出带宽。
- 游戏机只走电信，不随访问目的地换线。

用原生 `mwan3` 配置这类策略，需要按源 IP 逐条写规则，DHCP 换地址后就会失效。
设备选线把设备清单和线路选择放在同一张表里，按 MAC 绑定，换 IP 依然生效。

## 🔗 和 openwrt-isp-split 的关系

| 分流维度 | 语义 | 负责插件 |
| --- | --- | --- |
| 目的网段 | 访问哪里就选哪条线，例如访问电信 CDN 走电信 | `openwrt-isp-split` |
| 来源设备 | 哪台设备发起连接就按绑定选线，例如电视盒子走联通 | `ips-choose` |

两个插件可以同时使用：访问同一个电信 CDN 时，钉在联通的电视盒子走联通，未钉线设备按目的网段走电信。
`mwan3` 已标记为旁路的流量仍然旁路，不受钉线覆盖。

## ✨ 特性

| 能力 | 说明 |
| --- | --- |
| ✅ 按 MAC 钉线 | 独立绑定源 MAC，局域网设备通过 DHCP 换 IP 后规则不失效 |
| ✅ 三源设备清单 | 合并静态租约、动态租约和 ARP 邻居表，纯静态 IP 设备（如 NAS）不遗漏 |
| ✅ 统一搜索与备注 | 单搜索框筛选备注名、设备名、IP、MAC；备注就地编辑，不改写 DHCP 配置 |
| ✅ 零侵入配置 | 只读 `mwan3` 和 `dhcp`，所有数据仅保存在 `/etc/config/ips-choose` |
| ✅ 原子规则更新 | 独立 nftables 表，每次生成整表经 `nft -c` 预检后再原子替换 |

## 📋 前置条件

安装前请确认路由器满足以下环境要求：

| 项目 | 要求 |
| --- | --- |
| 系统 | OpenWrt 25.12+（`apk` 包管理器），x86/64 或任意支持 nftables 的架构（`PKGARCH=all`） |
| 内核 | Linux 6.12（fw4 / nftables 环境） |
| 多线组件 | **mwan3-nft 3.6.x 且双 WAN 已配置完成**（本插件不创建线路，仅消费 `mwan3` 的线路 mark 与路由表） |
| LuCI 依赖 | `luci-base`、`rpcd` |
| 路由策略 | 各条 WAN 在 `ip -4 rule` 中存在 `fwmark <mark>/<mask> lookup <table>` 映射 |

插件运行时会从 `mwan3.globals.mmx_mask` 与 `ip -4 rule` 反查可用线路，反查不到的线路不会出现在下拉框里。
可用以下命令快速确认：

```sh
ip -4 rule show | grep fwmark
```

> **不满足前置条件会怎样？** 没有配置好 `mwan3` 双线时，插件反查不到可用线路，界面中的可选线路为空，无法执行钉线。

## 📦 安装

### 方式一：用 apk 安装本地包

将打包产物上传到路由器的 `/tmp/` 目录后执行（`ips-choose_0.1.0-r1.apk` 为包名占位符，请替换为实际文件名）：

```sh
apk add --allow-untrusted '/tmp/ips-choose_0.1.0-r1.apk'
```

安装脚本会自动启用并启动 `/etc/init.d/ips-choose`，清理 LuCI 缓存并重载 `rpcd`。

### 方式二：从源码手动安装

将仓库中的 `root/` 和 `htdocs/` 上传到路由器同一目录，进入该目录后执行下方命令（若已有 `/etc/config/ips-choose` 会自动保留）。

<details>
<summary>展开手动安装命令</summary>

```sh
apk add luci-base rpcd mwan3
mkdir -p /usr/lib/ips-choose /usr/libexec/rpcd /usr/share/luci/menu.d \
  /usr/share/rpcd/acl.d /www/luci-static/resources/view/ips-choose
[ -f /etc/config/ips-choose ] || cp root/etc/config/ips-choose /etc/config/ips-choose
cp root/etc/init.d/ips-choose /etc/init.d/
cp root/usr/lib/ips-choose/apply.sh /usr/lib/ips-choose/
cp root/usr/libexec/rpcd/luci.ips-choose /usr/libexec/rpcd/
cp root/usr/share/luci/menu.d/ips-choose.json /usr/share/luci/menu.d/
cp root/usr/share/rpcd/acl.d/ips-choose.json /usr/share/rpcd/acl.d/
cp htdocs/luci-static/resources/view/ips-choose/devices.js /www/luci-static/resources/view/ips-choose/
chmod 755 /etc/init.d/ips-choose /usr/lib/ips-choose/apply.sh /usr/libexec/rpcd/luci.ips-choose
/etc/init.d/ips-choose enable
/etc/init.d/ips-choose start
rm -f /tmp/luci-indexcache.*
rm -rf /tmp/luci-modulecache/
/etc/init.d/rpcd reload
```

</details>

## 🔧 使用

1. 登录 LuCI，打开 **网络 → 设备选线**。
2. 在顶部搜索框输入备注名、设备名、IP（如 `192.168.50.10`）或 MAC，定位目标设备。
3. 核对 MAC，在「当前线路」下拉框中选择 WAN 线路，页面会提示切换结果。
4. 从该设备新建 IPv4 连接验证出口；需要恢复原有分流时，选回「不钉」。

表格六列说明：

| 列名 | 用途 |
| --- | --- |
| 备注名 | 点击就地编辑（如「客厅电视盒子」），仅保存在插件配置中，不改写 DHCP |
| 设备名 | 展示路由器获取的设备主机名 |
| IP | 辅助识别设备，地址变化不影响绑定 |
| MAC | 核对绑定对象，随机 MAC 设备会显示「随机MAC」徽标 |
| 当前线路 | 查看或切换线路，选项来自实时检测到的 `mwan3` 线路 |
| 在线 | 显示设备当前在线状态 |

<details>
<summary>设备清单的三个数据来源</summary>

插件按 MAC 合并三处信息，避免只看 DHCP 租约时漏掉手动配置静态 IP 的设备：

| 来源 | 提供的信息 |
| --- | --- |
| `uci show dhcp` | 静态租约，手动填写的名称通常最易辨认 |
| `/tmp/dhcp.leases` | 动态租约，补充通过 DHCP 获取地址的设备 |
| `ip neigh` | 邻居表，补充未使用 DHCP 但已被路由器发现的设备（如 NAS） |

</details>

## 🧠 工作原理

插件维护一张独立 nftables 表 `table inet ips-choose`，在 `prerouting` 优先级 `-148`（紧接 `mwan3` 的 `-149` 之后）按源 MAC 覆写线路 mark，复用 `mwan3` 已有的 `ip rule` 与路由表完成选路。

<details>
<summary>展开链首放行规则、nftables 示例与原子更新机制</summary>

### 链首四类放行

`pin_lan` 链首依次用 `return` 放行四类流量，保留其原有标记：

1. 非 LAN 接口进入的流量。
2. 非 IPv4 流量。
3. 目的地址为路由器本机、广播或组播的流量。
4. `mwan3` 已判定为旁路的流量（如线路位段为 `0x3f00`），避免光猫、Tailscale 或内网跨段流量被强行送往 WAN。

### 生成的 nftables 规则示例

以下以 LAN 接口 `br-lan`、掩码 `0x3f00`、线路标记 `0x100` 为例（规则由 `/usr/lib/ips-choose/apply.sh` 自动生成）：

```nft
table inet ips-choose {
    chain pin_lan {
        type filter hook prerouting priority -148; policy accept;

        iifname != "br-lan" return
        meta nfproto != ipv4 return
        fib daddr type { local, broadcast, multicast } return
        meta mark & 0x3f00 == 0x3f00 return

        ether saddr 02:00:00:00:00:01 counter meta mark set meta mark & 0xffffc0ff | 0x100 ct mark set ct mark & 0xffffc0ff | 0x100
    }
}
```

规则用 `ether saddr` 匹配源 MAC，同时更新 `meta mark` 与 `ct mark`；`0xffffc0ff` 清空线路位段并保留其他位，再写入目标线路标记。

### 配置存储与原子提交

- 所有绑定与备注写入 `/etc/config/ips-choose`，绝不写入 `mwan3` 或 `dhcp` 配置。
- 更新规则时先生成完整表文件，经 `nft -c` 预检通过后，再用 `nft -f` 一次原子替换整张表。

</details>

## ⚠️ 已知限制

- **仅处理 IPv4**：IPv6 流量不受本插件影响。
- **随机 MAC 会使绑定失效**：手机或电脑开启「私有 Wi-Fi 地址」后，MAC 变化需重新绑定；界面仅显示「随机MAC」徽标，不自动迁移规则。
- **二级路由或部分 Mesh 节点会隐藏下游 MAC**：NAT 模式下主路由只能看到二级路由的网关 MAC，绑定该 MAC 会影响其下所有设备。
- **flow offloading 下已有长连接切换滞后**：开启流量卸载时，已建立的连接继续走缓存路径，需断开重连后生效。
- **钉线设备不参与 mwan3 故障转移**：指定线路假死时设备会断网，需手动改线或选回「不钉」。

## ❓ 常见问题

<details>
<summary>点了选线，为什么没生效？</summary>

先确认页面提示选线成功，再用**新建的 IPv4 连接**测试。
正在播放的视频或下载任务可能仍在复用旧连接，断开重连即可走新线路。

</details>

<details>
<summary>改了 MAC，为什么原规则失效了？</summary>

规则按旧 MAC 匹配。请按新 MAC 找到设备重新选线，再把旧条目改为「不钉」。
如果只是 DHCP 分配的 IP 变了，原绑定不受影响。

</details>

<details>
<summary>钉线后访问不了光猫，怎么排查？</summary>

先改为「不钉」，确认原有路由能否访问光猫。
若解除后恢复，检查 `mwan3` 是否已将光猫网段标为旁路，并运行以下命令确认旁路判断位于 MAC 规则之前：

```sh
nft list table inet ips-choose
```

</details>

<details>
<summary>路由器重启后，绑定和备注还在吗？</summary>

在。配置持久化在 `/etc/config/ips-choose`，启用开机自启后，`/etc/init.d/ips-choose` 会在 `mwan3` 就绪后自动重建规则。

</details>

## 🙏 致谢

- [openwrt-isp-split](https://github.com/jihebube/openwrt-isp-split)：姊妹项目，本插件的设计灵感与命名对齐来源。
- [mwan3-nft](https://github.com/openwrt/mwan3)：本插件直接复用其线路 mark 位段、`ip rule` 与路由表机制。
- OpenWrt / LuCI 社区：提供完善的基础框架与文档支持。
- 本插件在开发过程中使用了 AI 协助进行设计评审与代码审计。

## 📄 许可

采用 [MITNC-1.0 许可证](LICENSE)（MIT + NO CLAUDE：除 Anthropic PBC 及其关联方外，授权与 MIT 相同；按 OSD 属 source-available，非 OSI 核准的开源许可）。
