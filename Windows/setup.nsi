Unicode true
Name "Flick Beta 2"
OutFile "../dist/Flick-Setup-x64.exe"
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\Flick"
SetCompressor zlib
!include "x64.nsh"
!include "MUI2.nsh"
!define MUI_FINISHPAGE_RUN "$INSTDIR\Flick.exe"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_OK "Flick needs 64-bit Windows."
    Abort
  ${EndIf}
FunctionEnd
!define APPKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\FlickDesktop"
Section
  SetOutPath "$INSTDIR"
  File /r "../dist/Flick-Windows/*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Flick.lnk" "$INSTDIR\Flick.exe"
  WriteRegStr HKCU "${APPKEY}" "DisplayName" "Flick"
  WriteRegStr HKCU "${APPKEY}" "DisplayVersion" "Beta 2"
  WriteRegStr HKCU "${APPKEY}" "DisplayIcon" "$INSTDIR\Flick.exe"
  WriteRegStr HKCU "${APPKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${APPKEY}" "NoModify" 1
  WriteRegDWORD HKCU "${APPKEY}" "NoRepair" 1
SectionEnd
Section "Uninstall"
  Delete "$SMPROGRAMS\Flick.lnk"
  DeleteRegKey HKCU "${APPKEY}"
  Delete "$INSTDIR\Flick.exe"
  Delete "$INSTDIR\Start here.txt"
  Delete "$INSTDIR\Freefall-LICENSE.txt"
  Delete "$INSTDIR\Freefall-NOTICE.txt"
  Delete "$INSTDIR\Flick-LICENSE.txt"
  RMDir /r "$INSTDIR\runtime"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
