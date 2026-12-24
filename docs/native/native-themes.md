# Native themes

Native controls and charts use shared SwiftUI theme roles.

## Settings and compatibility

General Settings offers window previews for Light, Dark and System appearance. The System preview shows both appearances. The separate color swatches offer System Default, Blue, Purple, Pink, Red, Orange, Yellow, Green and Gray. Appearance and accent changes apply and persist immediately, using the same preferences as the sidebar. Save and Discard manage the other pending edits.

| Stored accent ID | Presentation |
| --- | --- |
| `system` | System Default follows the macOS control accent for native controls and uses the NestSaldo palette for ordinary chart series. |
| `blue`, `purple`, `pink`, `red`, `orange`, `yellow`, `green`, `gray` | Current presets, in picker order. Swatches use the reference sRGB colors. |
| `indigo`, `lavender`, `warm_copper`, `glacier_blue`, `mint`, `sky`, `peach` | Saved legacy colors retain their IDs and palette. The active legacy color appears under Saved legacy color. |

New configurations and missing theme preferences use System Default and System appearance. Each missing value defaults independently of the other. Restore defaults explicitly returns both preferences to System. Existing saved theme IDs are read as stored, including Indigo and Lavender. The Go settings service retains the same JSON and bridge fields.

## Shared roles

- Native controls consume the selected tint. The system choice inherits the macOS accent.
- The main page background uses the adaptive macOS window background color with a slight darkening across themes.
- Selected rows and chart marks use the shared selection colors. The sidebar and toolbar keep neutral glass and their existing hover, press and selection feedback.
- Ordinary chart series use the theme hue. Categorical charts preserve their labels and use a stable category color tail with light, dark and increased-contrast variants. Text and neutral gridlines use adaptive system colors.
- Gains, losses, warnings and missing observations retain their semantic colors and existing textual labels, signs or symbols. Content uses adaptive system text roles.

The role separation, contrast variants and limited material tint follow [Apple's Color guidance](https://developer.apple.com/design/human-interface-guidelines/color) and [Materials guidance](https://developer.apple.com/design/human-interface-guidelines/materials).

## Targeted QA

Run the headless bridge checks for default, current, legacy and reset theme
preferences:

```sh
scripts/tests/test-native-themes
```

Use the signed fixed NestSaldo QA app and an isolated synthetic ledger. The Ledger page and its detail view exercise focus and controls. The Net Worth trend exercises chart series and axis colors. General Settings covers appearance previews, the accent choices, persisted selection and a saved legacy setting.

The fixed launcher supports process-local inherited Light and Dark for switching explicitly from the opposite mode to System. It also supports an increased-contrast run with named AppKit appearances. Settings, sidebar and content should resolve to the same appearance in the original WindowServer captures. The runner verifies ownership and process exit between runs. Capture logs and preference readbacks accompany the screenshots.
