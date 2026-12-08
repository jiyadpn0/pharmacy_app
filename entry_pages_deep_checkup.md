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

---
---

# Part 3 - Damage Entry, Stock Adjustment, Payment Entry (read-only)

Files: `lib/screens/damage_entry_screen.dart`, `lib/screens/stock_adjustment_batch_screen.dart`, `lib/screens/payment_entry_screen.dart`, plus the save code they call (`saveOrEditStockAdjustment` in `pharmacy_convergence_helper.dart`, `fn_process_stock_adjustment_atomic` in `stock_convergence_master.sql`, `addSupplierPayment` in `pharmacy_provider.dart`).
No Dart file was changed. I read the code, the live cloud constraints and function source, and nothing else.

Evidence labels: **Confirmed** = checked against the live cloud database or data. **From reading** = traced in code only. Nothing was profiled.

## Cross-cutting finding found while tracing the sequences (affects every entry type)

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| X.1 | **The first entry of a new financial year can overwrite last year's entry #1.** Entry numbers restart at 1 for each financial year (`voucher_sequences` has one counter per type and year), but every header table has `PRIMARY KEY (entry_no)` with no year in it, and all five save functions do `ON CONFLICT (entry_no) DO UPDATE`. On 1 April 2027 the first new sales bill is number 1 again; it would overwrite the 2026-27 bill #1 header, and the function then deletes that number's items and re-applies stock without reversing the old bill. The same happens for purchases, returns and adjustments. The old `2026-27_N` local keys were an earlier workaround for this. | `public.allocate_entry_sequence` (live), `stock_convergence_master.sql:2146` (`ON CONFLICT (entry_no)`), same pattern in all 5 `fn_process_*_atomic` functions | **High** (due 1 April 2027) | **Confirmed**: constraints read from the live database (`stock_adjustments_pkey PRIMARY KEY (entry_no)`, same for the other 4), ON CONFLICT targets read from the live function source, counter is per year. I did NOT run it, because the test would overwrite a real bill. |

Fix options (needs your decision, because it touches every table and every sync path):
1. **Recommended:** make the key `(financial_year, entry_no)` on the 5 header tables and the item tables' `invoice_no / return_no / adjustment_no` links, and change each function to `ON CONFLICT (financial_year, entry_no)`. Big change; needs a dry run on a copy.
2. **Smaller and safer before April 2027:** do not restart numbering. Make `allocate_entry_sequence` continue from the highest number ever used (ignore the year):
```sql
-- allocate_entry_sequence: use one counter for all years
-- replace  WHERE voucher_type = p_table AND financial_year = p_fy   with   WHERE voucher_type = p_table
-- and      WHERE financial_year = %L                                 with   (no year filter)
```
Numbers then keep growing across years, there is no collision, and nothing else has to change. Bills show a larger number in the new year, which some shops dislike for printed invoices.

## 1. Unit and batch deduction

How it works: **a damage entry is saved as a stock adjustment with negative quantities** (`damage_entry_screen.dart:518`, `saveOrEditStockAdjustment`), through `fn_process_stock_adjustment_atomic`. It does not use `fn_process_stock_write_off_atomic`; only `damage_expiry_screen.dart:123` does. Quantities are in atomic units (tablets); there is no pack/loose entry on these screens. The cloud function nets the signed quantity per product + batch, refuses a net deduction that would take the batch below zero (`INSUFFICIENT_STOCK`), and spreads the deduction over matching batch rows by expiry. The local code uses the same signed net delta (`pharmacy_convergence_helper.dart:1815-1904`).

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 1.1 | Negative batch stock is not possible: cloud pre-check (`stock_convergence_master.sql` adjustment function, "Pre-flight check") and a client check against shelf stock. | `damage_entry_screen.dart:493-504` | OK | From reading. |
| 1.2 | **A stock adjustment applies the difference it saw on screen, not the counted figure.** The variance is `physical - system stock` where system stock is the copy loaded when the row was picked (`selectedBatch.stock`). If another PC sells 5 units after the row is picked and before Save, the cloud applies the old variance on top of the new stock, so the result is not the counted physical quantity. | `stock_adjustment_batch_screen.dart:491-497` | Medium | From reading. |
| 1.3 | **The adjustment screen does not stop the same batch being entered on two rows, and does not add the rows together.** Each row's variance is worked out against the same system stock. Example: stock 100, row 1 counted 90 (variance -10), row 2 counted 80 (variance -20). The cloud nets them to -30 and the stock becomes 70, which is neither count. The damage screen does aggregate duplicates (`damage_entry_screen.dart:472-474`). | `stock_adjustment_batch_screen.dart:471-511`, `1535-1546` | **High** | From reading; the cloud side nets the rows exactly as described. |
| 1.4 | A positive adjustment (or a restored return) on a batch that no longer exists creates a bare batch row with expiry `--/--` and no rates or pack size. The adjustment screen only lets you pick existing batches, so this is rare. | `stock_convergence_master.sql:2251-2259` (adjustment), `1874-1880` (purchase return) | Low | From reading. |
| 1.5 | Damage quantity is taken as `abs()`, so typing `-5` writes off 5. | `damage_entry_screen.dart:450`, `510` | Low | From reading. |

Fix for 1.3 (aggregate duplicate batch rows before working out variance, and block conflicting counts):
```dart
// stock_adjustment_batch_screen.dart, before the item loop at :471
final seen = <String, int>{};
for (final row in _rows) {
  if (row.selectedBatch == null || row.physicalCtrl.text.isEmpty) continue;
  final key = '${row.selectedBatch!.id}|${row.selectedBatch!.batch.trim().toLowerCase()}';
  seen[key] = (seen[key] ?? 0) + 1;
}
if (seen.values.any((n) => n > 1)) {
  _showDialog('Duplicate Batch', 'The same product batch is entered on more than one row. Keep one row per batch.');
  return;
}
```
Fix for 1.2: compare against the live cloud stock right before saving, and ask the user to recount if it changed:
```dart
// before building adjustmentItems: re-read stock for each row's batch and compare with row.selectedBatch.stock
```

## 2. Multi-row and reversal integrity

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 2.1 | Edit restores the exact old quantity per batch with the correct sign: the cloud adds `-old_qty` for each old item, so old damage (negative) comes back and old surplus (positive) is taken off. The local code does the same. | `stock_convergence_master.sql` adjustment function "old items" loop; `pharmacy_convergence_helper.dart:1818-1832` | OK | From reading. |
| 2.2 | The damage screen adds back the previous quantities before its stock check on an edit (`prevActiveQtyByBatch`), and only for an active entry. | `damage_entry_screen.dart:478-504` | OK | From reading. |
| 2.3 | The delete function is `fn_void_stock_adjustment_atomic`; I did not trace its restore here. | `stock_convergence_master.sql:3042` | Not checked | - |
| 2.4 | **Sign convention differs between the two screens.** Damage entries save a negative quantity with a POSITIVE value (`total: totalPaise / 100.0`, loss). Stock adjustments save a signed value (`variance * unitCost`, negative for shrinkage). A report that adds up `total` across both gets mixed signs. | `damage_entry_screen.dart:518-520` vs `stock_adjustment_batch_screen.dart:505-507` | Medium | From reading. |
| 2.5 | Damage saves `purchaseRate: row.product!.purchaseRate` (pack rate), but the value is worked out from landing cost first. Adjustment saves the landing cost as `purchaseRate`. | `damage_entry_screen.dart:519`, `stock_adjustment_batch_screen.dart:506` | Low | From reading. |
| 2.6 | Damage and adjustments share one number series (`stock_adjustments`), so a damage entry takes the next adjustment number. | `damage_entry_screen.dart:599` | Low | From reading. |

Fix for 2.4: store damage values as negative: `total: -totalPaise / 100.0` and `grandTotal: -grandTotalPaise / 100.0`, and check any report that sums them.

## 3. Voucher and ledger precision

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 3.1 | Damage valuation is exact integer paise: unit cost is `toPaise(cost) / pack` rounded, then `× qty`. | `damage_entry_screen.dart:513-522`, `1655-1664` | OK | From reading. |
| 3.2 | **Adjustment valuation is plain decimals**, unrounded `landingCost / pack × variance`, then summed. | `stock_adjustment_batch_screen.dart:32-49`, `501`, `507`, `614` | Medium | From reading. |
| 3.3 | If a product has no cost, damage is valued at its MRP (selling price), which overstates the loss. | `damage_entry_screen.dart:1660-1662` | Low | From reading. |
| 3.4 | **Supplier payment amounts are stored exactly as typed**, with no rounding to 2 decimals (`100.456` is kept). | `payment_entry_screen.dart:703`, `846` | Medium | From reading. |
| 3.5 | The supplier balance on the payment screen is added up in decimals from in-memory lists (purchases + payments + credit notes + returns). The screen has no check for deleted rows; whether the lists contain deleted rows I could not tell. A second balance, `suppliers.current_balance`, is changed by running `+/-` on each save. The two can disagree. | `payment_entry_screen.dart:63-93`, `pharmacy_provider.dart:14553` | Medium | From reading; not run. |
| 3.6 | The supplier list shows balances rounded to whole rupees (`toStringAsFixed(0)`), so a balance of ₹0.40 shows as 0. | `payment_entry_screen.dart:326` | Low | From reading. |

Fix for 3.4: `final double amt = TaxCalculator.round(double.tryParse(amountCtrl.text.trim()) ?? 0.0);` and use `amt` at `:703` and `:846`.
Fix for 3.2: use the same paise helper as the damage screen (`_getLooseUnitCostPaise`) in `_getGrandTotal()` and at `:501-507`.

## 4. Voucher numbers and double submit

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 4.1 | Damage and adjustment: new numbers come from the cloud at save time, so two PCs cannot collide. The save is blocked while `_isSaving` is set (`:417`, `:431`) and reset in `finally`. | `damage_entry_screen.dart:417-429`, `stock_adjustment_batch_screen.dart:431-443` | OK | From reading; adjustment numbering **Confirmed** by the concurrency test. |
| 4.2 | `_isSaving` is set to false while the PIN window is open and set back afterwards. A second Save during that window is blocked by the dialog itself, so this is only a small gap. | `stock_adjustment_batch_screen.dart:452-465` | Low | From reading. |
| 4.3 | **Payments get no running number.** The payment id is `PAY-<terminal prefix>_<milliseconds>`, made when the dialog opens. It is unique per PC in practice, but it is not a numbered voucher and sorts by time. | `payment_entry_screen.dart:545` | Low | From reading. |
| 4.4 | Double-clicking Save Payment: the in-progress flag is set only after two awaits (confirm dialog and the online check), so a second click can start a second save with the same id. The database key stops a second payment from being stored, but the failed second save throws with no `catch`, so nothing is shown. When the flag is set, a click shows "Invalid Payment Amount", which is the wrong message. | `payment_entry_screen.dart:629`, `689-696`, `719-721`, `pharmacy_provider.dart:14550` | Low | From reading. |
| 4.5 | **Supplier payments are saved on this PC first** (`pharmacy_provider.dart:14531-14590`): no cloud function, no idempotency key, and the supplier balance is changed by a local running total. Two PCs paying the same supplier each change their own local balance and sync later. This is different from sales, purchases and returns, which save through the cloud first. | `pharmacy_provider.dart:14531-14590` | Medium | From reading; not tested across two PCs. |
| 4.6 | **Deleting a payment is a hard delete** with no soft-delete flag and no entry in a deletion queue that I could see. The cloud copy may still exist and come back on the next pull. | `pharmacy_provider.dart:14608` | Medium | From reading; needs a live test before relying on it. |

Fix for 4.4: set the flag first, then do the awaits:
```dart
// payment_entry_screen.dart:629 - split the two cases
if (isSaving) return;
if (amt <= 0) { /* existing invalid-amount dialog */ return; }
// and call setDialogState(() => isSaving = true) before the confirm/online-check awaits, resetting it on every early return
```
Fix for 4.6: soft-delete (`is_deleted = 1`, `updated_at`) and exclude deleted rows in the balance code, as the invoice screens do.

## 5. Speed and screen-lifecycle safety

| # | Finding | Where | Sev | Evidence |
|---|---|---|---|---|
| 5.1 | Date pickers and dialogs check `mounted` / `ctx.mounted` after every await in the payment screen. The damage and adjustment screens check `mounted` after their awaits and before dialogs. | `payment_entry_screen.dart:581`, `685`, `695`, `717-720`; `damage_entry_screen.dart:427`, `575`, `589`, `619` | OK | From reading. |
| 5.2 | The damage and adjustment screens have no date picker; the date is typed text, and a mistyped date is silently replaced by today (`DateFormat('dd/MM/yyyy').tryParse(...) ?? DateTime.now()`). | `damage_entry_screen.dart:611`, `stock_adjustment_batch_screen.dart:610` | Low | From reading. |
| 5.3 | The payment screen's `build()` uses `Provider.of<PharmacyProvider>(context)` with listening on, so any provider change rebuilds the whole screen, and it repeats the balance loop inside `build()` while the supplier list is empty. | `payment_entry_screen.dart:131-160` | Low | From reading. |
| 5.4 | Damage and adjustment saves wait for the cloud call (about a second) with the form locked, then reset. No heavy loops on the UI thread were seen. | - | OK | From reading; not profiled. |

---

## Part 3 suggested order
1. X.1 financial-year overwrite (needs your decision; must be done before 1 April 2027).
2. 1.3 duplicate batch rows on the adjustment screen.
3. 4.6 / 4.5 payment delete and local-first saves (needs a live test on two PCs).
4. 3.4 payment rounding, 3.2 adjustment rounding, 2.4 sign convention.
5. 1.2, 4.4, and the low items.

---

## Part 3 follow-up: finding X.1 (entry numbers restarting each financial year) — FIXED

Chosen option: **continue numbering across years.** Header tables are keyed by `entry_no` alone, so a restart on 1 April would have overwritten last year's entry #1.

- Cloud: `allocate_entry_sequence` now takes the highest counter across all years and the highest numeric `entry_no` in the table (deleted rows included), plus 1, under a per-table advisory lock. Script: `lib/database/fix_continuous_numbering.sql` (run after the other fix files on any new project).
- App: the local "next number" guess (`_peekNextNo`) and the remote lookup (`fetchRemoteNextEntryNo`) no longer filter by financial year.
- Test (rolled back, no real data touched): first call for FY 2027-28 gave 5 (after bill 4), then 2026-27 gave 6; purchases gave 18 after 17. Counters confirmed back at sales 4, purchases 17.
- Not yet fixed from Part 3: the other items in the Part 3 audit.

---

# Part 4: Cross-cutting verification (read-only; no Dart files edited)

Files read: `pharmacy_provider.dart`, `pharmacy_realtime_sync_helper.dart`, `db_helper.dart`, `supabase_sync_service.dart` (targeted reading of the save paths, the realtime handler, the stock rebuild and the index list, not every line of these very large files).

## 4.1 Single source of truth for stock — FAIL (two stock columns)

- `product_master` has **no stock column**. Displayed stock is `SUM(stock_batches.current_stock)` (db_helper 300, 1825, 2012; provider 3424, 3480, 13761). The column the app reads and writes locally is `current_stock`.
- The cloud functions read and write **`current_quantity`** (stock_convergence_master.sql 470-613, 948). The check constraint `chk_stock_non_negative` is on `current_quantity` only.
- Locally, `current_quantity` is filled **once** at startup (db_helper 781) and from cloud pulls. No local save, edit or delete updates it (saveSale 9279, savePurchase 9689/9696/9840 all change `current_stock` only). So `SUM(current_quantity)` locally goes stale straight after the first local entry. Pull mapping (supabase_sync_service 2680, 6243) copies one column into the other, so a pull can overwrite the other column.
- A local rebuild (`recalculateStockFromLedgerDirect`, run after every realtime event) recomputes `current_stock` from purchases, sales, returns, adjustments and write-offs. This is a good safety net, but:
  - it counts sales `qty` only, not `f_qty` (free units), so free units given on a sale are never taken off stock by the rebuild;
  - it never writes `current_quantity`;
  - I did not confirm that it is atomic (it uses a batch; I did not check whether that batch is inside one transaction).
- RAM: `_products[].stock` and `_productMaster[].stock` are adjusted by hand after commit (saveSale 9348-9358). These can drift from the database until the next reload.

Verdict: the displayed stock and the cloud agree only because the rebuild and pulls keep patching them. They are not one source of truth. Decision needed from the owner: drop one column, or keep `current_quantity` updated in every local write.

## 4.2 Multi-terminal numbering and realtime — PARTIAL

- For a NEW sale the number comes from the cloud atomic allocator (`allocateRemoteAtomicSequence`, 2.5 s timeout, saveSale ~9040). Two PCs cannot get the same number from it. With the continuous-numbering fix it also survives the year change.
- There is no handling of `23505` or `sales_invoices_pkey` in the provider or sync service. It is not needed on the cloud path, because the functions use `ON CONFLICT (entry_no) DO UPDATE` and an idempotency key (a repeat of the same save returns the same result).
- PC 2's on-screen number: realtime event → 220 ms debounce → rebuild stock → `loadRecentDocumentsFromDb` → `SyncEventBus`. The sales screen then calls `_checkAndRefreshEntryNo()` **only when the screen is empty and not edited** (sales_screen ~528). A PC mid-bill keeps its old preview number, but the save still takes a fresh cloud number, so this is cosmetic.
- The debounce re-arms itself every 220 ms while `DbHelper.isBillingActive`, so a busy counter delays its own refresh until billing ends. This is by design, but it means a counter doing back-to-back bills may not show the other PC's bills for a while.
- RISK (not verified end-to-end): if the cloud call times out, the app falls back to a local number (`_generateNextNoWithFY`). That number can equal one the cloud has since issued; on sync the cloud upsert would **overwrite** the other bill. A purely offline PC is in the same position. Needs a test on the push path.
- The local unique index is on `(financial_year, entry_no)` (db_helper 813-821) while the table key is `entry_no` alone. Harmless now that numbers continue across years.

## 4.3 Transactions and RAM — PARTIAL PASS (sampled)

- 63 uses of `executeSerializedTransaction` in the provider. `saveSale` (9052) and `savePurchase` (9582) run all header, item, stock and ledger writes inside it, and the RAM lists (`_sales.insert`, stock adjustments) are changed after the commit, with a "POST-COMMIT" section (9335+). This is correct.
- Not individually checked: the delete functions, the damage/adjustment/payment saves and the realtime batch writer beyond what Part 3 recorded. Part 3 already noted that `addSupplierPayment` is a plain local insert and `deleteSupplierPayment` a hard delete.
- Stock numbers in RAM are adjusted by arithmetic after commit rather than re-read, so a failed or partial write elsewhere would show a wrong figure until the next reload.

## 4.4 Indexes — PASS with minor issues

Good coverage on `stock_batches`, `sales_items`, `purchase_items` and `product_master` (name, nocase name, generic, barcode, HSN, schedule, product+batch, product+stock, expiry).

- Missing: an index on `sales_return_invoices(original_invoice_no)`. The repeat-return check added in Part 1 filters on it. Fine for a small shop, slower as returns grow.
- Missing: indexes on `sales_return_items(product_id)`, `stock_adjustment_items(product_id)` and `stock_write_offs(product_id)` (used by the stock rebuild and by product history).
- Queries compare `batch_number = ? COLLATE NOCASE`, but the `(product_id, batch_number)` indexes use the default collation, so only the `product_id` part of the index is used. Cheap, since one product has few batches.
- Many indexes are created two or three times under different names (for example `sales_items(invoice_no)`, `purchase_items(entry_no)`, `stock_batches(product_id, batch_number)`). They cost a little on every save and can be pruned.

## Master Entry-Page Scorecard

| # | Entry page | Stock source of truth | Numbering across PCs | Transaction + RAM after commit | Indexes | Overall |
|---|---|---|---|---|---|---|
| 1 | Sales | FAIL (two columns; free qty not in rebuild) | PASS online / RISK offline | PASS | PASS | **FAIL** until the stock column decision |
| 2 | Sales Return | FAIL (same) | PASS online | PASS (checked in Part 1) | PASS, add `original_invoice_no` index | **FAIL** |
| 3 | Purchase | FAIL (same) | PASS online / RISK offline | PASS | PASS | **FAIL** |
| 4 | Purchase Return | FAIL (same) | PASS online | Not fully checked | PASS | **FAIL** |
| 5 | Damage / write-off | FAIL (same) | PASS online | Not fully checked | Add `product_id` index | **FAIL** |
| 6 | Stock Adjustment | FAIL (same) | PASS online | Not fully checked | Add `product_id` index | **FAIL** |
| 7 | Payment | n/a (no stock) | RISK: local-first, hard delete (Part 3) | FAIL (Part 3) | PASS | **FAIL** |

The cloud side (atomic functions, allocator, idempotency, concurrency tests) passes for all entry types. Every FAIL above is in the local app.

## Recommended order of fixes
1. Decide the stock column: keep `current_stock` as the only local column and map it to the cloud's `current_quantity` on push/pull, or update both in every local write.
2. Make the stock rebuild count `f_qty` on sales and make it atomic.
3. Test the offline-number fallback against the cloud upsert, then block or renumber on conflict.
4. Payment entry: soft delete and cloud-first save (Part 3).
5. Add the four indexes above and remove the duplicate ones.

## Part 4 fix 1 — two stock columns: FIXED (local `current_quantity` now always equals `current_stock`)

Decision: keep `current_stock` as the app's column; the cloud keeps `current_quantity`.
- `db_helper.dart` (`_ensurePerformanceIndexes`): existing rows where the two differ are corrected at startup, and two SQLite triggers (`trg_sb_mirror_qty_upd`, `trg_sb_mirror_qty_ins`) copy every change of `current_stock` into `current_quantity`. No save, edit, delete, rebuild or pull code needed to change.
- Tested the SQL on a scratch database: insert 50, sell 7 → both columns 43. `flutter analyze` clean on `db_helper.dart`.
- Takes effect when the app is next started with this build (not in the installed 4.6.2 package until it is rebuilt).
- Still open (fix 2): the stock rebuild ignores free units (`f_qty`) on sales and is not confirmed atomic.

## Part 4 fix 2 — stock rebuild (`recalculateStockFromLedgerDirect`) — CHANGED (not yet run against a real database)

- It now reads the documents and writes the stock in **one serialized write transaction** (before: reads outside, then writes in chunks of 500). A bill saved while it ran could be overwritten with stale numbers, and a failure part-way left some rows rebuilt and others not.
- Sales lines now count `qty + f_qty`, matching the cloud function and purchases. Cloud has no sale lines with free units today (checked: 0) and the sales screen has no field that sets them, so this is protection for later.
- Open (dormant): local `saveSale` still stores no `f_qty` and deducts only `qty` (also its edit/revert paths). Harmless while no sale line carries free units; to be changed together with a UI field if free units on sales are ever wanted.
- `flutter analyze` clean on `supabase_sync_service.dart` and `pharmacy_provider.dart`. No automated test covers this function.

## Part 4 fix 3 — local-number fallback (the "offline bill number can overwrite" risk) — CHECKED, ONE PATH FIXED

Result of tracing every save path:
- Sales, purchase, sales return, purchase return, stock adjustment and write-off screens all go through `PharmacyConvergenceHelper.saveOrEdit…`: the server assigns the number and **nothing is saved locally when the server cannot be reached** ("You're in offline"). The local number guess is never used to save, so the overwrite risk does not exist on these screens. The cloud sale and adjustment functions also ignore a client-sent number for a new entry and allocate their own.
- The one path that still saved locally with a locally guessed number was **Stock Checking** (`stock_checking_screen.dart`, "adjust through stock checking"). The cloud then gave the adjustment a different number, so the same adjustment could exist twice locally after the next pull (stock counted twice).
- Fix: that screen now calls `saveOrEditStockAdjustment` (server-first), with the financial year set. On failure the existing error snackbar shows and the checked items are not moved.
- Remaining local-first callers: `saveSale` for special-order records (no items, no stock effect) and the REST fallback `_pushSaleInvoiceRestFallback` (only reached when both cloud functions are unavailable; it merges on entry_no). Not changed.
- `flutter analyze` clean on `stock_checking_screen.dart`. Not run in the app: needs one real stock-check save with the cloud connected.

## Part 4 fix 4 — Payment entry (Part 3 items: hard delete, rounding) — CHANGED (not run in the app)

In `pharmacy_provider.dart` (`addSupplierPayment` … `updatePatientPayment`):
- **Delete is now a soft delete** for supplier and patient payments (`is_deleted = 1`, marked unsynced, updated_at stamped). Before, the row was removed on this PC only, so the cloud copy stayed and came back on the next pull, and the balance was refunded here only. The delete lookup now ignores already-deleted rows, so a second click cannot refund the balance twice. All readers (loaders, ledgers, reports, counts) already filter `is_deleted`.
- **Balance arithmetic** on `suppliers.current_balance` / `patients.current_balance` (10 statements) is now `ROUND(..., 2)`, so repeated payments cannot leave 0.0000001 residue.
- Still open: payments are saved on the PC first and pushed afterwards (not server-first like the entry pages). The balance is a running total changed on each PC, so two PCs paying the same supplier at once rely on the sync to reconcile it. A cloud function for payments would be the full fix.
- `flutter analyze` clean on `pharmacy_provider.dart`. Not exercised in the app.

## Part 4 fix 5 — standard billing rules (decided without asking; analyzed, not run in the app)

- **Indexes** (`db_helper.dart`): added `sales_return_invoices(original_invoice_no)` and `product_id` indexes on `sales_return_items`, `purchase_return_items`, `stock_adjustment_items`, `stock_write_offs`. The duplicate indexes were left alone: other startup code recreates them under their own names, so dropping them would only churn.
- **Zero selling rate** (`sales_screen.dart`, save validation): a NEW bill can no longer be saved with a line at nil rate (previously it was silently billed at Rs 1.00). The dialog names the items. Existing bills opened for edit are not blocked.
- **Same batch, different expiry** (`purchase_screen.dart`): on a NEW purchase, if stock already holds that product+batch with a different expiry month, a warning offers "Go back" or "Save anyway". Formats it cannot read (not MM/YY, MM/YYYY or YYYY-MM) give no warning. Edits are not checked, so typo corrections still work.
- **Duplicate supplier invoice**: kept as a hard block (enforced on the server).
- **Sales free units**: left as is until a field to enter them exists.

---

# Part 5: Two-counter virtual simulator (`tools/virtual_multi_pc_simulator.py`)

Two virtual PCs (T1, T2) call the real cloud functions at the same instant (barrier), or staggered / "offline queue then flush twice". Each PC has its own SQLite file, pulls the cloud documents, runs a port of the app's stock rebuild SQL and the two stock-column triggers, and is compared with the cloud and an independent arithmetic model. All data is `SIM_TEST_`-prefixed and removed at the end; voucher counters are reset to the real maxima (sales 4, purchases 17, others 0).

Final run: **36 / 36 matrix cells PASS** (6 modules x Save/Edit/Delete x Simultaneous/Staggered-Offline) and 7 / 7 guard checks PASS: last-10-strips oversell (one accepted, stock 0, clean reject), 6+6 split over-return (one accepted), sequential over-return rejected, duplicate supplier invoice simultaneous and sequential (one accepted), 0-paise drift on a 233.33 / 3-per-pack line, final stock equal on cloud, PC_1 and PC_2. No 23505 / pkey errors. `current_quantity == current_stock` on every PC row.

Bugs found by the simulator and fixed:
1. **Purchase return edit and delete failed on the server** ("column pm.name does not exist"; the column is `product_name`). Patched live with `lib/database/fix_purchase_return_product_name.sql` and corrected `stock_convergence_master.sql`. Run it on any other Supabase project.
2. **Stock rebuild subtracted voided damage entries**, so every PC showed less stock than the cloud after a damage delete or edit. Added `IFNULL(swo.is_deleted, 0) = 0` in `recalculateStockFromLedgerDirect` (`supabase_sync_service.dart`).
3. Harness only: the staggered-edit check assumed which PC reaches the server first; it now accepts either winner and requires the loser to be rejected cleanly as stale.

Limits: the Dart screens and providers are not run; the cloud functions and the app's SQL are. The app refuses to save while offline, so "offline" is a queued payload flushed later with its idempotency key and the version stamp it had. Damage "edit" is void + re-enter (no edit function exists). Run time is about 8 minutes.

---

# Part 6: Stock start date (accounts-only entries) — cloud side DONE, app side still to do

Rule: entries dated BEFORE the **stock start date** never change stock; entries on or after it do. One rule for all six entry types, for save, edit and delete. With no date set (current state) nothing changes.

Cloud (`lib/database/fix_stock_start_date.sql`, applied to the live project):
- Setting `stock_start_date` in new table `app_settings`; `fn_set_stock_start_date(date, by)` writes it (empty = off), `fn_stock_start_date()` reads it, `fn_entry_affects_stock(date)` decides.
- Each of the 12 entry and void functions sets a transaction-local flag first; triggers on `stock_batches` and `stock_ledger` ignore quantity changes and ledger rows while it is off; availability checks are skipped while it is off (an old bill can be entered even if today's shelf stock is lower).
- An edit that moves an entry across the start date is refused (`STOCK_START_DATE_CROSSED`): delete it and enter a new one.
- An accounts-only purchase may leave a batch row at 0 quantity.
- Tests: `tools/stock_start_date_check.py` (all checks pass: old-dated save/edit/delete leave stock unchanged and write no ledger rows, new-dated entries move stock exactly as before, crossing refused, rule off when no date is set) and the full 36-cell simulator re-run after the change (36/36 pass). The setting was restored afterwards.

Still to do (app side):
1. Stock rebuild (`recalculateStockFromLedgerDirect`) must skip documents dated before the start date, or it will add old purchases back.
2. Settings screen: owner-only field for the start date (via `fn_set_stock_start_date`).
3. "Accounts only - stock will not change" banner on all entry windows when the entry date is before the start date.
4. Imports (Excel, PDF, Gmail): ask "affect stock?", defaulting from the date; the server rule is the final word.

## Part 6 update: app-side stock rebuild now follows the stock start date (step 1 of 4)

- `recalculateStockFromLedgerDirect` skips documents dated before the stock start date (purchases, purchase returns, sales, sales returns, adjustments, write-offs), same rule as the cloud. Dates it cannot read count as before, so nothing is silently dropped.
- New local table `app_settings` (db_helper) holds a copy of the date; `SupabaseSyncService.refreshStockStartDate()` reads `fn_stock_start_date` on every background sync cycle and rebuilds stock when the value changes.
- Verified with both virtual PCs rebuilding with the app's rule (`tools/stock_start_date_check.py`) and the 36-cell simulator, both passing. The Dart code itself was only analyzed, not run in the app.
- Still to do: owner-only screen to set the date (step 2), "Accounts only" banner on the entry windows (step 3), "affect stock?" question on imports (step 4).

### Part 6 update: per-entry "affect stock?" and inventory baseline (not live until the SQL is run)
- Priority for every entry: (1) the owner's explicit choice (`entry_stock_effect`), (2) the stock start date, (3) no date set = changes stock.
- SQL: `fix_stock_start_date_apply.sql`, then `fix_stock_entry_rules.sql`, then `check_stock_entry_rules.sql` (self-check, always rolls back; "SELFTEST OK" = good).
- App: imported purchase bills (Excel/PDF/Gmail) ask once and send `stock_effect` with the save; bulk history imports (sales, purchases, both returns, damage) ask and record the answer for every entry they added; inventory import offers "use as baseline" (PIN, waits for cloud to match, preview, log); card gains USE CURRENT STOCK AS BASELINE and REBUILD STOCK.
- Baseline = cloud snapshot of stock at that moment, start date = count date, existing entries on/after it marked accounts-only. The start date is then fixed until cleared.
- Known limits: choosing YES on a bulk history import changes stock only after a rebuild (docs must reach the cloud first); batches missing from the import file keep their old quantity in the baseline; cloud SQL not yet exercised on the live database.
