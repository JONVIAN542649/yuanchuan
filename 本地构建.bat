@echo off
title YuanChuan local build
cd /d "%~dp0"
set "PUB_HOSTED_URL=https://mirrors.tuna.tsinghua.edu.cn/dart-pub"
set "FLUTTER=C:\Users\17846\Doubao\.toolchains\flutter-release\flutter\bin\flutter.bat"
set "TARGET=D:\yuanchuan\yuanchuan"
if not exist "%FLUTTER%" (
  echo Flutter not found: %FLUTTER%
  goto :fail
)

if exist "build\windows\x64\CMakeCache.txt" (
  findstr /c:"D:/yuanchuan/yuanchuan-cangku" "build\windows\x64\CMakeCache.txt" >nul || rmdir /s /q "build\windows"
)

echo [1/4] closing YuanChuan...
taskkill /im YuanChuan.exe /f >nul 2>&1

echo [2/4] building...
call "%FLUTTER%" pub get
if errorlevel 1 goto :fail
call "%FLUTTER%" build windows --release
if errorlevel 1 goto :fail

echo [3/4] installing to %TARGET% ...
robocopy "build\windows\x64\runner\Release" "%TARGET%" /E /IS /IT /NFL /NDL /NJH /NP
if %ERRORLEVEL% GEQ 8 goto :fail

echo [4/4] refreshing Windows icon cache (taskbar icon)...
ie4uinit.exe -show >nul 2>&1

start "" "%TARGET%\YuanChuan.exe"
echo.
echo Done. New YuanChuan started.
echo If the taskbar still shows the old icon: unpin it, then pin again.
pause
exit /b 0

:fail
echo.
echo BUILD FAILED - screenshot the red text and send it to me.
pause
exit /b 1
