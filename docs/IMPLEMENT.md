# isp-choose v0.1.0 实现说明

## 1. 交付文件

| 文件 | 行数 | 职责 |
|---|---:|---|
| `Makefile` | 60 | LuCI 包描述；`DEPENDS:=+luci-base +rpcd +mwan3`；`install_lib` 装 `rc.d/S99isp-choose`、`K10isp-choose`；postinst enable/start；conffiles；prerm 先 clear 再停服删表 |
| `htdocs/luci-static/resources/view/isp-choose/devices.js` | 335 | 单页六列表、搜索、备注就地编辑、选线即提交、排序/灰显/随机 MAC 徽标；显式关闭 page actions |
| `root/usr/share/luci/menu.d/isp-choose.json` | 13 | `admin/network/isp-choose`「设备选线」菜单 |
| `root/usr/share/rpcd/acl.d/isp-choose.json` | 15 | 仅放行 `luci.isp-choose` 的 `list` / `set_line` / `set_note` |
| `root/usr/libexec/rpcd/luci.isp-choose` | 578 | 三源归并、在线状态判定、MAC 归一化、`list`/`set_line`/`set_note`、flock、UCI 暂存与回滚 |
| `root/usr/lib/isp-choose/apply.sh` | 258 | 运行时反查线路、生成整表、`nft -c` 预检、`nft -f` 提交、`clear` |
| `root/etc/init.d/isp-choose` | 19 | `START=99` / `STOP=10`；start/reload→apply，stop→clear |
| `root/etc/config/isp-choose` | 7 | globals(enabled, lan_dev) + 设备节容器 |
| `tests/selftest.sh` | 558 | 构建机 mock 自测（协议表 + 归并/在线状态/打包/前端句柄/语法） |

测试辅助文件（不打包）：`tests/mock/{uci,ip,nft}`、`tests/fixtures/base/*`、`tests/lib/jshn`（测试专用 shim）；`tests/lib/jshn.sh` 为题目提供的生产 libubox 版本。

## 2. 决策落点

- **D1**：`apply.sh:build_file()` 生成 `table inet isp-choose`、单链 `pin_lan`、`type filter hook prerouting priority -148; policy accept;`（140–150 行）。
- **D2**：`apply.sh:172` 每个 MAC 一行：`ether saddr <mac> counter meta mark set ... ct mark set ...`；没有 `map`/`vmap`/setter 链/增量 element。
- **D3**：`apply.sh:147–150` 固定顺序四条：LAN iifname、IPv4、fib local/broadcast/multicast、`meta mark & mask == mask` 放行。
- **D4**：`apply.sh:mask_value()` 读 `mwan3.globals.mmx_mask`（缺失→`0x3f00|default`）；`detect_lines()` 按 `ip -4 rule show` → `ip -4 route show table N` → `uci show network` 反查；任一环断则该线路不输出。`build_file()` 对每个已钉 MAC 再核对该线路，缺失即失败。
- **D5**：只有 `luci.isp-choose` 的 `set_line`/`set_note` 对 `isp-choose` 做 `uci set/delete/commit/revert`；`apply.sh` 只读 UCI。
- **D6**：全仓库无 `conntrack` 调用；成功后前端 toast 明确“新连接立即生效，已有长连接重连后切换”。
- **D7**：`apply.sh:148` `meta nfproto != ipv4 return`；后端不做 IPv6 选线。
- **D8**：`apply.sh:do_apply()` 生成临时整表 → `nft -c -f` → 单次 `nft -f`；失败删除临时文件，内核旧表由 nft 事务保留。
- **D9**：后端只通过 `json_init/json_add_*/json_dump` 输出；中文、双引号、反斜杠由 jshn 转义。测试 shim 只用于构建机，不打包。

## 3. 未做 / 明确不做

- 未做生产路由器安装、nft 实际加载、mwan3 reload/fw4 reload 交互、真实客户端抓包验证；按题单由验收方另行执行。
- 不做 IPv6 选线、故障转移、主动扫描、定时巡检、向导、诊断、测速、时段策略、分组、限速、代理节点、OUI 库、随机 MAC 自动迁移。
- 不调用 conntrack，不强踢已有连接；长连接需重连后切换。
- 不做多 LAN/VLAN 的图形化选择；`lan_dev` 留空时仅自动取 `network.lan.device`，再回退 `br-lan`。
- 不做 mwan3/dhcp UCI 写入；不修改 `table inet mwan3`。

## 4. 已知风险

1. **构建机无法完成内核级 nft 校验**：本机 `nft -c -f` 直接报
   `netlink: Error: cache initialization failed: Operation not permitted`（无 CAP_NET_ADMIN）。
   `tests/mock/nft` 在检测到该错误时退回真实 nft **parser** 校验，并明确打印该限制；因此本机只能证明语法可解析，不能证明内核能加载。生产/验收环境必须再跑一次真实 `nft -c -f` 和 `nft -f`。
2. `ether saddr` 只对 LAN 上可见的二层源 MAC 有效；二级 NAT/部分 Mesh 后面所有终端会共享网关 MAC。
3. D4 假设 `network.<section>.device`（或 `.ifname`）等于路由表里的 PPPoE 设备名；不匹配时按 fail-safe 跳过该线路，可能导致 apply 拒绝。真实 PPPoE 配置若使用其他字段，需要扩展反查，但不能猜 mark。
4. `START=99` 与 mwan3 的启动先后取决于 rc.common 同序号排序；服务现已由 `etc/rc.d/S99isp-choose` 自动启用，但若 mwan3 尚未就绪，start 仍会 fail-safe 失败，需要在 mwan3 起来后手工 `reload`。未加轮询/守护，避免扩大范围。
5. OpenClash / 其他 mangle prerouting 写者与 `-148` 的实际交互未在真机验证；若它们在我们之后改 mark，需按真机结果调整。
6. 随机 MAC 设备换 MAC 后原绑定会静默失效；UI 只给徽标和一次性提醒，不自动迁移。
7. 选线只覆盖 IPv4；双栈站点的 IPv6 仍走 mwan3 原逻辑。
8. 前端“toast”使用 LuCI `ui.addNotification`（标准通知条），不是自动消失的第三方 toast；文案与后端 `msg` 原文均保留。

## 5. 已跑的验证

- `./tests/selftest.sh`：`PASS=41 FAIL=0`，原始完整输出见 `SELFTEST-OUTPUT.txt`。
- 测试驱动已对齐验收方修好的 rpcd 协议：`run_list()` 由 `$BACKEND list` 改为 `$BACKEND call list`；新增第 0 节断言 `list` 仍输出 `{"list":{},"set_line":{...},"set_note":{...}}` 方法签名表。原 33 条断言据此全部通过。
- 覆盖：大小写归并、`list mac` 展开、`hostname='*'`、DUID 过滤、纯 neigh 设备、`DELAY`/`PROBE`/`STALE` 在线映射与租约优先、中文+双引号+反斜杠 note 的独立 `JSON::PP` 解析、同名多 MAC、`detect_lines()` 四元组、缺 rule/全缺、3 条绑定的 nft 生成、`set_line` 成功/冲突/解钉/失败回滚、mwan3/dhcp 未被写、Makefile rc.d 链接与 prerm 顺序、前端三个 save/reset 句柄为 null。
- 所有 shell 文件 `busybox sh -n` 通过；menu/ACL JSON `JSON::PP` 通过。
- nft 生成物通过本机 `nft --debug=parser -c`；直接 `nft -c -f` 因上述 sandbox 限制未通过，未把它写成“已通过”。

## 6. 第二轮修复（真机验收反馈）

| 缺陷 | 改前行为 → 改后行为 | 证据 |
|---|---|---|
| A. 页面底部多出 `Save & Apply / Save / Reset` | `devices.js` 未覆盖基类的 `handleSaveApply()` / `handleSave()` / `handleReset()`，LuCI `view.addFooter()` 条件为真并渲染 `DIV.cbi-page-actions` → 在 `view.extend({...})` 中显式声明 `handleSaveApply: null`、`handleSave: null`、`handleReset: null`；三者均为 null 时 `addFooter()` 返回空 `DocumentFragment`，不生成 `.cbi-page-actions` | `tests/selftest.sh` 12c 用 Node mock 加载 view 模块，断言三个句柄均为 `null`、`load`/`render` 仍在，并用最小 mock DOM 复现 `luci.js addFooter()` 的判定后断言 `querySelector('.cbi-page-actions') === null`；`SELFTEST-OUTPUT.txt` 中 `[PASS] view declares null save/apply/reset handlers` |
| B. 刚通信的设备显示“离线” | `merge_records()` 只把邻居状态 `REACHABLE` 记为在线，`DELAY` / `PROBE` 被当作 `stale_ip`，`online=0` → 改为 `REACHABLE` / `DELAY` / `PROBE` 任一即记入在线 IP，`online=1`；`STALE` 仍不算在线，有效 DHCP 租约仍优先于邻居状态 | `tests/selftest.sh` 5b：`[PASS] DELAY neighbor counts as online`、`[PASS] PROBE neighbor counts as online`、`[PASS] STALE neighbor stays offline`、`[PASS] valid DHCP lease wins over STALE`。另用去掉 `DELAY`/`PROBE` 条件的同一后端对比：改前 `40(DELAY)=0 41(PROBE)=0 42(STALE)=0 0f(lease+STALE)=1`，改后前两项为 `1` |
| C. 装完不 `enable`，重启后服务不启动 | `luci.mk` 只把 `root/` 拷进包，未生成 `/etc/rc.d` 链接；且它在 include 末尾已调用 `BuildPackage`，事后再追加 `Package/install` 不会被采集 → 改用 package-pack 的 `Package/$(PKG_NAME)/install_lib` 钩子（在 `Package/install` 之后、同一 pkgdir 执行）创建 `etc/rc.d/S99isp-choose`、`K10isp-choose` 两个指向 `../init.d/isp-choose` 的符号链接；postinst 再调 `/etc/init.d/isp-choose enable` 并 best-effort `start`；`prerm` / `conffiles` 移到 include 之前以保证被采集，`prerm` 先 `apply.sh clear`，再停服并 `nft delete table inet isp-choose` | `tests/selftest.sh` 12b grep 到 `rc.d/S99isp-choose`、`rc.d/K10isp-choose`、`../init.d/isp-choose`，并断言 prerm 中 `apply.sh clear` 行号早于 `nft delete`；另用假 buildroot（按真实 package-pack 的“include 时展开 install/install_lib”时序）实跑 `make package/isp-choose/install`，产物树含 `l out/etc/rc.d/S99isp-choose -> ../init.d/isp-choose`、`l out/etc/rc.d/K10isp-choose -> ../init.d/isp-choose`，且 `www/luci-static/resources/view/isp-choose/devices.js`、`usr/libexec/rpcd/luci.isp-choose` 仍在，`prerm` 被采集；提取出的 postinst 体通过 `busybox sh -n` |

Makefile 没有重定义 `Package/install`，也没有在 include 之后追加：luci.mk 在 include 末尾就调用 `BuildPackage`，`Package/install` 的调用在此时已展开（用按真实时序的假 buildroot 验证过，追加写法确实不会进入产物）。rc.d 链接改由 `install_lib` 钩子创建（package-pack.mk 在 `Package/install` 之后、用同一个 `$(1)` 调用它），postinst 再 `enable` 一次作为兜底；`prerm` / `conffiles` / `postinst` 都放在 include 之前，否则 `BuildPackVariable` 的 `ifdef` 看不到它们。

未改：`apply.sh` 的 nft 生成逻辑、`detect_lines()`、三源归并的合并/优先级规则、`priority -148` 链、四条放行、双写 meta/ct mark、mask、fail-safe、整表原子重建、IPv4-only，以及 `init.d` 的 `START=99` / `STOP=10` / `start|stop|reload`。

