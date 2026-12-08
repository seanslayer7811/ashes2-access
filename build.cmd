@echo off
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "%~dp0"
if not exist build mkdir build
cl /nologo /std:c++17 /EHsc /O2 /MT /W3 /LD src\a2access.cpp /Fobuild\a2access.obj /Febuild\XInput9_1_0.dll /link /DEF:src\xinput9_1_0.def user32.lib ole32.lib /IMPLIB:build\XInput9_1_0.lib >build\compile.log 2>&1
if errorlevel 1 (type build\compile.log & exit /b 1)
echo Built build\XInput9_1_0.dll
