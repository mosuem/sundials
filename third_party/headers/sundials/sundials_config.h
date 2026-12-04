/* -----------------------------------------------------------------
 * SUNDIALS Copyright Start
 * Copyright (c) 2025-2026, Lawrence Livermore National Security,
 * University of Maryland Baltimore County, and the SUNDIALS contributors.
 * Copyright (c) 2013-2025, Lawrence Livermore National Security
 * and Southern Methodist University.
 * Copyright (c) 2002-2013, Lawrence Livermore National Security.
 * All rights reserved.
 *
 * See the top-level LICENSE and NOTICE files for details.
 *
 * SPDX-License-Identifier: BSD-3-Clause
 * SUNDIALS Copyright End
 * -----------------------------------------------------------------
 * Portable SUNDIALS 7.9.0 configuration header (double precision,
 * 64-bit indices, serial CPU, no MPI).
 * -----------------------------------------------------------------*/

#ifndef _SUNDIALS_CONFIG_H
#define _SUNDIALS_CONFIG_H

#include "sundials/sundials_export.h"

#if defined(__cplusplus)
#  define SUNDIALS_NOEXCEPT noexcept
#else
#  define SUNDIALS_NOEXCEPT
#endif

#ifndef SUNDIALS_DEPRECATED_MSG
#  if defined(_MSC_VER)
#    define SUNDIALS_DEPRECATED_MSG(msg) __declspec(deprecated(msg))
#  elif defined(__GNUC__) || defined(__clang__)
#    define SUNDIALS_DEPRECATED_MSG(msg) __attribute__((__deprecated__(msg)))
#  else
#    define SUNDIALS_DEPRECATED_MSG(msg)
#  endif
#endif

#ifndef SUNDIALS_DEPRECATED_EXPORT_MSG
#  define SUNDIALS_DEPRECATED_EXPORT_MSG(msg) SUNDIALS_EXPORT SUNDIALS_DEPRECATED_MSG(msg)
#endif

#ifndef SUNDIALS_DEPRECATED_NO_EXPORT_MSG
#  define SUNDIALS_DEPRECATED_NO_EXPORT_MSG(msg) SUNDIALS_NO_EXPORT SUNDIALS_DEPRECATED_MSG(msg)
#endif

/* ------------------------------------------------------------------
 * SUNDIALS version numbers
 * -----------------------------------------------------------------*/

#define SUNDIALS_VERSION "7.9.0"
#define SUNDIALS_VERSION_MAJOR 7
#define SUNDIALS_VERSION_MINOR 9
#define SUNDIALS_VERSION_PATCH 0
#define SUNDIALS_VERSION_LABEL ""
#define SUNDIALS_GIT_VERSION ""

/* ------------------------------------------------------------------
 * SUNDIALS build configuration
 * -----------------------------------------------------------------*/

#if defined(__GNUC__) || defined(__clang__)
#  define SUNDIALS_C_COMPILER_HAS_BUILTIN_EXPECT
#  define SUNDIALS_C_COMPILER_HAS_ATTRIBUTE_UNUSED
#endif

/* Precision: double */
#define SUNDIALS_DOUBLE_PRECISION 1

/* Index type: 64-bit signed integer */
#define SUNDIALS_INT64_T 1
#define SUNDIALS_INDEX_TYPE int64_t

/* Counter type */
#define SUNDIALS_COUNTER_TYPE long int

/* Timers: POSIX on non-Windows, Win32 QueryPerformanceCounter on Windows */
#if !defined(_WIN32) && !defined(WIN32)
#  define SUNDIALS_HAVE_POSIX_TIMERS
#endif

/* Error checking enabled; logging disabled at compile time */
#define SUNDIALS_ENABLE_ERROR_CHECKS
#define SUNDIALS_LOGGING_LEVEL 0

/* Build metadata */
#define SUN_C_COMPILER ""
#define SUN_C_COMPILER_VERSION ""
#define SUN_C_COMPILER_FLAGS ""
#define SUN_CXX_COMPILER ""
#define SUN_CXX_COMPILER_VERSION ""
#define SUN_CXX_COMPILER_FLAGS ""
#define SUN_FORTRAN_COMPILER ""
#define SUN_FORTRAN_COMPILER_VERSION ""
#define SUN_FORTRAN_COMPILER_FLAGS ""
#define SUN_BUILD_TYPE "Release"
#define SUN_JOB_ID ""
#define SUN_JOB_START_TIME ""
#define SUN_TPL_LIST ""
#define SUN_TPL_LIST_SIZE "0"
#define SUNDIALS_SPACK_VERSION ""

/* MPI disabled */
#define SUNDIALS_MPI_ENABLED 0

/* Enabled SUNDIALS modules */
#define SUNDIALS_ARKODE 1
#define SUNDIALS_CVODES 1
#define SUNDIALS_IDAS 1
#define SUNDIALS_KINSOL 1
#define SUNDIALS_NVECTOR_SERIAL 1
#define SUNDIALS_NVECTOR_MANYVECTOR 1
#define SUNDIALS_SUNMATRIX_BAND 1
#define SUNDIALS_SUNMATRIX_DENSE 1
#define SUNDIALS_SUNMATRIX_SPARSE 1
#define SUNDIALS_SUNLINSOL_BAND 1
#define SUNDIALS_SUNLINSOL_DENSE 1
#define SUNDIALS_SUNLINSOL_PCG 1
#define SUNDIALS_SUNLINSOL_SPBCGS 1
#define SUNDIALS_SUNLINSOL_SPFGMR 1
#define SUNDIALS_SUNLINSOL_SPGMR 1
#define SUNDIALS_SUNLINSOL_SPTFQMR 1
#define SUNDIALS_SUNNONLINSOL_NEWTON 1
#define SUNDIALS_SUNNONLINSOL_FIXEDPOINT 1
#define SUNDIALS_SUNNONLINSOL_AUTO 1
#define SUNDIALS_SUNADAPTCONTROLLER_IMEXGUS 1
#define SUNDIALS_SUNADAPTCONTROLLER_MRIHTOL 1
#define SUNDIALS_SUNADAPTCONTROLLER_SODERLIND 1
#define SUNDIALS_SUNADJOINTCHECKPOINTSCHEME_FIXED 1
#define SUNDIALS_SUNDOMEIGEST_POWER 1
#define SUNDIALS_SUNMEMORY_SYSTEM 1

#endif /* _SUNDIALS_CONFIG_H */
