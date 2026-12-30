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
echo   QYReader - 运行 Windows 程序
echo ========================================
echo.
echo [运行] 正在启动 Windows 桌面版...
echo.
call flutter run -d windows
set "EXIT_CODE=%ERRORLEVEL%"
popd

if defined SUBST_DRIVE (
    subst %SUBST_DRIVE% /D >nul
)

echo.
if not "%EXIT_CODE%"=="0" (
    echo [失败] 程序运行退出，错误码：%EXIT_CODE%
) else (
    echo [完成] 程序已退出。
)
pause
exit /b %EXIT_CODE%
