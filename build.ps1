# Builds the plugin and puts what people get into dist\: the folder furl-totalcmd-<version> and the same as a ZIP file, which Total Commander installs
# when somebody opens it there. Run from PowerShell 7.
#
#   .\build.ps1              everything; the bridge takes some ten minutes, because all code of the engine is optimised as one
#   .\build.ps1 -Quick       only for this processor and without that optimisation, for tests: out\quick
#
# Needs Delphi 13 (its command line compilers; -Delphi names the folder), Rust, and the C++ build tools of Visual Studio with a Windows SDK.
param([switch]$Quick, [string]$Delphi)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$version = '1.5.6' # that of the engine; also in pluginst.inf, plugin\furl.rc and bridge\Cargo.toml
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

# ---- the plugin
$out = New-Item -ItemType Directory -Force "$root\out"
Push-Location "$root\plugin"
try {
    & $rc /nologo /i "$include\um" /i "$include\shared" /fo furl.res furl.rc
    if ($LASTEXITCODE) { throw 'The resources do not compile.' }
    foreach ($bits in 32, 64) {
        $units = New-Item -ItemType Directory -Force "$out\dcu$bits"
        & "$Delphi\bin\dcc$bits.exe" -B -Q '-$O+' -W+ '-NSSystem;Winapi;System.Win' "-U$Delphi\lib\win$bits\release" "-E$out" "-NU$units" furl.dpr | Where-Object { $_ -match 'Error|Fatal|Warning|Hint' }
        if ($LASTEXITCODE) { throw "The plugin does not compile for $bits bits." }
    }
} finally { Pop-Location }

# ---- the bridge
$avx = '--config', '.cargo/avx.toml', '--target-dir', 'target\avx'
Push-Location "$root\bridge"
try {
    if ($Quick) {
        $new = [bool]([Runtime.Intrinsics.X86.Avx2]::IsSupported)
        $how = if ($new) { @('--target-dir', 'target\quick') } else { $avx }
        cargo build --profile quick --locked --config "target.$triple.linker='rust-lld'" @how
        if ($LASTEXITCODE) { throw 'The bridge does not compile.' }
        $folder = New-Item -ItemType Directory -Force "$out\quick"
        Copy-Item "$out\furl.wcx", "$out\furl.wcx64" $folder
        Copy-Item ($new ? 'target\quick\quick\furl-bridge.exe' : 'target\avx\quick\furl-bridge.exe') ($new ? "$folder\furl-bridge.exe" : "$folder\furl-bridge-avx.exe")
        return
    }
    # paths of this PC, with the name of its user, are nobody's business
    $hide = '--config', "target.$triple.rustflags=['--remap-path-prefix=$HOME=~', '--remap-path-prefix=$root=.']"
    # with --target what runs while building is made for any processor
    $builds = @(, (@('build', '--release', '--locked', '--target', $triple) + $hide); , (@('build', '--release', '--locked') + $avx + $hide))
    $done = $builds | ForEach-Object -Parallel {
        Set-Location "$using:root\bridge"
        $arguments = $_
        $text = cargo @arguments 2>&1 | ForEach-Object { "$_" }
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = $text }
    }
    foreach ($bad in $done | Where-Object Code) { $bad.Text | Select-Object -Last 40; throw 'The bridge does not compile.' }
} finally { Pop-Location }

# ---- what people get
$name = "furl-totalcmd-$version"
$folder = "$root\dist\$name"
foreach ($old in $folder, "$folder.zip") { if (Test-Path $old) { Remove-Item $old -Recurse } }
New-Item -ItemType Directory $folder | Out-Null
Copy-Item "$out\furl.wcx", "$out\furl.wcx64", "$root\pluginst.inf", "$root\README.md", "$root\CHANGELOG.md", "$root\LICENSE.txt", "$root\THIRD-PARTY-NOTICES.md" $folder
Copy-Item "$root\bridge\target\$triple\release\furl-bridge.exe" $folder
Copy-Item "$root\bridge\target\avx\release\furl-bridge.exe" "$folder\furl-bridge-avx.exe"
foreach ($program in Get-ChildItem $folder -Include *.exe, *.wcx* -Recurse) {
    $text = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($program))
    if ($text -match '(?i)vcruntime\d+\.dll|api-ms-win-crt-') { throw "$($program.Name) needs the C runtime." }
    if ($text.Contains($HOME) -or $text.Contains($root)) { throw "$($program.Name) contains paths of this PC." }
}
# Total Commander looks for pluginst.inf at the top of the ZIP file
Compress-Archive "$folder\*" "$folder.zip" -CompressionLevel Optimal
Get-ChildItem $folder, "$folder.zip" | ForEach-Object { '{0,12:N0}  {1}' -f $_.Length, $_.Name }
