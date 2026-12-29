# Builds archive.dll, the library for archives of other kinds, for Windows whose own one is too old: libarchive with zlib, bzip2, liblzma, zstd and lz4 in a single
# file, for any x86-64 processor, without a C runtime to install. The sources come from the projects themselves, and their checksums stand here.
#
# Needs the C++ build tools of Visual Studio with CMake. Everything happens in target\libarchive. The same compiler makes the same file. Run from PowerShell 7.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$work = New-Item -ItemType Directory -Force "$here\..\..\target\libarchive"
$sources = @(
    @{ Name = 'zlib-1.4'; Url = 'https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz'; Hash = '02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584' }
    @{ Name = 'bzip2-1.0.8'; Url = 'https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz'; Hash = 'ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269' }
    @{ Name = 'xz-5.8.5'; Url = 'https://github.com/tukaani-project/xz/releases/download/v5.8.5/xz-5.8.5.tar.gz'; Hash = '7393bd41ebac79c9817547f27b599a55db5574978f5902453f5a9e6665fec789' }
    @{ Name = 'zstd-1.6.0'; Url = 'https://github.com/meta/zstd/releases/download/v1.6.0/zstd-1.6.0.tar.gz'; Hash = '2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8' }
    @{ Name = 'lz4-1.12.0'; Url = 'https://github.com/lz4/lz4/releases/download/v1.12.0/lz4-1.12.0.tar.gz'; Hash = '90da509d3f0e5d4c6457ab1046a32c986a8e0785ab899086df1cffbcc2220954' }
    @{ Name = 'libarchive-3.8.12'; Url = 'https://github.com/libarchive/libarchive/releases/download/v3.8.12/libarchive-3.8.12.tar.gz'; Hash = '6f7a14d9988277aa115ef9b6c83a4aaae8e0ff0aa5861ed1e743dbd81f4d7454' }
)
foreach ($s in $sources) {
    $file = "$work\$($s.Name).tar.gz"
    if (!(Test-Path $file)) { Invoke-WebRequest $s.Url -OutFile $file }
    if ((Get-FileHash $file).Hash -ne $s.Hash) { throw "$($s.Name) is not what it should be." }
    if (!(Test-Path "$work\$($s.Name)")) { & "$env:SystemRoot\System32\tar.exe" -xf $file -C $work; if ($LASTEXITCODE) { throw "$($s.Name) cannot be unpacked." } }
}

$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'There are no C++ build tools of Visual Studio.' }
# the environment of its command prompt
cmd /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul && set" | ForEach-Object { if ($_ -match '^([^=]+)=(.*)$') { Set-Item "env:$($matches[1])" $matches[2] } }
$cmake = "$vs\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
$ninja = "$vs\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
$work = "$work" -replace '\\', '/' # as CMake wants it
$out = "$work/installed"
$usual = '-G', 'Ninja', "-DCMAKE_MAKE_PROGRAM=$ninja", '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded', '-DCMAKE_POLICY_DEFAULT_CMP0091=NEW',
    '-DCMAKE_POLICY_VERSION_MINIMUM=3.15', "-DCMAKE_INSTALL_PREFIX=$out", "-DCMAKE_PREFIX_PATH=$out", '-Wno-dev'
function Build([string]$name, [string]$from, [string[]]$more) {
    & $cmake -S $from -B "$work\build-$name" @usual @more | Out-File "$work\$name.log"
    if (!$LASTEXITCODE) { & $cmake --build "$work\build-$name" --target install | Out-File "$work\$name.log" -Append }
    if ($LASTEXITCODE) { Get-Content "$work\$name.log" -Tail 30; throw "$name does not compile." }
}
Build zlib "$work\zlib-1.4" '-DZLIB_BUILD_SHARED=OFF', '-DZLIB_BUILD_TESTING=OFF'
# bzip2 has no script for CMake
Set-Content "$work\bzip2-1.0.8\CMakeLists.txt" @'
cmake_minimum_required(VERSION 3.15)
project(bzip2 C)
add_library(bz2 STATIC blocksort.c huffman.c crctable.c randtable.c compress.c decompress.c bzlib.c)
install(TARGETS bz2 ARCHIVE DESTINATION lib)
install(FILES bzlib.h DESTINATION include)
'@
Build bzip2 "$work\bzip2-1.0.8" @()
Build xz "$work\xz-5.8.5" '-DBUILD_SHARED_LIBS=OFF', '-DBUILD_TESTING=OFF', '-DXZ_TOOL_XZ=OFF', '-DXZ_TOOL_XZDEC=OFF', '-DXZ_TOOL_LZMADEC=OFF', '-DXZ_TOOL_LZMAINFO=OFF', '-DXZ_NLS=OFF', '-DXZ_DOC=OFF'
Build zstd "$work\zstd-1.6.0\build\cmake" '-DZSTD_BUILD_SHARED=OFF', '-DZSTD_BUILD_PROGRAMS=OFF', '-DZSTD_BUILD_TESTS=OFF', '-DZSTD_USE_STATIC_RUNTIME=ON', '-DZSTD_LEGACY_SUPPORT=OFF'
Build lz4 "$work\lz4-1.12.0\build\cmake" '-DBUILD_SHARED_LIBS=OFF', '-DBUILD_STATIC_LIBS=ON', '-DLZ4_BUILD_CLI=OFF'
$lib = Get-ChildItem "$out\lib\*.lib" | ForEach-Object Name
$find = {
    param($pattern)
    $found = @($lib | Where-Object { $_ -match $pattern })
    if ($found.Count -ne 1) { throw "Which one is $pattern among $($lib -join ', ')?" }
    "$out/lib/$found"
}
Build libarchive "$work\libarchive-3.8.12" '-DBUILD_SHARED_LIBS=ON', '-DENABLE_TEST=OFF', '-DENABLE_TAR=OFF', '-DENABLE_CPIO=OFF', '-DENABLE_CAT=OFF', '-DENABLE_UNZIP=OFF', '-DENABLE_OPENSSL=OFF',
    '-DENABLE_LIBXML2=OFF', '-DENABLE_EXPAT=OFF', '-DENABLE_ICONV=OFF', '-DENABLE_LIBB2=OFF', '-DENABLE_CNG=ON', '-DENABLE_WERROR=OFF', '-DCMAKE_C_FLAGS=/DLZMA_API_STATIC /DWIN32 /D_WINDOWS /GS /guard:cf /Brepro',
    '-DCMAKE_SHARED_LINKER_FLAGS=/Brepro /guard:cf /DYNAMICBASE /HIGHENTROPYVA /NXCOMPAT', "-DZLIB_INCLUDE_DIR=$out\include", "-DZLIB_LIBRARY=$(& $find '^libzs')", "-DBZIP2_INCLUDE_DIR=$out\include", "-DBZIP2_LIBRARIES=$(& $find 'bz2')",
    "-DLIBLZMA_INCLUDE_DIR=$out\include", "-DLIBLZMA_LIBRARY=$(& $find 'lzma')", "-DZSTD_INCLUDE_DIR=$out\include", "-DZSTD_LIBRARY=$(& $find 'zstd')", "-DLZ4_INCLUDE_DIR=$out\include", "-DLZ4_LIBRARY=$(& $find 'lz4')"
Copy-Item "$out\bin\archive.dll" "$here\archive.dll" -Force
'{0:N0} bytes, SHA-256 {1}' -f (Get-Item "$here\archive.dll").Length, (Get-FileHash "$here\archive.dll").Hash
