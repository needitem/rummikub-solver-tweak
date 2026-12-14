# rummikub-solver-tweak

An **own-device** Rummikub (`com.rummikubfree`, IL2CPP/Unity) assistant tweak for
rootless jailbroken iOS (ElleKit/Theos). For personal use on your own device.

## What it does

- **Ad suppression** — no-ops AppLovin MAX interstitial / app-open / banner ads
  (rewarded ads left intact).
- **Live board/hand reader** — reads the on-screen tiles at runtime via the
  IL2CPP API (`RmkbGameView3D.Tiles` → `TileContainer` → `Card`), so it always
  reflects the current state (sorting/moves included). No capture step needed.
- **Optimal-move solver** — a fast C implementation of the Den Hertog & Hulshof
  (2006) integer-programming model as a dynamic program, maximising the number of
  rack tiles you can place (runs + groups + jokers, full table rearrangement).
  Validated against the [`rummikub-solver`](https://pypi.org/project/rummikub-solver/)
  reference on 900+ random states.
- **Hand overlay** — a floating **👁 손패** toggle rings the tiles in your hand
  that can go out this turn, live, over a transparent pass-through window (the
  game stays playable underneath). It re-solves twice a second, so the rings
  follow the hand and board as they change.
- **⚙︎ AUTO** — an on/off mode that plays each of **your** turns: when your turn
  starts it solves and plays the solution through the game's own move pipeline
  (including board-to-board rearrangement, re-reading the live board each tick),
  then confirms the turn. Before your first meld it plays any initial meld of
  30+ points made from your own tiles, even if tiles stay on your rack. After
  that it plays only when **every tile on your rack** (jokers included) can go
  down this turn. Otherwise it draws a tile. It does nothing on other players' turns, or while it cannot tell whose
  turn it is. If a set could not be finished it does not confirm — the turn is
  left to you. Tap again to switch it off. **Hold** AUTO to set the pace,
  0.1–1.0 s per tile — it applies mid-run and is remembered.

Both buttons are draggable — they float over a live board, so wherever they
default to will sometimes be exactly where you need to reach.

## Layout

| File | Purpose |
|------|---------|
| `Tweak.xm` | The tweak: ad hooks, IL2CPP tile reader, camera projection, AR overlay, solver bridge |
| `rksolver.h` | Header-only `rk_solve()` — the DP solver + move reconstruction |
| `solver/rksolve.c` | Standalone CLI build of the solver (`cc -O2 -o rksolve solver/rksolve.c`) for testing |
| `tests/turn_core_test.c` | Host test for AUTO's turn logic (the `RK_TURN_CORE` region; run line in the file) |
| `tests/auto_core_test.c` | Host test for AUTO's placement core (the `RK_AUTO_CORE` region; run line in the file) |
| `Makefile`, `control`, `rkreader.plist` | Theos packaging (filters to `com.rummikubfree`) |

## Build (Theos, rootless)

Needs Theos with an **iOS ≤ 18 SDK** (built here against iPhoneOS 16.5 — a too-new
SDK stamp makes the bundle fail to load on iOS 18).

```bash
export THEOS=$HOME/theos
make package        # → packages/*.deb  (arm64 + arm64e)
```

Install the `.deb` with `dpkg -i`. On a manual (non-Sileo) install, add the
dylib's cdhash to the jailbreak trust cache:

```bash
for h in $(ldid -h /var/jb/usr/lib/TweakInject/rkreader.dylib | sed -n 's/^CDHash=//p'); do
  jbctl trustcache add "$h"
done
```

Relaunch the game, enter a match, then use **👁 손패** to see what you can play
or **⚙︎ AUTO** to have it played — tap it again to stop.

## Notes / limitations

- Objective is *max tiles placed*. The 👁 overlay does not enforce the 30-point
  initial-meld rule, so before your first meld it may assume board access you don't
  have yet; AUTO does (rack-only solve, 30 points). The solve maximises tiles,
  so for the initial meld AUTO also retries with your low numbers left out until
  it reaches 30; a 30-point meld found only by mixing low and high tiles another
  way can still be missed (AUTO then draws). Going out uses every rack tile, so
  the tile-maximising solve finds it whenever it exists.
- AUTO's turn detection, first-meld flag and end-of-turn moves are found by name
  at runtime (see the turn glue in `Tweak.xm`).
- AUTO occasionally needs a second tap to finish the last set.
- Diagnostics are off unless `Documents/rk_capture` exists. Then `rk_recon.log`
  gets only what helps find a fault: the current-player pick (once), one
  `decide:` line per turn, and lines for unexpected reads (no tiles, my id not
  found), members not found, refused moves (with the move that was refused),
  escalations, give-ups, stalls and a run that ends unfinished. Normal play
  writes nothing else. `rk_boot.log` keeps only the latest launch's startup
  stages.

> Authorized personal use only, on your own device, against the free single-player
> / vs-AI game. Not for cheating against human opponents.
