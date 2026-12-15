// Host test for the bot-match checks (RK_GATE_CORE) and the deck rig plan
// (RK_RIG_CORE) in Tweak.xm.
//
//   awk '/RK_GATE_CORE_BEGIN/,/RK_GATE_CORE_END/' Tweak.xm > /tmp/rk_gate_core.h
//   awk '/RK_RIG_CORE_BEGIN/,/RK_RIG_CORE_END/' Tweak.xm > /tmp/rk_rig_core.h
//   cc -std=c99 -Wall -Wno-unused-function -I. -I/tmp -o /tmp/bot_core_test tests/bot_core_test.c && /tmp/bot_core_test
//
// Run from the repository root. Exits non-zero when a check fails.
#include <stdio.h>
#include <string.h>
#include "rksolver.h"
#include "rk_gate_core.h"
#include "rk_rig_core.h"

static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

static RKGateIn botMatch(void) {
    RKGateIn g = { 1, 1, 1, 1, 4, 0, 0, 1, 1, 0, -1 };   // me + 3 AI, offline, master, no score
    return g;
}

// every numbered plan tile is available, there are exactly n tiles with `jokers`
// of them jokers, and they go out on their own (the solver places all of them on
// an empty board)
static int planValid(const int avail[NCOL][NNUM + 1], int plan[][2], int n, int jokers) {
    int used[NCOL][NNUM + 1]; memset(used, 0, sizeof used);
    int nj = 0;
    for (int k = 0; k < n; k++) {
        const int c = plan[k][0], v = plan[k][1];
        if (v < 1 || v > NNUM) return 0;
        if (c < 0) { nj++; continue; }
        if (c >= NCOL) return 0;
        if (++used[c][v] > avail[c][v]) return 0;
    }
    if (nj != jokers) return 0;
    int zero[NCOL][NNUM + 1]; memset(zero, 0, sizeof zero);
    static RKResult res;
    if (rk_solve_ex(zero, used, nj, 0, &res) != n - nj) return 0;   // jokers must go down
    int inSets = 0;
    for (int q = 0; q < res.nSets; q++) for (int r = 0; r < res.sets[q].n; r++) inSets += res.sets[q].t[r].joker ? 1 : 0;
    return inSets == nj;
}

static int planPoints(int plan[][2], int n) {
    int p = 0;
    for (int k = 0; k < n; k++) p += plan[k][1];
    return p;
}

// swaps rkRigMatch needs to turn rack (numbered tiles, no jokers) into plan
static int swapsFor(int rack[][3], int nRack, const int avail[NCOL][NNUM + 1], int plan[][2]) {
    // the stack: every available tile not on the rack, plus two jokers
    static int stack[256][3], keep[128], give[128], take[128];
    int nStack = 0, left[NCOL][NNUM + 1];
    memcpy(left, avail, sizeof left);
    for (int i = 0; i < nRack; i++) left[rack[i][0]][rack[i][1]]--;
    for (int c = 0; c < NCOL; c++) for (int v = 1; v <= NNUM; v++)
        for (int q = 0; q < left[c][v]; q++) { stack[nStack][0] = c; stack[nStack][1] = v; stack[nStack][2] = 0; nStack++; }
    for (int q = 0; q < 2; q++) { stack[nStack][0] = 0; stack[nStack][1] = 0; stack[nStack][2] = 1; nStack++; }
    return rkRigMatch((const int (*)[3])rack, nRack, (const int (*)[3])stack, nStack,
                      (const int (*)[2])plan, keep, give, take);
}

int main(void) {
    // ---- AUTO / overlay check: as set on main, always on ----
    RKGateIn g = botMatch();
    CHECK(rkGateDecide(&g, 0) == RK_GATE_OK);
    g.readable = 0; g.humans = 2; g.offline = 0;
    CHECK(rkGateDecide(&g, 0) == RK_GATE_OK);

    // ---- deck rig check: everything must be known and right, else off ----
    g = botMatch();
    CHECK(rkRigGateDecide(&g) == RK_GATE_OK);
    CHECK(rkRigGateDecide(NULL) == RK_GATE_NODATA);
    g = botMatch(); g.readable = 0;          CHECK(rkRigGateDecide(&g) == RK_GATE_NODATA);
    g = botMatch(); g.playersType = 0;       CHECK(rkRigGateDecide(&g) == RK_GATE_NOTSINGLE);  // Multiplayer
    g = botMatch(); g.playersType = 2;       CHECK(rkRigGateDecide(&g) == RK_GATE_NOTSINGLE);  // Private
    g = botMatch(); g.playersType = -1;      CHECK(rkRigGateDecide(&g) == RK_GATE_NOTSINGLE);
    g = botMatch(); g.humans = 2;            CHECK(rkRigGateDecide(&g) == RK_GATE_HUMANS);
    g = botMatch(); g.humans = -1;           CHECK(rkRigGateDecide(&g) == RK_GATE_HUMANS);
    g = botMatch(); g.othersNotAI = 1;       CHECK(rkRigGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.othersNotAI = -1;      CHECK(rkRigGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.clients = 1;           CHECK(rkRigGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.clients = -1;          CHECK(rkRigGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.competition = 1;       CHECK(rkRigGateDecide(&g) == RK_GATE_COMPETITION);
    g = botMatch(); g.competition = -1;      CHECK(rkRigGateDecide(&g) == RK_GATE_COMPETITION);
    g = botMatch(); g.offline = 0;           CHECK(rkRigGateDecide(&g) == RK_GATE_ONLINE);
    g = botMatch(); g.offline = -1;          CHECK(rkRigGateDecide(&g) == RK_GATE_ONLINE);
    // practice online: OfflineMode off, but a room nobody else can join
    g = botMatch(); g.offline = 0; g.soloRoom = 1;  CHECK(rkRigGateDecide(&g) == RK_GATE_OK);
    g = botMatch(); g.offline = 0; g.soloRoom = 0;  CHECK(rkRigGateDecide(&g) == RK_GATE_ONLINE);
    g = botMatch(); g.offline = -1; g.soloRoom = -1; CHECK(rkRigGateDecide(&g) == RK_GATE_ONLINE);
    // a solo room never lifts the other checks
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.humans = 2;      CHECK(rkRigGateDecide(&g) == RK_GATE_HUMANS);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.othersNotAI = 1; CHECK(rkRigGateDecide(&g) == RK_GATE_NOTAI);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.playersType = 0; CHECK(rkRigGateDecide(&g) == RK_GATE_NOTSINGLE);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.competition = 1; CHECK(rkRigGateDecide(&g) == RK_GATE_COMPETITION);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.affectsScore = 1; CHECK(rkRigGateDecide(&g) == RK_GATE_SCORE);
    // the rig also needs the master copy and a match that does not count
    g = botMatch(); g.master = 0;            CHECK(rkRigGateDecide(&g) == RK_GATE_NOTMASTER);
    g = botMatch(); g.master = -1;           CHECK(rkRigGateDecide(&g) == RK_GATE_NOTMASTER);
    g = botMatch(); g.affectsScore = 1;      CHECK(rkRigGateDecide(&g) == RK_GATE_SCORE);
    g = botMatch(); g.affectsScore = -1;     CHECK(rkRigGateDecide(&g) == RK_GATE_SCORE);
    for (int c = RK_GATE_OK; c <= RK_GATE_SCORE; c++) CHECK(rkGateWhy(c) && rkGateWhy(c)[0]);

    // ---- rig plan, any rack size ----
    static int avail[NCOL][NNUM + 1], none[NCOL][NNUM + 1], plan[128][2];
    memset(none, 0, sizeof none);
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) avail[c][n] = 2;
    // every size from 3 to 40 that runs can make, with and without the 30-point floor
    for (int n = 3; n <= 40; n++) {
        int p = rkRigPlanN(avail, none, none, 0, n, 0, 0, plan);
        CHECK(p > 0 && planValid(avail, plan, n, 0) && planPoints(plan, n) == p);
        p = rkRigPlanN(avail, none, none, 0, n, 30, 0, plan);
        CHECK(p >= 30 && planValid(avail, plan, n, 0));
    }
    // nothing to keep: still a plan; all 104 numbered tiles as 8 runs of 1-13
    CHECK(rkRigPlanN(avail, none, none, 0, 14, 0, 0, plan) > 0);
    CHECK(rkRigPlanN(avail, none, none, 0, 104, 0, 0, plan) == 4 * 2 * 91 && planValid(avail, plan, 104, 0));
    CHECK(rkRigPlanN(avail, none, none, 0, 2, 0, 0, plan) == 0);
    CHECK(rkRigPlanN(avail, none, none, 0, 1, 0, 0, plan) == 0);
    CHECK(rkRigPlanN(avail, none, none, 0, 105, 0, 0, plan) == 0);
    // only odd numbers: no run at all
    memset(avail, 0, sizeof avail);
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n += 2) avail[c][n] = 2;
    CHECK(rkRigPlanN(avail, none, none, 0, 6, 0, 0, plan) == 0);

    // keeps my rack: a rack that already is runs needs no swap
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) avail[c][n] = 2;
    {
        int rack[7][3] = { {0,1,0},{0,2,0},{0,3,0},{1,7,0},{1,8,0},{1,9,0},{1,10,0} };
        int rc[NCOL][NNUM + 1]; memset(rc, 0, sizeof rc);
        for (int i = 0; i < 7; i++) rc[rack[i][0]][rack[i][1]]++;
        CHECK(rkRigPlanN(avail, rc, none, 0, 7, 0, 0, plan) > 0 && planValid(avail, plan, 7, 0));
        CHECK(swapsFor(rack, 7, avail, plan) == 0);
        // before the first meld 1+2+3+7+8+9+10 = 40 is enough as well
        CHECK(rkRigPlanN(avail, rc, none, 0, 7, 30, 0, plan) > 0 && swapsFor(rack, 7, avail, plan) == 0);
    }
    // the 30-point floor: 1-2-3 / 1-2-3 (12 points) must change
    {
        int rack[6][3] = { {0,1,0},{0,2,0},{0,3,0},{1,1,0},{1,2,0},{1,3,0} };
        int rc[NCOL][NNUM + 1]; memset(rc, 0, sizeof rc);
        for (int i = 0; i < 6; i++) rc[rack[i][0]][rack[i][1]]++;
        CHECK(rkRigPlanN(avail, rc, none, 0, 6, 0, 0, plan) > 0 && swapsFor(rack, 6, avail, plan) == 0);
        int p = rkRigPlanN(avail, rc, none, 0, 6, 30, 0, plan);
        CHECK(p >= 30 && planValid(avail, plan, 6, 0));
        int s = swapsFor(rack, 6, avail, plan);
        CHECK(s >= 1 && s <= 3);                       // one run of three goes up
    }
    // fewest swaps: black 1-13 plus a red 5 (14 tiles) keeps 13: black 1-11 and
    // 11-13, so only the red 5 goes
    {
        int rack[14][3]; int rc[NCOL][NNUM + 1]; memset(rc, 0, sizeof rc);
        for (int i = 0; i < 13; i++) { rack[i][0] = 0; rack[i][1] = i + 1; rack[i][2] = 0; }
        rack[13][0] = 1; rack[13][1] = 5; rack[13][2] = 0;
        for (int i = 0; i < 14; i++) rc[rack[i][0]][rack[i][1]]++;
        int p = rkRigPlanN(avail, rc, none, 0, 14, 0, 0, plan);
        CHECK(p > 0 && planValid(avail, plan, 14, 0));
        CHECK(swapsFor(rack, 14, avail, plan) == 1);
        CHECK(p == 91 + 11);
    }

    // two jokers, random spread over 1..13 (seed != 0)
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) avail[c][n] = 2;
    {
        int low = 0, allHigh = 0;
        for (unsigned seed = 1; seed <= 40; seed++) {
            for (int n = 6; n <= 20; n += 14) {
                int p = rkRigPlanN(avail, none, none, 2, n, 0, seed * 7919u, plan);
                CHECK(p > 0 && planValid(avail, plan, n, 2) && planPoints(plan, n) == p);
            }
            int p = rkRigPlanN(avail, none, none, 2, 14, 30, seed * 7919u, plan);
            CHECK(p >= 30 && planValid(avail, plan, 14, 2));
            int lo = 0, hi = 1;
            for (int k = 0; k < 14; k++) { if (plan[k][1] <= 6) lo = 1; if (plan[k][1] < 10) hi = 0; }
            low += lo; allHigh += hi;
        }
        CHECK(low >= 30);          // most hands hold a number of 6 or less
        CHECK(allHigh == 0);       // never only 10-13
        // seed 0 stays the highest-points hand
        CHECK(rkRigPlanN(avail, none, none, 0, 14, 0, 0, plan) > rkRigPlanN(avail, none, none, 0, 14, 0, 5u, plan + 64));
    }
    // numbers another player holds are avoided while there is room elsewhere
    {
        int opp[NCOL][NNUM + 1]; memset(opp, 0, sizeof opp);
        for (int n = 1; n <= NNUM; n++) opp[0][n] = 1;           // black: one copy of each held
        for (int n = 1; n <= NNUM; n++) avail[0][n] = 1;         // so one copy left to me
        for (unsigned seed = 1; seed <= 20; seed++) {
            int p = rkRigPlanN(avail, none, opp, 2, 14, 0, seed, plan);
            CHECK(p > 0 && planValid(avail, plan, 14, 2));
            int black = 0;
            for (int k = 0; k < 14; k++) black += plan[k][0] == 0;
            CHECK(black == 0);
        }
        for (int n = 1; n <= NNUM; n++) avail[0][n] = 2;
    }
    // one joker per run: 3 tiles hold one joker, not two (the glue then tries fewer)
    CHECK(rkRigPlanN(avail, none, none, 1, 3, 0, 9u, plan) > 0 && planValid(avail, plan, 3, 1));
    CHECK(rkRigPlanN(avail, none, none, 2, 3, 0, 9u, plan) == 0);
    CHECK(rkRigPlanN(avail, none, none, 3, 6, 0, 9u, plan) == 0);   // at most two jokers
    // the match brings both jokers from the stack, and keeps a joker already on the rack
    {
        int rack[14][3];
        for (int i = 0; i < 14; i++) { rack[i][0] = i % 4; rack[i][1] = 1 + i % 13; rack[i][2] = 0; }
        rack[5][2] = 1; rack[5][0] = 0; rack[5][1] = 0;            // a joker on my rack
        int rc[NCOL][NNUM + 1]; memset(rc, 0, sizeof rc);
        for (int i = 0; i < 14; i++) if (!rack[i][2]) rc[rack[i][0]][rack[i][1]]++;
        int p = rkRigPlanN(avail, rc, none, 2, 14, 0, 77u, plan);
        CHECK(p > 0 && planValid(avail, plan, 14, 2));
        static int stack[120][3]; int nStack = 0, keep[14], give[14], take[14];
        stack[nStack][0] = 0; stack[nStack][1] = 0; stack[nStack][2] = 1; nStack++;   // the other joker
        for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) {
            stack[nStack][0] = c; stack[nStack][1] = n; stack[nStack][2] = 0; nStack++;
        }
        int ns = rkRigMatch((const int (*)[3])rack, 14, (const int (*)[3])stack, nStack,
                            (const int (*)[2])plan, keep, give, take);
        CHECK(ns > 0 && keep[5] == 1);
        int jokersAfter = 1, tookJ = 0;
        for (int k = 0; k < ns; k++) if (stack[take[k]][2]) { jokersAfter++; tookJ++; }
        CHECK(jokersAfter == 2 && tookJ == 1);
    }

    // ---- rig match: which rack cards stay, which swap with which stack card ----
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) avail[c][n] = 2;
    CHECK(rkRigPlanN(avail, none, none, 0, 14, 0, 0, plan) > 0);
    int rack[14][3], stack[106][3], nStack = 0, keep[14], give[14], take[14];
    // the stack holds both copies of every numbered tile and a joker
    // rack: three plan tiles (first three of the plan) + 11 low tiles, one a joker
    for (int i = 0; i < 3; i++) { rack[i][0] = plan[i][0]; rack[i][1] = plan[i][1]; rack[i][2] = 0; }
    for (int i = 3; i < 14; i++) { rack[i][0] = i % 4; rack[i][1] = 1 + i % 5; rack[i][2] = 0; }
    rack[13][2] = 1;                                   // one joker on the rack: swapped out
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) for (int q = 0; q < 2; q++) {
        stack[nStack][0] = c; stack[nStack][1] = n; stack[nStack][2] = 0; nStack++;
    }
    stack[nStack][0] = 0; stack[nStack][1] = 0; stack[nStack][2] = 1; nStack++;   // a joker
    int ns = rkRigMatch((const int (*)[3])rack, 14, (const int (*)[3])stack, nStack,
                        (const int (*)[2])plan, keep, give, take);
    CHECK(ns >= 0 && ns <= 11);
    {
        // apply the swaps and check the rack is exactly the plan
        int after[14][3]; memcpy(after, rack, sizeof after);
        int usedStack[106]; memset(usedStack, 0, sizeof usedStack);
        int givenRack[14]; memset(givenRack, 0, sizeof givenRack);
        for (int k = 0; k < ns; k++) {
            CHECK(!keep[give[k]] && !givenRack[give[k]] && !usedStack[take[k]]);
            CHECK(!stack[take[k]][2]);                 // never takes a joker from the stack
            givenRack[give[k]] = 1; usedStack[take[k]] = 1;
            memcpy(after[give[k]], stack[take[k]], sizeof after[0]);
        }
        int need[NCOL][NNUM + 1]; memset(need, 0, sizeof need);
        for (int i = 0; i < 14; i++) need[plan[i][0]][plan[i][1]]++;
        for (int i = 0; i < 14; i++) {
            CHECK(!after[i][2]);
            need[after[i][0]][after[i][1]]--;
        }
        int bad = 0;
        for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) bad += need[c][n] != 0;
        CHECK(bad == 0);
    }
    // already the plan: nothing to swap
    for (int i = 0; i < 14; i++) { rack[i][0] = plan[i][0]; rack[i][1] = plan[i][1]; rack[i][2] = 0; }
    CHECK(rkRigMatch((const int (*)[3])rack, 14, (const int (*)[3])stack, nStack,
                     (const int (*)[2])plan, keep, give, take) == 0);
    // the stack lacks a needed tile: nothing is changed
    for (int i = 0; i < 14; i++) { rack[i][0] = 0; rack[i][1] = 1; rack[i][2] = 0; }
    nStack = 1; stack[0][0] = 0; stack[0][1] = 1; stack[0][2] = 0;
    CHECK(rkRigMatch((const int (*)[3])rack, 14, (const int (*)[3])stack, nStack,
                     (const int (*)[2])plan, keep, give, take) == -1);

    // ---- AI draw rig: the stack tiles that help the AI's rack least ----
    {
        int rc[NCOL][NNUM + 1]; memset(rc, 0, sizeof rc);
        rc[0][5] = 1; rc[0][6] = 1; rc[1][9] = 1;              // black 5 6, red 9
        int stack[6][3] = { {0,7,0}, {2,9,0}, {0,0,1}, {3,1,0}, {3,13,0}, {0,4,0} };
        int pick[3];
        // black 7 and 4 extend the run, blue 9 makes a group: the far tiles go first,
        // the higher of the two first; the joker is never picked
        CHECK(rkDrawPick((const int (*)[NNUM + 1])rc, 0, (const int (*)[3])stack, 6, 2, pick) == 2);
        CHECK(pick[0] == 4 && pick[1] == 3);
        CHECK(rkDrawUse((const int (*)[NNUM + 1])rc, 0, 0, 7) > rkDrawUse((const int (*)[NNUM + 1])rc, 0, 3, 13));
        CHECK(rkDrawUse((const int (*)[NNUM + 1])rc, 0, 2, 9) > rkDrawUse((const int (*)[NNUM + 1])rc, 0, 3, 13));
        int onlyJ[1][3] = { {0,0,1} };
        CHECK(rkDrawPick((const int (*)[NNUM + 1])rc, 0, (const int (*)[3])onlyJ, 1, 1, pick) == 0);
    }

    if (fails) { printf("%d check(s) failed\n", fails); return 1; }
    printf("all bot-core checks passed\n");
    return 0;
}
