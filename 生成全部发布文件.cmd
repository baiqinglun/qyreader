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
set "PREFIX=QYReader-v%APP_VER%-%TODAY%"
set "EXIT_CODE=0"

pushd "%WORK_DIR%"
echo ========================================
echo   QYReader - 生成全部发布文件
echo   版本: v%APP_VER%
echo   内容: 通用 APK + 分架构 APK + Windows x64 压缩包
echo ========================================
echo.

echo [1/3] 正在构建 Android 通用 Release APK...
call flutter build apk --release
if errorlevel 1 (
    set "EXIT_CODE=%ERRORLEVEL%"
    goto :cleanup
)

echo.
echo [2/3] 正在构建 Android 分架构 Release APK...
call flutter build apk --release --split-per-abi
if errorlevel 1 (
    set "EXIT_CODE=%ERRORLEVEL%"
    goto :cleanup
)

echo.
echo [3/3] 正在构建 Windows x64 Release...
call flutter build windows --release
if errorlevel 1 (
    set "EXIT_CODE=%ERRORLEVEL%"
    goto :cleanup
)

if not exist "%OUT_DIR%" mkdir "%OUT_DIR%"

copy /Y "%PROJECT_DIR%\build\app\outputs\flutter-apk\app-release.apk" "%OUT_DIR%\%PREFIX%.apk" >nul
for %%A in (armeabi-v7a arm64-v8a x86_64) do (
    if exist "%PROJECT_DIR%\build\app\outputs\flutter-apk\app-%%A-release.apk" (
        copy /Y "%PROJECT_DIR%\build\app\outputs\flutter-apk\app-%%A-release.apk" "%OUT_DIR%\%PREFIX%-%%A.apk" >nul
    )
)

echo.
echo [打包] 正在压缩 Windows x64 发布包...
set "WIN_SRC=%PROJECT_DIR%\build\windows\x64\runner\Release"
set "WIN_ZIP=%OUT_DIR%\%PREFIX%-windows-x64.zip"
powershell -NoProfile -Command "if (Test-Path '%WIN_ZIP%') { Remove-Item -Force '%WIN_ZIP%' }; Compress-Archive -Path '%WIN_SRC%\*' -DestinationPath '%WIN_ZIP%' -Force"
if errorlevel 1 (
    set "EXIT_CODE=%ERRORLEVEL%"
    goto :cleanup
)

echo.
echo ========================================
echo   [成功] 全部发布文件已归档至 qyreader\
echo ========================================
powershell -NoProfile -Command "Get-ChildItem -Path '%OUT_DIR%' -Filter '%PREFIX%*' | Sort-Object Name | ForEach-Object { Write-Host ('  {0}  ({1:N2} MB)' -f $_.Name, ($_.Length / 1MB)) }"

:cleanup
popd
if defined SUBST_DRIVE (
    subst %SUBST_DRIVE% /D >nul
)

if not "%EXIT_CODE%"=="0" (
    echo.
    echo [失败] 构建过程中出错，错误码：%EXIT_CODE%
)

echo.
pause
exit /b %EXIT_CODE%
