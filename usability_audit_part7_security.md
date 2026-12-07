# Audit – Part 7: Data Safety and Security

Read-only review of how the software protects money, patient data and the shop's computers. No code was changed. No secret value is repeated in this report; each one is named by file and line only.
Line numbers are from the working tree at version 4.6.2.

**Read in depth:** `security_crypto.dart`, the PIN dialog and PIN/toggle code (`pharmacy_provider.dart:17024-17120`), the update checker (`update_checker_service.dart:95-145`, `640-670`, `745-806`), the crash reporter (`remote_logger_service.dart:150-236`), the Google sign-in constants (`desktop_google_auth_service.dart:26-42`), the embedded Supabase setup script (`supabase_sync_service.dart:8846-8865`), and `setup_supabase_v3.4.4_update.sql:20-37`. I also searched the whole `lib/` folder for key-like strings and for secure-storage or encryption packages, and checked which secret-like files Git tracks (none).
**Not covered (marked "unverified"):** the Supabase dashboard itself (I cannot read it; the last state you showed me was 38 open policies), the rest of the SQL scripts line by line, Windows file permissions on a counter PC, and any penetration testing.
**Not legal advice:** the patient-data points below are code observations; check data-protection obligations with a professional.

---

## A. What is already good (keep)

- **PIN storage is properly built.** PINs are hashed with PBKDF2-SHA256, 120,000 rounds, a random 16-byte salt per PIN, and compared in constant time (`security_crypto.dart:7-38`, `60-67`). An old fixed-salt hash is upgraded to the new format the first time that PIN is used (`pharmacy_provider.dart:17075-17084`), and the plain old password is deleted (`17047-17051`).
- **If no Master PIN is set, protected actions are refused**, not allowed (`pin_unlock_dialog.dart:16-48`).
- **Logs hide secrets**: passwords, tokens, API keys and bearer values are masked before they are written (`app_logger.dart:164-170`).
- **No secret files are in Git.** No `.env`, key, certificate or credentials file is tracked.
- **Backups are consistent snapshots** (`VACUUM INTO`) and can be mirrored to a USB drive.
- **Previous-day edit lock is on by default** (`pharmacy_provider.dart:17028`), as are PIN checks for adding stock-check agents and admin stock adjustment (`17034-17035`).
- **The per-counter Supabase sign-in and the lock-down script are written** (`supabase_auth_service.dart`, `supabase_security_hardening.sql`); they are not rolled out yet.

---

## B. Findings (prioritized)

### Critical

| # | Where | Finding | Fix |
|---|-------|---------|-----|
| 1 | `update_checker_service.dart:118-135`, `640-670`, `753-770`; `setup_supabase_v3.4.4_update.sql:29-35` | **Anyone who has the public Supabase key could push a program to every counter.** The update check reads a table (`app_versions`) in Supabase, including a `download_url` column. That table has a policy "Allow All app_versions" for everyone and `GRANT ALL` to the public role, so the key that ships inside the app can edit it. The app downloads the zip from whatever URL the row holds, unpacks it, and prefers the `updater.exe` *inside the downloaded package* (`754-755`), then runs it. There is no hash, signature or web-address check anywhere in the file. The user must click the Update button, but a "CRITICAL SOFTWARE UPDATE REQUIRED" dialog whose text also comes from the table (`273-289`) can be made to look official. Result: remote code execution on every pharmacy PC. | (a) Make `app_versions` read-only for the public role (policy `FOR SELECT` only, no write grant). (b) In the app, accept only `https://github.com/jiyadpn0/...` release URLs and verify a SHA-256 (and ideally a signature) published with each release before running anything. (c) Never run an `updater.exe` taken from the download; use the one already installed. |
| 2 | Supabase project (dashboard state); `supabase_sync_service.dart:8846-8862`; 12+ SQL scripts in `lib/database/` | **The cloud database is open to anyone with the public key.** The last state you showed me was 38 open "Allow All" policies. The same open setup is also written into the app itself as an embedded setup script (`8851-8862`: a policy of `USING (true)` on every table plus `GRANT ALL` to the public role) and into the bootstrap scripts, so running any of them again, including a "repair/setup" action in the app, silently undoes a lock-down. The key is in the source code (`server_config_service.dart:49-50`), and the updates feature suggests the repository is public (see #6). Every PIN, lock and warning in the program runs on the PC, so someone talking to the database directly bypasses all of them: read patients and prescriptions, change sales, stock or update rows. | Follow the plan already prepared: create one Supabase Auth user per counter with the branch in its token, sign each counter in with 4.6.2's new sign-in, then drop the "Allow All Access" policies and revoke the public role. **At the same time**, change the embedded script and the bootstrap scripts so they cannot recreate the open policies. |

### High

| # | Where | Finding | Fix |
|---|-------|---------|-----|
| 3 | `desktop_google_auth_service.dart:28-35` | **Gmail sign-in client ID and secret are in the source.** They are written as number lists (`String.fromCharCodes`), which hides them from a casual search but not from anyone who reads the file. If the repository is public (see #6) the secret is public. Google treats desktop-app secrets as non-confidential, but a leaked secret still lets others impersonate your application. | Rotate the secret in Google Cloud Console, keep it out of Git (build-time define or a file that is not committed), and prefer the PKCE-only flow, which does not need a secret. |
| 4 | `remote_logger_service.dart:168-231`, `173` | **Crash reports go to GitHub Issues with the error text, the stack trace and a trail of the user's recent actions.** If the repository is public, the issue list is public. Error text can include entry numbers, patient or supplier names, product names or database messages. The optional GitHub token is stored as plain text in the settings file (`github_token`, `173`). | Send reports to a private place (a private repo or your own table), strip names and numbers, and store the token in the Windows credential store. |
| 5 | `pharmacy_provider.dart:17075-17077`, `pin_unlock_dialog.dart:88-97` | **There is no limit on wrong PIN guesses.** The dialog says "Incorrect password" and clears the box, with no counter, delay or lock-out. A 4-digit PIN has only 10,000 possibilities; the hashing slows each guess a little, but nothing stops a patient person. No minimum PIN length is enforced in the settings screens I searched. | Add 5 attempts then a 5-minute lock-out (logged), and a minimum length of 6. |

### Medium

| # | Where | Finding | Fix |
|---|-------|---------|-----|
| 6 | `update_checker_service.dart:227` | The update check calls the GitHub releases API with no token, which works only for a public repository. So `github.com/jiyadpn0/pharmacy_app` is probably public. **(Please confirm in GitHub settings; I could not check.)** If so, the source, the embedded Supabase key (#2) and the Gmail secret (#3) are readable by anyone. | If it should be private, make it private and serve updates from a separate public releases-only location or your own server. |
| 7 | `pharmacy_provider.dart:17029-17041`, security screens | **Most PIN protections are off by default** (delete sales or purchases, edit rates, stock adjustment, write-off, financial reports, edit master data, database reset and import). A new shop starts with no protection until the owner finds the Security screen. The two stock-check PINs and the previous-day lock are on. (The discount PIN is the opposite problem: see Part 3 #1.) Returns have no PIN setting at all (Part 3 #2). | Ship with sensible protections on (delete, write-off, rates, reports, database reset), and add a first-run "Set Master PIN" step. |
| 8 | `pharmacy_provider.dart:17044-17070`; `supabase_auth_service.dart:25`; `gmail_service.dart:57-66` | **All secrets sit in one plain settings file** per Windows user: the PIN hash, every on/off switch, the counter's Supabase sign-in password (plain text), the Gmail refresh token and the GitHub token. Anyone who can open that file (another Windows user with access, a backup copy, malware) can replace the PIN hash with their own, switch off every PIN requirement, or use the tokens. | Move passwords and tokens to the Windows credential store (the `flutter_secure_storage` package is not currently used). Keep the PIN hash and switches in the encrypted store or sign them. |
| 9 | `backup_service.dart:134-148` | **Backups are plain copies of the full database** (patients, doctors, prescriptions, sales, Schedule H1 register) in the Documents folder and on the USB mirror. No password or encryption. A lost or stolen USB stick exposes everything. The live database file is also unencrypted (no SQLCipher in `pubspec.yaml`). | Encrypt backups (AES with a key kept in the Windows credential store, or a password asked at backup time), and consider an encrypted live database. |
| 10 | `pharmacy_provider.dart:17110-17118` | **The audit log records everyone as "Admin".** `logAudit` stores `user_role: 'Admin'` and defaults the user to "Admin". For deleted bills, rate changes and write-offs the log cannot say which person did it. **(unverified: some callers may pass a name, but the role is fixed.)** | Record the signed-in staff member or at least the counter's terminal ID, and require a staff selection for audited actions. |
| 11 | `lan_sync_service.dart:319-326` | LAN messages are accepted from any device with no secret, and a reset-lock message sets its own duration with no maximum (also in Part 5 #6). | Shared secret in each packet and a capped lock time. |
| 12 | `pharmacy_provider.dart:1509-1511`, `2318` | Placeholder or sample data is built into the program: a default GSTIN (`32AAAAA0000A1Z5`) and phone, and a sample supplier entry with real-looking licence and GST numbers (`2318`). A real shop that forgets to overwrite them prints a wrong GSTIN on bills. | Leave company fields blank until set, and refuse to print a tax bill without a valid GSTIN. |

### Minor

| # | Where | Finding | Fix |
|---|-------|---------|-----|
| 13 | `server_settings_screen.dart:1477` | Only a hint text that looks like a key. It is not a real secret. | None. |
| 14 | `security_crypto.dart:6`, `21-24` | The old fixed-salt PIN format (and its fixed salt string) is still accepted until each PIN is next used. | Remove after all counters have logged in once, or force a PIN reset. |
| 15 | `pharmacy_provider.dart:17088-17094` | The "admin session" stays valid for 5 minutes after a correct PIN, on whatever screen. A cashier stepping away in that window leaves the counter unlocked for any protected action. | Make it per-action, or shorten it and show a visible "Admin unlocked – 4:32" indicator with a lock button. |

---

## C. The chain that matters most

1. The public key is in the source (`server_config_service.dart:49-50`), and the repository is probably public (#6).
2. The database accepts that key for reading and writing everything (#2).
3. The update table can be written the same way, and the app then downloads and runs what it points to (#1).

So today, anyone who finds the repository could read your patients' data, change your sales or stock, and push software onto your counters. None of that requires hacking skill. Closing #2 and #1 together removes the chain; closing only one leaves a smaller but real hole.

---

## D. Suggested order of work

1. **Wait for the two-PC entry-number test to pass**, then roll out the Supabase lock-down (#2). Do it in this order: create the Auth users, sign every counter in with 4.6.2, check each counter can save, then drop the open policies and revoke the public role. Remove the open-policy code from the embedded script and the bootstrap scripts first, so nothing recreates it.
2. **Close the update path (#1):** read-only `app_versions`, an allowed-address check, and a checksum before anything is run. This can ship in the same release as the lock-down.
3. **Rotate the Google secret (#3) and decide whether the repository should be private (#6).**
4. **PIN lock-out and a minimum length (#5)**, sensible default protections (#7), and return PINs (Part 3 #2).
5. **Move tokens and passwords into the Windows credential store (#8)**, then **encrypt backups (#9)**.
6. **Move crash reports somewhere private and strip personal data (#4).**
7. **Staff names in the audit log (#10)**, LAN secret (#11), placeholder data (#12), and the minor items.

---

## E. Where the audit stands

Parts 1 to 5 and 7 are done: sales, purchase, stock and returns, printing, sync, security. Part 6 (visual design and legibility for long shifts) is not done.
