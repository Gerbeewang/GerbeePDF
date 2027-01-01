// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import XCTest
import AppKit
import PDFConvertKit
@testable import GerbeePDFApp

/// 实际 NSTextView 输入链路回归；Core 字符映射通过并不代表活动编辑态保留了原字。
final class ScannedInlineEditorTests: XCTestCase {
    @MainActor
    private func makeBlock(text: String = "AAA 1122") -> EditableTextBlock {
        let match = PDFFontMatcher.match(pdfFontName: "Helvetica", sampleText: text, size: 18)
        let boxes = Array(text.enumerated()).map { index, _ in
            CGRect(x: 40 + CGFloat(index) * 15, y: 100, width: 11, height: 18)
        }
        let rect = CGRect(x: 40, y: 100, width: CGFloat(text.count) * 15, height: 18)
        return EditableTextBlock(
            pageIndex: 0, originalText: text, editedText: text,
            originalBoundsDisplay: rect, editedBoundsDisplay: rect,
            originalPDFFontName: match.cleanPDFFontName, fontMatch: match,
            selectedFontName: match.matchedFontName, originalFontSize: 18, fontSize: 18,
            originalColorRGBA: [0, 0, 0, 1], colorRGBA: [0, 0, 0, 1],
            backgroundColorRGBA: [0.96, 0.95, 0.94, 1], isNewBlock: false,
            isScannedBlock: true, ocrConfidence: 1,
            originalBaselineDisplayY: 102, originalInkLeftDisplayX: 40,
            ocrCharBoundsDisplay: boxes
        )
    }

    @MainActor
    private func makeEditor(state: AppState, block: EditableTextBlock) -> ScannedInlineTextView {
        state.textEditBlocksByPage = [0: [block]]
        let editor = ScannedInlineTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 30), textContainer: nil)
        editor.configure(block: block, pageSize: CGSize(width: 612, height: 792), zoom: 2)
        editor.onReplacement = { range, replacement in
            guard var current = state.textEditBlocksByPage[0]?.first,
                  current.replaceText(inUTF16Range: range, with: replacement) else { return nil }
            state.recordTextEditDraftSnapshot()
            state.textEditBlocksByPage = [0: [current]]
            return current
        }
        editor.onUndoDraft = { state.undoTextEditDraft() }
        editor.onRedoDraft = { state.redoTextEditDraft() }
        return editor
    }

    @MainActor
    private func sync(_ editor: ScannedInlineTextView, state: AppState) throws -> EditableTextBlock {
        let block = try XCTUnwrap(state.textEditBlocksByPage[0]?.first)
        editor.configure(block: block, pageSize: CGSize(width: 612, height: 792), zoom: 2)
        return block
    }

    @MainActor
    func testNativeBackspaceDeletesSelectedRepeatedCharacterWithoutMovingOtherGlyphs() throws {
        let state = AppState()
        defer { state.dispose() }
        let original = makeBlock()
        let editor = makeEditor(state: state, block: original)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.deleteBackward(nil)
        let updated = try sync(editor, state: state)

        XCTAssertEqual(editor.string, "AA 1122")
        XCTAssertTrue(updated.preservesScannedPixels)
        XCTAssertEqual(updated.currentCharacterBoundsDisplay, Array(original.ocrCharBoundsDisplay.dropFirst()))
        XCTAssertEqual(editor.viewRect(forDisplayRect: updated.currentCharacterBoundsDisplay[0]).minX, 30, accuracy: 0.001)
        XCTAssertEqual(editor.caretRect(atUTF16Index: 0).minX, 30, accuracy: 0.001)
    }

    @MainActor
    func testForwardDeleteAndMultiCharacterSelectionPreserveExactIdentity() throws {
        let state = AppState()
        defer { state.dispose() }
        let original = makeBlock()
        let editor = makeEditor(state: state, block: original)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.deleteForward(nil)
        _ = try sync(editor, state: state)
        editor.setSelectedRange(NSRange(location: 3, length: 2))
        editor.deleteBackward(nil)
        let updated = try sync(editor, state: state)

        XCTAssertEqual(editor.string, "AA 22")
        XCTAssertTrue(updated.preservesScannedPixels)
        let retained = [1, 2, 3, 6, 7].map { original.ocrCharBoundsDisplay[$0] }
        XCTAssertEqual(updated.currentCharacterBoundsDisplay, retained)
        XCTAssertEqual(updated.characterBoundsDisplay(inUTF16Range: NSRange(location: 3, length: 2)), Array(retained.suffix(2)))
    }

    @MainActor
    func testDraftUndoRedoRestoresScannedCharacterIdentityInActualEditor() throws {
        let state = AppState()
        defer { state.dispose() }
        let original = makeBlock(text: "AAA")
        let editor = makeEditor(state: state, block: original)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.deleteBackward(nil)
        _ = try sync(editor, state: state)

        editor.onUndoDraft?()
        let restored = try sync(editor, state: state)
        XCTAssertEqual(editor.string, "AAA")
        XCTAssertFalse(restored.isModified)
        XCTAssertEqual(restored.currentCharacterBoundsDisplay, original.ocrCharBoundsDisplay)

        editor.onRedoDraft?()
        let redone = try sync(editor, state: state)
        XCTAssertEqual(editor.string, "AA")
        XCTAssertTrue(redone.preservesScannedPixels)
        XCTAssertEqual(redone.currentCharacterBoundsDisplay, Array(original.ocrCharBoundsDisplay.dropFirst()))
    }

    @MainActor
    func testNativeSelectAllDeleteKeepsEmptyScannedBlockEditable() throws {
        let state = AppState()
        defer { state.dispose() }
        let editor = makeEditor(state: state, block: makeBlock())
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        let emptied = try sync(editor, state: state)

        XCTAssertEqual(editor.string, "")
        XCTAssertTrue(emptied.preservesScannedPixels)
        XCTAssertTrue(emptied.isPureDeletionEdit)
        XCTAssertTrue(emptied.currentCharacterBoundsDisplay.isEmpty)
        XCTAssertGreaterThan(editor.caretRect(atUTF16Index: 0).height, 0)
    }

    @MainActor
    private func assertCanonicalReplacementAndFollowingDeletion(originalAccent: String, replacementAccent: String) throws {
        let state = AppState()
        defer { state.dispose() }
        let original = makeBlock(text: "A" + originalAccent + "B")
        let editor = makeEditor(state: state, block: original)
        let replacementRange = NSRange(location: 1, length: originalAccent.utf16.count)
        editor.setSelectedRange(replacementRange)
        editor.insertText(replacementAccent, replacementRange: replacementRange)
        let updated = try sync(editor, state: state)
        let expected = "A" + replacementAccent + "B"

        XCTAssertEqual(Array(editor.string.utf16), Array(expected.utf16))
        XCTAssertEqual(Array(updated.editedText.utf16), Array(expected.utf16), "模型必须接收原生输入的实际 UTF-16，而非将规范等价替换当作 no-op")
        XCTAssertTrue(updated.isModified)
        XCTAssertFalse(updated.preservesScannedPixels)

        // 先删替换后的完整字素，再删其后字符，确保后续原生范围始终与模型一致。
        editor.setSelectedRange(NSRange(location: 1 + replacementAccent.utf16.count, length: 0))
        editor.deleteBackward(nil)
        let deletedAccent = try sync(editor, state: state)
        XCTAssertEqual(Array(editor.string.utf16), Array("AB".utf16))
        XCTAssertEqual(Array(deletedAccent.editedText.utf16), Array("AB".utf16))
        XCTAssertTrue(deletedAccent.preservesScannedPixels)
        XCTAssertEqual(deletedAccent.currentCharacterBoundsDisplay, [original.ocrCharBoundsDisplay[0], original.ocrCharBoundsDisplay[2]])

        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.deleteForward(nil)
        let deletedFollowing = try sync(editor, state: state)
        XCTAssertEqual(Array(editor.string.utf16), Array("A".utf16))
        XCTAssertEqual(Array(deletedFollowing.editedText.utf16), Array("A".utf16))
        XCTAssertTrue(deletedFollowing.preservesScannedPixels)
        XCTAssertEqual(deletedFollowing.currentCharacterBoundsDisplay, [original.ocrCharBoundsDisplay[0]])
    }

    @MainActor
    func testNativeNFDToNFCReplacementKeepsUTF16InSyncForFollowingDeletion() throws {
        try assertCanonicalReplacementAndFollowingDeletion(originalAccent: "e\u{301}", replacementAccent: "\u{E9}")
    }

    @MainActor
    func testNativeNFCToNFDReplacementKeepsUTF16InSyncForFollowingDeletion() throws {
        try assertCanonicalReplacementAndFollowingDeletion(originalAccent: "\u{E9}", replacementAccent: "e\u{301}")
    }

    @MainActor
    private func assertConfigureSynchronizesCanonicalUTF16(originalAccent: String, inputAccent: String) throws {
        let state = AppState()
        defer { state.dispose() }
        let original = makeBlock(text: "A" + originalAccent + "B")
        let editor = makeEditor(state: state, block: original)
        let nativeText = "A" + inputAccent + "B"
        editor.string = nativeText
        editor.setSelectedRange(NSRange(location: nativeText.utf16.count, length: 0))

        let configured = try sync(editor, state: state)
        XCTAssertEqual(Array(editor.string.utf16), Array(original.originalText.utf16), "configure 必须纠正规范等价但 UTF-16 不同的原生字符串")
        XCTAssertEqual(Array(configured.editedText.utf16), Array(original.originalText.utf16))
        XCTAssertTrue(configured.preservesScannedPixels)
        XCTAssertFalse(configured.isModified)
        XCTAssertLessThanOrEqual(NSMaxRange(editor.selectedRange()), original.originalText.utf16.count)

        editor.setSelectedRange(NSRange(location: 1 + originalAccent.utf16.count, length: 0))
        editor.deleteForward(nil)
        let deleted = try sync(editor, state: state)
        XCTAssertEqual(Array(editor.string.utf16), Array(("A" + originalAccent).utf16))
        XCTAssertEqual(Array(deleted.editedText.utf16), Array(("A" + originalAccent).utf16))
        XCTAssertEqual(deleted.currentCharacterBoundsDisplay, Array(original.ocrCharBoundsDisplay.prefix(2)))
    }

    @MainActor
    func testConfigureRestoresNFDModelUTF16BeforeFollowingNativeDeletion() throws {
        try assertConfigureSynchronizesCanonicalUTF16(originalAccent: "e\u{301}", inputAccent: "\u{E9}")
    }

    @MainActor
    func testConfigureRestoresNFCModelUTF16BeforeFollowingNativeDeletion() throws {
        try assertConfigureSynchronizesCanonicalUTF16(originalAccent: "\u{E9}", inputAccent: "e\u{301}")
    }

    @MainActor
    func testRestoreOriginalAfterReinsertingRepeatedGlyphRestoresPixelIdentityAndFollowingDeletion() throws {
        let state = AppState()
        defer { state.dispose() }
        let original = makeBlock(text: "AAA")
        let editor = makeEditor(state: state, block: original)
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.deleteBackward(nil)
        _ = try sync(editor, state: state)
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.insertText("A", replacementRange: editor.selectedRange())
        var restored = try sync(editor, state: state)
        XCTAssertEqual(restored.editedText, "AAA")
        XCTAssertTrue(restored.isModified)
        XCTAssertFalse(restored.preservesScannedPixels)

        // 使用「还原此块」按钮的同一个模型入口，不复制按钮逻辑到测试中。
        restored.restoreOriginal()
        state.textEditBlocksByPage = [0: [restored]]
        _ = try sync(editor, state: state)
        XCTAssertEqual(Array(restored.editedText.utf16), Array(original.originalText.utf16))
        XCTAssertFalse(restored.isModified)
        XCTAssertTrue(restored.preservesScannedPixels)
        XCTAssertEqual(restored.currentCharacterBoundsDisplay, original.ocrCharBoundsDisplay)
        XCTAssertTrue(restored.pureDeletionPatchRects(pageSize: CGSize(width: 612, height: 792)).isEmpty)

        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.deleteBackward(nil)
        let deletedAgain = try sync(editor, state: state)
        XCTAssertEqual(deletedAgain.editedText, "AA")
        XCTAssertTrue(deletedAgain.preservesScannedPixels)
        XCTAssertEqual(deletedAgain.currentCharacterBoundsDisplay, [original.ocrCharBoundsDisplay[0], original.ocrCharBoundsDisplay[2]])
    }

    @MainActor
    func testReplacementLeavesPixelPreservingModeAndDoesNotAliasOriginalGlyph() throws {
        let state = AppState()
        defer { state.dispose() }
        let editor = makeEditor(state: state, block: makeBlock(text: "AAA"))
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.insertText("Z", replacementRange: editor.selectedRange())
        let updated = try sync(editor, state: state)

        XCTAssertEqual(editor.string, "AZA")
        XCTAssertTrue(updated.isModified)
        XCTAssertFalse(updated.preservesScannedPixels)
    }
}
