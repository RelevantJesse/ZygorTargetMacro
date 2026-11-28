# Zygor Target Macro

A lightweight companion addon for **Zygor Guides Viewer** that automatically maintains a single, spammable Blizzard targeting and raid-marking macro (**`ZGVTargeting`**) based on your active Zygor step and sticky steps — inspired by RestedXP's auto-targeting macro.

Works with **Zygor Guides Viewer** across **Classic Era**, **Classic Progression**, **Retail**, and **Forever** (even if Zygor's built-in Action Bar is disabled).

## Features

- **Single draggable Blizzard macro (`ZGVTargeting`):** Auto-created in your General (or Character) macros and kept up to date whenever your step, sticky steps, or quest objectives change. Combat-safe — updates during combat are queued and applied as soon as combat ends.
- **Spam-safe targeting & non-toggling marks:**
  - Uses `/tm !N` on Forever & Retail 12.0+ (and an unprotected `SetRaidTarget` helper on older Classic flavors) so spamming the macro never blinks markers off.
  - Uses `/cleartarget` + `/targetexact` + `/targetlasttarget [noexists]` + `/cleartarget [dead]` so spamming while running won't mark unrelated targets or get stuck on corpses.
- **Smart raid marker priority (Skull is never used):**
  | Target Type | Priority Order | Backup |
  | --- | --- | --- |
  | **Escort NPCs** | Triangle (`4`) | Circle (`2`), Star (`1`) |
  | **Enemies** (`kill`, `killboss`, `from` drop mobs) | Cross (`7`) -> Square (`6`) -> Moon (`5`) | Triangle (`4`) if not claimed by an escort |
  | **Friendly NPCs** (`talk`, `clicknpc`, `vendor`, `trainer`, `stablemaster`) | Circle (`2`) -> Star (`1`) | Triangle (`4`) if not claimed by an escort |
- **Automatic partial-objective cleanup:** On multi-mob quests (e.g., *Kill 10 As and 10 Bs*), as soon as **Bs** finish — whether on the main step or a sticky step — **Bs** are dropped from the macro automatically so only **As** keep getting targeted and marked.
- **Escort lookback:** Detects escort quests from Zygor's step tips and carries the escort NPC forward with **Triangle** priority even on active escort steps that omit a `talk` line.
- **Live nameplate prioritization (alive, closest, untagged):** Out of combat with nameplates enabled, scans visible nameplates to target the closest **alive**, **not tap-denied** (`UnitIsTapDenied`) quest mob directly via `/target [@nameplateX,nodead,nocombat]`, falling back seamlessly to `/targetexact` in combat or beyond nameplate range.

## Usage

1. Install **ZygorTargetMacro** alongside **Zygor Guides Viewer** and log in.
2. Open `/macro` and drag **`ZGVTargeting`** onto your action bar — or simply type **`/ztm pickup`** to grab it onto your cursor.
3. Spam the macro as you level to target and mark quest mobs and NPCs.

## Slash Commands (`/ztm` or `/zgvtarget`)

| Command | Description |
| --- | --- |
| `/ztm` | Show current step targets, assigned raid icons, and matched nameplate distance |
| `/ztm pickup` | Pick up the `ZGVTargeting` macro onto your cursor |
| `/ztm refresh` | Force an immediate macro rebuild |
| `/ztm debug` | Print the raw macro body and character count (`X/255`) |
| `/ztm smart` | Toggle live nameplate prioritization (alive / closest / untagged) |
| `/ztm notify` | Toggle chat notifications when step targets change |
| `/ztm help` | List all commands |

## CurseForge Automated Releases

This repository uses [BigWigsMods/packager](https://github.com/BigWigsMods/packager) via GitHub Actions:

1. Create the project on the [CurseForge Authors Console](https://authors.curseforge.com/) and note the numeric **Project ID**.
2. Uncomment `## X-Curse-Project-ID: <id>` in `ZygorTargetMacro.toc`.
3. Add a CurseForge API token as the `CF_API_KEY` secret in GitHub repo Settings -> Secrets and variables -> Actions.
4. Tag and push a release (`git tag v1.0.1 && git push --tags`) to build and publish automatically.

## License

MIT — see [LICENSE](LICENSE).
