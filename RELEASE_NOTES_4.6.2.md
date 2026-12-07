# PharmaPro ERP 4.6.2 – Release notes

## Before you install (important)
1. **Fill in Settings > Store Profile**: Pharmacy Name, address, GSTIN, drug licence and (if you use UPI QR) your UPI ID. Placeholder values no longer print on bills. If the name is empty, F12 saves the bill but shows a red "not printed" message.
2. **Each counter needs its own cloud login** (Server Settings > cloud login). The cloud database now accepts only signed-in counters.
3. Close the old version on every PC before updating.

## Fixed
- **Duplicate entry numbers across PCs.** Numbers are assigned by the server in one step, so two counters saving at the same moment can no longer get the same number.
- **Double charge on a repeated request.** A double-click or network retry arriving while the first save is still running now saves once.
- **"column reference v_item is ambiguous"** when saving purchases (also affected sales returns and stock adjustments).
- **Products:** GST and schedule restored from the product list (5/12/18 %; Schedule H only where the list says so).
- **Closing the app** is fast and reliable: the window hides at once, housekeeping is time-limited, and the close-time backup is skipped when a recent one exists.

## Safer
- **Updates:** only downloads from this project's GitHub releases are accepted; the package's SHA-256 is verified; the updater program inside a downloaded package is never run.
- **Cloud database locked down:** public key can no longer read or write; per-counter logins and per-store rules.
- **High discount (above 10 %)** PIN check now follows the real Security switch (default on).
- **Optional PIN** for sales returns and purchase returns (Security settings, default off).
- **Schedule H1 / X:** placeholder doctor or patient names (D1, P1, SELF / OTC) no longer satisfy the legal check.
- **Unknown supplier:** the app asks before creating a new supplier and shows similar names.
- **Tab in the purchase footer** no longer saves the bill (Enter does).

## Changed
- Failed receipts now show a red message for 10 seconds: "Bill N saved but NOT printed".
- The PC name chip (POS-02) is hidden on entry pages; it still shows in reports.
- The default cloud project is the new one; counters saved on the old projects move to it automatically.
- No UPI QR is printed unless a UPI ID is set.

## Known limits
- Reprints still open the Windows print window if the printer fails; a duplicate receipt is possible.
- Visual-design items are listed in `usability_audit_part6_visual.md` (status colours, small text) and are not part of this release.
- Not yet tested on two real PCs: use `TWO_PC_TEST_CHECKLIST.md` before opening the shop.

## Verify your download
Compare the zip's SHA-256 with `PharmacyERP_v4.6.2_Portable.zip.sha256` published on the same release page.
In PowerShell: `(Get-FileHash .\PharmacyERP_v4.6.2_Portable.zip -Algorithm SHA256).Hash`
