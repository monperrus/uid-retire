#!/bin/bash
# Pass/fail checks of hooks/retire-uid and uid-retire-check against a throwaway /etc.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
HOOK=$repo/hooks/retire-uid
CHECK=$repo/uid-retire-check
pass=0
failn=0

ok() { echo "ok   $1"; pass=$((pass + 1)); }
ko() { echo "FAIL $1"; failn=$((failn + 1)); }
expect() { if eval "$2"; then ok "$1"; else ko "$1"; fi; }

setup() {
  T=$(mktemp -d)
  export UID_RETIRE_ETC=$T/etc UID_RETIRE_STATE=$T/state
  mkdir -p "$T/etc/shadow-maint/userdel-pre.d" "$T/etc/shadow-maint/groupdel-pre.d"
  cp "$HOOK" "$T/etc/shadow-maint/userdel-pre.d/"
  cp "$HOOK" "$T/etc/shadow-maint/groupdel-pre.d/"
  cat >"$T/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/bash
sysd:x:998:998::/:/usr/sbin/nologin
alice:x:1000:1000::/home/alice:/bin/bash
bob:x:1001:1001::/home/bob:/bin/bash
agents:x:1002:1002::/home/agents:/bin/bash
carol:x:1004:100::/home/carol:/bin/bash
EOF
  cat >"$T/etc/group" <<'EOF'
root:x:0:
users:x:100:
sysd:x:998:
alice:x:1000:
bob:x:1001:
agents:x:1002:
team:x:1005:
EOF
  printf 'UID_MIN\t\t\t 1000\nUID_MAX\t\t\t60000\nGID_MIN\t\t\t 1000\nGID_MAX\t\t\t60000\nUSERGROUPS_ENAB yes\n' >"$T/etc/login.defs"
  printf '#FIRST_UID=1000\n#LAST_UID=59999\n#FIRST_GID=1000\n#LAST_GID=59999\n' >"$T/etc/adduser.conf"
}
del() { ACTION=$1 SUBJECT=$2 "$HOOK"; }
val() { awk -v k="$1" '$1 == k { print $2 }' "$T/etc/login.defs"; }
conf() { awk -F= -v k="$1" '$1 == k { print $2 }' "$T/etc/adduser.conf"; }
# Output of the check; its exit code (1 on violations) must not fail the pipeline under pipefail.
check_out() { "$CHECK" || true; }

setup
expect "check passes on a fresh install" '"$CHECK" >/dev/null'
del userdel agents
expect "userdel: exit 0" '[ $? -eq 0 ]'
expect "userdel: uid and private gid recorded" 'grep -q "^uid 1002 agents " "$T/state/retired" && grep -q "^gid 1002 agents " "$T/state/retired"'
expect "userdel: UID_MIN and GID_MIN raised to 1003" '[ "$(val UID_MIN)" = 1003 ] && [ "$(val GID_MIN)" = 1003 ]'
expect "userdel: FIRST_UID/FIRST_GID set, comments kept" '[ "$(conf FIRST_UID)" = 1003 ] && [ "$(conf FIRST_GID)" = 1003 ] && grep -q "^#LAST_UID" "$T/etc/adduser.conf"'
expect "userdel: SYS_UID_MAX/SYS_GID_MAX pinned to 999 (unset, they would follow UID_MIN)" '[ "$(val SYS_UID_MAX)" = 999 ] && [ "$(val SYS_GID_MAX)" = 999 ]'
expect "userdel: other login.defs lines kept" 'grep -q "^USERGROUPS_ENAB yes" "$T/etc/login.defs" && [ "$(val UID_MAX)" = 60000 ]'
del userdel agents
expect "re-run: ledger not duplicated" '[ "$(wc -l <"$T/state/retired")" -eq 2 ]'
del userdel alice
expect "lower uid deleted: floor never lowered" '[ "$(val UID_MIN)" = 1003 ] && grep -q "^uid 1000 alice " "$T/state/retired"'
del userdel carol
expect "shared primary group (users) not retired" '! grep -q "^gid 100 " "$T/state/retired" && [ "$(val UID_MIN)" = 1005 ] && [ "$(val GID_MIN)" = 1003 ]'
before=$(md5sum "$T/etc/login.defs")
del userdel sysd
expect "system user: nothing recorded or changed" '! grep -q " sysd " "$T/state/retired" && [ "$(md5sum "$T/etc/login.defs")" = "$before" ]'
del userdel nosuchuser
expect "unknown user: exit 0" '[ $? -eq 0 ]'
del groupdel team
expect "groupdel: gid retired, GID_MIN 1006, UID_MIN untouched" '[ "$(val GID_MIN)" = 1006 ] && [ "$(val UID_MIN)" = 1005 ]'
expect "check passes while deleted names still exist (userdel refused after the hook)" '"$CHECK" >/dev/null'
echo "mallory:x:1002:1002::/home/mallory:/bin/bash" >>"$T/etc/passwd"
expect "check fails on a reused uid" 'check_out | grep -q "passwd entry mallory holds retired uid 1002 (was agents)"'
setup
del userdel agents
sed -i "s/^UID_MIN.*/UID_MIN 1000/" "$T/etc/login.defs"
expect "check fails when UID_MIN is lowered" 'check_out | grep -q "UID_MIN is 1000"'
rm "$T/etc/shadow-maint/groupdel-pre.d/retire-uid"
expect "check fails when a hook is missing" 'check_out | grep -q "hook missing"'
setup
printf 'SYS_UID_MAX\t\t  899\n' >>"$T/etc/login.defs"
del userdel agents
expect "an explicit SYS_UID_MAX is kept" '[ "$(val SYS_UID_MAX)" = 899 ] && [ "$(val SYS_GID_MAX)" = 999 ]'
setup
del userdel agents
sed -i "/^SYS_UID_MAX/d" "$T/etc/login.defs"
expect "check fails when SYS_UID_MAX, unset, follows UID_MIN onto a retired uid" 'check_out | grep -q "SYS_UID_MAX is 1002 (unset: UID_MIN - 1), reaching retired uid 1002"'
sed -i "s/^SYS_GID_MAX.*/SYS_GID_MAX 1500/" "$T/etc/login.defs"
expect "check fails when SYS_GID_MAX reaches a retired gid" 'check_out | grep -q "SYS_GID_MAX is 1500 in .*, reaching retired gid 1002"'
setup
(umask 077; del userdel agents)
expect "root umask 077: ledger still world-readable" '[ "$(stat -c %a "$T/state/retired")" = 644 ]'
setup
chmod 0640 "$T/etc/login.defs"
del userdel agents
expect "login.defs mode kept" '[ "$(stat -c %a "$T/etc/login.defs")" = 640 ]'
setup
chmod 0555 "$T/etc"
del userdel agents 2>/dev/null
rc=$?
chmod 0755 "$T/etc"
expect "unwritable /etc: non-zero exit (userdel aborts)" '[ $rc -ne 0 ]'
setup
rm "$T/etc/login.defs"
del userdel agents 2>/dev/null
expect "missing login.defs: non-zero exit" '[ $? -ne 0 ]'
SUBJECT=agents "$HOOK" 2>/dev/null
expect "no ACTION: non-zero exit" '[ $? -ne 0 ]'

echo "$pass passed, $failn failed"
[ "$failn" -eq 0 ]
