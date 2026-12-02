# Native themes

Wails applies independent appearance and accent preferences in `frontend/src/hooks/useTheme.ts`. Its chart theme reads separate tokens for ordinary series, labels, gridlines and financial status. The native app keeps that role separation through SwiftUI environment values and system controls.

## Settings and compatibility

General Settings offers window previews for Light, Dark and System appearance. The System preview shows both appearances. The separate color swatches offer System Default, Deep Indigo, Mist Violet, Warm Copper and Glacier Blue. Appearance and accent changes apply and persist immediately, using the same preferences as the sidebar. Save and Discard manage the other pending edits.

| Stored accent ID | Presentation |
| --- | --- |
| `system` | System Default follows the macOS control accent. |
| `indigo` | Deep Indigo retains the existing Indigo preference ID. |
| `lavender` | Mist Violet retains the existing Lavender preference ID. |
| `warm_copper`, `glacier_blue` | New independent presets. |
| `mint`, `sky`, `peach` | Saved legacy colors retain their IDs and native control tints. The active legacy color appears under Saved legacy color. |

New configurations and missing theme preferences use System Default and System appearance. Each missing value defaults independently of the other. Restore defaults explicitly returns both preferences to System. Existing saved theme IDs are read as stored, including Indigo and Lavender. The Go settings service retains the same JSON and bridge fields.

## Shared roles

- Native controls consume the selected tint. The system choice inherits the macOS accent.
- Selected rows, selected chart marks and the sidebar capsule use the shared selection colors. The sidebar and toolbar retain their existing native materials.
- Ordinary chart series use the theme hue. Categorical charts preserve their labels and use a stable category color tail with light, dark and increased-contrast variants. Text and neutral gridlines use adaptive system colors.
- Gains, losses, warnings and missing observations retain their semantic colors and existing textual labels, signs or symbols. Content uses the system's text and background roles.

The role separation, contrast variants and limited material tint follow [Apple's Color guidance](https://developer.apple.com/design/human-interface-guidelines/color) and [Materials guidance](https://developer.apple.com/design/human-interface-guidelines/materials).

## Targeted QA

Use the signed fixed Nestworth QA app and an isolated synthetic ledger. Component Preview's Ledger table and its native detail sheet exercise focus and controls. The Net Worth trend exercises chart series and axis colors. General Settings covers all five previews, staged selection, persisted selection and a saved legacy setting.

The fixed launcher supports process-local inherited Light and Dark for switching explicitly from the opposite mode to System. It also supports an increased-contrast run with named AppKit appearances. Settings, sidebar and content should resolve to the same appearance in the original WindowServer captures. The runner verifies ownership and process exit between runs. Capture logs and preference readbacks accompany the screenshots.
