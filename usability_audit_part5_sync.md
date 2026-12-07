# Usability Audit – Part 5: Sync and Multi-Terminal Behaviour

Read-only review of what the cashier sees and what happens to a bill when the connection is slow, lost or shared between counters. No code was changed.
Line numbers are from the working tree at version 4.6.2.

**Read in depth:** the connection check and save guard (`server_config_service.dart:640-836`), the save guard helper (`pharmacy_convergence_helper.dart:30-44`), the stock outbox drain and rejection handling (`stock_outbox_service.dart:440-560`), the sync badge and health dialog (`widgets/sync_health_badge.dart`, all), the shell's banners and status bar (`main_shell.dart:740-790`, `1663-1716`, `1778-1860`, `1900-2040`), the LAN message handler (`lan_sync_service.dart:300-370`), the sales sync chip (`sales_screen.dart:8425-8494`, from Part 1), and where each save path sets its re-entrancy flag (`sales_screen.dart:3975-4029`, `4929-4946`).
**Searched but not read in depth (marked "unverified"):** `supabase_sync_service.dart` (8,929 lines), `delta_sync_service.dart` beyond its timers, `supabase_realtime_service.dart`, `discrepancy_audit_service.dart`, `dot-matrix`-style items are covered in Part 4.
Nothing was run with two PCs or with the network switched off.

---

## A. What works well (keep)

- **Sync never interrupts billing with a dialog.** `supabase_sync_service.dart` contains no dialogs or snackbars at all. Background work (delta sync, instant sync after save, outbox drain) pauses while a bill is being saved (`DbHelper.isBillingActive`, `delta_sync_service.dart:85`, `109`, `250`, `353`).
- **There are several status indicators, none of them modal.** A red "server disconnected" banner with a Retry button (`main_shell.dart:1663-1716`), a sync badge with terminal ID, cloud state, latency, a "N queued" counter and a LAN peers count (`sync_health_badge.dart:83-193`), a server pill with colour-coded ping (cyan under 100 ms, amber under 250 ms, orange above, `main_shell.dart:2007-2019`) and an "All Synced / N Unsynced / Syncing (N left)" button (`main_shell.dart:1843-1847`).
- **Server rejections are loud.** If the cloud rejects a stock operation (insufficient stock, race condition), a deep-orange banner appears across the top: "CRITICAL: N stock operation(s) were REJECTED" with a RECONCILE STOCK button (`main_shell.dart:1778-1825`), and the local stock is refreshed from the cloud automatically (`stock_outbox_service.dart:540-541`).
- **Retry behaviour is sensible.** The outbox backs off exponentially (up to 5 minutes), honours HTTP 429 rate limits, reclaims jobs stuck in flight after a crash, and staggers the drain per terminal (800 ms per terminal number) so several PCs do not hit the server at once (`stock_outbox_service.dart:440-475`). Delta sync uses exponential backoff with jitter (`delta_sync_service.dart:48-51`).
- **The health dialog is useful**: ping test, flush-outbox button, discovered LAN terminals, USB backup status (`sync_health_badge.dart:201-629`).
- **The connection watchdog is quick**: it re-checks every 25 s when connected and every 4 s when disconnected, and runs an immediate catch-up sync on reconnect (`server_config_service.dart:797-813`, `785`).

---

## B. Findings (prioritized)

| # | Priority | Where | Finding | Surgical suggestion |
|---|----------|-------|---------|---------------------|
| 1 | **High** | `main_shell.dart:1672-1674`; `sales_screen.dart:8452-8457`; `server_config_service.dart:727-733`; `sync_health_badge.dart:437-459` | **The offline wording contradicts what the program does.** Saves now need a live server (online-first, `guardOnlineMutation`). But the red banner says "SERVER DISCONNECTED — WORKING IN OFFLINE MODE", the sales chip says "SQLite Safe" with the tooltip "Counter billing continues at 100% speed locally without loss", and the health dialog calls the queue a "TRANSACTIONAL OFFLINE OUTBOX". The same state is called "OFFLINE", "NO INTERNET", "TIMEOUT", "SQLite Safe" and "You're in offline" in five places. A cashier reading the banner believes they can keep billing; the Save then fails with a dialog. (Same root issue as Part 1 #3.) | Pick one plain message for hybrid mode: "NO CONNECTION – You can enter a bill, but it cannot be saved until the connection returns". Use it in the banner, the chip and the tooltip, and rename the "offline outbox". |
| 2 | **High** | `sales_screen.dart:4941-4946`; `3975-4029`; `server_config_service.dart:711-716` | **A slow network can start a save twice.** Every save first probes the server (`verifyLiveConnectionOrWarn`, default timeout 12 s) *before* it sets the saving flag (`_isSaving = true` at 4946) or the dialog flag (`_isDialogOpen = true` at 4029). While the probe is waiting, nothing on screen shows "checking connection", and a second F12/F6 press passes the re-entrancy check, so a second probe and a second payment dialog or save can start. Whether the server's duplicate protection catches it depends on how the idempotency key is built. **(unverified: needs a test with a throttled connection)** | Set the saving flag *before* the probe, show "Checking connection…" in the header, and shorten the probe to about 4 s for a save. |
| 3 | **High** | `main_shell.dart:1795`; `stock_outbox_service.dart:520-541` | **A rejected stock operation does not say which bill.** The banner gives a count and a "Reconcile Stock" button only. The cashier cannot tell which bill, product or counter was rejected, nor what to do about the customer who already has the receipt. There is also no way to dismiss or review the rejection from the banner. **(unverified: whether the unsynced dialog lists the rejected items)** | Make the banner open a list of the rejected operations (bill number, product, requested vs available, terminal, time) with Acknowledge. |
| 4 | **Medium** | `server_config_service.dart:719-743` | The "You're in offline" dialog is a plain `AlertDialog` with one OK button and no keyboard handling of its own; the save is lost and the cashier must press the save key again after reconnecting. The wording "No changes were saved" is good. | Add a "Retry (Enter)" button that re-checks and continues the save automatically when the connection is back; Esc to cancel. |
| 5 | **Medium** | `main_shell.dart:740-790` | The three banners (offline, duplicate terminal, rejected outbox) are placed in the header column, while the content area below is offset by a fixed 92 px ("Reserved space for the Header"). A banner of about 24 px each could overlay the top of the active screen instead of pushing it down. **(unverified: needs a visual check with a banner showing)** | If it does overlap, give the content area a top offset that includes the visible banners. |
| 6 | **Medium** | `lan_sync_service.dart:319-326` | LAN messages are accepted from any device on the network with no sign-in or secret. A `LAN_RESET_LOCK` packet carries its own `duration_seconds` with no maximum, so any machine on the network could silence sync with a terminal for an arbitrarily long time, and other event packets are passed straight to the listeners. | Include a shared secret (for example an HMAC using the branch ID and a key in settings), cap the lock duration at a few minutes, and ignore unknown senders. |
| 7 | **Medium** | `sync_health_badge.dart:132-166`; `sales_screen.dart:8484` | Status text is 9–10.5 pt. The key information the cashier needs ("can I save now?") is not stated; only the cloud icon and ping are shown. | Add one plain word to the badge: "Ready" (green) or "Cannot save" (red). |
| 8 | **Medium** | `main_shell.dart:1696-1701` | The banner's RETRY CONNECTION button calls `connectServer(...)`, which is the full reconnect (credentials, realtime re-subscribe), not the light probe (`checkConnectionNow`). Heavier than needed and slower to give feedback; there is no "trying…" state on the button. | Call `checkConnectionNow()` first and show a spinner on the button. |
| 9 | **Minor** | `main_shell.dart:1922-1932` | The server pill decides between "NO INTERNET", "TIMEOUT" and "OFFLINE" by searching the error message for words such as "socketexception". Messages in another language or a changed wording fall back to "OFFLINE". | Store a simple reason code with the status instead of matching text. |
| 10 | **Minor** | `server_config_service.dart:675`, `716` | When the server answers with an error other than 401/403 (for example 500 or a rate limit), the code falls through to a second probe and may report "offline" although the server responded. | Treat a 5xx or 429 as "server busy" with its own message. |

---

## C. How a save behaves on each network state (from the code)

| Network state | What the cashier sees | What happens |
|---------------|----------------------|--------------|
| Fast and healthy | Save completes in well under a second | Probe, save through the server function, number assigned by the server |
| Slow (1–12 s) | **No indicator** while the probe waits (#2) | A second press may start a second save |
| Server unreachable | "You're in offline" dialog (#4) | Nothing saved; the banner says "WORKING IN OFFLINE MODE" (#1) |
| Server rejects stock (race) | Orange "CRITICAL" banner (#3) | Local stock refreshed from the cloud; the bill is already printed |
| Sync running in the background | Nothing (good) | Pauses while a bill is being saved |

---

## D. Suggested order of work

1. #1: one honest message for "no connection" everywhere (text-only change, big reduction in confusion).
2. #2: set the saving flag before the probe and show "Checking connection…"; test with a throttled network.
3. #3: show which bill was rejected and what to do next.
4. #4 and #8: retry from the dialog and a lighter retry button.
5. #5, #7: check banner overlap visually; add "Ready / Cannot save" to the badge.
6. #6: secure LAN messages (can wait until the cloud security lockdown is done).
7. The minor items.

---

## E. Where the audit stands

Parts 1 to 5 are done: sales, purchase, stock and returns, printing, sync. Remaining from the original plan: visual design and legibility (Part 6) and data safety and security (Part 7).
