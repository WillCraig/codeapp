import UIKit
import XCTest

@testable import CodeUI

final class EditorContentSyncTests: XCTestCase {

    override func setUpWithError() throws {
        // Clean all UserDefaults
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
    }

    @MainActor
    func testContentChangeWithoutTextMarksEditorStale() {
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url = URL(fileURLWithPath: "/tmp/a.txt")
        let editor = TextEditorInstance(editor: stub, url: url, content: "old")
        app.appendAndFocusNewEditor(editor: editor)

        app.editorImplementation(
            contentDidChangeForModelURL: url.absoluteString, content: nil, versionID: 2)

        XCTAssertTrue(editor.contentIsStale)
        XCTAssertEqual(editor.currentVersionId, 2)
        XCTAssertEqual(editor.content, "old")
    }

    @MainActor
    func testContentChangeWithTextKeepsEditorFresh() {
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url = URL(fileURLWithPath: "/tmp/a.txt")
        let editor = TextEditorInstance(editor: stub, url: url, content: "old")
        editor.contentIsStale = true
        app.appendAndFocusNewEditor(editor: editor)

        app.editorImplementation(
            contentDidChangeForModelURL: url.absoluteString, content: "new", versionID: 2)

        XCTAssertFalse(editor.contentIsStale)
        XCTAssertEqual(editor.currentVersionId, 2)
        XCTAssertEqual(editor.content, "new")
    }

    @MainActor
    func testLegacyMessageCarriesContentAndIncrementalMessageDoesNot() {
        // Swift-side contract for the live sync-mode toggle: a legacy
        // message carries the full text (non-nil content, editor fresh),
        // an incremental message carries none (nil content, editor stale).
        // The JS side of the toggle is covered by
        // KeystrokePerformanceTests.testLiveSyncModeToggle*.
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url = URL(fileURLWithPath: "/tmp/a.txt")
        let editor = TextEditorInstance(editor: stub, url: url, content: "old")
        app.appendAndFocusNewEditor(editor: editor)

        app.editorImplementation(
            contentDidChangeForModelURL: url.absoluteString, content: "full text", versionID: 2)
        XCTAssertFalse(editor.contentIsStale)
        XCTAssertEqual(editor.content, "full text")
        XCTAssertEqual(editor.currentVersionId, 2)

        app.editorImplementation(
            contentDidChangeForModelURL: url.absoluteString, content: nil, versionID: 3)
        XCTAssertTrue(editor.contentIsStale)
        XCTAssertEqual(editor.content, "full text")
        XCTAssertEqual(editor.currentVersionId, 3)
    }

    @MainActor
    func testCurrentContentFetchesLazilyAndClearsStaleFlag() async {
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url = URL(fileURLWithPath: "/tmp/a.txt")
        let editor = TextEditorInstance(editor: stub, url: url, content: "old")
        editor.contentIsStale = true
        stub.texts[url.absoluteString] = "fresh"

        let content = await app.currentContent(of: editor)
        XCTAssertEqual(content, "fresh")
        XCTAssertFalse(editor.contentIsStale)
        XCTAssertEqual(stub.fetchCount, 1)

        let secondContent = await app.currentContent(of: editor)
        XCTAssertEqual(secondContent, "fresh")
        XCTAssertEqual(stub.fetchCount, 1)
    }

    @MainActor
    func testCurrentContentKeepsStaleFlagIfEditedDuringFetch() async {
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url = URL(fileURLWithPath: "/tmp/a.txt")
        let editor = TextEditorInstance(editor: stub, url: url, content: "old")
        editor.contentIsStale = true
        editor.currentVersionId = 2
        stub.texts[url.absoluteString] = "fresh"
        // Simulate typing while the fetch is in flight.
        stub.onFetch = { [weak editor] in
            guard let editor else { return }
            editor.currentVersionId += 1
        }

        _ = await app.currentContent(of: editor)

        XCTAssertEqual(editor.currentVersionId, 3)
        XCTAssertEqual(editor.content, "fresh")
        XCTAssertTrue(editor.contentIsStale)
    }

    @MainActor
    func testCurrentContentKeepsOldTextWhenImplementationHasNoModel() async {
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url = URL(fileURLWithPath: "/tmp/a.txt")
        let editor = TextEditorInstance(editor: stub, url: url, content: "old")
        editor.contentIsStale = true
        // stub.texts has no entry for url, so getValueForModel returns nil.

        let content = await app.currentContent(of: editor)

        XCTAssertEqual(content, "old")
        XCTAssertEqual(editor.content, "old")
        XCTAssertTrue(editor.contentIsStale)
        XCTAssertEqual(stub.fetchCount, 1)
    }

    @MainActor
    func testFlushStaleContentFetchesEveryStaleEditor() async {
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url1 = URL(fileURLWithPath: "/tmp/a.txt")
        let url2 = URL(fileURLWithPath: "/tmp/b.txt")
        let editor1 = TextEditorInstance(editor: stub, url: url1, content: "old1")
        let editor2 = TextEditorInstance(editor: stub, url: url2, content: "old2")
        // Append while fresh so that only flushStaleContent() fetches below.
        app.appendAndFocusNewEditor(editor: editor1, alwaysInNewTab: true)
        app.appendAndFocusNewEditor(editor: editor2, alwaysInNewTab: true)

        // Let the tab-switch tasks started by appendAndFocusNewEditor finish before counting.
        try? await Task.sleep(nanoseconds: 200_000_000)
        stub.fetchCount = 0

        editor1.contentIsStale = true
        editor2.contentIsStale = true
        stub.texts[url1.absoluteString] = "fresh1"
        stub.texts[url2.absoluteString] = "fresh2"

        await app.flushStaleContent()

        XCTAssertEqual(stub.fetchCount, 2)
        XCTAssertEqual(editor1.content, "fresh1")
        XCTAssertEqual(editor2.content, "fresh2")
        XCTAssertFalse(editor1.contentIsStale)
        XCTAssertFalse(editor2.contentIsStale)
    }

    @MainActor
    func testSaveWritesFetchedTextAndRecordsCapturedVersion() async throws {
        let app = MainApp()
        let stub = StubEditorImplementation()
        app.monacoInstance = stub

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("EditorContentSyncTests-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try "old".write(to: url, atomically: true, encoding: .utf8)

        let editor = TextEditorInstance(editor: stub, url: url, content: "old")
        editor.contentIsStale = true
        editor.currentVersionId = 3
        editor.lastSavedVersionId = 1
        stub.texts[url.absoluteString] = "fresh"
        app.appendAndFocusNewEditor(editor: editor)

        // MainApp's init also opens a placeholder editor from a task, which can take
        // focus after the call above. Wait for the tab-switch tasks, then make sure the
        // editor under test is the active one; saveCurrentFile() saves the active editor.
        try? await Task.sleep(nanoseconds: 200_000_000)
        app.activeEditor = editor
        try? await Task.sleep(nanoseconds: 200_000_000)
        editor.contentIsStale = true
        stub.texts[url.absoluteString] = "fresh"

        // saveTextEditor(editor:overwrite:) is private, so drive it through
        // saveCurrentFile(), which saves the active editor. Its overwrite check
        // passes because lastSavedDate is nil, so the fetched text is written
        // through workSpaceStorage's file provider for this file:// URL.
        await app.saveCurrentFile()

        XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), "fresh")
        XCTAssertEqual(editor.lastSavedVersionId, 3)
        XCTAssertTrue(editor.isSaved)
        XCTAssertFalse(editor.contentIsStale)
    }
}

final class StubEditorImplementation: EditorImplementation {

    var view: UIView { UIView() }
    var options = EditorOptions()
    var theme = EditorTheme(dark: nil, light: nil)
    weak var delegate: EditorImplementationDelegate?

    var texts: [String: String] = [:]
    var fetchCount = 0
    var onFetch: (() -> Void)?

    func setModel(url: String) async {}
    func setModelToEmpty() async {}
    func createNewModel(url: String, value: String) async {}
    func renameModel(oldURL: String, updatedURL: String) async {}
    func setValueForModel(url: String, value: String) async {}

    func getValueForModel(url: String) async -> String? {
        fetchCount += 1
        onFetch?()
        return texts[url]
    }

    func removeAllModels() async {}
    func getViewState() async -> String { "" }
    func setVSTheme(theme: Theme) async {}
    func focus() async {}
    func blur() async {}
    func searchTermInEditor(term: String) async {}
    func scrollToLine(line: Int) async {}
    func openSearchWidget() async {}
    func undo() async {}
    func redo() async {}
    func getSelectedValue() async -> String { "" }
    func pasteText(text: String) async {}
    func insertTextAtCurrentCursor(text: String) async {}
    func moveCursor(direction: CursorDirection) async {}
    func editorInFocus() async -> Bool { false }
    func invalidateDecorations() async {}

    func switchToDiffMode(
        originalContent: String, modifiedContent: String, originalUrl: String, modifiedUrl: String
    ) async {}

    func switchToInlineDiffView() async {}
    func switchToNormalMode() async {}
    func moveToNextDiff() async {}
    func moveToPreviousDiff() async {}
    func isEditorInDiffMode() async -> Bool { false }

    func connectLanguageService(
        serverURL: URL, serverArgs: [String], pwd: URL, languageIdentifier: String
    ) {}

    func disconnectLanguageService() {}

    var isLanguageServiceConnected: Bool {
        get async { false }
    }

    func _applyCustomShortcuts() async {}
    func _toggleCommandPalatte() async {}
    func _toggleGoToLineWidget() async {}
    func _restoreEditorState(state: String) async {}
    func _getMonacoActions() async -> [MonacoEditorAction] { [] }
}
