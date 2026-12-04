// swift-tools-version: 6.0
//
// Linux/xtool build description for HermeX Plus.
//
// WHY THIS FILE EXISTS
// HermeX Plus ships as an .xcodeproj only. xtool 1.24 has no .xcodeproj reader
// (`xtool dev build` documents "Build app with SwiftPM", and the binary contains
// no xcodeproj handling at all), so the project cannot enter the Linux pipeline
// without a SwiftPM view of the same sources.
//
// This file does NOT change the app. It is a second, minimal description of the
// same target so `xtool dev build` can cross-compile it against the Darwin SDK.
// The Xcode project remains the source of truth for signing, extensions and
// assets; anything this file cannot express is listed in
// artifacts/linux-xtool-4.5.4/01-project-compatibility.md.

import PackageDescription

let package = Package(
    name: "HermesPlus",
    platforms: [
        // Xcode builds this target with IPHONEOS_DEPLOYMENT_TARGET = 18.0
        // (project.pbxproj:2875), and the app uses iOS 18 APIs directly
        // (`onScrollGeometryChange`, `defaultScrollAnchor(_:for:)` in BotChatView /
        // BotCachedHistoryView). Declaring .v17 here made those calls fail as
        // "only available in iOS 18.0 or newer" — a mismatch in this file, not in
        // the app.
        .iOS(.v18),
        .macOS(.v14),
    ],
    products: [
        // xtool expects exactly one library product for the main app.
        .library(name: "HermesPlus", targets: ["HermesMobile"]),
        // Виджет-расширение. Объявленный продукт — это единственное, чего не
        // хватало, чтобы xtool собрал .appex: расширение перечисляется в
        // xtool.yml, а Info.plist уже лежит рядом с исходниками.
        .library(name: "HermesWidgets", targets: ["HermesWidgets"]),
    ],
    dependencies: [
        // Mirrors the six packages declared in HermesMobile.xcodeproj.
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui.git", from: "2.0.0"),
        .package(url: "https://github.com/JohnSundell/Splash.git", from: "0.16.0"),
        .package(url: "https://github.com/kishikawakatsumi/KeychainAccess.git", from: "4.2.0"),
        .package(url: "https://github.com/LaunchDarkly/swift-eventsource.git", from: "3.0.0"),
        .package(url: "https://github.com/mgriebling/SwiftMath.git", from: "1.7.0"),
        .package(url: "https://github.com/raspu/Highlightr.git", from: "2.1.0"),
    ],
    targets: [
        .target(
            name: "HermesWidgets",
            path: "HermesLauncherWidget",
            // Info.plist отдаётся xtool отдельно (infoPath в xtool.yml); SwiftPM
            // иначе считает его необработанным файлом.
            exclude: ["Info.plist"]
        ),
        .target(
            name: "HermesMobile",
            dependencies: [
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
                .product(name: "Splash", package: "Splash"),
                .product(name: "KeychainAccess", package: "KeychainAccess"),
                .product(name: "LDSwiftEventSource", package: "swift-eventsource"),
                .product(name: "SwiftMath", package: "SwiftMath"),
                .product(name: "Highlightr", package: "Highlightr"),
            ],
            path: "HermesMobile",
            exclude: [
                // Xcode owns the Info.plist; SwiftPM would either copy it as a
                // resource or reject it as an unhandled file.
                "Resources/Info.plist",
                // MEASUREMENT, NOT A FIX.
                //
                // Asset catalogs and .xcstrings are compiled by `actool` and
                // `xcstringstool`, which ship inside Xcode.app and are macOS
                // binaries. xtool copies them next to the package and they fail
                // with "is not an executable file" on Linux, so the build dies in
                // the resource phase *before* a single Swift file is compiled.
                //
                // Excluding them answers the question the ТЗ actually asks: does
                // the Swift source cross-compile? The assets themselves are a
                // separate, recorded limitation.
                "Resources",
            ],
            swiftSettings: [
                // Bare slash regex literals (`/:\d+$/` in FileIcon, FileReference,
                // BotAttachmentUpload) are a Swift 5.7 feature that Xcode enables by
                // default and SwiftPM's explicit `.v5` mode does not. Without it the
                // parser reports "expected expression after unary operator" on a `/`
                // it reads as division. This is the build setting Xcode applies, not
                // a source change.
                .enableUpcomingFeature("BareSlashRegexLiterals"),
            ],
            // MEASURED, NOT A GUESS.
            //
            // On this path the SwiftPM products are static archives
            // (`Products/Release-iphoneos/*.o` is really an `ar` archive of the
            // per-file objects). The linker only pulls the members that something
            // references by name, so members that hold nothing but Swift runtime
            // metadata are dropped: MarkdownUI lost 22 protocol-conformance
            // records and 20 witness tables that way, which made the app abort at
            // launch with "failed to demangle witness for associated type 'Body'".
            //
            // `-all_load` takes every member. Measured effect on the same objects:
            //   __swift5_proto 15316 -> 15592 bytes (macOS reference: 15580)
            //   MarkdownUI witness tables 55 -> 75 (macOS reference: 78)
            //   HeadingView / TaskListView / ParagraphView conformances present
            //
            // It is a linker flag, not a source change, and Xcode's own builds do
            // not need it because they pass individual object files, not archives.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-all_load"]),
            ]
        ),
    ],
    // Xcode builds this target with SWIFT_VERSION = 5.0 (project.pbxproj:2971).
    // SwiftPM would otherwise infer 6.0 from `swift-tools-version` and reject
    // `static var title` in AppIntents under strict concurrency — an error the
    // Xcode build never sees because it never enables that mode. Matching the
    // Xcode setting keeps both paths compiling the same language mode; no app
    // source is touched.
    swiftLanguageModes: [.v5]
)
