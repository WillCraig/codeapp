import UIKit
import WebKit
import XCTest

@testable import CodeUI

/// Measures how long editor keystrokes take in the legacy full-text protocol
/// versus the incremental dirty-signal protocol, for document sizes of
/// 100 KB, 1 MB and 5 MB.
///
/// In incremental mode each keystroke posts only
/// `{ Event: "Content changed", VersionID, URI, incremental: true }` and
/// Swift fetches the full text lazily with `getValueForModel(url:)` when it
/// actually needs it (for example on save). In `"legacy"` mode the bundled
/// JS benchmark harness emulates the old protocol in the same bundle: it
/// calls `editor.getValue()` on every keystroke and posts the full text as
/// `currentContent`. The `testSaveFetch_*` tests measure the one-off fetch
/// cost that incremental mode moves to save time.
///
/// Each test types only a few dozen characters into a large document, so
/// rendering and typing costs stay roughly constant while the per-keystroke
/// payload cost scales with document size.
///
/// How to run: press Cmd+U in Xcode, or run:
///
///     xcodebuild test -project Code.xcodeproj -scheme "Code UI" -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' -only-testing:CodeUITests/KeystrokePerformanceTests
///
/// Results appear in the Xcode test report as the "Clock Monotonic Time"
/// and "Memory Physical" metrics, plus three per-keystroke bridge metrics
/// (JS bridge cost, Swift handler time, JS-to-Swift latency), which show the
/// payload cost that the whole-run clock time hides. If the loaded JS bundle has no benchmark
/// harness every test is skipped; rebuild codeapp-monaco from the
/// perf/incremental-edits branch to enable them.
final class KeystrokePerformanceTests: XCTestCase {

    // The host app already starts this server (see CodeApp.swift); keeping
    // one instance here guarantees the editor page can load on port 20234
    // even if the host did not start it (EditorService ignores bind
    // failures, since the host may already be listening).
    private static let editorService = EditorService()
    private static let benchModelURL = "file:///keystroke-bench.txt"

    private var implementation: MonacoImplementation?
    private var delegate: CountingDelegate?

    /// The Monaco WebView. `MonacoImplementation.view` is a `WebViewBase`,
    /// which is a `WKWebView` subclass, so this cast succeeds.
    private var webView: WKWebView? {
        implementation?.view as? WKWebView
    }

    override func setUpWithError() throws {
        // Start the shared editor web server if the host app has not.
        _ = Self.editorService

        BridgeSamples.shared.reset()
        let delegate = CountingDelegate()
        let initialising = expectation(description: "Monaco editor finished initialising")
        delegate.initialisingExpectation = initialising

        let implementation = MonacoImplementation(
            options: EditorOptions(), theme: EditorTheme(dark: nil, light: nil))
        implementation.delegate = delegate
        self.delegate = delegate
        self.implementation = implementation

        guard let window = Self.keyWindow() else {
            throw XCTSkip("No window available to host the Monaco WebView")
        }
        // Give WebKit a real, visible surface so it does not throttle the
        // editor while the benchmark runs.
        let view = implementation.view
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        window.addSubview(view)

        if !delegate.hasFinishedInitialising {
            let result = XCTWaiter().wait(for: [initialising], timeout: 90)
            guard result == .completed else {
                throw XCTSkip("Monaco editor did not finish initialising within 90 seconds")
            }
        }
    }

    override func tearDownWithError() throws {
        implementation?.view.removeFromSuperview()
        implementation = nil
        delegate = nil
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    @MainActor
    func testKeystroke_100KB_legacyFullText() throws {
        try runKeystrokeTest(characters: 100_000, mode: "legacy")
    }

    @MainActor
    func testKeystroke_100KB_incremental() throws {
        try runKeystrokeTest(characters: 100_000, mode: "incremental")
    }

    @MainActor
    func testKeystroke_1MB_legacyFullText() throws {
        try runKeystrokeTest(characters: 1_000_000, mode: "legacy")
    }

    @MainActor
    func testKeystroke_1MB_incremental() throws {
        try runKeystrokeTest(characters: 1_000_000, mode: "incremental")
    }

    @MainActor
    func testKeystroke_5MB_legacyFullText() throws {
        try runKeystrokeTest(characters: 5_000_000, mode: "legacy")
    }

    @MainActor
    func testKeystroke_5MB_incremental() throws {
        try runKeystrokeTest(characters: 5_000_000, mode: "incremental")
    }

    @MainActor
    func testSaveFetch_100KB() throws {
        try runSaveFetchTest(characters: 100_000)
    }

    @MainActor
    func testSaveFetch_1MB() throws {
        try runSaveFetchTest(characters: 1_000_000)
    }

    @MainActor
    func testSaveFetch_5MB() throws {
        try runSaveFetchTest(characters: 5_000_000)
    }

    /// Live typing test toggle: `window.setCodeAppSyncMode("legacy")`
    /// must make real content-change messages carry the full text (as
    /// the old protocol did), and switching back to "incremental" must
    /// make them carry no text at all. This exercises the actual
    /// listener path, not the benchmark hook.
    @MainActor
    func testLiveSyncModeToggleLegacyCarriesContentIncrementalDoesNot() throws {
        _ = try prepareDocument(characters: 100_000)
        guard let delegate, let webView else {
            XCTFail("Missing editor delegate or WebView")
            return
        }
        guard evaluateLiveSyncModeToggleAvailable() else {
            throw XCTSkip(
                "bundle has no live sync-mode toggle; rebuild codeapp-monaco from "
                    + "perf/incremental-edits")
        }
        // Live stats on so JS stamps sentAt and the Swift handler records
        // samples (waitForContentChanges waits on those too).
        setLiveSyncModeInJS("incremental")
        _ = evaluateJS("window.setCodeAppLiveStatsEnabled(true)")
        defer {
            _ = evaluateJS("window.setCodeAppLiveStatsEnabled(false)")
            setLiveSyncModeInJS("incremental")
        }

        delegate.reset()
        setLiveSyncModeInJS("legacy")
        XCTAssertEqual(evaluateJS("window.__codeAppSyncMode") as? String, "legacy")
        XCTAssertTrue(
            (evaluateJS("window.__codeAppLiveStatsSnapshot()") as? String)?
                .contains("\"mode\":\"legacy\"") ?? false)
        typeCharactersInJS(3)
        waitForContentChanges(expected: 3, delegate: delegate)
        XCTAssertEqual(delegate.nonNilContentCount, 3)
        XCTAssertEqual(delegate.nilContentCount, 0)

        delegate.reset()
        setLiveSyncModeInJS("incremental")
        XCTAssertEqual(evaluateJS("window.__codeAppSyncMode") as? String, "incremental")
        XCTAssertTrue(
            (evaluateJS("window.__codeAppLiveStatsSnapshot()") as? String)?
                .contains("\"mode\":\"incremental\"") ?? false)
        typeCharactersInJS(3)
        waitForContentChanges(expected: 3, delegate: delegate)
        XCTAssertEqual(delegate.nilContentCount, 3)
        XCTAssertEqual(delegate.nonNilContentCount, 0)
    }

    // MARK: - Benchmark plumbing

    private func makeMeasureOptions() -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        return options
    }

    /// Builds a document of at least `characters` characters out of
    /// ordinary-looking source lines.
    private func makeDocument(characters: Int) -> String {
        var text = ""
        text.reserveCapacity(characters + 128)
        var length = 0
        var index = 0
        while length < characters {
            let line =
                "let value_\(index) = compute(\(index), \"some ordinary source line padding\") "
                + "// line \(index)\n"
            text += line
            length += line.count
            index += 1
        }
        return text
    }

    /// Box for carrying a value (and any error) out of an async operation
    /// run through `runAndWait`.
    private final class AsyncResultBox<Value> {
        var value: Value?
        var error: Error?
    }

    /// Runs an async main-actor `operation` to completion from synchronous
    /// code: starts it as a `Task`, then blocks on an expectation.
    /// `XCTWaiter.wait` spins the run loop, so the task can run — but only
    /// because the caller is synchronous and not itself occupying the main
    /// actor as an async job. Calling this from an async `@MainActor`
    /// context would deadlock.
    @MainActor
    private func runAndWait(
        timeout: TimeInterval = 120,
        _ operation: @escaping @MainActor () async -> Void
    ) -> Bool {
        let finished = expectation(description: "Async operation finished")
        Task { @MainActor in
            await operation()
            finished.fulfill()
        }
        return XCTWaiter().wait(for: [finished], timeout: timeout) == .completed
    }

    /// Creates and selects the benchmark model. Runs once per test, before
    /// measuring, so model setup cost stays out of the measurements.
    @MainActor
    private func prepareDocument(characters: Int) throws -> String {
        guard let implementation else {
            throw XCTSkip("Monaco implementation is unavailable")
        }
        try ensureBenchmarkHarnessAvailable()
        let text = makeDocument(characters: characters)
        let prepared = runAndWait {
            await implementation.createNewModel(url: Self.benchModelURL, value: text)
            await implementation.setModel(url: Self.benchModelURL)
        }
        guard prepared else {
            throw XCTSkip("Timed out creating benchmark model")
        }
        return text
    }

    @MainActor
    private func ensureBenchmarkHarnessAvailable() throws {
        guard let webView else {
            throw XCTSkip("Monaco WebView is unavailable")
        }
        let box = AsyncResultBox<Any>()
        let checked = runAndWait {
            do {
                box.value = try await webView.evaluateJavaScriptAsync(
                    "typeof window.__codeAppRunKeystrokeBenchmark")
            } catch {
                box.error = error
            }
        }
        guard checked else {
            throw XCTSkip("Timed out checking for benchmark harness")
        }
        guard (box.value as? String) == "function" else {
            throw XCTSkip(
                "bundle has no benchmark harness; rebuild codeapp-monaco from "
                    + "perf/incremental-edits")
        }
    }

    /// Evaluates a JS expression expected to complete quickly and
    /// returns its result. Must be called on the main actor.
    @MainActor
    private func evaluateJS(_ script: String) -> Any? {
        guard let webView else { return nil }
        let box = AsyncResultBox<Any>()
        _ = runAndWait {
            do {
                box.value = try await webView.evaluateJavaScriptAsync(script)
            } catch {
                box.error = error
            }
        }
        if let error = box.error {
            XCTFail("JavaScript failed: \(error) (\(script))")
        }
        return box.value
    }

    @MainActor
    private func evaluateLiveSyncModeToggleAvailable() -> Bool {
        guard let webView else { return false }
        let box = AsyncResultBox<Any>()
        let checked = runAndWait {
            do {
                box.value = try await webView.evaluateJavaScriptAsync(
                    "typeof window.setCodeAppSyncMode + '/' + "
                        + "(window.__codeAppLiveStatsSnapshot ? 'snapshot' : 'none')")
            } catch {
                box.error = error
            }
        }
        return checked && (box.value as? String) == "function/snapshot"
    }

    @MainActor
    private func setLiveSyncModeInJS(_ mode: String) {
        _ = evaluateJS("window.setCodeAppSyncMode('\(mode)')")
    }

    /// Types `count` characters at the middle of the document using the
    /// editor itself (not the benchmark hook), mirroring the harness in
    /// `__codeAppRunKeystrokeBenchmark`.
    @MainActor
    private func typeCharactersInJS(_ count: Int) {
        guard let webView else {
            XCTFail("Monaco WebView is unavailable")
            return
        }
        let box = AsyncResultBox<Any>()
        let completed = runAndWait {
            do {
                box.value = try await webView.callAsyncJavaScript(
                    """
                    const ed = window.editor;
                    if (!ed || !ed.getModel()) throw new Error('no editor');
                    ed.setPosition({
                        lineNumber: Math.max(1, Math.floor(ed.getModel().getLineCount() / 2)),
                        column: 1,
                    });
                    ed.focus();
                    for (let i = 0; i < \(count); i++) {
                        ed.trigger('liveSyncTest', 'type', { text: 'a' });
                        await new Promise((resolve) => setTimeout(resolve, 10));
                    }
                    return window.__codeAppSyncMode;
                    """,
                    arguments: ["count": count],
                    in: nil,
                    in: .page)
            } catch {
                box.error = error
            }
        }
        if !completed {
            XCTFail("Typing JavaScript timed out")
        } else if let error = box.error {
            XCTFail("Typing JavaScript failed: \(error)")
        }
    }

    @MainActor
    private func runKeystrokeTest(characters: Int, mode: String) throws {
        _ = try prepareDocument(characters: characters)
        guard let delegate else {
            XCTFail("Missing editor delegate")
            return
        }
        let keys = 40
        measure(
            metrics: [
                XCTClockMetric(), XCTMemoryMetric(),
                BridgeCostMetric(.jsBridge), BridgeCostMetric(.swiftHandler),
                BridgeCostMetric(.endToEnd),
            ], options: makeMeasureOptions()
        ) {
            delegate.reset()
            self.runBenchmarkJS(keys: keys, mode: mode)
            self.waitForContentChanges(expected: keys, delegate: delegate)
            self.assertContentKind(mode: mode, expectedCount: keys, delegate: delegate)
            self.collectBridgeSamples(keys: keys)
        }
        assertContentKind(mode: mode, expectedCount: keys, delegate: delegate)
    }

    @MainActor
    private func runSaveFetchTest(characters: Int) throws {
        let document = try prepareDocument(characters: characters)
        let documentLength = document.count
        guard let delegate, let implementation else {
            XCTFail("Missing editor implementation or delegate")
            return
        }
        let modelURL = Self.benchModelURL
        let keys = 5
        measure(
            metrics: [XCTClockMetric(), XCTMemoryMetric()], options: makeMeasureOptions()
        ) {
            delegate.reset()
            self.runBenchmarkJS(keys: keys, mode: "incremental")
            self.waitForContentChanges(expected: keys, delegate: delegate)
            self.assertContentKind(
                mode: "incremental", expectedCount: keys, delegate: delegate)

            // The one-off cost incremental mode moves to save time.
            let box = AsyncResultBox<String>()
            let completed = self.runAndWait {
                box.value = await implementation.getValueForModel(url: modelURL)
            }
            if completed {
                XCTAssertGreaterThanOrEqual(
                    box.value?.count ?? -1, documentLength,
                    "Fetched text should contain the whole document")
            } else {
                XCTFail("getValueForModel timed out")
            }
        }
    }

    /// Runs the JS harness and waits for its promise to settle via
    /// `runAndWait`. Must be called on the main actor from inside a measure
    /// block.
    @MainActor
    private func runBenchmarkJS(keys: Int, mode: String) {
        guard let webView else {
            XCTFail("Monaco WebView is unavailable")
            return
        }
        let box = AsyncResultBox<Any>()
        let completed = runAndWait {
            do {
                box.value = try await webView.callAsyncJavaScript(
                    "await window.__codeAppRunKeystrokeBenchmark(\(keys), 0, '\(mode)'); return 1",
                    arguments: ["keys": keys, "intervalMs": 0, "mode": mode],
                    in: nil,
                    in: .page)
            } catch {
                box.error = error
            }
        }
        if !completed {
            XCTFail("Benchmark JavaScript timed out (\(mode), \(keys) keystrokes)")
            return
        }
        if let error = box.error {
            XCTFail("Benchmark JavaScript failed: \(error)")
        }
    }

    /// Waits until the JS harness reports no benchmark run in flight, so the
    /// result read afterwards belongs to the run that just finished.
    @MainActor
    private func waitForBenchmarkIdle(_ webView: WKWebView) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let box = AsyncResultBox<Any>()
            _ = runAndWait(timeout: 5) {
                box.value = try? await webView.evaluateJavaScriptAsync(
                    "window.__codeAppBenchBusy === true ? 'busy' : 'idle'")
            }
            if (box.value as? String) != "busy" { return }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    /// Reads the JS-side bridge cost from the harness result and the
    /// Swift-side handler timings, and publishes them to `BridgeSamples`.
    @MainActor
    private func collectBridgeSamples(keys: Int) {
        let samples = BridgeSamples.shared
        samples.jsBridgeMsPerKey = 0
        samples.swiftHandlerMsPerKey = 0
        samples.endToEndMsPerKey = 0
        if let webView {
            waitForBenchmarkIdle(webView)
            let box = AsyncResultBox<Any>()
            _ = runAndWait {
                box.value = try? await webView.evaluateJavaScriptAsync(
                    "JSON.stringify(window.__codeAppBenchResult || {})")
            }
            if let json = box.value as? String,
                let data = json.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let bridge = (object["bridgeMsPerKey"] as? NSNumber)?.doubleValue
            {
                samples.jsBridgeMsPerKey = bridge
            }
        }
        #if DEBUG
            let stats = KeystrokeBenchStats.shared
            let handler = stats.handlerMs
            let e2e = stats.endToEndMs
            if !handler.isEmpty {
                samples.swiftHandlerMsPerKey = handler.reduce(0, +) / Double(handler.count)
            }
            if !e2e.isEmpty {
                samples.endToEndMsPerKey = e2e.reduce(0, +) / Double(e2e.count)
            }
        #endif
    }

    /// Polls the run loop until the delegate has received `expected`
    /// content-change callbacks, failing after 120 seconds.
    private func waitForContentChanges(expected: Int, delegate: CountingDelegate) {
        let deadline = Date().addingTimeInterval(120)
        while (delegate.contentChangeCount < expected || !handlerStatsSettled(expected))
            && Date() < deadline
        {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        if delegate.contentChangeCount != expected {
            XCTFail(
                "Received \(delegate.contentChangeCount) of \(expected) content changes")
        }
    }

    private func handlerStatsSettled(_ expected: Int) -> Bool {
        #if DEBUG
            return KeystrokeBenchStats.shared.handlerMs.count >= expected
        #else
            return true
        #endif
    }

    private func assertContentKind(
        mode: String, expectedCount: Int, delegate: CountingDelegate
    ) {
        // Legacy mode sends the full text on every callback; incremental
        // mode sends only the dirty signal (nil content).
        XCTAssertEqual(delegate.contentChangeCount, expectedCount)
        if mode == "legacy" {
            XCTAssertEqual(delegate.nonNilContentCount, expectedCount)
            XCTAssertEqual(delegate.nilContentCount, 0)
        } else {
            XCTAssertEqual(delegate.nilContentCount, expectedCount)
            XCTAssertEqual(delegate.nonNilContentCount, 0)
        }
    }
}

final class CountingDelegate: EditorImplementationDelegate {

    var initialisingExpectation: XCTestExpectation?
    private(set) var contentChangeCount = 0
    private(set) var nilContentCount = 0
    private(set) var nonNilContentCount = 0
    private(set) var hasFinishedInitialising = false

    func reset() {
        #if DEBUG
            KeystrokeBenchStats.shared.reset()
        #endif
        contentChangeCount = 0
        nilContentCount = 0
        nonNilContentCount = 0
    }

    func didEnterFocus() {}

    func didFinishInitialising() {
        hasFinishedInitialising = true
        initialisingExpectation?.fulfill()
    }

    func editorImplementation(requestTextForDiffForModelURL url: String, ignoreCache: Bool)
        async -> String?
    {
        nil
    }

    func editorImplementation(
        contentDidChangeForModelURL url: String, content: String?, versionID: Int
    ) {
        contentChangeCount += 1
        if content == nil {
            nilContentCount += 1
        } else {
            nonNilContentCount += 1
        }
    }

    func editorImplementation(cursorPositionDidChange line: Int, column: Int) {}

    func editorImplementation(onOpenURL url: String) {}

    func editorImplementation(languageServerDidDisconnect languageIdentifier: String) {}

    func editorImplementation(markersDidUpdate markers: [MonacoEditorMarker]) {}

    func editorImplementation(vimModeEvent id: String, userInfo: [String: Any]) {}
}

/// Per-keystroke bridge costs collected inside the measure block, reported
/// to Xcode as extra metrics next to the wall-clock time. Wall-clock time for
/// the whole run is dominated by the benchmark's own per-key setTimeout and
/// layout work, which hides the bridge cost this change targets.
nonisolated final class BridgeSamples: @unchecked Sendable {
    static let shared = BridgeSamples()
    private let lock = NSLock()
    private var _jsBridgeMsPerKey: Double = 0
    private var _swiftHandlerMsPerKey: Double = 0
    private var _endToEndMsPerKey: Double = 0
    private var _finished: [String: [Double]] = [:]

    var jsBridgeMsPerKey: Double {
        get { lock.withLock { _jsBridgeMsPerKey } }
        set { lock.withLock { _jsBridgeMsPerKey = newValue } }
    }
    var swiftHandlerMsPerKey: Double {
        get { lock.withLock { _swiftHandlerMsPerKey } }
        set { lock.withLock { _swiftHandlerMsPerKey = newValue } }
    }
    var endToEndMsPerKey: Double {
        get { lock.withLock { _endToEndMsPerKey } }
        set { lock.withLock { _endToEndMsPerKey = newValue } }
    }

    func reset() { lock.withLock { _finished.removeAll() } }

    /// Values captured at the end of each measured iteration, per metric
    /// kind. Xcode asks for the measurements only after the iterations are
    /// done, so each iteration's value is saved when it finishes.
    func append(_ value: Double, for key: String) {
        lock.withLock { _finished[key, default: []].append(value) }
    }

    func popFirst(for key: String) -> Double {
        lock.withLock {
            var queue = _finished[key] ?? []
            let value = queue.isEmpty ? 0 : queue.removeFirst()
            _finished[key] = queue
            return value
        }
    }
}

/// A custom XCTMetric that reports one value from `BridgeSamples`.
nonisolated final class BridgeCostMetric: NSObject, XCTMetric {
    enum Kind { case jsBridge, swiftHandler, endToEnd }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }

    func copy(with zone: NSZone? = nil) -> Any { BridgeCostMetric(kind) }
    func willBeginMeasuring() {}

    func didStopMeasuring() {
        let samples = BridgeSamples.shared
        let value: Double
        switch kind {
        case .jsBridge: value = samples.jsBridgeMsPerKey
        case .swiftHandler: value = samples.swiftHandlerMsPerKey
        case .endToEnd: value = samples.endToEndMsPerKey
        }
        samples.append(value, for: "\(kind)")
    }

    func reportMeasurements(
        from startTime: XCTPerformanceMeasurementTimestamp,
        to endTime: XCTPerformanceMeasurementTimestamp
    ) throws -> [XCTPerformanceMeasurement] {
        let samples = BridgeSamples.shared
        let (id, name): (String, String)
        switch kind {
        case .jsBridge:
            (id, name) = (
                "codeapp.bridge.js", "JS bridge cost per key (getValue + postMessage)"
            )
        case .swiftHandler:
            (id, name) = ("codeapp.bridge.swift", "Swift message handler per key")
        case .endToEnd:
            (id, name) = ("codeapp.bridge.e2e", "JS-to-Swift latency per key")
        }
        let value = samples.popFirst(for: "\(kind)")
        return [
            XCTPerformanceMeasurement(
                identifier: id, displayName: name, doubleValue: value, unitSymbol: "ms",
                polarity: .prefersSmaller)
        ]
    }
}
