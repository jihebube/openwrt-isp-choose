#!/bin/sh
# SPDX-License-Identifier: LicenseRef-MITNC-1.0
# isp-choose build-host self test.
# This test never touches the production router or the host network stack.

set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TESTS="$ROOT/tests"
FIX="$TESTS/fixtures/base"
BACKEND="$ROOT/root/usr/libexec/rpcd/luci.isp-choose"
APPLY="$ROOT/root/usr/lib/isp-choose/apply.sh"
VIEW="$ROOT/htdocs/luci-static/resources/view/isp-choose/devices.js"
TMP="$TESTS/tmp/selftest.$$"
PASS=0
FAIL=0

rm -rf "$TMP"
mkdir -p "$TMP"

export TMPDIR="$TMP"
export PATH="$TESTS/mock:$TESTS/lib:$PATH"
export JSHN_SH="$TESTS/lib/jshn.sh"
export UCI="$TESTS/mock/uci"
export IP="$TESTS/mock/ip"
export ISPCHOOSE_APPLY="$APPLY"
export NFT="$TESTS/mock/nft"
export ISPCHOOSE_LEASES="$FIX/dhcp.leases"
export ISPCHOOSE_NFT_FILE="$TMP/isp-choose.nft"
export ISPCHOOSE_LOCK="$TMP/isp-choose.lock"
export DEVPTEST_NFT_APPLIED="$TMP/nft.applied"
export DEVPTEST_NFT_LOG="$TMP/nft.log"
export DEVPTEST_IP_RULE="$FIX/ip-rule"
export DEVPTEST_ROUTE_DIR="$FIX/route"
export DEVPTEST_NEIGH="$FIX/ip-neigh"
export DEVPTEST_UCI_DIR="$TMP/case"
export ISPCHOOSE_DEBUG_KEEP=0

cleanup() { [ "${ISPCHOOSE_DEBUG_KEEP:-0}" = "1" ] || rm -rf "$TMP"; rmdir "$TESTS/tmp" 2>/dev/null || true; }
trap cleanup EXIT

pass() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$1"; }
section() { printf '\n===== %s =====\n' "$1"; }

new_case() {
	CASE="$TMP/$1"
	rm -rf "$CASE"
	mkdir -p "$CASE"
	cp "$FIX/dhcp" "$FIX/network" "$FIX/mwan3" "$FIX/isp-choose" "$CASE/"
	export DEVPTEST_UCI_DIR="$CASE"
	rm -f "$TMP/isp-choose.nft" "$TMP/nft.applied" "$TMP/nft.log"
	unset DEVPTEST_NFT_FAIL 2>/dev/null || true
}

run_list() {
	out=$1
	# rpcd exec protocol: "list" prints the method signature table, the
	# business JSON is produced by "call list".
	busybox sh "$BACKEND" call list >"$out" 2>"$out.err"
	rc=$?
	printf 'backend list exit=%s\n' "$rc"
	if [ -s "$out.err" ]; then
		printf '%s\n' '--- backend stderr ---'
		cat "$out.err"
	fi
	return "$rc"
}

run_call() {
	method=$1
	input=$2
	out=$3
	printf '%s\n' "$input" | busybox sh "$BACKEND" call "$method" >"$out" 2>"$out.err"
	rc=$?
	printf 'backend call %s exit=%s\n' "$method" "$rc"
	if [ -s "$out.err" ]; then
		printf '%s\n' '--- backend stderr ---'
		cat "$out.err"
	fi
	return "$rc"
}

printf 'isp-choose selftest\n'
printf 'root=%s\n' "$ROOT"
printf 'tmp=%s\n' "$TMP"
printf 'nft=%s\n' "$(/usr/sbin/nft --version 2>&1 | head -n 1)"
printf 'busybox=%s\n' "$(busybox 2>&1 | head -n 1)"

# ---------------------------------------------------------------- test 0
section '0. rpcd exec protocol: list returns method signatures'
new_case t0
busybox sh "$BACKEND" list >"$TMP/t0.json" 2>"$TMP/t0.err"
rc=$?
printf 'backend list exit=%s\n' "$rc"
cat "$TMP/t0.json"
[ -s "$TMP/t0.err" ] && { printf '%s\n' '--- backend stderr ---'; cat "$TMP/t0.err"; }
perl -MJSON::PP -0777 -e '
	my $j = decode_json(<>);
	die "list output is not an object\n" unless ref $j eq "HASH";
	for my $m (qw(list set_line set_note)) {
		die "method $m missing from signature table\n" unless exists $j->{$m};
	}
	die "list signature is not an empty object\n" unless ref $j->{list} eq "HASH" && !keys %{$j->{list}};
	for my $k (qw(mac line expect note_opt)) {
		die "set_line signature lacks $k\n" unless exists $j->{set_line}{$k};
	}
	print "ok: list advertises list/set_line/set_note; data is on call list\n";
' "$TMP/t0.json" >"$TMP/t0.check" 2>&1
crc=$?
cat "$TMP/t0.check"
[ "$rc" -eq 0 ] && [ "$crc" -eq 0 ] && pass 'rpcd list method signature table' || fail 'rpcd list method signature table'

# ---------------------------------------------------------------- test 1
section '1. uppercase static lease + lowercase dynamic lease merge'
new_case t1
if run_list "$TMP/t1.json"; then
	perl -MJSON::PP -0777 -e '
		my $j = decode_json(<>);
		my @d = grep { $_->{mac} eq "02:00:00:00:00:0a" } @{$j->{devices}};
		die "expected one 0a row, got ".scalar(@d)."\n" unless @d == 1;
		my %s = map { $_ => 1 } @{$d[0]{src}};
		die "static and lease not merged\n" unless $s{static} && $s{lease};
		die "expected one extra IP\n" unless $d[0]{ip_extra} == 1;
		die "wrong hostname\n" unless $d[0]{hostname} eq "dev-a";
		print "ok: single 0a row, src=static+lease, ip_extra=1\n";
	' "$TMP/t1.json" >"$TMP/t1.check" 2>&1
	rc=$?
	cat "$TMP/t1.check"
	[ "$rc" -eq 0 ] && pass 'uppercase/lowercase lease merge' || fail 'uppercase/lowercase lease merge'
else
	fail 'uppercase/lowercase lease merge (backend failed)'
fi

# ---------------------------------------------------------------- test 2
section '2. one static host with two list mac values expands to two rows'
new_case t2
if run_list "$TMP/t2.json"; then
	perl -MJSON::PP -0777 -e '
		my $j = decode_json(<>);
		my @d = grep { $_->{hostname} eq "dev-b" } @{$j->{devices}};
		die "expected two dev-b rows, got ".scalar(@d)."\n" unless @d == 2;
		my $m = join(",", sort map { $_->{mac} } @d);
		die "wrong MACs: $m\n" unless $m eq "02:00:00:00:00:0b,02:00:00:00:00:0c";
		print "ok: dev-b expanded to 0b and 0c\n";
	' "$TMP/t2.json" >"$TMP/t2.check" 2>&1
	rc=$?
	cat "$TMP/t2.check"
	[ "$rc" -eq 0 ] && pass 'list mac expansion' || fail 'list mac expansion'
else
	fail 'list mac expansion (backend failed)'
fi

# ---------------------------------------------------------------- test 3
section '3. hostname=* becomes an em dash'
new_case t3
if run_list "$TMP/t3.json"; then
	perl -MJSON::PP -0777 -e '
		my $j = decode_json(<>);
		my @d = grep { $_->{mac} eq "02:00:00:00:00:0d" } @{$j->{devices}};
		die "expected one 0d row\n" unless @d == 1;
		die "hostname is not em dash\n" unless $d[0]{hostname} eq "\x{2014}";
		print "ok: hostname is em dash\n";
	' "$TMP/t3.json" >"$TMP/t3.check" 2>&1
	rc=$?
	cat "$TMP/t3.check"
	[ "$rc" -eq 0 ] && pass 'star hostname' || fail 'star hostname'
else
	fail 'star hostname (backend failed)'
fi

# ---------------------------------------------------------------- test 4
section '4. DHCPv6 DUID is not treated as a MAC'
new_case t4
if run_list "$TMP/t4.json"; then
	perl -MJSON::PP -0777 -e '
		my $j = decode_json(<>);
		for my $d (@{$j->{devices}}) {
			die "DUID leaked as MAC: $d->{mac}\n" if $d->{mac} =~ /^ff:8d/;
			die "bad MAC length: $d->{mac}\n" unless length($d->{mac}) == 17;
		}
		my @d = grep { $_->{mac} eq "02:00:00:00:00:0f" } @{$j->{devices}};
		die "lease row 0f missing\n" unless @d == 1;
		print "ok: DUID skipped, lease row retained\n";
	' "$TMP/t4.json" >"$TMP/t4.check" 2>&1
	rc=$?
	cat "$TMP/t4.check"
	[ "$rc" -eq 0 ] && pass 'DUID filtering' || fail 'DUID filtering'
else
	fail 'DUID filtering (backend failed)'
fi

# ---------------------------------------------------------------- test 5
section '5. a neighbor-only device (static IP, no DHCP) is listed'
new_case t5
if run_list "$TMP/t5.json"; then
	perl -MJSON::PP -0777 -e '
		my $j = decode_json(<>);
		my @d = grep { $_->{mac} eq "02:00:00:00:00:20" } @{$j->{devices}};
		die "neighbor-only row missing\n" unless @d == 1;
		my %s = map { $_ => 1 } @{$d[0]{src}};
		die "neigh source missing\n" unless $s{neigh};
		die "wrong IP\n" unless $d[0]{ip} eq "192.168.50.20";
		die "not online\n" unless $d[0]{online} == 1;
		print "ok: neighbor-only 20 listed as online\n";
	' "$TMP/t5.json" >"$TMP/t5.check" 2>&1
	rc=$?
	cat "$TMP/t5.check"
	[ "$rc" -eq 0 ] && pass 'neighbor-only device' || fail 'neighbor-only device'
else
	fail 'neighbor-only device (backend failed)'
fi

# ---------------------------------------------------------------- test 5b
section '5b. neighbor states: DELAY/PROBE online, STALE offline, lease wins'
new_case t5b
check_online() {
	mac=$1
	want=$2
	label=$3
	perl -MJSON::PP -0777 -e '
		my ($file, $mac, $want) = @ARGV;
		open my $fh, "<", $file or die "open $file: $!\n";
		local $/;
		my $j = decode_json(<$fh>);
		my ($d) = grep { $_->{mac} eq $mac } @{$j->{devices}};
		die "$mac row missing\n" unless $d;
		die "$mac online=$d->{online}, want $want\n" unless $d->{online} == $want;
		print "ok: $mac online=$want\n";
	' "$TMP/t5b.json" "$mac" "$want" >"$TMP/t5b.check" 2>&1
	rc=$?
	cat "$TMP/t5b.check"
	[ "$rc" -eq 0 ] && pass "$label" || fail "$label"
}
if run_list "$TMP/t5b.json"; then
	check_online 02:00:00:00:00:40 1 'DELAY neighbor counts as online'
	check_online 02:00:00:00:00:41 1 'PROBE neighbor counts as online'
	check_online 02:00:00:00:00:42 0 'STALE neighbor stays offline'
	check_online 02:00:00:00:00:0f 1 'valid DHCP lease wins over STALE'
else
	fail 'neighbor state mapping (backend failed)'
fi

# ---------------------------------------------------------------- test 6
section '6. Chinese + double quote + backslash note survives JSON'
new_case t6
if run_list "$TMP/t6.json"; then
	perl -MJSON::PP -0777 -e '
		use utf8;
		my $j = decode_json(<>);
		my @d = grep { $_->{mac} eq "02:00:00:00:00:0a" } @{$j->{devices}};
		die "0a row missing\n" unless @d == 1;
		my $want = "客厅\"电视\"\\测试";
		die "note mismatch\n" unless $d[0]{note} eq $want;
		print "ok: literal note survived list JSON\n";
	' "$TMP/t6.json" >"$TMP/t6.check" 2>&1
	rc=$?
	cat "$TMP/t6.check"
	[ "$rc" -eq 0 ] && pass 'note escaping in list' || fail 'note escaping in list'

	run_call set_note '{"mac":"02:00:00:00:00:0b","note":"书房\"NAS\"\\备份"}' "$TMP/t6-set.json" >/dev/null 2>&1
	rc_call=$?
	cat "$TMP/t6-set.json"
	perl -MJSON::PP -0777 -e '
		use utf8;
		my $j = decode_json(<>);
		die "set_note failed\n" unless $j->{ok} == 1;
		die "set_note note mismatch\n" unless $j->{note} eq "书房\"NAS\"\\备份";
		print "ok: set_note returned the same literal note\n";
	' "$TMP/t6-set.json" >"$TMP/t6-set.check" 2>&1
	rc=$?
	cat "$TMP/t6-set.check"
	[ "$rc_call" -eq 0 ] && [ "$rc" -eq 0 ] && pass 'note escaping in set_note' || fail 'note escaping in set_note'

	run_list "$TMP/t6b.json" >/dev/null 2>&1
	perl -MJSON::PP -0777 -e '
		use utf8;
		my $j = decode_json(<>);
		my @d = grep { $_->{mac} eq "02:00:00:00:00:0b" } @{$j->{devices}};
		die "0b row missing\n" unless @d == 1;
		die "persisted note mismatch\n" unless $d[0]{note} eq "书房\"NAS\"\\备份";
		print "ok: note persisted through UCI\n";
	' "$TMP/t6b.json" >"$TMP/t6b.check" 2>&1
	rc=$?
	cat "$TMP/t6b.check"
	[ "$rc" -eq 0 ] && pass 'note persisted' || fail 'note persisted'
else
	fail 'note escaping (backend failed)'
fi

# ---------------------------------------------------------------- test 7
section '7. same hostname on two MACs sets multi_name_warn=1 on both'
new_case t7
if run_list "$TMP/t7.json"; then
	perl -MJSON::PP -0777 -e '
		my $j = decode_json(<>);
		my @d = grep { $_->{hostname} eq "dev-b" } @{$j->{devices}};
		die "expected two dev-b rows\n" unless @d == 2;
		for my $d (@d) {
			die "multi_name_warn not set for $d->{mac}\n" unless $d->{multi_name_warn} == 1;
		}
		print "ok: both dev-b rows warn\n";
	' "$TMP/t7.json" >"$TMP/t7.check" 2>&1
	rc=$?
	cat "$TMP/t7.check"
	[ "$rc" -eq 0 ] && pass 'duplicate hostname warning' || fail 'duplicate hostname warning'
else
	fail 'duplicate hostname warning (backend failed)'
fi

# ---------------------------------------------------------------- test 8
section '8. detect_lines() reverses ip rule -> route table -> network section'
new_case t8
printf '%s\n' 'wan|0x100|1|pppoe-wan1' 'wan2|0x200|2|pppoe-wan2' >"$TMP/t8.expected"
busybox sh "$APPLY" detect >"$TMP/t8.out" 2>"$TMP/t8.err"
rc=$?
printf 'detect exit=%s\n' "$rc"
cat "$TMP/t8.out"
[ -s "$TMP/t8.err" ] && { printf '%s\n' '--- detect stderr ---'; cat "$TMP/t8.err"; }
diff -u "$TMP/t8.expected" "$TMP/t8.out" >"$TMP/t8.diff" 2>&1
drc=$?
cat "$TMP/t8.diff"
[ "$rc" -eq 0 ] && [ "$drc" -eq 0 ] && pass 'detect_lines four-tuples' || fail 'detect_lines four-tuples'
busybox sh "$APPLY" mask >"$TMP/t8.mask" 2>&1
printf 'mask: '; cat "$TMP/t8.mask"
[ "$(cat "$TMP/t8.mask")" = "0x00003f00|uci" ] && pass 'mask reverse lookup' || fail 'mask reverse lookup'

# ---------------------------------------------------------------- test 9
section '9. broken lookup chain omits a line; total failure refuses apply'
new_case t9
DEVPTEST_IP_RULE="$FIX/ip-rule-missing" busybox sh "$APPLY" detect >"$TMP/t9a.out" 2>"$TMP/t9a.err"
rc=$?
printf 'partial detect exit=%s\n' "$rc"
cat "$TMP/t9a.out"
[ -s "$TMP/t9a.err" ] && { printf '%s\n' '--- partial stderr ---'; cat "$TMP/t9a.err"; }
if [ "$rc" -eq 0 ] && [ "$(cat "$TMP/t9a.out")" = "wan|0x100|1|pppoe-wan1" ]; then
	pass 'missing rule removes only that line'
else
	fail 'missing rule removes only that line'
fi

rm -f "$TMP/t9-no.nft" "$TMP/t9.applied"
DEVPTEST_IP_RULE="$FIX/ip-rule-empty" DEVPTEST_NFT_APPLIED="$TMP/t9.applied" \
	ISPCHOOSE_NFT_FILE="$TMP/t9-no.nft" ISPCHOOSE_LOCK="$TMP/t9.lock" \
	busybox sh "$APPLY" apply >"$TMP/t9b.out" 2>"$TMP/t9b.err"
rc=$?
printf 'all-lines-missing apply exit=%s\n' "$rc"
printf '%s\n' '--- apply stdout ---'; cat "$TMP/t9b.out"
printf '%s\n' '--- apply stderr ---'; cat "$TMP/t9b.err"
if [ "$rc" -ne 0 ] && [ ! -e "$TMP/t9-no.nft" ]; then
	pass 'all lines missing: apply fails and writes no nft file'
else
	fail 'all lines missing: apply fails and writes no nft file'
fi

# ---------------------------------------------------------------- test 10
section '10. nft generator: 3 bindings, both marks and MMX_DEFAULT bypass'
new_case t10
cp "$FIX/isp-choose3" "$CASE/isp-choose"
rm -f "$TMP/t10.nft" "$TMP/t10.applied"
ISPCHOOSE_NFT_FILE="$TMP/t10.nft" DEVPTEST_NFT_APPLIED="$TMP/t10.applied" \
	busybox sh "$APPLY" generate >"$TMP/t10.out" 2>"$TMP/t10.err"
rc=$?
printf 'generate exit=%s\n' "$rc"
[ -s "$TMP/t10.err" ] && { printf '%s\n' '--- generate stderr ---'; cat "$TMP/t10.err"; }
printf '%s\n' '--- generated ruleset ---'
cat "$TMP/t10.nft"
c1=$(grep -c 'ether saddr' "$TMP/t10.nft")
c2=$(grep -c 'ether saddr .*meta mark set .*ct mark set' "$TMP/t10.nft")
c3=$(grep -c 'meta mark & 0x00003f00 == 0x00003f00 return' "$TMP/t10.nft")
printf 'ether saddr count=%s, both-mark rules=%s, default-bypass=%s\n' "$c1" "$c2" "$c3"
if [ "$rc" -eq 0 ] && [ "$c1" = "3" ] && [ "$c2" = "3" ] && [ "$c3" = "1" ]; then
	pass 'nft rule count and both marks'
else
	fail 'nft rule count and both marks'
fi

printf '%s\n' '--- nft dry-run through test wrapper ---'
TMPDIR="$TMP" "$TESTS/mock/nft" -c -f "$TMP/t10.nft" >"$TMP/t10.nft.out" 2>"$TMP/t10.nft.err"
nrc=$?
printf 'wrapper nft -c exit=%s\n' "$nrc"
cat "$TMP/t10.nft.out"
cat "$TMP/t10.nft.err"
[ "$nrc" -eq 0 ] && pass 'nft -c dry run' || fail 'nft -c dry run'

printf '%s\n' '--- direct nft -c attempt (build-host sandbox) ---'
/usr/sbin/nft -c -f "$TMP/t10.nft" >"$TMP/t10.direct.out" 2>"$TMP/t10.direct.err"
drc=$?
printf 'direct nft -c exit=%s\n' "$drc"
cat "$TMP/t10.direct.out"
cat "$TMP/t10.direct.err"
if [ "$drc" -ne 0 ] && grep -q 'cache initialization failed' "$TMP/t10.direct.err"; then
	printf '%s\n' '[ENV] direct nft -c is blocked by this sandbox (no CAP_NET_ADMIN/netlink);'
	printf '%s\n' '[ENV] the wrapper above still runs the real nft parser and rejects syntax errors.'
fi

# ---------------------------------------------------------------- test 11
section '11. set_line/set_note atomic UCI + nft + conflict/rollback'
new_case t11
cp "$CASE/mwan3" "$TMP/t11.mwan3.before"
cp "$CASE/dhcp" "$TMP/t11.dhcp.before"
run_call set_line '{"mac":"02:00:00:00:00:0b","line":"wan","expect":"none"}' "$TMP/t11-line.json"
cat "$TMP/t11-line.json"
perl -MJSON::PP -0777 -e '
	my $j=decode_json(<>);
	die "not ok\n" unless $j->{ok} == 1;
	die "not applied\n" unless $j->{applied} == 1;
	die "wrong line\n" unless $j->{line} eq "wan";
	print "ok: set_line applied\n";
' "$TMP/t11-line.json" >"$TMP/t11-line.check" 2>&1
rc=$?
cat "$TMP/t11-line.check"
[ "$rc" -eq 0 ] && pass 'set_line success' || fail 'set_line success'
line=$(UCI="$TESTS/mock/uci" DEVPTEST_UCI_DIR="$CASE" "$TESTS/mock/uci" -q get isp-choose.d_02000000000b.line 2>/dev/null)
printf 'persisted 0b line=%s\n' "$line"
[ "$line" = "wan" ] && pass 'set_line persisted to isp-choose UCI' || fail 'set_line persisted to isp-choose UCI'
grep -q '02:00:00:00:00:0b' "$TMP/nft.applied" && pass 'set_line generated nft for MAC' || fail 'set_line generated nft for MAC'
cmp -s "$CASE/mwan3" "$TMP/t11.mwan3.before" && cmp -s "$CASE/dhcp" "$TMP/t11.dhcp.before" \
	&& pass 'mwan3/dhcp UCI untouched' || fail 'mwan3/dhcp UCI untouched'

run_call set_line '{"mac":"02:00:00:00:00:0b","line":"wan2","expect":"wan2"}' "$TMP/t11-conflict.json"
cat "$TMP/t11-conflict.json"
perl -MJSON::PP -0777 -e '
	my $j=decode_json(<>);
	die "expected conflict\n" unless $j->{ok} == 0 && $j->{err} eq "conflict";
	print "ok: conflict reported\n";
' "$TMP/t11-conflict.json" >"$TMP/t11-conflict.check" 2>&1
rc=$?
cat "$TMP/t11-conflict.check"
[ "$rc" -eq 0 ] && pass 'optimistic conflict' || fail 'optimistic conflict'

run_call set_line '{"mac":"02:00:00:00:00:0b","line":"none","expect":"wan"}' "$TMP/t11-unpin.json"
cat "$TMP/t11-unpin.json"
line=$(UCI="$TESTS/mock/uci" DEVPTEST_UCI_DIR="$CASE" "$TESTS/mock/uci" -q get isp-choose.d_02000000000b.line 2>/dev/null)
printf 'after unpin 0b line=[%s]\n' "$line"
[ -z "$line" ] && pass 'unpin removes line option' || fail 'unpin removes line option'

export DEVPTEST_NFT_FAIL=1
run_call set_line '{"mac":"02:00:00:00:00:0c","line":"wan2","expect":"none"}' "$TMP/t11-fail.json"
unset DEVPTEST_NFT_FAIL
cat "$TMP/t11-fail.json"
perl -MJSON::PP -0777 -e '
	my $j=decode_json(<>);
	die "expected failure\n" unless $j->{ok} == 0;
	die "expected apply_failed\n" unless $j->{err} eq "apply_failed";
	print "ok: apply failure surfaced\n";
' "$TMP/t11-fail.json" >"$TMP/t11-fail.check" 2>&1
rc=$?
cat "$TMP/t11-fail.check"
line=$(UCI="$TESTS/mock/uci" DEVPTEST_UCI_DIR="$CASE" "$TESTS/mock/uci" -q get isp-choose.d_02000000000c.line 2>/dev/null)
printf 'after failed apply 0c line=[%s]\n' "$line"
[ "$rc" -eq 0 ] && [ -z "$line" ] && pass 'failed apply rolls back UCI' || fail 'failed apply rolls back UCI'

# ---------------------------------------------------------------- test 12
section '12. syntax and JSON file checks'
for f in "$ROOT/root/usr/libexec/rpcd/luci.isp-choose" \
	"$ROOT/root/usr/lib/isp-choose/apply.sh" \
	"$ROOT/root/etc/init.d/isp-choose" \
	"$TESTS/mock/uci" "$TESTS/mock/ip" "$TESTS/mock/nft" \
	"$TESTS/lib/jshn" "$TESTS/lib/jshn.sh" "$TESTS/selftest.sh"; do
	if busybox sh -n "$f"; then
		printf '[PASS] sh -n %s\n' "${f#$ROOT/}"
		PASS=$((PASS + 1))
	else
		printf '[FAIL] sh -n %s\n' "${f#$ROOT/}"
		FAIL=$((FAIL + 1))
	fi
done
for f in "$ROOT/root/usr/share/luci/menu.d/isp-choose.json" \
	"$ROOT/root/usr/share/rpcd/acl.d/isp-choose.json"; do
	if perl -MJSON::PP -0777 -e 'decode_json(<>);' "$f"; then
		printf '[PASS] JSON %s\n' "${f#$ROOT/}"
		PASS=$((PASS + 1))
	else
		printf '[FAIL] JSON %s\n' "${f#$ROOT/}"
		FAIL=$((FAIL + 1))
	fi
done

# ---------------------------------------------------------------- test 12b
section '12b. packaging: rc.d symlinks in install, prerm clears before deleting'
if grep -q 'rc\.d/S99isp-choose' "$ROOT/Makefile" && \
	grep -q 'rc\.d/K10isp-choose' "$ROOT/Makefile" && \
	grep -q '\.\./init\.d/isp-choose' "$ROOT/Makefile"; then
	printf 'ok: Makefile installs ../init.d/isp-choose as S99isp-choose and K10isp-choose\n'
	pass 'Makefile rc.d enable/disable symlinks'
else
	printf 'Makefile does not install rc.d/S99isp-choose and K10isp-choose\n'
	fail 'Makefile rc.d enable/disable symlinks'
fi
clear_line=$(grep -n 'apply\.sh clear' "$ROOT/Makefile" | head -n 1 | cut -d: -f1)
delete_line=$(grep -n 'nft delete table inet isp-choose' "$ROOT/Makefile" | head -n 1 | cut -d: -f1)
printf 'prerm: apply.sh clear at line %s, nft delete at line %s\n' "${clear_line:-none}" "${delete_line:-none}"
if [ -n "$clear_line" ] && [ -n "$delete_line" ] && [ "$clear_line" -lt "$delete_line" ]; then
	pass 'prerm clears nft table before deleting it'
else
	fail 'prerm clears nft table before deleting it'
fi

# ---------------------------------------------------------------- test 12c
section '12c. LuCI view suppresses the page actions footer'
if command -v node >/dev/null 2>&1; then
	node - "$VIEW" >"$TMP/t12c.out" 2>&1 <<'NODE'
const fs = require('fs');
const src = fs.readFileSync(process.argv[2], 'utf8');
const view = new Function('view', 'rpc', 'ui', 'E', '_', src)(
	{ extend: o => o },
	{ declare: () => function() {} },
	{ addNotification: () => {} },
	() => ({}),
	s => s
);
const bad = ['handleSaveApply', 'handleSave', 'handleReset'].filter(k => view[k] !== null);
if (bad.length) {
	console.error('handlers not null: ' + bad.join(', '));
	process.exit(1);
}
if (typeof view.render !== 'function' || typeof view.load !== 'function') {
	console.error('load/render missing');
	process.exit(1);
}
// Minimal DOM + the exact gate from luci.js addFooter():
// the footer div is only created when one of the three handlers is truthy.
class El {
	constructor(tag, attrs) { this.tag = tag; this.attrs = attrs || {}; this.children = []; }
	appendChild(c) { this.children.push(c); return c; }
	querySelector(sel) {
		const cls = sel[0] === '.' ? sel.slice(1) : null;
		if (cls && String(this.attrs.class || '').split(/\s+/).includes(cls))
			return this;
		for (const c of this.children) {
			const r = c.querySelector(sel);
			if (r)
				return r;
		}
		return null;
	}
}
const root = new El('#view');
const footer = new El('#fragment');
if (view.handleSaveApply || view.handleSave || view.handleReset)
	footer.appendChild(new El('div', { 'class': 'cbi-page-actions' }));
root.appendChild(footer);
if (root.querySelector('.cbi-page-actions') !== null) {
	console.error('querySelector(.cbi-page-actions) is not null');
	process.exit(1);
}
console.log("ok: handleSaveApply/handleSave/handleReset are null; querySelector('.cbi-page-actions') === null");
NODE
	rc=$?
	cat "$TMP/t12c.out"
	[ "$rc" -eq 0 ] && pass 'view declares null save/apply/reset handlers' || fail 'view declares null save/apply/reset handlers'
else
	printf '%s\n' '[ENV] node not found; skipping view handler check'
fi

section '13. release regression checks'
if perl -0777 -ne 'exit 1 if /E\([^,]+,\s*\{[^}]*\},\s*(?:msg|d\.|txt|state\.|String\()/s' "$VIEW"; then
	pass 'dynamic LuCI text has no direct string arguments'
else
	fail 'dynamic LuCI text has no direct string arguments'
fi

new_case errors
cat >"$TMP/uci-fault" <<'EOF'
#!/bin/sh
case "$*" in
	"show isp-choose"|"-q delete isp-choose.d_02000000000a.line") exit 1 ;;
esac
exec "$REAL_UCI" "$@"
EOF
chmod +x "$TMP/uci-fault"
export REAL_UCI="$UCI"
if ! UCI="$TMP/uci-fault" busybox sh "$APPLY" apply 2>"$TMP/error" &&
	grep -q 'uci show isp-choose failed' "$TMP/error" && [ ! -e "$ISPCHOOSE_NFT_FILE" ] && [ ! -e "$DEVPTEST_NFT_APPLIED" ]; then
	pass 'uci show failure prevents loading and caching'
else
	fail 'uci show failure prevents loading and caching'
fi
UCI="$TMP/uci-fault" run_call set_line '{"mac":"02:00:00:00:00:0a","line":"none","expect":"wan"}' "$TMP/unpin.json"
cat "$TMP/unpin.json"
if perl -MJSON::PP -0777 -e 'my $j=decode_json(<>); die unless $j->{ok} == 0 && $j->{err} eq "uci_failed"' "$TMP/unpin.json" &&
	[ "$("$UCI" get isp-choose.d_02000000000a.line)" = wan ] && [ ! -e "$DEVPTEST_NFT_APPLIED" ]; then
	pass 'unpin delete failure returns RPC error and preserves binding'
else
	fail 'unpin delete failure returns RPC error and preserves binding'
fi
sed -i '/option mac/d' "$CASE/isp-choose"
if ! busybox sh "$APPLY" apply && [ ! -e "$ISPCHOOSE_NFT_FILE" ] && [ ! -e "$DEVPTEST_NFT_APPLIED" ]; then
	pass 'line without MAC rejected'
else
	fail 'line without MAC rejected'
fi
sed -i '/^config device/,$d' "$CASE/isp-choose"
if busybox sh "$APPLY" apply && [ -s "$DEVPTEST_NFT_APPLIED" ] && ! grep -q 'ether saddr' "$ISPCHOOSE_NFT_FILE"; then
	pass 'zero devices loads an empty table'
else
	fail 'zero devices loads an empty table'
fi

new_case cache
printf '#!/bin/sh\nexit 1\n' >"$TMP/mv"
chmod +x "$TMP/mv"
PATH="$TMP:$PATH" busybox sh "$APPLY" apply >"$TMP/cache.log" 2>&1
rc=$?
cat "$TMP/cache.log"
if [ "$rc" = 0 ] && grep -q warn "$TMP/cache.log" && [ -s "$DEVPTEST_NFT_APPLIED" ] &&
	[ -z "$(find "$TMP" -name 'isp-choose.nft.tmp.*')" ]; then
	pass 'cache rename failure after load warns, cleans up and succeeds'
else
	fail 'cache rename failure after load warns, cleans up and succeeds'
fi

cat >"$TMP/mv" <<'EOF'
#!/bin/sh
[ "$2" = "$ISPCHOOSE_NFT_FILE" ] && exit 1
exec /bin/mv "$@"
EOF
PATH="$TMP:$PATH" run_call set_line '{"mac":"02:00:00:00:00:0b","line":"wan","expect":"none"}' "$TMP/cache.json"
if perl -MJSON::PP -0777 -e 'my $j=decode_json(<>); die unless $j->{ok} && $j->{applied}' "$TMP/cache.json" &&
	grep -q 'isp-choose: warn:' "$TMP/cache.json.err" && grep -q '02:00:00:00:00:0b' "$DEVPTEST_NFT_APPLIED" &&
	[ "$("$UCI" get isp-choose.d_02000000000b.line)" = wan ]; then
	pass 'cache failure preserves RPC success and committed line'
else
	fail 'cache failure preserves RPC success and committed line'
fi

new_case clear
cat >"$TMP/nft-delete" <<'EOF'
#!/bin/sh
case "$*" in
	'delete table inet isp-choose') echo 'mock delete failed' >&2; exit 1 ;;
	'list tables') echo "table inet $TABLE" ;;
	*) exit 1 ;;
esac
EOF
chmod +x "$TMP/nft-delete"
touch "$ISPCHOOSE_NFT_FILE"
if TABLE=other NFT="$TMP/nft-delete" busybox sh "$APPLY" clear && [ ! -e "$ISPCHOOSE_NFT_FILE" ]; then
	pass 'confirmed absent table clears successfully'
else
	fail 'confirmed absent table clears successfully'
fi
sed -i "s/enabled '1'/enabled '0'/" "$CASE/isp-choose"
touch "$ISPCHOOSE_NFT_FILE"
if ! TABLE=isp-choose NFT="$TMP/nft-delete" busybox sh "$APPLY" clear &&
	! TABLE=isp-choose NFT="$TMP/nft-delete" busybox sh "$APPLY" apply && [ -e "$ISPCHOOSE_NFT_FILE" ]; then
	pass 'clear and disabled apply propagate delete failure'
else
	fail 'clear and disabled apply propagate delete failure'
fi
run_call set_line '{"mac":"02:00:00:00:00:0b","line":"wan","expect":"none"}' "$TMP/disabled.json"
cat "$TMP/disabled.json"
if perl -MJSON::PP -0777 -e 'use utf8; my $j=decode_json(<>); die unless $j->{ok} && defined $j->{applied} && !$j->{applied} && $j->{msg} eq "已保存，插件当前处于停用状态，启用后生效"' "$TMP/disabled.json" &&
	[ "$("$UCI" get isp-choose.d_02000000000b.line)" = wan ] && [ ! -e "$DEVPTEST_NFT_APPLIED" ] &&
	grep -q 'if (!res.applied)' "$VIEW"; then
	pass 'disabled save persists and reports applied=0 with toast message'
else
	fail 'disabled save persists and reports applied=0 with toast message'
fi

# Exercise only the install recipe, using host equivalents of SDK macros.
mkdir -p "$TMP/sdk"
touch "$TMP/sdk/rules.mk" "$TMP/sdk/package.mk"
cat >"$TMP/install.mk" <<'EOF'
INSTALL_DIR = install -d
INSTALL_BIN = install -m755
INSTALL_CONF = install -m600
INSTALL_DATA = install -m644
LN = ln -sf
include Makefile
stage:
	$(call Package/isp-choose/install,$(DEST))
	@test "$(Package/isp-choose/conffiles)" = /etc/config/isp-choose
EOF
dest="$TMP/stage"
if make -s -C "$ROOT" -f "$TMP/install.mk" TOPDIR="$TMP/sdk" INCLUDE_DIR="$TMP/sdk" DEST="$dest" stage &&
	[ -x "$dest/usr/lib/isp-choose/apply.sh" ] && [ -x "$dest/etc/init.d/isp-choose" ] &&
	[ -x "$dest/usr/libexec/rpcd/luci.isp-choose" ] && [ -f "$dest/etc/config/isp-choose" ] &&
	[ "$(readlink "$dest/etc/rc.d/S99isp-choose")" = ../init.d/isp-choose ] &&
	[ "$(readlink "$dest/etc/rc.d/K10isp-choose")" = ../init.d/isp-choose ] &&
	cmp "$VIEW" "$dest/www/luci-static/resources/view/isp-choose/devices.js"; then
	pass 'install recipe stages executables, view, rc links and conffiles'
else
	fail 'install recipe stages executables, view, rc links and conffiles'
fi

printf '\n===== SUMMARY =====\n'
printf 'PASS=%s FAIL=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
