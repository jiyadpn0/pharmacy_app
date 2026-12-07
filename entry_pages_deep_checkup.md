# Entry pages deep check-up - Part 1 (read-only)

Files: `lib/screens/sales_screen.dart`, `lib/screens/sales_return_screen.dart`, `lib/utils/tax_calculator.dart`.
No Dart file was changed. The local DB and the cloud were only read.

How sure each finding is: **Confirmed** = I ran it or checked the data. **From reading** = traced in code only, not run. The speed section is from reading only; nothing was profiled.

Severity: **High** = wrong money or stock. **Medium** = wrong message, wrong number shown, or a late failure. **Low** = cosmetic or small.

---

## 1. Quantity and unit conversion

Sales and returns keep quantities in atomic units (tablets). The pack size (`packin`) is used only to show strips and loose pieces (`sales_screen.dart:9718-9724`, `10712`, `12207`). `PackUnitConverter` is not used anywhere in either screen. Both screens agree on this convention, so I found no mismatch between them, but nothing enforces it.

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 1.1 | The client stock check counts only `qty` and ignores free quantity `fQty`. The server deducts `qty + fQty`. A bill with free units can pass the check and then be rejected by the server with a late error. | `sales_screen.dart:5079` | Medium | From reading. Compare `pharmacy_convergence_helper.dart:668` (`item.qty + item.fQty`). |
| 1.2 | The "original quantity" map built when a bill is loaded for edit uses `qty` only, but the edit restores `qty + f_qty` (`pharmacy_convergence_helper.dart:567`). The edit check is too strict when the old bill had free units. | `sales_screen.dart:3848` | Low | From reading. |
| 1.3 | Rows with an empty batch are skipped by the stock check and never validated. | `sales_screen.dart:5076` | Medium | From reading. |
| 1.4 | The sales return screen counts rows with `qty>0 \|\| looseQty>0` as valid, but then requires `qty>0` (line 1426). `looseQty` is not used on a sales return. | `sales_return_screen.dart:1416`, `1426` | Low | From reading. |

Fix for 1.1:
```dart
// sales_screen.dart:5079
combinedBillBatchUsage[key] = (combinedBillBatchUsage[key] ?? 0) + it.qty + it.fQty;
```
Fix for 1.2:
```dart
// sales_screen.dart:3848 (add f_qty from the loaded row)
_originalInvoiceBatchQtys[key] = (_originalInvoiceBatchQtys[key] ?? 0)
    + ((m['qty'] as num?)?.toInt() ?? 0) + ((m['f_qty'] as num?)?.toInt() ?? 0);
```

## 2. Batch lifecycle and live stock

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 2.1 | **Two stock columns.** The local `stock_batches` table has both `current_stock` and `current_quantity`. The save path and the sales check read and write `current_stock`. The cloud uses `current_quantity`. In my local copy 1 of 4 batches disagrees (product `9890117838`, batch `PB1`: 2 vs 13). So "stock = SUM(current_quantity)" does not hold locally. | `sales_screen.dart:5114`, `pharmacy_convergence_helper.dart:303,342,351` | High | **Confirmed** on the local DB. Which column is right for that row I could not tell. |
| 2.2 | The authoritative stock lookup is wrapped in `catch (_) {}`. If the query fails it silently uses the stale in-memory value. | `sales_screen.dart:5111-5120` | Medium | From reading. |
| 2.3 | Duplicate rows for the same product and batch on one bill ARE summed before the check. | `sales_screen.dart:5067-5080` | OK | From reading. |
| 2.4 | Edit adds the old quantity back (line 5122). Deleting a bill restores stock server-side. Both are consistent apart from 1.2. | `sales_screen.dart:5122` | OK | From reading. |
| 2.5 | The check uses the local copy of stock. Two PCs can both pass it, but the server stock function is the final authority. The oversell test proves it never goes negative. | cloud | OK | **Confirmed** with `tools/concurrency_check.py`. |

Fix for 2.1: pick one column. Recommended: make `current_quantity` the only one, copy `current_stock` into it once, and change the three queries. Do this only after you confirm which value is right for the `PB1` row.
Fix for 2.2: replace `catch (_) {}` with a logged warning and block the save, or fall back on purpose.

## 3. Money and tax equations

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 3.1 | **Unit rate is rounded to paise before it is multiplied by quantity.** `70.00 / 15 = 4.6667` becomes `4.67`, then `4.67 × 50 = 233.50` instead of `233.33`. The customer is overcharged 17 paise, and the effect grows with quantity. This is the 233.50 in your POS-02 screenshot. | `sales_screen.dart:3390-3391` | High | **Confirmed** with the screenshot numbers. |
| 3.2 | A sold line with zero total and zero rate is silently billed at Rs 1.00. | `sales_screen.dart:3424-3426` | Medium | From reading. |
| 3.3 | Return amount is computed in doubles (`sRate * qty`, `TaxCalculator.round`), while the sale uses paise. They can differ by a paisa when a bill is returned in the same session. | `sales_return_screen.dart:939-951` | Medium | From reading. |
| 3.4 | Discount percent is derived from the discount amount in doubles. | `sales_screen.dart:3398` | Low | From reading. |
| 3.5 | Profit and landing cost use doubles. They are reporting values only, not charged to the customer. | `sales_screen.dart:3436-3457`, `tax_calculator.dart:179-207` | Low | From reading. |
| 3.6 | A negative or zero amount skips tax entirely (`totalPaise <= 0`, `taxablePaise <= 0`), so any negative line would carry no GST. | `tax_calculator.dart:115`, `142` | Low | From reading. |
| 3.7 | The footer (sub-total, discount, other charge, round-off) is done in paise. | `sales_screen.dart:10517-10563` | OK | From reading. |

Fix for 3.1 (price the line from the pack rate, one rounding at the end):
```dart
// sales_screen.dart:3390-3391
final double packRate = item.product.salePrice > 0 ? item.product.salePrice : item.mrp * pack;
int grossPaise = (TaxCalculator.toPaise(packRate) * item.qty / pack).round();
```
Fix for 3.3: reuse the same paise code in `_calculateItem` (`sales_return_screen.dart:939`) by moving it into one shared function used by both screens.
Fix for 3.2: remove the forced Rs 1.00, or require the user to confirm a free line.

## 4. Numbering with several PCs

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 4.1 | The number the screen shows is only a local guess. The real number is assigned by the server at save time and shown afterwards. Two PCs cannot collide, but the screen can show #1 while the bill saves as #3. | `sales_screen.dart:409-435`, `pharmacy_provider.dart:2635` | Medium | **Confirmed**: your POS-02 case; cloud test with 6 counters gave 60 unique numbers. |
| 4.2 | **The guess query can return a wrong number.** `CAST('2026-27_1' AS INTEGER)` is `2026` in SQLite. Any local row stored under a prefixed key makes the next number look like 2027. | `pharmacy_provider.dart:2657` | High | **Confirmed**: ran the cast in SQLite. This is how the duplicate rows I cleaned up could distort numbering. |
| 4.3 | After a save the next number shown is "saved number + 1" even if another PC has saved in the meantime. Cosmetic only, because the server decides. | `sales_screen.dart:5552` | Low | From reading. |
| 4.4 | The sales return screen runs `isEntryTaken` and `resolveGuaranteedNextEntryNo` before each new save, then the helper sends an empty number anyway. This is wasted work on every save. | `sales_return_screen.dart:1544-1558` | Low | From reading. |

Fix for 4.2: only look at plain numeric keys:
```dart
"... AND entry_no NOT GLOB '*[^0-9]*' AND entry_no <> '' ..."   // pharmacy_provider.dart:2657
```
Fix for 4.4: delete the block (keep `p.releaseEntryNo(requested)`).

## 5. Sales return limits

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 5.1 | **A return is only checked against the original billed quantity. Earlier returns on the same invoice are not subtracted.** The same goods can be returned again and again, refunding money and adding stock each time. The server function does not check this either. | `sales_return_screen.dart:1454-1458`, `stock_convergence_master.sql:1234` | High | **Confirmed**: no earlier-return query exists in the screen, and the SQL function has no such check. |

Fix: before the check, sum earlier returns for the invoice and subtract them:
```dart
// sales_return_screen.dart:1454 (needs a helper that sums sales_return_items for this invoice and batch, excluding the entry being edited)
final int alreadyReturned = await p.sumReturnedQty(_salesInvCtrl.text.trim(), it.product.id, it.product.batch);
int maxSoldQty = origMatches.fold(0, (s, o) => s + o.qty) - alreadyReturned;
```
Also add the same cumulative check inside `fn_process_sales_return_atomic`, since the server is the last line of defence.

## 6. Speed (from reading only, not profiled)

| # | Finding | Where | Sev |
|---|---|---|---|
| 6.1 | The whole top section is wrapped in `Consumer<PharmacyProvider>`, so any provider change (sync, stock refresh) rebuilds the toolbar and header while the cashier is typing. | `sales_screen.dart:6671` | Medium |
| 6.2 | Product search runs `LIKE '%text%'` on `product_master` (no index can help) on every keystroke after a 100 ms pause, on the UI isolate. | `sales_screen.dart:2567-2570` | Medium |
| 6.3 | The search text is escaped with `replaceAll("'", "''")` and then passed as a bound parameter, so a name containing `'` is searched as `''` and not found. | `sales_screen.dart:2566-2569` | Low |
| 6.4 | Barcode, footer and search are debounced (80, 50 and 100 ms). The 1-second clock only updates a `ValueNotifier`. The footer maths is cheap. | `sales_screen.dart:300-304`, `550` | OK |

Fix for 6.1: wrap only the widgets that need `p.prescriptions` in a `Selector`.
Fix for 6.2: use the existing FTS index or a prefix-only match first.
Fix for 6.3: delete the `replaceAll` line and pass `query` directly.

---

## Suggested order
1. 5.1 over-return (money and stock leak).
2. 3.1 rate rounding (every bill with a non-round unit rate).
3. 2.1 two stock columns (needs your decision on the `PB1` row).
4. 4.2 numbering cast.
5. 1.1, 1.2, 1.3, 2.2, 3.2, 3.3.
6. Speed items after profiling.

---

## Fix status (after "fix in order")

| Finding | Status |
|---|---|
| 5.1 repeat returns | FIXED: screen check (`sales_return_screen.dart` ~1454) + server check `lib/database/fix_sales_return_limit.sql` (applied to the cloud and tested: 3 ok, 3 rejected, 2 ok, 1 rejected). Add the SQL file to the setup order after `fix_idempotency_lock.sql`. |
| 3.1 / 3.3 rate rounding | FIXED: `TaxCalculator.lineGrossPaise` used by both screens; test `test/unit/line_gross_paise_test.dart`. Side effect: a typed rate within half a paisa of the master rate is treated as the master rate. |
| 2.1 two stock columns | NOT CHANGED. The only mismatch is local-only row `PB1` (not in the cloud). Cloud and the other 3 local batches agree. Needs your call: delete or keep that row. |
| 4.2 numbering cast | FIXED in `pharmacy_provider.dart`, `db_helper.dart` and 8 recent-entry sort queries in `pharmacy_convergence_helper.dart`. |
| 1.1, 1.2, 2.2, 6.3 | FIXED. |
| 1.3, 3.2, 3.4-3.6, 4.1, 4.3, 4.4, 6.1, 6.2 | NOT CHANGED (need a decision or profiling). |

---
---

# Part 2 - Purchase and Purchase Return (read-only)

Files: `lib/screens/purchase_screen.dart`, `lib/screens/purchase_return_screen.dart`, plus the save code they call (`pharmacy_convergence_helper.dart` and the cloud functions in `stock_convergence_master.sql`).
No Dart file was changed. I only read the code and the local database copy.

Evidence labels: **Confirmed** = checked against data or by running something. **From reading** = traced in the code only. Speed items are from reading, not profiled.

## 1. Quantity and free quantity

How it works: a purchase line is entered in packs (`qty`), free packs (`fQty`) and pack size (`packin`). Stock added = `(qty + fQty) × packin + looseQty`. This is the same in the cloud purchase function (`stock_convergence_master.sql:1084-1109`), the local save (`pharmacy_convergence_helper.dart:1022`) and the return screen (`purchase_return_screen.dart:488`, `1507`).

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 1.1 | **Local edit and void of a purchase leave out loose units.** The cloud reverses `qty×pack + loose_qty + f_qty×pack` (`stock_convergence_master.sql:2652-2654`, `926`). The local code reverses only `(qty + f_qty) × pack`. If a purchase line has loose units, editing or deleting it leaves that many units in the local stock. The purchase screen itself never sets loose units, so this shows up only for imported bills. | `pharmacy_convergence_helper.dart:926` (edit), `2248` (void) | Medium | From reading. |
| 1.2 | Free quantity is handled correctly in stock, in the landed cost (`TaxCalculator.calculateLandedCostPerPack` divides by `qty + fQty`), and in the effective rate (`purchase_screen.dart:210-214`). Free packs are not charged (`gross = pRate × qty`, line 320). | `purchase_screen.dart:210`, `320`, `379` | OK | From reading. |
| 1.3 | A purchase line that arrives with no quantity is stored with `qty = 1` in `purchase_items` but adds `0` to stock, because the two parts of the cloud function use different defaults. The screen always sends a quantity, so this only affects odd imports. | `stock_convergence_master.sql:1084` (default `1`) vs `926` (default `0`) | Low | From reading. |
| 1.4 | In the return screen, a row with only free quantity (`fQty > 0`, `qty = 0`, `looseQty = 0`) counts as a valid row (line 1458) but then fails with "Return quantity must be greater than 0" (line 1501). | `purchase_return_screen.dart:1458`, `1501` | Low | From reading. |

Fix for 1.1:
```dart
// pharmacy_convergence_helper.dart:926 and :2248 - add loose units
final oldUnits = (((old['qty'] as num?)?.toInt() ?? 0) + ((old['f_qty'] as num?)?.toInt() ?? 0)) * effPack
    + ((old['loose_qty'] as num?)?.toInt() ?? 0);
```
Fix for 1.3: change the default at `stock_convergence_master.sql:1084` from `1` to `0`.

## 2. Batches, merging and reversals

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 2.1 | **Batches are matched on product + batch number only, never on expiry or MRP.** A new purchase of the same batch number with a different expiry or MRP is added to the old batch row. The cloud then overwrites that row's expiry, MRP, purchase rate and pack size for ALL the stock in it (`1120-1131`). Old stock silently takes the new expiry and MRP. The local code does the same (`pharmacy_convergence_helper.dart:337`, `339-353`). | `stock_convergence_master.sql:1112-1132`, `1158-1164` | High | From reading. |
| 2.2 | When two lines on one bill share a product and batch, the rate, MRP and expiry saved on the batch come from an arbitrary one of them (`LIMIT 1` with no `ORDER BY`). | `stock_convergence_master.sql:1153-1156` | Low | From reading. |
| 2.3 | Edit and delete of a purchase reverse stock by net quantity per batch, and the cloud refuses (`INSUFFICIENT_STOCK`) if the reversal would take a batch below zero because the stock was already sold. No negative batches on the cloud side. | `stock_convergence_master.sql:2652-2717` | OK | From reading. |
| 2.4 | **The local stock adjustment hides drift.** If a deduction is larger than the local stock it sets the batch to `MAX(0, ...)` and drops the difference, and if no batch row exists it does nothing, with no log. A local copy that disagrees with the cloud never shows an error. | `pharmacy_convergence_helper.dart:406-412` | Medium | From reading. |
| 2.5 | A new local batch row is created with `current_stock` only and `current_quantity` left empty. The cloud uses `current_quantity`. This is the same two-column problem as 2.1 in Part 1; here it is how new local rows get created. | `pharmacy_convergence_helper.dart:371-387` | Medium | **Confirmed**: local batches `PB1` has 2 vs 13 in the two columns. |
| 2.6 | Reducing a purchase return can add stock back to a batch that no longer exists. It then creates a bare batch row with blank expiry and no rates or pack size. | `stock_convergence_master.sql:1874-1880` | Low | From reading. |
| 2.7 | A purchase return is limited only by stock on hand, not by what was bought on the original purchase (`original_purchase_no` is stored but never checked). Returning more than the purchase quantity is possible if you hold the stock. | `stock_convergence_master.sql:1591` onwards | Low | From reading. |

Fix for 2.1 (recommended): match on product + batch + expiry, and update only the metadata of the batch the line really belongs to:
```sql
-- stock_convergence_master.sql:1117 and :1162 - add the expiry to the match
AND LOWER(TRIM(batch_number)) = LOWER(v_batch_no)
AND COALESCE(expiry_date, '') = COALESCE(v_exp_date, '')
```
Do this only together with the matching change in `_adjustLocalBatchDeltaInTxn` (`pharmacy_convergence_helper.dart:303`), otherwise the local and cloud rows stop lining up. It changes how existing stock is grouped, so it needs your decision first.
Fix for 2.4: log it, and stop silently clamping:
```dart
// pharmacy_convergence_helper.dart:406
if (remaining > 0) {
  AppLogger.instance.warn('STOCK_DRIFT', 'Local stock short by $remaining for $productId/$cleanBatch');
}
```
Fix for 2.5: in the insert at line 375 also set `'current_quantity': delta`.

## 3. Tax and discount maths

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 3.1 | **The purchase screen does all its maths in plain decimals, not integer paise.** Gross, discount, GST, total and the footer use `double` with `toStringAsFixed(2)`. The return screen uses paise for each line. The two screens can give different line totals for the same goods. | `purchase_screen.dart:320-363`, `1927-1963` | Medium | From reading. |
| 3.2 | The line total is `net + gstAmt` without a final rounding. With a pack rate that has more than 2 decimals the line total carries extra digits, so the footer sum can differ from the supplier's printed total by a paisa and trip the "Total Mismatch" check (it blocks at 0.01 or more). | `purchase_screen.dart:333`, `355`, `4680-4688` | Medium | From reading. |
| 3.3 | CGST and SGST are each `gstAmt / 2`, then rounded separately to 2 decimals when saved. With an odd paisa both halves round the same way, so CGST + SGST can differ from GST by a paisa. | `purchase_screen.dart:351-352`, `5188-5189` | Medium | From reading. |
| 3.4 | Round-off is `finalVal.roundToDouble()` on decimals, not on paise. | `purchase_screen.dart:1959` | Low | From reading. |
| 3.5 | Two different `asCurrency` helpers exist: `toStringAsFixed(2)` in `erp_models.dart:8` and `(x*100).roundToDouble()/100` in `pharmacy_provider.dart:19439`. They round some halves differently. | listed | Low | From reading. |
| 3.6 | The return screen's footer sum and round-off use decimals (`fold` on doubles). Lines are paise-exact. | `purchase_return_screen.dart:1278`, `1312` | Low | From reading. |
| 3.7 | Footer figures are copied from text boxes that update after a 100 ms pause. Pressing Save within 100 ms of the last keystroke could save the previous footer values. | `purchase_screen.dart:1924`, `5184-5189` | Low | From reading. |
| 3.8 | The local save writes `product_master` rate, MRP, pack size and HSN for every line, even when editing an old purchase. Editing an old bill therefore pulls the product's current rate back to that bill's old rate. The HSN column is also part of the full-text trigger, which made bulk updates very slow earlier. | `pharmacy_convergence_helper.dart:1016-1019` | Medium | From reading. |

Fix for 3.1-3.3 (one shared function, paise-exact):
```dart
// TaxCalculator - add and use from PurchaseItemData.recalculate
static ({int gross, int disc, int net, int gst, int cgst, int sgst, int total}) purchaseLinePaise(
    int pRatePaise, int qty, double discPct, double gstPct) {
  final gross = pRatePaise * qty;
  final disc = ((gross * discPct) / 100).round();
  final net = gross - disc;
  final gst = ((net * gstPct) / 100).round();
  final cgst = gst ~/ 2;
  return (gross: gross, disc: disc, net: net, gst: gst, cgst: cgst, sgst: gst - cgst, total: net + gst);
}
```
Fix for 3.8: only update the product master when the purchase is new (`!isEditMode`) or the line is the product's most recent purchase.

## 4. Numbering and duplicate guards

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 4.1 | The purchase number on screen is a local guess; the real number comes from the cloud at save time. Two PCs cannot collide. The guess had the `2026-27_N` cast bug fixed in Part 1. | `purchase_screen.dart:750`, `pharmacy_provider.dart:2635` | OK | **Confirmed** by the concurrency test (20 purchases, 20 unique numbers). |
| 4.2 | **Duplicate supplier invoice is only a red box, not a block.** The check scans the in-memory purchase list on this PC only. Nothing on the server enforces one invoice number per supplier and year. Two PCs entering the same supplier invoice both save, and stock is added twice. | `purchase_screen.dart:7306-7318`, `purchase_header.dart:131-145` | High | **Confirmed**: no unique index on `sup_inv_no` in any SQL file. |
| 4.3 | The "possible duplicate" warning (`isDuplicateRecentEntry`) looks at only the 3 newest entries on this PC, compares product name, `qty` and total, and ignores batch and free quantity. The user can still choose "Save anyway". | `pharmacy_provider.dart:18063-18098`, `purchase_screen.dart:5063` | Low | From reading. |
| 4.4 | The return screen runs `isEntryTaken` and `resolveGuaranteedNextEntryNo` on every new save. The cloud assigns the number anyway, so this is wasted work. | `purchase_return_screen.dart:1585-1587` | Low | From reading. |

Fix for 4.2 (server-side, so two PCs cannot both save it): add a check inside `fn_process_purchase_atomic` for a new entry:
```sql
-- reject when the same supplier + invoice number already exists (not deleted) in this financial year
IF NOT v_is_edit AND COALESCE(p_purchase->>'sup_inv_no','') <> '' AND EXISTS (
  SELECT 1 FROM public.purchase_entries
  WHERE LOWER(TRIM(supplier_name)) = LOWER(TRIM(p_purchase->>'supplier_name'))
    AND LOWER(TRIM(sup_inv_no)) = LOWER(TRIM(p_purchase->>'sup_inv_no'))
    AND financial_year = v_fy AND COALESCE(is_deleted,0) = 0) THEN
  RETURN jsonb_build_object('success', false, 'reason', 'DUPLICATE_SUPPLIER_INVOICE',
    'message', 'This supplier invoice number is already entered.');
END IF;
```
Run it as a small patch file like `fix_sales_return_limit.sql`. Some suppliers reuse numbers or leave the field blank, so this check skips blank numbers, and you may prefer a warning with an override for the first release.

## 5. Grid speed (from reading only)

| # | Finding | Where | Sev |
|---|---|---|---|
| 5.1 | **`build()` scans every purchase on every rebuild** to decide the red "duplicate invoice" box, running `cleanInvoiceNo` on each purchase. With thousands of purchases this runs on every `setState`, including while rows are edited. | `purchase_screen.dart:7306-7318` | Medium |
| 5.2 | Row edits are done through a per-row `ValueNotifier` and a 100 ms debounced footer, so only the active row and footer repaint. The only `Consumer<PharmacyProvider>` is the small import-format selector. | `purchase_screen.dart:268`, `705`, `8027` | OK |
| 5.3 | Leaving the product box runs `searchProducts` synchronously on the UI thread, and the product update at save time runs one `UPDATE product_master` per line (see 3.8). | `purchase_screen.dart:1773`, `pharmacy_convergence_helper.dart:1016` | Low |

Fix for 5.1: compute the flag only when the supplier or invoice box changes, and keep it in a `ValueNotifier<bool>`:
```dart
// in the supplier / sup-inv listeners
_dupSupInvNotifier.value = _computeDuplicateSupInv();   // reuse the loop from build()
// in build(): ValueListenableBuilder<bool>(valueListenable: _dupSupInvNotifier, ...)
```

---

## Part 2 suggested order
1. 4.2 duplicate supplier invoice (double inward of stock across PCs).
2. 2.1 batch matching on expiry (needs your decision).
3. 1.1 local reversal missing loose units; 2.5 and 2.4 local stock column and silent clamp.
4. 3.1-3.3, 3.8 purchase maths and master-rate overwrite.
5. 5.1 and the low items.

---

## Part 2 fix status

| Finding | Status |
|---|---|
| 4.2 duplicate supplier invoice | FIXED on the server: `lib/database/fix_duplicate_supplier_invoice.sql` (applied to the cloud). Rejects a new purchase, or an edit that changes the supplier or invoice number, when another active purchase has the same supplier + invoice number in the same financial year. Case and spaces are ignored; blank invoice numbers are not checked. Two PCs saving the same invoice at once: 1 saved, 5 rejected, stock added once, no entry number used up. Retrying the same request still returns the saved result. Run it after `fix_idempotency_lock.sql` on any other Supabase project. |
| Existing data | The cloud already holds 3 supplier + invoice combinations with several purchases each (`BY PHARMA / INV1`, `FERNS HOSPITAL SUPPLIES / VNFI`, `STARLEX ... / JIYAD`), probably from earlier testing. They are left alone and can still be edited without changing the invoice number. |
| Test script | `tools/concurrency_check.py` now gives each purchase its own invoice number, because reusing one is now rejected. |
| 2.1, 1.1, 2.4, 2.5, 3.1-3.3, 3.8, 5.1 and the low items | NOT CHANGED. |
