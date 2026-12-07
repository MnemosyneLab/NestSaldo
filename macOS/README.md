# Native macOS application

Open `NestSaldo.xcodeproj` and use the shared **NestSaldo QA** scheme.
The [development guide](../docs/development.md#build-the-debug-qa-app)
shows how to build and launch it with isolated synthetic data. For the
shipping bundle and QA Release bundle, see the
[local packager](../docs/development.md#package-a-local-release-app).
The [native QA recipes](../docs/native/qa.md) list focused checks.

## Source layout

`NestSaldo/` contains the app and feature clients and screens. Shared UI lives
in `Components/`, example data and views in `Previews/`, and localized strings
and artwork in their respective resource directories. `Checks/`,
`NestSaldoTests/` and `NestSaldoUITests/` contain standalone, unit and UI
checks. The Xcode project lists source and resource membership explicitly;
update it and the script paths when moving files.

## Appearance and language

With an isolated ledger open, the sidebar footer and Settings save to the same Go preference store. The unconfigured window uses app-local preferences. The
appearance button cycles through System, Light and Dark. Language follows the
system by default, with English, Simplified Chinese, Traditional Chinese, and
Japanese available as explicit choices. QA launch overrides set the initial
appearance or language for that session. The toolbar button switches the sidebar
between full labels and an icon rail. Narrow windows start with the icon rail.

Add UI strings to the typed catalog in `NestSaldo/Localization.swift` and to
all four `Localizable.strings` files. The unit tests verify the exact key set,
nonempty values, bundled runtime lookups, and format arguments in each language.

The macOS icon and sidebar brand images were copied from NestworthGo at
`b0734cd3`, from `build/darwin/icons.icns` and the two files in
`frontend/src/assets/brand/`.
