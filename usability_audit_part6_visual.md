# Usability Audit – Part 6: Visual design and legibility

Read-only review of `lib/utils/theme_constants.dart` plus a scan of the four main entry screens. Contrast ratios were calculated (WCAG 2.x). No screens were viewed on a real monitor, so spacing, density and how things look at the shop counter are **unverified**.

**Standard used:** text needs 4.5:1 (3:1 only for text of 18 px and above or bold 14 px and above); borders and icons of controls need 3:1.

## A. What is good
- **Main text is excellent.** Light mode: black on off-white is 20:1; navy on white is 17.9:1. Dark mode: white on navy is 17.9:1 and secondary text is 9.9:1.
- **Both themes exist and are defined in one place** (`AppThemeColors`), so one change can fix a colour everywhere.
- **Table rows alternate** (even/odd backgrounds), which helps reading across a long bill.

## B. Findings

| # | Severity | Where | Finding | Fix |
|---|---|---|---|---|
| 1 | **High** | `AppColors.success / warning` | White text on the green button is **2.5:1** and on the amber button **2.2:1**. Green and amber text on white are the same. These colours mark OK, expiry and low-stock states, so the most important messages are the hardest to read. | Darken for text/button use: green `#047857` (5.5:1), amber `#B45309` (5.0:1). Keep the bright shades only for large fills and icons. |
| 2 | **High** | `AppColors.danger / info` | Red `#EF4444` and blue `#3B82F6` on white are 3.8:1 and 3.7:1, readable only at large sizes. White text on a red button (the delete and warning buttons) is the same 3.8:1. | Red `#DC2626` (4.8:1), blue `#2563EB` (5.2:1). |
| 3 | **Medium** | `AppThemeColors.light.border` | The light border is **2.6:1** against white, and the dark border **2.4:1** against the dark background. Input boxes and table lines can be hard to find on a bright counter screen. | Light `#7C8CA3`-range (3:1 or more); dark `#64748B`. |
| 4 | **Medium** | Entry screens | **20 % of text styles are 10 px or smaller** in sales (48 of 236, smallest 8 px) and **22 %** in purchase (32 of 142, smallest 9 px). Small print on a billing grid causes wrong-quantity and wrong-batch errors. | Set a minimum of 11 px for data, 10 px only for hint text. Make the grid text 13 px. |
| 5 | **Medium** | All screens | **167 places use light grey (shade 300 to 500) for text or icons.** Grey 300 to 400 on white is below 3:1. | Use secondary text colour from the theme instead of raw greys. |
| 6 | **Minor** | Status colours in dark mode | Red on the dark surface is 3.9:1; green is fine (5.8:1). The status colours are not mode-aware. | Add light and dark variants to `AppThemeColors`. |
| 7 | **Minor** | Whole app | Colour alone marks some states (red row, green row). About 1 in 12 men cannot tell red from green. | Add a word or icon next to colour-only states (for example "EXPIRED", "LOW"). |

## C. Not checked
- How the screens look at 1366×768 and at 125 % Windows scaling (common on shop PCs).
- Printed output readability (see Part 4).
- A screen-reader pass.

## D. Recommended order
1. #1 and #2 (status colours) in one change to `AppColors`; check dark mode after.
2. #3 (borders).
3. #4 and #5 (font floor and raw greys) screen by screen, starting with Sales and Purchase.
