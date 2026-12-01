# NestworthUI

NestworthUI is the repository for the next native macOS version of Nestworth.
The planned SwiftUI and AppKit application will use a Go backend maintained in
this repository.

| Directory | Contents |
| --- | --- |
| [macOS/](macOS/) | SwiftUI and AppKit application source directory |
| [bridge/](bridge/) | C ABI headers and interoperability layer |
| [backend/](backend/) | Independent copy of the NestworthGo backend with its tests and fixtures |
| [docs/](docs/) | Architecture and repository conventions |

The initialization establishes the layout and imports the Go baseline.
The native app target and C ABI are reserved for later implementation.
See [architecture](docs/architecture.md) and [backend provenance](backend/README.md).
