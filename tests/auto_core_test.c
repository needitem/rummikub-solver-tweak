// Host test for the AUTO placement core (the RK_AUTO_CORE region of Tweak.xm).
//
//   awk '/RK_AUTO_CORE_BEGIN/,/RK_AUTO_CORE_END/' Tweak.xm > /tmp/rk_auto_core.h
//   cc -std=c99 -Wall -Wno-unused-function -I/tmp -o /tmp/auto_core_test tests/auto_core_test.c && /tmp/auto_core_test
//
// Run from the repository root. Exits non-zero when a check fails.
#include <stdio.h>
#include <string.h>
#include <limits.h>
#include "rk_auto_core.h"

static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

static RKLiveTile T[256];
static int nT;
static void board(int id, int x, int y) { RKLiveTile t = { id, 2, x, y }; T[nT++] = t; }
static void rack(int id, int x) { RKLiveTile t = { id, 1, x, 0 }; T[nT++] = t; }

int main(void) {
    static RKLiveIndex L;
    int x, y;

    // The device board: columns 97..117, rows 100..106, every row in use but row
    // 106 only on its left. A clean 3-strip fits inside, so nothing goes past.
    nT = 0;
    for (int r = 100; r <= 105; r++)
        for (int c = 97; c <= 117; c++) board(r * 100 + c, c, r);
    board(1, 97, 106); board(2, 98, 106); board(3, 99, 106);
    rkIndexLive(&L, T, nT, 97, 100, 21, 7);
    CHECK(rkFreeStrip(&L, 3, 1, 1, &x, &y) && y == 106 && x >= 101 && x + 3 <= 97 + 21);
    CHECK(rkFreeStrip(&L, 3, 1, 0, &x, &y) && y == 106);

    // Board full inside: only the row past it is left, and only while growing.
    nT = 0;
    for (int r = 100; r <= 106; r++)
        for (int c = 97; c <= 117; c++) board(r * 100 + c, c, r);
    rkIndexLive(&L, T, nT, 97, 100, 21, 7);
    CHECK(rkFreeStrip(&L, 3, 1, 1, &x, &y) && y == 107);
    CHECK(!rkFreeStrip(&L, 3, 1, 0, &x, &y));
    CHECK(!rkFreeStrip(&L, 3, 0, 0, &x, &y));

    // An untouched row inside the board beats the row past it.
    nT = 0;
    board(1, 97, 100); board(2, 98, 100); board(3, 99, 100);
    rkIndexLive(&L, T, nT, 97, 100, 21, 3);
    CHECK(rkFreeStrip(&L, 3, 1, 1, &x, &y) && y == 101);

    // A refused drop past the board stops further growth for the run; a refused
    // move inside the board does not.
    {
        static RKPlanSet sets[1];
        static int queue[1] = { 0 };
        static int ids[3] = { 10, 11, 12 };
        RKPlan P; memset(&P, 0, sizeof P); memset(sets, 0, sizeof sets);
        sets[0].off = 0; sets[0].n = 3;
        P.ids = ids; P.sets = sets; P.queue = queue; P.qcount = 1; P.nsets = 1;

        // all rows full; the set's three tiles sit on the rack
        nT = 0;
        for (int r = 100; r <= 106; r++)
            for (int c = 97; c <= 117; c++) board(r * 100 + c, c, r);
        rack(10, 0); rack(11, 1); rack(12, 2);
        rkIndexLive(&L, T, nT, 97, 100, 21, 7);
        int idle = 0; RKMove mv;
        CHECK(rkAutoStep(&L, &P, &idle, &mv) == 1 && mv.ty == 107 && mv.len == 3 && P.growTried);
        rkAutoFeedback(&P, 0, 1);                  // refused
        CHECK(P.noGrow && !P.growTried);
        idle = 0;
        CHECK(rkAutoStep(&L, &P, &idle, &mv) == 0 && P.abandoned == 1);   // nowhere left: give up

        RKPlan Q; memset(&Q, 0, sizeof Q);
        Q.growTried = 0;
        rkAutoFeedback(&Q, -1, 1);                 // bad set index: ignored
        CHECK(!Q.noGrow);
    }

    // ---- OOB protection: core pinned at left edge (x=100) needing left-grow must NOT aim at x=99 ----
    {
        static RKPlanSet sets[1];
        static int queue[1] = { 0 };
        static int ids[4] = { 21, 75, 76, 24 };
        RKPlan P; memset(&P, 0, sizeof P); memset(sets, 0, sizeof sets);
        sets[0].off = 0; sets[0].n = 4;
        P.ids = ids; P.sets = sets; P.queue = queue; P.qcount = 1; P.nsets = 1;

        nT = 0;
        rack(21, 5);
        board(75, 100, 103); board(76, 101, 103); board(24, 102, 103);
        rkIndexLive(&L, T, nT, 100, 100, 12, 4);
        int idle = 0; RKMove mv;
        CHECK(rkAutoStep(&L, &P, &idle, &mv) == 1);
        CHECK(mv.tx >= L.bx && mv.tx + mv.len <= L.bx + L.bw);
        CHECK(mv.ty != 103 || mv.tx != 99);        // relocated to a clean strip instead of x=99
    }

    // ---- OOB protection: core pinned at right edge (x=108..111 on 100..111) must NOT aim at x=112 ----
    {
        static RKPlanSet sets[1];
        static int queue[1] = { 0 };
        static int ids[5] = { 93, 41, 52, 96, 44 };
        RKPlan P; memset(&P, 0, sizeof P); memset(sets, 0, sizeof sets);
        sets[0].off = 0; sets[0].n = 5;
        P.ids = ids; P.sets = sets; P.queue = queue; P.qcount = 1; P.nsets = 1;

        nT = 0;
        board(93, 108, 100); board(41, 109, 100); board(52, 110, 100); board(96, 111, 100);
        rack(44, 4);
        rkIndexLive(&L, T, nT, 100, 100, 12, 4);
        int idle = 0; RKMove mv;
        CHECK(rkAutoStep(&L, &P, &idle, &mv) == 1);
        CHECK(mv.tx >= L.bx && mv.tx + mv.len <= L.bx + L.bw);
    }

    // ---- Collision avoidance: prefers unobstructed left-grow over occupied right-grow ----
    {
        static RKPlanSet sets[1];
        static int queue[1] = { 0 };
        static int ids[4] = { 1, 2, 3, 4 };
        RKPlan P; memset(&P, 0, sizeof P); memset(sets, 0, sizeof sets);
        sets[0].off = 0; sets[0].n = 4;
        P.ids = ids; P.sets = sets; P.queue = queue; P.qcount = 1; P.nsets = 1;

        nT = 0;
        rack(1, 0); board(2, 103, 100); board(3, 104, 100); rack(4, 1);
        board(99, 105, 100);                       // foreign tile blocking right-grow at 105
        rkIndexLive(&L, T, nT, 100, 100, 12, 4);
        int idle = 0; RKMove mv;
        CHECK(rkAutoStep(&L, &P, &idle, &mv) == 1);
        CHECK(mv.start == 0 && mv.len == 1 && mv.tx == 102 && mv.ty == 100);
    }

    printf(fails ? "%d check(s) failed\n" : "all auto-core checks passed\n", fails);
    return fails != 0;
}
