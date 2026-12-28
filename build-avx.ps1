# Builds Furl for processors with and without AVX2, on either kind of PC, and puts it into dist\Furl-<version>-avx:
#
#   furl.exe, FurlApp.exe           for processors with AVX2 and BMI2, as build.ps1 makes them. On an older one they start those below
#   furl-avx.exe, FurlApp-avx.exe   for processors with AVX and no AVX2: Intel's Sandy Bridge and Ivy Bridge, AMD's Bulldozer
#   Furl.sfx                        for both, because nobody knows on which one a self-extracting archive is going to be opened
#
# Run from PowerShell 7. Archives are the same whatever has made them. What differs stands in crates\furl-engine\src\base\x86\halves.rs.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if ((Get-Content "$root\Cargo.toml" -Raw) -notmatch '(?m)^version = "(\d+\.\d+\.\d+)"') { throw 'No version in Cargo.toml.' }
$version = $matches[1]
$triple = 'x86_64-pc-windows-msvc'
$hide = "target.$triple.rustflags=['--remap-path-prefix=$HOME=~', '--remap-path-prefix=$root=.']"
# With --target what runs while building (build scripts, macros) is made without the flags of .cargo\config.toml, or an older processor could not run it.
$builds = @(
    , @('build', '--release', '--locked', '--target', $triple, '--config', $hide, '-p', 'furl-app', '-p', 'furl-cli')
    , @('build', '--release', '--locked', '--config', '.cargo/avx.toml', '--config', $hide, '--target-dir', 'target\avx', '-p', 'furl-app', '-p', 'furl-cli')
    , @('build', '--profile', 'small', '--locked', '--config', '.cargo/avx.toml', '--config', $hide, '--target-dir', 'target\avx-extractor', '-p', 'furl-app', '--features', 'extractor')
)
$logs = $builds | ForEach-Object -Parallel {
    Set-Location $using:root
    $arguments = $_
    $text = cargo @arguments 2>&1 | ForEach-Object { "$_" }
    [pscustomobject]@{ Code = $LASTEXITCODE; Text = $text }
}
foreach ($bad in $logs | Where-Object Code -ne 0) { $bad.Text | Select-Object -Last 40; throw 'The programs do not compile.' }

$folder = "$root\dist\Furl-$version-avx"
if (Test-Path $folder) { Remove-Item $folder -Recurse }
New-Item -ItemType Directory $folder | Out-Null
foreach ($name in 'furl', 'FurlApp') {
    Copy-Item "$root\target\$triple\release\$name.exe" $folder
    Copy-Item "$root\target\avx\release\$name.exe" "$folder\$name-avx.exe"
}
Copy-Item "$root\target\avx-extractor\small\FurlApp.exe" "$folder\Furl.sfx"
Copy-Item "$root\third_party\7-Zip\7z.dll" $folder
Copy-Item "$root\third_party\7-Zip\License.txt" "$folder\7-Zip License.txt"
Copy-Item "$root\LICENSE" "$folder\License.txt"
Copy-Item "$root\THIRD-PARTY-NOTICES.md" "$folder\Third-party notices.txt"

# Whether they work here, all the way: furl.exe finds the right one, and what it packs comes out again.
$try = Join-Path ([IO.Path]::GetTempPath()) "furl-avx-$PID"
New-Item -ItemType Directory $try | Out-Null
try {
    & "$folder\furl.exe" a "$try\a.furl" "$root\docs" -q
    if ($LASTEXITCODE) { throw 'furl.exe does not pack.' }
    & "$folder\furl.exe" x "$try\a.furl" -o "$try\out" -q
    if ($LASTEXITCODE) { throw 'furl.exe does not unpack.' }
    foreach ($f in Get-ChildItem "$root\docs" -File -Recurse) {
        $other = "$try\out\docs" + $f.FullName.Substring("$root\docs".Length)
        if ((Get-FileHash $f.FullName).Hash -ne (Get-FileHash $other).Hash) { throw "$($f.Name) has come out wrong." }
    }
} finally { Remove-Item $try -Recurse -Force }
Get-ChildItem $folder | ForEach-Object { '{0,12:N0}  {1}' -f $_.Length, $_.Name }
