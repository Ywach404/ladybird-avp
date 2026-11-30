// ladybird-avp: the page view as a text input, so that the system's dictation can write into a page's field.
//
// On the headset the keyboard's microphone for a page's field listened and then wrote nothing while the page view was
// UIKeyInput alone: dictation works on a text document it can read, mark and replace in (UITextInput). The document
// here is a mirror of the focused field, as the engine reports it to input methods after every change (its text up to
// 1024 code units either side of the caret, the caret and the selection's other end), and every edit the system makes
// goes to the page through the engine's own input method calls (marked text, commit with a replacement range, unmark),
// in the order it was made. Typing is unchanged: a key's text and the delete key take the same calls as before.

import UIKit

/// A place in the mirrored text, in UTF-16 code units from the start of the mirror.
final class PageTextPosition: UITextPosition {
    let offset: Int

    init(_ offset: Int) {
        self.offset = offset
    }
}

final class PageTextRange: UITextRange {
    let range: NSRange

    init(_ range: NSRange) {
        self.range = range
    }

    override var start: UITextPosition { PageTextPosition(range.location) }
    override var end: UITextPosition { PageTextPosition(NSMaxRange(range)) }
    override var isEmpty: Bool { range.length == 0 }
}

/// The focused field as this side knows it: a window of its text, where that window starts in the field, the
/// selection and the marked text in the window's offsets.
struct PageTextMirror: Equatable {
    /// The longest text either side of the caret taken from a report; the engine sends at most 1024.
    static let maximumSideLength = 4096

    var isEnabled = false
    var text = ""
    /// The text's length in UTF-16 code units, the unit of every offset here.
    var length: Int { (text as NSString).length }
    /// Where the window starts in the field's whole text.
    var base = 0
    var selection = NSRange(location: 0, length: 0)
    /// Whether the caret is the selection's start (a selection made backwards); the engine's replacements are relative
    /// to the caret.
    var isCaretAtStart = false
    var marked: NSRange?
    /// The caret, in the page view's device pixels.
    var caretRect: CGRect?

    var caret: Int { isCaretAtStart ? selection.location : NSMaxRange(selection) }

    /// The mirror a report describes, or nil for a report that cannot be a field's state. A field's text is the page's
    /// to choose, so every number is checked before it becomes an offset UIKit will use.
    init?(report state: LBTextInputState) {
        isEnabled = state.isEnabled
        guard state.isEnabled else { return }
        let before = state.textBeforeCursor as NSString, after = state.textAfterCursor as NSString
        guard before.length <= Self.maximumSideLength, after.length <= Self.maximumSideLength,
              state.cursor >= before.length, state.cursor <= Int(Int32.max), state.anchor >= 0, state.anchor <= Int(Int32.max) else { return nil }
        text = (before as String) + (after as String)
        base = state.cursor - before.length
        let caret = before.length
        // A selection that reaches past the window is cut at its edge.
        let anchor = min(max(state.anchor - base, 0), length)
        selection = NSRange(location: min(caret, anchor), length: abs(caret - anchor))
        isCaretAtStart = caret < anchor
        if state.hasCaretRect {
            let rect = state.caretRect
            let values = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
            if values.allSatisfy({ $0.isFinite && abs($0) < 1e7 }) && rect.width >= 0 && rect.height >= 0 {
                caretRect = rect
            }
        }
    }

    init() {}

    /// The range kept within the text, never splitting nothing UIKit can see as a negative or past the end.
    func clamped(_ range: NSRange) -> NSRange {
        let start = min(max(range.location, 0), length)
        let end = min(max(range.location + max(range.length, 0), start), length)
        return NSRange(location: start, length: end - start)
    }

    func substring(_ range: NSRange) -> String {
        (text as NSString).substring(with: clamped(range))
    }

    /// The text with the range replaced, the caret after what went in, and no marked text.
    mutating func replace(_ range: NSRange, with replacement: String) {
        let range = clamped(range)
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
        selection = NSRange(location: range.location + (replacement as NSString).length, length: 0)
        isCaretAtStart = false
        marked = nil
    }
}

/// The page view's text input: its mirror, how it keeps up with the page, and the log of every step dictation takes.
@MainActor
final class PageTextInputModel {
    private(set) var mirror = PageTextMirror()
    /// The text the mirror has marked, to tell whether a report still shows it there.
    private var markedText = ""
    /// The engine's newest report, applied once no edit from this side has gone out for a moment.
    private var pendingReport: PageTextMirror?
    private var lastEdit = Date.distantPast
    private var pendingApply: DispatchWorkItem?
    /// How long a report waits after an edit from this side. An edit's own report comes back within a few frames;
    /// dictation sends its edits close together, and a report from between two of them would put back text the
    /// second had already changed in the mirror, under UIKit's feet.
    static let settleTime: TimeInterval = 0.35

    /// Whether dictation is under way, from its placeholder or the keyboard's dictation mode until its result is in.
    var isDictating = false
    /// What the system asked of the document since the field took focus, by call, for the log.
    private var queries: [String: Int] = [:]

    /// Told before and after the mirror changes for a reason other than an edit UIKit made itself.
    var willChange: (() -> Void)?
    var didChange: (() -> Void)?

    /// How many reports were turned down as impossible, for the log and a scripted check.
    private(set) var refusedReports = 0
    /// Whether a report is waiting behind an edit, for a scripted check that waits for the mirror to settle.
    var isSettling: Bool { pendingReport != nil }

    func engineDidReport(_ state: LBTextInputState) {
        guard let report = PageTextMirror(report: state) else {
            refusedReports += 1
            UIScript.log("[ui] text input: a report that cannot be a field's state was turned down (\(refusedReports) so far)")
            return
        }
        if !report.isEnabled {
            if mirror.isEnabled {
                logQueries(reason: "the field lost focus")
            }
            pendingReport = nil
            pendingApply?.cancel()
            set(PageTextMirror(), markedText: "")
            return
        }
        pendingReport = report
        let wait = Self.settleTime - Date().timeIntervalSince(lastEdit)
        if wait <= 0 {
            applyPendingReport()
        } else {
            scheduleApply(after: wait)
        }
    }

    private func scheduleApply(after wait: TimeInterval) {
        pendingApply?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.applyPendingReport() }
        }
        pendingApply = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func applyPendingReport() {
        guard var report = pendingReport else { return }
        pendingReport = nil
        // Marked text stays marked where the report still has it; the engine reports no marked range of its own.
        if let marked = mirror.marked, NSMaxRange(marked) <= report.length, report.substring(marked) == markedText {
            report.marked = marked
        }
        if report.text != mirror.text || report.selection != mirror.selection || report.base != mirror.base {
            if isDictating {
                UIScript.log("[ui] dictation: the page's field now \(report.length) code units, caret \(report.caret) (the mirror had \(mirror.length), caret \(mirror.caret))")
            }
            set(report, markedText: report.marked == nil ? "" : markedText)
        } else {
            mirror.caretRect = report.caretRect
            mirror.isEnabled = report.isEnabled
        }
    }

    private func set(_ new: PageTextMirror, markedText: String) {
        willChange?()
        mirror = new
        self.markedText = markedText
        didChange?()
    }

    /// An edit from this side, already sent to the page: the mirror changes as the page will, and reports wait.
    func didEdit(_ change: (inout PageTextMirror) -> Void) {
        change(&mirror)
        markedText = mirror.marked.map { mirror.substring($0) } ?? ""
        lastEdit = Date()
        if pendingReport != nil {
            scheduleApply(after: Self.settleTime)
        }
    }

    /// A UIKit call that reads the document, counted for the log.
    func noteQuery(_ name: String) {
        queries[name, default: 0] += 1
    }

    func logQueries(reason: String) {
        guard !queries.isEmpty else { return }
        let parts = queries.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        UIScript.log("[ui] text input: the system read the document (\(reason)): \(parts.joined(separator: ", "))")
        queries = [:]
    }
}

// MARK: The page view as a UITextInput

extension PageUIView: UITextInput {
    private var mirror: PageTextMirror { textInput.mirror }

    private func position(_ offset: Int) -> PageTextPosition {
        PageTextPosition(min(max(offset, 0), mirror.length))
    }

    private func offset(of position: UITextPosition) -> Int {
        (position as? PageTextPosition)?.offset ?? 0
    }

    private func nsRange(_ range: UITextRange) -> NSRange {
        let range = (range as? PageTextRange)?.range ?? NSRange(location: 0, length: 0)
        return mirror.clamped(range)
    }

    /// Whether the keyboard is in dictation now, or a dictation result is on its way.
    private var isDictating: Bool {
        textInput.isDictating || textInputMode?.primaryLanguage == "dictation"
    }

    /// One line per edit dictation makes, so that a log from the headset shows which calls it used. Lengths and offsets
    /// only, never the text: the same calls carry what the user types, passwords among it.
    private func logEdit(_ step: String, isDictationStep: Bool = false) {
        UIScript.log("[ui] \(isDictationStep || isDictating ? "dictation" : "text input"): \(step); field \(mirror.length) code units, selection \(mirror.selection.location)+\(mirror.selection.length), marked \(mirror.marked.map { "\($0.location)+\($0.length)" } ?? "none")")
    }

    // MARK: Text

    func text(in range: UITextRange) -> String? {
        textInput.noteQuery("text(in:)")
        return mirror.substring(nsRange(range))
    }

    func replace(_ range: UITextRange, withText text: String) {
        let range = nsRange(range)
        let caret = mirror.caret
        if let marked = mirror.marked, marked == range {
            engine.commit(text, replacementStart: 0, length: 0)
        } else {
            if mirror.marked != nil {
                engine.unmarkText()
                textInput.didEdit { $0.marked = nil }
            }
            // Relative to the caret, which is where the engine measures a replacement from. An empty range at the
            // caret is a plain insertion.
            engine.commit(text, replacementStart: range.location - caret, length: range.length)
        }
        textInput.didEdit { $0.replace(range, with: text) }
        logEdit("replace \(range.location)+\(range.length) with \((text as NSString).length) code units")
    }

    var selectedTextRange: UITextRange? {
        get {
            textInput.noteQuery("selectedTextRange")
            return PageTextRange(mirror.selection)
        }
        set {
            guard let newValue else { return }
            let range = nsRange(newValue)
            guard range != mirror.selection else { return }
            textInput.didEdit {
                $0.selection = range
                $0.isCaretAtStart = false
            }
            logEdit("select \(range.location)+\(range.length)")
            // Inside marked text the selection is the input method's own; the page's caret stays at its end.
            if let marked = mirror.marked, NSLocationInRange(range.location, NSRange(location: marked.location, length: marked.length + 1)) {
                return
            }
            // The engine has no call to move a selection; the field's own does it, on the focused element. Offsets are
            // the whole field's, plain integers, so nothing of the page's text goes into the script.
            let start = mirror.base + range.location, end = mirror.base + NSMaxRange(range)
            engine.evaluate(functionBody: "const e = document.activeElement; if (e && typeof e.setSelectionRange === 'function') { e.setSelectionRange(\(start), \(end)); return 'moved'; } return 'no field';") { answer in
                MainActor.assumeIsolated {
                    UIScript.log("[ui] text input: selection moved in the page: \(answer == "moved" ? "yes" : "no, \(answer == nil ? "no answer" : "not a text field")")")
                }
            }
        }
    }

    // MARK: Marked text

    var markedTextRange: UITextRange? {
        textInput.noteQuery("markedTextRange")
        return mirror.marked.map { PageTextRange($0) }
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        let text = markedText ?? ""
        let length = (text as NSString).length
        let target = mirror.marked ?? mirror.selection
        // Marked text that starts over a selection replaces it: the selection goes first, so that the engine's
        // composition starts at a caret.
        if mirror.marked == nil && target.length > 0 {
            engine.commit("", replacementStart: target.location - mirror.caret, length: target.length)
        }
        engine.setMarkedText(text)
        textInput.didEdit { mirror in
            mirror.replace(target, with: text)
            if length > 0 {
                mirror.marked = NSRange(location: target.location, length: length)
                let start = min(max(selectedRange.location, 0), length)
                let end = min(max(selectedRange.location + max(selectedRange.length, 0), start), length)
                mirror.selection = NSRange(location: target.location + start, length: end - start)
            }
        }
        logEdit("marked text \(length) code units, selected \(selectedRange.location)+\(selectedRange.length)")
    }

    func setAttributedMarkedText(_ markedText: NSAttributedString?, selectedRange: NSRange) {
        setMarkedText(markedText?.string, selectedRange: selectedRange)
    }

    func unmarkText() {
        guard let marked = mirror.marked else { return }
        engine.unmarkText()
        textInput.didEdit {
            $0.marked = nil
            $0.selection = NSRange(location: NSMaxRange(marked), length: 0)
            $0.isCaretAtStart = false
        }
        logEdit("unmark")
    }

    // MARK: Positions and ranges

    var beginningOfDocument: UITextPosition { PageTextPosition(0) }
    var endOfDocument: UITextPosition { PageTextPosition(mirror.length) }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        let from = offset(of: fromPosition), to = offset(of: toPosition)
        return PageTextRange(mirror.clamped(NSRange(location: min(from, to), length: abs(to - from))))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let target = self.offset(of: position) + offset
        guard target >= 0, target <= mirror.length else { return nil }
        return PageTextPosition(target)
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        // One line of text as far as this model knows: up and down go to the ends.
        switch direction {
        case .left: return self.position(from: position, offset: -offset)
        case .right: return self.position(from: position, offset: offset)
        case .up: return beginningOfDocument
        case .down: return endOfDocument
        @unknown default: return nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let a = offset(of: position), b = offset(of: other)
        return a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        offset(of: toPosition) - offset(of: from)
    }

    var tokenizer: UITextInputTokenizer {
        // Made on each ask rather than kept: a tokenizer holds its text input, which would keep a closed tab's view.
        UITextInputStringTokenizer(textInput: self)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        let range = nsRange(range)
        switch direction {
        case .left, .up: return position(range.location)
        default: return position(NSMaxRange(range))
        }
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        let at = offset(of: position)
        switch direction {
        case .left, .up: return PageTextRange(NSRange(location: 0, length: at))
        default: return PageTextRange(NSRange(location: at, length: mirror.length - at))
        }
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .natural
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    // MARK: Geometry

    /// The page's caret in this view's points, or a thin line at the top left when the engine has not placed one.
    private var caretRectInPoints: CGRect {
        guard let rect = mirror.caretRect, pixelsPerPoint > 0 else { return CGRect(x: 0, y: 0, width: 2, height: 24) }
        let scale = pixelsPerPoint
        return CGRect(x: rect.minX / scale, y: rect.minY / scale, width: max(rect.width / scale, 2), height: max(rect.height / scale, 12))
    }

    func firstRect(for range: UITextRange) -> CGRect {
        textInput.noteQuery("firstRect")
        return caretRectInPoints
    }

    func caretRect(for position: UITextPosition) -> CGRect {
        textInput.noteQuery("caretRect")
        return caretRectInPoints
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        []
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
        PageTextPosition(mirror.caret)
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        let range = nsRange(range)
        return PageTextPosition(min(max(mirror.caret, range.location), NSMaxRange(range)))
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
        PageTextRange(NSRange(location: mirror.caret, length: 0))
    }

    // MARK: Dictation

    /// What stands in the text while dictation recognises: nothing goes into the page for it (the system shows its own
    /// listening state), so the token only tells one placeholder from another.
    var insertDictationResultPlaceholder: Any {
        textInput.isDictating = true
        logEdit("placeholder inserted", isDictationStep: true)
        return DictationPlaceholder()
    }

    func frame(forDictationResultPlaceholder placeholder: Any) -> CGRect {
        caretRectInPoints
    }

    func removeDictationResultPlaceholder(_ placeholder: Any, willInsertResult: Bool) {
        logEdit("placeholder removed, a result \(willInsertResult ? "follows" : "does not follow")", isDictationStep: true)
        if !willInsertResult {
            textInput.isDictating = false
        }
    }

    func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {
        textInput.isDictating = true
        let text = dictationResult.map(\.text).joined()
        logEdit("result of \(dictationResult.count) phrases, \((text as NSString).length) code units", isDictationStep: true)
        insertText(text)
        textInput.isDictating = false
    }

    func dictationRecordingDidEnd() {
        logEdit("recording ended", isDictationStep: true)
        textInput.logQueries(reason: "dictation's recording ended")
    }

    func dictationRecognitionFailed() {
        textInput.isDictating = false
        logEdit("recognition failed", isDictationStep: true)
    }

    // MARK: Typing, as before, and the mirror after it

    func insertText(_ text: String) {
        // Return and tab act as keys, so that a form submits and focus moves; everything else is typed text.
        if text == "\n" || text == "\t" {
            if mirror.marked != nil {
                unmarkText()
            }
            engine.press(text == "\n" ? .return : .tab)
            if isDictating {
                logEdit("a \(text == "\n" ? "return" : "tab") key")
            }
            return
        }
        let target = mirror.marked ?? mirror.selection
        engine.insertText(text)
        textInput.didEdit { $0.replace(target, with: text) }
        // A single typed character is not logged: only what dictation or a paste sends.
        if isDictating || (text as NSString).length > 1 {
            logEdit("insert \((text as NSString).length) code units")
        }
    }

    func deleteBackward() {
        engine.press(.backspace)
        textInput.didEdit { mirror in
            var range = mirror.selection
            if range.length == 0 {
                guard range.location > 0 else { return }
                range = (mirror.text as NSString).rangeOfComposedCharacterSequence(at: range.location - 1)
            }
            mirror.replace(range, with: "")
        }
        if isDictating {
            logEdit("delete backward")
        }
    }
}

/// A dictation placeholder's token.
final class DictationPlaceholder: NSObject {}
