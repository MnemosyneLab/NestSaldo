# Go backend

This backend was copied from [NestworthGo at b0734cd](https://github.com/MnemosyneLab/NestworthGo/tree/b0734cd3f5d60a790c66c330aa23a1f6fa8f3cb6).
The main Go module is `github.com/MnemosyneLab/NestworthUI/backend`. The nested
Eino provider module resolves the backend locally. See [LICENSE](LICENSE) for
the source project's MIT notice.

The snapshot includes the Go application, domain, SQLite infrastructure,
providers, settings, MCP and mobile API packages, transport adapters and
synthetic QA commands. It preserves Go tests, synthetic fixtures, the JSON
export schema and MCP reference documents used by contract tests.

The source desktop executable, Wails shell, React frontend, generated assets
and Gio experiment are outside the import. The inherited `internal/wailsapi`
namespace still contains Go services and wire types used by other backend
packages. The test of the React assistant timeline's error labels and the
opt-in test of the packaged mobile web bundle were omitted with their frontend
dependencies. The mobile static asset allowlist test still uses synthetic
assets.
