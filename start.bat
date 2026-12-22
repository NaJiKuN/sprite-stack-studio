@echo off
setlocal enabledelayedexpansion

cd /d "%~dp0"

set "HOST=%VOXELSTACK_HOST%"
if "%HOST%"=="" set "HOST=127.0.0.1"
set "PORT=%VOXELSTACK_PORT%"
if "%PORT%"=="" set "PORT=8765"
set "URL=http://%HOST%:%PORT%"

echo ==================================================
echo   VoxelStack Studio Pro - Portable Local Server
echo ==================================================

set "PYTHON_BIN="

if exist ".venv\Scripts\python.exe" (
    set "PYTHON_BIN=.venv\Scripts\python.exe"
    goto :check_deps
)

where python >nul 2>&1
if %ERRORLEVEL%==0 (
    python -c "import numpy, PIL, fastapi, uvicorn, multipart, aiofiles" >nul 2>&1
    if !ERRORLEVEL!==0 (
        set "PYTHON_BIN=python"
        goto :launch
    )
    echo [setup] Creating virtual environment in .venv...
    python -m venv .venv >nul 2>&1
    if exist ".venv\Scripts\python.exe" (
        set "PYTHON_BIN=.venv\Scripts\python.exe"
    ) else (
        set "PYTHON_BIN=python"
    )
    goto :check_deps
)

where py >nul 2>&1
if %ERRORLEVEL%==0 (
    py -3 -c "import numpy, PIL, fastapi, uvicorn, multipart, aiofiles" >nul 2>&1
    if !ERRORLEVEL!==0 (
        set "PYTHON_BIN=py -3"
        goto :launch
    )
    echo [setup] Creating virtual environment in .venv...
    py -3 -m venv .venv >nul 2>&1
    if exist ".venv\Scripts\python.exe" (
        set "PYTHON_BIN=.venv\Scripts\python.exe"
    ) else (
        set "PYTHON_BIN=py -3"
    )
    goto :check_deps
)

echo [error] Python 3.10+ is required. Install Python from https://www.python.org/downloads/
pause
exit /b 1

:check_deps
echo [info] Using Python: %PYTHON_BIN%
%PYTHON_BIN% -c "import numpy, PIL, fastapi, uvicorn, multipart, aiofiles" >nul 2>&1
if not %ERRORLEVEL%==0 (
    echo [setup] Installing requirements from requirements.txt...
    %PYTHON_BIN% -m pip install -r requirements.txt
    if not !ERRORLEVEL!==0 (
        echo [error] Failed to install Python dependencies.
        pause
        exit /b 1
    )
)

:launch
echo [start] Launching VoxelStack Studio Pro at %URL%
echo [info]  Press Ctrl+C to stop.

if not "%NO_BROWSER%"=="1" (
    start "" /b cmd /c "timeout /t 2 /nobreak >nul && start """" ""%URL%"""
)

%PYTHON_BIN% -m uvicorn server:app --host %HOST% --port %PORT%
endlocal
