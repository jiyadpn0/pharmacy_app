# Usability Audit – Part 4: Printing

Read-only review of the print path from F12 to paper: `lib/utils/printer_service.dart`, `lib/services/print_spooler_service.dart`, `lib/utils/dot_matrix_formatter.dart`, `lib/utils/thermal_receipt_generator.dart`, `lib/services/esc_pos_printer_service.dart`, the print calls in `sales_screen.dart`, and the test-print code in `printer_customization_screen.dart`. No code was changed.
Line numbers are from the working tree at version 4.6.2.

**Read in depth:** all of `printer_service.dart` (1-694), `print_spooler_service.dart`, `dot_matrix_formatter.dart`, the receipt body and UPI block of `thermal_receipt_generator.dart` (96-167), `esc_pos_printer_service.dart` (1-198), `sales_screen.dart:858-873`, `4476-4530`, `5530-5590`, and `printer_customization_screen.dart:225-334`.
**Not read in depth (marked "unverified"):** the A4 invoice generator (`invoice_pdf_generator.dart`, 601 lines), the first 95 lines of the thermal generator, the rest of the printer settings screen, the barcode/rack label printing, and the purchase print path beyond its call site.
Nothing was tested on a real printer. Everything below comes from reading the code.

**Correction to the first audit (`usability_audit.md`, #2, #3, #15, #16):** I wrote that the background print queue is the normal path and that failures show a REPRINT snackbar. That is not what the code does. See finding #1 below.

---

## A. What works well (keep)

- **F12 does not wait for the printer.** After a successful save, printing starts with `unawaited(...)` (`sales_screen.dart:5563-5570`), the page resets, and the cashier can start the next bill straight away.
- **Silent printing is on by default** for 80 mm thermal (`silent_print_enabled`, `printer_service.dart:624`), so there is no print preview on the normal path.
- **Printer lookup is bounded**: listing printers waits at most 3 s and the direct print at most 4 to 5 s (`98-101`, `138-141`, `171-177`), so a missing printer cannot hang the program.
- **A preferred printer name can be saved** (`preferred_printer_name`, `144-151`), with the Windows default as fallback.
- **Dot-matrix layout is careful**: word-aware wrapping of product names (`dot_matrix_formatter.dart:16-41`), fixed column widths for 80 and 136 columns, a GST breakdown, and a signature line. The page height is computed from the line count so the printer does not feed blank paper (`printer_service.dart:49-53`).
- **Direct network printing exists** for thermal and dot-matrix printers over TCP port 9100 with a 3 s connect timeout (`printer_service.dart:37-47`, `esc_pos_printer_service.dart:155-176`), and the ESC/POS builder cleans non-ASCII characters such as ₹ (`esc_pos_printer_service.dart:183-193`).
- **Test print and cash drawer test** buttons exist in the printer settings screen.

---

## B. Findings (prioritized)

| # | Priority | Where | Finding | Surgical suggestion |
|---|----------|-------|---------|---------------------|
| 1 | **High** | `sales_screen.dart:4520-4530`; `printer_service.dart:185-218`; `print_spooler_service.dart` | **The retry queue and failure alert are never used.** `handleBackgroundPrint`, `printDotMatrixBackground` and `printPdfInvoiceBackground` have no callers anywhere in `lib/`. The queue's retry (3 attempts), dead-letter list and the red "Printing failed… REPRINT" snackbar (`sales_screen.dart:445-470`) therefore never run. All real printing goes straight to the printer functions. | Route F12 and all reprints through `PrintSpoolerService.enqueuePrintTask`, or remove the dead code so nobody believes it protects them. |
| 2 | **High** | `sales_screen.dart:5563-5570`; `printer_service.dart:131-182` | **A failed receipt print is completely silent.** After F12 the screen says "Saved & Printing..." for 2 s. If there is no printer, the spooler is offline, the job times out, or an error occurs, `directSilentThermalPrint` just returns `false` (`168`, `174`, `179`) and the F12 code ignores the result (`5565-5568`). The customer is waiting for a bill that never prints and nothing tells the cashier. | Check the result. On `false`, show a persistent red banner "Receipt not printed – Press F9 to reprint" and keep the entry number visible until acknowledged. |
| 3 | **High** | `sales_screen.dart:5565` vs `printer_service.dart:621-670` | **F12 ignores the configured printer type.** The post-save print always calls the thermal path. The settings (`printer_mode`: thermal80, a4, dot_matrix, dialog) are honoured only by `printWithCurrentProfile`, which is used by *reprint* (`_printSale`, 4500) but not by the F12 save-and-print. A pharmacy set up for dot-matrix or A4 gets a thermal-style PDF sent to the default printer on F12. | Make F12 call `printWithCurrentProfile` (in a spooled, non-blocking way) so save-print and reprint behave the same. |
| 4 | **High** | `thermal_receipt_generator.dart:37-45`, `96-117` (vs `esc_pos_printer_service.dart:62-68`) | **The default 80 mm receipt has no GSTIN, no Drug Licence number, no batch or expiry, no GST split and no payment mode.** It prints name, address, phone, item name, qty and line total only, then the grand total. The ESC/POS builder does print GSTIN and DL (62-68), but it is used only by the test button in the settings screen, never for real bills. For a pharmacy these identifiers are normally expected on a customer bill. **(Confirm the legal requirement with your accountant; this is a code observation, not legal advice.)** | Add GSTIN and DL number to the thermal header and batch/expiry to each line, using fields the company profile already has. |
| 5 | **High** | `thermal_receipt_generator.dart:132-160` | **A UPI QR code is printed on every receipt, with a hard-coded fallback account.** If the company profile has no UPI ID, the receipt uses `sahakarmedicals@upi`. The QR is printed for cash, card and credit bills too, with the bill amount. If this software is used by a shop other than Sahakar Medicals and the UPI field is empty, a customer could pay a different shop. If this is your own shop, it is only a settings gap. | Print the QR only when a UPI ID is configured and the bill is a UPI/credit bill; never fall back to a hard-coded ID. |
| 6 | **High** | `printer_service.dart:37-47`, `49-84`, `661-670` | **Dot-matrix printing without an IP address falls back to a graphical print through the Windows driver.** The "raw text" is rendered into a PDF in Courier and sent with `Printing.layoutPdf`, which opens the OS print dialog (`56`). Dot-matrix printers are slow at graphics and the dialog steals focus, which defeats the purpose of the text layout. If the IP connection fails, it silently does the same (`44-46`). The dot-matrix path is also awaited directly (`663`), not queued. | Send the text to the Windows printer as raw text (RAW datatype) on a USB/LPT queue, and show "Dot-matrix printer not reachable" instead of falling back to a dialog. |
| 7 | **Medium** | `printer_service.dart:626-637` | When silent thermal printing fails inside `printWithCurrentProfile` (reprint path), the code opens the OS print preview as a fallback and waits for it. That is a modal OS window over the billing screen, and if the first attempt had only timed out while the printer was still working, the customer gets a **duplicate** receipt. | On failure, show an inline "Printer not ready" message with a Retry key instead of opening the dialog. |
| 8 | **Medium** | `dot_matrix_formatter.dart:5-13`, `128-149` | **Over-long numbers are cut from the right, so the wrong value prints.** `_clampLeft` keeps the first characters when a value is too wide. On 80 columns quantity is 3 wide, total 8 wide, MRP and rate 7 wide: a quantity of 1000 tablets prints as `100`, and a line total of ₹100000.00 prints as `100000.0`. Rare, but silently wrong money on a bill. | When a value does not fit, keep the last characters or print `####`, and log it. Widen quantity to 4 and total to 9 on 80 columns. |
| 9 | **Medium** | `dot_matrix_formatter.dart:60-65`, `186-196` | The dot-matrix bill header has store name, address and "TAX INVOICE" but **no GSTIN, DL number, payment mode, amount received or balance**. | Same fix as #4. |
| 10 | **Medium** | `printer_service.dart:22-24`, `188-190`, `333-334`, `666-667`; `thermal_receipt_generator.dart:133` | Defaults for store name and address are hard-coded to "SAHAKAR MEDICALS & SURGICALS, KALPETTA TOWN, WAYANAD" in several places. If the profile is empty, those appear on printed bills. | Use only the company profile; if it is empty, show "Set up your store details in Settings" and refuse to print. |
| 11 | **Medium** | `esc_pos_printer_service.dart` (used only in `printer_customization_screen.dart:243-257, 316`) | The fast binary ESC/POS path (documented as "under 0.2 s", no PDF step) exists but is **not used for real receipts**. Real receipts go through PDF rendering and `Printing.directPrintPdf`, which is slower (a few hundred ms to several seconds) and depends on the Windows driver. | For network thermal printers with an IP, send the ESC/POS bytes directly for sales receipts, and keep the PDF route as a fallback. |
| 12 | **Medium** | `printer_service.dart:282-380` (`showPrintDialog`) | The default "dialog" mode is a mouse-only list (three `ListTile`s with `onTap`); there is no Enter/Esc or arrow-key handling. A keyboard-only cashier has to reach for the mouse. | Add Enter/Esc and number keys (1, 2, 3) like the other keyboard dialogs. |
| 13 | **Medium** | `sales_screen.dart:5557` | The saved-confirmation snackbar uses a fixed `margin: right: 1000`. On a window narrower than about 1,050 px the snackbar width becomes negative, which can throw a layout error. **(unverified on a small window)** | Use a width relative to the window, or a fixed width of about 360. |
| 14 | **Minor** | `printer_service.dart:104-107` vs `144-159` | The A4/direct path always uses the Windows **default** printer, while the thermal path uses the saved **preferred** printer first. A renamed or unplugged preferred printer silently falls back to whichever printer is default. | Use the same lookup for both and show which printer was used in the "Printing…" message. |
| 15 | **Minor** | `printer_service.dart:122-124` | `printPdfInvoice` catches all errors and only logs them, so the spooler cannot see failures even if it were used (see #1). | Rethrow after logging so retries and the failure alert work. |
| 16 | **Minor** | `thermal_receipt_generator.dart:37-45` | Receipt text is 8 pt with the store name at 11 pt on 80 mm paper. Fine for most printers; faded thermal paper at 8 pt is hard to read. **(unverified on paper)** | Offer a "large print" option (9–10 pt) in the printer settings. |

---

## C. Print path as it is today

| Action | Route | Waits for printer? | Failure shown? | Honours printer type? |
|--------|-------|--------------------|----------------|-----------------------|
| F12 Save & Print (sales) | `directSilentThermalPrint` via `unawaited` (5565) | No | **No** (#2) | **No** – always thermal (#3) |
| Reprint of a saved bill | `printWithCurrentProfile` (4500) | Yes (awaits up to 5 s) | Falls back to OS dialog (#7) | Yes |
| Dot-matrix mode | `printDotMatrix` (663) | Yes | Falls back to OS dialog (#6) | Yes |
| A4 mode | Preview window (653) | Yes | n/a | Yes |
| Print queue with retry | `PrintSpoolerService` | – | **Never used** (#1) | – |

---

## D. Suggested order of work

1. #2: show a clear message when a receipt does not print (small change, biggest daily effect).
2. #3 and #1: make F12 honour the printer type, and put printing on the retry queue so failures reach the failure alert.
3. #5 and #10: stop printing a hard-coded UPI ID and shop name.
4. #4 and #9: add GSTIN, DL number, batch and expiry to the thermal and dot-matrix bills (after confirming what your area requires).
5. #6 and #8: proper dot-matrix text printing and numbers that never print wrong.
6. #7, #12, #13: remove the focus-stealing fallbacks and make the print dialog keyboard-friendly.
7. #11 and the minor items.

Next: Part 5 (sync and multi-terminal).
