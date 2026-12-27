@echo off
setlocal
pushd "%~dp0" || exit /b 1
rem Reuse the SDK from the native browser build. Run in an x64 VS tools prompt.
if not defined ANGL_WEBVIEW2_SDK set "ANGL_WEBVIEW2_SDK=..\..\Windows\build\sdk-1.0.4370.26"
set "native=%ANGL_WEBVIEW2_SDK%\build\native"
if not exist "%native%\include\WebView2.h" (
    echo Run Windows\build.ps1 first or set ANGL_WEBVIEW2_SDK to the extracted SDK.
    goto failed
)
set DOTNET_GENERATE_ASPNET_CERTIFICATE=0
set DOTNET_CLI_TELEMETRY_OPTOUT=1
set DOTNET_ADD_GLOBAL_TOOLS_TO_PATH=0
set "DOTNET_CLI_HOME=%CD%\obj\dotnet"
dotnet build Compare.csproj -c Release --nologo || goto failed

set flags=/nologo /EHsc /std:c++20 /MT /O2 /GL /DNOMINMAX /DUNICODE /D_UNICODE /DWIN32_LEAN_AND_MEAN
set libs=user32.lib ole32.lib oleaut32.lib shell32.lib shlwapi.lib advapi32.lib version.lib
cl %flags% /I "%native%\include" /Fo:obj\bare.obj /Fe:bin\bare.exe bare.cpp /link /LTCG /Brepro /SUBSYSTEM:WINDOWS %libs% "%native%\x64\WebView2LoaderStatic.lib" || goto failed
cl %flags% /DNAMED_PROFILE /I "%native%\include" /Fo:obj\named.obj /Fe:bin\named.exe bare.cpp /link /LTCG /Brepro /SUBSYSTEM:WINDOWS %libs% "%native%\x64\WebView2LoaderStatic.lib" || goto failed
popd
exit /b 0

:failed
popd
exit /b 1
