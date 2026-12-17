#!/bin/bash
# install.sh: install retire-uid on this host (run as root). Copies the hook (root-owned copies,
# never links into a user-writable checkout) into /etc/shadow-maint/{userdel,groupdel}-pre.d,
# the check into /usr/local/sbin, creates the ledger directory, then runs the check.
# --dry-run prints the actions without doing them.
set -euo pipefail
umask 022

here=$(cd "$(dirname "$0")" && pwd)
DRY=0
[ "${1:-}" = --dry-run ] && DRY=1

act() {
  echo "+ $*"
  [ "$DRY" = 1 ] || "$@"
}

[ "$DRY" = 1 ] || [ "$(id -u)" = 0 ] || { echo "install.sh: run as root" >&2; exit 1; }
userdel_version=$(dpkg-query -W -f='${Version}' passwd)
dpkg --compare-versions "$userdel_version" ge 1:4.10 || { echo "install.sh: passwd $userdel_version has no userdel-pre.d (needs shadow >= 4.10)" >&2; exit 1; }

act install -d -m 0755 -o root -g root /etc/shadow-maint
for dir in userdel-pre.d groupdel-pre.d; do
  act install -d -m 0755 -o root -g root "/etc/shadow-maint/$dir"
  act install -m 0755 -o root -g root "$here/hooks/retire-uid" "/etc/shadow-maint/$dir/retire-uid"
done
act install -m 0755 -o root -g root "$here/uid-retire-check" /usr/local/sbin/uid-retire-check
act install -d -m 0755 -o root -g root /var/lib/uid-retire
[ ! -e /var/lib/uid-retire/retired ] || act chmod 0644 /var/lib/uid-retire/retired
[ "$DRY" = 1 ] || /usr/local/sbin/uid-retire-check
