# Native macOS application

`Nestworth/` is reserved for the macOS application sources. Use SwiftUI for
views, navigation and state. Use AppKit for macOS integrations that need direct
access to native APIs, such as window coordination.

The application will call the Go backend through the [C bridge](../bridge/).
Future native development should use synthetic data in an isolated location.
