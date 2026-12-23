# isp-choose 发布前代码审查

**总体判断：修完 3 个阻断项才能发版。**

共发现 **3 个阻断、10 个重要、4 个建议**。最值得优先处理的是备注的 DOM 注入、nft 已生效后错误回滚，以及配置读取失败导致的整表误清空。

本次按你提供的真机验收结果作为基线，不重复报告已经修复和验证的行为。

审查范围覆盖列出的全部 9 个文件，并交叉核对了 OpenWrt 25.12 的 LuCI 和打包框架源码。

| 检查项 | 结果 |
|---|---|
| BusyBox `sh -n` | 后端、apply、init、自测脚本全部通过 |
| menu / ACL JSON | 解析通过 |
| 三个运行脚本执行权限 | 正常，均为 755 |
| `tests/selftest.sh` | 已逐项审阅，当前环境只读，未执行需要创建临时文件的完整自测 |
| apk / opkg | 核对上游打包逻辑，未实际运行 SDK 构建 |
| 文件修改 | 无 |

以下位置使用文件短名，`luci.isp-choose` 指 rpcd 后端。

---

# 一、阻断

### [阻断] 备注和通知使用 LuCI 的 HTML 渲染路径，存在持久化 DOM 注入

- **位置：** `devices.js:23-25、105-115、195-196、222、226、239、256`
- **现状：** 备注直接作为字符串传给 `E('span', {}, d.note)`，通知也直接传给 `E('p', {}, msg)`。这里有一个很容易被忽略的 LuCI 特性。25.12 的 `dom.append()` 对普通字符串使用 `innerHTML`，对数组中的字符串才使用 `document.createTextNode()`。已核对 [LuCI 25.12 官方源码 L1298-L1318、L1509-L1510](https://github.com/openwrt/luci/blob/openwrt-25.12/modules/luci-base/htdocs/luci-static/resources/luci.js#L1298-L1318)。
- **后果：** 备注即使经过 shell 引号、UCI 和 JSON 正确往返，进入页面后仍可能被当作 HTML。普通备注中带有 HTML 标签形式的文字就可能显示错误。具备写备注权限的用户还可能影响其他打开该页面的管理员会话。选线成功通知同样会再次解析备注内容。
- **修法：** 所有动态文本统一走文本节点。LuCI 这里最小改动就是增加数组包装。

```javascript
function notify(type, msg) {
    ui.addNotification(null, E('p', {}, [ String(msg) ]), type);
}

var span = E('span', {
    'class': 'isp-choose-note',
    title: _('点击编辑备注名')
}, [ d.note || '—' ]);

tr.appendChild(E('td', {}, [ d.hostname || '—' ]));

opts.push(E('option', {
    value: state.lines[i].id
}, [ state.lines[i].label ]));
```

IP、MAC 等动态文本也建议一并改掉。`input` 的 `value` 属性可以保持现状。

---

### [阻断] nft 已成功加载后，缓存文件移动失败会导致 UCI 回滚而内核保留新规则

- **位置：** `apply.sh:205-221`，`luci.isp-choose:489-504`
- **现状：** `nft -f` 成功之后才执行 `mv "$tmp" "$NFT_FILE"`。如果 `mv` 失败，apply 返回失败。后端将其与 nft 加载失败统一处理，只执行 `uci revert isp-choose`。
- **后果：** 原来设备钉 wan，用户切到 wan2。内核已经加载 wan2 规则，随后缓存文件重命名因文件系统或目标路径异常失败。页面提示保存失败，UCI 恢复为 wan，实际流量仍然走 wan2。之后刷新页面看到的也是 wan，直到再次成功 apply 或重启才恢复一致。
- **修法：** 将 `nft -f` 成功作为运行规则的生效边界。缓存文件发布失败只记录告警，不能再向调用方返回“规则未生效”。

```sh
if ! $NFT -f "$tmp"; then
    log "nft -f failed"
    rm -f "$tmp"
    return 1
fi

if ! mv "$tmp" "$NFT_FILE"; then
    log "rules applied, but cannot update $NFT_FILE"
    rm -f "$tmp"
fi

return 0
```

这里的 `/tmp/isp-choose.nft` 只是生成结果缓存。现有启动和重载逻辑都会重新生成规则，因此可以这样处理。

---

### [阻断] 读取 isp-choose 配置失败时仍可能生成合法空表，清掉全部现有钉线

- **位置：** `apply.sh:129-133、151-156、210-220`
- **现状：** 设备枚举使用管道：

```sh
sections=$($UCI show isp-choose 2>/dev/null | sed -n '...')
```

  没有检查 `uci show` 的退出状态。逐条读取 MAC、line 时也将读取失败视作空字段并直接跳过。

- **后果：** 如果配置损坏、UCI 读取失败，或者运行时资源不足导致读取命令失败，`sed` 仍然可能成功退出，得到空设备列表。此时生成的 nft 文件语法完全合法，`nft -c` 不会发现问题。正式加载后，所有原有钉线规则被 flush。这个故障甚至可能返回成功。
- **修法：** 先单独检查完整配置读取结果，再解析。已声明线路的设备缺少 MAC 必须报错。进一步应从同一份配置快照解析设备，区分选项不存在和读取失败。

```sh
local config

config=$($UCI -q show isp-choose 2>/dev/null) || {
    log "cannot read isp-choose configuration"
    return 1
}

[ -n "$config" ] || {
    log "empty isp-choose configuration"
    return 1
}

sections=$(printf '%s\n' "$config" |
    sed -n 's/^isp-choose\.\([^.=]*\)=device$/\1/p') || return 1
```

逐条处理时至少改成：

```sh
[ -n "$line" ] || continue

[ -n "$mac" ] || {
    log "missing MAC in $sec"
    return 1
}
```

建议同时检查已启用配置中的必要 globals 字段。正常的零设备配置仍应允许生成空表。

---

# 二、重要

### [重要] `uci delete` 的失败全部被忽略，取消钉线可能假成功

- **位置：** `luci.isp-choose:472、481、483-487、545-550`
- **现状：** 所有 `uci set` 都检查返回值，所有 `uci delete` 都没有检查。删除后虽然重新读取了字段，但没有核对读取结果是否符合用户要求。
- **后果：** 已钉 wan2 的设备点击“不钉”，如果删除 line 失败，下一次 apply 仍然读取 wan2 并成功加载。后端最后却返回 `ok=1, line=none, applied=1`。前端提示已取消，刷新后又变回 wan2。清空备注存在相同问题。
- **修法：** 对已经确认存在的字段严格检查删除结果，并在 apply 前核对最终值。

```sh
if [ -z "$target" ] && [ -n "$old" ]; then
    if ! $UCI -q delete "isp-choose.$sec.line"; then
        $UCI revert isp-choose 2>/dev/null
        emit_error "uci_failed" "cannot remove line"
        return
    fi
fi

line_now=$($UCI -q get "isp-choose.$sec.line" 2>/dev/null)
[ "$line_now" = "none" ] && line_now=

if [ "$line_now" != "$target" ]; then
    $UCI revert isp-choose 2>/dev/null
    emit_error "uci_failed" "line verification failed"
    return
fi
```

备注删除和空 section 删除同样处理。不存在的可选字段可以视为已删除。

---

### [重要] commit 失败后的补偿 apply 不检查结果，可能长期保留未提交规则

- **位置：** `luci.isp-choose:499-504、551-555`
- **现状：** commit 失败后依次执行 `uci revert` 和重新 apply，两个结果都被忽略。备注路径也没有检查 revert。
- **后果：** overlay 空间不足导致 commit 失败，同时恰好有 WAN 掉线，第二次 apply 因探测失败退出。新规则继续留在内核，旧配置仍保存在闪存。页面只显示 commit 失败，管理员无法判断回滚是否完成。
- **修法：** 至少检查补偿结果，明确报告运行状态可能不一致。更可靠的方案是在首次加载前保留上一份已验证的规则，补偿时优先恢复它，避免再次依赖实时线路探测。

```sh
if ! $UCI commit isp-choose 2>/dev/null; then
    if ! $UCI revert isp-choose 2>/dev/null ||
       ! ISPCHOOSE_LOCKED=1 "$APPLY" apply >/dev/null 2>&1; then
        logger -t isp-choose "commit and rollback failed"
        emit_error "rollback_failed" \
            "commit failed; runtime rules may differ from configuration"
        return
    fi

    emit_error "commit_failed" "commit failed; rollback completed"
    return
fi
```

现有 `tests/selftest.sh:437-451` 只验证 apply 失败后的 UCI 回滚，没有覆盖 commit 失败及补偿失败。

---

### [重要] 默认 UCI 暂存区是共享的，插件可能提交或撤销其他操作留下的 isp-choose 修改

- **位置：** `luci.isp-choose:415-504、526-555`
- **现状：** 插件持有自己的 flock，但所有 UCI 操作使用默认暂存区，而且 rollback 是整包 `uci revert isp-choose`。
- **后果：** 管理员通过 SSH 修改了 `isp-choose.globals.lan_dev`，尚未 commit。这时用户在 LuCI 保存一条备注，插件可能顺带提交管理员的修改。若插件操作失败，整包 revert 又可能撤销这些已有修改。进程被强制终止后留下的暂存变更也可能被下次请求继承。
- **修法：** 最小方案是在获得锁之后检查是否已有未提交变更，有则拒绝本次写入。更完整的方案是使用隔离 UCI 事务目录，并确保 apply 读取同一事务视图。

```sh
pending=$($UCI -q changes isp-choose 2>/dev/null) || {
    emit_error "uci_failed" "cannot inspect pending changes"
    return
}

if [ -n "$pending" ]; then
    emit_error "uci_dirty" "isp-choose has pending configuration changes"
    return
fi
```

这不会影响正常的两个浏览器顺序提交。检查必须位于获得锁之后、第一次修改之前。

---

### [重要] 缺少 flock 时，rpcd 与 init.d 使用不同的互斥机制

- **位置：** `luci.isp-choose:362-386`，`apply.sh:181-191`，`Makefile:11-12`
- **现状：** rpcd 找不到 flock 时使用 mkdir 目录锁。apply.sh 找不到 flock 时直接返回成功。Makefile 没有显式声明提供受支持 flock 命令的依赖。
- **后果：** 精简固件缺少 flock 时，两个 RPC 写请求之间仍有目录锁，但 init.d 的 start、reload、stop 可以直接进入。同一时间 RPC 暂存配置、init.d 重建规则或清表，就可能产生运行状态错乱。此外，目录锁遇到进程被强制终止还会遗留。
- **修法：** 两个脚本共用同一份锁实现。对于发布包，更简单的方案是确保提供兼容 `-w` 参数的 flock，并在缺失时明确失败。

```makefile
LUCI_DEPENDS:=+luci-base +rpcd +mwan3 +flock
```

```sh
command -v flock >/dev/null 2>&1 || {
    log "flock is unavailable"
    return 1
}

exec 9>"$LOCK_FILE" || return 1
flock -w 5 9 || return 1
```

具体依赖包名应以目标 SDK 的软件包定义为准。已有真机上的正常 flock 路径没有发现锁提前释放的问题。

---

### [重要] 单条 WAN 探测失败会阻断其他设备选线，双 WAN 全断时无法取消钉线

- **位置：** `luci.isp-choose:425-435`，`apply.sh:122-126、165-169`，`devices.js:236-245、298-299`
- **现状：** 后端在判断目标是不是“不钉”之前就要求至少存在一条 WAN。build_file 又要求所有已配置的线路都能反查成功。
- **后果：**
  - 两条 WAN 都掉线时，UI 提示只能选择“不钉”，实际选择仍会收到 `detect_failed`。
  - 设备 A 钉 wan2，wan2 掉线，设备 B 尝试钉正常的 wan，整表构建会被 A 阻断。
  - 多台设备钉住已掉线的 wan2 时，逐台取消也可能互相阻塞，因为每次构建仍有其他失效绑定。
- **修法：** 至少允许零绑定时生成空规则表，将探测要求移到确定需要线路转换之后。对于仍有失效绑定的情况，要明确选择保留旧规则并提示，或暂时跳过不可用绑定并在恢复时重新应用。

```sh
if [ -n "$target" ]; then
    lines=$("$APPLY" detect 2>/dev/null) || {
        emit_error "detect_failed" "no usable WAN line"
        return
    }
    # 继续校验目标线路
fi
```

生成器也必须同步调整，只有确实存在非空绑定时才强制要求成功探测。单改 RPC 不够。

---

### [重要] START=99 只保证调用顺序，慢拨号时启动失败后没有恢复机会

- **位置：** `root/etc/init.d/isp-choose:6-15`，`apply.sh:122-126`
- **现状：** start 和 reload 都是一次性调用 apply，失败后没有重试、接口事件触发或其他恢复路径。
- **后果：** 冷启动时 PPPoE 拨号较慢，或者第二条 WAN 比第一条晚几十秒上线，S99isp-choose 执行时路由表尚未就绪。已有配置仍在，页面也显示已钉线，但本次启动可能一直没有 isp-choose 表。正常重启验收成功不能覆盖这种时序。
- **修法：** 保留 START=99，增加 WAN 上线后的重新应用入口。可以使用 iface hotplug，复用已有锁，并对连续事件做合并或有限重试。

```sh
# /etc/hotplug.d/iface/95-isp-choose
#!/bin/sh

case "$ACTION" in
    ifup|ifupdate) ;;
    *) exit 0 ;;
esac

/etc/init.d/isp-choose enabled || exit 0

/usr/lib/isp-choose/apply.sh apply ||
    logger -t isp-choose "apply failed after $ACTION on $INTERFACE"
```

还应考虑 mwan3 建立路由晚于该事件的情况，增加有上限的延迟重试。避免每个接口事件都无限启动后台任务。

---

### [重要] LAN 接口探测不一致，不存在的接口也可能成功加载永不命中的规则

- **位置：** `luci.isp-choose:48-55`，`apply.sh:129-131、147`
- **现状：** RPC 枚举设备时支持 `network.lan.ifname`，生成规则时没有这个回退。生成器还将 `$lan` 原样插入 nft 引号，未验证接口名和接口是否存在。
- **后果：** 旧配置只提供 `network.lan.ifname`，实际 LAN 是 `br-home`，页面能够正确列出设备，规则却监听 `br-lan`。由于 nft 的 `iifname` 可以匹配尚不存在的接口名，语法检查与加载都可能成功，实际计数永远为零。手工配置的异常接口名还可能破坏生成文件。
- **修法：** 两处共用 LAN 探测逻辑，限制为单个合法接口名，并在应用前验证接口存在。

```sh
[ -n "$lan" ] ||
    lan=$($UCI -q get network.lan.ifname 2>/dev/null)
[ -n "$lan" ] || lan=br-lan

case "$lan" in
    ''|*[!a-zA-Z0-9_.:-]*)
        log "invalid LAN device"
        return 1
        ;;
esac

[ "${#lan}" -le 15 ] || return 1

$IP link show dev "$lan" >/dev/null 2>&1 || {
    log "LAN device does not exist: $lan"
    return 1
}
```

接口尚未创建导致的失败由上一项的启动恢复机制处理。

---

### [重要] `do_clear` 无条件吞掉 nft 删除错误，停用和卸载可能假成功

- **位置：** `apply.sh:193-204、246-249`，`Makefile:48-55`
- **现状：** `nft delete table` 使用 `|| true`，不区分表不存在与真正删除失败。enabled=0 路径还强制 `return 0`。prerm 最后绕过锁直接删除一次，并继续忽略结果。
- **后果：** nft 命令失败或者内核拒绝删除时，stop 仍可能显示成功，缓存文件却已经删除。卸载后如果表还在，系统继续执行原来的钉线规则，用户已经失去页面和清理脚本。
- **修法：** 对“表原本不存在”保持幂等，其余错误必须向上传递。可以通过成功读取完整表清单来确认表是否仍存在。

```sh
do_clear() {
    local tables

    if ! $NFT delete table inet isp-choose 2>/dev/null; then
        tables=$($NFT list tables 2>/dev/null) || return 1

        if printf '%s\n' "$tables" |
            grep -qx 'table inet isp-choose'; then
            log "cannot delete inet isp-choose"
            return 1
        fi
    fi

    rm -f "$NFT_FILE"
}
```

```sh
if [ "$enabled" = "0" ]; then
    do_clear
    return $?
fi
```

prerm 应统一走持锁的 clear，失败时至少记录系统日志，去掉最后一次无锁删除。

---

### [重要] `enabled=0` 时保存选线仍返回 `applied=1`

- **位置：** `apply.sh:200-204`，`luci.isp-choose:489-510`，`devices.js:190-196`
- **现状：** globals.enabled 为 0 时 apply 的成功含义是清表。RPC 不检查这一状态，仍返回已应用，前端提示新连接立即生效。
- **后果：** 管理员手工停用了功能，用户仍可以在页面保存 wan2。配置确实写进 UCI，内核却没有规则，界面给出的成功消息与实际状态相反。
- **修法：** 选择一种明确语义。最小改动是停用期间拒绝修改线路，但保留备注编辑。

```sh
enabled=$($UCI -q get isp-choose.globals.enabled 2>/dev/null)

if [ "$enabled" = "0" ]; then
    emit_error "disabled" "device pinning is disabled"
    return
fi
```

放在 `set_line` 获取锁之后、首次修改之前。list 也可以返回 `enabled` 供前端禁用下拉。

---

### [重要] 路由反查将 PPPoE 运行设备等同于 network.device，其他常见配置会漏线

- **位置：** `apply.sh:66-93`，`tests/selftest.sh:310-325`
- **现状：** 从 default route 获取运行设备，再在 `uci show network` 中寻找完全相同的 `.device` 或 `.ifname`。没有确认 section 类型，也没有查询接口运行状态。
- **后果：** 在 PPPoE 的底层设备是 `eth2`、运行时三层设备是 `pppoe-wan2` 的配置上，反查可能失败。多个 network section 共用同一设备时，还可能取到错误 section。当前测试 fixture 的 `network.wan2.device` 恰好就是 `pppoe-wan2`，没有覆盖这类配置。你已实测的现有设备无需重新质疑。
- **修法：** 使用 netifd 的运行状态匹配 `l3_device`，保留现有 UCI 反查作为兼容回退。枚举候选时只接受 interface 类型。

```sh
status=$(ubus call "network.interface.$sec" status 2>/dev/null) ||
    continue

l3dev=$(printf '%s\n' "$status" |
    jsonfilter -e '@.l3_device')

[ "$l3dev" = "$route" ] || continue
```

如果发布范围明确只包括目前这台设备的固定网络配置，此项优先级可以降低，但通用 LuCI 包应处理。

---

# 三、建议

### [建议] mask 和 mark 校验缺少非零、位宽及掩码包含关系

- **位置：** `apply.sh:23-38、54-64、128、170-173`
- **现状：** mask 允许零值和超长十六进制值。无前缀值统一按照十六进制解释。mark 只排除了零及等于 mask 的情况，没有检查 mark 是否全部位于 mask 内。
- **后果：** `mmx_mask=0` 时保护规则和线路发现行为异常。超出 32 位的 mask 可能在 shell 算术转换或 nft 加载时失败。若路由规则中的 mark 带有 mask 之外的位，生成器执行 OR 时会污染原本希望保留的其他 mark 位段。
- **修法：** 在算术转换前检查格式与位宽，转换后检查非零和包含关系；明确无前缀按十六进制还是十进制处理。

```sh
hex=${raw#0x}

case "$hex" in
    ''|*[!0-9a-f]*) return 1 ;;
esac

[ "${#hex}" -le 8 ] || return 1

m=$((raw))
[ "$m" -ne 0 ] || return 1
```

```sh
[ "$mark" -ne 0 ] || continue
[ "$mark" -ne "$((mask))" ] || continue
[ "$((mark & mask))" -eq "$mark" ] || continue
```

同时检查 `mask_value` 和 `detect_lines` 的实际退出码，避免只根据 stdout 是否为空判断成功。

---

### [建议] 线路名称缺少独立白名单，awk 匹配也不是严格的原始字符串比较

- **位置：** `apply.sh:83-98、165`，`luci.isp-choose:430-435`
- **现状：** 线路名来自 network section，先拼入 `|` 分隔记录，再通过 `awk -v l="$target"` 比较。没有要求 section 必须是命名 interface，也没有排除保留名称 `none`。
- **后果：** 异常配置容易造成线路 ID 展示错误、无法选择或匹配歧义。`awk -v` 对带反斜杠的值还可能做转义解释。正常的线路名没有直接写进 nft 规则，因此这里没有发现由 line 直接产生任意 nft 语句的路径。
- **修法：** 发现线路和接收目标时共用同一套名称限制。

```sh
valid_line() {
    case "$1" in
        ''|none|*[!a-zA-Z0-9_]*) return 1 ;;
    esac
    return 0
}
```

```sh
valid_line "$sec" || continue
[ "$($UCI -q get "network.$sec")" = "interface" ] ||
    continue
```

`none` 继续作为 RPC 的取消操作保留值。

---

### [建议] 前端整表刷新会复活正在提交的下拉，并可能丢失其他行的编辑状态

- **位置：** `devices.js:134-175、178-209、264-294`
- **现状：** 下拉提交只禁用了当前 DOM 节点。任一备注保存成功、其他线路保存成功或者搜索输入都会调用 `refresh()`，删除并重建整个 tbody。
- **后果：** A 行的选线请求尚未返回，B 行保存成功触发刷新，A 行获得一个新的可操作下拉。此时能再次发送请求。后端的 `expect` 大多可以挡住覆盖，但仍会产生多余冲突提示。正在编辑的备注输入框也可能在刷新中消失。两个浏览器同时编辑备注则是最后提交者覆盖前者。
- **修法：** 将提交状态保存在设备对象或按 MAC 索引的状态表中，重新渲染时继续禁用。备注编辑期间避免整表重建。

```javascript
var pending = Object.create(null);

function changeLine(d, sel) {
    if (pending[d.mac])
        return;

    var old = d.line || 'none';
    var next = sel.value;

    if (next === old)
        return;

    pending[d.mac] = true;
    sel.disabled = true;

    // 在成功及失败分支中先清除 pending，再刷新界面。
}
```

```javascript
sel.disabled = !!pending[d.mac];
```

备注如果也要求防覆盖，可增加 `expect_note` 并在持锁后比较。

---

### [建议] list 业务错误被显示成没有设备，失效线路会显示为空白下拉

- **位置：** `devices.js:35-46、236-245、278-299`，`luci.isp-choose:40-46、302-305`
- **现状：** 后端错误结构是 `{ok:0, err, msg}`，前端初始化只读取 `data.error`。同时下拉直接设置 `sel.value = d.line`，没有考虑这一线路已经不在 options 中。
- **后果：** 临时目录创建失败时，页面可能只显示“没有匹配的设备”和 WAN 未检测到，而实际错误被吞掉。已钉 wan2 的设备在 wan2 掉线后，下拉显示空白，用户看不出原绑定。返回非数组的 truthy `devices` 还会导致 `.filter()` 报错。
- **修法：** 统一规范化 list 返回值，初始加载和冲突后的 reload 共用。对已配置但不可用的线路提供明确占位项。

```javascript
function normalizeList(data) {
    data = data || {};

    return {
        lines: Array.isArray(data.lines) ? data.lines : [],
        devices: Array.isArray(data.devices) ? data.devices : [],
        error: data.error ||
            (data.ok === 0 ? (data.msg || data.err) : '')
    };
}
```

```javascript
if (d.line && !state.lines.some(function(l) {
    return l.id === d.line;
})) {
    opts.push(E('option', {
        value: d.line,
        disabled: true
    }, [ d.line + _('（不可用）') ]));
}
```

---

# 四、打包与卸载专项核对

这里有一个需要单独说明的构建细节。

### [重要] `install_lib` 在 OpenWrt 25.12 的调用目录不是最终 apk/ipk 的安装目录

- **位置：** `Makefile:15-25、33-46`，`tests/selftest.sh:479-497`
- **现状：** Makefile 注释认为 `install_lib` 在最终包安装目录执行。我核对了 [OpenWrt 25.12 package-pack.mk L351-L367](https://github.com/openwrt/openwrt/blob/openwrt-25.12/include/package-pack.mk#L351-L367) 和 [L422-L424](https://github.com/openwrt/openwrt/blob/openwrt-25.12/include/package-pack.mk#L422-L424)。前者在 `.pkgdir` 中调用 `install` 和 `install_lib`，后者生成实际包的 `IDIR` 时调用 `install` 和 `install-overlay`。两者有区别。
- **后果：** 在该上游构建路径中，不能仅凭 `install_lib` 的定义断言两个 rc.d 链接已经进入最终 apk/ipk。你已确认的安装和重启成功仍然成立，因为 postinst 还有显式 `enable`，框架也有默认安装处理。风险主要在包内容、离线镜像构建和卸载时的文件归属。现有自测只 grep Makefile 字符串，无法验证归档内容。
- **修法：** 如果确实要求链接作为包文件交付，使用同时进入最终 IDIR 的安装路径。最简单的是将链接直接纳入 `root/etc/rc.d/` 源码目录，让 luci.mk 的标准复制流程处理，并保留 postinst 作为安装时保障。

```text
root/etc/rc.d/S99isp-choose -> ../init.d/isp-choose
root/etc/rc.d/K10isp-choose -> ../init.d/isp-choose
```

若决定完全依赖标准安装启用机制，也应明确卸载时由谁负责 disable。这里报告的是上游构建路径差异，没有将已实测成功的自动启动重新判为失败。

另外核对了以下内容：

- 25.12 的 [luci.mk L210-L228](https://github.com/openwrt/luci/blob/openwrt-25.12/luci.mk#L210-L228) 会复制 `root/` 内容，并允许已有自定义 postinst 生效。
- [package-pack.mk L461-L537](https://github.com/openwrt/openwrt/blob/openwrt-25.12/include/package-pack.mk#L461-L537) 同时存在 opkg 和 apk 打包分支，apk 也处理自定义安装、删除脚本和 conffiles。
- 当前 `conffiles` 声明方向正确，没有发现自定义 postinst 强制覆盖 `/etc/config/isp-choose` 的代码。
- 用户修改过的配置在卸载时可能受包管理器保护而保留。正常卸载不应直接强删用户配置。如果产品要求彻底清除，应把清除配置明确设计为独立操作。
- 当前没有实际构建产物，因此不能给出两个格式均已打包通过的结论。

---

# 五、检查过但没有发现问题的项

| 检查项 | 结论 |
|---|---|
| 备注中的 `$()`、反引号、分号 | shell 参数均有双引号，未发现插件自身通过二次求值执行备注的路径 |
| 备注中的单引号、双引号、`.`、`=` | `uci set` 使用单个完整参数传值，没有发现这些字符必然破坏赋值的依据 |
| 备注换行、Tab、记录分隔符 | `validate_note()` 已拒绝 ASCII 控制字符，正常 RPC 写入不会破坏中间记录格式 |
| 中文备注 | 前端 64 字符和后端 256 的限制对常规中文输入可用 |
| JSON 输出 | 业务字符串通过 `json_add_string` 输出，没有手工拼接备注 JSON |
| MAC 校验 | 两个脚本都是完整六组十六进制的 shell case 模式，额外空格、右花括号和尾部字符无法通过 |
| 大小写 MAC | 统一转换小写后校验，逻辑正确 |
| line 到 nft 的转换 | 正常情况下最终写入的是规范化数值 mark，线路名称不直接插入 nft 规则 |
| nft 语法失败 | `nft -c` 失败时不会主动清旧表 |
| nft 正式加载 | 单文件批量提交设计合理，没有发现应用层先单独 flush 再加载的窗口 |
| 重复 start | 同一张表先 flush 再生成，不会持续叠加 MAC 规则 |
| mark 位段保留 | 对正常的 mask 和合法 mark，补码计算及 meta/ct mark 更新方式正确 |
| mwan3 已确认的优先级与直连保护 | 接受真机基线，没有发现需要推翻的依据 |
| 有 flock 时 RPC 写事务 | 锁在读取旧 line 之前获得，覆盖后续修改、apply、commit 和补偿路径 |
| 两个浏览器同时改同一线路 | `expect` 在锁内比较，能阻止常规陈旧写入 |
| 备注 Enter 和 blur 重复提交 | `done` 标志能够避免同一个输入框重复保存 |
| 备注保存失败 | 已恢复原备注并显示错误通知 |
| 空 devices / 缺失 devices | 常规空值回退可以正常渲染 |
| BusyBox 语法 | 未发现 `[[ ]]`、shell 数组、函数外 local 或明显依赖 Bash 的展开 |
| UCI 写入范围 | 生产代码中没有发现对 mwan3、dhcp、network 的 UCI 写操作 |
| ACL | 读权限仅 list，写权限仅 set_line、set_note，没有授予通用 UCI、文件或 shell 执行权限 |
| rpcd 方法签名、footer、DELAY/PROBE | 已按你提供的复验结果检查，不重复报问题 |

---

# 六、最终发布判断

**修完 3 个阻断项才能发版。**

上文另有 **11 个重要项和 4 个建议项**，其中 11 个重要项包含打包专项中单列的 1 项。建议一起解决启动恢复和取消钉线失败问题，这两项在日常路由器运行中比磁盘异常更容易碰到。

## 最危险的 3 个问题

| 排名 | 问题 | 危险性 |
|---|---|---|
| 1 | 备注和通知进入 LuCI `innerHTML` | 影响管理页面及其他管理员会话 |
| 2 | UCI 读取失败生成合法空表 | 一次异常可能清掉全部设备的钉线 |
| 3 | nft 成功后 `mv` 失败触发错误回滚 | UCI 与真实出口相反，页面无法反映实际状态 |

## 修复后最值得补验的真机路径

只需要针对现有验收没有覆盖的路径补验。

1. **备注文本渲染**：保存带有 HTML 标签形式文字的备注，刷新页面和触发选线通知，确认均逐字显示。
2. **配置读取失败**：保留已有三条绑定，模拟配置读取失败，确认 apply 返回失败且旧表仍在。
3. **缓存发布失败**：模拟 nft 成功、最终缓存移动失败，确认 UCI 与实际规则一致。
4. **单 WAN 延迟上线**：两条线路分别存在绑定，冷启动时只让一条先上线，随后恢复第二条，确认自动恢复。
5. **两条 WAN 均不可用**：确认用户能够得到准确状态，并按产品定义完成取消绑定。
6. **删除、commit、补偿失败**：分别验证错误响应、持久化配置及内核规则，不能只检查 RPC 的 `ok`。
7. **实际包内容**：检查最终 apk/ipk 内部文件清单、安装后的 rc.d 链接及卸载后的 nft 表状态。

这套插件的主路径设计已经比较清晰。发布前最需要收紧的是**失败时的状态一致性**，确保用户看到的配置、持久化配置和内核实际执行的规则始终能够相互解释。