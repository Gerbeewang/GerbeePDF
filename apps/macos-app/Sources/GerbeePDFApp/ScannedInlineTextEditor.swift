// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import SwiftUI
import AppKit
import PDFConvertKit

/// 原生文本系统处理输入/输入法，保原字模式只画选区和光标，不用系统字体覆盖扫描图。
struct ScannedInlineTextEditor: NSViewRepresentable {
    @Binding var block: EditableTextBlock
    let pageSize: CGSize
    let zoom: CGFloat
    let undoDraft: () -> Void
    let redoDraft: () -> Void

    func makeNSView(context: Context) -> ScannedInlineTextView {
        let view = ScannedInlineTextView(frame: .zero, textContainer: nil)
        view.configure(block: block, pageSize: pageSize, zoom: zoom)
        view.onReplacement = { range, replacement in
            var updated = self.block
            guard updated.replaceText(inUTF16Range: range, with: replacement) else { return nil }
            self.block = updated
            return updated
        }
        view.onUndoDraft = undoDraft
        view.onRedoDraft = redoDraft
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil else { return }
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ view: ScannedInlineTextView, context: Context) {
        view.onReplacement = { range, replacement in
            var updated = self.block
            guard updated.replaceText(inUTF16Range: range, with: replacement) else { return nil }
            self.block = updated
            return updated
        }
        view.onUndoDraft = undoDraft
        view.onRedoDraft = redoDraft
        view.configure(block: block, pageSize: pageSize, zoom: zoom)
    }
}

/// NSTextView 的逻辑字符串与实际扫描字框分离，删除后留下的空隙不参与重新排版。
final class ScannedInlineTextView: NSTextView {
    private(set) var block: EditableTextBlock?
    private var zoom: CGFloat = 1
    private var localDisplayRect: CGRect = .zero
    private var mouseSelectionAnchor: Int?
    private var selectionTimer: Timer?
    private var caretVisible = true
    private var synchronizing = false
    // NSTextContainer 对 layoutManager、layoutManager 对 textStorage 都是弱引用。
    private var ownedTextStorage: NSTextStorage?
    var onReplacement: ((NSRange, String) -> EditableTextBlock?)?
    var onUndoDraft: (() -> Void)?
    var onRedoDraft: (() -> Void)?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        let resolvedContainer: NSTextContainer
        let backingStorage: NSTextStorage?
        if let container {
            resolvedContainer = container
            backingStorage = container.layoutManager?.textStorage
        } else {
            let storage = NSTextStorage()
            let manager = NSLayoutManager()
            resolvedContainer = NSTextContainer(size: NSSize(width: max(1, frameRect.width), height: .greatestFiniteMagnitude))
            storage.addLayoutManager(manager)
            manager.addTextContainer(resolvedContainer)
            backingStorage = storage
        }
        super.init(frame: frameRect, textContainer: resolvedContainer)
        ownedTextStorage = backingStorage
        isEditable = true
        isSelectable = true
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        usesRuler = false
        usesInspectorBar = false
        allowsUndo = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        isHorizontallyResizable = false
        isVerticallyResizable = true
        setAccessibilityLabel("扫描文字就地编辑")
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    deinit {
        selectionTimer?.invalidate()
    }

    private var preservesPixels: Bool { block?.preservesScannedPixels == true && !hasMarkedText() }

    func configure(block: EditableTextBlock, pageSize: CGSize, zoom: CGFloat) {
        self.block = block
        self.zoom = max(0.01, zoom)
        localDisplayRect = block.editedBoundsDisplay
        let nextFont = NSFont(name: block.selectedFontName, size: max(4, block.fontSize * self.zoom))
            ?? NSFont.systemFont(ofSize: max(4, block.fontSize * self.zoom))
        if font != nextFont { font = nextFont }
        let rgba = block.colorRGBA
        textColor = NSColor(srgbRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba.count > 3 ? rgba[3] : 1)
        if !string.utf16.elementsEqual(block.editedText.utf16), !hasMarkedText() {
            let selection = selectedRange()
            synchronizing = true
            string = block.editedText
            let length = string.utf16.count
            setSelectedRange(NSRange(location: min(selection.location, length), length: min(selection.length, max(0, length - min(selection.location, length)))))
            synchronizing = false
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        if preservesPixels {
            return NSSize(width: NSView.noIntrinsicMetric, height: max(18, localDisplayRect.height * zoom))
        }
        guard let manager = layoutManager, let container = textContainer else { return super.intrinsicContentSize }
        manager.ensureLayout(for: container)
        return NSSize(width: NSView.noIntrinsicMetric, height: max(18, ceil(manager.usedRect(for: container).height)))
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard !synchronizing else { return true }
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        if let replacementString {
            guard let updated = onReplacement?(affectedCharRange, replacementString) else { return false }
            block = updated
        }
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        caretVisible = true
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelectingFlag)
        caretVisible = true
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            selectionTimer?.invalidate()
            selectionTimer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.caretVisible.toggle()
                    self.needsDisplay = true
                }
            }
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            selectionTimer?.invalidate()
            selectionTimer = nil
            needsDisplay = true
        }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        if handleDraftUndo(event) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleDraftUndo(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleDraftUndo(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.contains(.command), !modifiers.contains(.control), !modifiers.contains(.option),
              event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
        if modifiers.contains(.shift) { onRedoDraft?() } else { onUndoDraft?() }
        return true
    }

    override func changeColor(_ sender: Any?) {}
    override func changeFont(_ sender: Any?) {}

    override func draw(_ dirtyRect: NSRect) {
        guard preservesPixels, let block else {
            super.draw(dirtyRect)
            return
        }
        let selection = selectedRange()
        let active = window?.firstResponder === self
        if selection.length > 0 {
            (active ? NSColor.selectedTextBackgroundColor.withAlphaComponent(0.30) : NSColor.unemphasizedSelectedTextBackgroundColor.withAlphaComponent(0.25)).setFill()
            for rect in block.characterBoundsDisplay(inUTF16Range: selection) {
                NSBezierPath(rect: viewRect(forDisplayRect: rect)).fill()
            }
        } else if active, caretVisible {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(rect: caretRect(atUTF16Index: selection.location)).fill()
        }
    }

    func viewRect(forDisplayRect rect: CGRect) -> CGRect {
        CGRect(x: (rect.minX - localDisplayRect.minX) * zoom,
               y: (localDisplayRect.maxY - rect.maxY) * zoom,
               width: max(1, rect.width * zoom), height: max(1, rect.height * zoom))
    }

    func caretRect(atUTF16Index index: Int) -> CGRect {
        guard let block else { return .zero }
        let ranges = block.currentCharacterUTF16Ranges
        let rects = block.currentCharacterBoundsDisplay
        let valid = zip(ranges, rects).filter { !$0.1.isNull && !$0.1.isEmpty }
        let trailing = valid.first { index <= $0.0.location }
        let leading = valid.last { $0.0.location + $0.0.length <= index }
        let chosen: CGRect
        let x: CGFloat
        if let trailing {
            chosen = trailing.1
            x = chosen.minX
        } else if let leading {
            chosen = leading.1
            x = chosen.maxX
        } else {
            chosen = localDisplayRect
            x = block.originalInkLeftDisplayX ?? chosen.minX
        }
        let rect = viewRect(forDisplayRect: chosen)
        return CGRect(x: (x - localDisplayRect.minX) * zoom, y: max(0, rect.minY - 1), width: max(1, zoom * 0.7), height: max(12, rect.height + 2))
    }

    private func insertionIndex(at point: NSPoint) -> Int? {
        let display = CGPoint(x: point.x / zoom + localDisplayRect.minX,
                              y: localDisplayRect.maxY - point.y / zoom)
        return block?.nearestUTF16InsertionIndex(atDisplayPoint: display)
    }

    override func mouseDown(with event: NSEvent) {
        guard preservesPixels, let index = insertionIndex(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        let previous = selectedRange()
        if event.clickCount >= 3 {
            mouseSelectionAnchor = 0
            setSelectedRange(NSRange(location: 0, length: string.utf16.count))
        } else if event.clickCount == 2, !string.isEmpty {
            let range = selectionRange(forProposedRange: NSRange(location: min(index, string.utf16.count - 1), length: 0), granularity: .selectByWord)
            mouseSelectionAnchor = range.location
            setSelectedRange(range)
        } else {
            let anchor = event.modifierFlags.contains(.shift) ? previous.location : index
            mouseSelectionAnchor = anchor
            setSelectedRange(NSRange(location: min(anchor, index), length: abs(index - anchor)))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard preservesPixels, let anchor = mouseSelectionAnchor,
              let index = insertionIndex(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDragged(with: event)
            return
        }
        setSelectedRange(NSRange(location: min(anchor, index), length: abs(index - anchor)))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if mouseSelectionAnchor != nil {
            mouseSelectionAnchor = nil
        } else {
            super.mouseUp(with: event)
        }
    }

    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard preservesPixels, let window else { return super.firstRect(forCharacterRange: range, actualRange: actualRange) }
        actualRange?.pointee = NSRange(location: min(range.location, string.utf16.count), length: 0)
        return window.convertToScreen(convert(caretRect(atUTF16Index: min(range.location, string.utf16.count)), to: nil))
    }

    override func characterIndex(for point: NSPoint) -> Int {
        guard preservesPixels, let window else { return super.characterIndex(for: point) }
        let windowPoint = window.convertPoint(fromScreen: point)
        return insertionIndex(at: convert(windowPoint, from: nil)) ?? 0
    }
}
