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

## 8. Stock start date, accounts-only entries and baseline (new in this build)
Use test products only. Do NOT set your real date until sections 1-7 pass. Do these on PC1, check PC2 where stated.
Before starting: open Security > Stock Start Date card (owner login). Note the stock of 2 test products (A and B).

**8a. The card**
- [ ] Card shows "Not set: every entry changes stock." (live date is unset).
- [ ] Pick a date (say 1 month ago) and press **SET**. A PIN prompt and a "Set stock start date to ..." confirmation appear.
  Should show: after confirming, the card says "Entries dated before <date> are accounts-only and never change stock." and a message about batches rebuilt.
- [ ] On PC2 within about 2 minutes the same date shows on its card (Security > Stock Start Date).
- [ ] **CLEAR** returns the card to "Not set". Set it again to continue.

**8b. The "Accounts only" banner**
- [ ] With the date set, open a new Purchase and set the entry date BEFORE the start date.
  Should show: banner "Accounts only: this entry is dated before the stock start date (<date>). Stock will not change."
- [ ] Change the entry date to on/after the start date. Should show: the banner disappears.
- [ ] Repeat on Sales, Sales Return, Purchase Return and Damage windows. Same banner for a date before the start date.
- [ ] Save a purchase of product A dated BEFORE the start date. Should show: it saves, appears in purchase reports, and stock of A does NOT change (on PC1 and PC2).
- [ ] Save a purchase of A dated AFTER the start date. Should show: stock of A rises by that quantity on both PCs.

**8c. "Change stock?" questions on imports**
- [ ] Import a supplier bill (Gmail, PDF or Excel) into Purchase. Should show: "Imported bill: change stock?" with NO - ACCOUNTS ONLY / YES - ADD TO STOCK buttons. If the bill date is before the start date the default is NO - ACCOUNTS ONLY.
- [ ] Choose NO, save. Should show: stock unchanged, bill in reports.
- [ ] Do another and choose YES. Should show: stock rises.
- [ ] Import a history Excel (purchases or sales). Should show: "Imported <kind>: change stock?" with CANCEL / NO - ACCOUNTS ONLY / YES - CHANGE STOCK. CANCEL must import nothing.
- [ ] After a YES bulk import, wait for sync to finish, then press **REBUILD STOCK** on the card. Should show: stock now includes the imported quantities (before the rebuild it may not).

**8d. Inventory baseline (use a copy of the data or test products; this is hard to undo while the date is fixed)**
- [ ] Import an inventory/stock file with counted quantities. Should show: "Use this import as the stock baseline?" with SET BASELINE.
- [ ] Press SET BASELINE, enter PIN, check the preview ("Set baseline on <date>?" with unit counts). Should show: confirmation "Baseline set. Only new entries change stock from now on."
- [ ] Card now shows the count date as the stock start date. Stock of test products equals the counted quantities on both PCs.
- [ ] Save a new purchase and a new sale dated after the count date. Should show: stock moves by exactly those quantities from the counted figures.
- [ ] If the cloud and PC disagree on units, the baseline is refused with "Wait for sync to finish..." (not a failure of the app; wait and retry from the card with **USE CURRENT STOCK AS BASELINE**).

**8e. Old-bill edit no longer changes product rates (bug 3.8)**
- [ ] Note the purchase rate and MRP of product A in Product Master. Enter a NEW purchase of A with a higher rate; the master rate updates.
- [ ] Edit the OLDER purchase of A (change quantity only). Should show: the Product Master rate/MRP stays at the newer values.
- [ ] Edit the NEWEST purchase of A and change its rate. Should show: the master rate follows it.

If anything in section 8 differs from "Should show", stop and report the step number, the PC, and the screen text. Do not set the real start date.

## If something fails
Write down: which PC, the two entry numbers, the time. Do not delete the bills. Send the details with a copy of `Documents\backups`.

To repeat the automatic cloud stress test any time:
`python tools/concurrency_check.py` (needs `PG_HOST` and `PG_PASSWORD`, see the file header).
