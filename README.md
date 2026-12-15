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
- **Bot matches only** — AUTO, the hand overlay and the deck rig work only in a
  match that is known to be you against the game's AI: single-player mode, one
  human, every other player an `AI_` client, no competition listing, and either
  Photon in offline mode or a Photon room that has you as its only player and
  nobody can join (max players 1, or closed) — a practice game played while the
  phone is online runs in such a room. Anything unread or different (a room others
  can join, a human opponent) keeps them off and says why. The deck rig further needs this device to hold the game's
  master copy and a match that does not count toward scores.
- **Hand overlay** — a floating **👁 손패** toggle rings the tiles in your hand
  that can go out this turn, live, over a transparent pass-through window (the
  game stays playable underneath). It re-solves twice a second, so the rings
  follow the hand and board as they change. A tile is ringed only when its 3D
  object is in your rack, face up, visible, on screen and not moving, and the
  ring size follows the rack's tile spacing.
- **⚙︎ AUTO** — an on/off mode that plays each of **your** turns: when your turn
  starts it solves and plays the solution through the game's own move pipeline
  (including board-to-board rearrangement, re-reading the live board each tick),
  then confirms the turn. Before your first meld it plays the initial meld of
  30+ points that uses the **fewest** of your tiles (ties: fewer jokers, then more
  points), unless your whole rack can go down at once, which wins. After
  that it plays only when **every tile on your rack** (jokers included) can go
  down this turn. Otherwise it draws a tile. It does nothing on other players' turns, or while it cannot tell whose
  turn it is. If a set could not be finished it does not confirm — the turn is
  left to you. Tap again to switch it off. **Hold** AUTO for its settings: the
  pace (0.1–1.0 s per tile, applies mid-run), robot mode, the deck rig, and
  block + shed, all remembered.

- **덱조작** (a checkbox in AUTO's settings; bot matches only) — at the start of
  a bot match, with AUTO on,
  picks a 14-tile opening hand of four runs (4, 4, 3, 3 tiles, four colours, as
  high as the available tiles allow) from your rack and the draw stack, and swaps
  card identities with stack cards in the game's master copy, then publishes it the
  game's own way. Opponents' tiles are never touched. It does not change whose turn
  it is or who the master is. The checkbox can be ticked any time; the line under
  it says whether the current match allows the rig and, if not, why (it looks
  dimmed while the bot-match check says no).

- **막기+털기** (a checkbox in AUTO's settings, off by default; bot matches only) —
  after your first meld, on a turn where AUTO would draw, it looks at the
  opponents' racks: if one of them could go out on the board as you leave it, AUTO
  plays the move that stops every opponent with the fewest of your tiles (block);
  if nothing stops them, it puts down the move worth the most points so the loss
  costs less (shed). Otherwise it draws as before. It never plays tiles to set up
  an opponent's move. It runs only when the deck rig's strict bot-match check
  passes (this device holds the master copy, you are the only person, every
  opponent is the game's AI, the result does not count toward scores); anything
  unread, including an opponent's first-meld state, leaves AUTO as it was.

The 👁 and AUTO buttons are draggable — they float over a live board, so wherever they
default to will sometimes be exactly where you need to reach.

## Layout

| File | Purpose |
|------|---------|
| `Tweak.xm` | The tweak: ad hooks, IL2CPP tile reader, camera projection, AR overlay, solver bridge |
| `rksolver.h` | Header-only `rk_solve()` — the DP solver + move reconstruction |
| `solver/rksolve.c` | Standalone CLI build of the solver (`cc -O2 -o rksolve solver/rksolve.c`) for testing |
| `tests/turn_core_test.c` | Host test for AUTO's turn logic (the `RK_TURN_CORE` region; run line in the file) |
| `tests/auto_core_test.c` | Host test for AUTO's placement core (the `RK_AUTO_CORE` region; run line in the file) |
| `tests/first_meld_test.c` | Host test for the fewest-tiles first meld (`rk_first_meld_min`), with a brute-force cross-check |
| `tests/bot_core_test.c` | Host test for the bot-match gate and the deck rig plan (`RK_GATE_CORE`, `RK_RIG_CORE`) |
| `tests/defend_core_test.c` | Host test for AUTO's block + shed (`RK_DEFEND_CORE`; run line in the file) |
| `tests/joker_go_out_test.c` | Regression test: AUTO goes out when the rack fits only with every rack joker placed (`RK_MATCH_CORE`, `RK_TURN_CORE`) |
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
  have yet. AUTO does: before the first meld it solves your rack alone and plays
  the fewest tiles that reach 30 (an exact search over every run and group, checked
  against a brute force in `tests/first_meld_test.c`). Going out uses every rack
  tile, so the tile-maximising solve finds it whenever it exists.
- The deck rig used to rewrite only the values of the cards the 3D view shows.
  The game's state lives in the master copy, where a card is its ID and its value
  follows from the ID, so the next update rebuilt the view with the real values
  and AUTO's moves were refused. The rig now changes the master copy instead.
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
