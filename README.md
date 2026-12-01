# NestworthUI

NestworthUI is the repository for the next native macOS version of Nestworth.
The SwiftUI and AppKit application opens a native navigation sidebar. Its
QA launcher opens a read-only overview from the Go backend.

| Directory | Contents |
| --- | --- |
| [macOS/](macOS/) | SwiftUI and AppKit application source directory |
| [bridge/](bridge/) | C ABI headers and interoperability layer |
| [backend/](backend/) | Independent copy of the NestworthGo backend with its tests and fixtures |
| [docs/](docs/) | Architecture and repository conventions |
| [skills/nestworth/](skills/nestworth/) | Nestworth Skill for the local MCP server |

Run the [native overview QA workflow](docs/development.md#native-overview-qa)
with an isolated synthetic ledger.
See [architecture](docs/architecture.md), [local development](docs/development.md)
and [backend provenance](backend/README.md).

See [contributing](CONTRIBUTING.md) for changes and issue reports, and the
[changelog](CHANGELOG.md) for project updates.

## Local development files

Use `.local/` under the repository root for synthetic ledgers, settings and
other per-machine files. Keep shared Xcode schemes, Swift package lockfiles
and Zed project settings with the project when added.
