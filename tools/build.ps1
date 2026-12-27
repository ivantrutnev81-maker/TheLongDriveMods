$ErrorActionPreference = 'Stop'
Push-Location (Split-Path $PSScriptRoot)
try {
    & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /optimize+ /codepage:65001 /warn:4 /warnaserror+ /r:System.Drawing.dll /r:System.Windows.Forms.dll /resource:addons\tld_library\boot.gd,boot.gd /out:dist\TLD_Library_Setup.exe tools\Setup.cs
    if ($LASTEXITCODE -ne 0) { throw "Installer build failed" }
    (Get-FileHash dist\TLD_Library_Setup.exe).Hash + '  TLD_Library_Setup.exe' | Set-Content -Encoding ascii dist\SHA256SUMS.txt
} finally { Pop-Location }
