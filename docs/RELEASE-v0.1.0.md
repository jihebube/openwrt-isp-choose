## isp-choose v0.1.0 — 设备选线首发

在 LuCI 里给某台局域网设备（按 MAC 地址）钉一条 WAN 线路：一张设备清单 + 一个下拉框，选完即生效。

### 它做什么

mwan3 双线（电信 + 联通）环境下，「按目的网段分流」由 [openwrt-isp-split](https://github.com/jihebube/openwrt-isp-split) 负责；本插件补上另一半——**「这台设备的全部流量走某条线」**：电视盒子钉联通、NAS 下载钉联通、游戏机钉电信。

### 特性

- **按 MAC 而非 IP**：DHCP 换地址不影响绑定
- **零侵入**：不写 mwan3 / dhcp 的任何 UCI 配置，只读；独立 nft 表，整表原子重建
- **钉线覆盖一切**：钉了的设备不再参与目的分流；链首放行 mwan3 旁路（光猫 / Tailscale / 内网跨段不受影响）
- **三源设备清单**：静态租约 + 动态租约 + ARP 邻居合并，纯静态 IP 设备不漏
- **一张表**：备注名（就地编辑）/ 设备名 / IP / MAC / 当前线路 / 在线状态 + 一个搜索框
- 随机 MAC 徽标提示、离线灰显、乐观并发校验（两处同时改不冲突）

### 工作原理

```
table inet isp-choose {
    chain pin_lan {
        type filter hook prerouting priority -148; policy accept;   # mwan3 (mangle+1) 之后
        iifname != "br-lan" return
        meta nfproto != ipv4 return
        fib daddr type { local, broadcast, multicast } return
        meta mark & 0x00003f00 == 0x00003f00 return                 # 放行 mwan3 旁路，关键
        ether saddr <MAC> counter meta mark set meta mark & <comp> | <mark>
                          ct mark set ct mark & <comp> | <mark>
    }
}
```

线路 mark 运行时从 `mwan3.globals.mmx_mask` 与 `ip rule` 反查，不硬编码。

### 安装

OpenWrt 25.12+（apk），依赖 `luci-base`、`rpcd`、`mwan3`。

```sh
apk add --allow-untrusted ./isp-choose_0.1.0.apk
```

详见 README。

### 已知限制

- 只处理 IPv4
- 手机私有/随机 MAC 会使绑定失效（有徽标提示，不自动迁移）
- 二级路由（NAT 模式）后面的设备共享上游 MAC
- flow offloading 下已有长连接需重连后切换
- 钉死的设备不参与 mwan3 故障转移，线路假死需手动改线

### 验证情况

- 52 条 mock selftest 全部通过
- 真机（OpenWrt 25.12.6 / mwan3-nft 3.6.12 / 内核 6.12）端到端验收：规则加载、mark 双写、切线生效（tcpdump 在对应 WAN 桥实测抓包）、取消恢复、旁路保护、重启自恢复
- 经 Codex gpt-6.3 两轮审查，修复 3 个阻断项与 7 项缺陷（详见 `docs/`）
