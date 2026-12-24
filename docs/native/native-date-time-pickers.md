# Native date and time fields

The Debug QA date-time fixture exercises four fields in a
synthetic Los Angeles ledger. Its reference instant is March 10, 2026 at 06:30
UTC, which is March 9 at 23:30 in the ledger. The examples share the date and
time format, locale, theme and accent of the app.

| Field | Binding | Calendar and commits |
| --- | --- | --- |
| `LedgerDateField` | `Date` or `Date?` carrying a civil day | Pass `dates`, `clock` and `strings`. Required dates take a closed bound. Optional dates can have one-sided bounds and `allowsClear`. Use the popover in forms. Use `.inlineCalendar` in an existing panel that owns its date draft and confirmation. |
| `LedgerDateRangePicker` | `LedgerDayRange?` | Pass `dates` and an explicit `referenceDay` from the ledger context. Choose the start and end independently to form an inclusive range. The same day can be both endpoints. Apply is disabled while the end precedes the start. Apply commits the range and any selected preset. Cancel, Escape and outside dismissal discard the draft. Clear commits an empty range when enabled. |
| `LedgerLocalTimeField` | `LedgerLocalTime` | Pass `strings` and choose `.minute` or `.second` for the displayed time precision. The field renders a unified form picker button that opens the shared clock dial for hours, minutes and seconds, following the app's 12-hour or 24-hour format. |
| `LedgerDateTimeField` | `Date` or `Date?` as an absolute instant | Pass the ledger calendar, `clock`, `strings`, precision and any instant bounds. Its popover edits day and wall time together. The dial applies to the popover's draft. The combined Apply requires one valid instant inside the bounds. For optional instants, enable Clear when the user can return to the default. Existing matching instants can be retained, including a known side of a daylight-saving overlap. An edited ambiguous or missing time requires a different wall time. |

Use the existing `LedgerCalendar` everywhere a date represents a day. An
already civil date, such as a market trading day, can use the caller's neutral
calendar to carry the supplied label through the editor. Construct that carrier
from the civil label using `dates.day(label)` and extract the label using
`dates.label(day)`. The ledger zone and clock determine business boundaries and
the latest selectable day. Treat any boundary labels supplied by Go as civil
dates. A time of day has no zone by itself.

Every user-editable date or time uses one of these four components. Choose the
binding that matches the business field. Two independent days, such as a
product start and maturity, use two single-day fields. The range component
edits an inclusive query interval. Use the combined field when one Apply
commits an instant. Keep raw native picker controls, input parsing and any
AppKit/SwiftUI interop for the controls inside the shared implementations.

Ordinary and investment entries use a single-day field and a shared seconds
field. Manual edits send the existing civil-date and `HH:mm:ss` fields in the
ledger zone. Untouched defaults, Use the current time and historical corrections
retain the existing exact-instant path. Go remains authoritative for validating
and saving the request, including DST and the effective-time boundary.

Every wall-time field renders a unified picker button that opens the clock dial.
Click the hour, minute or second in the heading to switch the dial directly.
Click or release a drag on an hour to advance to minutes. Confirm a minute the
same way to advance to seconds, including when choosing the current minute.
With the dial focused, arrows adjust the current value. Press Return or Space
to confirm that value. The seconds dial accepts 00–59 and stays open after
selection. Apply commits the dial draft, and applying before editing seconds
keeps the stored second.

Cancel and Escape discard the dial draft. Outside dismissal discards
uncommitted edits in the popover. In a combined field, dial Apply updates the
wall time in the existing date and time draft. Use the combined Apply to
validate and commit the instant in the ledger's time zone. The original
fractional second carries through date, hour and minute edits. Explicitly
editing the second uses the selected whole second.

The first-launch history date derives today from the selected new ledger zone.
It carries the chosen date label across zone changes and sends it with that zone.
Go sets the history origin to local midnight on ordinary dates. Its existing
civil-day rule uses the first valid instant on a day with skipped midnight and
rejects an entirely skipped day.

Existing range callers keep their declared presets, period-width shifts, allowed
days and inclusive limit. Quick presets appear above the calendars, with
additional presets in the overflow menu when space is limited. The standard
choices are the last 7 and 30 days, this month, last month and year to date.
Where a caller supplies its own preset catalog, the picker uses that catalog.
Closed-day analysis also offers the standard choices through its last closed
ledger day. History and analysis bounds and inclusive limits apply before a
shortcut is shown. Choosing a shortcut updates the draft and its highlight.

The range editor has separate month and year controls for each endpoint. Use
Return to jump to the entered year. Month and year navigation changes the
calendar page. The Start date and End date buttons at the top mark the active
endpoint and switch calendars in a narrow window. Each calendar remembers
its page. Hover or move with the arrow keys to preview a valid range, then
click or press Return or Space to set that endpoint. Confirming Start moves to
End. When the current end is valid with the new start, it stays selected.
Otherwise the new start anchors a fresh range and the End calendar opens
on that day. Apply becomes available after a valid end is confirmed. A
reversed or oversized end selection shows an error and preserves the start.
The date fields accept the app's date format and `YYYY-MM-DD`. The footer shows both draft
dates and the inclusive count in the caller's civil calendar. Apply commits
the validated range.

Chart range triggers use their intrinsic width. Overview, Wealth History,
Investment Portfolio and Market History place them at the trailing edge of the
chart header. When the title and trigger need more room, the trigger stays
trailing-aligned on a second line. The Ledger Activity filter expands when editing dates in a wide window.

Glass date and time entries use `LedgerPickerTrigger`. It sizes the native
button to the capsule, centers the icon and title together, and uses the
shared page-action glass for hover and appearance. The overview, wealth trend,
investment portfolio, market history, asset changes and return-analysis ranges
use this trigger, as does the single-day Wealth History toolbar action. The
comparison menu offers several actions and opens the existing inline date
editor for its custom day. Form date and date-time buttons keep their form
appearance. The standalone clock and inline calendar remain direct editors.

## Entry-point audit

| Page or flow | Editable date and time entry points | Audit result and exceptions |
| --- | --- | --- |
| First launch and create ledger | History origin uses `LedgerDateField`. | Existing single-day field. Language and time zone are preferences. Use today derives a civil date from the selected ledger zone. |
| Overview | Net-worth trend uses the glass `LedgerDateRangePicker`. | Existing dual calendars. Quick ranges select presets. Trend hover and drill-down inspect observations. |
| Accounts and account detail | Optional opening day uses `LedgerDateField`. Record actions share the ordinary or investment entry editor. | Existing single-day field. Record actions inherit the dial. Account valuation dates and event history are read-only. |
| Account products | Start, maturity, paid-through, unlock and receipt override use `LedgerDateField`. Optional transaction time uses `LedgerDateTimeField`. | The combined editor gains the dial for product openings and lifecycle transactions. Terms are independent dates with their own bounds. Empty transaction time uses the Go default. Settlement days and day-count basis describe durations or calculation policy. |
| Account reconciliation | Evidence uses `LedgerDateField` with optional second-precision `LedgerLocalTimeField`. | The evidence field gains the dial. Go resolves the ledger-local day and optional time. Run state, linked facts and history retain their existing dates. |
| Ledger Activity | The filter panel embeds `LedgerDateRangePicker`. Record and repeat use `LedgerDateField` and `LedgerLocalTimeField`. | Existing dual calendars. Range Apply updates the filter draft, and filter Apply commits the full query. The existing Money In dial now also appears in other editable posting forms and repeat. Corrections display the original instant. Use current time keeps the exact-instant action. |
| Investments | Buy, sell, dividend, existing position, transfer and adjust share `LedgerDateField` and second-precision `LedgerLocalTimeField`. Portfolio uses the glass `LedgerDateRangePicker`. | Investment entry gains the dial. The portfolio interval already uses dual calendars. Corrections show the original instant. Instrument closure uses a single-day field. Price history choices are fixed chart presets and quotes and trades in history are read-only. |
| Wealth History | Valuation and comparison panels use `LedgerDateField`. Trend uses the glass `LedgerDateRangePicker`. | Existing dual calendars for trends. Each snapshot uses its own single-day selection. Previous/next day, first, month-end, latest and Today are navigation or fixed actions. |
| Wealth Reports | Batch recalculation since a date uses `LedgerDateField`; batch period selection uses `LedgerDateRangePicker`. | Single-day field for earliest effective date and dual calendars for custom report ranges. Period navigation and week-start preferences remain distinct. |
| Asset Changes and Return Analysis | Custom periods use the glass `LedgerDateRangePicker` through `ClosedLedgerPeriodControl`. | Existing dual calendars. Presets, granularity, calendar paging, day details and Use this period act on predefined periods or existing results. |
| Maintenance and Market Data | Market History custom range uses the glass `LedgerDateRangePicker`. Optional manual instrument quote and FX day use `LedgerDateField`. | Existing dual calendars and single-day fields. Provider days retain their market semantics. Repair and snapshot review show dates from a plan or incoming route. |
| Tasks and checks | Pausing a review until a date uses `LedgerDateField`. Reconciliation evidence uses the shared workbench. | Existing single-day field. Review rule timezone and day counts describe the rule. Upcoming events show computed dates. |
| Directory, Settings, Backup and Recovery | No editable civil date, range, wall time or instant. | Date/time format, time zone and week-start are preferences. Backup and diagnostic timestamps are read-only. |
| Debug QA and component catalog | Date/time examples exercise all four fields. The catalog account filter uses `LedgerDateRangePicker`. | Both example time fields inherit the dial. The date-range samples already use dual calendars. Calendar and trend examples browse sample observations. |

The native CI job checks for raw date pickers and clock text fields outside the
shared implementation files. For new custom buttons or menus, review whether
they select a user-entered date or just navigate, apply a preset or show data.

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
  BlissUI writes a range on the second selection or preset. NestSaldo’s existing
  draft requires Apply and uses an explicit ledger context.

The NestSaldo implementation uses original Swift code, the existing
`LedgerCalendar`, native AppKit and SwiftUI controls, and `ThemePalette`.
BlissUI informed interaction design only.

## Mac mini acceptance

Use the branch commit under test and an isolated synthetic fixture. Reuse the
fixed Debug **NestSaldo QA.app**, the single-instance QA lock, a fixed
DerivedData directory and the shared Go build and module caches. For example,
from the repository root use the same path for every case in this run:

```sh
export GOCACHE="$PWD/.build/go-cache" GOMODCACHE="$PWD/.build/go-mod"
export GO_EXECUTABLE="$(command -v go)"
scripts/qa/native-overview-qa-process.swift lock /bin/bash -c '
  set -euo pipefail
  derived="$PWD/.build/native-accounts"
  app="$derived/Build/Products/Debug/NestSaldo QA.app"
  qa_run="$(scripts/qa/native-accounts-qa prepare date-time-pickers activity-funding maintenance-manual wealth-boundary theme-legacy-system)"
  xcodebuild -project macOS/NestSaldo.xcodeproj -scheme "NestSaldo QA" \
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
retest with `NESTSALDO_QA_FIXTURE=dateTime` set for the launcher.
Click **Open test fixture**. Click the standalone seconds field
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
| Range, Escape | Open February 27–March 1. Up previews February 20 as the start. Return sets it and puts focus on the March 1 end. Escape preserves February 27–March 1. |
| Range, Apply | Reopen, select February 20, then select February 21 for the end. Verify the two-day summary and click Apply. The committed range becomes February 20–21. |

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

The suite opens Money In and Buy from Ledger Activity. It saves a Money In
record with second 59, then checks that Buy can apply a time while preserving
its date and seconds. Starting at 23:59:58, the standalone fixture checks
direct heading selection, minute confirmation by pointer and Return, staying
on minutes while using arrows, applying with seconds untouched and cancelling
an edit to 00. The combined fixture checks dial Escape, second 00, the two Apply
steps and the Los Angeles spring DST gap. The Ledger Activity filter test
uses the exposed 7- and 30-day presets and checks that calendar Apply updates
the filter draft and that filter Apply changes the query. Return Analysis
compares the preset end with the fixture's last closed day and rejects the
following day. It also replaces a disjoint range, checks Cancel and Escape
while waiting for the new end, and applies the new range after keyboard
confirmation. The fixture also checks a
multi-year count, an edit to just one endpoint, and one draft across widths.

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

- In the date-time QA fixture, use all four fields in wide and narrow windows. Cover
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
  上午 or 下午. Use the heading and dial to set `00:00:00` and
  `23:59:59`. Check that Space and Return confirm the active dial value, and
  that Apply in seconds mode keeps the opening second when skipped. With
  VoiceOver, check the heading labels, selected mode and dial adjustment.
  In the combined field change March 7 to March 8, 2026 at `02:30:45` in Los
  Angeles and verify Apply
  is disabled. Set November 1, 2026 to `01:30:45` to exercise the overlap.
  Choose a valid wall time and apply, then reopen and cancel an edit.
- Open an account product that posts a transaction and expand Transaction
  Time. Set a date, edit the time with the dial, and apply both drafts. Check
  the civil date and seconds. Reopen to try Clear and cancel the product form.
  In the reconciliation workbench, open an evidence item, enable its optional
  source time, and verify that dial Apply changes the source time while the
  source date stays fixed. Cancel the item form.
- Open ordinary Ledger activity in the funding fixture. Keep an untouched
  default, use the current time, and manually post a past value with nonzero
  seconds on a separate synthetic record. Verify the committed instant and the
  original instant on the correction path. In first launch, choose a new
  ledger zone on the opposite side of midnight from the device, confirm the
  default history date, change the zone with an explicit date, and check the
  resulting origin on reopen.
