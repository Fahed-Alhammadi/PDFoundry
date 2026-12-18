// The window's half of the close question (asked on the app side, src-tauri/src/lib.rs): after Save, or Apply or
// Discard of waiting redactions, the window closes only when that worked. Otherwise it stays, with everything in it,
// and the app side is told the close did not happen (`closeCancelled`), so an update waiting for this close ("Restart
// to update") is not installed by a later, ordinary close.
export type CloseSide = {
  save(): Promise<boolean>;
  applyRedactions(): Promise<boolean>;
  dropRedactions(): boolean;
  /** Closes the window again (it may ask about unsaved changes next). */
  closeWindow(): Promise<void>;
  /** Closes the window without asking (the changes were saved). */
  closeNow(): Promise<void>;
  closeCancelled(): Promise<void>;
};

export async function answerClose(event: 'redactionsOnClose' | 'saveAndClose', data: unknown, side: CloseSide): Promise<void> {
  let done = false;
  try {
    if (event === 'saveAndClose') done = await side.save();
    else done = data === 'apply' ? await side.applyRedactions() : side.dropRedactions();
  } catch {
    done = false;
  }
  if (!done) return side.closeCancelled();
  return event === 'saveAndClose' ? side.closeNow() : side.closeWindow();
}
