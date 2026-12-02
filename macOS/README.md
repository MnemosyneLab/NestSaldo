# Native macOS application

Open `Nestworth.xcodeproj` and select the shared **Nestworth QA** scheme.
It builds an ad hoc signed app for Apple silicon with macOS 27.0 or later
named **Nestworth QA** (`com.mnemosynelab.nestworth.qa`). At startup, Go
checks whether the ledger is ready, empty or unavailable. An empty ledger
opens the welcome page to create a household or restore a local backup.
An initialized ledger opens the Overview page alongside the SwiftUI sidebar.

A direct launch uses the app's bundle-specific Application Support directory.
For development and QA, always launch with explicit synthetic database and
preferences paths using the documented QA workflow.

From the repository root, run `scripts/build/macos-build package` to build
`dist/Nestworth QA.app`. See the [local build and cleanup commands](../docs/development.md#package-a-local-release-app).

See the [native overview QA workflow](../docs/development.md#native-overview-qa)
for the build, isolated seed, launch and test commands.

## Source layout

`Nestworth/` contains the app and feature clients and screens. Shared UI lives
in `Components/`, example data and views in `Previews/`, and localized strings
and artwork in their respective resource directories. `Checks/`,
`NestworthTests/` and `NestworthUITests/` contain standalone, unit and UI
checks. The Xcode project lists source and resource membership explicitly;
update it and the script paths when moving files.

## Appearance and language

With an isolated ledger open, the sidebar footer and Settings save to the same Go preference store. The unconfigured window uses app-local preferences. The
appearance button cycles through System, Light and Dark. Language follows the
system by default, with English, Simplified Chinese, Traditional Chinese, and
Japanese available as explicit choices. QA launch overrides set the initial
appearance or language for that session. The toolbar button switches the sidebar
between full labels and an icon rail. Narrow windows start with the icon rail.

Add UI strings to the typed catalog in `Nestworth/Localization.swift` and to
all four `Localizable.strings` files. The unit tests verify the exact key set,
nonempty values, bundled runtime lookups, and format arguments in each language.

The macOS icon and sidebar brand images were copied from NestworthGo at
`b0734cd3`, from `build/darwin/icons.icns` and the two files in
`frontend/src/assets/brand/`.
