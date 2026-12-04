/*
 * Umbrella header including all serial CPU SUNDIALS 7.9.0 public C headers
 * bound by ffigen for the sundials Dart package.
 */
#ifndef SUNDIALS_ALL_H
#define SUNDIALS_ALL_H

/* Core SUNDIALS */
#include <sundials/sundials_core.h>
#include <sundials/sundials_adaptcontroller.h>
#include <sundials/sundials_adjointcheckpointscheme.h>
#include <sundials/sundials_adjointstepper.h>
#include <sundials/sundials_band.h>
#include <sundials/sundials_context.h>
#include <sundials/sundials_dense.h>
#include <sundials/sundials_direct.h>
#include <sundials/sundials_domeigestimator.h>
#include <sundials/sundials_errors.h>
#include <sundials/sundials_iterative.h>
#include <sundials/sundials_linearsolver.h>
#include <sundials/sundials_logger.h>
#include <sundials/sundials_math.h>
#include <sundials/sundials_matrix.h>
#include <sundials/sundials_memory.h>
#include <sundials/sundials_nonlinearsolver.h>
#include <sundials/sundials_nvector.h>
#include <sundials/sundials_nvector_senswrapper.h>
#include <sundials/sundials_profiler.h>
#include <sundials/sundials_stepper.h>
#include <sundials/sundials_types.h>
#include <sundials/sundials_version.h>

/* NVector */
#include <nvector/nvector_serial.h>
#include <nvector/nvector_manyvector.h>

/* SUNMatrix */
#include <sunmatrix/sunmatrix_dense.h>
#include <sunmatrix/sunmatrix_band.h>
#include <sunmatrix/sunmatrix_sparse.h>

/* SUNLinearSolver */
#include <sunlinsol/sunlinsol_dense.h>
#include <sunlinsol/sunlinsol_band.h>
#include <sunlinsol/sunlinsol_pcg.h>
#include <sunlinsol/sunlinsol_spbcgs.h>
#include <sunlinsol/sunlinsol_spfgmr.h>
#include <sunlinsol/sunlinsol_spgmr.h>
#include <sunlinsol/sunlinsol_sptfqmr.h>

/* SUNNonlinearSolver */
#include <sunnonlinsol/sunnonlinsol_newton.h>
#include <sunnonlinsol/sunnonlinsol_fixedpoint.h>
#include <sunnonlinsol/sunnonlinsol_auto.h>

/* SUNAdaptController */
#include <sunadaptcontroller/sunadaptcontroller_imexgus.h>
#include <sunadaptcontroller/sunadaptcontroller_mrihtol.h>
#include <sunadaptcontroller/sunadaptcontroller_soderlind.h>

/* SUNAdjointCheckpointScheme & SUNDomEigEstimator & SUNMemoryHelper */
#include <sunadjointcheckpointscheme/sunadjointcheckpointscheme_fixed.h>
#include <sundomeigest/sundomeigest_power.h>
#include <sunmemory/sunmemory_system.h>

/* CVODES (superset of CVODE) */
#include <cvodes/cvodes.h>
#include <cvodes/cvodes_bandpre.h>
#include <cvodes/cvodes_bbdpre.h>
#include <cvodes/cvodes_diag.h>
#include <cvodes/cvodes_ls.h>
#include <cvodes/cvodes_proj.h>

/* ARKODE */
#include <arkode/arkode.h>
#include <arkode/arkode_arkstep.h>
#include <arkode/arkode_bandpre.h>
#include <arkode/arkode_bbdpre.h>
#include <arkode/arkode_butcher.h>
#include <arkode/arkode_butcher_dirk.h>
#include <arkode/arkode_butcher_erk.h>
#include <arkode/arkode_erkstep.h>
#include <arkode/arkode_forcingstep.h>
#include <arkode/arkode_ls.h>
#include <arkode/arkode_lsrkstep.h>
#include <arkode/arkode_mristep.h>
#include <arkode/arkode_splittingstep.h>
#include <arkode/arkode_sprk.h>
#include <arkode/arkode_sprkstep.h>

/* IDAS (superset of IDA) */
#include <idas/idas.h>
#include <idas/idas_bbdpre.h>
#include <idas/idas_ls.h>

/* KINSOL */
#include <kinsol/kinsol.h>
#include <kinsol/kinsol_bbdpre.h>
#include <kinsol/kinsol_ls.h>

#endif /* SUNDIALS_ALL_H */
