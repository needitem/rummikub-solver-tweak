// rksolve — Rummikub max-tiles-placed solver (Den Hertog & Hulshof DP).
//
// Objective: maximise the number of REAL numbered tiles used on the table,
// subject to (a) every table tile being used (lower bound), (b) not exceeding
// the available tiles (upper bound), (c) all board jokers being placed.
// Rack tiles placed = (max real tiles used) - (numbered tiles already on board).
//
// Sets:  runs  = same colour, >=3 consecutive numbers
//        groups= same number, 3 or 4 tiles of distinct colours
// Jokers substitute any single tile in a run or group.
//
// State is swept number by number (1..N). Per colour we carry how many runs end
// at the previous number with length 1, 2, or >=3 (x1,x2,x3); runs of length 1/2
// MUST continue, length>=3 MAY stop. Runs per colour are capped at 2 (two copies
// per tile); jokers can fill positions within those runs.
//
// Build (standalone test):  cc -O2 -o rksolve solver/rksolve.c
// Reads a board/rack spec on stdin (see main) and prints the optimum.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NCOL 4
#define NNUM 13
#define MAXRUN 2          // max simultaneous runs per colour (2 copies)
#define NEG (-1000000)

// ---- per-colour run carry state: (x1,x2,x3) with x1+x2+x3 <= MAXRUN ----
// Enumerate all such triples into a small table (built once; always 10 entries).
#define RK_NTRI 10                                   // gTriN, constant
#define RK_NPC (RK_NTRI * RK_NTRI * RK_NTRI * RK_NTRI) // packed colour states
static int gTriN;                 // number of triples
static int gTri[16][3];           // triple table
static int gTriIdx[3][3][3];      // (x1,x2,x3) -> index
static int gTriBuilt;

static void buildTriples(void) {
    if (gTriBuilt) return;
    gTriN = 0;
    memset(gTriIdx, -1, sizeof(gTriIdx));
    for (int a = 0; a <= MAXRUN; a++)
        for (int b = 0; a + b <= MAXRUN; b++)
            for (int c = 0; a + b + c <= MAXRUN; c++) {
                gTri[gTriN][0] = a; gTri[gTriN][1] = b; gTri[gTriN][2] = c;
                gTriIdx[a][b][c] = gTriN; gTriN++;
            }
    gTriBuilt = 1;
}

// Problem input.
static int lo[NCOL][NNUM + 1];    // must-use (board) count per colour/number
static int hi[NCOL][NNUM + 1];    // available (board+rack) count
static int jokLo, jokHi;          // joker must-use / available

// ---- group stage: which joker counts can join gc[k] real tiles per colour ----
// At one number, colour k puts gc[k] (0..2) real tiles into groups. A group holds 3
// or 4 tiles, at least one real, each real colour at most once, jokers filling the
// rest. With G groups (max(gc) <= G <= sum(gc)), the real tiles can be spread so the
// group sizes differ by at most 1 (deal the copies round-robin; a colour has <= G
// copies, so it never lands twice in one group), which needs the fewest jokers,
// rkGrpLo(G); every count up to 4G - sum then fits by topping groups up to 4 tiles.
// The feasible joker counts are the union of [rkGrpLo(G), 4G - sum] over G; it is
// not always an interval (4 single colours: 0 or >= 2 jokers, never 1). rkGrpLo is
// nondecreasing in G, so the minimum count is rkGrpLo(max(gc)).
#define RK_GMAX (2 * NCOL)            // most groups at one number (one real tile each)
#define RK_NEEDMAX (3 * RK_GMAX)      // most group jokers at one number (3 per real tile)

static int rkGrpLo(int G, int sum) {
    const int q = sum / G, r = sum % G;   // r groups of q+1 reals, G-r groups of q
    return r * (q + 1 < 3 ? 2 - q : 0) + (G - r) * (q < 3 ? 3 - q : 0);
}

// Bit n set iff the real tiles gc[0..3] (each 0..2) at one number can form groups
// together with exactly n jokers. gc == 0 takes no groups: only n = 0.
static unsigned groupsJokerMask(const int gc[NCOL]) {
    int mx = 0, sum = 0;
    for (int k = 0; k < NCOL; k++) { if (gc[k] > mx) mx = gc[k]; sum += gc[k]; }
    if (sum == 0) return 1u;
    unsigned m = 0;
    for (int G = mx; G <= sum; G++)
        for (int n = rkGrpLo(G, sum); n <= 4 * G - sum && n <= RK_NEEDMAX; n++) m |= 1u << n;
    return m;
}

// ================= Forward search (exact, memoised) =================
// Packed colour state pc: the four triple indices as base-10 digits, colour 0 most
// significant (pc = t0*1000 + t1*100 + t2*10 + t3).
// memo: one unsigned per state (i, packed colours, jokers used), stamped with the
// generation gGen of the rk_solve call that wrote it: entry = gGen<<8 | v, where
// v = best real tiles from number i onward (0..254) or 255 for infeasible (NEG).
// An entry whose stamp != gGen is "not computed" for this call. Every value stored
// here is exact: searches cut off by a caller's alpha store their bound in gUb, never
// here. Read values through solveK()/solveA(), which compute missing ones on demand.
#define RK_JSTATIC 2              // static memo covers jokHi <= 2 (real games)
#define RK_MEMO_IDX(i, pc, j) ((((size_t)((i) - 1) * RK_NPC) + (size_t)(pc)) * (size_t)gJS + (size_t)(j))

static unsigned gMemoStatic[(size_t)NNUM * RK_NPC * (RK_JSTATIC + 1)];
// gUb: same layout/stamping, but holds only UPPER BOUNDS left behind by searches cut
// off by a caller's alpha (fail-low). It is never read as a value, only to skip a
// re-search whose alpha is already >= the bound. Kept apart from memo on purpose.
static unsigned gUbStatic[(size_t)NNUM * RK_NPC * (RK_JSTATIC + 1)];
static unsigned *gMemoDyn; static size_t gMemoDynN;   // only for jokHi > RK_JSTATIC (memo + ub)
static unsigned *gMemo = gMemoStatic, *gUb = gUbStatic;
static int gJS = RK_JSTATIC + 1;  // jokHi + 1 (memo stride per colour state)
static unsigned gGen;             // 1 .. 2^24-1

// Per-colour run decision at number i entering with triple t (c3, nw, realRun as
// in the original enumeration), with everything the leaf needs precomputed.
typedef struct {
    short nxt;          // next triple index * place value of the colour (adds into packed key)
    signed char rr;     // realRun
    signed char jr;     // jokRun = slots - realRun
    signed char fa;     // (floor, avail) code for the group stage, 0..5
    signed char nt;     // next triple index
    short bnd;          // upper bound on this colour's real tiles from i on (see gV)
} RkOpt;
#define RK_MAXOPT 16
#define RK_JB 4           // joker index of the bound tables: min(jokers left, 3); 3 = unlimited
static RkOpt gOpt[NNUM + 1][NCOL][RK_NTRI][RK_JB][RK_MAXOPT]; // feasible options, bnd desc
static unsigned char gOptN[NNUM + 1][NCOL][RK_NTRI][RK_JB];
// gV[i][k][t][jb]: per-colour relaxation, an upper bound on the real tiles of colour k
// used at numbers >= i entering with triple t when at most jb jokers remain. Colour k
// pays its own run jokers plus a lower bound on the jokers of the groups it joins
// (other colours' tiles are assumed always available); -1 = colour k alone cannot be
// completed, which makes every state containing it infeasible.
static short gV[NNUM + 2][NCOL][RK_NTRI][RK_JB];
// gBestG[combo][need]: max gsum over the group vectors gc allowed by the four (floor,
// avail) codes of combo that can form groups with exactly `need` jokers; -1 if none.
static signed char gBestG[6 * 6 * 6 * 6][RK_NEEDMAX + 1];
static unsigned gJMask[3 * 3 * 3 * 3];  // groupsJokerMask(gc), gc as base-3 digits (gc[0] high)
#define RK_GCIDX(gc) ((((gc)[0] * 3 + (gc)[1]) * 3 + (gc)[2]) * 3 + (gc)[3])
static unsigned char gTermOK[RK_NPC];   // all colours have x1 == x2 == 0
static const int gPlace[NCOL] = { 1000, 100, 10, 1 };
static const signed char gFaF[6] = { 0, 0, 0, 1, 1, 2 };  // floor of fa code
static const signed char gFaA[6] = { 0, 1, 2, 1, 2, 2 };  // avail of fa code
static int gJBMax;                // highest joker index in use: min(jokHi, 3)
static int gTablesBuilt;
// Instance-independent per-colour decisions for (triple, min(hi,4), clamp(lo,0,5)):
// exactly the original (c3, nw, realRun) loop with the board lower-bound filter.
typedef struct { signed char nt, rr, jr, fl, av, fa; } RkRaw;
static RkRaw gRaw[RK_NTRI][5][6][RK_MAXOPT];
static unsigned char gRawN[RK_NTRI][5][6];
// Per-call data, built lazily per unit (i, k, t): gV[i][k][t][*] and gOpt[i][k][t][*].
static int gNeedG[NNUM + 1][NCOL][3];
static unsigned gUnitGen[NNUM + 2][NCOL][RK_NTRI];

#define RK_JIDX(jl) ((jl) < 3 ? (jl) : 3)

static void buildTables(void) {
    if (gTablesBuilt) return;
    buildTriples();
    {
        int gc[NCOL];
        for (gc[0] = 0; gc[0] <= 2; gc[0]++) for (gc[1] = 0; gc[1] <= 2; gc[1]++)
        for (gc[2] = 0; gc[2] <= 2; gc[2]++) for (gc[3] = 0; gc[3] <= 2; gc[3]++)
            gJMask[RK_GCIDX(gc)] = groupsJokerMask(gc);
    }
    for (int combo = 0; combo < 6 * 6 * 6 * 6; combo++) {
        int f[NCOL], a[NCOL], cc = combo;
        for (int k = NCOL - 1; k >= 0; k--) { f[k] = gFaF[cc % 6]; a[k] = gFaA[cc % 6]; cc /= 6; }
        for (int n = 0; n <= RK_NEEDMAX; n++) gBestG[combo][n] = -1;
        int gc[NCOL];
        for (gc[0] = f[0]; gc[0] <= a[0]; gc[0]++)
        for (gc[1] = f[1]; gc[1] <= a[1]; gc[1]++)
        for (gc[2] = f[2]; gc[2] <= a[2]; gc[2]++)
        for (gc[3] = f[3]; gc[3] <= a[3]; gc[3]++) {
            const unsigned m = gJMask[RK_GCIDX(gc)];
            const int gsum = gc[0] + gc[1] + gc[2] + gc[3];
            for (int need = 0; need <= RK_NEEDMAX; need++)
                if (((m >> need) & 1u) && gsum > gBestG[combo][need])
                    gBestG[combo][need] = (signed char)gsum;
        }
    }
    for (int t = 0; t < RK_NTRI; t++)
    for (int hc = 0; hc <= 4; hc++)
    for (int lc = 0; lc <= 5; lc++) {
        int x1 = gTri[t][0], x2 = gTri[t][1], x3 = gTri[t][2], n = 0;
        for (int c3 = 0; c3 <= x3; c3++)
        for (int nw = 0; x1 + x2 + c3 + nw <= MAXRUN; nw++) {
            int slots = x1 + x2 + c3 + nw;
            for (int realRun = 0; realRun <= slots && realRun <= hc; realRun++) {
                int fl = lc - realRun; if (fl < 0) fl = 0;
                int av = hc - realRun;
                if (fl > av || fl > 2) continue;       // board lower bound unmet
                if (av > 2) av = 2;
                RkRaw *r = &gRaw[t][hc][lc][n++];
                r->nt = (signed char)gTriIdx[nw][x1][x2 + c3];
                r->rr = (signed char)realRun; r->jr = (signed char)(slots - realRun);
                r->fl = (signed char)fl; r->av = (signed char)av;
                r->fa = (signed char)(fl == 0 ? av : (fl == 1 ? 2 + av : 5));
            }
        }
        gRawN[t][hc][lc] = (unsigned char)n;
    }
    for (int pc = 0; pc < RK_NPC; pc++) {
        int ok = 1, p = pc;
        for (int k = 0; k < NCOL; k++) { int t = p % 10; p /= 10; if (gTri[t][0] || gTri[t][1]) ok = 0; }
        gTermOK[pc] = (unsigned char)ok;
    }
    gTablesBuilt = 1;
}

// Build unit (i, k, t): the bound gV[i][k][t][jb] and the option list gOpt[i][k][t][jb]
// for every joker index jb, building the units of the next number it depends on first.
static void rkUnit(int i, int k, int t) {
    gUnitGen[i][k][t] = gGen;
    if (i > NNUM) {
        short v = (short)((gTri[t][0] == 0 && gTri[t][1] == 0) ? 0 : -1);
        for (int jb = 0; jb < RK_JB; jb++) gV[i][k][t][jb] = v;
        return;
    }
    int h = hi[k][i], l = lo[k][i];
    int nraw = 0;
    const RkRaw *raw = NULL;
    if (h >= 0) {
        raw = gRaw[t][h < 4 ? h : 4][l < 0 ? 0 : (l < 5 ? l : 5)];
        nraw = gRawN[t][h < 4 ? h : 4][l < 0 ? 0 : (l < 5 ? l : 5)];
    }
    const int *needG = gNeedG[i][k];
    int ok[RK_MAXOPT];
    for (int r = 0; r < nraw; r++) {
        // the run jokers plus the fewest group jokers for the floor must fit
        ok[r] = raw[r].jr + needG[raw[r].fl] <= jokHi;
        if (ok[r] && gUnitGen[i + 1][k][raw[r].nt] != gGen) rkUnit(i + 1, k, raw[r].nt);
    }
    for (int jb = 0; jb <= gJBMax; jb++) {
        RkOpt *o = gOpt[i][k][t][jb]; int n = 0, mx = -1;
        for (int r = 0; r < nraw; r++) {
            if (!ok[r]) continue;
            const short *cv = gV[i + 1][k][raw[r].nt];
            int bnd = -1;
            for (int g = raw[r].fl; g <= raw[r].av; g++) {
                int cj;
                if (jb == 3) cj = 3;
                else { cj = jb - raw[r].jr - needG[g]; if (cj < 0) continue; }
                int child = cv[cj];
                if (child < 0) continue;          // this colour cannot be completed
                if (raw[r].rr + g + child > bnd) bnd = raw[r].rr + g + child;
            }
            if (bnd < 0) continue;
            RkOpt op;
            op.nt = raw[r].nt; op.nxt = (short)(raw[r].nt * gPlace[k]);
            op.rr = raw[r].rr; op.jr = raw[r].jr; op.fa = raw[r].fa; op.bnd = (short)bnd;
            int p = n++;                          // insertion sort, bnd desc
            while (p > 0 && o[p - 1].bnd < op.bnd) { o[p] = o[p - 1]; p--; }
            o[p] = op;
            if (bnd > mx) mx = bnd;
        }
        gOptN[i][k][t][jb] = (unsigned char)n;
        gV[i][k][t][jb] = (short)mx;
    }
}

// Set to 1 only once rk_solve_ex has stored a complete result for the instance that
// the current setup describes; cleared by every setup that is not a repeat.
static int gResCacheOK;

// Per-call setup from lo/hi/jokLo/jokHi: bound inputs, memo selection, new stamp.
// Returns 0 after a fresh setup, 1 if the instance equals the previous successful
// setup (nothing done), -1 if memory for an oversized joker count is unavailable.
static int rkSetup(void) {
    // Same instance as the previous call (the 2 Hz overlay usually is): everything
    // computed for it, memo included, is still valid.
    static int pLo[NCOL][NNUM + 1], pHi[NCOL][NNUM + 1], pJokLo = -1, pJokHi = -1;
    if (gGen != 0 && jokLo == pJokLo && jokHi == pJokHi &&
        !memcmp(lo, pLo, sizeof(lo)) && !memcmp(hi, pHi, sizeof(hi)))
        return 1;
    pJokLo = pJokHi = -1;            // invalid until this setup succeeds
    gResCacheOK = 0;                 // a cached result belongs to the previous instance
    buildTables();
    gJBMax = RK_JIDX(jokHi);
    for (int i = 1; i <= NNUM; i++) {
        // gNeedG[i][k][g]: fewest jokers any group stage at i needs if colour k puts g
        // real tiles into groups, assuming every other colour could supply min(hi,2)
        // copies (a lower bound on the real need). Groups may take more jokers than
        // their fewest (groupsJokerMask), but never fewer, so bounds built on this
        // (gV, RkOpt.bnd) stay upper bounds: fewer jokers spent leaves more for later.
        for (int k = 0; k < NCOL; k++) {
            int m1 = 0, S = 0;
            for (int c = 0; c < NCOL; c++) if (c != k) {
                int oc = hi[c][i] < 2 ? (hi[c][i] > 0 ? hi[c][i] : 0) : 2;
                if (oc > 0) m1++;
                S += oc;
            }
            int m2 = m1 < 2 ? m1 : 2;
            gNeedG[i][k][0] = 0;
            gNeedG[i][k][1] = 2 - m2;                               // one group of >= 3
            gNeedG[i][k][2] = 4 - (S < 2 * m2 ? S : 2 * m2);         // two groups of >= 3
        }
    }
    // memo: static storage for jokHi <= RK_JSTATIC, a grown heap buffer beyond.
    gJS = jokHi + 1;
    if (jokHi <= RK_JSTATIC) { gMemo = gMemoStatic; gUb = gUbStatic; }
    else {
        size_t need = (size_t)NNUM * RK_NPC * (size_t)gJS;
        if (2 * need > gMemoDynN) {
            free(gMemoDyn); gMemoDynN = 0;
            gMemoDyn = (unsigned *)calloc(2 * need, sizeof(unsigned));
            if (!gMemoDyn) return -1;
            gMemoDynN = 2 * need;
        }
        gMemo = gMemoDyn; gUb = gMemoDyn + need;
    }
    if (++gGen >= (1u << 24)) {   // stamp wrap: invalidate everything once
        memset(gMemoStatic, 0, sizeof(gMemoStatic));
        memset(gUbStatic, 0, sizeof(gUbStatic));
        memset(gUnitGen, 0, sizeof(gUnitGen));
        if (gMemoDyn) memset(gMemoDyn, 0, gMemoDynN * sizeof(unsigned));
        gGen = 1;
    }
    memcpy(pLo, lo, sizeof(lo)); memcpy(pHi, hi, sizeof(hi)); pJokLo = jokLo; pJokHi = jokHi;
    return 0;
}

static int gBoardNumbered;

// Best real tiles from number i onward, entering with packed colour state pc and
// j jokers already used; NEG if infeasible.
// alpha < 0: the result is exact. alpha >= 0: the result is exact if it is > alpha;
// otherwise it is only an upper bound <= alpha (fail low; the caller needs no more).
// Only exact results go into memo; fail-low bounds go into gUb.
static int solveA(int i, int pc, int j, int alpha) {
    if (i > NNUM) {
        // all runs must be closed (no length-1/2 pending); jokers must meet lower bound
        return (gTermOK[pc] && j >= jokLo) ? 0 : NEG;
    }
    const size_t mi = RK_MEMO_IDX(i, pc, j);
    unsigned *m = gMemo + mi;
    if ((*m >> 8) == gGen) { unsigned v = *m & 255u; return v == 255u ? NEG : (int)v; }
    if (alpha >= 0 && (gUb[mi] >> 8) == gGen && (int)(gUb[mi] & 255u) <= alpha)
        return (int)(gUb[mi] & 255u);

    const int t0 = pc / 1000, t1 = pc / 100 % 10, t2 = pc / 10 % 10, t3 = pc % 10;
    if (gUnitGen[i][0][t0] != gGen) rkUnit(i, 0, t0);
    if (gUnitGen[i][1][t1] != gGen) rkUnit(i, 1, t1);
    if (gUnitGen[i][2][t2] != gGen) rkUnit(i, 2, t2);
    if (gUnitGen[i][3][t3] != gGen) rkUnit(i, 3, t3);
    const int jl = jokHi - j, jx = RK_JIDX(jl);
    // Per-colour bounds with all remaining jokers; any -1 means infeasible.
    const int v0 = gV[i][0][t0][jx], v1 = gV[i][1][t1][jx], v2 = gV[i][2][t2][jx], v3 = gV[i][3][t3][jx];
    int best = NEG;      // best exact total found
    int cut = alpha;     // max(best, alpha): a branch must beat this to matter
    int ubr = NEG;       // max upper bound over branches not resolved exactly
    if (v0 < 0 || v1 < 0 || v2 < 0 || v3 < 0) goto done;
    {
    const int sb = v0 + v1 + v2 + v3;       // a state can never exceed this
    if (sb <= alpha) return sb;             // fail low without searching
    const short (*V1)[RK_JB] = gV[i + 1][0], (*V2)[RK_JB] = gV[i + 1][1],
                (*V3)[RK_JB] = gV[i + 1][2], (*V4)[RK_JB] = gV[i + 1][3];
    const RkOpt *O0 = gOpt[i][0][t0][jx];
    const int N0 = gOptN[i][0][t0][jx];
    for (int a = 0; a < N0; a++) {
        const RkOpt *A = &O0[a];
        const int bA = A->bnd + v1 + v2 + v3;
        if (bA <= cut) { if (bA > ubr) ubr = bA; break; }   // sorted by bnd desc
        const int jlA = jl - A->jr, jxA = RK_JIDX(jlA);
        const RkOpt *O1 = gOpt[i][1][t1][jxA]; const int N1 = gOptN[i][1][t1][jxA];
        for (int b = 0; b < N1; b++) {
            const RkOpt *B = &O1[b];
            const int bB = A->bnd + B->bnd;
            if (bB + v2 + v3 <= cut) { if (bB + v2 + v3 > ubr) ubr = bB + v2 + v3; break; }
            const int jlB = jlA - B->jr, jxB = RK_JIDX(jlB);
            const RkOpt *O2 = gOpt[i][2][t2][jxB]; const int N2 = gOptN[i][2][t2][jxB];
            for (int c = 0; c < N2; c++) {
                const RkOpt *C = &O2[c];
                const int bC = bB + C->bnd;
                if (bC + v3 <= cut) { if (bC + v3 > ubr) ubr = bC + v3; break; }
                const int jlC = jlB - C->jr, jxC = RK_JIDX(jlC);
                const RkOpt *O3 = gOpt[i][3][t3][jxC]; const int N3 = gOptN[i][3][t3][jxC];
                for (int d = 0; d < N3; d++) {
                    const RkOpt *D = &O3[d];
                    if (bC + D->bnd <= cut) { if (bC + D->bnd > ubr) ubr = bC + D->bnd; break; }
                    const int jlD = jlC - D->jr;           // jokers left for groups (>= 0)
                    const int rr = A->rr + B->rr + C->rr + D->rr;
                    const int nk = A->nxt + B->nxt + C->nxt + D->nxt;
                    const signed char *bg = gBestG[((A->fa * 6 + B->fa) * 6 + C->fa) * 6 + D->fa];
                    const short *w0 = V1[A->nt], *w1 = V2[B->nt], *w2 = V3[C->nt], *w3 = V4[D->nt];
                    const int base = jokHi - jlD;
                    const int nmax = jlD < RK_NEEDMAX ? jlD : RK_NEEDMAX;
                    for (int need = 0; need <= nmax; need++) {
                        const int g = bg[need];
                        if (g < 0) continue;
                        const int cx = RK_JIDX(jlD - need);
                        const int cb0 = w0[cx], cb1 = w1[cx], cb2 = w2[cx], cb3 = w3[cx];
                        if (cb0 < 0 || cb1 < 0 || cb2 < 0 || cb3 < 0) continue;
                        const int lb = rr + g + cb0 + cb1 + cb2 + cb3;
                        if (lb <= cut) { if (lb > ubr) ubr = lb; continue; }
                        const int ca = cut - rr - g;       // child must exceed this
                        const int nx = solveA(i + 1, nk, base + need, ca);
                        if (nx < 0) continue;              // infeasible (exact)
                        if (nx <= ca) {                    // fail low: only a bound
                            if (rr + g + nx > ubr) ubr = rr + g + nx;
                            continue;
                        }
                        best = rr + g + nx; cut = best;    // exact and > cut
                        if (best >= sb) goto done;
                    }
                }
            }
        }
    }
    }
done:
    if (best > alpha || ubr == NEG) {
        // exact: every branch not evaluated was bounded by <= cut == best (or none feasible)
        *m = (gGen << 8) | (best < 0 ? 255u : (unsigned)best);
        return best;
    }
    // fail low: value <= max(best, ubr) <= alpha
    if (best > ubr) ubr = best;
    gUb[mi] = (gGen << 8) | (unsigned)ubr;
    return ubr;
}

static int solveK(int i, int pc, int j) { return solveA(i, pc, j, -1); }

// ================= Result API =================
// rk_solve_ex() returns the arrangement as plain data; rk_solve() renders the same
// data as text. Field meanings:
//   RKTile  color : 0..3 (Black, Blue, Red, Yellow). A joker inside a RUN carries the
//                   run's colour; a joker inside a GROUP has color -1.
//           num   : 1..13. A joker carries the number it stands in for (in a group,
//                   the group's number).
//           joker : 1 for a joker, 0 for a numbered tile.
//   RKSet   kind  : RK_SET_RUN or RK_SET_GROUP.
//           n     : tiles in t[], 3..13 (a run lists its numbers ascending with jokers
//                   in place; a group lists its real colours ascending, then jokers).
//           color : the run's colour, -1 for a group.
//           num   : the group's number, or the run's first number.
//   RKResult placed: rack tiles placed (= nPlace), or -1 if the board cannot be arranged
//                   (then nSets == nPlace == 0).
//           sets[] : in the order rk_solve() prints the set lines.
//           place[]: the rack tiles to play, colour ascending then number ascending,
//                   one entry per copy: the order of placeBuf. Jokers are not listed
//                   (as in placeBuf); rack jokers used = jokers in sets - jokerBoard.
// Capacities: every set has >= 3 tiles, so a real game's 106 tiles (two copies of each
// numbered tile, two jokers) make at most 35 sets <= RK_MAX_SETS. (Groups at a number
// are at most 2 unless they take extra jokers: more groups need >= 3 tiles each.) A
// (colour, number) supplies at most MAXRUN run tiles plus 2 group tiles, so at most
// RK_MAX_PLACE tiles come from the rack. The writers also bound-check both arrays
// (overflow makes rk_solve_ex return an empty result).
#define RK_SET_RUN   0
#define RK_SET_GROUP 1
#define RK_MAX_SETS  64
#define RK_MAX_PLACE ((MAXRUN + 2) * NCOL * NNUM)
typedef struct { signed char color; unsigned char num; unsigned char joker; } RKTile;
typedef struct { unsigned char kind; unsigned char n; signed char color; unsigned char num;
                 RKTile t[NNUM]; } RKSet;
typedef struct { int placed;
                 int nSets;  RKSet sets[RK_MAX_SETS];
                 int nPlace; RKTile place[RK_MAX_PLACE]; } RKResult;

static const char *CNAME[NCOL] = { "Black", "Blue", "Red", "Yellow" };

// ================= Reconstruction =================
// Replays the optimal DP path number by number. At each number it picks the FIRST
// decision, in the original enumeration order, whose value equals the remaining optimum
// T: per-colour run options in gRaw order (colour 0 outermost), then the group vector
// gc[0..3] ascending with gc[3] innermost, then its group joker count `need` ascending.
// This scan runs twice: first letting each gc take only its fewest jokers, then (only
// if that finds nothing) any count in groupsJokerMask(gc). Only provably non-matching
// candidates are skipped, so each pass picks what an exhaustive scan would:
//  - a colour option whose bound (rkRawBnd) plus the remaining colours' bounds (gV) is < T
//    cannot lead to any match (bounds are valid upper bounds; -1 = infeasible);
//  - at a leaf (all run options fixed) the child state depends only on the group
//    joker count, so (gc, need) matches iff gsum(gc) + child(need) == T - rr. Since no
//    gc exceeds the optimum, child(need) <= T - rr - gBestG[need], and (gc, need)
//    matches iff gsum == gBestG[need] and child(need) == T - rr - gBestG[need]; the
//    latter is tested once per need with an alpha-bounded solveA. The gc loop then
//    returns the first (gc, need) satisfying that, the first match of the scan.
typedef struct { int start, len, nj; int jokerAt[NNUM + 2]; } Run;
#define RK_OPENCAP 8
static Run openR[NCOL][RK_OPENCAP]; static int nOpen[NCOL];
static int realUsed[NCOL][NNUM + 1];

typedef struct {
    int i, T;
    const int *t;                       // entering triple per colour
    const RkRaw *raw[NCOL]; int nraw[NCOL];
    const RkRaw *pick[NCOL];            // chosen run option per colour
    int gc[NCOL], need;                 // chosen group vector and its group joker count
    int minOnly;                        // 1: a gc may only take its fewest jokers
} RkCh;

static int rkChooseLeaf(RkCh *c, int jl, int rr, int nk, int combo) {
    const int T2 = c->T - rr, i = c->i, base = jokHi - jl;
    const signed char *bg = gBestG[combo];
    const int nmax = jl < RK_NEEDMAX ? jl : RK_NEEDMAX;
    unsigned okm = 0;
    for (int need = 0; need <= nmax; need++) {
        const int g = bg[need];
        if (g < 0) continue;
        const int cx = RK_JIDX(jl - need);
        int cb = 0, bad = 0;
        for (int k = 0; k < NCOL; k++) {
            int v = gV[i + 1][k][c->pick[k]->nt][cx];
            if (v < 0) { bad = 1; break; }
            cb += v;
        }
        if (bad || g + cb < T2) continue;
        const int want = T2 - g;            // the child value a match needs (its maximum)
        if (want < 0) continue;
        if (solveA(i + 1, nk, base + need, want - 1) == want) okm |= 1u << need;
    }
    if (!okm) return 0;
    int f[NCOL], a[NCOL], gc[NCOL];
    for (int k = 0; k < NCOL; k++) { f[k] = gFaF[c->pick[k]->fa]; a[k] = gFaA[c->pick[k]->fa]; }
    for (gc[0] = f[0]; gc[0] <= a[0]; gc[0]++)
    for (gc[1] = f[1]; gc[1] <= a[1]; gc[1]++)
    for (gc[2] = f[2]; gc[2] <= a[2]; gc[2]++)
    for (gc[3] = f[3]; gc[3] <= a[3]; gc[3]++) {
        const unsigned full = gJMask[RK_GCIDX(gc)];
        // minOnly: only the fewest jokers gc can take (its lowest feasible count)
        const unsigned m = okm & (c->minOnly ? full & (~full + 1u) : full);
        if (!m) continue;
        const int gsum = gc[0] + gc[1] + gc[2] + gc[3];
        for (int need = 0; need <= nmax; need++) {     // smallest matching count first
            if (!((m >> need) & 1u) || gsum != bg[need]) continue;
            for (int k = 0; k < NCOL; k++) c->gc[k] = gc[k];
            c->need = need;
            return 1;
        }
    }
    return 0;
}

// RkOpt.bnd of raw option o of unit (i, k, *) at joker index jb, recomputed exactly as
// rkUnit does (gOpt is bound-sorted, so it cannot be indexed in raw order); -1 if the
// option is infeasible.
static int rkRawBnd(int i, int k, const RkRaw *o, int jb) {
    const int *needG = gNeedG[i][k];
    if (o->jr + needG[o->fl] > jokHi) return -1;
    if (gUnitGen[i + 1][k][o->nt] != gGen) rkUnit(i + 1, k, o->nt);
    const short *cv = gV[i + 1][k][o->nt];
    int bnd = -1;
    for (int g = o->fl; g <= o->av; g++) {
        int cj;
        if (jb == 3) cj = 3;
        else { cj = jb - o->jr - needG[g]; if (cj < 0) continue; }
        const int child = cv[cj];
        if (child >= 0 && o->rr + g + child > bnd) bnd = o->rr + g + child;
    }
    return bnd;
}

// Colour k's run option, given jl jokers left and bsum = bounds of colours < k.
static int rkChooseRec(RkCh *c, int k, int jl, int bsum, int rr, int nk, int combo) {
    if (k == NCOL) return rkChooseLeaf(c, jl, rr, nk, combo);
    const int i = c->i;
    for (int r = 0; r < c->nraw[k]; r++) {
        const RkRaw *o = &c->raw[k][r];
        if (o->jr > jl) continue;
        const int b = rkRawBnd(i, k, o, RK_JIDX(jl));
        if (b < 0) continue;
        int rest = 0;                       // colours after k, with at most jl - jr jokers
        const int jx2 = RK_JIDX(jl - o->jr);
        for (int m = k + 1; m < NCOL; m++) rest += gV[i][m][c->t[m]][jx2];
        if (bsum + b + rest < c->T) continue;
        c->pick[k] = o;
        if (rkChooseRec(c, k + 1, jl - o->jr, bsum + b, rr + o->rr,
                        nk + o->nt * gPlace[k], combo * 6 + o->fa))
            return 1;
    }
    return 0;
}

static int rkAddSet(RKResult *out, int kind, int color, int num) {
    if (out->nSets >= RK_MAX_SETS) return 0;
    RKSet *s = &out->sets[out->nSets++];
    s->kind = (unsigned char)kind; s->n = 0;
    s->color = (signed char)color; s->num = (unsigned char)num;
    return 1;
}

static void rkAddTile(RKSet *s, int color, int num, int joker) {
    if (s->n >= NNUM) return;
    RKTile *x = &s->t[s->n++];
    x->color = (signed char)color; x->num = (unsigned char)num; x->joker = (unsigned char)joker;
}

static int emitRun(RKResult *out, int color, const Run *r) {
    if (!rkAddSet(out, RK_SET_RUN, color, r->start)) return 0;
    RKSet *s = &out->sets[out->nSets - 1];
    for (int n = r->start; n < r->start + r->len; n++) {
        int isJ = 0; for (int j = 0; j < r->nj; j++) if (r->jokerAt[j] == n) isJ = 1;
        rkAddTile(s, color, n, isJ);
    }
    return 1;
}

// Rebuild the groups at number i from gc[] with exactly `need` jokers (a count in
// groupsJokerMask(gc)); returns need, or -1 on overflow or an infeasible count.
// Uses the fewest groups G that can take `need` jokers. Real tiles: colours with gc=2
// first, then gc=1, ascending; each copy joins the smallest group not yet holding its
// colour (ties: lowest index), which balances the sizes and so needs the fewest
// jokers (for G == max(gc) this is: gc=2 -> both groups, gc=1 -> the smaller group).
// Jokers: first fill every group to 3 tiles, then top groups up to 4 in index order.
static int emitGroups(RKResult *out, int i, const int gc[NCOL], int need) {
    int mx = 0, sum = 0;
    for (int k = 0; k < NCOL; k++) { if (gc[k] > mx) mx = gc[k]; sum += gc[k]; }
    if (sum == 0) return need == 0 ? 0 : -1;
    int G = 0;
    for (int g = mx; g <= sum && g <= RK_GMAX; g++)
        if (need >= rkGrpLo(g, sum) && need <= 4 * g - sum) { G = g; break; }
    if (G == 0) return -1;
    int grp[RK_GMAX][NCOL], gsz[RK_GMAX], gj[RK_GMAX];
    for (int g = 0; g < G; g++) { gsz[g] = 0; for (int k = 0; k < NCOL; k++) grp[g][k] = 0; }
    for (int pass = 2; pass >= 1; pass--)
        for (int k = 0; k < NCOL; k++) if (gc[k] == pass)
            for (int copy = 0; copy < pass; copy++) {
                int best = -1;
                for (int g = 0; g < G; g++)
                    if (!grp[g][k] && (best < 0 || gsz[g] < gsz[best])) best = g;
                if (best < 0) return -1;          // cannot happen: gc[k] <= G
                grp[best][k] = 1; gsz[best]++;
            }
    int extra = need;
    for (int g = 0; g < G; g++) { gj[g] = gsz[g] < 3 ? 3 - gsz[g] : 0; extra -= gj[g]; }
    for (int g = 0; g < G && extra > 0; g++)
        while (gsz[g] + gj[g] < 4 && extra > 0) { gj[g]++; extra--; }
    if (extra != 0) return -1;                    // cannot happen for a feasible need
    for (int g = 0; g < G; g++) {
        if (!rkAddSet(out, RK_SET_GROUP, -1, i)) return -1;
        RKSet *s = &out->sets[out->nSets - 1];
        for (int k = 0; k < NCOL; k++) if (grp[g][k]) rkAddTile(s, k, i, 0);
        for (int j = 0; j < gj[g]; j++) rkAddTile(s, -1, i, 1);
    }
    return need;
}

// Fill out->sets and out->place along the optimal path of value best (exact). Returns
// 0 on success, or the number where no decision matched (cannot happen while values
// are exact; then sets holds what was built so far and place the tiles used so far).
// Does not touch out->placed.
static int rkRecon(int best, RKResult *out) {
    memset(nOpen, 0, sizeof(nOpen)); memset(realUsed, 0, sizeof(realUsed));
    out->nSets = 0; out->nPlace = 0;
    int t[NCOL] = { 0, 0, 0, 0 }; int jok = 0, T = best, fail = 0;
    for (int i = 1; i <= NNUM && !fail; i++) {
        RkCh c;
        c.i = i; c.T = T; c.t = t;
        for (int k = 0; k < NCOL; k++) {
            if (gUnitGen[i][k][t[k]] != gGen) rkUnit(i, k, t[k]);
            const int h = hi[k][i], l = lo[k][i];
            const int hc = h < 4 ? h : 4, lc = l < 0 ? 0 : (l < 5 ? l : 5);
            c.raw[k] = h >= 0 ? gRaw[t[k]][hc][lc] : NULL;
            c.nraw[k] = h >= 0 ? gRawN[t[k]][hc][lc] : 0;
        }
        // First as before this change allowed (each gc with its fewest jokers), so
        // arrangements that needed no extra group jokers come out unchanged; only if
        // nothing matches, let a gc take any feasible joker count.
        int found = 0;
        if (jok <= jokHi)
            for (c.minOnly = 1; c.minOnly >= 0 && !found; c.minOnly--)
                found = rkChooseRec(&c, 0, jokHi - jok, 0, 0, 0, 0);
        if (!found) { fail = i; break; }
        int jokRunStep = 0, rrSum = 0, gsum = 0;
        for (int k = 0; k < NCOL; k++) {
            const RkRaw *o = c.pick[k];
            const int x2 = gTri[t[k]][1];
            const int nw = gTri[o->nt][0], c3 = gTri[o->nt][2] - x2;
            // continue all len1,len2; c3 of len>=3; close the rest; start nw new.
            Run keep[RK_OPENCAP]; int nk = 0, cont3 = c3;
            for (int idx = 0; idx < nOpen[k]; idx++) {
                Run *r = &openR[k][idx];
                int len = i - r->start;           // tiles so far (covers start..i-1)
                if (len == 1 || len == 2 || cont3 > 0) {
                    if (len >= 3) cont3--;
                    if (nk >= RK_OPENCAP) { fail = i; break; }
                    r->len++; keep[nk++] = *r;
                } else if (!emitRun(out, k, r)) { fail = i; break; }
            }
            for (int s = 0; s < nw && !fail; s++) {
                if (nk >= RK_OPENCAP) { fail = i; break; }
                Run r; r.start = i; r.len = 1; r.nj = 0; keep[nk++] = r;
            }
            if (fail) break;
            // jokers among run slots: the last jokRun kept runs take a joker at i.
            const int jokRun = o->jr;
            jokRunStep += jokRun; rrSum += o->rr;
            for (int q = 0; q < jokRun && q < nk; q++) {
                Run *r = &keep[nk - 1 - q]; if (r->nj < NNUM) r->jokerAt[r->nj++] = i;
            }
            memcpy(openR[k], keep, sizeof(Run) * (size_t)nk); nOpen[k] = nk;
            realUsed[k][i] += o->rr;
        }
        if (fail) break;
        const int jokGrp = emitGroups(out, i, c.gc, c.need);
        if (jokGrp < 0) { fail = i; break; }
        for (int k = 0; k < NCOL; k++) { realUsed[k][i] += c.gc[k]; gsum += c.gc[k]; }
        jok += jokRunStep + jokGrp;
        int nkey = 0;
        for (int k = 0; k < NCOL; k++) { t[k] = c.pick[k]->nt; nkey += t[k] * gPlace[k]; }
        // The chosen child's value is T - rr - gsum when it was entered with the joker
        // count the decision assumed; otherwise ask for it.
        if (jokGrp == c.need) T -= rrSum + gsum;
        else T = (i < NNUM && jok <= jokHi) ? solveK(i + 1, nkey, jok) : 0;  // jok > jokHi fails next step
    }
    if (!fail)
        for (int k = 0; k < NCOL && !fail; k++)
            for (int idx = 0; idx < nOpen[k]; idx++)
                if (!emitRun(out, k, &openR[k][idx])) { fail = NNUM + 1; break; }
    for (int k = 0; k < NCOL; k++) for (int n = 1; n <= NNUM; n++) {
        int add = realUsed[k][n] - lo[k][n];
        for (int x = 0; x < add && out->nPlace < RK_MAX_PLACE; x++) {
            RKTile *p = &out->place[out->nPlace++];
            p->color = (signed char)k; p->num = (unsigned char)n; p->joker = 0;
        }
    }
    return fail;
}

// ============ Reusable entry points ============
// Inputs: board[c][n] (must-use counts), rackAvail[c][n] EXTRA rack copies,
// jokerBoard (must place), jokerRack (extra). c in 0..3, n in 1..13.
//
// rk_solve_ex: fills *out (see "Result API" above) and returns out->placed: rack tiles
// placed, or -1 if the board can't be validly arranged (also returned, with an empty
// result, if memory for >2 jokers cannot be allocated or the defensive reconstruction
// check fails). *out is owned by the caller and is a full copy; nothing in it points
// into solver state. Does no text formatting.
// Caching: when the inputs equal the previous call's (rk_solve or rk_solve_ex), the
// previous complete result is returned without solving. The solver keeps static state:
// call it from one thread at a time (the tweak uses the main thread only).
static RKResult gRes;     // the last complete result; valid while gResCacheOK

static void rkResEmpty(RKResult *r) { r->placed = -1; r->nSets = 0; r->nPlace = 0; }

static const RKResult *rkSolveCore(int board[NCOL][NNUM + 1], int rackAvail[NCOL][NNUM + 1],
                                   int jokerBoard, int jokerRack) {
    memset(lo, 0, sizeof(lo)); memset(hi, 0, sizeof(hi));
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) {
        lo[c][n] = board[c][n];
        hi[c][n] = board[c][n] + rackAvail[c][n];
    }
    jokLo = jokerBoard; jokHi = jokerBoard + jokerRack;
    gBoardNumbered = 0;
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) gBoardNumbered += lo[c][n];
    const int su = rkSetup();
    if (su < 0) { gResCacheOK = 0; rkResEmpty(&gRes); return &gRes; }
    if (su == 1 && gResCacheOK) return &gRes;     // same instance, result already built
    gResCacheOK = 0;
    const int best = solveK(1, 0, 0);
    if (best <= NEG) rkResEmpty(&gRes);
    else if (rkRecon(best, &gRes) != 0) { rkResEmpty(&gRes); return &gRes; }  // not cached
    else gRes.placed = best - gBoardNumbered;
    gResCacheOK = 1;
    return &gRes;
}

static int rk_solve_ex(int board[NCOL][NNUM + 1], int rackAvail[NCOL][NNUM + 1],
                       int jokerBoard, int jokerRack, RKResult *out) {
    const RKResult *r = rkSolveCore(board, rackAvail, jokerBoard, jokerRack);
    if (out && out != r) {   // copy only the used parts
        out->placed = r->placed; out->nSets = r->nSets; out->nPlace = r->nPlace;
        memcpy(out->sets, r->sets, sizeof(RKSet) * (size_t)r->nSets);
        memcpy(out->place, r->place, sizeof(RKTile) * (size_t)r->nPlace);
    }
    return r->placed;
}

// ================= First meld: fewest tiles reaching a point target =================
// rk_first_meld_min() picks, from the rack alone (no board access, as the initial-meld
// rule requires), a collection of valid sets whose face value is at least minPoints,
// using as FEW rack tiles as possible. Ties are broken by (1) fewer jokers used, so
// jokers stay on the rack for later turns, then (2) more points, so the tiles left on
// the rack are worth less if the round ends. Jokers count as the number they stand in
// for, as in the game's own sum.
//
// rack[c][n]: rack copies per colour 0..3 / number 1..13; jokers: rack jokers.
// Fills *out like rk_solve_ex (sets[] with jokers in place, place[] = numbered rack
// tiles to play, colour then number ascending) and returns the number of rack tiles
// in the meld, jokers included. Returns 0 (empty result, placed = 0) when no meld of
// minPoints exists. Exact search with pruning; a node cap keeps a pathological rack
// bounded, in which case the best meld found so far is returned (still valid, maybe
// not minimal) and *capped (if given) is set to 1.
enum { RK_FM_RUN = 0, RK_FM_GROUP = 1 };
typedef struct { unsigned char kind, color, num, len, mask; int pts; } RkFmCand;
typedef struct { int tiles, jok, pts, n; short pick[RK_MAX_SETS]; } RkFmSol;

static RkFmCand gFmC[4 * 66 + 13 * 5];
static int gFmN;
static int gFmCnt[NCOL][NNUM + 1], gFmJ, gFmMin;
static long gFmNodes, gFmCap;
static RkFmSol gFmCur, gFmBest;

// Take the tiles of candidate k (real copies first, jokers for the gaps). Returns the
// jokers it took, or -1 (and takes nothing) when the rack cannot supply it.
static int rkFmTake(const RkFmCand *k) {
    int need = 0;
    if (k->kind == RK_FM_RUN) {
        for (int n = k->num; n < k->num + k->len; n++) if (!gFmCnt[k->color][n]) need++;
        if (need > gFmJ) return -1;
        for (int n = k->num; n < k->num + k->len; n++) if (gFmCnt[k->color][n]) gFmCnt[k->color][n]--;
    } else {
        for (int c = 0; c < NCOL; c++) if ((k->mask >> c & 1) && !gFmCnt[c][k->num]) need++;
        if (need > gFmJ) return -1;
        for (int c = 0; c < NCOL; c++) if ((k->mask >> c & 1) && gFmCnt[c][k->num]) gFmCnt[c][k->num]--;
    }
    gFmJ -= need;
    return need;
}

static void rkFmGive(const RkFmCand *k, int jok, const unsigned char *real) {
    gFmJ += jok;
    if (k->kind == RK_FM_RUN) {
        for (int q = 0; q < k->len; q++) if (real[q]) gFmCnt[k->color][k->num + q]++;
    } else {
        for (int c = 0; c < NCOL; c++) if (real[c]) gFmCnt[c][k->num]++;
    }
}

static int rkFmBetter(const RkFmSol *a, const RkFmSol *b) {   // a strictly better than b
    if (a->tiles != b->tiles) return a->tiles < b->tiles;
    if (a->jok != b->jok) return a->jok < b->jok;
    return a->pts > b->pts;
}

static void rkFmDfs(int from) {
    if (++gFmNodes > gFmCap) return;
    if (gFmCur.pts >= gFmMin) {                       // more sets only add tiles
        if (rkFmBetter(&gFmCur, &gFmBest)) gFmBest = gFmCur;
        return;
    }
    const int need = gFmMin - gFmCur.pts;
    const int extra = need > 39 ? (need + 12) / 13 : 3;   // a set has >= 3 tiles, <= 13 each
    if (gFmCur.tiles + extra > gFmBest.tiles) return;
    int left = gFmJ * NNUM;                            // upper bound on points still available
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) left += gFmCnt[c][n] * n;
    if (left < need) return;
    if (gFmCur.n >= RK_MAX_SETS) return;
    for (int i = from; i < gFmN; i++) {
        const RkFmCand *k = &gFmC[i];
        if (gFmCur.tiles + k->len > gFmBest.tiles) continue;
        unsigned char real[NNUM];
        if (k->kind == RK_FM_RUN) for (int q = 0; q < k->len; q++) real[q] = gFmCnt[k->color][k->num + q] > 0;
        else for (int c = 0; c < NCOL; c++) real[c] = (k->mask >> c & 1) && gFmCnt[c][k->num] > 0;
        const int jk = rkFmTake(k);
        if (jk < 0) continue;
        gFmCur.pick[gFmCur.n++] = (short)i;
        gFmCur.tiles += k->len; gFmCur.jok += jk; gFmCur.pts += k->pts;
        rkFmDfs(i);                                     // i again: a second copy may repeat it
        gFmCur.n--; gFmCur.tiles -= k->len; gFmCur.jok -= jk; gFmCur.pts -= k->pts;
        rkFmGive(k, jk, real);
        if (gFmNodes > gFmCap) return;
    }
}

static int rkFmCandCmp(const void *pa, const void *pb) {   // points per tile, then points
    const RkFmCand *a = (const RkFmCand *)pa, *b = (const RkFmCand *)pb;
    const int l = a->pts * b->len, r = b->pts * a->len;
    if (l != r) return l > r ? -1 : 1;
    if (a->pts != b->pts) return a->pts > b->pts ? -1 : 1;
    if (a->kind != b->kind) return a->kind < b->kind ? -1 : 1;
    if (a->num != b->num) return a->num < b->num ? -1 : 1;
    if (a->color != b->color) return a->color < b->color ? -1 : 1;
    return a->mask < b->mask ? -1 : (a->mask > b->mask);
}

static int rk_first_meld_min_ex(const int rack[NCOL][NNUM + 1], int jokers, int minPoints,
                                RKResult *out, long nodeCap, int *capped) {
    if (capped) *capped = 0;
    if (out) { out->placed = 0; out->nSets = 0; out->nPlace = 0; }
    if (jokers < 0) jokers = 0;
    int total = jokers;
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) {
        gFmCnt[c][n] = rack[c][n] < 0 ? 0 : rack[c][n];
        total += gFmCnt[c][n];
    }
    gFmJ = jokers; gFmMin = minPoints;
    // candidates: every run (colour, start, length) and every group (number, colour set)
    // that the rack can supply with its jokers filling the gaps
    gFmN = 0;
    for (int c = 0; c < NCOL; c++)
        for (int s = 1; s <= NNUM - 2; s++)
            for (int len = 3; s + len - 1 <= NNUM; len++) {
                int gaps = 0, pts = 0;
                for (int n = s; n < s + len; n++) { gaps += !gFmCnt[c][n]; pts += n; }
                if (gaps > jokers || gaps == len) continue;
                RkFmCand k = { RK_FM_RUN, (unsigned char)c, (unsigned char)s, (unsigned char)len, 0, pts };
                gFmC[gFmN++] = k;
            }
    static const unsigned char masks[5] = { 0x7, 0xb, 0xd, 0xe, 0xf };
    for (int n = 1; n <= NNUM; n++)
        for (int m = 0; m < 5; m++) {
            int gaps = 0, len = 0;
            for (int c = 0; c < NCOL; c++) if (masks[m] >> c & 1) { len++; gaps += !gFmCnt[c][n]; }
            if (gaps > jokers || gaps == len) continue;
            RkFmCand k = { RK_FM_GROUP, 0, (unsigned char)n, (unsigned char)len, masks[m], n * len };
            gFmC[gFmN++] = k;
        }
    qsort(gFmC, (size_t)gFmN, sizeof(RkFmCand), rkFmCandCmp);

    memset(&gFmCur, 0, sizeof gFmCur);
    memset(&gFmBest, 0, sizeof gFmBest);
    gFmBest.tiles = total + 1;                         // "none yet": worse than any real meld
    gFmNodes = 0; gFmCap = nodeCap > 0 ? nodeCap : 4000000;
    if (minPoints > 0 && total >= 3) rkFmDfs(0);
    if (capped && gFmNodes > gFmCap) *capped = 1;
    if (gFmBest.tiles > total || gFmBest.n == 0) return 0;

    if (out) {
        // replay the picks on a fresh copy of the rack to place real tiles and jokers
        for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++)
            gFmCnt[c][n] = rack[c][n] < 0 ? 0 : rack[c][n];
        gFmJ = jokers;
        int used[NCOL][NNUM + 1]; memset(used, 0, sizeof used);
        for (int p = 0; p < gFmBest.n; p++) {
            const RkFmCand *k = &gFmC[gFmBest.pick[p]];
            RKSet *s = &out->sets[out->nSets++];
            memset(s, 0, sizeof *s);
            s->kind = k->kind == RK_FM_RUN ? RK_SET_RUN : RK_SET_GROUP;
            s->n = k->len; s->num = k->num;
            if (k->kind == RK_FM_RUN) {
                s->color = (signed char)k->color;
                for (int q = 0; q < k->len; q++) {
                    const int n = k->num + q;
                    RKTile *t = &s->t[q];
                    t->color = (signed char)k->color; t->num = (unsigned char)n;
                    if (gFmCnt[k->color][n]) { gFmCnt[k->color][n]--; used[k->color][n]++; t->joker = 0; }
                    else { gFmJ--; t->joker = 1; }
                }
            } else {
                s->color = -1;
                int q = 0, jk = 0;
                for (int c = 0; c < NCOL; c++) if (k->mask >> c & 1) {
                    if (gFmCnt[c][k->num]) {
                        gFmCnt[c][k->num]--; used[c][k->num]++;
                        RKTile *t = &s->t[q++]; t->color = (signed char)c; t->num = k->num; t->joker = 0;
                    } else jk++;
                }
                for (; jk > 0; jk--) { RKTile *t = &s->t[q++]; t->color = -1; t->num = k->num; t->joker = 1; gFmJ--; }
            }
        }
        for (int c = 0; c < NCOL; c++)
            for (int n = 1; n <= NNUM; n++)
                for (int u = 0; u < used[c][n] && out->nPlace < RK_MAX_PLACE; u++) {
                    RKTile *t = &out->place[out->nPlace++];
                    t->color = (signed char)c; t->num = (unsigned char)n; t->joker = 0;
                }
        out->placed = out->nPlace;
    }
    return gFmBest.tiles;
}

static int rk_first_meld_min(const int rack[NCOL][NNUM + 1], int jokers, int minPoints, RKResult *out) {
    return rk_first_meld_min_ex(rack, jokers, minPoints, out, 0, NULL);
}

// ---- text rendering ----
// Writer with snprintf semantics over the whole buffer: p counts every character
// produced, only those before cap-1 are stored.
typedef struct { char *b; int cap, p; } RkW;
static void rkPutc(RkW *w, char ch) { if (w->p < w->cap - 1) w->b[w->p] = ch; w->p++; }
static void rkPuts(RkW *w, const char *s) { while (*s) rkPutc(w, *s++); }
static void rkPutn(RkW *w, int n) {
    char d[12]; int k = 0;
    if (n < 0) { rkPutc(w, '-'); n = -n; }
    do { d[k++] = (char)('0' + n % 10); n /= 10; } while (n && k < 11);
    while (k) rkPutc(w, d[--k]);
}
static void rkTerm(RkW *w) { if (w->cap > 0) w->b[w->p < w->cap - 1 ? w->p : w->cap - 1] = 0; }

// The set lines: "  RUN Blue: 4 5 J 7\n" / "  GROUP 9: Black Red J\n".
static void rkRenderSets(const RKResult *r, RkW *w) {
    for (int s = 0; s < r->nSets; s++) {
        const RKSet *x = &r->sets[s];
        if (x->kind == RK_SET_RUN) {
            rkPuts(w, "  RUN "); rkPuts(w, CNAME[x->color & 3]); rkPutc(w, ':');
            for (int q = 0; q < x->n; q++) {
                rkPutc(w, ' ');
                if (x->t[q].joker) rkPutc(w, 'J'); else rkPutn(w, x->t[q].num);
            }
        } else {
            rkPuts(w, "  GROUP "); rkPutn(w, x->num); rkPutc(w, ':');
            for (int q = 0; q < x->n; q++) {
                rkPutc(w, ' ');
                if (x->t[q].joker) rkPutc(w, 'J'); else rkPuts(w, CNAME[x->t[q].color & 3]);
            }
        }
        rkPutc(w, '\n');
    }
}

// Text form of rk_solve_ex: placeBuf gets "Black: 1 3\n..." (rack tiles to play per
// colour), setsBuf the set lines. Either buffer may be NULL or have capacity <= 0 (then
// it is not touched). Truncation: the place text stops adding tiles once it reaches
// placeCap - 8 characters and adds a colour's newline only below placeCap - 2; the sets
// text is cut to setsCap - 1 characters. Both are always NUL-terminated.
static int rk_solve(int board[NCOL][NNUM + 1], int rackAvail[NCOL][NNUM + 1],
                    int jokerBoard, int jokerRack,
                    char *placeBuf, int placeCap, char *setsBuf, int setsCap) {
    const RKResult *r = rkSolveCore(board, rackAvail, jokerBoard, jokerRack);
    if (setsBuf && setsCap > 0) {
        RkW w; w.b = setsBuf; w.cap = setsCap; w.p = 0;
        rkRenderSets(r, &w); rkTerm(&w);
    }
    if (placeBuf && placeCap > 0) {
        RkW w; w.b = placeBuf; w.cap = placeCap; w.p = 0;
        int q = 0;
        for (int c = 0; c < NCOL; c++) {
            int any = 0;
            for (; q < r->nPlace && r->place[q].color == c; q++) {
                if (w.p >= placeCap - 8) continue;
                if (!any) { rkPuts(&w, CNAME[c]); rkPutc(&w, ':'); any = 1; }
                rkPutc(&w, ' '); rkPutn(&w, r->place[q].num);
            }
            if (any && w.p < placeCap - 2) rkPutc(&w, '\n');
        }
        rkTerm(&w);
    }
    return r->placed;
}

#ifdef RK_TEST_MAIN
int main(void) {
    // stdin: lines "B c n" (board) or "R c n" (rack); c in 0..3, n in 1..13;
    // "J b r" sets joker board/rack counts. EOF to solve.
    memset(lo, 0, sizeof(lo)); memset(hi, 0, sizeof(hi)); jokLo = jokHi = 0;
    char line[64];
    while (fgets(line, sizeof(line), stdin)) {
        char t; int a, b;
        if (line[0] == 'J') { sscanf(line, "J %d %d", &a, &b); jokLo = a; jokHi = a + b; continue; }
        if (sscanf(line, "%c %d %d", &t, &a, &b) == 3) {
            if (a < 0 || a >= NCOL || b < 1 || b > NNUM) continue;
            if (t == 'B') { lo[a][b]++; hi[a][b]++; }
            else if (t == 'R') { hi[a][b]++; }
        }
    }
    gBoardNumbered = 0;
    for (int k = 0; k < NCOL; k++) for (int n = 1; n <= NNUM; n++) gBoardNumbered += lo[k][n];
    if (rkSetup() < 0) { printf("out of memory\n"); return 1; }
    int best = solveK(1, 0, 0);
    if (best <= NEG) { printf("INFEASIBLE (board can't be fully arranged with these tiles)\n"); return 0; }
    int rackPlaced = best - gBoardNumbered;
    printf("max real tiles on table = %d\n", best);
    printf("board numbered tiles     = %d\n", gBoardNumbered);
    printf("=> rack tiles placed     = %d\n", rackPlaced);

    static RKResult res;
    int fail = rkRecon(best, &res);
    printf("\nPLACE FROM RACK:\n");
    for (int k = 0; k < NCOL; k++) {
        int any = 0;
        for (int q = 0; q < res.nPlace; q++) if (res.place[q].color == k) {
            if (!any) { printf("  %s:", CNAME[k]); any = 1; }
            printf(" %d", res.place[q].num);
        }
        if (any) printf("\n");
    }
    if (!res.nPlace) printf("  (nothing to place)\n");
    static char sets[8192];
    RkW w; w.b = sets; w.cap = (int)sizeof(sets); w.p = 0;
    rkRenderSets(&res, &w); rkTerm(&w);
    printf("\nRESULTING SETS:\n%s", sets);
    if (fail) printf("  (trace failed at %d)\n", fail);
    return 0;
}
#endif
