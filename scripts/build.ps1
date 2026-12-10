#requires -Version 5.1
<#
.SYNOPSIS
  Builds nginx.exe for Windows with the OpenTelemetry nginx module statically
  linked, together with its dependencies (OpenSSL, PCRE2, zlib, protobuf,
  libcurl, opentelemetry-cpp).

.DESCRIPTION
  Intended for GitHub Actions (windows-2019/windows-2022) and for local
  reproduction. MSVC binaries are built with the static CRT (/MT); the module
  is a static library linked into nginx.exe, so no import library or exported
  nginx symbols are required.

  nginx itself is configured and built with its own nmake-based Win32 build
  system; this script only drives it.
#>
param(
  [string]$WorkDir = (Join-Path $PSScriptRoot '..\work'),
  [string]$OutputDir = (Join-Path $PSScriptRoot '..\dist'),
  [string]$NginxVersion = '1.28.3',
  [string]$OpenSslVersion = '3.0.16',
  [string]$Pcre2Version = '10.44',
  [string]$ZlibVersion = '1.3.1',
  [string]$ProtobufVersion = '3.21.12',
  [string]$ProtobufReleaseTag = 'v21.12',
  [string]$CurlVersion = '8.11.1',
  [string]$OtelCppVersion = 'v1.18.0',
  [string]$VSGenerator = 'Visual Studio 17 2022'
)

$ErrorActionPreference = 'Stop'

function Step([string]$Message) {
  Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Invoke-Download([string]$Url, [string]$Destination) {
  if (Test-Path $Destination) { return }
  Step "download $Url"
  Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Destination -TimeoutSec 600
}

function Expand-Tar([string]$Archive, [string]$Destination) {
  New-Item -ItemType Directory -Force -Path $Destination | Out-Null
  tar -xzf $Archive -C $Destination
  if ($LASTEXITCODE -ne 0) { throw "tar failed for $Archive" }
}

function Invoke-Checked([string]$FilePath, [string[]]$Arguments) {
  & $FilePath @Arguments
  if ($LASTEXITCODE -ne 0) { throw "$FilePath failed with exit code $LASTEXITCODE" }
}

function Configure-Cmake([string]$Source, [string]$Build, [string[]]$Arguments) {
  $all = @('-S', $Source, '-B', $Build, '-G', $VSGenerator, '-A', 'x64') + $Arguments
  Invoke-Checked 'cmake' $all
}

function Build-Cmake([string]$Build, [string]$Target = 'install') {
  $jobs = [Math]::Max(2, [Environment]::ProcessorCount)
  Invoke-Checked 'cmake' @('--build', $Build, '--config', 'Release', '-j', "$jobs", '--target', $Target)
}

function Find-VcVars([string]$Generator) {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (-not (Test-Path $vswhere)) { throw "vswhere.exe not found: $vswhere" }
  $vswhereArgs = @('-latest', '-products', '*',
                   '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
                   '-find', 'VC\Auxiliary\Build\vcvars64.bat')
  if ($Generator -match '2019') { $vswhereArgs = @('-version', '[16.0,17.0)') + $vswhereArgs }
  if ($Generator -match '2022') { $vswhereArgs = @('-version', '[17.0,18.0)') + $vswhereArgs }
  $found = & $vswhere @vswhereArgs | Select-Object -First 1
  if (-not $found -or -not (Test-Path $found)) { throw "vcvars64.bat not found for $Generator" }
  return $found
}

function Find-PerlBin() {
  $candidates = @(
    'C:\Strawberry\perl\bin',
    (Join-Path $env:USERPROFILE 'scoop\apps\perl\current\perl\bin')
  )
  foreach ($dir in $candidates) {
    if (Test-Path (Join-Path $dir 'perl.exe')) { return $dir }
  }
  throw "Strawberry Perl not found (needed by the nginx/OpenSSL build)"
}

function Find-GitBin() {
  $candidates = @(
    (Join-Path $env:ProgramFiles 'Git\bin'),
    (Join-Path ${env:ProgramFiles(x86)} 'Git\bin')
  )
  foreach ($dir in $candidates) {
    if (Test-Path (Join-Path $dir 'bash.exe')) { return $dir }
  }
  throw "Git for Windows (bash.exe) not found"
}

$WorkDir = [IO.Path]::GetFullPath($WorkDir)
$OutputDir = [IO.Path]::GetFullPath($OutputDir)
$srcDir = Join-Path $WorkDir 'src'
$downloadDir = Join-Path $WorkDir 'downloads'
$buildRoot = Join-Path $WorkDir 'build'
New-Item -ItemType Directory -Force -Path $srcDir, $downloadDir, $buildRoot, $OutputDir | Out-Null

$nginxSrc = Join-Path $srcDir "nginx-$NginxVersion"
$protobufSrc = Join-Path $srcDir "protobuf-$ProtobufVersion"
$curlSrc = Join-Path $srcDir "curl-$CurlVersion"
$otelSrc = Join-Path $srcDir 'opentelemetry-cpp'
$protobufBuild = Join-Path $buildRoot 'protobuf'
$curlBuild = Join-Path $buildRoot 'curl'
$otelBuild = Join-Path $buildRoot 'otel'
$moduleBuild = Join-Path $buildRoot 'module'
$protobufPrefix = Join-Path $WorkDir 'install\protobuf'
$curlPrefix = Join-Path $WorkDir 'install\curl'
$otelPrefix = Join-Path $WorkDir 'install\otel'

Step "paths"
Write-Host "  work    : $WorkDir"
Write-Host "  output  : $OutputDir"
Write-Host "  nginx   : $NginxVersion"

# ---------------------------------------------------------------- downloads

Invoke-Download "https://nginx.org/download/nginx-$NginxVersion.tar.gz" (Join-Path $downloadDir "nginx-$NginxVersion.tar.gz")
Invoke-Download "https://www.openssl.org/source/openssl-$OpenSslVersion.tar.gz" (Join-Path $downloadDir "openssl-$OpenSslVersion.tar.gz")
Invoke-Download "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-$Pcre2Version/pcre2-$Pcre2Version.tar.gz" (Join-Path $downloadDir "pcre2-$Pcre2Version.tar.gz")
Invoke-Download "https://github.com/madler/zlib/releases/download/v$ZlibVersion/zlib-$ZlibVersion.tar.gz" (Join-Path $downloadDir "zlib-$ZlibVersion.tar.gz")
Invoke-Download "https://github.com/protocolbuffers/protobuf/releases/download/$ProtobufReleaseTag/protobuf-cpp-$ProtobufVersion.tar.gz" (Join-Path $downloadDir "protobuf-cpp-$ProtobufVersion.tar.gz")
Invoke-Download "https://curl.se/download/curl-$CurlVersion.tar.gz" (Join-Path $downloadDir "curl-$CurlVersion.tar.gz")

if (-not (Test-Path $nginxSrc)) { Expand-Tar (Join-Path $downloadDir "nginx-$NginxVersion.tar.gz") $srcDir }
if (-not (Test-Path $protobufSrc)) { Expand-Tar (Join-Path $downloadDir "protobuf-cpp-$ProtobufVersion.tar.gz") $srcDir }
if (-not (Test-Path $curlSrc)) { Expand-Tar (Join-Path $downloadDir "curl-$CurlVersion.tar.gz") $srcDir }
if (-not (Test-Path $otelSrc)) {
  Step "clone opentelemetry-cpp $OtelCppVersion"
  Invoke-Checked 'git' @('clone', '--depth', '1', '--recurse-submodules', '--shallow-submodules',
                        '--branch', $OtelCppVersion,
                        'https://github.com/open-telemetry/opentelemetry-cpp.git', $otelSrc)
}

# nginx build-time library sources (nginx compiles these itself)
$nginxLib = Join-Path $nginxSrc 'objs\lib'
New-Item -ItemType Directory -Force -Path $nginxLib | Out-Null
foreach ($pair in @(
    @{ Name = 'openssl'; Archive = "openssl-$OpenSslVersion" },
    @{ Name = 'pcre2';   Archive = "pcre2-$Pcre2Version" },
    @{ Name = 'zlib';    Archive = "zlib-$ZlibVersion" }
  )) {
  $dst = Join-Path $nginxLib $pair.Name
  if (-not (Test-Path $dst)) {
    Expand-Tar (Join-Path $downloadDir "$($pair.Archive).tar.gz") $nginxLib
    $extracted = Get-ChildItem $nginxLib -Directory | Where-Object { $_.Name -like "$($pair.Archive)*" } | Select-Object -First 1
    if (-not $extracted) { throw "archive $($pair.Archive) did not extract as expected" }
    Move-Item $extracted.FullName $dst
  }
}

# ---------------------------------------------------------------- nginx prepare

Step "prepare nginx addon and toolchain"
$addonDir = Join-Path $nginxSrc 'addon'
New-Item -ItemType Directory -Force -Path $addonDir | Out-Null
Copy-Item (Join-Path $PSScriptRoot '..\module\config') (Join-Path $addonDir 'config') -Force
$winStatic = Join-Path $nginxSrc 'winstatic'
New-Item -ItemType Directory -Force -Path $winStatic | Out-Null

$vcvars = Find-VcVars $VSGenerator
$perlBin = Find-PerlBin
$gitBin = Find-GitBin
$gitUsrBin = Join-Path (Split-Path $gitBin -Parent) 'usr\bin'
Write-Host "  vcvars  : $vcvars"
Write-Host "  perl    : $perlBin"

function Write-NginxCommand([string]$Name, [string]$BashCommand) {
  $path = Join-Path $WorkDir $Name
  $lines = @(
    '@echo off',
    "call `"$vcvars`" >nul || exit /b 1",
    "set `"PATH=$perlBin;%PATH%;$gitUsrBin;$gitBin`"",
    "bash --noprofile --norc -c `"$BashCommand`""
  )
  Set-Content -Path $path -Value $lines -Encoding ASCII
  return $path
}

function Write-CmdScript([string]$Name, [string[]]$CommandLines) {
  $path = Join-Path $WorkDir $Name
  $lines = @(
    '@echo off',
    "call `"$vcvars`" >nul || exit /b 1",
    "set `"PATH=$perlBin;%PATH%;$gitUsrBin;$gitBin`""
  ) + $CommandLines
  Set-Content -Path $path -Value $lines -Encoding ASCII
  return $path
}

$nginxPosix = $nginxSrc -replace '\\', '/'
$configure = './configure --with-cc=cl --prefix= --conf-path=conf/nginx.conf ' +
  '--pid-path=logs/nginx.pid --http-log-path=logs/access.log --error-log-path=logs/error.log ' +
  '--sbin-path=nginx.exe --http-client-body-temp-path=temp/client_body_temp ' +
  '--http-proxy-temp-path=temp/proxy_temp --http-fastcgi-temp-path=temp/fastcgi_temp ' +
  '--http-scgi-temp-path=temp/scgi_temp --http-uwsgi-temp-path=temp/uwsgi_temp ' +
  '--with-cc-opt=-DFD_SETSIZE=1024 --with-compat ' +
  '--with-http_ssl_module --with-http_v2_module --with-http_realip_module --with-http_stub_status_module ' +
  "--with-openssl=objs/lib/openssl --with-openssl-opt=no-asm " +
  '--with-pcre=objs/lib/pcre2 --with-zlib=objs/lib/zlib --add-module=addon'
$configureCmd = Write-NginxCommand 'configure-nginx.cmd' "cd `"$nginxPosix`" && $configure"

Step "configure nginx"
Invoke-Checked 'cmd' @('/c', $configureCmd)

# The module compile needs pcre2.h; nginx's PCRE2 library rule generates it
# from the .generic files while building the library, which happens after the
# module static library. Materialize the generated headers up front.
$pcre2Src = Join-Path $nginxLib 'pcre2\src'
Copy-Item (Join-Path $pcre2Src 'pcre2.h.generic') (Join-Path $pcre2Src 'pcre2.h') -Force
Copy-Item (Join-Path $pcre2Src 'config.h.generic') (Join-Path $pcre2Src 'config.h') -Force
Copy-Item (Join-Path $pcre2Src 'pcre2_chartables.c.dist') (Join-Path $pcre2Src 'pcre2_chartables.c') -Force

# Same story for OpenSSL: OpenSSL 3.x ships public headers as *.h.in templates
# and generates ssl.h etc. only while nginx builds OpenSSL at nmake time,
# which runs after the module build. Run Configure and the generated-header
# target now, with the target/options nginx itself will pass.
Step "generate OpenSSL headers for the module build"
$opensslDir = Join-Path $nginxLib 'openssl'
$opensslTarget = 'VC-WIN64A'
$opensslOpt = ''
$nginxMakefile = Join-Path $nginxSrc 'objs\Makefile'
if (Test-Path $nginxMakefile) {
  $makefileText = Get-Content $nginxMakefile -Raw
  if ($makefileText -match 'OPENSSL_TARGET="([^"]+)"') { $opensslTarget = $Matches[1] }
  if ($makefileText -match 'OPENSSL_OPT="([^"]*)"') { $opensslOpt = $Matches[1] }
}
Write-Host "  target  : $opensslTarget $opensslOpt"
$perlExe = Join-Path $perlBin 'perl.exe'
$opensslGenCmd = Write-CmdScript 'openssl-headers.cmd' @(
  "cd /d `"$opensslDir`"",
  "`"$perlExe`" Configure $opensslTarget no-shared no-threads $opensslOpt",
  "if errorlevel 1 exit /b 1",
  "nmake build_generated"
)
Invoke-Checked 'cmd' @('/c', $opensslGenCmd)
$sslHeader = Join-Path $opensslDir 'include\openssl\ssl.h'
if (-not (Test-Path $sslHeader)) { throw "OpenSSL header generation did not produce $sslHeader" }

# ---------------------------------------------------------------- dependencies

Step "build protobuf $ProtobufVersion (static, /MT)"
Configure-Cmake $protobufSrc $protobufBuild @(
  '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
  '-Dprotobuf_BUILD_TESTS=OFF',
  '-Dprotobuf_BUILD_SHARED_LIBS=OFF',
  "-DCMAKE_INSTALL_PREFIX=$protobufPrefix"
)
Build-Cmake $protobufBuild

Step "build libcurl $CurlVersion (static, Schannel, /MT)"
Configure-Cmake $curlSrc $curlBuild @(
  '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
  '-DBUILD_SHARED_LIBS=OFF',
  '-DBUILD_STATIC_LIBS=ON',
  '-DCURL_USE_SCHANNEL=ON',
  '-DCURL_DISABLE_LDAP=ON', '-DCURL_DISABLE_LDAPS=ON',
  '-DCURL_DISABLE_TELNET=ON', '-DCURL_DISABLE_DICT=ON', '-DCURL_DISABLE_FILE=ON',
  '-DCURL_DISABLE_FTP=ON', '-DCURL_DISABLE_TFTP=ON',
  '-DCURL_ZLIB=OFF', '-DCURL_BROTLI=OFF', '-DCURL_ZSTD=OFF',
  '-DUSE_NGHTTP2=OFF', '-DCURL_USE_LIBPSL=OFF',
  "-DCMAKE_INSTALL_PREFIX=$curlPrefix"
)
Build-Cmake $curlBuild

Step "build opentelemetry-cpp $OtelCppVersion (static, /MT, OTLP/HTTP)"
Configure-Cmake $otelSrc $otelBuild @(
  '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
  '-DCMAKE_BUILD_TYPE=Release',
  '-DWITH_OTLP_HTTP=ON', '-DWITH_OTLP_GRPC=OFF',
  '-DWITH_PROMETHEUS=OFF', '-DWITH_ELASTICSEARCH=OFF',
  '-DBUILD_TESTING=OFF', '-DWITH_EXAMPLES=OFF', '-DWITH_FUNC_TESTS=OFF',
  '-DBUILD_SHARED_LIBS=OFF', '-DOPENTELEMETRY_INSTALL=ON',
  '-DCMAKE_CXX_STANDARD=17',
  # Keep imported-target includes out of /external:I: VS2019 ignores those
  # unless /external:W is emitted, which makes protobuf headers invisible.
  '-DCMAKE_NO_SYSTEM_FROM_IMPORTED=ON',
  "-DProtobuf_PROTOC_EXECUTABLE=$(Join-Path $protobufPrefix 'bin\protoc.exe')",
  "-DCMAKE_PREFIX_PATH=$protobufPrefix;$curlPrefix",
  "-DCMAKE_INSTALL_PREFIX=$otelPrefix"
)
Build-Cmake $otelBuild

Step "build otel_ngx_module static library"
Configure-Cmake (Join-Path $PSScriptRoot '..\module') $moduleBuild @(
  '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
  "-DNGINX_SOURCE_DIR=$nginxSrc",
  "-DOTEL_PREFIX=$otelPrefix"
)
Build-Cmake $moduleBuild 'otel_ngx_module'

# ---------------------------------------------------------------- link inputs

Step "collect static libraries"
Copy-Item (Join-Path $moduleBuild 'Release\otel_ngx_module.lib') $winStatic -Force
Copy-Item (Join-Path $otelPrefix 'lib\*.lib') $winStatic -Force
Copy-Item (Join-Path $curlPrefix 'lib\libcurl.lib') $winStatic -Force
Copy-Item (Join-Path $protobufPrefix 'lib\libprotobuf.lib') $winStatic -Force

# ---------------------------------------------------------------- nginx build

Step "build nginx.exe"
$buildCmd = Write-CmdScript 'build-nginx.cmd' @(
  "cd /d `"$nginxSrc`"",
  "nmake"
)
Invoke-Checked 'cmd' @('/c', $buildCmd)

$nginxExe = Join-Path $nginxSrc 'objs\nginx.exe'
if (-not (Test-Path $nginxExe)) { throw "nginx.exe was not produced" }

# Guard against a silently empty addon: without `. auto/module` in module/config
# nginx links cleanly but the directives are missing from the binary.
& findstr /M /C:"opentelemetry_service_name" $nginxExe | Out-Null
if ($LASTEXITCODE -ne 0) { throw "OpenTelemetry module was not linked into nginx.exe" }

# ---------------------------------------------------------------- package

Step "package"
$packageName = "nginx-$NginxVersion-win64-otel"
$packageDir = Join-Path $OutputDir $packageName
if (Test-Path $packageDir) { Remove-Item $packageDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path (Join-Path $packageDir 'conf') | Out-Null
Copy-Item $nginxExe $packageDir
Copy-Item (Join-Path $nginxSrc 'conf\mime.types') (Join-Path $packageDir 'conf') -Force
Copy-Item (Join-Path $nginxSrc 'LICENSE') (Join-Path $packageDir 'LICENSE') -Force

@"
nginx $NginxVersion for Windows x64, with the OpenTelemetry nginx module
statically linked (OTLP/HTTP exporter).

Built with MSVC (static CRT /MT), OpenSSL $OpenSslVersion / PCRE2 $Pcre2Version /
zlib $ZlibVersion, protobuf $ProtobufVersion, curl $CurlVersion and
opentelemetry-cpp $OtelCppVersion.

The module is part of nginx.exe; no load_module directive is needed.
Export headers are read from the standard OTEL_EXPORTER_OTLP_HEADERS variable.
"@ | Set-Content -Path (Join-Path $packageDir 'README-otel.txt') -Encoding ASCII

$zipPath = Join-Path $OutputDir "$packageName.zip"
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
Compress-Archive -Path $packageDir -DestinationPath $zipPath
$hash = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -Path (Join-Path $OutputDir "$packageName.sha256") -Value $hash -Encoding ASCII

Step "done"
Write-Host "  package : $zipPath"
Write-Host "  sha256  : $hash"
