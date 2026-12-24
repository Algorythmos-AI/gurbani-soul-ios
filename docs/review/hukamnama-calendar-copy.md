# Owner review: Hukamnama calendar — new English copy

Status: **not signed**. This sheet lists every new reader-facing English string of the Hukamnama
calendar and the previous/next arrows, so the owner can see them in one place. Practice and rules are
those of `docs/review/g3-hukamnama.md` (R1–R8). No Gurmukhi is reviewed here: every verse is still the
app's own corpus text, proven on the device by `range_sha256` before it is shown and cited by Ang.

**How to record a decision.** For each item: **OK**, **Change** (give the wording), **Remove**, or
**Ask**. "Leave it" is a complete answer.

## 1. Strings

All in `ios/App/Sources/Data/HukamnamaCalendar.swift` (`HukamnamaCalendarCopy`), so a change is one edit.
Interpolations are shown as code.

| # | String | Where |
|---|---|---|
| K1 | `Choose a date` | Title of the calendar, and VoiceOver's name for the calendar button on the Hukamnama page. |
| K2 | `Latest` | Button in the calendar: back to today's, or the most recent one while today's isn't out. |
| K3 | `Dates are Amritsar dates.` | Under the month. A reader in Toronto or Sydney may be a day away from Amritsar. |
| K4 | `` The first Hukamnama here is from `16 November 2026`. `` | Under the month. The date comes from the service's list. |
| K5 | `Connect to the internet to see every day. The days on this phone still open.` + button `Try again` | The list of days could not be read. |
| K6 | `Previous Hukamnama` / `Next Hukamnama` | VoiceOver names of the two arrows beside the date, followed by the date each goes to. |
| K7 | `Previous month` / `Next month` | VoiceOver names of the calendar's arrows (the same words as Reading journey). |
| K8 | `today` · `not published yet` · `no Hukamnama was published` · `needs an internet connection` · `not available` | Spoken by VoiceOver after a day's full date. |

## 2. Behaviour to confirm (no new words)

| # | Behaviour |
|---|---|
| B1 | The arrows go to the nearest **published** day, stepping over a missed one. The calendar shows the missed day struck through, and it does not open. |
| B2 | A date outside the current Amritsar year is shown with its year: `Thu 31 Dec 2026 · Amritsar`. Dates in the current year look as before. This also applies to the signed 1.7.8 strings L1 and L2, which print the same label. |
| B3 | On the "No Hukamnama …" screens the date now sits between the arrows instead of under the title. |
| B4 | A day that was corrected after the phone kept it is read again; the old range is not shown. |

## 3. Privacy (G4): one decision

The app now also asks our service for the list of published dates when the Hukamnama page opens, and
for the date the reader picks. As before, the request carries no token, no identifier and no cookie.
The policy (the in-app screen and the website, the same text) says the app "asks our Hukamnama service
which shabad is the day's Hukamnama". Proposed wording, to go in with the policy change that names
Cloudflare or with the audio player's:

> … the app asks our Hukamnama service which shabad is the Hukamnama of the day, or of the date you choose.

**P1:** approve this wording before a release that includes the calendar. The policy is not changed by
this pull request.

## 4. Sign-off (owner only)

```
K1–K8:
B1–B4:
P1:
Reviewer:
Date:
REVIEWED: false
```
