# Owner review: Hukamnama recording — new English copy

Status: **not signed**. Every new reader-facing string of the player, its bar and the lock screen.
Same practice as `docs/review/hukamnama-calendar-copy.md`. No Gurmukhi is reviewed here.

**How to record a decision.** For each item: **OK**, **Change** (give the wording), **Remove**, or **Ask**.

## 1. Strings

All in `ios/App/Sources/Data/HukamnamaRecording.swift` (`HukamnamaAudioCopy`).

| # | String | Where |
|---|---|---|
| A1 | `Recording: SGPC, Sri Amritsar` | Under the player, and on the lock screen. The app proves the verses line by line but cannot prove a recording, so it says whose it is. |
| A2 | `Audio not available yet` | Today, before the recording has arrived. |
| A3 | `No recording for this date` | An earlier day without one. Every day says this while the service's switch is off. |
| A4 | `Connect to the internet to listen` + `Try again` | The day's record could not be read. |
| A5 | `Couldn't play the recording` + `Try again` | It failed, or no sound came for 20 seconds. Trying again goes on from the same place. |
| A6 | `Hukamnama · Sri Harmandir Sahib` with `Thu 24 Dec · Ang 733` | The bar above the tabs, and the lock screen. |
| A7 | `Play the Hukamnama recording` · `Pause` · `Back 15 seconds` · `Forward 15 seconds` · `Position` · `Loading` · `Open this Hukamnama` · `Stop and close the player` | VoiceOver names. |

## 2. Behaviour to confirm

| # | Behaviour |
|---|---|
| C1 | Nothing plays or downloads before Play is tapped, and it never goes on to another day by itself. |
| C2 | It plays on when the page is closed or the phone locks. A bar above the tabs pauses it or closes it. |
| C3 | It pauses for calls, Siri and unplugged headphones, and starts again after a call only when iOS says so. |
| C4 | There is no speed control. |

## 3. Privacy and App Store text (G4)

- **P2**, added to the in-app policy: "The Hukamnama page also asks our service which dates it has, and
  for the date you choose. If you tap Play, SGPC's recording is streamed from our service, not from SGPC.
  Nothing is downloaded before you tap Play. These requests carry no account, no notification token and
  nothing about you." This replaces P1 of the calendar sheet. **The website's policy needs the same
  sentences, in English, Punjabi and French, before this ships**: the two must say the same.
  To be exact about it: iOS adds its own technical details to a media request (the system version and a
  random number for that playback). Neither is tied to the reader.
- **P3**, added to the App Store description: "Choose any day from the calendar, and listen to SGPC's
  recording of it. It keeps playing when the phone is locked."
- **P4**, App Review notes: where to find the player, and that the background mode is only for it. To stay
  under Apple's 4,000 characters, the line naming the two typefaces was removed from the notes, and the
  Hukamnama paragraph was shortened.

## 4. Sign-off (owner only)

```
A1–A7:
C1–C4:
P2–P4:
Reviewer:
Date:
REVIEWED: false
```
