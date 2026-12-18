@echo off
rem Baut fernwartung_service.exe. In der "x64 Native Tools Command Prompt for VS 2022" ausfuehren.
cl /nologo /EHsc /O2 /W4 /DUNICODE /D_UNICODE fernwartung_service.cpp /Fe:fernwartung_service.exe /link wtsapi32.lib userenv.lib advapi32.lib
if errorlevel 1 (
  echo Build fehlgeschlagen.
  exit /b 1
)
echo OK: fernwartung_service.exe
