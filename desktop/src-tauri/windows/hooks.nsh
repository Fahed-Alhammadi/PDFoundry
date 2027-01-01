; Added to Tauri's Windows installer (tauri.conf.json: bundle.windows.nsis.installerHooks).
;
; The installer notes its folder (the default value) and its language in HKCU\Software\<publisher>\<product>. Tauri's
; uninstaller removes that key only with "Delete the application data" ticked, so a silent or plain uninstall left it
; behind. It says nothing about the user's documents or settings, so it goes with every uninstall.
;
; The publisher's key is shared with other apps: only our two values go, and a key only when it is empty.
; In an update (/UPDATE) the key stays, because the next version reads it.
!macro NSIS_HOOK_POSTUNINSTALL
  ${If} $UpdateMode <> 1
    DeleteRegValue HKCU "${MANUPRODUCTKEY}" ""
    DeleteRegValue HKCU "${MANUPRODUCTKEY}" "Installer Language"
    DeleteRegKey /ifempty HKCU "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty HKCU "${MANUKEY}"
  ${EndIf}
!macroend
