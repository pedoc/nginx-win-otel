# nginx-win-otel

nginx for Windows x64 with the [OpenTelemetry nginx module](https://github.com/open-telemetry/opentelemetry-cpp-contrib/tree/main/instrumentation/nginx)
statically linked. Used by the ART standalone Windows deployment package so that
the nginx hop produces a SERVER span, matching the Linux bundle.

## Why a separate build

The upstream module states Linux only and builds as a Unix shared object. Its
sources themselves are portable (nginx API + opentelemetry-cpp only); the work
is in the Windows build:

- nginx's MSVC build provides no import library for dynamic modules, so the
  module is compiled as a static library and linked into `nginx.exe` through an
  nginx addon `config`.
- MSVC C++ headers pull in UCRT's 32-bit `off_t`, which conflicts with nginx's
  64-bit type. `module/otel_win_compat.h` is force-included and defines the
  64-bit `_off_t` that UCRT's `sys/stat.h` expects.
- Everything is built with the static CRT (`/MT`) and static dependency
  libraries, so the package only needs the system DLLs present on Windows
  Server 2012 R2.

## Build

Everything is driven by `scripts/build.ps1` and runs in GitHub Actions
(`windows-2022`, release asset `assets-nginx-1.28.3-win64-otel`).

nginx's own Win32 build system is used: `auto/configure` with `cl` and `nmake`,
with dependencies built from source first (protobuf, curl, opentelemetry-cpp).

Local reproduction prerequisites: Visual Studio C++ tools, Git for Windows,
Strawberry Perl, CMake.

```powershell
./scripts/build.ps1 -VSGenerator "Visual Studio 17 2022"
```

Output: `dist/nginx-1.28.3-win64-otel.zip` (nginx.exe + conf/mime.types +
licenses) and its SHA256.

## Usage in standalone

The bundle exposes the same directives as the Linux package:

```nginx
http {
    opentelemetry_service_name "ui-app";
    opentelemetry_otlp_traces_endpoint "http://127.0.0.1:4318/v1/traces";
    opentelemetry_operation_name "$request_method $request_uri";
    ...
    location /api/ {
        opentelemetry on;
        opentelemetry_propagate;
        ...
    }
}
```

The exporter reads `OTEL_EXPORTER_OTLP_HEADERS` from the nginx process
environment (`Authorization=Basic%20<base64>`).
