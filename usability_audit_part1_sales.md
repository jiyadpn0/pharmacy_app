# Usability Audit – Part 1: Sales Billing Flow

Read-only review of `lib/screens/sales_screen.dart` (key handling, dialogs, save/payment flow, validation) with a quick look at the sales widgets folder. No code was changed.
Line numbers are from the working tree at version 4.6.2.

**Read in depth:** global key handler (1600-2007), `_showFastDialog` (2109-2270), `_onFieldSubmitted` and auto-split (2272-2477), `_moveFocus` (1141-1210), barcode path start (875-917), `_saveAndPrintBill` (858), `_promptSave` and payment dialog (3962-4260), `_saveSale` (4918-5030), pre-save validation (5270-5310), `_resetPage` (5943-6012), totals calculation (10540-10575), toolbar save/edit gating (6372-6381).
**Not read in depth (marked "unverified" below):** the rest of the barcode path after line 917, `AppDialogs.showFastDialog` (`lib/utils/app_dialogs.dart:365`), the sales header/footer/sidebar widgets, `sales_controller.dart`, the special-order sidebar.
Nothing was run on a real counter.

---

## A. What works well (keep)

- **Overlay-first key handling** (1616-1670): while a product, batch, patient or doctor list is open, Up/Down/Enter/Esc act on the list and Enter is swallowed (`return true`, 1667), so it cannot leak into the grid.
- **Grid is one Enter-key loop** (`_onFieldSubmitted`, 2272-2364): product → batch → qty → discount → next blank row. Enter on an empty blank row jumps to Received Amount (2274-2280). Shift+Enter/Shift+Tab goes backwards (1967-1975).
- **Auto FEFO batch pick** when the batch is skipped or mismatched (2324-2327), and **auto-split across batches** when the quantity exceeds one batch (2345-2347, 2366-2477), with a stock-shortage dialog that offers a special order.
- **Undo** (Ctrl+Z, 1943-1948) and `_saveUndoState` before row deletion (5913) and auto-split (2367).
- **Re-entrancy guards**: `_isSaving`/`_isLoading` (4929), `_isDialogOpen` (859, 3963), and a reset guard (5944).
- **Unsaved-changes prompt** on F1/New (5949-5956).
- **Payment dialog is keyboard-complete for the common case** (4058-4080): F12 = save and print, Enter = default action, Esc = cancel. It shows "CHANGE TO RETURN" in green and "SHORT AMOUNT" in red (4241-4255).
- **Dialog keyboard model** (2136-2169): Enter activates the focused button, Esc cancels, arrows move between buttons, and the safe option is the default for the risky dialogs (near expiry defaults to NO).
- **Pre-save validation** blocks expired stock, qty ≤ 0, zero stock and quantity above live stock, and highlights the failing cells (5270-5309).

---

## B. Findings (prioritized)

| # | Priority | Where | Finding | Surgical suggestion |
|---|----------|-------|---------|---------------------|
| 1 | **High** | `sales_screen.dart:2261-2268` | After **any** `_showFastDialog` closes, focus is forced to the product column of the current row (`_moveFocus(_focusedRowIndex, 2)`). Several callers first move focus to a specific field and then show an error dialog, for example the mandatory Account Name check (4961 then 4965) and the Doctor Name check (3998 then 3999). When the dialog closes, focus jumps away from the field the cashier was told to fix. | Let `_showFastDialog` take an optional `returnFocusTo` (a `FocusNode`). Only fall back to the grid when it is null. For validation dialogs pass the node that was requested before the dialog. |
| 2 | **High** | `sales_screen.dart:6000-6002`, `3988-3991`, `4957-4958`, `3992-4008` | The default Patient and Doctor values are inconsistent: reset sets `P1`/`D1`; `_promptSave` fills `Counter Customer` and `SELF / OTC` only when the field is empty; `_saveSale` falls back to `P1`/`D1`. Because reset always puts `D1` in the doctor field, the "Doctor Name Required for Schedule H1" check at 3992-3997 never triggers by default. The statutory H1 dialog (4994) then opens pre-filled with `D1` and accepts it (the only check is "not empty", 5009). A register entry can therefore be saved with Doctor = `D1`. | Treat the placeholder values (`D1`, `P1`) as "empty" when any regulated item is on the bill, so the compliance dialog starts blank and rejects placeholders. Use one default set everywhere. |
| 3 | **High** | `sales_screen.dart:6376-6378`, `4941`; `pharmacy_convergence_helper.dart:35-44`; compare `sales_screen.dart:8457` | Saving requires a live server connection (`canOperate` in the toolbar, `guardOnlineMutation` before every save). This is deliberate (entry numbers now come from Supabase), but the sync chip tooltip still says "Offline mode active. Counter billing continues at 100% speed locally without loss." While offline the cashier can build a bill but cannot save it, and the screen tells them the opposite. | Fix the wording first: "Offline: bills cannot be saved until the connection returns." Then decide the policy: either keep online-only saves and show a clear banner, or add an offline queue with a temporary number range (a larger design decision, not a quick fix). |
| 4 | **High** | `sales_screen.dart:1745-1755`, `1777-1787` vs `858-873` | There are two save paths with different behaviour. F6/F10 call `_saveSale` directly (no payment/settlement dialog, defaults P1/D1). F12 goes through `_promptSave` (payment dialog). A cashier using F6 skips the change-return calculation and the payment-mode choice. | Make F6/F10 open the same settlement dialog (save without print), or remove one of the two keys. At minimum list the difference in the shortcut cheat sheet. |
| 5 | **Medium** | `sales_screen.dart:4148`, dialog 4058-4080 | The payment mode (Cash/UPI/Card/Credit) is a mouse dropdown inside the dialog. The dialog's Enter handler (4065) saves immediately, so there is no keyboard route to change the mode before saving except Tab into the dropdown. **(unverified: whether Enter on the focused dropdown opens it or saves)** | Add mode hotkeys inside the dialog (C = Cash, U = UPI, D = Card, R = Credit), shown on the buttons. |
| 6 | **Medium** | `sales_screen.dart:5304-5308` | The "Save Blocked" dialog uses a different helper (`AppDialogs.showFastDialog`) from the rest of the screen, and joins all errors into one text block. It does not set `_isDialogOpen`, so F-keys may stay active behind it. **(unverified: key handling inside `app_dialogs.dart:365`)** | Route it through `_showFastDialog`, list one error per line, and move focus to the first failing cell (the `_errorCells` set is already filled). |
| 7 | **Medium** | `sales_screen.dart:1678`, `1683` | Barcode detection needs the Enter to arrive within 50 ms of the last key, and checks only `LogicalKeyboardKey.enter`, not `numpadEnter` (which the rest of the file does accept). A scanner configured with a numpad-Enter suffix is typed as plain text. **(unverified on hardware)** | Accept `numpadEnter` too, and make the 50 ms gap a setting. |
| 8 | **Medium** | `sales_screen.dart:2297-2304` | If the typed text matches nothing, Enter immediately opens the "create new product" prompt. A typo plus Enter at speed leads to a dialog about creating a product, which the cashier may confirm without reading. | Show "No match" in the dropdown first; require a second Enter (or a hotkey) to create a new product. |
| 9 | **Medium** | `sales_screen.dart:5908-5938`, `1917-1923` | Ctrl+Delete removes a row with no confirmation. It is undoable with Ctrl+Z, which is a good safety net, but the cashier gets no message saying a row was removed. | Show a one-second inline notice: "Row removed (Ctrl+Z to undo)". |
| 10 | **Medium** | `sales_screen.dart:5304-5308`, `10557-10575` | Validation runs twice with different wording: a live check that stores `_cachedValidationError` (10557-10575) and the pre-save check (5270-5296). Messages differ ("quantity must be greater than 0" vs "Quantity must be greater than 0."), and the live error is shown only inside the "Cannot Save Empty Entry" dialog (4976), a misleading title for a quantity or batch error. | Use one validator, and title the dialog "Cannot Save: fix the highlighted cells". |
| 11 | **Medium** | `sales_screen.dart:2452-2458` | When auto-split cannot cover the full quantity, the bill keeps the partial quantity and logs a stock enquiry only if the cashier dismisses the dialog. The dialog says "This item currently has no available stock" even when some stock was found and added. | Reword to: "Only N available; M short." and show what was added. |
| 12 | **Minor** | `sales_screen.dart:2136-2169` | Yes/No dialogs have no Y/N hotkeys, only arrows plus Enter. | Add Y = confirm, N = cancel for Yes/No dialogs. |
| 13 | **Minor** | `sales_screen.dart:1709-1717` and 1756-1763 | F2 and F7 both focus the patient field; F6 and F10 both save. Redundant keys cost nothing, but they hide that useful keys (a payment-mode key, a discount key) are missing. | Reassign F7 to "payment mode" and F10 to "hold bill" after the F6/F10 decision (#4). |
| 14 | **Minor** | `sales_screen.dart:242` | Tab order is `[2, 4, 5, 7, 11]`. Rate and MRP are not in the keyboard loop. If a rate change is a legitimate need (price override), there is no keyboard path to it. **(unverified: whether column 5 is rate or free-quantity)** | Confirm the column map, and add a PIN-protected price override if needed. |
| 15 | **Minor** (corrected in Part 3) | `sales_screen.dart:5175-5197` | A high-discount guard does exist: a footer discount above 10 % of the bill asks for the Master Password at save time. It is not configurable (see Part 3 #1: the Security switch writes a different key) and a discount of 100 % or more is not blocked by a hard maximum. | Make the limit a setting that the Security screen actually controls; add a hard cap. |

---

## C. Full-bill keyboard trace (retail bill)

1. **F4** focuses the item search (1736). Type the name; the list opens after the 100 ms debounce.
2. **Enter** picks the first/selected product (1648-1668, 2286-2294) and moves to batch (col 4).
3. **Enter** on batch accepts the best FEFO batch (2324-2327). Expired batches are blocked (3005-3028). Near-expiry asks for confirmation (3033-3040).
4. **Qty** is typed and Enter confirms; a quantity above the batch triggers auto-split (2345-2347).
5. **Discount (col 11)**, then Enter goes to a new blank row (2355).
6. **Enter** on the empty blank row jumps to Received Amount (2274-2280).
7. **F12** opens the settlement dialog (858-872, 3962-4030). **Enter** (or F12 again) saves and prints, and the bill resets for the next customer.

Everything between steps 1 and 7 can be done without the mouse. The gaps are the payment mode (#5), the focus-return bug after dialogs (#1), and the unclear difference between F6/F10 and F12 (#4).

---

## D. Suggested order of work

1. #1: focus return after dialogs (small, high effect).
2. #2: H1 doctor placeholder bypass (compliance risk).
3. #3: offline wording and policy (the tooltip currently misleads cashiers).
4. #4 and #5: one save path, keyboard payment mode.
5. #6, #10, #11: clearer validation messages.
6. #7, #8, #9: scanner and search safety.
7. The minor items.

Next: Part 2 (purchase flow).
