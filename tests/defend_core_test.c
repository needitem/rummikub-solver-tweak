// Host test for AUTO's block + shed (the RK_DEFEND_CORE region of Tweak.xm).
//
//   awk '/RK_TURN_CORE_BEGIN/,/RK_TURN_CORE_END/' Tweak.xm > /tmp/rk_turn_core.h
//   awk '/RK_GATE_CORE_BEGIN/,/RK_GATE_CORE_END/' Tweak.xm > /tmp/rk_gate_core.h
//   awk '/RK_DEFEND_CORE_BEGIN/,/RK_DEFEND_CORE_END/' Tweak.xm > /tmp/rk_defend_core.h
//   cc -std=c99 -O2 -Wall -Wno-unused-function -I. -I/tmp -o /tmp/defend_core_test tests/defend_core_test.c && /tmp/defend_core_test
//
// Run from the repository root. Exits non-zero when a check fails.
#include <stdio.h>
#include <string.h>
#include "rksolver.h"
#include "rk_turn_core.h"
#include "rk_gate_core.h"
#include "rk_defend_core.h"

static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

enum { R = 0, B = 1, Y = 2, K = 3 };   // colour indices (any four distinct ones)

static RKGateIn botMatch(void) {
    RKGateIn g = { 1, 1, 1, 1, 4, 0, 0, 1, 1, 0, -1 };   // me + 3 AI, offline, master, no score
    return g;
}

static int board[NCOL][NNUM + 1];
static int bj;
static void clearBoard(void) { memset(board, 0, sizeof board); bj = 0; }
static void run(int c, int from, int to) { for (int k = from; k <= to; k++) board[c][k]++; }
static RKDefHand hand(int melded) { RKDefHand h; memset(&h, 0, sizeof h); h.melded = melded; return h; }

int main(void) {
    // ---- gate: the deck rig's strict check, nothing unread ----
    RKGateIn g = botMatch();
    CHECK(rkDefendGateDecide(&g) == RK_GATE_OK);
    g = botMatch(); g.readable = 0;      CHECK(rkDefendGateDecide(&g) == RK_GATE_NODATA);
    CHECK(rkDefendGateDecide(NULL) == RK_GATE_NODATA);
    g = botMatch(); g.playersType = 2;   CHECK(rkDefendGateDecide(&g) == RK_GATE_NOTSINGLE);
    g = botMatch(); g.humans = 2;        CHECK(rkDefendGateDecide(&g) == RK_GATE_HUMANS);
    g = botMatch(); g.humans = -1;       CHECK(rkDefendGateDecide(&g) == RK_GATE_HUMANS);
    g = botMatch(); g.othersNotAI = 1;   CHECK(rkDefendGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.othersNotAI = -1;  CHECK(rkDefendGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.clients = 1;       CHECK(rkDefendGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.competition = -1;  CHECK(rkDefendGateDecide(&g) == RK_GATE_COMPETITION);
    g = botMatch(); g.offline = 0;       CHECK(rkDefendGateDecide(&g) == RK_GATE_ONLINE);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; CHECK(rkDefendGateDecide(&g) == RK_GATE_OK);
    g = botMatch(); g.master = -1;       CHECK(rkDefendGateDecide(&g) == RK_GATE_NOTMASTER);
    g = botMatch(); g.affectsScore = -1; CHECK(rkDefendGateDecide(&g) == RK_GATE_SCORE);

    RKDefPick p;
    RKDefHand me, opp[3];

    // ---- nobody can go out on the board as it is: draw, as AUTO does now ----
    clearBoard(); run(R, 1, 3);
    me = hand(1); me.r[B][5] = 1; me.r[B][6] = 1; me.r[B][7] = 1; me.r[Y][1] = 1;
    opp[0] = hand(1); opp[0].r[K][9] = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_DRAW && p.why == RK_DEF_WHY_SAFE);

    // ---- I can go out: go out ----
    me = hand(1); me.r[R][4] = 1;
    opp[0] = hand(1); opp[0].r[R][4] = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_PLAY && p.why == RK_DEF_WHY_OUT && p.played == 1 && p.points == 4);

    // ---- block with the fewest tiles ----
    // Board R1-3; the opponent goes out with its R4. Playing my R4 stops it (two R4s
    // cannot share a run). Playing B5-7 as well would also stop it, but block keeps
    // those back: one tile, not four. Keeping R4 back does not stop it. Y1 cannot
    // go down, so I cannot go out.
    me = hand(1); me.r[R][4] = 1; me.r[B][5] = 1; me.r[B][6] = 1; me.r[B][7] = 1; me.r[Y][1] = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_PLAY && p.why == RK_DEF_WHY_BLOCK);
    CHECK(p.played == 1 && p.points == 4);
    CHECK(p.hold >= 0 && p.hold != RK_DEF_HOLD_JOKER && p.hold / (NNUM + 1) == B);

    // ---- nothing stops it: shed the most points ----
    // The opponent holds only a joker, which joins any run: it goes out whatever I
    // do. Shed B10-12 (33 points) rather than draw; Y1 cannot go down.
    me = hand(1); me.r[B][10] = 1; me.r[B][11] = 1; me.r[B][12] = 1; me.r[Y][1] = 1;
    opp[0] = hand(1); opp[0].j = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_PLAY && p.why == RK_DEF_WHY_SHED && p.played == 3 && p.points == 33);
    CHECK(p.hold == RK_DEF_HOLD_NONE);

    // shed counts a joker as 30. The solver never adds a rack joker that puts no
    // extra numbered tile down, so the most-tiles play is still B10-12 (33); keeping
    // B10 back plays B11-12 + joker instead (53), and shed takes that.
    me.j = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_PLAY && p.why == RK_DEF_WHY_SHED && p.played == 3 && p.points == 53);
    CHECK(p.hold == B * (NNUM + 1) + 10);

    // ---- an opponent goes out and I have nothing to play: draw ----
    me = hand(1); me.r[Y][1] = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_DRAW && p.why == RK_DEF_WHY_NOPLAY);

    // ---- an opponent before its first meld may not use the board ----
    // R4 would go out on R1-3, but not from the rack alone: drawing is safe.
    me = hand(1); me.r[B][5] = 1; me.r[B][6] = 1; me.r[B][7] = 1; me.r[Y][1] = 1;
    opp[0] = hand(0); opp[0].r[R][4] = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_DRAW && p.why == RK_DEF_WHY_SAFE);
    // K11-13 (36 points) from the rack alone goes out whatever the board holds, and
    // 4-5-6 (15 points) does not reach 30.
    opp[0] = hand(0); opp[0].r[K][11] = 1; opp[0].r[K][12] = 1; opp[0].r[K][13] = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_PLAY && p.why == RK_DEF_WHY_SHED && p.points == 18);
    opp[0] = hand(0); opp[0].r[K][4] = 1; opp[0].r[K][5] = 1; opp[0].r[K][6] = 1;
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_DRAW && p.why == RK_DEF_WHY_SAFE);

    // ---- every opponent counts: the second one is the threat ----
    opp[0] = hand(1); opp[0].r[K][9] = 1;
    opp[1] = hand(1); opp[1].r[R][4] = 1;
    me = hand(1); me.r[R][4] = 1; me.r[B][5] = 1; me.r[B][6] = 1; me.r[B][7] = 1; me.r[Y][1] = 1;
    rkDefendChoose(board, bj, &me, opp, 2, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_PLAY && p.why == RK_DEF_WHY_BLOCK && p.played == 1);
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);   // only the first
    CHECK(p.kind == RK_DEF_DRAW && p.why == RK_DEF_WHY_SAFE);

    // ---- an opponent with an empty rack has gone out already: nothing to save ----
    opp[0] = hand(1);
    rkDefendChoose(board, bj, &me, opp, 1, RK_MIN_FIRST_MELD, &p);
    CHECK(p.kind == RK_DEF_PLAY);

    if (fails) { printf("%d check(s) failed\n", fails); return 1; }
    printf("defend core: all checks passed\n");
    return 0;
}
