# PharmaPro ERP – Counter Usability Audit

Scope: read-only review. No code was changed. Only this report was created.
Line numbers refer to the working tree at version 4.6.2.

**Coverage and limits.** I read these closely: the sales-screen save, warning, barcode and key-handling paths, `search_debouncer.dart`, `print_spooler_service.dart`, the sync badge in `sales_screen.dart`, and the font sizes in `sales_footer.dart` and `sales_totals_panel.dart`. I only grepped `purchase_screen.dart` and `damage_entry_screen.dart` (key handlers and dialogs). I did not read `theme_constants.dart`, `main_shell.dart`, `sales_header.dart`, `dot_matrix_formatter.dart` or `supabase_sync_service.dart` in depth. Findings marked **(unverified)** need a manual check on a real counter before anyone acts on them. Nothing here was tested with a real scanner or printer.

---

> **Correction (added after Part 4):** findings #2, #3, #15 and #16 below assume the background print queue (`PrintSpoolerService`) is in use. It is not: `handleBackgroundPrint` and the other queue wrappers have no callers, and F12 prints through a separate path that ignores failures. See `usability_audit_part4_printing.md`, findings #1 to #3, for the verified picture.

## 1. Prioritized findings

| # | Priority | Area | File:Line | Finding | Surgical suggestion |
|---|----------|------|-----------|---------|---------------------|
| 1 | **High / Quick win** | Error prevention | `sales_screen.dart` (no match in whole file for below-cost / loss check; cost fields used only at 3133, 3213, 3436) | No warning when the selling rate is below landing cost or purchase rate. Landing cost is loaded per row but never compared with the sale rate. A mistyped rate or an over-discount sells at a loss silently. | On rate or discount commit, if unit rate after discount < unit landing cost, show a `_showFastDialog` (same style as near-expiry at 3033) with Enter = "Keep", Esc = "Fix rate". Optionally gate behind a PIN toggle like `allow_expired_billing_override` at 3010. |
| 2 | **High / Quick win** | Print and focus | `sales_screen.dart:4516`, `4500`; `utils/printer_service.dart:56, 313, 633`; `invoice_pdf_generator.dart:13,171,382,483` | The background spooler (`handleBackgroundPrint`, 4520) is good. But several paths still use `Printing.layoutPdf`, which opens the OS print dialog. That dialog takes focus and blocks the next bill until the cashier closes it. `handleAsyncPdfExport` (4509) and `printWithCurrentProfile` (4500) route there depending on the profile. | Make direct or spooled printing the default for the F12 "Print & Save" path. Keep `layoutPdf` for explicit "Export / Preview" only. After any print dialog closes, re-request focus on the search field. |
| 3 | **High / Quick win** | Printer failure feedback | `sales_screen.dart:445-470`; `print_spooler_service.dart:127-135` | A failed print shows an 8 s snackbar with a REPRINT action, but only while the Sales screen is mounted. `onPrintFailed` is set in `initState` and cleared at 658. If the cashier is on another tab or a different screen when the third attempt fails, the failure is never shown. Snackbars are also easy to miss and are not keyboard-reachable. | Register `onPrintFailed` once at the shell level (`main_shell.dart`) and show a persistent badge ("Print failed: N") next to the sync chip. The spooler already has `hasFailedJobs` and `retryAllFailedJobs` (82), so only UI wiring is needed. |
| 4 | **High** | Save feedback | `sales_screen.dart:4918-5000` (`_saveSale`) and the validation snackbar paths ~5495-5560 | Validation errors correctly use modal `_showFastDialog` (4965, 4978). Post-save success and some failures use snackbars, which are transient and vague. Not verified for all paths. **(unverified)** | Keep errors modal. Make the success state obvious without a dialog: flash the entry number and Net Total in the header for about 1 s and clear the grid. Make failure text actionable ("Server unreachable, saved to queue as #…"). |
| 5 | **High** | Hidden defaults | `sales_screen.dart:4957-4958` | If Patient or Doctor is blank, the save silently substitutes `"P1"` and `"D1"`. The record looks complete but carries placeholder data, which hurts statutory registers and reports. | Keep the default for speed, but show it in the header ("Patient: P1 (default)") so the operator can see what will be stored. Do not block. |
| 6 | **Medium / Quick win** | Barcode and search | `sales_screen.dart:300-304` | Debounces are already short: product search 100 ms, barcode 80 ms, footer 50 ms. These are fine. No change needed for latency. | None. Do not lengthen them. |
| 7 | **Medium** | Barcode ↔ manual typing | `sales_screen.dart` barcode buffer (875-1043, 50 ms inter-key gap) | Scanner detection depends on a 50 ms gap between keys. Scanners attached through a slow USB hub, or set to a lower baud, can exceed it and be treated as hand typing. This would open the product popup instead of adding the item. **(unverified on hardware)** | Make the gap configurable in settings (default 50 ms, allow up to 120 ms). When a scan resolves to exactly one batch, add it directly and skip the batch popup. |
| 8 | **Medium** | Keyboard flow | `sales_screen.dart:1600-1860`, `1952-2005`, `2272-2330` | The main flow (search → batch → qty → discount → F12) is fully keyboard-driven, with grid navigation and an Enter/Tab handler per field. Good. The risk is dialogs opened with `_showFastDialog` (2120-2170) or `showDialog` with `barrierDismissible: false` (4996) that depend on the dialog's own focus handling. Esc and Enter handling inside every dialog was not exhaustively tested. **(unverified)** | Test once with the keyboard only: Zero Stock (3053), Near Expiry (3033), Expired (3020) and the H1 dialog (4994). Confirm Esc always closes and returns focus to the row that opened them. |
| 9 | **Medium** | Regulatory dialog | `sales_screen.dart:4994-5002` | The Schedule H1 dialog is `barrierDismissible: false` and returns `null` on cancel. That is correct for compliance, but the cancel path at 5005 leaves the cashier without a message that the save was aborted. | Show a short inline notice ("Save cancelled: H1 details needed") and return focus to the grid. |
| 10 | **Medium** | Expiry and stock warnings | `sales_screen.dart:3005-3044`, `3046-3070` | Strong: expired is blocked (with optional PIN override), near-expiry (60 days) asks for confirmation with default focus on the safe option (`initialFocusIdx: 2`), and zero stock shows a dialog with a special-order action. The 60-day threshold is hard-coded. | Move the threshold to settings. Show the days left in the batch popup list as a coloured chip, so the warning is visible before selection. |
| 11 | **Medium** | Legibility | `sales_footer.dart:93, 99, 112, 126, 164, 179`; `sales_totals_panel.dart:75, 86` | The Net Amount number is 22 pt, which is good. But its caption is 10 pt, the action buttons are 11 pt with a two-line label ("NEW\n(F1)"), and footer stat labels are 10 pt. Totals panel text is 11–12 pt. On a 15-hour shift at arm's length this is small. `sales_screen.dart` also has 134 uses of font sizes 8–11. | Raise captions and button labels to at least 12 pt. Raise Grand Total to 28–32 pt. Add a "Balance Return" figure at the same weight as the Grand Total, since it is what the cashier says out loud. |
| 12 | **Medium** | Sync status | `sales_screen.dart:8425-8494` | The sync chip is a good design: Queue pending (amber), Syncing % (blue), Parity OK (green), Offline "SQLite Safe" (grey). It does not interrupt billing. Weakness: it is 28 px tall with 10.5 pt text, grey for offline looks similar to idle, and the emoji prefix (`⚡`, `📦`) may render inconsistently on Windows. | Use a stronger colour for offline (orange) and keep the chip visible on every screen, not only Sales. Replace emoji with the icon already present. |
| 13 | **Medium** | Purchase screen keyboard | `purchase_screen.dart:2255-2500` | The key handler covers F1, F2, F4, F6, F7/F10, F12, Esc and Enter/Tab, plus a barcode buffer. It mirrors the sales screen, so the pattern is consistent. A full line-by-line focus trace was not done. **(unverified)** | Run the same keyboard-only test as in #8 on a purchase bill with 10 lines, including batch, expiry (MM/YY) and rate fields. |
| 14 | **Medium** | Damage entry | `damage_entry_screen.dart:433-535`, `664` | Validation uses modal dialogs (empty entry, invalid expiry month, MM/YY format). There is a confirm dialog at 533. Save failures show a "Save Blocked" dialog (648). Reasonable. I did not verify stock-quantity limits or near-expiry hints on this screen. **(unverified)** | Check that damaging more than the batch's available stock is blocked with a clear message. |
| 15 | **Minor polish** | Print queue visibility | `print_spooler_service.dart:42-48` | `queuedJobs`, `failedJobs` and `hasFailedJobs` exist, but nothing in the sales screen shows "1 printing…". The cashier cannot tell if a receipt is still queued. | Add a small printer icon with a count beside the sync chip, driven by `PrintSpoolerService.instance`. |
| 16 | **Minor polish** | Retry timing | `print_spooler_service.dart:120-123` | Retries wait 500 ms and then 1000 ms. Three attempts finish in about 1.5 s, which is too short for a printer that is out of paper or powered off. | Leave three quick attempts, then park the job in the failed list (already done). No change needed beyond the UI in #3. |
| 17 | **Minor polish** | Button placement | `sales_footer.dart:112, 126` | "NEW (F1)" and "PRINT & SAVE (F12)" sit in the footer at the same size. The primary action is not visually dominant. | Make PRINT & SAVE larger and filled; keep NEW as an outlined button. |
| 18 | **Minor polish** | Text clipping | `sales_screen.dart` (column widths persisted at ~220) | Column widths are user-resizable and saved, which helps. Long product names may still clip in narrow columns. **(unverified)** | Add a tooltip with the full product name on the item cell. |

---

## 2. What is already good (keep as is)

- Short debouncers: 100 ms search, 80 ms barcode, 50 ms footer (`sales_screen.dart:300-304`).
- Re-entrancy guard on save: `_isSaving` / `_isLoading` (4929), so double Enter cannot create duplicate bills.
- Expired stock is hard-blocked with an optional supervisor PIN (3005-3028).
- Near-expiry and zero-stock dialogs default focus to the safe choice (3037, 3057).
- Schedule H1/X/Narcotic compliance dialog is mandatory and not dismissable by clicking outside (4985-5002).
- Clinical interaction screening runs before save (5035).
- Printing can be queued in the background with retry and a dead-letter list (`print_spooler_service.dart`), so a slow printer does not block the next bill when `handleBackgroundPrint` is used.
- The sync chip shows four distinct states and never blocks billing.

---

## 3. Suggested order of work

1. Below-cost / loss-sale warning (#1).
2. Make F12 use the spooled direct-print path, not the OS print dialog (#2).
3. Move the print-failure alert to the shell, with a persistent badge (#3, #15).
4. Enlarge Grand Total, Balance Return and footer captions (#11, #17).
5. Show default Patient/Doctor values in the header (#5).
6. Keyboard-only and real-scanner test pass for items marked unverified (#7, #8, #13, #14, #18).
