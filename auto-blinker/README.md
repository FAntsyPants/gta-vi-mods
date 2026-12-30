# Auto Blinker 1.0.2

Turns on your car's left or right blinker when a turn is coming up on your GPS route, and turns it
off once you are through. With no route set, it does nothing.

It follows the route line the game draws, for map waypoints and for mission routes.

## Requirements

- GTA VI 1.0.2.1. Other versions will not work.
- VISE (VI Script Extender) with Luau scripts. Tested with VISE 1.2.2 on PengVIn (Linux).
  Other VISE versions and runners are untested.

## Install

Copy `auto_blinker.luau` into VISE's scripts folder:

- **PengVIn:** `.pengvin/data/vise/user-scripts/` inside your PengVIn mods folder
- **Other runners:** `scripts/` in the folder VISE is installed in

To uninstall, delete the file.

## Settings

Open `auto_blinker.luau` in a text editor. The settings are at the top:

- `LEAD_SECONDS`, `MIN_LEAD`, `MAX_LEAD`: how early it signals.
- `TURN_DEGREES`: how sharp a turn must be.
- `JUNCTIONS_ONLY`: `true` signals only where the game's road data marks a junction. Off by default,
  because that data misses many real turns.
- `LOG_TURNS`: set to `true` if something seems wrong. It writes each signal, and whether the light came on, to `vise.log` as `auto_blinker:`
  lines.

## Known limits

- A very sharp bend in the road is signalled like a turn.
- Gentle forks, such as highway exits, usually bend too little to be signalled.
- If you switch a blinker on or off yourself while the mod is signalling, the mod switches it back.
  Hazard lights are left alone.
