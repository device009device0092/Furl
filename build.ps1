# Builds both plugins and puts what people get into dist\: the folders furl-totalcmd-<version> (the packer) and furlfind-<version> (the search), and the same
# as ZIP files, which Total Commander installs when somebody opens them there. One file can only bring one plugin. Run from PowerShell 7.
#
#   .\build.ps1              everything; the bridge takes some minutes, because all code of the engine is optimised as one
#   .\build.ps1 -Quick       without that optimisation, for tests: out\quick
#
# Needs Delphi 13 (its command line compilers; -Delphi names the folder), Rust, and the C++ build tools of Visual Studio with a Windows SDK.
param([switch]$Quick, [string]$Delphi)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$version = '1.6.1' # that of the engine; also in pluginst.inf, search\pluginst.inf, plugin\furl.rc and bridge\Cargo.toml
$triple = 'x86_64-pc-windows-msvc'

if (!$Delphi) {
    $found = foreach ($hive in 'HKCU:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node') {
        (Get-ItemProperty "$hive\Embarcadero\BDS\37.0" -ErrorAction SilentlyContinue).RootDir
    }
    $Delphi = "$($found | Select-Object -First 1)".TrimEnd('\')
}
if (!$Delphi -or !(Test-Path "$Delphi\bin\dcc64.exe")) { throw 'Delphi 13 was not found. -Delphi names its folder.' }
$kit = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots').KitsRoot10
$rc = Get-ChildItem "$kit\bin\10.*\x64\rc.exe" | Sort-Object { [version]$_.Directory.Parent.Name } | Select-Object -Last 1
if (!$rc) { throw 'There is no Windows SDK with rc.exe.' }
$include = "$kit\Include\$($rc.Directory.Parent.Name)"

# ---- the plugins
$out = New-Item -ItemType Directory -Force "$root\out"
Push-Location "$root\plugin"
try {
    & $rc /nologo /i "$include\um" /i "$include\shared" /fo furl.res furl.rc
    if ($LASTEXITCODE) { throw 'The resources do not compile.' }
    foreach ($bits in 32, 64) {
        $units = New-Item -ItemType Directory -Force "$out\dcu$bits"
        foreach ($project in 'furl.dpr', 'furlfind.dpr') {
            & "$Delphi\bin\dcc$bits.exe" -B -Q '-$O+' -W+ '-NSSystem;Winapi;System.Win' "-U$Delphi\lib\win$bits\release" "-E$out" "-NU$units" $project | Where-Object { $_ -match 'Error|Fatal|Warning|Hint' }
            if ($LASTEXITCODE) { throw "$project does not compile for $bits bits." }
        }
    }
} finally { Pop-Location }

# ---- the library of 7-Zip for other kinds of archives: the one that Furl comes with, from the sources of the engine
Push-Location "$root\bridge"
$packages = (cargo metadata --format-version 1 --locked --filter-platform $triple | ConvertFrom-Json).packages
Pop-Location
$engine = Split-Path ($packages | Where-Object name -eq 'furl-engine').manifest_path
$sevenZip = "$engine\..\..\third_party\7-Zip"
if (!(Test-Path "$sevenZip\7z.dll")) { throw 'The sources of the engine have no 7z.dll.' }

# ---- Furl.sfx, which self-extracting archives begin with: from the same sources, for all processors with AVX. The engine only takes one of its own version.
$sfx = "$out\extractor\small\FurlApp.exe"
if (!$Quick -or !(Test-Path $sfx)) {
    Push-Location (Resolve-Path "$engine\..\..") # cargo looks for the flags there
    try {
        cargo build --profile small --locked --config .cargo/avx.toml --config "target.$triple.rustflags=['--remap-path-prefix=$HOME=~']" -p furl-app --features extractor --target-dir "$out\extractor"
        if ($LASTEXITCODE) { throw 'Furl.sfx does not compile.' }
    } finally { Pop-Location }
}

# ---- the bridge, one for all processors with AVX
Push-Location "$root\bridge"
try {
    if ($Quick) {
        cargo build --profile quick --locked --config "target.$triple.linker='rust-lld'"
        if ($LASTEXITCODE) { throw 'The bridge does not compile.' }
        $folder = New-Item -ItemType Directory -Force "$out\quick"
        Copy-Item "$out\furl.wcx", "$out\furl.wcx64", "$out\furlfind.wlx", "$out\furlfind.wlx64", 'target\quick\furl-bridge.exe', "$sevenZip\7z.dll" $folder
        Copy-Item $sfx "$folder\Furl.sfx"
        return
    }
    # paths of this PC, with the name of its user, are nobody's business
    cargo build --release --locked --config "target.$triple.rustflags=['--remap-path-prefix=$HOME=~', '--remap-path-prefix=$root=.']"
    if ($LASTEXITCODE) { throw 'The bridge does not compile.' }
} finally { Pop-Location }

# ---- what people get
$own = @{
    "furl-totalcmd-$version" = "$out\furl.wcx", "$out\furl.wcx64", "$root\pluginst.inf", "$root\README.md", "$root\CHANGELOG.md"
    "furlfind-$version"      = "$out\furlfind.wlx", "$out\furlfind.wlx64", "$root\search\pluginst.inf", "$root\search\README.md"
}
foreach ($name in $own.Keys) {
    $folder = "$root\dist\$name"
    foreach ($old in $folder, "$folder.zip") { if (Test-Path $old) { Remove-Item $old -Recurse } }
    New-Item -ItemType Directory $folder | Out-Null
    Copy-Item $own[$name] $folder
    Copy-Item "$root\LICENSE.txt", "$root\THIRD-PARTY-NOTICES.md", "$root\bridge\target\release\furl-bridge.exe", "$sevenZip\7z.dll" $folder
    Copy-Item "$sevenZip\License.txt" "$folder\7-Zip License.txt"
    if ($name -like 'furl-totalcmd*') { Copy-Item $sfx "$folder\Furl.sfx" }
    foreach ($program in Get-ChildItem $folder -Include *.exe, *.sfx, *.wcx*, *.wlx* -Recurse) {
        $text = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($program))
        if ($text -match '(?i)vcruntime\d+\.dll|api-ms-win-crt-') { throw "$($program.Name) needs the C runtime." }
        if ($text.Contains($HOME) -or $text.Contains($root)) { throw "$($program.Name) contains paths of this PC." }
    }
    # Total Commander looks for pluginst.inf at the top of the ZIP file
    Compress-Archive "$folder\*" "$folder.zip" -CompressionLevel Optimal
    Get-ChildItem $folder, "$folder.zip" | ForEach-Object { '{0,12:N0}  {1}' -f $_.Length, $_.Name }
}
