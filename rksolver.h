// rksolve — Rummikub max-tiles-placed solver (Den Hertog & Hulshof DP).
//
// Objective: maximise the number of REAL numbered tiles used on the table,
// subject to (a) every table tile being used (lower bound), (b) not exceeding
// the available tiles (upper bound), (c) all board jokers being placed.
// Rack tiles placed = (max real tiles used) - (numbered tiles already on board).
//
// Sets:  runs  = same colour, >=3 consecutive numbers
//        groups= same number, >=3 distinct colours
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

// Packed colour state: colour 0 is the most significant base-10 digit.
static long packColors(int idx[NCOL]) {
    long p = 0;
    for (int k = 0; k < NCOL; k++) p = p * RK_NTRI + idx[k];
    return p;
}

// Minimum jokers needed to place exactly gc[k] real tiles of each colour at one
// number as valid groups (each group: >=3 tiles, distinct colours or jokers,
// a colour appears at most once per group). Returns -1 if impossible within
// jokBudget. Counts are tiny (gc[k] in 0..2).
static int groupsMinJokers(int gc[NCOL], int jokBudget) {
    int mx = 0, sum = 0, c1 = 0, c2 = 0;
    for (int k = 0; k < NCOL; k++) {
        if (gc[k] < 0 || gc[k] > 2) return -1;
        if (gc[k] > mx) mx = gc[k];
        sum += gc[k];
        if (gc[k] == 1) c1++;
        else if (gc[k] == 2) c2++;
    }
    if (mx == 0) return 0;                 // no groups needed
    int need;
    if (mx == 1) {                         // single group, popcount = sum reals
        int size = sum;                    // distinct colours, each once
        need = size >= 3 ? 0 : (3 - size); // fill with jokers to reach 3
    } else {                               // mx == 2 -> two groups
        // both groups contain the c2 colours; distribute the c1 colours to balance.
        int best = 1000000000;
        for (int a = 0; a <= c1; a++) {
            int g1 = c2 + a, g2 = c2 + (c1 - a);
            int j = (g1 >= 3 ? 0 : 3 - g1) + (g2 >= 3 ? 0 : 3 - g2);
            if (j < best) best = j;
        }
        need = best;
    }
    if (need > jokBudget) return -1;
    return need;
}

// ================= Forward search (exact, memoised) =================
// memo: one unsigned per state (i, packed colours, jokers used), stamped with the
// generation gGen of the rk_solve call that wrote it: entry = gGen<<8 | v, where
// v = best real tiles from number i onward (0..254) or 255 for infeasible (NEG).
// An entry whose stamp != gGen is "not computed" for this call. Every value stored
// here is exact: searches cut off by a caller's alpha store their bound in gUb, never
// here. Read values through solve()/solveK(), which compute missing ones on demand.
#define RK_JSTATIC 2              // static memo covers jokHi <= 2 (real games)
#define RK_NEEDMAX 4              // groupsMinJokers never exceeds 4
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
static signed char gBestG[6 * 6 * 6 * 6][RK_NEEDMAX + 1]; // max gsum with exactly `need` jokers, -1 none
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
    for (int combo = 0; combo < 6 * 6 * 6 * 6; combo++) {
        int f[NCOL], a[NCOL], cc = combo;
        for (int k = NCOL - 1; k >= 0; k--) { f[k] = gFaF[cc % 6]; a[k] = gFaA[cc % 6]; cc /= 6; }
        for (int n = 0; n <= RK_NEEDMAX; n++) gBestG[combo][n] = -1;
        int gc[NCOL];
        for (gc[0] = f[0]; gc[0] <= a[0]; gc[0]++)
        for (gc[1] = f[1]; gc[1] <= a[1]; gc[1]++)
        for (gc[2] = f[2]; gc[2] <= a[2]; gc[2]++)
        for (gc[3] = f[3]; gc[3] <= a[3]; gc[3]++) {
            int need = groupsMinJokers(gc, RK_NEEDMAX);
            if (need < 0) continue;
            int gsum = gc[0] + gc[1] + gc[2] + gc[3];
            if (gsum > gBestG[combo][need]) gBestG[combo][need] = (signed char)gsum;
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

// Per-call setup from lo/hi/jokLo/jokHi: bound inputs, memo selection, new stamp.
// Returns 0 on success, -1 if memory for an oversized joker count is unavailable.
static int rkSetup(void) {
    // Same instance as the previous call (the 2 Hz overlay usually is): everything
    // computed for it, memo included, is still valid.
    static int pLo[NCOL][NNUM + 1], pHi[NCOL][NNUM + 1], pJokLo = -1, pJokHi = -1;
    if (gGen != 0 && jokLo == pJokLo && jokHi == pJokHi &&
        !memcmp(lo, pLo, sizeof(lo)) && !memcmp(hi, pHi, sizeof(hi)))
        return 0;
    pJokLo = pJokHi = -1;            // invalid until this setup succeeds
    buildTables();
    gJBMax = RK_JIDX(jokHi);
    for (int i = 1; i <= NNUM; i++) {
        // gNeedG[i][k][g]: fewest jokers any group stage at i needs if colour k puts g
        // real tiles into groups, assuming every other colour could supply min(hi,2)
        // copies (a lower bound on the real need).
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

// Same as above with unpacked colour state (used by reconstruction).
static int solve(int i, int cidx[NCOL], int jokUsed) {
    return solveK(i, (int)packColors(cidx), jokUsed);
}

// ================= Reconstruction =================
// Replays the optimal DP path, rebuilding the actual sets. Open runs are tracked
// per colour; groups are rebuilt per number from the chosen gc[] vector.
static const char *CNAME[NCOL] = { "Black", "Blue", "Red", "Yellow" };

typedef struct { int color, start, len, jokerAt[NNUM + 2], nj; } Run;
static Run openR[NCOL][8]; static int nOpen[NCOL];
static char setsOut[8000]; static int setsLen;
static int realUsed[NCOL][NNUM + 1];

static void emitRun(Run *r) {
    int p = setsLen;
    p += sprintf(setsOut + p, "  RUN %s:", CNAME[r->color]);
    for (int n = r->start; n < r->start + r->len; n++) {
        int isJ = 0; for (int j = 0; j < r->nj; j++) if (r->jokerAt[j] == n) isJ = 1;
        p += sprintf(setsOut + p, " %s", isJ ? "J" : "");
        if (!isJ) p += sprintf(setsOut + p, "%d", n);
    }
    p += sprintf(setsOut + p, "\n");
    setsLen = p;
}

// Choose the optimal decision at (i,cidx,jok): fills per-colour realRun,c3,nw and
// gc[], and the next state; returns 1 on success.
static int chooseDecision(int i, int cidx[NCOL], int jok,
                          int realRunO[NCOL], int c3O[NCOL], int nwO[NCOL],
                          int gcO[NCOL], int nextIdxO[NCOL]) {
    int target = solve(i, cidx, jok);
    // enumerate per-colour run decisions (recursive) then groups; match target.
    int rr[NCOL], c3[NCOL], nw[NCOL], nextIdx[NCOL];
    // simple nested recursion via explicit stack over colours
    // (counts tiny; brute force)
    int stackk = 0; (void)stackk;
    // We do a plain recursive lambda-like via function pointer is messy in C; unroll with recursion helper:
    // Implement with a manual recursion using an inner function emulation:
    // Instead, do exhaustive loops bounded by MAXRUN per colour.
    // For clarity, recurse:
    // ---- inline recursion ----
    // We'll use a small explicit recursion through an array of states.
    // Colour 0..3, for each try (c3,nw,realRun).
    // Use goto-free nested loops via recursion function below.
    extern int _chooseRec(int, int, int[NCOL], int, int[NCOL], int[NCOL], int[NCOL],
                          int[NCOL], int[NCOL], int, int, int);
    return _chooseRec(i, 0, cidx, jok, realRunO, c3O, nwO, gcO, nextIdxO, 0, 0, target);
}

int _chooseRec(int i, int k, int cidx[NCOL], int jok,
               int realRunO[NCOL], int c3O[NCOL], int nwO[NCOL], int gcO[NCOL],
               int nextIdxO[NCOL], int realRunSum, int jokRunSum, int target) {
    if (k == NCOL) {
        int jokLeft = jokHi - jok - jokRunSum;
        int floorc[NCOL], availc[NCOL];
        for (int c = 0; c < NCOL; c++) {
            int rrk = realRunO[c];
            floorc[c] = lo[c][i] - rrk; if (floorc[c] < 0) floorc[c] = 0;
            availc[c] = hi[c][i] - rrk; if (availc[c] > 2) availc[c] = 2;
            if (floorc[c] > availc[c]) return 0;
        }
        int gc[NCOL];
        for (gc[0] = floorc[0]; gc[0] <= availc[0]; gc[0]++)
        for (gc[1] = floorc[1]; gc[1] <= availc[1]; gc[1]++)
        for (gc[2] = floorc[2]; gc[2] <= availc[2]; gc[2]++)
        for (gc[3] = floorc[3]; gc[3] <= availc[3]; gc[3]++) {
            int jNeed = groupsMinJokers(gc, jokLeft);
            if (jNeed < 0) continue;
            int gsum = gc[0]+gc[1]+gc[2]+gc[3];
            int nx = solve(i + 1, nextIdxO, jok + jokRunSum + jNeed);
            if (nx <= NEG) continue;
            if (realRunSum + gsum + nx == target) {
                for (int c = 0; c < NCOL; c++) gcO[c] = gc[c];
                return 1;
            }
        }
        return 0;
    }
    int x1 = gTri[cidx[k]][0], x2 = gTri[cidx[k]][1], x3 = gTri[cidx[k]][2];
    for (int c3 = 0; c3 <= x3; c3++)
    for (int nw = 0; x1 + x2 + c3 + nw <= MAXRUN; nw++) {
        int slots = x1 + x2 + c3 + nw;
        for (int realRun = 0; realRun <= slots && realRun <= hi[k][i]; realRun++) {
            int jokRun = slots - realRun;
            if (jok + jokRunSum + jokRun > jokHi) continue;
            int nx1 = nw, nx2 = x1, nx3 = x2 + c3;
            if (nx1 + nx2 + nx3 > MAXRUN) continue;
            int idx = gTriIdx[nx1][nx2][nx3]; if (idx < 0) continue;
            realRunO[k] = realRun; c3O[k] = c3; nwO[k] = nw; nextIdxO[k] = idx;
            if (_chooseRec(i, k + 1, cidx, jok, realRunO, c3O, nwO, gcO, nextIdxO,
                           realRunSum + realRun, jokRunSum + jokRun, target))
                return 1;
        }
    }
    return 0;
}

// rebuild groups at number i from gc[] and emit; returns jokers used.
static int emitGroups(int i, int gc[NCOL]) {
    int mx = 0, c1 = 0, c2 = 0;
    for (int k = 0; k < NCOL; k++) { if (gc[k] > mx) mx = gc[k]; if (gc[k]==1) c1++; else if (gc[k]==2) c2++; }
    if (mx == 0) return 0;
    // Build up to `mx` groups. Colour with gc=2 -> both groups; gc=1 -> one group.
    int G = mx; int jok = 0;
    // assign gc=1 colours to balance (greedy: fill group 0 first then 1)
    int grp[2][NCOL]; int gsz[2] = {0,0};
    for (int g = 0; g < 2; g++) for (int k = 0; k < NCOL; k++) grp[g][k] = 0;
    for (int k = 0; k < NCOL; k++) {
        if (gc[k] == 2) { grp[0][k] = 1; grp[1][k] = 1; gsz[0]++; gsz[1]++; }
    }
    for (int k = 0; k < NCOL; k++) if (gc[k] == 1) {
        int g = (G == 1) ? 0 : (gsz[0] <= gsz[1] ? 0 : 1);
        grp[g][k] = 1; gsz[g]++;
    }
    for (int g = 0; g < G; g++) {
        int need = gsz[g] < 3 ? 3 - gsz[g] : 0; jok += need;
        int p = setsLen; p += sprintf(setsOut + p, "  GROUP %d:", i);
        for (int k = 0; k < NCOL; k++) if (grp[g][k]) p += sprintf(setsOut + p, " %s", CNAME[k]);
        for (int j = 0; j < need; j++) p += sprintf(setsOut + p, " J");
        p += sprintf(setsOut + p, "\n"); setsLen = p;
    }
    return jok;
}

static void reconstruct(void) {
    memset(nOpen, 0, sizeof(nOpen)); setsLen = 0; memset(realUsed, 0, sizeof(realUsed));
    int cidx[NCOL] = {0,0,0,0}; int jok = 0;
    for (int i = 1; i <= NNUM; i++) {
        int realRun[NCOL], c3[NCOL], nw[NCOL], gc[NCOL], nextIdx[NCOL];
        for (int k=0;k<NCOL;k++){realRun[k]=c3[k]=nw[k]=gc[k]=0;nextIdx[k]=0;}
        if (!chooseDecision(i, cidx, jok, realRun, c3, nw, gc, nextIdx)) {
            sprintf(setsOut + setsLen, "  (trace failed at %d)\n", i); return;
        }
        int jokRunStep = 0;
        for (int k = 0; k < NCOL; k++) {
            // classify open runs by length
            // continue all len1,len2; c3 of len>=3; close rest; start nw new.
            // rebuild open list
            Run keep[8]; int nk = 0;
            int cont3 = c3[k];
            for (int idx = 0; idx < nOpen[k]; idx++) {
                Run *r = &openR[k][idx];
                int len = i - r->start; // tiles so far (covers start..i-1)
                if (len == 1 || len == 2) { r->len++; keep[nk++] = *r; }
                else { // len>=3
                    if (cont3 > 0) { r->len++; keep[nk++] = *r; cont3--; }
                    else emitRun(r);
                }
            }
            for (int s = 0; s < nw[k]; s++) { Run r; r.color=k; r.start=i; r.len=1; r.nj=0; keep[nk++]=r; }
            // jokers among run slots: slots = x1+x2+c3+nw ; realRun real, rest joker.
            int slots = 0; { int x1=gTri[cidx[k]][0],x2=gTri[cidx[k]][1]; slots=x1+x2+c3[k]+nw[k]; }
            int jokRun = slots - realRun[k];
            jokRunStep += jokRun;
            // mark jokers on the last jokRun kept runs' position i
            for (int t = 0; t < jokRun && t < nk; t++) {
                Run *r = &keep[nk-1-t]; if (r->nj < NNUM) r->jokerAt[r->nj++] = i;
            }
            memcpy(openR[k], keep, sizeof(Run)*nk); nOpen[k] = nk;
            realUsed[k][i] += realRun[k];
        }
        int jokGrp = emitGroups(i, gc);
        for (int k=0;k<NCOL;k++) realUsed[k][i] += gc[k];
        jok += jokRunStep + jokGrp;
        for (int k=0;k<NCOL;k++) cidx[k]=nextIdx[k];
    }
    for (int k = 0; k < NCOL; k++) for (int idx = 0; idx < nOpen[k]; idx++) emitRun(&openR[k][idx]);
}


// ============ Reusable entry point ============
// Inputs: board[c][n] (must-use counts), rackAvail[c][n] EXTRA rack copies,
// jokerBoard (must place), jokerRack (extra). c in 0..3, n in 1..13.
// Fills placeBuf ("Black: 1 3 ...") and setsBuf (arrangement). Returns rack tiles
// placed, or -1 if the board can't be validly arranged.
static int rk_solve(int board[NCOL][NNUM + 1], int rackAvail[NCOL][NNUM + 1],
                    int jokerBoard, int jokerRack,
                    char *placeBuf, int placeCap, char *setsBuf, int setsCap) {
    memset(lo, 0, sizeof(lo)); memset(hi, 0, sizeof(hi));
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) {
        lo[c][n] = board[c][n];
        hi[c][n] = board[c][n] + rackAvail[c][n];
    }
    jokLo = jokerBoard; jokHi = jokerBoard + jokerRack;
    gBoardNumbered = 0;
    for (int c = 0; c < NCOL; c++) for (int n = 1; n <= NNUM; n++) gBoardNumbered += lo[c][n];
    if (rkSetup() != 0) { if (setsBuf && setsCap) setsBuf[0] = 0; if (placeBuf && placeCap) placeBuf[0] = 0; return -1; }
    int start[NCOL] = {0,0,0,0};
    int best = solve(1, start, 0);
    int ret;
    if (best <= NEG) { ret = -1; if (setsBuf && setsCap) setsBuf[0] = 0; if (placeBuf && placeCap) placeBuf[0] = 0; }
    else {
        reconstruct();
        if (setsBuf && setsCap) { int n = setsLen < setsCap - 1 ? setsLen : setsCap - 1; memcpy(setsBuf, setsOut, n); setsBuf[n] = 0; }
        if (placeBuf && placeCap) {
            int p = 0;
            for (int c = 0; c < NCOL; c++) {
                int any = 0;
                for (int n = 1; n <= NNUM; n++) {
                    int add = realUsed[c][n] - lo[c][n];
                    for (int x = 0; x < add && p < placeCap - 8; x++) {
                        if (!any) { p += snprintf(placeBuf + p, placeCap - p, "%s:", CNAME[c]); any = 1; }
                        p += snprintf(placeBuf + p, placeCap - p, " %d", n);
                    }
                }
                if (any && p < placeCap - 2) p += snprintf(placeBuf + p, placeCap - p, "\n");
            }
            placeBuf[p] = 0;
        }
        ret = best - gBoardNumbered;
    }
    return ret;
}

#ifdef RK_TEST_MAIN
int main(void) {
    // stdin: NCOL lines? We'll hardcode input via a simple format:
    // lines "B c n" (board) or "R c n" (rack); c in 0..3, n in 1..13; "J board_count total_extra"?
    // Simpler: "J b r" sets joker board/rack counts. EOF to solve.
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
    if (rkSetup() != 0) { printf("out of memory\n"); return 1; }
    int start[NCOL] = {0, 0, 0, 0};
    int best = solve(1, start, 0);
    if (best <= NEG) { printf("INFEASIBLE (board can't be fully arranged with these tiles)\n"); return 0; }
    int rackPlaced = best - gBoardNumbered;
    printf("max real tiles on table = %d\n", best);
    printf("board numbered tiles     = %d\n", gBoardNumbered);
    printf("=> rack tiles placed     = %d\n", rackPlaced);

    reconstruct();
    // tiles to place from rack = realUsed - board(lo), per colour/number
    printf("\nPLACE FROM RACK:\n");
    int shown = 0;
    for (int k = 0; k < NCOL; k++) {
        int any = 0; char buf[256]; int p = 0;
        for (int n = 1; n <= NNUM; n++) {
            int add = realUsed[k][n] - lo[k][n];
            for (int x = 0; x < add; x++) { p += sprintf(buf + p, " %d", n); any = 1; shown++; }
        }
        if (any) printf("  %s:%s\n", CNAME[k], buf);
    }
    if (!shown) printf("  (nothing to place)\n");
    printf("\nRESULTING SETS:\n%s", setsOut);
    return 0;
}
#endif
