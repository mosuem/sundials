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
 * Portable symbol visibility / DLL export header for SUNDIALS.
 * -----------------------------------------------------------------*/

#ifndef SUNDIALS_EXPORT_H
#define SUNDIALS_EXPORT_H

#ifdef SUNDIALS_STATIC_DEFINE
#  define SUNDIALS_EXPORT
#  define SUNDIALS_NO_EXPORT
#else
#  if defined(_WIN32) || defined(__CYGWIN__)
#    if defined(sundials_EXPORTS) || defined(sundials_core_EXPORTS)
#      define SUNDIALS_EXPORT __declspec(dllexport)
#    else
#      define SUNDIALS_EXPORT __declspec(dllimport)
#    endif
#    define SUNDIALS_NO_EXPORT
#  elif defined(__GNUC__) && __GNUC__ >= 4
#    define SUNDIALS_EXPORT __attribute__((visibility("default")))
#    define SUNDIALS_NO_EXPORT __attribute__((visibility("hidden")))
#  else
#    define SUNDIALS_EXPORT
#    define SUNDIALS_NO_EXPORT
#  endif
#endif

#ifndef SUNDIALS_DEPRECATED_ATTRIBUTE
#  if defined(_MSC_VER)
#    define SUNDIALS_DEPRECATED_ATTRIBUTE __declspec(deprecated)
#  elif defined(__GNUC__) || defined(__clang__)
#    define SUNDIALS_DEPRECATED_ATTRIBUTE __attribute__((__deprecated__))
#  else
#    define SUNDIALS_DEPRECATED_ATTRIBUTE
#  endif
#endif

#ifndef SUNDIALS_DEPRECATED_EXPORT
#  define SUNDIALS_DEPRECATED_EXPORT SUNDIALS_EXPORT SUNDIALS_DEPRECATED_ATTRIBUTE
#endif

#ifndef SUNDIALS_DEPRECATED_NO_EXPORT
#  define SUNDIALS_DEPRECATED_NO_EXPORT SUNDIALS_NO_EXPORT SUNDIALS_DEPRECATED_ATTRIBUTE
#endif

#endif /* SUNDIALS_EXPORT_H */
