; Added to Tauri's Windows installer (tauri.conf.json: bundle.windows.nsis.installerHooks). It makes the uninstall leave
; the registry as the install found it. smoke-windows.ps1 checks all of it.
;
; 1. The installer's own key. It notes its folder (the default value) and its language in
;    HKCU\Software\<publisher>\<product>. Tauri removes that only with "Delete the application data" ticked. The publisher's
;    key is shared with other apps: only our two values go, and a key only when it is empty.
;
; 2. The file type, HKCU\Software\Classes\.pdf, which belongs to other programs too. Tauri's installer notes the class
;    that was there in "<our class>_backup" and the uninstaller puts it back. Left alone that goes wrong three ways:
;    - an install over an older version (every update) notes our own class, and the one before it is forgotten;
;    - when another program has taken .pdf over since, the uninstaller overwrites its entry;
;    - the note stays, and an empty or dead entry, which hides one made for all users of the computer.
;    So the note is put right before Tauri uses it, and cleaned up after.
;
; In an update (/UPDATE) nothing is cleaned up, because the next version goes into the same place.

!define PDF_TYPE "Software\Classes\.pdf"
!define PDF_CLASS "PDF document" ; the name in tauri.conf.json, bundle.fileAssociations

!macro NSIS_HOOK_PREINSTALL
  ; Our class from an older version: put back what it replaced, so Tauri notes that one again.
  Push $R0
  Push $R1
  ReadRegStr $R0 HKCU "${PDF_TYPE}" ""
  ${If} $R0 == "${PDF_CLASS}"
    ReadRegStr $R1 HKCU "${PDF_TYPE}" "${PDF_CLASS}_backup"
    ${If} $R1 == "${PDF_CLASS}"
      StrCpy $R1 ""
    ${EndIf}
    WriteRegStr HKCU "${PDF_TYPE}" "" "$R1"
  ${EndIf}
  Pop $R1
  Pop $R0
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  Push $R0
  Push $R1
  ReadRegStr $R0 HKCU "${PDF_TYPE}" ""
  ReadRegStr $R1 HKCU "${PDF_TYPE}" "${PDF_CLASS}_backup"
  ${If} $R0 != "${PDF_CLASS}"
    ; Not ours any more: Tauri shall put back what is there now.
    WriteRegStr HKCU "${PDF_TYPE}" "${PDF_CLASS}_backup" "$R0"
  ${ElseIf} $R1 == "${PDF_CLASS}"
    WriteRegStr HKCU "${PDF_TYPE}" "${PDF_CLASS}_backup" ""
  ${EndIf}
  Pop $R1
  Pop $R0
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
  ${If} $UpdateMode <> 1
    DeleteRegValue HKCU "${MANUPRODUCTKEY}" ""
    DeleteRegValue HKCU "${MANUPRODUCTKEY}" "Installer Language"
    DeleteRegKey /ifempty HKCU "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty HKCU "${MANUKEY}"

    Push $R0
    DeleteRegValue HKCU "${PDF_TYPE}" "${PDF_CLASS}_backup"
    ReadRegStr $R0 HKCU "${PDF_TYPE}" ""
    ${If} $R0 == ""
      DeleteRegValue HKCU "${PDF_TYPE}" ""
    ${EndIf}
    DeleteRegKey /ifempty HKCU "${PDF_TYPE}"
    Pop $R0
  ${EndIf}
!macroend
