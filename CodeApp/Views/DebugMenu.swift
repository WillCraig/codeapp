//
//  DebugMenu.swift
//  Code
//
//  Created by Ken Chung on 18/11/2022.
//

import SwiftUI

#if DEBUG
    import Darwin
    import Foundation
#endif

struct DebugMenu: View {

    @EnvironmentObject var App: MainApp

    var body: some View {
        Group {
            Section("UI Debug Menu") {
                Button("Regular Notification") {
                    App.notificationManager.showErrorMessage("Error")
                }
                Button("Progress Notification") {
                    App.notificationManager.postProgressNotification(
                        title: "Progress", progress: Progress())
                }
                Button("Action Notification") {
                    App.notificationManager.postActionNotification(
                        title: "Error", level: .error, primary: {},
                        primaryTitle: "primaryTitle", source: "source")
                }
                Button("Async Notification") {
                    App.notificationManager.showAsyncNotification(
                        title: "Task Name",
                        task: {
                            try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
                        })
                }
            }

            Section("Extension Service") {
                Button("Start") { AppExtensionService.shared.startServer() }
                Button("Stop") { AppExtensionService.shared.stopServer() }
            }
        }
    }
}

#if DEBUG

    final class KeystrokeBenchStats {
        static let shared = KeystrokeBenchStats()
        static var hasRunBenchmark = false

        private(set) var handlerMs: [Double] = []
        private(set) var endToEndMs: [Double] = []

        func record(handlerMs: Double, endToEndMs: Double) {
            self.handlerMs.append(handlerMs)
            self.endToEndMs.append(endToEndMs)
        }

        func reset() {
            handlerMs.removeAll()
            endToEndMs.removeAll()
        }

        static func median(_ values: [Double]) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            let middle = sorted.count / 2
            if sorted.count % 2 == 0 {
                return (sorted[middle - 1] + sorted[middle]) / 2
            }
            return sorted[middle]
        }

        static func p95(_ values: [Double]) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            let index = Int((0.95 * Double(sorted.count)).rounded(.up)) - 1
            return sorted[min(max(index, 0), sorted.count - 1)]
        }
    }

    extension MainApp {
        @MainActor
        func runKeystrokeBenchmarkIfRequested() {
            let environment = ProcessInfo.processInfo.environment
            guard let benchOutPath = environment["CODEAPP_BENCH_OUT"], !benchOutPath.isEmpty,
                !KeystrokeBenchStats.hasRunBenchmark
            else {
                return
            }
            KeystrokeBenchStats.hasRunBenchmark = true

            Task { @MainActor in
                func appendBenchLine(_ object: [String: Any]) {
                    guard
                        let data = try? JSONSerialization.data(withJSONObject: object, options: []),
                        var line = String(data: data, encoding: .utf8)
                    else {
                        return
                    }
                    line += "\n"
                    let outURL = URL(fileURLWithPath: benchOutPath)
                    if !FileManager.default.fileExists(atPath: outURL.path) {
                        FileManager.default.createFile(atPath: outURL.path, contents: nil)
                    }
                    guard let handle = try? FileHandle(forWritingTo: outURL) else {
                        return
                    }
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: Data(line.utf8))
                }

                func recordBenchError(sizeChars: Int, error: String) {
                    appendBenchLine([
                        "sizeChars": sizeChars,
                        "js": error,
                        "swiftHandlerMsMedian": KeystrokeBenchStats.median(
                            KeystrokeBenchStats.shared.handlerMs),
                        "swiftHandlerMsP95": KeystrokeBenchStats.p95(
                            KeystrokeBenchStats.shared.handlerMs),
                        "endToEndMsMedian": KeystrokeBenchStats.median(
                            KeystrokeBenchStats.shared.endToEndMs),
                        "endToEndMsP95": KeystrokeBenchStats.p95(
                            KeystrokeBenchStats.shared.endToEndMs),
                        "handlerMessages": KeystrokeBenchStats.shared.handlerMs.count,
                        "saveMs": 0.0,
                    ])
                }

                let parsedSizes = (environment["CODEAPP_BENCH_SIZES"] ?? "100000,1000000,5000000")
                    .split(separator: ",")
                    .compactMap { Int(String($0).trimmingCharacters(in: .whitespaces)) }
                    .filter { $0 > 0 }
                let sizes = parsedSizes.isEmpty ? [100_000, 1_000_000, 5_000_000] : parsedSizes
                let keyCount = Int(environment["CODEAPP_BENCH_KEYS"] ?? "") ?? 100
                let intervalMs = Int(environment["CODEAPP_BENCH_INTERVAL_MS"] ?? "") ?? 150

                for size in sizes {
                    var text = ""
                    text.reserveCapacity(size + 64)
                    var charCount = 0
                    var lineIndex = 0
                    while charCount < size {
                        let line =
                            "let value_\(lineIndex) = compute(\(lineIndex), "
                            + "\"item\(lineIndex)\") // line \(lineIndex)\n"
                        text += line
                        charCount += line.count
                        lineIndex += 1
                    }

                    let fileURL =
                        URL(fileURLWithPath: NSTemporaryDirectory())
                        .appendingPathComponent("codeapp-bench-\(size).txt")
                    do {
                        try text.write(to: fileURL, atomically: true, encoding: .utf8)
                    } catch {
                        recordBenchError(
                            sizeChars: charCount, error: "error writing bench file: \(error)")
                        continue
                    }

                    do {
                        _ = try await self.openFile(url: fileURL, alwaysInNewTab: true)
                    } catch {
                        recordBenchError(
                            sizeChars: charCount, error: "error opening bench file: \(error)")
                        continue
                    }

                    let targetURL = fileURL.standardizedFileURL
                    let activeDeadline = Date().addingTimeInterval(60)
                    var isActive = false
                    while Date() < activeDeadline {
                        if (self.activeEditor as? TextEditorInstance)?.url.standardizedFileURL
                            == targetURL
                        {
                            isActive = true
                            break
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    guard isActive else {
                        recordBenchError(
                            sizeChars: charCount,
                            error: "error: timed out waiting for bench file to become active")
                        continue
                    }

                    let loadNanoseconds = UInt64(3 + size / 1_000_000) * 1_000_000_000
                    try? await Task.sleep(nanoseconds: loadNanoseconds)

                    guard let monaco = self.monacoInstance as? MonacoImplementation else {
                        recordBenchError(
                            sizeChars: charCount,
                            error: "error: monacoInstance is not a MonacoImplementation")
                        continue
                    }

                    KeystrokeBenchStats.shared.reset()
                    _ = await monaco.benchEvaluateJavaScript("window.__codeAppBenchResult = null")
                    _ = await monaco.benchEvaluateJavaScript(
                        "window.__codeAppRunKeystrokeBenchmark(\(keyCount), \(intervalMs))")

                    var jsResult: Any = "error: timed out waiting for __codeAppBenchResult"
                    let resultDeadline = Date().addingTimeInterval(600)
                    while Date() < resultDeadline {
                        let raw = await monaco.benchEvaluateJavaScript(
                            "JSON.stringify(window.__codeAppBenchResult || null)")
                        if let rawString = raw as? String, rawString != "null", !rawString.isEmpty {
                            if let data = rawString.data(using: .utf8),
                                let parsed = try? JSONSerialization.jsonObject(with: data)
                                    as? [String: Any]
                            {
                                jsResult = parsed
                            } else {
                                jsResult = rawString
                            }
                            break
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }

                    try? await Task.sleep(nanoseconds: 2_000_000_000)

                    let saveStart = DispatchTime.now().uptimeNanoseconds
                    await self.saveCurrentFile()
                    let saveMs =
                        Double(DispatchTime.now().uptimeNanoseconds - saveStart) / 1_000_000.0

                    appendBenchLine([
                        "sizeChars": charCount,
                        "js": jsResult,
                        "swiftHandlerMsMedian": KeystrokeBenchStats.median(
                            KeystrokeBenchStats.shared.handlerMs),
                        "swiftHandlerMsP95": KeystrokeBenchStats.p95(
                            KeystrokeBenchStats.shared.handlerMs),
                        "endToEndMsMedian": KeystrokeBenchStats.median(
                            KeystrokeBenchStats.shared.endToEndMs),
                        "endToEndMsP95": KeystrokeBenchStats.p95(
                            KeystrokeBenchStats.shared.endToEndMs),
                        "handlerMessages": KeystrokeBenchStats.shared.handlerMs.count,
                        "saveMs": saveMs,
                    ])
                }

                appendBenchLine(["done": true])
                exit(0)
            }
        }
    }

#endif
