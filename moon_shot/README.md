# Moon Shot 1.0.0

Shoot the moon through a sniper scope and it grows. A nod to the old GTA easter egg.

Each hit makes the moon bigger: 1.75x, 3x, 5x, then 8x its normal size. One more hit puts it
back to normal. It resizes the game's real moon and does not change any game files.

## Requirements

- GTA VI 1.0.2.1. On any other version, shots will most likely not register.
- VISE (VI Script Extender) with Luau scripts. Tested with VISE 0.9.10 on PengVIn (Linux).
  Other VISE versions and runners are untested.

## Install

Copy `moon_shot.luau` into VISE's scripts folder:

- **PengVIn:** `.pengvin/data/vise/user-scripts/` inside your PengVIn mods folder
- **Other runners:** `scripts/` in the folder VISE is installed in

To uninstall, delete the file. The moon goes back to normal.

## Use

On a night when the moon is up, look down a sniper rifle's scope and shoot it. The size resets
when you restart the game.

## Settings

Open `moon_shot.luau` in a text editor. The sizes, growth speed and hit area are at the top.
If a shot does nothing, set `LOG_SHOTS = true` and look for `moon_shot:` lines in `vise.log`.

## Known limits

- Only your aim is checked, so shooting a wall with the moon right behind it still counts.
