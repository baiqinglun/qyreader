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
    echo [提示] 检测到路径包含中文，使用临时盘符 %SUBST_DRIVE% 运行...
    subst %SUBST_DRIVE% "%PROJECT_DIR%" >nul
    if errorlevel 1 (
        echo [错误] 创建临时盘符失败，将直接使用原路径。
        set "SUBST_DRIVE="
    ) else (
        set "WORK_DIR=%SUBST_DRIVE%\"
    )
)

pushd "%WORK_DIR%"
echo ========================================
echo   QYReader - 运行虚拟机（Android 模拟器）
echo ========================================
echo.

set "DEVICE_ID="
for /f "usebackq delims=" %%I in (`powershell -NoProfile -Command "$out = flutter devices --machine 2>$null | Out-String; if ($out) { try { $devs = $out | ConvertFrom-Json; $emu = $devs | Where-Object { $_.emulator -eq $true -or $_.id -like 'emulator-*' } | Select-Object -First 1; if ($emu) { Write-Output $emu.id } else { $and = $devs | Where-Object { $_.targetPlatform -like 'android*' } | Select-Object -First 1; if ($and) { Write-Output $and.id } } } catch {} }"`) do (
    set "DEVICE_ID=%%I"
)

if defined DEVICE_ID (
    echo [提示] 检测到已运行的 Android 设备/模拟器: %DEVICE_ID%
    echo [运行] 正在启动 QYReader...
    echo.
    call flutter run -d "%DEVICE_ID%"
    set "EXIT_CODE=%ERRORLEVEL%"
    goto :cleanup
)

echo [检测] 当前没有运行中的模拟器，正在查找可用模拟器...
set "EMU_ID="
for /f "usebackq delims=" %%E in (`powershell -NoProfile -Command "$lines = flutter emulators 2>$null; foreach ($l in $lines) { if ($l -match '^\s*([A-Za-z0-9._-]+)\s+[•·]\s+') { Write-Output $matches[1]; break } }"`) do (
    set "EMU_ID=%%E"
)

if not defined EMU_ID (
    echo.
    echo [提示] 当前电脑尚未创建任何 Android 模拟器。
    echo   请先在 Android Studio 的 Device Manager 中创建一台模拟器，
    echo   或运行命令：flutter emulators --create
    echo.
    set "EXIT_CODE=1"
    goto :cleanup
)

echo [启动] 正在启动模拟器: %EMU_ID% ...
call flutter emulators --launch "%EMU_ID%"
if errorlevel 1 (
    echo [错误] 启动模拟器失败。
    set "EXIT_CODE=%ERRORLEVEL%"
    goto :cleanup
)

echo [等待] 正在等待模拟器开机就绪（最多 90 秒）...
set "WAIT_COUNT=0"
:wait_loop
set "DEVICE_ID="
for /f "usebackq delims=" %%I in (`powershell -NoProfile -Command "$out = flutter devices --machine 2>$null | Out-String; if ($out) { try { $devs = $out | ConvertFrom-Json; $emu = $devs | Where-Object { $_.emulator -eq $true -or $_.id -like 'emulator-*' } | Select-Object -First 1; if ($emu) { Write-Output $emu.id } } catch {} }"`) do (
    set "DEVICE_ID=%%I"
)
if defined DEVICE_ID goto :found_device
set /a WAIT_COUNT+=1
if %WAIT_COUNT% geq 30 (
    echo [超时] 等待模拟器就绪超时，请确认模拟器已开机后再双击重试。
    set "EXIT_CODE=1"
    goto :cleanup
)
timeout /t 3 /nobreak >nul
goto :wait_loop

:found_device
echo [就绪] 模拟器已上线: %DEVICE_ID%
echo [运行] 正在安装并启动 QYReader...
echo.
call flutter run -d "%DEVICE_ID%"
set "EXIT_CODE=%ERRORLEVEL%"

:cleanup
popd
if defined SUBST_DRIVE (
    subst %SUBST_DRIVE% /D >nul
)

echo.
if not "%EXIT_CODE%"=="0" (
    echo [失败] 虚拟机运行退出，错误码：%EXIT_CODE%
) else (
    echo [完成] 程序已退出。
)
pause
exit /b %EXIT_CODE%
