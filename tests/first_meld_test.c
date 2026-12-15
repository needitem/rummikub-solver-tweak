// Host test for rk_first_meld_min (rksolver.h): the first meld uses the fewest
// rack tiles that reach 30 points; ties go to fewer jokers, then more points.
//
//   cc -std=c99 -O2 -Wall -Wno-unused-function -I. -o /tmp/first_meld_test tests/first_meld_test.c && /tmp/first_meld_test
//
// Random racks are checked against an independent brute force (every sub-multiset
// of up to 7 rack tiles, partitioned into valid sets in every way; runs up to 7).
// Racks whose best meld needs more than 7 tiles are only checked for validity.
#include <stdio.h>
#include <string.h>
#include "rksolver.h"

#ifndef ITER
#define ITER 600
#endif

static int bp(int cnt[NCOL][NNUM+1], int jok){ // max points partitioning all, -1e6 if impossible
  int c0=-1,n0=-1;
  for(int n=1;n<=NNUM&&c0<0;n++) for(int c=0;c<NCOL;c++) if(cnt[c][n]){c0=c;n0=n;break;}
  if(c0<0) return jok? -1000000:0;
  int best=-1000000;
  cnt[c0][n0]--;
  // runs of colour c0 containing n0
  for(int s=1;s<=n0;s++) for(int len=3;s+len-1<=NNUM&&len<=7;len++){ if(s+len-1<n0) continue;
    // positions except n0: each real or joker -> enumerate masks
    int pos[13],np=0; for(int n=s;n<s+len;n++) if(n!=n0) pos[np++]=n;
    for(int m=0;m<(1<<np);m++){ // bit=1 -> joker
      int jn=0,ok=1; for(int q=0;q<np;q++){ if(m>>q&1) jn++; else if(!cnt[c0][pos[q]]) ok=0; }
      if(!ok||jn>jok) continue;
      // check duplicates: same position real twice not possible (distinct n)
      for(int q=0;q<np;q++) if(!(m>>q&1)) cnt[c0][pos[q]]--;
      int pts=0; for(int n=s;n<s+len;n++) pts+=n;
      int r=bp(cnt,jok-jn); if(r>-1000000&&r+pts>best) best=r+pts;
      for(int q=0;q<np;q++) if(!(m>>q&1)) cnt[c0][pos[q]]++;
    }}
  // groups at n0 containing c0
  for(int mask=0;mask<16;mask++){ if(!(mask>>c0&1)) continue; int sz=__builtin_popcount(mask); if(sz<3) continue;
    int oc[4],no=0; for(int c=0;c<4;c++) if(c!=c0&&(mask>>c&1)) oc[no++]=c;
    for(int m=0;m<(1<<no);m++){ int jn=0,ok=1; for(int q=0;q<no;q++){ if(m>>q&1) jn++; else if(!cnt[oc[q]][n0]) ok=0;}
      if(!ok||jn>jok) continue;
      for(int q=0;q<no;q++) if(!(m>>q&1)) cnt[oc[q]][n0]--;
      int r=bp(cnt,jok-jn); if(r>-1000000&&r+n0*sz>best) best=r+n0*sz;
      for(int q=0;q<no;q++) if(!(m>>q&1)) cnt[oc[q]][n0]++;
    }}
  cnt[c0][n0]++;
  return best;
}
// enumerate sub-multisets of real tiles with size<=K
static int R[NCOL][NNUM+1], J, K; static int bT,bJ,bP;
static int S[NCOL][NNUM+1];
static void en(int idx,int sz){
  if(idx==NCOL*NNUM){
    for(int j=0;j<=J;j++){ int t=sz+j; if(t<3||sz==0) continue;
      if(t>bT) continue;
      int tmp[NCOL][NNUM+1]; memcpy(tmp,S,sizeof tmp); int p=bp(tmp,j);
      if(p>=30){ if(t<bT||(t==bT&&(j<bJ||(j==bJ&&p>bP)))){bT=t;bJ=j;bP=p;} } }
    return; }
  int c=idx/NNUM,n=idx%NNUM+1;
  for(int k=0;k<=R[c][n]&&sz+k<=K;k++){ S[c][n]=k; en(idx+1,sz+k);} S[c][n]=0;
}
static unsigned rs = 12345;
static unsigned rnd(void) { rs = rs * 1103515245u + 12345u; return rs >> 8; }

int main(void) {
    static RKResult r;
    int fails = 0, cmp = 0, capped = 0;
    for (int it = 0; it < ITER; it++) {
        memset(R, 0, sizeof R);
        int nt = 8 + rnd() % 10, tries = 0;
        J = rnd() % 3 == 0 ? rnd() % 3 : 0;
        for (int i = 0; i < nt;) {
            int c = rnd() % 4, n = 1 + rnd() % 13;
            if (R[c][n] < 2) { R[c][n]++; i++; }
            if (++tries > 1000) break;
        }
        K = 7; bT = 99; bJ = 99; bP = -1; memset(S, 0, sizeof S); en(0, 0);
        int cap = 0;
        int t = rk_first_meld_min_ex(R, J, 30, &r, 0, &cap);
        capped += cap;
        int pts = 0, jk = 0;
        for (int s = 0; s < r.nSets; s++)
            for (int q = 0; q < r.sets[s].n; q++) { pts += r.sets[s].t[q].num; jk += r.sets[s].t[q].joker; }
        if (bT <= 7) {
            cmp++;
            if (t != bT || jk != bJ || pts != bP) {
                fails++;
                if (fails < 10) printf("MISMATCH it=%d solver t=%d j=%d p=%d brute t=%d j=%d p=%d\n",
                                       it, t, jk, pts, bT, bJ, bP);
            }
        } else if (t > 0 && t <= 7) { fails++; printf("solver found %d tiles, brute force none\n", t); }
        int used[NCOL][NNUM + 1]; memset(used, 0, sizeof used);
        for (int q = 0; q < r.nPlace; q++) used[r.place[q].color][r.place[q].num]++;
        for (int c = 0; c < NCOL; c++)
            for (int n = 1; n <= NNUM; n++)
                if (used[c][n] > R[c][n]) { fails++; printf("uses a tile the rack does not have\n"); }
        if (jk > J) { fails++; printf("uses more jokers than the rack has\n"); }
        if (t > 0 && (pts < 30 || t != r.placed + jk)) { fails++; printf("bad result t=%d pts=%d\n", t, pts); }
    }
    printf("compared=%d capped=%d\n", cmp, capped);
    if (fails || capped) { printf("%d failure(s)\n", fails); return 1; }
    printf("all first-meld checks passed\n");
    return 0;
}
