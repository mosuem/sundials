/*
 * Standalone smoke test for the unified SUNDIALS shared library artifact.
 *
 * Usage: smoke_test <lib_path_or_dir>
 *
 * Accepts either a direct path to the shared library or a directory containing
 * the library under its canonical name (libsundials.so / libsundials.dylib /
 * sundials.dll).
 *
 * Dynamically loads the library (dlopen / LoadLibraryExA) and solves four
 * small numerical problems:
 *   1. CVODES (BDF):      y' = -y, y(0) = 1   => y(1) = exp(-1)
 *   2. ARKODE (ERKStep):  y' = -y, y(0) = 1   => y(1) = exp(-1)
 *   3. IDAS (DAE):        y' + y = 0, y(0)=1  => y(1) = exp(-1)
 *   4. KINSOL (Newton):   x^2 - 4 = 0, x0=1.5 => x = 2.0
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
typedef HMODULE lib_t;
static lib_t open_lib(const char *path) {
  char full_path[4096];
  const char *resolved = _fullpath(full_path, path, sizeof full_path);
  if (!resolved) resolved = path;
  return LoadLibraryExA(resolved, NULL,
                        LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR |
                            LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
}
static void *sym(lib_t lib, const char *name) {
  return (void *)GetProcAddress(lib, name);
}
static void print_error(const char *what) {
  fprintf(stderr, "%s failed: Win32 error %lu\n", what,
          (unsigned long)GetLastError());
}
#define SEP "\\"
#define LIB_NAME "sundials.dll"
#else
#include <dlfcn.h>
typedef void *lib_t;
static lib_t open_lib(const char *path) {
  return dlopen(path, RTLD_NOW | RTLD_LOCAL);
}
static void *sym(lib_t lib, const char *name) { return dlsym(lib, name); }
static void print_error(const char *what) {
  fprintf(stderr, "%s failed: %s\n", what, dlerror());
}
#define SEP "/"
#ifdef __APPLE__
#define LIB_NAME "libsundials.dylib"
#else
#define LIB_NAME "libsundials.so"
#endif
#endif

/* Minimal ABI-compatible types (SUNDIALS 7.x, double precision, int64_t). */
typedef double sunrealtype;
typedef int64_t sunindextype;
typedef int SUNComm;
typedef int SUNErrCode;
typedef void *SUNContext;
typedef void *N_Vector;
typedef void *SUNMatrix;
typedef void *SUNLinearSolver;

/* Callback signatures */
typedef int (*CVRhsFn)(sunrealtype t, N_Vector y, N_Vector ydot, void *user_data);
typedef int (*ARKRhsFn)(sunrealtype t, N_Vector y, N_Vector ydot, void *user_data);
typedef int (*IDAResFn)(sunrealtype t, N_Vector yy, N_Vector yp, N_Vector rr,
                        void *user_data);
typedef int (*KINSysFn)(N_Vector uu, N_Vector fval, void *user_data);

/* Function pointers resolved from the library */
typedef SUNErrCode (*SUNDIALSGetVersion_fn)(char *version, int len);
typedef SUNErrCode (*SUNContext_Create_fn)(SUNComm comm, SUNContext *ctx);
typedef SUNErrCode (*SUNContext_Free_fn)(SUNContext *ctx);
typedef N_Vector (*N_VNew_Serial_fn)(sunindextype length, SUNContext ctx);
typedef void (*N_VDestroy_fn)(N_Vector v);
typedef sunrealtype *(*N_VGetArrayPointer_fn)(N_Vector v);
typedef void (*N_VConst_fn)(sunrealtype c, N_Vector z);

typedef SUNMatrix (*SUNDenseMatrix_fn)(sunindextype M, sunindextype N,
                                       SUNContext ctx);
typedef void (*SUNMatDestroy_fn)(SUNMatrix A);
typedef SUNLinearSolver (*SUNLinSol_Dense_fn)(N_Vector y, SUNMatrix A,
                                              SUNContext ctx);
typedef int (*SUNLinSolFree_fn)(SUNLinearSolver S);

typedef void *(*CVodeCreate_fn)(int lmm, SUNContext ctx);
typedef int (*CVodeInit_fn)(void *mem, CVRhsFn f, sunrealtype t0, N_Vector y0);
typedef int (*CVodeSStolerances_fn)(void *mem, sunrealtype reltol,
                                    sunrealtype abstol);
typedef int (*CVodeSetLinearSolver_fn)(void *mem, SUNLinearSolver LS,
                                       SUNMatrix A);
typedef int (*CVode_fn)(void *mem, sunrealtype tout, N_Vector yout,
                        sunrealtype *tret, int itask);
typedef void (*CVodeFree_fn)(void **mem);

typedef void *(*ERKStepCreate_fn)(ARKRhsFn f, sunrealtype t0, N_Vector y0,
                                  SUNContext ctx);
typedef int (*ARKodeSStolerances_fn)(void *mem, sunrealtype reltol,
                                     sunrealtype abstol);
typedef int (*ARKodeEvolve_fn)(void *mem, sunrealtype tout, N_Vector yout,
                               sunrealtype *tret, int itask);
typedef void (*ARKodeFree_fn)(void **mem);

typedef void *(*IDACreate_fn)(SUNContext ctx);
typedef int (*IDAInit_fn)(void *mem, IDAResFn res, sunrealtype t0,
                          N_Vector yy0, N_Vector yp0);
typedef int (*IDASStolerances_fn)(void *mem, sunrealtype reltol,
                                  sunrealtype abstol);
typedef int (*IDASetLinearSolver_fn)(void *mem, SUNLinearSolver LS,
                                     SUNMatrix A);
typedef int (*IDASolve_fn)(void *mem, sunrealtype tout, sunrealtype *tret,
                           N_Vector yret, N_Vector ypret, int itask);
typedef void (*IDAFree_fn)(void **mem);

typedef void *(*KINCreate_fn)(SUNContext ctx);
typedef int (*KINInit_fn)(void *mem, KINSysFn func, N_Vector tmpl);
typedef int (*KINSetLinearSolver_fn)(void *mem, SUNLinearSolver LS,
                                     SUNMatrix A);
typedef int (*KINSetFuncNormTol_fn)(void *mem, sunrealtype fnormtol);
typedef int (*KINSol_fn)(void *mem, N_Vector uu, int strategy,
                         N_Vector u_scale, N_Vector f_scale);
typedef void (*KINFree_fn)(void **mem);

static N_VGetArrayPointer_fn g_N_VGetArrayPointer = NULL;

static int decay_rhs(sunrealtype t, N_Vector y, N_Vector ydot,
                     void *user_data) {
  (void)t;
  (void)user_data;
  sunrealtype *yv = g_N_VGetArrayPointer(y);
  sunrealtype *dv = g_N_VGetArrayPointer(ydot);
  dv[0] = -yv[0];
  return 0;
}

static int dae_res(sunrealtype t, N_Vector yy, N_Vector yp, N_Vector rr,
                   void *user_data) {
  (void)t;
  (void)user_data;
  sunrealtype *yv = g_N_VGetArrayPointer(yy);
  sunrealtype *pv = g_N_VGetArrayPointer(yp);
  sunrealtype *rv = g_N_VGetArrayPointer(rr);
  rv[0] = pv[0] + yv[0];
  return 0;
}

static int kin_sys(N_Vector uu, N_Vector fval, void *user_data) {
  (void)user_data;
  sunrealtype *uv = g_N_VGetArrayPointer(uu);
  sunrealtype *fv = g_N_VGetArrayPointer(fval);
  fv[0] = uv[0] * uv[0] - 4.0;
  return 0;
}

static int failures = 0;

static void check(int ok, const char *what) {
  printf("%s: %s\n", ok ? "PASS" : "FAIL", what);
  if (!ok) failures++;
}

int main(int argc, char **argv) {
  char lib_path[4096];
  if (argc != 2) {
    fprintf(stderr, "usage: %s <lib_path_or_dir>\n", argv[0]);
    return 2;
  }
  setvbuf(stdout, NULL, _IONBF, 0);

  /* Accept either a direct library file path or a directory containing LIB_NAME. */
  lib_t lib = open_lib(argv[1]);
  if (!lib) {
    snprintf(lib_path, sizeof lib_path, "%s" SEP "%s", argv[1], LIB_NAME);
    lib = open_lib(lib_path);
    if (!lib) {
      print_error(argv[1]);
      return 1;
    }
  }

#define LOAD(name)                                   \
  name##_fn p_##name = (name##_fn)sym(lib, #name);   \
  if (!p_##name) {                                   \
    fprintf(stderr, "missing symbol: %s\n", #name);  \
    return 1;                                        \
  }

  LOAD(SUNDIALSGetVersion);
  LOAD(SUNContext_Create);
  LOAD(SUNContext_Free);
  LOAD(N_VNew_Serial);
  LOAD(N_VDestroy);
  LOAD(N_VGetArrayPointer);
  LOAD(N_VConst);
  LOAD(SUNDenseMatrix);
  LOAD(SUNMatDestroy);
  LOAD(SUNLinSol_Dense);
  LOAD(SUNLinSolFree);
  LOAD(CVodeCreate);
  LOAD(CVodeInit);
  LOAD(CVodeSStolerances);
  LOAD(CVodeSetLinearSolver);
  LOAD(CVode);
  LOAD(CVodeFree);
  LOAD(ERKStepCreate);
  LOAD(ARKodeSStolerances);
  LOAD(ARKodeEvolve);
  LOAD(ARKodeFree);
  LOAD(IDACreate);
  LOAD(IDAInit);
  LOAD(IDASStolerances);
  LOAD(IDASetLinearSolver);
  LOAD(IDASolve);
  LOAD(IDAFree);
  LOAD(KINCreate);
  LOAD(KINInit);
  LOAD(KINSetLinearSolver);
  LOAD(KINSetFuncNormTol);
  LOAD(KINSol);
  LOAD(KINFree);
#undef LOAD

  g_N_VGetArrayPointer = p_N_VGetArrayPointer;

  char version[64] = {0};
  int rc = p_SUNDIALSGetVersion(version, (int)sizeof version);
  check(rc == 0 && version[0] != '\0', "SUNDIALSGetVersion");
  printf("SUNDIALS version: %s\n", version);

  SUNContext ctx = NULL;
  rc = p_SUNContext_Create(0, &ctx);
  check(rc == 0 && ctx != NULL, "SUNContext_Create");
  if (failures) return 1;

  const double expected_exp = exp(-1.0);

  /* 1. CVODES (CV_BDF = 2, CV_NORMAL = 1) */
  {
    N_Vector y = p_N_VNew_Serial(1, ctx);
    p_N_VGetArrayPointer(y)[0] = 1.0;
    SUNMatrix A = p_SUNDenseMatrix(1, 1, ctx);
    SUNLinearSolver LS = p_SUNLinSol_Dense(y, A, ctx);
    void *cv = p_CVodeCreate(2, ctx);
    sunrealtype tret = 0.0;
    rc = p_CVodeInit(cv, decay_rhs, 0.0, y);
    if (rc == 0) rc = p_CVodeSStolerances(cv, 1e-8, 1e-10);
    if (rc == 0) rc = p_CVodeSetLinearSolver(cv, LS, A);
    if (rc == 0) rc = p_CVode(cv, 1.0, y, &tret, 1);
    double val = p_N_VGetArrayPointer(y)[0];
    printf("CVODES y(1) = %.12f (expected %.12f)\n", val, expected_exp);
    check(rc == 0 && fabs(val - expected_exp) < 1e-5,
          "CVODES solves y'=-y to exp(-1)");
    p_CVodeFree(&cv);
    p_SUNLinSolFree(LS);
    p_SUNMatDestroy(A);
    p_N_VDestroy(y);
  }

  /* 2. ARKODE ERKStep (ARK_NORMAL = 1) */
  {
    N_Vector y = p_N_VNew_Serial(1, ctx);
    p_N_VGetArrayPointer(y)[0] = 1.0;
    void *ark = p_ERKStepCreate(decay_rhs, 0.0, y, ctx);
    sunrealtype tret = 0.0;
    rc = p_ARKodeSStolerances(ark, 1e-8, 1e-10);
    if (rc == 0) rc = p_ARKodeEvolve(ark, 1.0, y, &tret, 1);
    double val = p_N_VGetArrayPointer(y)[0];
    printf("ARKODE ERKStep y(1) = %.12f (expected %.12f)\n", val, expected_exp);
    check(rc == 0 && fabs(val - expected_exp) < 1e-5,
          "ARKODE ERKStep solves y'=-y to exp(-1)");
    p_ARKodeFree(&ark);
    p_N_VDestroy(y);
  }

  /* 3. IDAS (IDA_NORMAL = 1) */
  {
    N_Vector y = p_N_VNew_Serial(1, ctx);
    N_Vector yp = p_N_VNew_Serial(1, ctx);
    p_N_VGetArrayPointer(y)[0] = 1.0;
    p_N_VGetArrayPointer(yp)[0] = -1.0;
    SUNMatrix A = p_SUNDenseMatrix(1, 1, ctx);
    SUNLinearSolver LS = p_SUNLinSol_Dense(y, A, ctx);
    void *ida = p_IDACreate(ctx);
    sunrealtype tret = 0.0;
    rc = p_IDAInit(ida, dae_res, 0.0, y, yp);
    if (rc == 0) rc = p_IDASStolerances(ida, 1e-8, 1e-10);
    if (rc == 0) rc = p_IDASetLinearSolver(ida, LS, A);
    if (rc == 0) rc = p_IDASolve(ida, 1.0, &tret, y, yp, 1);
    double val = p_N_VGetArrayPointer(y)[0];
    printf("IDAS y(1) = %.12f (expected %.12f)\n", val, expected_exp);
    check(rc == 0 && fabs(val - expected_exp) < 1e-5,
          "IDAS solves y'+y=0 to exp(-1)");
    p_IDAFree(&ida);
    p_SUNLinSolFree(LS);
    p_SUNMatDestroy(A);
    p_N_VDestroy(y);
    p_N_VDestroy(yp);
  }

  /* 4. KINSOL (KIN_NONE = 0) */
  {
    N_Vector u = p_N_VNew_Serial(1, ctx);
    N_Vector scale = p_N_VNew_Serial(1, ctx);
    p_N_VGetArrayPointer(u)[0] = 1.5;
    p_N_VConst(1.0, scale);
    SUNMatrix A = p_SUNDenseMatrix(1, 1, ctx);
    SUNLinearSolver LS = p_SUNLinSol_Dense(u, A, ctx);
    void *kin = p_KINCreate(ctx);
    rc = p_KINInit(kin, kin_sys, u);
    if (rc == 0) rc = p_KINSetLinearSolver(kin, LS, A);
    if (rc == 0) rc = p_KINSetFuncNormTol(kin, 1e-10);
    if (rc == 0) rc = p_KINSol(kin, u, 0, scale, scale);
    double val = p_N_VGetArrayPointer(u)[0];
    printf("KINSOL x = %.12f (expected 2.000000000000)\n", val);
    check(rc >= 0 && fabs(val - 2.0) < 1e-5, "KINSOL solves x^2-4=0 to 2.0");
    p_KINFree(&kin);
    p_SUNLinSolFree(LS);
    p_SUNMatDestroy(A);
    p_N_VDestroy(u);
    p_N_VDestroy(scale);
  }

  p_SUNContext_Free(&ctx);

  if (failures) {
    printf("%d check(s) failed\n", failures);
    return 1;
  }
  printf("All smoke checks passed.\n");
  return 0;
}
