# Native date and time fields

The Debug QA date-time fixture exercises four fields in a
synthetic Los Angeles ledger. Its reference instant is March 10, 2026 at 06:30
UTC, which is March 9 at 23:30 in the ledger. The examples share the date and
time format, locale, theme and accent of the app.

| Field | Binding | Calendar and commits |
| --- | --- | --- |
| `LedgerDateField` | `Date` or `Date?` carrying a civil day | Pass `dates`, `clock` and `strings`. Required dates take a closed bound. Optional dates can have one-sided bounds and `allowsClear`. Use the popover in forms. Use `.inlineCalendar` in an existing panel that owns its date draft and confirmation. |
| `LedgerDateRangePicker` | `LedgerDayRange?` | Pass `dates` and an explicit `referenceDay` from the ledger context. Choose the start and end independently to form an inclusive range. The same day can be both endpoints. Apply is disabled while the end precedes the start. Apply commits the range and any selected preset. Cancel, Escape and outside dismissal discard the draft. Clear commits an empty range when enabled. |
| `LedgerLocalTimeField` | `LedgerLocalTime` | Pass `strings` and explicitly choose `.minute` or `.second`. Minutes-only editing preserves the stored second. The native segmented editor follows the app's 12-hour or 24-hour format. |
| `LedgerDateTimeField` | `Date` or `Date?` as an absolute instant | Pass the ledger calendar, `clock`, `strings`, precision and any instant bounds. Its popover edits day and wall time together. Apply requires one valid instant inside the bounds. For optional instants, enable Clear when the user can return to the default. Existing matching instants can be retained, including a known side of a daylight-saving overlap. An edited ambiguous or missing time requires a different wall time. |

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

Pass `.segmentsWithDial` to add a clock button beside the segmented inputs.
Ledger Activity → Record → Money In uses this presentation. The dial's Apply
writes hour and minute to the form draft and preserves its seconds. Cancel,
Escape or clicking outside discards the dial draft. Tab to the dial and use
the arrow keys to adjust the active hour or minute. Use the existing segments
to enter an exact time with the keyboard.

The first-launch history date derives today from the selected new ledger zone.
It carries the chosen date label across zone changes and sends it with that zone.
Go sets the history origin to local midnight on ordinary dates. Its existing
civil-day rule uses the first valid instant on a day with skipped midnight and
rejects an entirely skipped day.

Existing range callers keep their declared presets, period-width shifts, allowed
days and inclusive limit. The built-in shortcuts remain the last 7 and 30 days
relative to the call site's reference day.

The range editor has separate month and year controls for each endpoint. Use
Return to jump to the entered year. Month and year navigation changes the
calendar page. Selecting a day edits that endpoint. Both calendars highlight
the portion of the range visible in their month. On a narrow window or inside
a compact filter, switch between Start date and End date. Each calendar
remembers its page. The date fields accept the app's date format and
`YYYY-MM-DD`. Apply validates the two dates, the allowed bounds and the
inclusive day limit.

Chart range triggers use their intrinsic width. Overview, Wealth History,
Investment Portfolio and Market History place them at the trailing edge of the
chart header. When the title and trigger need more room, the trigger stays
trailing-aligned on a second line. Calendar editors hosted inside a filter keep
the space they need for their month grid.

Glass date and time entries use `LedgerPickerTrigger`. It sizes the native
button to the capsule, centers the icon and title together, and uses the
shared page-action glass for hover and appearance. The overview, wealth trend,
investment portfolio, market history, asset changes and return-analysis ranges
use this trigger, as does the single-day Wealth History toolbar action. The
comparison menu offers several actions and opens the existing inline date
editor for its custom day. Form date and date-time buttons keep their form
appearance. The standalone clock and inline calendar remain direct editors.

## Entry-point audit

| Page or flow | Editable date and time entry points | Existing behavior retained |
| --- | --- | --- |
| First launch and create ledger | History origin uses `LedgerDateField`. | Language and time zone are preferences. Use today derives a civil date from the selected ledger zone. |
| Overview | Net-worth trend interval uses `LedgerDateRangePicker`. | Trend day hover and row drill-down inspect an existing observation. |
| Accounts and account detail | Optional opening day uses `LedgerDateField`. Account transaction and investment actions use the same editors as their own pages. | Opening-day toggle, account valuation/reference dates and event history keep their existing meanings. |
| Account product sheets | Start, maturity, paid-through, unlock and receipt override use `LedgerDateField`. Optional transaction time uses `LedgerDateTimeField` and retains the existing ledger-local day/clock payload. | Required start and optional terms retain their own bounds and empty states. Leaving transaction time empty uses the existing Go default. Settlement days, day-count basis, maturity status and history are duration controls or display. |
| Account reconciliation | Evidence uses `LedgerDateField` with an optional `LedgerLocalTimeField` for a source time. | Go resolves the optional time in the ledger timezone, including seconds. Run state, dates for linked ledger facts and history are supplied by Go. |
| Ledger activity | The filter panel embeds `LedgerDateRangePicker`, then applies the complete filter draft. Record and repeat use `LedgerDateField` and `LedgerLocalTimeField`. Account actions share this form. | Historical corrections keep the original effective instant as read-only. Use current time keeps the exact-instant action. |
| Investment holdings, detail and activity | Buy, sell, dividend, existing position, move and adjust share `LedgerDateField` and the second-precision `LedgerLocalTimeField`. | Historical corrections show the original instant. The price tab's 30-day, 1-year and all-history choices are chart presets. Quotes and trade facts are read-only. |
| Wealth history and comparison | Current selection and comparison panels embed `LedgerDateField` in their existing draft and Done flow. Trend range uses `LedgerDateRangePicker`. | Previous/next, first, month-end, latest and Today are fixed actions. A chart point opens an existing valuation. |
| Asset changes | Custom analysis interval uses `LedgerDateRangePicker`. | Period presets, granularity switches, trend points and the contribution inspector select views or existing observations. |
| Return analysis | Custom analysis interval uses `LedgerDateRangePicker`. | Calendar month/year paging and day inspection browse results. Use this period applies the already displayed Go-defined interval. |
| Data maintenance | Market history custom range uses `LedgerDateRangePicker`. Optional manual instrument quote and FX day use `LedgerDateField`. | Manual dates retain their civil-label contract. Provider market days retain their market semantics. Repair and snapshot review use the dates in their submitted plan or incoming route. |
| Directory, settings, backup and recovery | No editable civil date, range, wall time or instant. | Date/time format, time zone and week-start preferences control representation. Backup and diagnostic timestamps are read-only. |
| Debug QA fixture | Date/time examples exercise all four shared inputs. Account filter demo uses `LedgerDateRangePicker`. | The performance calendar examples display and browse sample observations. |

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
