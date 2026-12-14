// Host test for AUTO's turn handling (the RK_TURN_CORE region of Tweak.xm).
//
//   awk '/RK_TURN_CORE_BEGIN/,/RK_TURN_CORE_END/' Tweak.xm > /tmp/rk_turn_core.h
//   cc -std=c99 -Wall -Wno-unused-function -I. -I/tmp -o /tmp/turn_core_test tests/turn_core_test.c && /tmp/turn_core_test
//
// Run from the repository root. Exits non-zero on the first failed check.
#include <stdio.h>
#include <string.h>
#include "rksolver.h"
#include "rk_turn_core.h"

static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

static void add(RKResult *r, int kind, int n, const int *nums) {
    RKSet *s = &r->sets[r->nSets++];
    s->kind = (unsigned char)kind; s->n = (unsigned char)n;
    for (int q = 0; q < n; q++) s->t[q].num = (unsigned char)nums[q];
}

int main(void) {
    // points: run 10-11-12 (33), group of 7s with a joker standing in (21)
    static RKResult r;
    memset(&r, 0, sizeof r);
    int run[] = { 10, 11, 12 }, grp[] = { 7, 7, 7 };
    add(&r, RK_SET_RUN, 3, run);
    CHECK(rkResultPoints(&r) == 33);
    add(&r, RK_SET_GROUP, 3, grp);
    r.sets[1].t[2].joker = 1;
    CHECK(rkResultPoints(&r) == 54);

    // jokers count toward rack tiles placed: r holds one joker (in the group of 7s)
    CHECK(rkJokersInSets(&r) == 1);
    r.placed = 5;
    CHECK(rkRackTilesPlaced(&r, 0) == 6);
    CHECK(rkRackTilesPlaced(&r, 1) == 5);
    CHECK(rkRackTilesPlaced(&r, 3) == 5);                  // never below `placed`
    r.placed = -1;
    CHECK(rkRackTilesPlaced(&r, 0) == -1);

    // after the first meld: play only when the whole rack goes down (going out)
    CHECK(rkTurnChoice(0, 5, 0, 0, 30) == RK_TURN_DRAW);      // nothing to place
    CHECK(rkTurnChoice(-1, 5, 0, 0, 30) == RK_TURN_DRAW);     // infeasible
    CHECK(rkTurnChoice(3, 5, 0, 30, 30) == RK_TURN_DRAW);     // some but not all
    CHECK(rkTurnChoice(9, 14, 0, 226, 30) == RK_TURN_DRAW);   // the device case: 9 of 14
    CHECK(rkTurnChoice(5, 5, 0, 6, 30) == RK_TURN_PLAY);      // all, after first meld
    CHECK(rkTurnChoice(5, 5, 1, 29, 30) == RK_TURN_DRAW);     // all, first meld short of 30
    CHECK(rkTurnChoice(5, 5, 1, 30, 30) == RK_TURN_PLAY);
    // before the first meld: any 30-point meld is played, rack left over or not
    CHECK(rkTurnChoice(3, 14, 1, 35, 30) == RK_TURN_PLAY);
    CHECK(rkTurnChoice(3, 14, 1, 29, 30) == RK_TURN_DRAW);
    CHECK(rkTurnChoice(0, 14, 1, 0, 30) == RK_TURN_DRAW);     // nothing to meld
    CHECK(rkTurnChoice(-1, 14, 1, 40, 30) == RK_TURN_DRAW);   // infeasible
    CHECK(rkTurnChoice(0, 0, 0, 0, 30) == RK_TURN_DRAW);      // rack unreadable / empty
    CHECK(rkTurnChoice(6, 5, 0, 30, 30) == RK_TURN_DRAW);     // miscount: never play

    // through the real solver, rack only (empty board)
    {
        int board[NCOL][NNUM + 1], rack[NCOL][NNUM + 1];
        static RKResult res;
        memset(board, 0, sizeof board); memset(rack, 0, sizeof rack);
        rack[2][10] = rack[2][11] = rack[2][12] = 1;               // red 10-11-12
        rack[1][1] = rack[3][5] = 1;                               // + 2 loose tiles
        int placed = rk_solve_ex(board, rack, 0, 0, &res);
        CHECK(placed == 3 && rkResultPoints(&res) == 33);
        // first meld of 33 is played though 2 tiles stay on the rack
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 5, 1, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_PLAY);
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 5, 0, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_DRAW);
        memset(rack, 0, sizeof rack);
        rack[2][10] = rack[2][11] = rack[2][12] = 1;               // red 10-11-12 alone: goes out
        placed = rk_solve_ex(board, rack, 0, 0, &res);
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 3, 1, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_PLAY);
        memset(rack, 0, sizeof rack);
        rack[0][1] = rack[0][2] = rack[0][3] = 1;                  // black 1-2-3: 6 points
        placed = rk_solve_ex(board, rack, 0, 0, &res);
        CHECK(placed == 3 && rkResultPoints(&res) == 6);
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 3, 1, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_DRAW);
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 3, 0, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_PLAY);
        memset(rack, 0, sizeof rack);
        rack[0][9] = rack[0][10] = 1;          // black 9-10 + rack joker: 3 tiles, all go down
        placed = rk_solve_ex(board, rack, 0, 1, &res);
        CHECK(placed == 2 && (rkResultPoints(&res) == 27 || rkResultPoints(&res) == 30));
        CHECK(rkRackTilesPlaced(&res, 0) == 3);
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 3, 0, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_PLAY);
    }

    // first-meld floor: retry without low numbers until 30 points
    {
        int rack[NCOL][NNUM + 1];
        static RKResult res;
        memset(rack, 0, sizeof rack);
        rack[2][10] = rack[2][11] = rack[2][12] = 1;               // red 10-11-12 = 33
        CHECK(rkFirstMeldFloor(rack, 0, RK_MIN_FIRST_MELD, &res) == 1);
        memset(rack, 0, sizeof rack);
        rack[2][8] = rack[2][9] = rack[2][10] = 1;                 // red 8-9-10 = 27, or
        rack[0][10] = rack[1][10] = 1;                             // the 10s group = 30
        int f = rkFirstMeldFloor(rack, 0, RK_MIN_FIRST_MELD, &res);
        CHECK(f == 1 || f == 9);
        CHECK(res.placed == 3 && rkResultPoints(&res) == 30);
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 5, 1, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_PLAY);
        memset(rack, 0, sizeof rack);
        rack[0][1] = rack[0][2] = rack[0][3] = 1;                  // black 1-2-3: 6 points
        rack[1][7] = rack[3][13] = 1;
        CHECK(rkFirstMeldFloor(rack, 0, RK_MIN_FIRST_MELD, &res) == 0);
        memset(rack, 0, sizeof rack);
        rack[0][1] = rack[0][2] = rack[0][3] = 1;                  // black 1-2-3 (6) and
        rack[1][9] = rack[1][10] = 1;                              // blue 9-10 + joker = 30
        f = rkFirstMeldFloor(rack, 1, RK_MIN_FIRST_MELD, &res);
        CHECK(f >= 1 && rkResultPoints(&res) >= 30);
        // the joker goes to red 1-?-3-4 (10 points) in the plain solve, but the
        // 11s group (blue 11, black 11, joker) makes 33: the floor finds it
        memset(rack, 0, sizeof rack);
        rack[1][11] = rack[3][11] = 1;
        rack[2][1] = rack[2][3] = rack[2][4] = 1;
        {
            int b0[NCOL][NNUM + 1]; memset(b0, 0, sizeof b0);
            rk_solve_ex(b0, rack, 0, 1, &res);
            CHECK(rkResultPoints(&res) < 30);
        }
        CHECK(rkFirstMeldFloor(rack, 1, RK_MIN_FIRST_MELD, &res) == 2);
        CHECK(rkResultPoints(&res) >= 30);
        CHECK(rkTurnChoice(rkRackTilesPlaced(&res, 0), 6, 1, rkResultPoints(&res), RK_MIN_FIRST_MELD) == RK_TURN_PLAY);
        memset(rack, 0, sizeof rack);
        CHECK(rkFirstMeldFloor(rack, 2, RK_MIN_FIRST_MELD, &res) == 0);   // jokers alone
    }

    RKTurn t; memset(&t, 0, sizeof t);
    // never acts while whose turn it is cannot be read
    for (int i = 0; i < 10; i++) CHECK(rkTurnPoll(&t, -1, 0, i) == RK_TA_NONE);
    // never acts on someone else's turn
    for (int i = 0; i < 10; i++) CHECK(rkTurnPoll(&t, 0, 0, i) == RK_TA_NONE);
    // my turn: settles for one poll, then decides once
    CHECK(rkTurnPoll(&t, 1, 0, 20) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, 1, 0, 20.5) == RK_TA_DECIDE);
    rkTurnRunStarted(&t);
    CHECK(rkTurnPoll(&t, 1, 1, 21) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, -1, 1, 21.5) == RK_TA_NONE);      // unreadable mid-run: keep going
    CHECK(t.phase == RK_PH_BUSY);
    rkTurnEndSent(&t, 22, 4);
    CHECK(rkTurnPoll(&t, 1, 0, 23) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, 0, 0, 24) == RK_TA_END_OK);       // turn passed on
    CHECK(rkTurnPoll(&t, 0, 0, 25) == RK_TA_NONE);

    // next turn: draw that never takes -> one retry, then give up for the turn
    CHECK(rkTurnPoll(&t, 1, 0, 30) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, 1, 0, 30.5) == RK_TA_DECIDE);
    rkTurnEndSent(&t, 30.5, 4);
    CHECK(rkTurnPoll(&t, 1, 0, 33) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, 1, 0, 35) == RK_TA_END_RETRY);
    rkTurnEndSent(&t, 35, 4);
    CHECK(rkTurnPoll(&t, 1, 0, 40) == RK_TA_END_FAIL);
    for (int i = 0; i < 10; i++) CHECK(rkTurnPoll(&t, 1, 0, 41 + i) == RK_TA_NONE);  // once per turn
    // the turn ending under a running placement stops it
    CHECK(rkTurnPoll(&t, 0, 0, 60) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, 1, 0, 61) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, 1, 0, 61.5) == RK_TA_DECIDE);
    rkTurnRunStarted(&t);
    CHECK(rkTurnPoll(&t, 0, 1, 70) == RK_TA_STOPRUN);
    // gave up mid-turn: nothing more until the next turn
    CHECK(rkTurnPoll(&t, 1, 0, 80) == RK_TA_NONE);
    CHECK(rkTurnPoll(&t, 1, 0, 80.5) == RK_TA_DECIDE);
    rkTurnGiveUp(&t);
    for (int i = 0; i < 10; i++) CHECK(rkTurnPoll(&t, 1, 0, 81 + i) == RK_TA_NONE);

    // picking the current player by name (names from BaseGameData on the device)
    CHECK(rkCurNameScore("get_CurrentSeatClient") > 0);
    CHECK(rkCurNameScore("CurrentSeat") > 0);
    CHECK(rkCurNameScore("get_LowestSeatActiveClient") < 0);
    CHECK(rkCurNameScore("get_ActiveGameClients") > 0);   // a list: dropped by its return type
    CHECK(rkCurNameScore("CurrentTurnNum") < 0);
    CHECK(rkCurNameScore("EndOfCurrentTurnServerTimeSec") < 0);
    CHECK(rkCurNameScore("TurnOrder") < 0);
    CHECK(rkCurNameScore("TurnTimeIndex") < 0);
    CHECK(rkCurNameScore("get_PlayAgainPlayersCount") < 0);
    CHECK(rkCurNameScore("get_QualifiedGameClients") < 0);
    CHECK(rkCurNameScore("MasterID") < 0);
    CHECK(rkCurNameScore(NULL) < 0);
    CHECK(rkCurNameScore("get_CurrentSeatClient") > rkCurNameScore("get_ActiveGameClients"));

    printf(fails ? "%d check(s) failed\n" : "all turn-core checks passed\n", fails);
    return fails != 0;
}
