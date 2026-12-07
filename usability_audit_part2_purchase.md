# Usability Audit – Part 2: Purchase Flow

Read-only review of `lib/screens/purchase_screen.dart` (key handling, grid entry loop, save and validation path, warning dialogs) plus `lib/utils/app_dialogs.dart` (the shared dialog helper). No code was changed.
Line numbers are from the working tree at version 4.6.2.

**Read in depth:** `_handleKeyEvent` (2243-2537), `_onFieldSubmitted` (4127-4228), `_savePurchase` (4556-4850 and 5015-5090), `_promptSave` (8122-8144), `_showFastDialog` wrapper (6835-6848), batch-pick autofill (2985-3015), and `AppDialogs.showFastDialog` (`app_dialogs.dart:365-455`).
**Not read in depth (marked "unverified"):** the Excel/PDF/Gmail import paths, `_showGstMismatchDialog`, `AppDialogs.showConfirmDialog`, the purchase widgets folder, and the rule engine behind `showPurchaseRuleConfigDialog`.
Nothing was run on a real counter or with a real supplier bill.

This also answers an "unverified" item from Part 1: `AppDialogs.showFastDialog` handles Enter and Esc correctly (see A).

---

## A. What works well (keep)

- **Header-to-grid Enter chain** (2461-2473, 4129-4141): Supplier → Done By → Supplier Invoice No → Invoice Total → first blank grid row, with the product search opening automatically.
- **Grid chain** (`_navCols = [1,2,4,5,6,7,8,9,10,12]`, 684): product → batch → pack → expiry → qty → free qty → MRP → purchase rate → discount, with Shift+Tab/Shift+Enter going backwards (2487-2498). Batch autofill pulls MRP, rate, sale price, pack and GST from the last batch (2985-3015), which saves typing.
- **Strong integrity gate before saving** (4654-4704): missing batch, invalid expiry format, already-expired goods and zero quantity each highlight the failing cell (`_errorCells`) and block the save.
- **Invoice total must match** the calculated grand total within ₹0.01 (4644-4652), and the focus goes back to the Invoice Total field.
- **Near-expiry inward warning** (4706-4795) uses a configurable minimum months setting (default 6), lists every affected item, and is asked only once per bill (`_hasConfirmedNearExpiry`).
- **Duplicate protection**: a "same items and same total saved very recently" warning (5027-5063), plus a duplicate supplier-invoice number check (7273-7275). GST mismatch has its own resolve workflow (4797-4808).
- **Ctrl+Delete row removal** refuses rows whose stock is already partly sold (2360-2368), and everything else is undoable with Ctrl+Z (2356).
- **One consistent save path**: F6, F7, F10 and F12 all end in `_savePurchase` for a new bill (2277-2331, 8122-8128). This is cleaner than the sales screen, where F6/F10 and F12 behave differently.
- **Shared error dialog is keyboard-safe** (`app_dialogs.dart:397-411`): Enter or Esc closes it, other keys are absorbed so background handlers don't fire, and a lock (371-379) queues dialogs so two errors don't stack up. It also strips raw SQL text from error messages (235-255), which is good for cashiers.
- **Save has a 30-second watchdog** (4575-4592) so the screen cannot stay frozen if something hangs.

---

## B. Findings (prioritized)

| # | Priority | Where | Finding | Surgical suggestion |
|---|----------|-------|---------|---------------------|
| 1 | **High** | `purchase_screen.dart:4615-4622` | If the typed supplier name doesn't match an existing supplier, the screen silently adds it as a new supplier (`p.addSupplier(supplierInput)`). The message at 4602-4609 tells the operator to "select a proper Wholesaler from the dropdown", but a misspelling such as "Sri Ram Agencies" vs "Shree Ram Agencies" just creates a duplicate supplier, splitting the ledger. | Ask first: "Supplier 'X' is not in your list. Create new?" with a safe default of No (Esc) that returns focus to the supplier field and shows the closest existing names. |
| 2 | **High** | `purchase_screen.dart:2268-2275` | While the cursor is in the footer discount field, Enter **or Tab** saves the bill immediately (`_promptSave()`). Tab normally means "move on", so tabbing past that field posts the purchase, which updates stock. | Save only on Enter. Let Tab move to a visible Save button, or show a one-line confirmation ("Save purchase ₹X?") before posting. |
| 3 | **High** | `purchase_screen.dart:4728-4788`, `5031-5061` | The near-expiry and duplicate-entry warnings are plain `AlertDialog`s with mouse buttons and no Enter/Esc handler of their own (unlike `AppDialogs.showFastDialog`). Neither has a button marked as the default, and the near-expiry dialog is `barrierDismissible: false`. A cashier who is used to Enter/Esc may find the dialog does not respond. **(unverified: Flutter's default focus on AlertDialog buttons; test with the keyboard only)** | Reuse the Enter/Esc/arrow dialog pattern used by `_showFastDialog` in the sales screen (2136-2169), with CANCEL as the default. |
| 4 | **Medium** | `purchase_screen.dart:6835-6848` | The wrapper `_showFastDialog` returns silently when another dialog is already open (`if (_isDialogOpen) return;`). A second, different error raised during the first is lost, and the user never sees it. | Queue instead of dropping (`AppDialogs` already has a lock), or merge messages into the open dialog. |
| 5 | **Medium** | `purchase_screen.dart:6843-6845` | After every dialog closes, focus moves to the product column of the focused row (`_moveFocus(_focusedRowIndex, 1)`). Several callers first move focus to the field that needs fixing (supplier 4611, invoice total 4626, 4650) and then show a dialog, so focus is pulled back to the grid. This is the same bug as Part 1, finding #1. | Same fix: let the dialog helper take a `returnFocusTo` node and only default to the grid when none is given. |
| 6 | **Medium** | `purchase_screen.dart:4644-4652` | The invoice total must match the calculated total within ₹0.01 and there is no visible round-off adjustment field. Real supplier invoices are often rounded to the nearest rupee, so the operator must fudge a discount or rate to get a match. **(unverified: there may be a round-off or "other charges" field in the footer I did not read)** | If no round-off field exists, add one (visible, limited to about ±₹5) and record it in the entry. |
| 7 | **Medium** | `purchase_screen.dart:4695-4703` and `app_dialogs.dart:429-440` | The "Save Blocked" dialog joins every row error into one text block inside a box limited to 280 px, and the dialog absorbs all keys (410), so with many errors the text can only be scrolled with the mouse. Rows past the visible area cannot be read from the keyboard. The same helper is used by the sales screen (5304). | Let the dialog handle Up/Down/PageUp/PageDown for scrolling, show "Row N" errors as a short list, and show an error count in the title. |
| 8 | **Medium** | `purchase_screen.dart:4600-4610` | The missing-supplier error is shown **twice**: as a red snackbar and as a dialog with the same text. | Show only the dialog. |
| 9 | **Medium** | whole save path (4594-4850) | No check that purchase rate is below MRP, or that the sale price is above the purchase rate. The save gate only validates batch, expiry and quantity. The rule engine (`PurchaseValidationRule`, opened by `showPurchaseRuleConfigDialog`, 8111) is configured here but not called in the save path of this file. **(unverified: it may run elsewhere, e.g. in the provider)** | Confirm where the rule engine runs. If it doesn't run at save, add a warning dialog "N rows have rate above MRP / margin under X %" with Enter = review, Esc = save anyway. |
| 10 | **Medium** | `purchase_screen.dart:2250` vs `sales_screen.dart:1678` | The barcode gap is 60 ms here and 50 ms in sales. Purchase accepts numpad Enter (2255); sales does not. A scanner that works in one screen may fail in the other. | Share one scanner helper with one configurable gap and both Enter keys. |
| 11 | **Medium** | `purchase_screen.dart:2351-2355` vs `sales_screen.dart:1854-1858` | Ctrl+L means "history window" here but "stock movement ledger" in sales. Ctrl+1 and Ctrl+2 match; Ctrl+L doesn't. | Make Ctrl+L open the stock ledger in both, and remove the duplicate history binding here. |
| 12 | **Minor** | `purchase_screen.dart:4586` | The save watchdog pops the root navigator after 30 s (`Navigator.of(context, rootNavigator: true).pop()`). If an unrelated dialog is on top at that moment, it is the one that closes. | Pop only the specific saving dialog's route (keep a reference to it). |
| 13 | **Minor** | `purchase_screen.dart:2277-2320` | F6, F7 and F10 all save; there is no key for "new purchase" or for the print preview. | Give the spare keys real functions (for example F7 = new entry) and show them in the footer. |
| 14 | **Minor** | `purchase_screen.dart:2278-2284`, `4558-4562` | A save pressed on an existing entry shows a snackbar ("Save (F6) is for NEW entries only"). It disappears after a few seconds and does not offer the Edit action. | Reuse the Update dialog (8130): "This entry exists. Update it?" |
| 15 | **Minor** | `purchase_screen.dart:7573` | The legend says low margin appears as red text under 23.7 % ("pure profit margin"). The figure is unusual and not editable in what I read. **(unverified: whether it comes from a setting)** | Make the threshold a setting and show the value in the column tooltip. |

---

## C. Full-bill keyboard trace (purchase)

1. Open the screen; focus starts in **Supplier**. Type to filter; **Down** lists all suppliers (2451-2458); **Enter** selects.
2. **Enter** → Done By → Supplier Invoice No → Invoice Total (2461-2471). Type the invoice total (needed later for the match check).
3. **Enter** → first blank row, product search opens (4137).
4. Type product, **Enter** picks it (4148-4150), batch field opens; **Enter** on an empty batch picks the earliest-expiry batch (4196-4199); batch autofill then fills MRP, rate, pack, GST (2992-3015).
5. Tab/Enter through pack, expiry, qty, free qty, MRP, rate, discount (4217-4226); the last column returns to a new blank row (4225).
6. **Enter** on an empty product in the blank row drops to the footer discount field (4151-4154).
7. **Enter** or **Tab** there saves (2268-2275); or press **F6/F7/F10/F12** from anywhere.
8. Pre-save checks run: supplier, invoice total, empty items, total match, integrity gate, near-expiry, GST mismatch, duplicate entry. Each failure is a dialog.

Keyboard-only works end to end. The risks are #2 (Tab saves), #3 (warning dialogs may need a mouse), and #5 (focus pulled back after dialogs).

---

## D. Suggested order of work

1. #1 (silent supplier creation) and #2 (Tab saves) because both change data the user didn't intend.
2. #9: confirm where the purchase rule engine runs; if it doesn't run at save, add the rate/MRP/margin warning.
3. #3, #4, #5, #7, #8: dialog behaviour (one shared pattern with Enter/Esc/scroll, no dropped messages, correct focus return).
4. #6: round-off field if missing.
5. #10, #11: share the scanner helper and the Ctrl+L meaning across both screens.
6. The minor items.

Next: Part 3 (stock, damage and returns).
