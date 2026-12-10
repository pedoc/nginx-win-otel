/*
 * Windows/C++ compatibility shim for the nginx OpenTelemetry module.
 *
 * nginx defines a 64-bit off_t and sets _OFF_T_DEFINED before any CRT header
 * that needs it; UCRT's <sys/stat.h> however uses the internal _off_t type.
 * Because _OFF_T_DEFINED makes <sys/types.h> skip its own block, _off_t would
 * otherwise stay undefined. Define it to the same 64-bit type.
 *
 * This header is force-included (/FI) into every module translation unit so
 * nginx's types win over the Windows CRT's 32-bit off_t.
 */
#ifndef OTEL_WIN_COMPAT_H_INCLUDED_
#define OTEL_WIN_COMPAT_H_INCLUDED_

#include <ngx_config.h>

typedef __int64 _off_t;

#endif
