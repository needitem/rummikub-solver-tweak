// Standalone CLI build of the solver in ../rksolver.h, for testing:
//   cc -O2 -o rksolve solver/rksolve.c
// Reads a board/rack spec on stdin (see main in rksolver.h) and prints the optimum.
#define RK_TEST_MAIN
#include "../rksolver.h"
