# Migrations

Most changes reach every desktop with `ducal update` alone, because the configuration
files are links into this repository. Add a migration when an existing desktop needs
something else: a new package or extension, a changed setting, or a leftover to remove.

Name it `YYYYMMDD-what-it-does.sh`. Migrations run in name order, for example:

```bash
# 20270115-new-launcher.sh
has_cmd ulauncher || return 0   # this desktop does not use it
"$DUCAL_ROOT/install.sh" --only gnome
```

- Each desktop runs a migration once. The names already done are in
  `~/.config/ducal/migrations`.
- A new install records them all as done without running them, so the installer
  modules must make the same change.
- It is sourced by `bin/ducal` with `set -e`: `lib/common.sh`, `lib/groups.sh` and
  `has_gnome` are available. The first failed command stops it, and the next
  `ducal update` runs it again from the start, so make it safe to repeat.
- Not every desktop has every group (WSL has no GNOME). Check for what you change,
  and `return 0` when it is not there.
- Never rename or edit a published migration: add a new one.
