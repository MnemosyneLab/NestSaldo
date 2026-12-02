# Native date and time fields

Open **Component Preview → Forms → Date and Time Pickers** for four live examples in a
synthetic Los Angeles ledger. Its reference instant is March 10, 2026 at 06:30
UTC, which is March 9 at 23:30 in the ledger. The examples share the date and
time format, locale, theme and accent of the app.

| Field | Binding | Calendar and commits |
| --- | --- | --- |
| `LedgerDateField` | `Date?` carrying a civil day | Pass `dates`, `clock`, `strings`, and optional `lowerBound` and `upperBound`. A day selection commits immediately. Set `allowsClear` when the form accepts a missing date. |
| `LedgerDateRangePicker` | `LedgerDayRange?` | Pass `dates` and an explicit `referenceDay` from the ledger context. Two selections in a single calendar form a continuous inclusive range. The same day can be both endpoints, and a reverse selection orders the endpoints. Apply commits the range and any selected preset. Cancel, Escape and outside dismissal discard the draft. Clear commits an empty range when enabled. |
| `LedgerLocalTimeField` | `LedgerLocalTime` | Pass `strings` and explicitly choose `.minute` or `.second`. Minutes-only editing preserves the stored second. The native segmented editor follows the app's 12-hour or 24-hour format. |
| `LedgerDateTimeField` | `Date` as an absolute instant | Pass the ledger calendar, `clock`, `strings`, precision and any instant bounds. Its popover edits day and wall time together. Apply requires one valid instant inside the bounds. Existing matching instants can be retained, including a known side of a daylight-saving overlap. An edited ambiguous or missing time requires a different wall time. |

Use the existing `LedgerCalendar` everywhere a date represents a day. An
already civil date, such as a market trading day, can use the caller's neutral
calendar to carry the supplied label through the editor. Construct that carrier
from the civil label using `dates.day(label)` and extract the label using
`dates.label(day)`. The ledger zone and clock determine business boundaries and
the latest selectable day. Treat any boundary labels supplied by Go as civil
dates. A time of day has no zone by itself.

`LedgerCivilDateField` keeps the existing required binding, inline AppKit editor
and accessibility identifier. It provides the calendar alongside the inline
editor. Ordinary Ledger activity uses the shared seconds editor for manual time
and sends the existing civil-date and `HH:mm:ss` fields. Untouched defaults,
Use the current time and a historical correction retain the existing exact-instant
path. Go remains authoritative for validating and saving the request.

The first-launch history date derives today from the selected new ledger zone.
It carries the chosen date label across zone changes and sends it with that zone.
Go sets the history origin to local midnight on ordinary dates. Its existing
civil-day rule uses the first valid instant on a day with skipped midnight and
rejects an entirely skipped day.

Existing range callers keep their declared presets, period-width shifts, allowed
days and inclusive limit. The built-in shortcuts remain the last 7 and 30 days
relative to the call site's reference day.

## Follow-up integration

| Entry point | Follow-up |
| --- | --- |
| `OverviewScreen.swift`, `WealthHistoryScreen.swift`, `ReturnAnalysisScreen.swift`, `AssetChangesScreen.swift`, `LedgerScreen.swift` | The shared range and date components keep their existing call sites. Revisit filter placement, titles and query wiring with the parallel charts and navigation work. |
| `AccountEditor.swift`, `AccountProducts.swift`, `AccountReconciliation.swift`, `AccountsScreen.swift` | Required dates already resolve through the compatibility view. Coordinate any form layout or additional date changes with account work. |
| `InvestmentEntryEditor.swift`, `InvestmentsScreen.swift` | Evaluate replacing the investment time field after the investment form changes land. Keep trade date, market zone and exact execution time semantics in their current workflows. |
| `MaintenanceQuotes.swift` | The custom range and optional market-date routes already reuse the compatible components. Keep the quoted market civil date and existing optional-date toggle when changing this form later. |

## BlissUI reference

BlissUI [2.7.1](https://github.com/portseif/bliss-ui/releases/tag/2.7.1) at
[`049b6a6a1819af84742178ac7f57d3d480fba697`](https://github.com/portseif/bliss-ui/commit/049b6a6a1819af84742178ac7f57d3d480fba697)
was the interaction reference. The pinned [MIT license](https://github.com/portseif/bliss-ui/blob/049b6a6a1819af84742178ac7f57d3d480fba697/LICENSE)
credits Chris Seifert (2026) and covers the reviewed component files.

- [DatePickerField.swift](https://github.com/portseif/bliss-ui/blob/049b6a6a1819af84742178ac7f57d3d480fba697/Sources/BlissUI/Components/Calendar/DatePickerField.swift)
  presents a date popover and optionally adds a time field. The combined UI
  hides seconds.
- [TimeField.swift](https://github.com/portseif/bliss-ui/blob/049b6a6a1819af84742178ac7f57d3d480fba697/Sources/BlissUI/Components/Calendar/TimeField.swift)
  exposes standalone time-only input and has an opt-in seconds option.
- [DateRangePickerField.swift](https://github.com/portseif/bliss-ui/blob/049b6a6a1819af84742178ac7f57d3d480fba697/Sources/BlissUI/Components/Calendar/DateRangePickerField.swift),
  [DateRangeCalendar.swift](https://github.com/portseif/bliss-ui/blob/049b6a6a1819af84742178ac7f57d3d480fba697/Sources/BlissUI/Components/Calendar/DateRangeCalendar.swift),
  [CalendarMonthPanel.swift](https://github.com/portseif/bliss-ui/blob/049b6a6a1819af84742178ac7f57d3d480fba697/Sources/BlissUI/Components/Calendar/CalendarMonthPanel.swift)
  and [CalendarMath.swift](https://github.com/portseif/bliss-ui/blob/049b6a6a1819af84742178ac7f57d3d480fba697/Sources/BlissUI/Components/Calendar/CalendarMath.swift)
  show range gestures, preset handling, month navigation and calendar math.
  BlissUI writes a range on the second selection or preset. Nestworth's existing
  draft requires Apply and uses an explicit ledger context.

The Nestworth implementation uses original Swift code, the existing
`LedgerCalendar`, native AppKit and SwiftUI controls, and `ThemePalette`.
BlissUI informed interaction design only.

## Mac mini acceptance

Use the branch commit under test and an isolated synthetic fixture. Reuse the
fixed Debug **Nestworth QA.app**, the single-instance QA lock, a fixed
DerivedData directory and the shared Go build and module caches. For example,
from the repository root use the same path for every case in this run:

```sh
export GOCACHE="$PWD/.build/go-cache" GOMODCACHE="$PWD/.build/go-mod"
export GO_EXECUTABLE="$(command -v go)"
scripts/qa/native-overview-qa-process.swift lock /bin/bash -c '
  set -euo pipefail
  derived="$PWD/.build/native-accounts"
  app="$derived/Build/Products/Debug/Nestworth QA.app"
  qa_run="$(scripts/qa/native-accounts-qa prepare date-time-pickers activity-funding maintenance-manual wealth-boundary theme-legacy-system)"
  xcodebuild -project macOS/Nestworth.xcodeproj -scheme "Nestworth QA" \
    -configuration Debug -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$derived" build
  scripts/qa/native-accounts-qa run "$app" "$qa_run" \
    complete zh-Hans zh-Hant ja theme-system-light theme-system-dark \
    activity-funding-narrow maintenance-manual wealth-boundary-narrow
'
```

### Manual keyboard focus retest

Build the commit under test into the same fixed QA bundle. In the locked
interactive command above, run only a fresh English `complete` case for this
retest. Open **Component Preview → Forms → Date and Time Pickers** and enter
`Date and Time Pickers` in Catalog search. Click the standalone seconds field
and press Up. Confirm `58 → 59` to establish that the background clock was
receiving keys before the popover opened. Repeat the check before the range
cases and confirm `59 → 00`.

In each open popover, cycle Tab and Shift-Tab across the first and last
available controls. Check that focus stays in the popover. After each close
path below, press Space without clicking or tabbing. The same trigger must
reopen, and the background query and seconds must still match their recorded
values. Close the replay before switching controls.

| Close path | Physical input and expected result |
| --- | --- |
| Single date, Escape | From March 9, return to the active calendar day after the Tab round trip, then press Up. The active day becomes March 2. Escape preserves the committed March 9. |
| Single date, mouse selection | Reopen and click March 10. The popover closes and the selection becomes March 10. |
| Single date, keyboard selection | Reopen on March 10. Up moves to March 3 and Return commits March 3 and closes the popover. |
| Range, Escape | Open February 27–March 1. Up moves from February 27 to February 20. Return puts February 20 in both draft endpoints. Escape preserves February 27–March 1. |
| Range, Apply | Reopen, select February 20 and 21, then click Apply. The popover closes and the committed range becomes February 20–21. |

As a comparison, open the combined field on March 7 at `02:30:45`. Up crosses
into February 28, while Escape preserves the committed date and time. Space
reopens the combined trigger.

For supporting AX evidence, start a passive observer scoped to the verified QA
PID and keep the app frontmost while pressing keys. Sample `AXFocusedWindow`
and `AXFocusedUIElement` with the focused role, identifier, value and parent
chain. Look for `ledger-calendar-active-day` while a calendar day has focus and
the matching `preview-date`, `preview-date-range` or `preview-date-time` after
closing. If AX exposes a container, use the date selected by Return and
the keyboard-only Space reopen to verify the responder handoff. Record
background protection, foreground selection and trigger restoration separately.

### Existing XCUITest regressions

The focused first-open and clock suite uses a fresh complete fixture, the same
fixed DerivedData and the shared Go caches. Use the manual section above for
the current responder retest:

```sh
mkdir -p .local/native-overview
qa_run="$(mktemp -d "$PWD/.local/native-overview/date-time.XXXXXX")"
(cd backend && GOWORK=off "$GO_EXECUTABLE" run -mod=readonly ./cmd/native-overview-qa-seed \
  -dir "$qa_run/complete" -scenario complete) > "$qa_run/complete.json"
scripts/tests/test-native-overview "$qa_run" "$PWD/.build/native-accounts" date-time
```

The focused suite opens each calendar once and checks the initial range
before applying. It saves the 12-hour preference through Settings in a
Simplified Chinese narrow window. It checks the actual time editors and
sends consecutive arrow presses to seconds in the standalone example,
combined example and Ledger form. The latter two edits are cancelled.

It also starts with the standalone seconds field already editing, opens each
date picker, and drives Tab, Shift-Tab, Up and Return from the keyboard.
It verifies the foreground calendar selection, keeps the background seconds
unchanged, and reopens the same trigger directly from the keyboard after
selection or Escape.

The onboarding timezone regression uses the same DerivedData:

```sh
scripts/tests/test-native-onboarding "$PWD/.build/native-accounts" timezone
```

### Broader manual checks

The interactive runner verifies the QA bundle and fixture ownership and asks for
`pass`, `fail`, or `skip` before closing each owned process. Record the commit,
Xcode and macOS versions, ledger and device zones, preferences, relevant
screenshots and resulting values with the runner evidence.

- In Component Preview, use all four fields in wide and narrow windows. Cover
  English and Simplified Chinese in detail, plus Traditional Chinese and
  Japanese labels and weekday headings. Check Light, Dark and both inherited
  System appearances. Tab to the controls, open the popovers from the keyboard,
  move through days with arrow keys, select with Space or Return, and dismiss
  with Escape. While each popover is open, test Tab and Shift-Tab from
  its first and last controls and confirm the underlying form stays unchanged.
  Check that the disabled toggle disables all four fields.
- Open the single date, check that the highlighted current day is March 9 with
  the device in UTC or an equivalent later zone, choose a different month, and
  exercise both bounds and clear. Reopen after clearing and confirm the ledger
  clock still supplies the reference day.
- Select a range that crosses February into March, repeat in reverse, and pick
  one day twice. Use a quick range and adjacent-period arrows, then cancel and
  confirm the saved selection is intact. Repeat with Apply and Clear. In
  Maintenance → Market Data use a custom range and inspect the market date
  before and after changing the device zone.
- Switch the app time format between 12 and 24 hours. Save 12-hour format
  in Simplified Chinese and reopen the QA app. Check both time editors for
  上午 or 下午. Edit seconds around `23:59:58`, including `00:00:00` and
  `23:59:59`, with two Up presses after focusing seconds once. In the combined field
  change March 7 to March 8, 2026 at `02:30:45` in Los Angeles and verify Apply
  is disabled. Set November 1, 2026 to `01:30:45` to exercise the overlap.
  Choose a valid wall time and apply, then reopen and cancel an edit.
- Open ordinary Ledger activity in the funding fixture. Keep an untouched
  default, use the current time, and manually post a past value with nonzero
  seconds on a separate synthetic record. Verify the committed instant and the
  original instant on the correction path. In first launch, choose a new
  ledger zone on the opposite side of midnight from the device, confirm the
  default history date, change the zone with an explicit date, and check the
  resulting origin on reopen.
