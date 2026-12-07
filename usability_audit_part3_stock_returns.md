# Usability Audit – Part 3: Damage Entry, Returns and Stock Adjustment

Read-only review of `damage_entry_screen.dart`, `sales_return_screen.dart`, `purchase_return_screen.dart` and `stock_adjustment_batch_screen.dart`, plus a targeted check of `stock_checking_screen.dart`, the security toggles in `pharmacy_provider.dart`, and the discount guard in `sales_screen.dart`. No code was changed.
Line numbers are from the working tree at version 4.6.2.

**Read in depth:** damage entry save, toolbar and key handler (`damage_entry_screen.dart:416-662`, `718-765`, `1916-2014`); sales return save, focus rules and key handler (`sales_return_screen.dart:444-580`, `1369-1610`); purchase return save validation (`purchase_return_screen.dart:1406-1520`, key map at 774-796); stock adjustment save path and key map (`stock_adjustment_batch_screen.dart:430-700` via search results); the PIN toggle list (`pharmacy_provider.dart:17029-17041`).
**Searched but not read in depth (marked "unverified"):** the table/grid code of all four screens, `expiry_check_screen.dart`, `damage_expiry_screen.dart`, `opening_stock_screen.dart`, `stock_checking_screen.dart` (3,345 lines), `supplier_expiry_return_screen.dart`, and the Supabase return RPCs.
Nothing was run on a real counter.

---

## A. What works well (keep)

- **Stock limits are enforced per batch across duplicate rows** in damage entry (443-504): quantities for the same product and batch are summed before comparing with shelf stock, and the message names the product, batch and available units.
- **Sales returns are tied to the original invoice**: Ref Invoice No is mandatory (1395-1403); rate, pack, MRP, discount and GST are copied from the original bill (1436-1441); returning a batch that was never billed, or more than was billed, is blocked (1431-1447).
- **The local save path also checks what was already returned** against the same invoice (`pharmacy_provider.dart:11723-11753`, `12218-12247`).
- **Purchase returns** check the return quantity against live stock, in loose units, and add back the original quantity when editing (`purchase_return_screen.dart:1496-1503`).
- **Stock adjustment** is variance-based (physical count minus system stock) and refuses to save when nothing differs ("No variance detected", 514). It has two PIN switches (`require_pin_stock_adjustments`, `require_pin_admin_stock_adjustment`), and damage entry has `require_pin_write_off` (581).
- **Common patterns are consistent**: all four screens use the same shared dialog (`AppDialogs.showFastDialog`, which closes on Enter/Esc), show a green confirmation snackbar after saving and reset the page, and guard saves with an online check and a re-entrancy flag.
- **Edit of a deleted entry restores it** with a clear explanatory dialog ("No Master PIN is required. Continue?", `damage_entry_screen.dart:549-553`).

---

## B. Findings (prioritized)

| # | Priority | Where | Finding | Surgical suggestion |
|---|----------|-------|---------|---------------------|
| 1 | **High** | `sales_screen.dart:5178`; `pharmacy_provider.dart:17032`; `security_settings_screen.dart:167-168`; `settings/security_permissions_tab.dart:189-190` | **The discount-PIN setting does nothing.** The Security screens save the switch as `require_pin_discount_threshold` (default off). The sales screen checks a different key, `require_pin_high_discount`, which is never saved anywhere, so `null != false` is always true. Result: the high-discount PIN (above 10 %) is always on, the Security switch shows "off" while protection is active, and the 10 % limit cannot be changed. (This corrects Part 1 #15: a discount guard exists, but it is not configurable and only looks at the footer discount, not individual line discounts. **unverified:** whether `sub` already includes line discounts.) | Make the sales screen read the same key the settings screen writes, and read the threshold from a setting. Decide the intended default (on or off) and make the switch show it truthfully. |
| 2 | **High** | `sales_return_screen.dart:1369-1600`; `purchase_return_screen.dart:1406-1640`; toggle list `pharmacy_provider.dart:17029-17041` | Neither return screen asks for a PIN, and the toggle list has no entry for sales returns or purchase returns. A sales return pays money back to a customer and puts stock back on the shelf; any cashier can create one, for any invoice they can type a number for. (**unverified:** an approval might be enforced in the server RPCs or the provider.) | Add `require_pin_sales_return` (optionally only above a value, such as ₹500) and a purchase-return equivalent, using the existing `PinUnlockDialog`. |
| 3 | **High** | `sales_return_screen.dart:1443-1447` | The screen compares the return quantity with the **original billed quantity**, not with *billed minus already returned*. Two returns of 10 against an invoice of 10 both pass this screen's check. The local path checks previous returns (`pharmacy_provider.dart:11753`), but the main save path is now online-first through `fn_process_sales_return_atomic`. **unverified:** whether that function repeats the check. | Test it: bill 10, return 10, then try another return of 10 against the same invoice. If the second one saves, add the check to the RPC and show "N already returned" on the screen. |
| 4 | **High** | `damage_entry_screen.dart:613`, `1314` | The write-off reason is a free-text box that silently defaults to "DAMAGED" when empty. One operator writes "DAMAGE", another "BROKEN", another "EXPIRD", so reports by reason cannot be trusted. Stock adjustment has the same free-text reason (`stock_adjustment_batch_screen.dart:98`, `612`). | Replace with a short fixed list (Damaged, Expired, Broken, Theft/Loss, Sample, Other) selectable by keyboard; keep "Other" with free text. |
| 5 | **High** | Keys across screens (see section C) | Function keys mean different things on each screen. F2 is *new entry* in the return screens, *save* in damage entry, *patient field* in sales and *open dropdown* in purchase. F3 is *find* in returns, *new page* in damage entry and *wholesale stock* in sales. F12 is *save and print* in sales, *print only* in damage entry, and *export PDF* in sales returns. A cashier moving between screens at speed will hit the wrong action; in damage entry F3 clears the page. | Pick one map for all entry screens (for example F1 help, F2 new, F3 find, F6 save, F12 print) and show it in a footer strip on every screen. |
| 6 | **Medium** | `damage_entry_screen.dart:722-745`, `737-738` | F3 resets the whole damage page and nothing in the handler asks before discarding typed rows (the discard prompt, if any, is inside `_resetPage`; **unverified**). F2 saves immediately for a new entry without an "are you sure" step, and a write-off reduces stock permanently unless the PIN toggle is on (default off). | Show a one-line confirmation for new write-offs ("Write off 12 units, ₹1,240 loss. Enter to confirm") and make the PIN toggle default on. |
| 7 | **Medium** | `sales_return_screen.dart:1458-1473` | The Account, Patient and Doctor checks show a dialog but do not move focus to the missing field (unlike the Ref Invoice check at 1401). The doctor name is mandatory for returns, although a normal sale pre-fills a doctor and allows OTC; the operator must invent a doctor name to return a cough syrup. | Move focus to the missing field, and apply the same defaults as sales (with the compliance exception for H1 only). |
| 8 | **Medium** | `sales_return_screen.dart:1436-1441` | When saving, the screen overwrites the row's rate, pack, MRP, discount and GST with the original invoice values without telling the operator. If the cashier typed a different rate, the saved amount differs from what they saw. | Apply the original values the moment the product is selected and lock those cells, or show a notice "Rates set from invoice #X". |
| 9 | **Medium** | `sales_return_screen.dart:448-462` | Moving into the grid without a Ref Invoice opens a blocking dialog every time. Pressing Enter or an arrow key repeatedly can stack the message. | Disable the grid until the invoice is entered and show an inline hint in the Ref Inv field instead. |
| 10 | **Medium** | `damage_entry_screen.dart:593-607`; `sales_return_screen.dart:1533-1547` | Leftover client-side numbering: the screens still ask for the "next number" (`isEntryTaken`, `resolveGuaranteedNextEntryNo`) before saving a new entry, with a comment saying the server assigns it. With the server patch live these values are ignored for new entries, so the number shown on screen before saving may differ from the number actually saved, and the code does extra work for nothing. | Remove the dead lookup, and show "Number assigned on save" on new entries so the operator isn't told a number that may change. |
| 11 | **Medium** | `purchase_return_screen.dart:1430-1478` | The same supplier text rule as purchase entry: error shown as both a snackbar and a dialog. Unlike purchase entry, this screen correctly rejects unregistered suppliers (1463-1478). | Keep the strict check; drop the duplicate snackbar. |
| 12 | **Medium** | `damage_entry_screen.dart:450` | A negative quantity typed in a write-off row is silently converted to positive (`rawQty.abs()`), so typing -5 writes off 5. | Reject negative or zero quantities with a message on the cell. |
| 13 | **Minor** | `damage_entry_screen.dart:454-470` | Expiry in a write-off row is a free text field with MM/YY validation; the batch's real expiry is already known. Editing it does not change the stock batch, so a typo changes only the printed voucher. **(unverified)** | Make expiry read-only in write-off rows. |
| 14 | **Minor** | `damage_entry_screen.dart:1974-1998` | The product dropdown opens only after typing and a debounce; Down arrow opens it, but there is no hint on screen. Enter with no list open does nothing visible. | Show "↓ to browse" placeholder text in the product cell. |
| 15 | **Minor** | all four screens | "Save is for NEW entries only" appears as a short snackbar when a saved entry is open and the cashier presses the save key. Same issue as Part 2 #14. | Offer the Update dialog directly. |

---

## C. Function-key map across entry screens

| Key | Sales | Purchase | Damage entry | Sales return | Purchase return |
|-----|-------|----------|--------------|--------------|-----------------|
| F1 | New bill (Shift/Ctrl: cheat sheet) | Focus product grid | – | – | – |
| F2 | Patient/customer field | Open dropdown | **Save** | **New entry** | **New entry** |
| F3 | Wholesale availability | – | **New page** | Find | (likely find; unverified) |
| F4 | Jump to item search | Jump to blank row | – | Jump to blank row | Jump to blank row |
| F6 | Save | Save | – | Save | Save |
| F7 | Patient/customer field | Save | – | Save | Save |
| F10 | Save | Save | – | Save | Save |
| F12 | Save and print | Save, or print if saved | Print | Export PDF | (unverified) |

Stock adjustment uses F2, F3, F10 and F12 (`stock_adjustment_batch_screen.dart:675-693`); I did not read what each does.

---

## D. Suggested order of work

1. #1: make the discount PIN setting real (small change, it currently misleads the owner).
2. #2 and #3: return approvals, and confirm the duplicate-return check on the server path with a real test.
3. #4: fixed reason list for write-offs and adjustments.
4. #5: one function-key map for all entry screens, shown on screen.
5. #6, #12: confirmation and quantity rules in damage entry.
6. #7, #8, #9, #10: return screen polish and removal of dead numbering code.
7. The minor items.

Next: Part 4 (printing).
