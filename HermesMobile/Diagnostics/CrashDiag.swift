import Foundation
import SwiftUI
import UIKit

/// Records the reason an Objective-C exception killed the process.
///
/// The `.ips` files the system writes say only `SIGABRT` and a UIKit stack — they
/// carry no exception reason, and the reason is exactly what identifies which
/// toolbar/layout is malformed. This installs a process-wide handler that saves
/// `NSException.name`, `.reason` and the throw-time stack, then shows them on the
/// next launch so the text can be copied off the device.
///
/// Deliberately write-through in two places: `UserDefaults` (flushed with
/// `synchronize()` because the process is about to abort) and a plain file, so a
/// failed flush in one still leaves the record in the other.
enum CrashDiag {
    private static let defaultsKey = "diagnostics.lastException"
    private static var installed = false

    private static var fileURL: URL? {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("last-exception.txt")
    }

    static func install() {
        guard !installed else { return }
        installed = true
        NSSetUncaughtExceptionHandler { exception in
            let text = """
            name: \(exception.name.rawValue)
            reason: \(exception.reason ?? "<none>")
            userInfo: \(String(describing: exception.userInfo))
            stack:
            \(exception.callStackSymbols.prefix(40).joined(separator: "\n"))
            """
            UserDefaults.standard.set(text, forKey: CrashDiag.defaultsKey)
            UserDefaults.standard.synchronize()
            if let url = CrashDiag.fileURL {
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? text.write(to: url, atomically: true, encoding: .utf8)
            }
            NSLog("[CrashDiag] %@", text)
        }
    }

    /// The last recorded exception, if the file survived where defaults did not.
    static var lastReport: String? {
        if let text = UserDefaults.standard.string(forKey: defaultsKey), !text.isEmpty {
            return text
        }
        if let url = fileURL, let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
            return text
        }
        return nil
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
    }
}

/// Shows the previous run's exception once, with a Copy button — the alert text is
/// not selectable, so copying is the only way to get it off the device intact.
struct CrashDiagReportModifier: ViewModifier {
    @State private var report: String? = CrashDiag.lastReport

    func body(content: Content) -> some View {
        content.alert("Crash diagnostics", isPresented: Binding(
            get: { report != nil },
            set: { if !$0 { report = nil } }
        )) {
            Button("Copy") {
                UIPasteboard.general.string = report
                CrashDiag.clear()
                report = nil
            }
            Button("Dismiss", role: .cancel) {
                CrashDiag.clear()
                report = nil
            }
        } message: {
            Text(report ?? "")
        }
    }
}
