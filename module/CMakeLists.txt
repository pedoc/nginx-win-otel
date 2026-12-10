cmake_minimum_required(VERSION 3.16)
project(otel_ngx_module_static CXX)

# Static-library build of the OpenTelemetry nginx module for the Windows port.
# The module is linked into nginx.exe through an nginx addon `config` file, so
# nginx's MSVC build needs no dynamic-module import library or exported symbols.

if (NOT DEFINED NGINX_SOURCE_DIR)
  message(FATAL_ERROR "NGINX_SOURCE_DIR must point at a configured nginx source tree")
endif()
if (NOT DEFINED OTEL_PREFIX)
  message(FATAL_ERROR "OTEL_PREFIX must point at the installed opentelemetry-cpp")
endif()

add_library(otel_ngx_module STATIC
  ${CMAKE_CURRENT_SOURCE_DIR}/src/nginx_config.cpp
  ${CMAKE_CURRENT_SOURCE_DIR}/src/trace_context.cpp
  ${CMAKE_CURRENT_SOURCE_DIR}/src/otel_ngx_module.cpp
  ${CMAKE_CURRENT_SOURCE_DIR}/src/propagate.cpp
  ${CMAKE_CURRENT_SOURCE_DIR}/src/script.cpp
)

target_compile_features(otel_ngx_module PRIVATE cxx_std_17)
target_compile_definitions(otel_ngx_module PRIVATE
  NOMINMAX
)
target_compile_options(otel_ngx_module PRIVATE
  /EHsc /W3
  # nginx must define off_t before any CRT header sees it; the shim also
  # provides the 64-bit _off_t that UCRT's sys/stat.h expects.
  /FI${CMAKE_CURRENT_SOURCE_DIR}/otel_win_compat.h
)

target_include_directories(otel_ngx_module PRIVATE
  ${NGINX_SOURCE_DIR}/objs
  ${NGINX_SOURCE_DIR}/src/core
  ${NGINX_SOURCE_DIR}/src/os/win32
  ${NGINX_SOURCE_DIR}/src/event
  ${NGINX_SOURCE_DIR}/src/event/modules
  ${NGINX_SOURCE_DIR}/src/http
  ${NGINX_SOURCE_DIR}/src/http/modules
  ${NGINX_SOURCE_DIR}/src/http/v2
  # nginx builds PCRE2/OpenSSL/zlib from source under objs/lib
  ${NGINX_SOURCE_DIR}/objs/lib/pcre2/src
  ${NGINX_SOURCE_DIR}/objs/lib/openssl/include
  ${NGINX_SOURCE_DIR}/objs/lib/zlib
  ${OTEL_PREFIX}/include
)
