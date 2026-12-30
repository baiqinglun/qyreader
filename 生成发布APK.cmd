@echo off
chcp 65001 >nul
setlocal EnableExtensions EnableDelayedExpansion

set "PROJECT_DIR=%~dp0"
if "%PROJECT_DIR:~-1%"=="\" set "PROJECT_DIR=%PROJECT_DIR:~0,-1%"

set "WORK_DIR=%PROJECT_DIR%"
set "SUBST_DRIVE="

for /f "usebackq delims=" %%D in (`powershell -NoProfile -Command "$p='%PROJECT_DIR%'; if ($p -match '[^\x00-\x7F]') { $used = [System.IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0,1) }; $d = @('Q','R','S','T','U','V','W','X','Y','Z') | Where-Object { $used -notcontains $_ } | Select-Object -First 1; if ($d) { Write-Output ($d + ':') } }"`) do (
    set "SUBST_DRIVE=%%D"
)

if defined SUBST_DRIVE (
    echo [提示] 检测到路径包含中文，使用临时盘符 %SUBST_DRIVE% 构建...
    subst %SUBST_DRIVE% "%PROJECT_DIR%" >nul
    if errorlevel 1 (
        echo [错误] 创建临时盘符失败，将直接使用原路径。
        set "SUBST_DRIVE="
    ) else (
        set "WORK_DIR=%SUBST_DRIVE%\"
    )
)

for /f "usebackq delims=" %%V in (`powershell -NoProfile -Command "$m = Select-String -Path '%PROJECT_DIR%\pubspec.yaml' -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1; if ($m) { $m.Matches[0].Groups[1].Value } else { 'unknown' }"`) do set "APP_VER=%%V"
for /f "usebackq delims=" %%T in (`powershell -NoProfile -Command "Get-Date -Format 'yyyyMMdd'"`) do set "TODAY=%%T"

set "OUT_DIR=%PROJECT_DIR%\qyreader"
set "APK_NAME=QYReader-v%APP_VER%-%TODAY%.apk"

pushd "%WORK_DIR%"
echo ========================================
echo   QYReader - 生成发布版本 APK
echo   版本: v%APP_VER%
echo ========================================
echo.
call flutter build apk --release
set "EXIT_CODE=%ERRORLEVEL%"
popd

if "%EXIT_CODE%"=="0" (
    if not exist "%OUT_DIR%" mkdir "%OUT_DIR%"
    copy /Y "%PROJECT_DIR%\build\app\outputs\flutter-apk\app-release.apk" "%OUT_DIR%\%APK_NAME%" >nul
    echo.
    echo [成功] 已生成发布 APK:
    echo   %OUT_DIR%\%APK_NAME%
    powershell -NoProfile -Command "$f = Get-Item '%OUT_DIR%\%APK_NAME%'; Write-Host ('  大小: {0:N2} MB' -f ($f.Length / 1MB))"
) else (
    echo.
    echo [失败] APK 构建失败，错误码：%EXIT_CODE%
)

if defined SUBST_DRIVE (
    subst %SUBST_DRIVE% /D >nul
)

echo.
pause
exit /b %EXIT_CODE%
