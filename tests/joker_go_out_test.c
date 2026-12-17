// Regression test: AUTO must go out when the whole rack fits only with every rack
// joker placed (RK_MATCH_CORE's rkSolveTilesEx, RK_TURN_CORE's rkTurnJokerRetry).
// Before the fix, rack B10 B11 B12 + joker after the first meld solved to 3/4
// tiles (the solver keeps a joker that adds no numbered tile), and AUTO drew.
//
//   awk '/RK_MATCH_CORE_BEGIN/,/RK_MATCH_CORE_END/' Tweak.xm > /tmp/rk_match_core.h
//   awk '/RK_TURN_CORE_BEGIN/,/RK_TURN_CORE_END/' Tweak.xm > /tmp/rk_turn_core.h
//   cc -std=c99 -Wall -Wno-unused-function -I. -I/tmp -o /tmp/joker_go_out_test tests/joker_go_out_test.c && /tmp/joker_go_out_test
//
// Run from the repository root. Exits non-zero when a check fails.
#include <stdio.h>
#include <string.h>
#include <limits.h>
#include "rksolver.h"
#include "rk_match_core.h"
#include "rk_turn_core.h"

static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

enum { R = 0, B = 1, Y = 2, K = 3 };

static RKPickTile picks[32];
static int np;
static void tile(int loc, int c, int n) {
    RKPickTile *p = &picks[np]; memset(p, 0, sizeof *p);
    p->loc = loc; p->c = c; p->n = n; p->src = np; np++;
}
static void joker(int loc) {
    RKPickTile *p = &picks[np]; memset(p, 0, sizeof *p);
    p->loc = loc; p->j = 1; p->src = np; np++;
}
static int boardJokers(void) { int j = 0; for (int i = 0; i < np; i++) j += picks[i].loc == 2 && picks[i].j; return j; }
static int rack(int *jokers) {
    int n = 0; *jokers = 0;
    for (int i = 0; i < np; i++) if (picks[i].loc == 1) { n++; *jokers += picks[i].j; }
    return n;
}

// What AUTO now decides after its first meld: the usual solve, then, when only a
// rack joker was left over, a solve with every rack joker forced down.
static int decideAfterMeld(int *placedOut) {
    static RKResult r;
    int rj, total = rack(&rj), bj = boardJokers();
    if (rkSolveTilesEx(picks, np, 0, &r) < 0) { *placedOut = -1; return RK_TURN_DRAW; }
    int placed = rkRackTilesPlaced(&r, bj);
    int choice = rkTurnChoice(placed, total, 0, rkResultPoints(&r), RK_MIN_FIRST_MELD);
    if (choice == RK_TURN_DRAW && rkTurnJokerRetry(&r, total, rj, bj) && rkSolveTilesEx(picks, np, 1, &r) >= 0) {
        int jp = rkRackTilesPlaced(&r, bj);
        if (jp == total) { placed = jp; choice = rkTurnChoice(placed, total, 0, rkResultPoints(&r), RK_MIN_FIRST_MELD); }
    }
    *placedOut = placed;
    return choice;
}

int main(void) {
    static RKResult r;
    int placed, rj;

    // ---- the reported rack: board R1-3, rack B10 B11 B12 + joker ----
    np = 0; tile(2, R, 1); tile(2, R, 2); tile(2, R, 3);
    tile(1, B, 10); tile(1, B, 11); tile(1, B, 12); joker(1);
    CHECK(rkSolveTilesEx(picks, np, 0, &r) == 3);
    CHECK(rkRackTilesPlaced(&r, 0) == 3);                     // the bug: 3 of 4
    CHECK(rkTurnChoice(3, 4, 0, rkResultPoints(&r), RK_MIN_FIRST_MELD) == RK_TURN_DRAW);
    CHECK(rkTurnJokerRetry(&r, 4, 1, 0) == 1);
    CHECK(rkSolveTilesEx(picks, np, 1, &r) == 3);
    CHECK(rkRackTilesPlaced(&r, 0) == 4);
    CHECK(decideAfterMeld(&placed) == RK_TURN_PLAY && placed == 4);
    CHECK(rkSolveTiles(picks, np, &r) == 3 && rkRackTilesPlaced(&r, 0) == 3);   // plain solve unchanged

    // ---- a lone joker on the rack joins the board run ----
    np = 0; tile(2, R, 1); tile(2, R, 2); tile(2, R, 3); joker(1);
    CHECK(decideAfterMeld(&placed) == RK_TURN_PLAY && placed == 1);

    // ---- a board joker already there counts as the board's, not mine ----
    np = 0; tile(2, R, 1); tile(2, R, 2); joker(2);
    tile(1, B, 10); tile(1, B, 11); tile(1, B, 12); joker(1);
    CHECK(decideAfterMeld(&placed) == RK_TURN_PLAY && placed == 4);

    // ---- no retry when a numbered tile does not fit ----
    np = 0; tile(2, R, 1); tile(2, R, 2); tile(2, R, 3);
    tile(1, B, 10); tile(1, B, 11); tile(1, B, 12); tile(1, Y, 1); joker(1);
    rkSolveTilesEx(picks, np, 0, &r);
    CHECK(rkTurnJokerRetry(&r, rack(&rj), rj, 0) == 0);
    CHECK(decideAfterMeld(&placed) == RK_TURN_DRAW);

    // ---- no retry without jokers ----
    np = 0; tile(2, R, 1); tile(2, R, 2); tile(2, R, 3); tile(1, B, 10); tile(1, B, 11);
    rkSolveTilesEx(picks, np, 0, &r);
    CHECK(rkTurnJokerRetry(&r, rack(&rj), rj, 0) == 0);
    CHECK(decideAfterMeld(&placed) == RK_TURN_DRAW);

    // ---- forcing two lone jokers down is impossible: still a draw ----
    np = 0; joker(1); joker(1);
    rkSolveTilesEx(picks, np, 0, &r);
    CHECK(rkTurnJokerRetry(&r, 2, 2, 0) == 1);
    CHECK(rkSolveTilesEx(picks, np, 1, &r) < 0);
    CHECK(decideAfterMeld(&placed) == RK_TURN_DRAW);

    // ---- before the first meld: rack alone, 30 points with the joker ----
    // K10 K11 K12 (33) + joker: AUTO's go-out test needs all 4 down and 30+.
    np = 0; tile(1, K, 10); tile(1, K, 11); tile(1, K, 12); joker(1);
    rkSolveTilesEx(picks, np, 0, &r);
    CHECK(rkRackTilesPlaced(&r, 0) == 3 && rkTurnJokerRetry(&r, 4, 1, 0) == 1);
    CHECK(rkSolveTilesEx(picks, np, 1, &r) >= 0);
    CHECK(rkRackTilesPlaced(&r, 0) == 4 && rkResultPoints(&r) >= RK_MIN_FIRST_MELD);
    CHECK(rkTurnChoice(4, 4, 1, rkResultPoints(&r), RK_MIN_FIRST_MELD) == RK_TURN_PLAY);

    // ---- MinDiff preserves intact board sets while keeping optimal rack placement ----
    // Board has 3 clean runs: R7-8-9, B7-8-9, Y7-8-9 (which plain DP often reshuffles
    // into groups of 7s, 8s, 9s!), plus rack K1 K2 K3. MinDiff must lock all 3 runs!
    {
        np = 0;
        int coords[9][3] = {
            {R,7,100},{R,8,101},{R,9,102},
            {B,7,100},{B,8,101},{B,9,102},
            {Y,7,100},{Y,8,101},{Y,9,102}
        };
        int rows[9] = {100,100,100, 101,101,101, 102,102,102};
        for (int i = 0; i < 9; i++) {
            tile(2, coords[i][0], coords[i][1]);
            picks[np - 1].gx = coords[i][2];
            picks[np - 1].gy = rows[i];
        }
        tile(1, K, 1); tile(1, K, 2); tile(1, K, 3);
        int pl = rkSolveTilesMinDiff(picks, np, 0, &r);
        CHECK(pl == 3 && r.nSets == 4);
        int runs = 0;
        for (int s = 0; s < r.nSets; s++) if (r.sets[s].kind == RK_SET_RUN) runs++;
        CHECK(runs == 4);                          // all 3 board runs preserved + K1-2-3 run
    }

    // ---- Pass 1.5 partial contiguous sub-run matching (log Q83 duplicate Bl11 bug) ----
    // Board has Bl11#src=0@(109,101) (stray), Bl11#src=1@(111,101), Bl12#src=2@(112,101),
    // Bl13#src=3@(113,101), Bl10#src=4@(107,102). Set is RUN B 10..13.
    // Pass 1.5 must claim contiguous Bl11@111, Bl12@112, Bl13@113 (NOT stray Bl11@109).
    {
        np = 0;
        tile(2, B, 11); picks[0].gx = 109; picks[0].gy = 101;
        tile(2, B, 11); picks[1].gx = 111; picks[1].gy = 101;
        tile(2, B, 12); picks[2].gx = 112; picks[2].gy = 101;
        tile(2, B, 13); picks[3].gx = 113; picks[3].gy = 101;
        tile(2, B, 10); picks[4].gx = 107; picks[4].gy = 102;
        RKResult rr; memset(&rr, 0, sizeof rr);
        rr.placed = 0; rr.nSets = 1;
        rr.sets[0].kind = RK_SET_RUN; rr.sets[0].n = 4; rr.sets[0].color = B; rr.sets[0].num = 10;
        for (int q = 0; q < 4; q++) { rr.sets[0].t[q].color = B; rr.sets[0].t[q].num = (unsigned char)(10 + q); }
        int idx[16], off[4], len[4];
        int ns = rkResolvePicks(&rr, picks, np, idx, 16, off, len, 4);
        CHECK(ns == 1 && len[0] == 4);
        CHECK(idx[0] == 4 && idx[1] == 1 && idx[2] == 2 && idx[3] == 3);
    }

    if (fails) { printf("%d check(s) failed\n", fails); return 1; }
    printf("all joker go-out checks passed\n");
    return 0;
}
