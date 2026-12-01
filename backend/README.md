# Go backend

The backend was copied from [NestworthGo at b0734cd](https://github.com/MnemosyneLab/NestworthGo/tree/b0734cd3f5d60a790c66c330aa23a1f6fa8f3cb6).
See [LICENSE](LICENSE) for the source project's MIT notice.

The Go module contains the application and domain layers, SQLite persistence,
market data providers, settings, local backup and restore, external MCP,
transport adapters, and synthetic test fixtures.

The module is `github.com/MnemosyneLab/NestworthUI/backend/v2`. The
`internal/desktopapi` package tree exposes Go services for the native host.
