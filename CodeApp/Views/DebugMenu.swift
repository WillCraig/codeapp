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
    @AppStorage("codeapp.debug.syncMode") var debugSyncMode: String = "incremental"
    @AppStorage("codeapp.debug.liveReadout") var debugLiveReadout: Bool = false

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

            #if DEBUG
                Section("Live Typing Test") {
                    Button {
                        debugSyncMode = "incremental"
                        Task { await App.setLiveSyncMode("incremental") }
                    } label: {
                        HStack {
                            Text("Incremental (new)")
                            Spacer()
                            if debugSyncMode != "legacy" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        debugSyncMode = "legacy"
                        Task { await App.setLiveSyncMode("legacy") }
                    } label: {
                        HStack {
                            Text("Legacy full text (old)")
                            Spacer()
                            if debugSyncMode == "legacy" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        debugLiveReadout.toggle()
                        let enabled = debugLiveReadout
                        Task { await App.setLiveReadoutEnabled(enabled) }
                    } label: {
                        HStack {
                            Text(debugLiveReadout ? "Hide live readout" : "Show live readout")
                            Spacer()
                            if debugLiveReadout {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button("Reset stats") {
                        Task { await App.resetLiveTypingStats() }
                    }
                    Button("Open test file: 100 KB") {
                        Task { await App.openLiveTypingTestFile(bytes: 100_000, label: "100KB") }
                    }
                    Button("Open test file: 1 MB") {
                        Task { await App.openLiveTypingTestFile(bytes: 1_000_000, label: "1MB") }
                    }
                    Button("Open test file: 5 MB") {
                        Task { await App.openLiveTypingTestFile(bytes: 5_000_000, label: "5MB") }
                    }
                }
            #endif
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
        /// Current live-typing sync mode ("incremental" by default).
        var liveSyncMode: String {
            UserDefaults.standard.string(forKey: "codeapp.debug.syncMode") == "legacy"
                ? "legacy" : "incremental"
        }

        @MainActor
        func setLiveSyncMode(_ mode: String) async {
            UserDefaults.standard.set(
                mode == "legacy" ? "legacy" : "incremental", forKey: "codeapp.debug.syncMode")
            await applyLiveTypingSettingsToEditor()
        }

        @MainActor
        func setLiveReadoutEnabled(_ enabled: Bool) async {
            UserDefaults.standard.set(enabled, forKey: "codeapp.debug.liveReadout")
            await applyLiveTypingSettingsToEditor()
        }

        @MainActor
        func applyLiveTypingSettingsToEditor() async {
            guard let monaco = monacoInstance as? MonacoImplementation else { return }
            await monaco.applyDebugLiveTypingSettings()
        }

        @MainActor
        func resetLiveTypingStats() async {
            KeystrokeBenchStats.shared.reset()
            if let monaco = monacoInstance as? MonacoImplementation {
                _ = await monaco.benchEvaluateJavaScript(
                    "window.__codeAppResetLiveStats && window.__codeAppResetLiveStats()")
            }
        }

        /// JS-side live stats (listener cost, rAF gaps) as a JSON string,
        /// or nil when the bundle has no live-stats support.
        @MainActor
        func liveTypingJSStatsJSON() async -> String? {
            guard let monaco = monacoInstance as? MonacoImplementation else { return nil }
            return await monaco.benchEvaluateJavaScript(
                "window.__codeAppLiveStatsSnapshot ? window.__codeAppLiveStatsSnapshot() : null")
                as? String
        }

        /// Generates (once) and opens a deterministic large Swift-looking
        /// test file under Documents/LiveTypingTest so it opens as a
        /// normal workspace file. Generation runs off the main actor;
        /// an existing file of exactly the requested size is reused.
        @MainActor
        func openLiveTypingTestFile(bytes: Int, label: String) async {
            let directory = getRootDirectory().appendingPathComponent(
                "LiveTypingTest", isDirectory: true)
            let fileURL = directory.appendingPathComponent("test-\(label).swift")
            let generatedURL = await Task.detached(priority: .userInitiated) {
                () -> URL in
                let fileManager = FileManager.default
                if let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path),
                    let size = attributes[.size] as? NSNumber, size.intValue == bytes
                {
                    return fileURL
                }
                try? fileManager.createDirectory(
                    at: directory, withIntermediateDirectories: true)
                var text = ""
                text.reserveCapacity(bytes + 64)
                var index = 0
                while text.utf8.count < bytes {
                    text += Self.liveTypingTestLine(index)
                    index += 1
                }
                // Trim/pad to exactly the requested byte count (ASCII only).
                var data = Data(text.utf8.prefix(bytes))
                if !data.isEmpty {
                    data[data.count - 1] = UInt8(ascii: "\n")
                }
                try? data.write(to: fileURL, options: .atomic)
                return fileURL
            }.value
            _ = try? await openFile(url: generatedURL, alwaysInNewTab: true)
        }

        /// One deterministic, realistic-looking source line (~40-80 chars).
        nonisolated static func liveTypingTestLine(_ i: Int) -> String {
            let word = ["alpha", "beta", "gamma", "delta", "search", "render", "token", "buffer"][
                i % 8]
            switch i % 6 {
            case 0:
                return "// MARK: - Section \(i): \(word) handling for generated live typing file\n"
            case 1:
                return
                    "func process\(i)(value: Int, label: String) -> Int { value * \(i % 97 + 2) + label.count }\n"
            case 2:
                return
                    "    let summary\(i) = \"item-\(i)-\(word)-with-a-fairly-long-descriptive-string-value-here\"\n"
            case 3:
                return
                    "    if value\(i) > threshold\(i % 13) { results.append(compute(value\(i), name: \"chunk \(i)\")) }\n"
            case 4:
                return
                    "    // accumulate \(word) results for batch \(i / 6) before flushing them to storage\n"
            default:
                return
                    "let token\(i): [String] = [\"\(word)\", \"value_\(i)\", \"https://example.com/a/\(i)\"]\n"
            }
        }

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

    /// App memory footprint (phys_footprint from task_vm_info), in MB.
    func liveTypingMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576.0
    }

    /// Translucent, non-interactive live readout shown over the editor
    /// corner. Measurement design (see also src/liveStats.ts):
    /// - "key->Swift": JS listener-entry epoch stamp (`sentAt`) vs Swift
    ///   receipt time, recorded by MonacoImplementation into
    ///   KeystrokeBenchStats.endToEndMs.
    /// - "Swift handler": time inside the WKScriptMessageHandler for
    ///   Content changed messages (KeystrokeBenchStats.handlerMs).
    /// - "JS listener": time spent in the JS content-change listener
    ///   itself (includes getValue() + offsets in legacy mode), polled
    ///   from JS at most 4x/sec; rAF slow frames/worst gap likewise.
    /// Rolling statistics use the last 200 keystrokes. Memory is
    /// refreshed every second tick (~2x/sec).
    struct LiveTypingReadoutView: View {
        @EnvironmentObject var App: MainApp
        @State private var lines: [String] = ["Live typing test", "collecting..."]
        @State private var tickCount = 0
        @State private var memoryMB: Double = 0

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(.white)
                }
            }
            .padding(8)
            .background(Color.black.opacity(0.72))
            .cornerRadius(8)
            .allowsHitTesting(false)
            .task {
                while !Task.isCancelled {
                    await refresh()
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }

        @MainActor
        private func refresh() async {
            tickCount += 1
            if tickCount % 2 == 0 || memoryMB == 0 {
                memoryMB = liveTypingMemoryFootprintMB()
            }
            let stats = KeystrokeBenchStats.shared
            let handler = Array(stats.handlerMs.suffix(200))
            let endToEnd = Array(stats.endToEndMs.suffix(200))

            var jsListenerLast = 0.0
            var jsListenerP50 = 0.0
            var jsListenerP95 = 0.0
            var slowFrames = 0
            var worstGap = 0.0
            var mode =
                UserDefaults.standard.string(forKey: "codeapp.debug.syncMode") ?? "incremental"
            if mode != "legacy" { mode = "incremental" }
            if let json = await App.liveTypingJSStatsJSON(),
                let data = json.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                jsListenerLast = (object["listenerMsLast"] as? NSNumber)?.doubleValue ?? 0
                jsListenerP50 = (object["listenerMsP50"] as? NSNumber)?.doubleValue ?? 0
                jsListenerP95 = (object["listenerMsP95"] as? NSNumber)?.doubleValue ?? 0
                slowFrames = (object["slowFrames"] as? NSNumber)?.intValue ?? 0
                worstGap = (object["worstFrameGapMs"] as? NSNumber)?.doubleValue ?? 0
                if let jsMode = object["mode"] as? String { mode = jsMode }
            }

            func ms(_ value: Double) -> String { String(format: "%.2f", value) }
            lines = [
                "Live typing test",
                "sync: \(mode)",
                "key->Swift last \(ms(endToEnd.last ?? 0)) p50 \(ms(KeystrokeBenchStats.median(endToEnd))) p95 \(ms(KeystrokeBenchStats.p95(endToEnd))) ms (n=\(endToEnd.count))",
                "Swift handler last \(ms(handler.last ?? 0)) p50 \(ms(KeystrokeBenchStats.median(handler))) p95 \(ms(KeystrokeBenchStats.p95(handler))) ms",
                "JS listener last \(ms(jsListenerLast)) p50 \(ms(jsListenerP50)) p95 \(ms(jsListenerP95)) ms",
                "slow frames >20ms: \(slowFrames) worst \(ms(worstGap)) ms",
                "memory: \(String(format: "%.1f", memoryMB)) MB",
            ]
        }
    }

#endif
