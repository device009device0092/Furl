# The programs that call the plugins in the tests, for both widths: out\host32.exe and out\host64.exe, out\viewhost32.exe and out\viewhost64.exe
param([string]$Delphi = "$((Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Embarcadero\BDS\37.0').RootDir)".TrimEnd('\'))
$out = "$PSScriptRoot\..\out"
Push-Location $PSScriptRoot
try {
    foreach ($bits in 32, 64) {
        $units = New-Item -ItemType Directory -Force "$out\host$bits"
        foreach ($name in 'host', 'viewhost') {
            & "$Delphi\bin\dcc$bits.exe" -B -Q '-NSSystem;Winapi;System.Win' "-U$Delphi\lib\win$bits\release" "-E$units" "-NU$units" "$name.dpr" | Where-Object { $_ -match 'Error|Fatal|Warning' }
            Copy-Item "$units\$name.exe" "$out\$name$bits.exe" -Force
        }
        # windows look as in Total Commander only with this
        Copy-Item viewhost.manifest "$out\viewhost$bits.exe.manifest" -Force
    }
} finally { Pop-Location }
