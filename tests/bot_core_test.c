// Host test for the bot-match gate (RK_GATE_CORE) and the deck rig plan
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

// every plan tile is available and the 14 form 4/4/3/3 runs in distinct colours
static int planValid(const int avail[NCOL][NNUM + 1], int plan[14][2]) {
    int used[NCOL][NNUM + 1]; memset(used, 0, sizeof used);
    int colours = 0;
    static const int lens[4] = { 4, 4, 3, 3 };
    int k = 0;
    for (int r = 0; r < 4; r++) {
        const int c = plan[k][0];
        if (colours >> c & 1) return 0;
        colours |= 1 << c;
        for (int q = 0; q < lens[r]; q++, k++) {
            if (plan[k][0] != c) return 0;
            if (q && plan[k][1] != plan[k - 1][1] + 1) return 0;
            if (++used[c][plan[k][1]] > avail[c][plan[k][1]]) return 0;
        }
    }
    return 1;
}

int main(void) {
    // ---- gate: everything must be known and right, else off ----
    RKGateIn g = botMatch();
    CHECK(rkGateDecide(&g, 0) == RK_GATE_OK);
    CHECK(rkGateDecide(&g, 1) == RK_GATE_OK);
    CHECK(rkGateDecide(NULL, 0) == RK_GATE_NODATA);
    g = botMatch(); g.readable = 0;          CHECK(rkGateDecide(&g, 0) == RK_GATE_NODATA);
    g = botMatch(); g.playersType = 0;       CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTSINGLE);  // Multiplayer
    g = botMatch(); g.playersType = 2;       CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTSINGLE);  // Private
    g = botMatch(); g.playersType = -1;      CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTSINGLE);
    g = botMatch(); g.humans = 2;            CHECK(rkGateDecide(&g, 0) == RK_GATE_HUMANS);
    g = botMatch(); g.humans = -1;           CHECK(rkGateDecide(&g, 0) == RK_GATE_HUMANS);
    g = botMatch(); g.othersNotAI = 1;       CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTAI);
    g = botMatch(); g.othersNotAI = -1;      CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTAI);
    g = botMatch(); g.clients = 1;           CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTAI);
    g = botMatch(); g.clients = -1;          CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTAI);
    g = botMatch(); g.competition = 1;       CHECK(rkGateDecide(&g, 0) == RK_GATE_COMPETITION);
    g = botMatch(); g.competition = -1;      CHECK(rkGateDecide(&g, 0) == RK_GATE_COMPETITION);
    g = botMatch(); g.offline = 0;           CHECK(rkGateDecide(&g, 0) == RK_GATE_ONLINE);
    g = botMatch(); g.offline = -1;          CHECK(rkGateDecide(&g, 0) == RK_GATE_ONLINE);
    // practice online: OfflineMode off, but a room nobody else can join
    g = botMatch(); g.offline = 0; g.soloRoom = 1;  CHECK(rkGateDecide(&g, 0) == RK_GATE_OK);
                                                    CHECK(rkGateDecide(&g, 1) == RK_GATE_OK);
    g = botMatch(); g.offline = 0; g.soloRoom = 0;  CHECK(rkGateDecide(&g, 0) == RK_GATE_ONLINE);
    g = botMatch(); g.offline = -1; g.soloRoom = -1; CHECK(rkGateDecide(&g, 0) == RK_GATE_ONLINE);
    // a solo room never lifts the other checks
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.humans = 2;      CHECK(rkGateDecide(&g, 0) == RK_GATE_HUMANS);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.othersNotAI = 1; CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTAI);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.playersType = 0; CHECK(rkGateDecide(&g, 0) == RK_GATE_NOTSINGLE);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.competition = 1; CHECK(rkGateDecide(&g, 0) == RK_GATE_COMPETITION);
    g = botMatch(); g.offline = 0; g.soloRoom = 1; g.affectsScore = 1; CHECK(rkGateDecide(&g, 1) == RK_GATE_SCORE);
    // master and score only matter for the rig
    g = botMatch(); g.master = 0;            CHECK(rkGateDecide(&g, 0) == RK_GATE_OK);
                                             CHECK(rkGateDecide(&g, 1) == RK_GATE_NOTMASTER);
    g = botMatch(); g.master = -1;           CHECK(rkGateDecide(&g, 1) == RK_GATE_NOTMASTER);
    g = botMatch(); g.affectsScore = 1;      CHECK(rkGateDecide(&g, 0) == RK_GATE_OK);
                                             CHECK(rkGateDecide(&g, 1) == RK_GATE_SCORE);
    g = botMatch(); g.affectsScore = -1;     CHECK(rkGateDecide(&g, 1) == RK_GATE_SCORE);
    for (int c = RK_GATE_OK; c <= RK_GATE_SCORE; c++) CHECK(rkGateWhy(c) && rkGateWhy(c)[0]);

    // ---- rig plan ----
    int avail[NCOL][NNUM + 1], plan[14][2];
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) avail[c][n] = 2;
    // full set available: 10-13 x2 (46 each) + 11-13 x2 (36 each) = 164
    CHECK(rkRigPlan(avail, plan) == 164 && planValid(avail, plan));
    // a missing 12 in one colour pushes that colour's run down, the plan stays valid
    avail[2][12] = 0;
    int p = rkRigPlan(avail, plan);
    CHECK(p > 0 && p < 164 && planValid(avail, plan));
    // a colour with no 3 in a row: no 4-colour plan
    memset(avail, 0, sizeof avail);
    for (int c = 0; c < 3; c++) for (int n = 1; n <= NNUM; n++) avail[c][n] = 1;
    for (int n = 1; n <= NNUM; n += 2) avail[3][n] = 1;
    CHECK(rkRigPlan(avail, plan) == 0);

    // ---- rig match: which rack cards stay, which swap with which stack card ----
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) avail[c][n] = 2;
    CHECK(rkRigPlan(avail, plan) == 164);
    int rack[14][3], stack[106][3], nStack = 0, keep[14], give[14], take[14];
    // rack: three plan tiles (first three of the plan) + 11 low tiles + no jokers
    for (int i = 0; i < 3; i++) { rack[i][0] = plan[i][0]; rack[i][1] = plan[i][1]; rack[i][2] = 0; }
    for (int i = 3; i < 14; i++) { rack[i][0] = i % 4; rack[i][1] = 1 + i % 5; rack[i][2] = 0; }
    rack[13][2] = 1;                                   // one joker on the rack: swapped out
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) {
        stack[nStack][0] = c; stack[nStack][1] = n; stack[nStack][2] = 0; nStack++;
    }
    stack[nStack][0] = 0; stack[nStack][1] = 0; stack[nStack][2] = 1; nStack++;   // a joker
    int ns = rkRigMatch((const int (*)[3])rack, 14, (const int (*)[3])stack, nStack,
                        (const int (*)[2])plan, keep, give, take);
    CHECK(ns == 11);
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

    if (fails) { printf("%d check(s) failed\n", fails); return 1; }
    printf("all bot-core checks passed\n");
    return 0;
}
