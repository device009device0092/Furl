# Builds Furl for processors with AVX and no AVX2 (Intel's Sandy Bridge and Ivy Bridge, AMD's Bulldozer) and puts it into dist\Furl-<version>-avx. The programs
# have their usual names and run on newer processors as well, only slower than those of build.ps1. Archives are the same whatever has made them. What differs
# stands in crates\furl-engine\src\base\simd\halves.rs. Run from PowerShell 7.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if ((Get-Content "$root\Cargo.toml" -Raw) -notmatch '(?m)^version = "(\d+\.\d+\.\d+)"') { throw 'No version in Cargo.toml.' }
$version = $matches[1]
$hide = "target.x86_64-pc-windows-msvc.rustflags=['--remap-path-prefix=$HOME=~', '--remap-path-prefix=$root=.']"
$flags = '--locked', '--config', '.cargo/avx.toml', '--config', $hide
$builds = @(
    , (@('build', '--release', '--target-dir', 'target\avx', '-p', 'furl-app', '-p', 'furl-cli') + $flags)
    , (@('build', '--profile', 'small', '--target-dir', 'target\avx-extractor', '-p', 'furl-app', '--features', 'extractor') + $flags)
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
Copy-Item "$root\target\avx\release\furl.exe", "$root\target\avx\release\FurlApp.exe", "$root\third_party\7-Zip\7z.dll" $folder
Copy-Item "$root\target\avx-extractor\small\FurlApp.exe" "$folder\Furl.sfx"
Copy-Item "$root\third_party\7-Zip\License.txt" "$folder\7-Zip License.txt"
Copy-Item "$root\LICENSE" "$folder\License.txt"
Copy-Item "$root\THIRD-PARTY-NOTICES.md" "$folder\Third-party notices.txt"

# Whether they work here, all the way: what is packed comes out again, also by itself.
$try = Join-Path ([IO.Path]::GetTempPath()) "furl-avx-$PID"
New-Item -ItemType Directory $try | Out-Null
try {
    foreach ($name in 'a.furl', 'b.furl.exe') {
        & "$folder\furl.exe" a "$try\$name" "$root\docs" -q
        if ($LASTEXITCODE) { throw 'furl.exe does not pack.' }
    }
    & "$folder\furl.exe" x "$try\a.furl" -o "$try\a" -q
    if ($LASTEXITCODE) { throw 'furl.exe does not unpack.' }
    $p = Start-Process "$try\b.furl.exe" -ArgumentList '-s', '-o', "`"$try\b`"" -PassThru
    if (!$p.WaitForExit(60000)) { $p.Kill(); throw 'A self-extracting archive does not come to an end.' }
    foreach ($f in Get-ChildItem "$root\docs" -File -Recurse) {
        foreach ($out in 'a', 'b') {
            $other = "$try\$out\docs" + $f.FullName.Substring("$root\docs".Length)
            if ((Get-FileHash $f.FullName).Hash -ne (Get-FileHash $other).Hash) { throw "$($f.Name) has come out wrong." }
        }
    }
} finally { Remove-Item $try -Recurse -Force }
Get-ChildItem $folder | ForEach-Object { '{0,12:N0}  {1}' -f $_.Length, $_.Name }
