# Full ERP overhaul plan (Step 1 audit)

Status legend: DONE = already in the code and tested, FIXED = changed in this pass, TODO = planned, not started.

## Pillar 1 - Simultaneous saves

| Item | Status |
|---|---|
| New sales/purchase/return/adjustment numbers are assigned by the server (row-locked counter). Two PCs cannot receive the same number, so no 23505 retry loop is needed. | DONE (`tools/concurrency_check.py`, 13 checks pass) |
| Same request retried twice creates one document (advisory lock on idempotency key). | DONE (`fix_idempotency_lock.sql`) |
| Local copy of a bill pulled by full sync was stored under a second key (`2026-27_2` next to `2`), splitting items and risking double counting in reports. | FIXED in `supabase_sync_service.dart` (pull reuses the existing key). Rows already duplicated in a local DB still need a one-time cleanup. |
| Screen stays filled after Save on the second PC (seen on POS-02, bill was saved as #3 in cloud and locally). Cause not yet identified; reset code in `_resetPage` looks correct. Needs the app log or a repro. | TODO |
| Save waits for the cloud call before resetting the form. This is deliberate: stock is cloud-authoritative, so "saved" is shown only after the server accepts it. Making it offline-first would reintroduce duplicate numbers. Not changing this. | DECISION |

## Pillar 2 - Stock reconciliation
- TODO: write a read-only check comparing `product_master` stock with `SUM(stock_batches.current_quantity)` per product, locally and in cloud.
- TODO: audit pack/loose/free quantity maths in purchase, returns, damage and adjustment against `PackUnitConverter`.

## Pillar 3 - Keystroke speed
- TODO: profile first (DevTools timeline on the sales grid). No change will be made without a measured bottleneck.
- Check: indexes on `product_master(name, barcode)` and `stock_batches(product_id, batch_number)`; note the FTS trigger on `product_master` makes bulk updates slow.

## Pillar 4 - Legacy folder `D:\Pharmacy\`
- It holds the compiled YesPlus ERP (exe/dll, DevExpress libraries, about 90 `.repx` print layouts, an Error.txt, installers/zips).
- It has NO readable database, SQL script or schema. Formulas live in compiled code, which I will not decompile; the product is licensed (`Codignus.lic`).
- Readable and useful: print layouts. The sales bill prints `MRPvalue`, `TotalSavedValue` (customer savings), `other_disc`, per-line `cgst`/`sgst`/`hsncode`, and Manufacturer. Reports include user-wise bill count, negative/zero/below-order stock lists, B2C small register and nil-rated register.
- Ideas worth adopting: "You saved" line on bills; user-wise bill count report; nil-rated sales register.
- `Settings.xml` and `Error.txt` were not copied or used (may contain connection details).

## Pillar 5 - Verification
- `flutter analyze` after each edit: clean for `supabase_sync_service.dart`.
- Unit/integration tests to run before release: `flutter test`.
