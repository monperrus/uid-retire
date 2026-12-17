# uid-retire: never reuse a deleted uid or gid on Linux

## Problem

`useradd` gives a new user the highest uid in use plus one. When the user with the highest uid
is deleted, its uid becomes free and the next user gets it, together with every file the old user
left behind (in `/var`, `/tmp`, on backups, on removable disks). Linux keeps no list of retired
ids, so nothing stops this.

Prior discussion: Debian adduser bug
[#296532](https://bugs.launchpad.net/debian/+source/adduser/+bug/296532) (a reused uid hands the
old user's files to the new one), [SSSD issue 119](https://www.pagure.io/SSSD/sssd/issue/119),
[Red Hat bug 958842](https://bugzilla.redhat.com/show_bug.cgi?id=958842) (why `useradd` doesn't
fill gaps for normal users), and
[IBM AIX guidance](https://www.ibm.com/docs/sv/ssw_aix_71/security/taix_user_group_ids.html)
(lock accounts instead of deleting them). NixOS solves it with a record of every uid it has ever
handed out (`/var/lib/nixos/uid-map`); FreeIPA hands out ids from a central counter.

## Design

shadow-utils (since 4.10) runs every file in `/etc/shadow-maint/userdel-pre.d/` before deleting
a user, and every file in `groupdel-pre.d/` before deleting a group, with `ACTION` and `SUBJECT`
(the name) in the environment. If one exits non-zero, the deletion stops
([userdel(8)](https://man.archlinux.org/man/core/shadow/userdel.8.en)). `deluser` calls
`userdel`, so it is covered too. The older `USERDEL_CMD` hook in `login.defs` ignores the exit
code, so it is not used.

`hooks/retire-uid`, installed in both directories:

1. Looks up the id being deleted in `/etc/passwd` (user's uid, plus its primary gid when that is
   the user's private group of the same name) or `/etc/group` (group's gid).
2. Ignores ids outside the normal range `[1000, UID_MAX/GID_MAX]`: system accounts and `nobody`.
3. Appends `uid|gid <id> <name> <UTC time>` to the ledger `/var/lib/uid-retire/retired`, once.
   The ledger is world-readable (mode 0644 whatever root's umask): it holds only ids and names,
   already public in `/etc/passwd`, and lets the check run as any user.
4. Raises `UID_MIN`/`GID_MIN` in `/etc/login.defs` (read by `useradd`/`groupadd`) and
   `FIRST_UID`/`FIRST_GID` in `/etc/adduser.conf` (read by `adduser`) to max(retired) + 1. It
   never lowers them. Files are rewritten atomically, keeping owner and mode, under a lock.
5. Exits non-zero on any error, so the deletion stops rather than freeing the id silently.

`uid-retire-check` is the pass/fail check of the guarantee: silent with exit 0 when it holds;
otherwise one line per violation and exit 1. Violations: the hook is missing; a floor is below
max(retired) + 1; a live user or group holds a retired id under another name.

Known limits:

- An explicit `useradd -u N` / `groupadd -g N` still bypasses the floor; the check reports it.
- The hook runs before `userdel` validates the deletion. If `userdel` then refuses (user logged
  in), the id is retired anyway: a uid is lost, never reused. The check accepts the same name.
- With `userdel -P PREFIX` the hook still reads the host's `/etc`.

Rejected alternatives:

- `USERDEL_CMD` in `login.defs`: its exit code is ignored, so a failing hook goes unnoticed.
- Lock accounts instead of deleting them: the id stays taken, but so does the account.
- Raise the floors by hand at each deletion: easy to forget.
- NixOS-style declarative users or a FreeIPA server: not available, or too heavy, on a single
  Ubuntu machine.
- Patch shadow-utils so `USERDEL_CMD` honours its exit code: breaks existing setups, and
  `userdel-pre.d` already does it.

## Usage

```
sudo ./install.sh --dry-run   # print the actions
sudo ./install.sh             # install the hook, the check, the ledger directory; run the check
/usr/local/sbin/uid-retire-check   # silent when the guarantee holds (any user)
cat /var/lib/uid-retire/retired
```

End-to-end check after installing (burns one uid):

```
sudo useradd uid-retire-probe && sudo userdel uid-retire-probe
tail -1 /var/lib/uid-retire/retired; grep -E '^(UID|GID)_MIN' /etc/login.defs
/usr/local/sbin/uid-retire-check && echo pass
```

## Tests

```
tests/test_retire_uid.sh
```

They run the hook and the check against a throwaway `/etc` (`UID_RETIRE_ETC`, `UID_RETIRE_STATE`).

## License

MIT
