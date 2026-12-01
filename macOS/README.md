# Native macOS application

Open `Nestworth.xcodeproj` and select the shared **Nestworth QA** scheme.
It builds an ad hoc signed macOS app named **Nestworth QA**
(`com.mnemosynelab.nestworth.qa`). SwiftUI owns the read-only overview
and Swift Charts renders the net worth trend. The Swift bridge calls the
statically linked Go backend off the main thread.

See the [native overview QA workflow](../docs/development.md#native-overview-qa)
for the build, isolated seed, launch and test commands.
