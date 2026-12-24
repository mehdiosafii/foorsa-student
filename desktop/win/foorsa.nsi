; Foorsa desktop app - installer and uninstaller
; Per-user install (no administrator rights). Build with NSIS 3.0.4.1, after package-win.mjs:
;   makensis -DVERSION=1.5.0 -DSRC=<app folder> -DASSETS=<this folder> -DOUTFILE=<setup.exe> foorsa.nsi

Unicode true
ManifestDPIAware true
SetCompressor /SOLID lzma
SetCompressorDictSize 64
RequestExecutionLevel user

!ifndef VERSION | SRC | ASSETS | OUTFILE
  !error "VERSION, SRC, ASSETS and OUTFILE must be defined"
!endif

!define AUMID "ma.foorsa.home.desktop"
!define TOAST_CLSID "{1B599D04-3923-484C-9B4D-26311EC10C93}"
!define UNINST_EXE "Uninstall Foorsa.exe"
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${AUMID}"
!define DATA_DIR "$APPDATA\foorsa-desktop"

Name "Foorsa"
Caption "Foorsa Setup"
UninstallCaption "Uninstall Foorsa"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\Programs\Foorsa"
InstallDirRegKey HKCU "${UNINST_KEY}" "InstallLocation"
BrandingText "Foorsa ${VERSION}"
ShowInstDetails nevershow
ShowUninstDetails nevershow

!include MUI2.nsh
!include LogicLib.nsh
!include FileFunc.nsh
!include WinVer.nsh
!include x64.nsh
!include StrFunc.nsh
${UnStrStr}

Var IsUpgrade
Var KeepData
Var UsedHello
Var RemovalNote

; ---------- look ----------
!define MUI_ICON "${ASSETS}\foorsa.ico"
!define MUI_UNICON "${ASSETS}\foorsa.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "${ASSETS}\wizard.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "${ASSETS}\wizard.bmp"
!define MUI_HEADERIMAGE
!define MUI_HEADERIMAGE_RIGHT
!define MUI_HEADERIMAGE_BITMAP "${ASSETS}\header.bmp"
!define MUI_HEADERIMAGE_UNBITMAP "${ASSETS}\header.bmp"
!define MUI_ABORTWARNING
!define MUI_UNABORTWARNING

; ---------- installer pages ----------
!define MUI_WELCOMEPAGE_TITLE "Install Foorsa"
!define MUI_WELCOMEPAGE_TEXT "This installs the Foorsa desktop app for your Windows account. No administrator rights are needed.$\r$\n$\r$\nIf Foorsa is open, setup will close it first."
!define MUI_PAGE_CUSTOMFUNCTION_SHOW WelcomeShow
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_TITLE "Foorsa is installed"
!define MUI_FINISHPAGE_TEXT "Open Foorsa from the Start menu or the desktop shortcut.$\r$\n$\r$\nTo remove it later, go to Settings > Apps > Installed apps."
!define MUI_FINISHPAGE_RUN "$INSTDIR\Foorsa.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Open Foorsa now"
!insertmacro MUI_PAGE_FINISH

; ---------- uninstaller pages ----------
!define MUI_WELCOMEPAGE_TITLE "Uninstall Foorsa"
!define MUI_WELCOMEPAGE_TEXT "This removes Foorsa from this computer, with its shortcuts and its start-with-Windows setting.$\r$\n$\r$\nYou can choose whether to keep your Foorsa sign-in and settings."
!define MUI_PAGE_CUSTOMFUNCTION_SHOW un.WelcomeShow
!insertmacro MUI_UNPAGE_WELCOME
!insertmacro MUI_UNPAGE_INSTFILES
!define MUI_FINISHPAGE_TITLE "Foorsa has been removed"
!define MUI_FINISHPAGE_TEXT "Foorsa has been uninstalled from this computer.$RemovalNote"
!insertmacro MUI_UNPAGE_FINISH

!insertmacro MUI_LANGUAGE "English"

VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=${LANG_ENGLISH} "ProductName" "Foorsa"
VIAddVersionKey /LANG=${LANG_ENGLISH} "CompanyName" "Foorsa"
VIAddVersionKey /LANG=${LANG_ENGLISH} "FileDescription" "Foorsa Setup"
VIAddVersionKey /LANG=${LANG_ENGLISH} "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=${LANG_ENGLISH} "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=${LANG_ENGLISH} "LegalCopyright" "© 2026 Foorsa"

; ---------- shared helpers ----------
; Closes a running Foorsa (any copy, including the old zip version) before files are replaced or removed, and the
; voice program it starts (resources\voice), which would keep its own files from being replaced.
!macro CLOSE_FOORSA UN
Function ${UN}CloseFoorsa
  nsExec::Exec '"$SYSDIR\cmd.exe" /c tasklist /FI "IMAGENAME eq Foorsa.exe" /NH | find /I "Foorsa.exe"'
  Pop $0
  StrCmp $0 "0" 0 voice
  MessageBox MB_OKCANCEL|MB_ICONINFORMATION "Foorsa is open. Setup will close it to continue." /SD IDOK IDOK close
  Abort "Cancelled: Foorsa is still open."
  close:
  nsExec::Exec '"$SYSDIR\taskkill.exe" /F /T /IM Foorsa.exe'
  Pop $0
  Sleep 1500
  voice:
  nsExec::Exec '"$SYSDIR\taskkill.exe" /F /IM foorsa-voice.exe'
  Pop $0
  StrCmp $0 "0" 0 done
  Sleep 1000
  done:
FunctionEnd
!macroend
!insertmacro CLOSE_FOORSA ""
!insertmacro CLOSE_FOORSA "un."

Function WelcomeShow
  GetDlgItem $0 $HWNDPARENT 1
  SendMessage $0 ${WM_SETTEXT} 0 "STR:&Install"
FunctionEnd

Function un.WelcomeShow
  GetDlgItem $0 $HWNDPARENT 1
  SendMessage $0 ${WM_SETTEXT} 0 "STR:&Uninstall"
FunctionEnd

Function .onInit
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_ICONSTOP "Foorsa needs Windows 10 or later." /SD IDOK
    Abort
  ${EndIf}
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "Foorsa needs 64-bit Windows." /SD IDOK
    Abort
  ${EndIf}
  StrCpy $IsUpgrade 0
  ReadRegStr $0 HKCU "${UNINST_KEY}" "InstallLocation"
  ${If} $0 != ""
    StrCpy $IsUpgrade 1
  ${EndIf}
FunctionEnd

; ---------- install ----------
Section "Install"
  SetShellVarContext current
  Call CloseFoorsa

  SetOutPath "$INSTDIR"
  ; replace app files cleanly when updating
  RMDir /r "$INSTDIR\locales"
  RMDir /r "$INSTDIR\resources"
  File /r "${SRC}\*"
  WriteUninstaller "$INSTDIR\${UNINST_EXE}"

  ; Start menu shortcut (Foorsa adds its notification ID to it the first time it opens)
  CreateShortcut "$SMPROGRAMS\Foorsa.lnk" "$INSTDIR\Foorsa.exe" "" "$INSTDIR\Foorsa.exe" 0 SW_SHOWNORMAL "" "Foorsa"
  ; Desktop shortcut on first install only, so a deleted shortcut doesn't come back with each update
  ${If} $IsUpgrade == 0
    CreateShortcut "$DESKTOP\Foorsa.lnk" "$INSTDIR\Foorsa.exe" "" "$INSTDIR\Foorsa.exe" 0 SW_SHOWNORMAL "" "Foorsa"
  ${EndIf}

  ; Entry in Settings > Apps > Installed apps
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "Foorsa"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "Foorsa"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\Foorsa.exe,0"
  WriteRegStr HKCU "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" '"$INSTDIR\${UNINST_EXE}"'
  WriteRegStr HKCU "${UNINST_KEY}" "QuietUninstallString" '"$INSTDIR\${UNINST_EXE}" /S'
  WriteRegStr HKCU "${UNINST_KEY}" "URLInfoAbout" "https://foorsa.ma"
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1
  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD HKCU "${UNINST_KEY}" "EstimatedSize" "$0"
SectionEnd

; ---------- uninstall ----------
Section "Uninstall"
  SetShellVarContext current
  Call un.CloseFoorsa

  ; Was the Windows Hello lock turned on? (read before the settings are removed)
  StrCpy $UsedHello 0
  ClearErrors
  FileOpen $R0 "${DATA_DIR}\desktop-settings.json" r
  ${IfNot} ${Errors}
    ${Do}
      ClearErrors
      FileRead $R0 $R1
      ${If} ${Errors}
        ${ExitDo}
      ${EndIf}
      ${UnStrStr} $R2 $R1 '"enabled": true'
      ${If} $R2 != ""
        StrCpy $UsedHello 1
      ${EndIf}
    ${Loop}
    FileClose $R0
  ${EndIf}

  ; Keep or remove the sign-in and settings? (silent uninstall removes everything)
  StrCpy $KeepData 0
  MessageBox MB_YESNO|MB_ICONQUESTION "Also remove your Foorsa sign-in and settings from this computer?$\r$\n$\r$\nChoose Yes on a shared or returned computer. Choose No if you plan to install Foorsa again." /SD IDYES IDYES removedata
  StrCpy $KeepData 1
  removedata:

  ; App files (only if this really is a Foorsa folder)
  ${If} ${FileExists} "$INSTDIR\Foorsa.exe"
  ${AndIf} ${FileExists} "$INSTDIR\resources\app.asar"
    RMDir /r "$INSTDIR"
  ${Else}
    Delete "$INSTDIR\${UNINST_EXE}"
    RMDir "$INSTDIR"
  ${EndIf}

  ; Shortcuts
  Delete "$SMPROGRAMS\Foorsa.lnk"
  Delete "$DESKTOP\Foorsa.lnk"

  ; Start with Windows
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${AUMID}"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" "${AUMID}"

  ; Notification registration
  DeleteRegKey HKCU "Software\Classes\CLSID\${TOAST_CLSID}"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\${AUMID}"

  ; Installed apps entry
  DeleteRegKey HKCU "${UNINST_KEY}"

  ; Sign-in, settings and cache
  StrCpy $RemovalNote ""
  ${If} $KeepData == 0
    RMDir /r "${DATA_DIR}"
    RMDir /r "$LOCALAPPDATA\foorsa-desktop-updater"
    ${If} $UsedHello == 1
      StrCpy $RemovalNote "$\r$\n$\r$\nFoorsa used Windows Hello to lock the app. To remove its passkey too, open Settings > Accounts > Passkeys and delete the one for home.foorsa.ma."
    ${EndIf}
  ${Else}
    StrCpy $RemovalNote "$\r$\n$\r$\nYour Foorsa sign-in and settings were kept for a future install."
  ${EndIf}
SectionEnd
