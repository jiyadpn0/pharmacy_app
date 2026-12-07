# Two-PC acceptance test (about 20 minutes)

Run this on two real counters before opening the shop on 4.6.2. Tick each line.
Use obvious test items (for example `TEST ITEM`) and delete the test bills afterwards.

## Setup
- [ ] Both PCs run the same version (Server Settings shows 4.6.2) and show the same Supabase URL ending `xspeibmvkpgdfjmexefd`.
- [ ] Terminal IDs differ (PC1 = POS-01, PC2 = POS-02).
- [ ] Both PCs show **CONNECTED** in the bottom bar and the same product count.
- [ ] A printer is attached to each PC (or the one you will test).

## 1. Same-moment sales (duplicate numbers)
- [ ] On both PCs open a new sale and add the same product with the same batch.
- [ ] Count down together and press **F12** on both at the same moment.
- [ ] Result: two different invoice numbers, two receipts printed, stock fell by the total of both.
- [ ] Repeat 5 times. No number may repeat and no bill may disappear.

## 2. Same-moment purchases
- [ ] On both PCs enter a purchase for the same supplier and press **F6** together.
- [ ] Result: two different entry numbers, stock rose by both quantities.

## 3. Last unit race
- [ ] Make a batch with stock 1. On both PCs sell 1 of it at the same moment.
- [ ] Result: one bill saves, the other is refused with a clear message. Stock is 0, never -1.

## 4. Offline and recovery
- [ ] On PC2 unplug the network, make a sale (it should save locally), plug back in.
- [ ] Result: the bill appears on PC1 within about 2 minutes with its own unique number.
- [ ] While saving a bill on PC1, close the app from Task Manager. Reopen: the draft/recovery banner offers the bill back.

## 5. Returns and edits
- [ ] Return one item from a bill made on the other PC. Stock goes back up by that item.
- [ ] Edit a saved bill on PC1 while PC2 views it. The edit shows on PC2 after sync.

## 6. Printing
- [ ] Receipt shows your shop name and address from Company Profile (not another shop).
- [ ] Switch the printer off and press F12. A red message says the bill was saved but not printed.
- [ ] Reprint that bill from the sales report.

## 7. Closing
- [ ] Close the app with the X. It disappears at once and does not stay in Task Manager.

## If something fails
Write down: which PC, the two entry numbers, the time. Do not delete the bills. Send the details with a copy of `Documents\backups`.

To repeat the automatic cloud stress test any time:
`python tools/concurrency_check.py` (needs `PG_HOST` and `PG_PASSWORD`, see the file header).
