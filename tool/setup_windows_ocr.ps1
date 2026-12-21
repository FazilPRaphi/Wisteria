# Build prerequisite only. No network requests are made by the OCR runtime.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$deps = Join-Path $root '.windows-deps'
$build = Join-Path $deps 'opencv\build'
$version = '4.12.0'
$archive = Join-Path $deps "opencv-$version-windows.exe"
$checksum = 'b753b14d880b9bc8d89d6acd3b665c040baec0211078435432fcae117db707af'

function Test-WisteriaOpenCV {
    foreach ($name in @('OpenCVConfig.cmake', 'include\opencv2\opencv.hpp',
            'x64\vc16\lib\OpenCVConfig.cmake', 'x64\vc16\lib\opencv_world4120.lib',
            'x64\vc16\lib\opencv_world4120d.lib', 'x64\vc16\bin\opencv_world4120.dll',
            'x64\vc16\bin\opencv_world4120d.dll')) {
        if (-not (Test-Path -LiteralPath (Join-Path $build $name))) { return $false }
    }
    return $true
}

if (-not (Test-WisteriaOpenCV)) {
    New-Item -ItemType Directory -Path $deps -Force | Out-Null
    if (-not (Test-Path -LiteralPath $archive)) {
        Invoke-WebRequest -Uri "https://github.com/opencv/opencv/releases/download/$version/opencv-$version-windows.exe" -OutFile $archive
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $checksum) {
        throw "OpenCV checksum mismatch. Replace the incomplete archive at $archive."
    }
    $process = Start-Process -FilePath $archive -ArgumentList '-y',('-o"' + $deps + '"') -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0 -or -not (Test-WisteriaOpenCV)) {
        throw "OpenCV extraction failed. Check available disk space and $build."
    }
}
Write-Output "OpenCV $version is ready for Wisteria Windows builds."
