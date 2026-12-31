@echo off
setlocal EnableExtensions DisableDelayedExpansion
title NEXUS Release 21 - Windows check
cd /d "%~dp0" || exit /b 1
set "Client=%USERPROFILE%\NEXUS-Private\Hosted.xcconfig"
echo This checks the extracted project and the original private client file locally.
echo Nothing will be uploaded, copied or sent.
if not exist "%Client%" goto missing
where py.exe >nul 2>nul
if errorlevel 1 goto python
py.exe -3 -E -s -B prepare_cloud.py check --config "%Client%"
if errorlevel 1 goto failed
goto success
:python
python.exe -E -s -B prepare_cloud.py check --config "%Client%"
if errorlevel 1 goto failed
:success
echo.
echo Check passed. This verifies local settings only. Test live sign-in on the Mac.
echo Keep the client configuration private and separate from the source ZIP.
echo NEXUS-Private\Hosted.xcconfig
echo Never send the whole folder, vault, Cloudinary secret or your own password.
pause
exit /b 0
:missing
echo The original client file was not found in its usual location.
echo Use docs\ASUS-HOSTED.md to check the actual path in your private workspace.
pause
exit /b 1
:failed
echo Stop. Check Python 3.10 or later, the full extraction and the original client file.
echo Keep private settings on the ASUS until validation succeeds.
pause
exit /b 1
