@echo off
rem SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
rem SPDX-License-Identifier: MIT

setlocal

rem Command-line compatibility. Explorer users can open Cuppy.exe directly.
if "%~1"=="" goto install
if /i "%~1"=="-Uninstall" goto remove
exit /b 87

:install
start "" /wait "%~dp0Cuppy.exe" --setup
exit /b %errorlevel%

:remove
start "" /wait "%~dp0Cuppy.exe" --uninstall
exit /b %errorlevel%
