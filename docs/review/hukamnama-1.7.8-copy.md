# Owner review: Hukamnama 1.7.8 — new English copy (never a dead end; notifications offered)

Status: **signed 2026-12-04 by the owner as reviewer of record** (§4). This sheet was prepared by an
engineer so the owner could see every new reader-facing English string of the 1.7.8 Hukamnama change
in one place. Practice and rules are those of `docs/review/g3-hukamnama.md` (R1–R8, signed
2026-11-25); that review is unchanged and stays signed.

## 1. Why these strings exist

A reader who installed 1.7.7 opened the card in the morning (Australia) and got "Not yet
published" with nothing to read. Between Amritsar midnight and the service publishing (about six
hours a day) and on a day that was never published (29 Nov), 1.7.7 had nothing to show unless an
earlier day was already stored. 1.7.8 shows the latest published Hukamnama under **its own date**
and says that today's is not out yet; a missed day says so plainly; and the card and the sheet
offer the daily notification, which was only reachable under More → Nitnem → Reminders.

No Gurmukhi is reviewed here. Every verse is the corpus text, proven on the device by
`range_sha256` before it is shown, and cited by Ang (unchanged code path). An earlier day is
**never** called today's (I1).

**How to record a decision.** For each item: **OK**, **Change** (give the wording), **Remove**, or
**Ask**. "Leave it" is a complete answer.

## 2. Strings

Files are `ios/App/…`. Interpolations are shown as code. The strings live in one place,
`Sources/Data/HukamnamaHome.swift` (`HukamnamaGapCopy`), so a change is one edit.

### 2.1 Sheet: an earlier day shown while today's isn't out

| # | String | When | Pre-review note |
|---|---|---|---|
| L1 | `` Today's Hukamnama isn't published yet — usually around `11:00 am` your time. Showing `Wed 2 Dec · Amritsar`. `` | Card or the "latest" sheet opened before today's is published (pending), up to 14:00 IST. Shown above the earlier day's title, date, citation and verses. | The time is the existing estimate (same as the card subtitle and Reminders R-5). The date is the shown day's own Amritsar label (N2). |
| L2 | `` Delayed today — it will appear here once it has been checked. Showing `Wed 2 Dec · Amritsar`. `` | Today's is held for a check, or it is past 14:00 IST with nothing new. | Reuses the card's "Delayed today" wording (C4) so the card and the sheet agree. |

### 2.2 Sheet: a day that was never published

| # | String | When | Pre-review note |
|---|---|---|---|
| M1 | Title: `No Hukamnama was published for this date` / body: the date (`Sun 29 Nov · Amritsar`) | A link or notification opens a PAST date the service never published (e.g. 29 Nov 2026, SGPC's page arrived in a legacy font). | Replaces "Not yet published", which was wrong for a past day. Distinct from the existing S11 "No Hukamnama for this date" (the service has no record at all). Is "was published" right, given that the Hukamnama was of course read at Sri Harmandir Sahib that day and only *our* service did not publish it? An alternative: `This day's Hukamnama isn't available here`. |
| M2 | Button: `Read the latest Hukamnama` | Under M1. Opens the latest sheet (today's if out, else L1/L2). | |

### 2.3 "Get it each morning" (card and sheet)

Shown under the Nitnem card, at the end of the sheet (below the source credit), and under the
"Not yet published" / "Delayed today" message screens. Hidden while the reader already has it on.

| # | String | When | Pre-review note |
|---|---|---|---|
| G1 | Button: `Get it each morning` (bell icon) | Notifications not on. One tap asks iOS for permission (the system prompt) and registers, exactly as the Reminders toggle does. | "Each morning" is true in Amritsar and Australia; in North America it arrives the previous afternoon (about 4 pm in Vancouver). Alternatives: `Notify me each day`, `Get the daily Hukamnama`. |
| G2 | Under G1: `Sends this device's notification token to Algorythmos to deliver it. Turn it off any time in More → Nitnem → Reminders.` | Always under G1. | **Also G4 (privacy).** A shortened form of the Reminders footer R-8, so the disclosure is where the switch is. **It names only the token**, but turning it on here sends exactly what the Reminders toggle sends: the token, the delivery mode (and the schedule, for "At a time I choose"; the default from here is "As soon as it's published") and the edition of the text the app holds — the three items the privacy policy lists. R-8 names "token and your chosen time". The privacy policy screen already covers turning it on from anywhere ("If you turn it on…"); no policy change. Please confirm the short form is enough, or ask for the full R-8 text here. |
| G3 | `Notifications are turned off for Gurbani Soul in iOS Settings.` + link `Turn on in Settings` | After iOS refuses (permission denied). | Same sentence as R-6; the link wording is new (`Open Settings` in Reminders). Make them the same? |
| G4 | After turning it on here, the existing status line, e.g. `Today's arrives as soon as it's published.` / `Today's Hukamnama is already out — open it from the Nitnem page. Notifications start tomorrow.` | Right after G1 succeeds. | *Existing* strings R-13/R-15 (`HukamnamaDeliveryCopy`), reused unchanged. |
| G5 | `Couldn't turn on. Try again.` | Registration failed. | *Existing* R-7, reused unchanged. |

### 2.4 Behaviour to confirm (no new words)

| # | Behaviour | Pre-review note |
|---|---|---|
| B1 | Before today's is out, tapping the card opens the **latest** sheet (L1), which turns into today's the moment it is published. In 1.7.7 it opened the previous day's sheet directly (no note), or a dead end on a fresh install. | The card subtitle is unchanged: `Not yet published · usually around … your time`. |
| B2 | Offline with nothing known about today: the stored earlier day is shown with its date and **no** L1 note (we cannot say whether today's is out). Same as 1.7.7. | |
| B3 | The permission prompt is now reachable from the card and the sheet, not only from Reminders — still only after the reader taps G1. | The App Review notes for 1.7.7 described the Reminders path; worth one line in 1.7.8's notes. |

### 2.5 App Store "What's New" for 1.7.8 (draft)

Covers everything since 1.7.7. Goes into `docs/ios/whats-new/1.7.8.md` and the listing's What's
New section in the release PR, once approved here.

```text
The Hukamnama from Sri Harmandir Sahib is now always there to read.

• Before today's Hukamnama is published, the Nitnem page shows the most recent one, with its own date, and says when today's usually arrives.
• Turn on the daily notification straight from the Hukamnama card or page.

The text of Sri Guru Granth Sahib Ji is unchanged.
```

| # | Pre-review note |
|---|---|
| WN1 | "Now always there to read" is true whenever any day has been published and the phone was online once. Offline on a brand-new install it still says "Connect to the internet". Change to a softer opener if preferred, e.g. `Reading the Hukamnama from Sri Harmandir Sahib is easier.` |

## 3. Accessibility identifiers (UI tests; existing ids unchanged)

`hukamnamaShowingLatest` (L1/L2) · `hukamnamaMissedDay` (M1) · `hukamnamaMissedDayLatest` (M2) ·
`hukamnamaNotifyButton` (G1) · `hukamnamaNotifyDenied` / `hukamnamaNotifySettings` (G3) ·
`hukamnamaNotifyStatus` (G4) · `hukamnamaNotifyMessage` (G5).

## 4. Sign-off (owner only)

Decisions as relayed by the owner in the session of 2026-12-04:

```
L1: OK
L2: OK
M1: OK   (sent as "pk"; read as OK — "No Hukamnama was published for this date" stays)
M2: OK
G1: OK   ("Get it each morning" stays)
G2: OK   (short disclosure stays; the full R-8 text is not added)
G3: OK   ("Turn on in Settings" stays)
B1–B3: OK
WN1: OK  (What's New draft in §2.5 stays as written)
Reviewer: Sam Kalaliya (owner, Algorythmos Pty Ltd; reviewer of record by the owner's decision)
Date: 2026-12-04
REVIEWED: true
```

Every item is OK as written, so no string changes and no change commit. The What's New text in §2.5
goes into `docs/ios/whats-new/1.7.8.md` with the 1.7.8 release PR.
