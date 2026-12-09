# Two-PC acceptance test, all modules (4.6.4 build)

Run on two real counters, PC1 = POS-01 and PC2 = POS-02. Do ONE group at a time, then report.
Use obvious test items (`TEST ITEM A`, `TEST ITEM B`, supplier `TEST SUPPLIER`, customer `TEST CUSTOMER`) and delete or void the test bills afterwards. Do NOT set the real stock start date until group J says so.

**How to report:** for each step write the step ID and PASS or FAIL. For a FAIL write: what you did, what you expected, what you got, which PC, the entry numbers, the time, and a photo of the screen if you can. I log each one as a numbered bug (BUG-1, BUG-2, ...).
If a menu name differs from what is written here, tell me the real name; do not skip the step.

**Test data to prepare once (group A):**
- TEST ITEM A: pack 10 tablets, purchase rate 60, sale rate 100, GST 12%, one batch `TA1` with stock 20 strips.
- TEST ITEM B: pack 1, sale rate 50, GST 5%, one batch `TB1` with stock 10.
- Note the exact stock of both on both PCs before each group.

---

## GROUP A - Setup and sanity (about 10 minutes)
- [ ] A1. Both PCs show the same version, and Server Settings shows the same Supabase URL ending `xspeibmvkpgdfjmexefd`. Expected: identical on both.
- [ ] A2. Terminal IDs differ: PC1 = POS-01, PC2 = POS-02.
- [ ] A3. Both PCs show CONNECTED in the bottom bar and the same product count.
- [ ] A4. Security > Stock Start Date card (owner login) says "Not set: every entry changes stock." Expected: not set on both PCs.
- [ ] A5. Enter TEST ITEM A and B as above on PC1. Within about 2 minutes both appear on PC2 with the same stock, rates and GST.
- [ ] A6. Company Profile shows your own shop name and address (this prints on receipts).

## GROUP B - Sales (about 25 minutes)
- [ ] B1. PC1: sell 2 strips of TEST ITEM A (sale rate 100, GST 12%), cash, press F12. Expected: bill saves, number assigned, receipt prints. Stock of A on PC1 = 18. On PC2 within 2 minutes also 18.
- [ ] B2. Check the bill maths on screen and the printed receipt. If the rate is exclusive of GST: taxable 200.00, CGST 12.00, SGST 12.00, total 224.00. If your rate is inclusive of GST: total 200.00, taxable 178.57, CGST 10.71, SGST 10.72. Expected: taxable + CGST + SGST equals the total to the paisa, and CGST and SGST are equal (within 1 paisa).
- [ ] B3. Sell 3 loose tablets of A. Expected: stock of A falls by 0.3 strip (3 tablets); the bill shows the loose quantity; stock shows consistently as 17 strips + 7 tablets, or the equivalent on both PCs.
- [ ] B4. Sell A and B together with different GST (12% and 5%). Expected: the GST summary shows both slabs separately and the grand total equals the sum of the lines.
- [ ] B5. Same-moment sales: on both PCs open a new sale of the same product and batch and press F12 together. Repeat 5 times. Expected: every bill has a different number, none disappears, and stock fell by the total of all bills.
- [ ] B6. Last unit race: make a batch with stock 1. Sell 1 on both PCs at the same moment. Expected: one bill saves, the other is refused with a clear message, stock is 0 and never negative.
- [ ] B7. Zero-rate and expired batch: try a line with rate 0. Expected: blocked. Try a batch with an expiry date in the past. Expected: a clear warning or block, not a silent sale.
- [ ] B8. Credit sale to TEST CUSTOMER (pay later). Expected: the customer's balance rises by the bill total in Customer Ledger on both PCs.
- [ ] B9. Edit a saved bill on PC1 (change quantity from 2 to 1). Expected: stock goes back up by 1 strip, bill total changes, the edit shows on PC2 after sync, and the bill appears in Edited Invoices.
- [ ] B10. Delete a test bill. Expected: stock comes back and the bill no longer counts in Sales Report.
- [ ] B11. Draft recovery: start a bill, close the app from Task Manager before saving, reopen. Expected: the recovery banner offers the bill back with the same lines.

## GROUP C - Returns (about 15 minutes)
- [ ] C1. Sales Return: return 1 strip of A from a bill made on the OTHER PC. Expected: return saves with its own number; stock of A goes up by 1 strip on both PCs; customer refund or credit matches the bill rate and GST.
- [ ] C2. Try to return more than was sold. Expected: blocked with a message.
- [ ] C3. Purchase Return: return 2 strips of A to TEST SUPPLIER from a purchase. Expected: stock falls by 2; the supplier balance falls by the returned value including GST; a return number is assigned.
- [ ] C4. Purchase Return of more than the batch holds (for example batch stock 3, return 5). Expected: blocked with a message naming the batch.
- [ ] C5. Edit and then delete a return. Expected: stock and balance move back correctly each time, on both PCs.

## GROUP D - Purchase (about 20 minutes)
- [ ] D1. Purchase 10 strips of A, batch `TA2`, purchase rate 62, MRP 120, GST 12%, from TEST SUPPLIER, credit. Expected: stock of A rises by 10 (new batch TA2); supplier balance rises by the bill total.
- [ ] D2. Check the purchase maths: taxable + GST equals grand total; the footer round-off, if any, is below Rs 1 and shown clearly. Expected: matches a hand calculation.
- [ ] D3. Same-moment purchases: on both PCs save a purchase for the same supplier together (F6). Expected: two different entry numbers; stock rose by both quantities.
- [ ] D4. Enter the same supplier invoice number twice for the same supplier. Expected: a duplicate warning or block.
- [ ] D5. Bug 3.8 check: note A's purchase rate and MRP in Product Master. Edit the OLDER purchase of A (change only the quantity). Expected: Product Master rate and MRP stay at the newer values. Then edit the NEWEST purchase and change its rate; Expected: the master rate follows it.
- [ ] D6. Free quantity: purchase 10 + 2 free of B. Expected: stock rises by 12.
- [ ] D7. Edit a purchase after some of its stock was sold. Expected: if the edit would take the batch below what is already sold, it is blocked with a message; otherwise stock follows the edit.

## GROUP E - Damage, stock adjustment, stock checking (about 15 minutes)
- [ ] E1. Damage entry: write off 1 strip of A. Expected: stock falls by 1 on both PCs; the entry shows in Damage reports with the right value.
- [ ] E2. Void or delete that damage entry. Expected: stock comes back.
- [ ] E3. Stock adjustment: increase B by 5, save. Expected: stock +5; the same adjustment cannot be saved twice by pressing the button twice (duplicate row blocked).
- [ ] E4. Stock Checking: count A (physical 15 strips while system shows 17). Expected: the difference (-2) is saved as an adjustment, stock becomes 15 on both PCs, and the report shows -2 with a consistent sign.
- [ ] E5. Open Stock Checking on both PCs, count the same item on both, save on PC1 then on PC2. Expected: the second save is refused or warned as a stale count, not silently applied twice.

## GROUP F - Payments (about 20 minutes)
Payments are still saved on the PC first (a known open item). This group records how it behaves today.
- [ ] F1. Customer receipt: TEST CUSTOMER owes some amount from B8. Receive part of it in Payments. Expected: customer balance falls by exactly the amount, on both PCs.
- [ ] F2. Supplier payment: pay TEST SUPPLIER part of the credit purchase from D1. Expected: supplier balance falls by exactly the amount.
- [ ] F3. Edit the payment amount, then delete it. Expected: the balance moves by only the difference, then returns to the earlier figure; the deleted payment does not come back after sync.
- [ ] F4. Same-moment payments: on both PCs record a payment for the SAME customer at the same moment (for example Rs 100 on PC1 and Rs 200 on PC2). Expected: balance falls by 300 on both PCs. If the two PCs end with different balances, that is a failure and the reason payments move to a cloud function.
- [ ] F5. Daybook / ledger: both payments appear in the customer or supplier ledger with the right running balance.

## GROUP G - Day closing and GST reports (about 25 minutes)
Do this after groups B to F so there is data for the day.
- [ ] G1. Daily Report and Sales Report for today: total sales, returns and GST equal the sum of your test bills (use a calculator).
- [ ] G2. Day Closing: opening cash + cash sales - cash returns + receipts - supplier payouts equals the expected cash; UPI, card and credit totals match the bills you made.
- [ ] G3. Enter a physical cash count that differs by Rs 10. Expected: the screen shows a Rs 10 difference.
- [ ] G4. Press "FINALIZE DAY CLOSE & BACKUP". Expected: it locks the day, creates a backup, and the day shows as closed. Later "RE-FINALIZE & BACKUP" is offered.
- [ ] G5. GST Filing: GSTR-3B outward taxable value, CGST, SGST and ITC for today match the sales and purchase bills. Expected: outward tax equals the tax on your sales minus tax on sales returns; ITC equals the GST on purchases minus purchase returns.
- [ ] G6. HSN summary: each HSN code shows the right taxable value and tax, and the total equals the GSTR-3B figure.
- [ ] G7. Export the GST report. Expected: the file opens and its totals equal the screen.
- [ ] G8. Both PCs show the same report totals for the same date range.

## GROUP H - Printing (about 15 minutes)
- [ ] H1. Receipt shows your shop name, address, GSTIN, bill number, date, items with batch and expiry, GST split and total.
- [ ] H2. Switch the printer off and press F12. Expected: a red message says the bill was saved but not printed, and the bill is in the report.
- [ ] H3. Reprint that bill from Sales Report. Expected: it prints identically to the original.
- [ ] H4. Print a sales report, a purchase order, a barcode or rack label if you use them. Expected: readable, not cut off, right totals.
- [ ] H5. Press F12 twice quickly. Expected: one bill, one print, not two.

## GROUP I - Backup and restore (about 30 minutes; use a spare PC or a copy of the data)
Never restore on a PC that has real data you have not backed up.
- [ ] I1. Settings > Database/Backup: press CREATE BACKUP NOW. Expected: "Backup Complete" with the file path; the file appears under Documents\backups.
- [ ] I2. Write down today's numbers: stock of A and B, customer and supplier balances, last sales invoice number, last purchase entry number.
- [ ] I3. Make 1 more sale after the backup, then restore the backup on the SPARE PC (or the copy). Expected: restore finishes with "Database restored successfully"; the app starts.
- [ ] I4. After the restore, compare with I2: stock, balances and last numbers equal what they were at the backup time (not including the extra sale).
- [ ] I5. Make a new bill after the restore. Expected: its number continues from the last number without repeating an old one.
- [ ] I6. Close the app with the X. Expected: it closes at once, makes an exit backup, and does not stay in Task Manager.

---

## GROUP J - Stock start date, accounts-only banner, import prompts, baseline
Use test products only. Do NOT set your real date until groups A to I and K pass. Do these on PC1, check PC2 where stated.
Before starting: open Security > Stock Start Date card (owner login). Note the stock of 2 test products (A and B).

**J1. The card**
- [ ] Card shows "Not set: every entry changes stock." (live date is unset).
- [ ] Pick a date (say 1 month ago) and press **SET**. A PIN prompt and a "Set stock start date to ..." confirmation appear.
  Should show: after confirming, the card says "Entries dated before <date> are accounts-only and never change stock." and a message about batches rebuilt.
- [ ] On PC2 within about 2 minutes the same date shows on its card (Security > Stock Start Date).
- [ ] **CLEAR** returns the card to "Not set". Set it again to continue.

**J2. The "Accounts only" banner**
- [ ] With the date set, open a new Purchase and set the entry date BEFORE the start date.
  Should show: banner "Accounts only: this entry is dated before the stock start date (<date>). Stock will not change."
- [ ] Change the entry date to on/after the start date. Should show: the banner disappears.
- [ ] Repeat on Sales, Sales Return, Purchase Return and Damage windows. Same banner for a date before the start date.
- [ ] Save a purchase of product A dated BEFORE the start date. Should show: it saves, appears in purchase reports, and stock of A does NOT change (on PC1 and PC2).
- [ ] Save a purchase of A dated AFTER the start date. Should show: stock of A rises by that quantity on both PCs.

**J3. "Change stock?" questions on imports**
- [ ] Import a supplier bill (Gmail, PDF or Excel) into Purchase. Should show: "Imported bill: change stock?" with NO - ACCOUNTS ONLY / YES - ADD TO STOCK buttons. If the bill date is before the start date the default is NO - ACCOUNTS ONLY.
- [ ] Choose NO, save. Should show: stock unchanged, bill in reports.
- [ ] Do another and choose YES. Should show: stock rises.
- [ ] Import a history Excel (purchases or sales). Should show: "Imported <kind>: change stock?" with CANCEL / NO - ACCOUNTS ONLY / YES - CHANGE STOCK. CANCEL must import nothing.
- [ ] After a YES bulk import, wait for sync to finish, then press **REBUILD STOCK** on the card. Should show: stock now includes the imported quantities (before the rebuild it may not).

**J4. Inventory baseline (use a copy of the data or test products; this is hard to undo while the date is fixed)**
- [ ] Import an inventory/stock file with counted quantities. Should show: "Use this import as the stock baseline?" with SET BASELINE.
- [ ] Press SET BASELINE, enter PIN, check the preview ("Set baseline on <date>?" with unit counts). Should show: confirmation "Baseline set. Only new entries change stock from now on."
- [ ] Card now shows the count date as the stock start date. Stock of test products equals the counted quantities on both PCs.
- [ ] Save a new purchase and a new sale dated after the count date. Should show: stock moves by exactly those quantities from the counted figures.
- [ ] If the cloud and PC disagree on units, the baseline is refused with "Wait for sync to finish..." (not a failure of the app; wait and retry from the card with **USE CURRENT STOCK AS BASELINE**).

**J5. Old-bill edit no longer changes product rates (bug 3.8)**
- [ ] Note the purchase rate and MRP of product A in Product Master. Enter a NEW purchase of A with a higher rate; the master rate updates.
- [ ] Edit the OLDER purchase of A (change quantity only). Should show: the Product Master rate/MRP stays at the newer values.
- [ ] Edit the NEWEST purchase of A and change its rate. Should show: the master rate follows it.

If anything in group J differs from "Should show", stop and report the step number, the PC, and the screen text. Do not set the real start date.


## GROUP K - Offline and recovery (about 20 minutes)
- [ ] K1. On PC2 unplug the network, make a sale (it should save or tell you clearly it needs the connection). Plug back in. Expected: the bill appears on PC1 within about 2 minutes with its own unique number, and stock matches on both PCs.
- [ ] K2. Kill the app from Task Manager while saving a bill. Reopen. Expected: the recovery banner offers the bill back; no half-saved bill and no duplicate.
- [ ] K3. After a busy test, open the discrepancy check (the server discrepancy dialog, reachable from Current Stock or the Purchase Report). Expected: local and cloud totals and counts match for stock batches, sales, and purchases.

## If something fails
Write down: which PC, the step ID, the entry numbers, the time. Do not delete the bills. Send the details with a copy of `Documents\backups`.

To repeat the automatic cloud stress test any time:
`python tools/concurrency_check.py` (needs `PG_HOST` and `PG_PASSWORD`, see the file header).

---

## Reference: what the 4.6.4 build does (for testers)
- Pure Cloud Live: saving needs the server. The app checks the connection first, saves to Supabase, then to local storage. "Saved" appears only after the server confirms; otherwise "Not saved" and nothing is half-saved.
- The server assigns the entry number, so a bill previewed as #7 can be saved as #8 if the other counter saved first. This is expected.
- Recent entries (latest 30 per type) load on every counter and refresh live.
- Edits to an entry another counter changed are refused by the server (stale-edit check). An on-screen "this entry changed" banner is not built yet; report anything confusing.
