import Foundation

struct ArrowPrompt {
    private(set) var visible = false
    private var missingSince: ContinuousClock.Instant?
    var needsRecheck: Bool { missingSince != nil }

    private static let footerWindow = 6
    private static let structuredWindow = 12
    private static let maxHintGap = 3

    private static let confirmHints = [
        "enter to select", "enter to confirm", "enter to submit", "enter to choose", "enter to accept",
        "return to select", "return to confirm", "return to submit",
        "enter select", "enter confirm", "enter submit", "enter choose",
        "space to toggle", "space to select",
    ].map { Array($0.utf8) }
    private static let navigationHints = [
        "↑/↓", "↑↓", "←/→", "←→", "up/down", "arrow keys", "use arrows",
        "arrows to move", "arrows to navigate", "↑/k", "↓/j",
    ].map { Array($0.utf8) }
    private static let standaloneFooterHints = [
        "use arrows to move", "arrows to navigate", "arrows to move",
    ].map { Array($0.utf8) }
    private static let confirmSymbols = ["↵", "⏎"].map { Array($0.utf8) }
    private static let confirmVerbs = [
        "select", "confirm", "submit", "choose", "accept", "open", "toggle",
    ].map { Array($0.utf8) }

    private enum OptionKind {
        case numberedMarked, numberedUnselected
        case radioMarked, radioUnselected
    }

    private struct Row {
        let index: Int
        let option: OptionKind?
        let confirm: Bool
        let nav: Bool
        let standalone: Bool
    }

    mutating func update(lines: [String], at now: ContinuousClock.Instant = .now) -> Bool? {
        let slice = visible ? lines[...] : lines.suffix(Self.structuredWindow)
        let minMatchIndex = visible ? lines.startIndex : max(lines.startIndex, lines.endIndex - Self.footerWindow)
        let rows = Self.classify(slice)
        let next =
            Self.hasFooter(in: rows, minMatchIndex: minMatchIndex)
            || Self.hasStructuredPrompt(in: rows, minMatchIndex: minMatchIndex)
        if !next, visible {
            if let missingSince {
                guard missingSince.duration(to: now) >= .milliseconds(500) else { return nil }
                self.missingSince = nil
            } else {
                missingSince = now
                return nil
            }
        } else {
            missingSince = nil
        }
        guard next != visible else { return nil }
        visible = next
        return next
    }

    private static func classify(_ slice: ArraySlice<String>) -> [Row] {
        var rows: [Row] = []
        rows.reserveCapacity(slice.count)
        var prevBytes: [UInt8] = []
        var prevConfirm = false
        var prevNav = false
        var prevStandalone = false

        for index in slice.indices {
            let cleaned = stripFrame(slice[index])
            let bytes = Array(cleaned.lowercased().utf8)
            var confirm = hasConfirmHint(bytes)
            var nav = hasNavigationHint(bytes)
            var standalone = isStandaloneFooter(bytes)

            if !prevBytes.isEmpty, !bytes.isEmpty,
                (!confirm && !prevConfirm) || (!nav && !prevNav) || (!standalone && !prevStandalone)
            {
                var pair: [UInt8] = []
                pair.reserveCapacity(prevBytes.count + 1 + bytes.count)
                pair.append(contentsOf: prevBytes)
                pair.append(0x20)
                pair.append(contentsOf: bytes)
                if !confirm && !prevConfirm && hasConfirmHint(pair) { confirm = true }
                if !nav && !prevNav && hasNavigationHint(pair) { nav = true }
                if !standalone && !prevStandalone && isStandaloneFooter(pair) { standalone = true }
            }

            rows.append(
                Row(
                    index: index,
                    option: optionKind(of: cleaned),
                    confirm: confirm,
                    nav: nav,
                    standalone: standalone
                ))
            prevBytes = bytes
            prevConfirm = confirm
            prevNav = nav
            prevStandalone = standalone
        }
        return rows
    }

    private static func hasFooter(in rows: [Row], minMatchIndex: Int) -> Bool {
        var lastConfirm: Int?
        var lastNav: Int?
        for row in rows {
            if row.standalone && row.index >= minMatchIndex { return true }
            if row.confirm { lastConfirm = row.index }
            if row.nav { lastNav = row.index }
            if let c = lastConfirm, let n = lastNav,
                abs(c - n) < footerWindow, max(c, n) >= minMatchIndex
            {
                return true
            }
        }
        return false
    }

    private static func hasStructuredPrompt(in rows: [Row], minMatchIndex: Int) -> Bool {
        var lastNumberedMarked: Int?
        var lastNumberedUnselected: Int?
        var lastRadioMarked: Int?
        var lastRadioUnselected: Int?

        for row in rows {
            if (row.confirm || row.nav) && row.index >= minMatchIndex {
                if hasOptionPair(marked: lastNumberedMarked, unselected: lastNumberedUnselected, before: row.index)
                    || hasOptionPair(marked: lastRadioMarked, unselected: lastRadioUnselected, before: row.index)
                {
                    return true
                }
            }
            switch row.option {
            case .numberedMarked: lastNumberedMarked = row.index
            case .numberedUnselected: lastNumberedUnselected = row.index
            case .radioMarked: lastRadioMarked = row.index
            case .radioUnselected: lastRadioUnselected = row.index
            case nil: break
            }
        }
        return false
    }

    private static func hasOptionPair(marked: Int?, unselected: Int?, before hintIndex: Int) -> Bool {
        guard let marked, let unselected else { return false }
        let first = min(marked, unselected)
        let last = max(marked, unselected)
        return hintIndex - first < structuredWindow && hintIndex - last <= maxHintGap
    }

    private static func optionKind(of line: String) -> OptionKind? {
        let trimmed = line.drop(while: \.isWhitespace)
        guard let first = trimmed.first else { return nil }
        if "●◉⬢◼".contains(first) {
            return hasSpaceThenText(trimmed.dropFirst()) ? .radioMarked : nil
        }
        if "○◯⬡◻".contains(first) {
            return hasSpaceThenText(trimmed.dropFirst()) ? .radioUnselected : nil
        }
        if first == "[" {
            if let rest = dropCheckbox(trimmed, checked: true), hasSpaceThenText(rest) { return .radioMarked }
            if let rest = dropCheckbox(trimmed, checked: false), hasSpaceThenText(rest) { return .radioUnselected }
            return nil
        }
        if "❯›>▸▶→".contains(first) {
            let afterCursor = trimmed.dropFirst().drop(while: \.isWhitespace)
            if isNumberedItem(afterCursor) { return .numberedMarked }
            if let marker = afterCursor.first {
                if "○◯●◉".contains(marker), hasSpaceThenText(afterCursor.dropFirst()) { return .radioMarked }
                if marker == "[",
                    let rest = dropCheckbox(afterCursor, checked: true) ?? dropCheckbox(afterCursor, checked: false),
                    hasSpaceThenText(rest)
                {
                    return .radioMarked
                }
            }
            return nil
        }
        if isNumberedItem(trimmed) { return .numberedUnselected }
        return nil
    }

    private static func isNumberedItem(_ text: Substring) -> Bool {
        let digits = text.prefix(while: { $0.isASCII && $0.isNumber })
        guard (1...2).contains(digits.count) else { return false }
        let afterDigits = text.dropFirst(digits.count)
        guard afterDigits.first == "." else { return false }
        return hasSpaceThenText(afterDigits.dropFirst())
    }

    private static func dropCheckbox(_ text: Substring, checked: Bool) -> Substring? {
        guard text.count >= 3 else { return nil }
        let i1 = text.index(after: text.startIndex)
        let i2 = text.index(after: i1)
        guard text[i2] == "]" else { return nil }
        let inner = text[i1]
        let matches = checked ? "xX✓✔".contains(inner) : inner == " "
        return matches ? text[text.index(after: i2)...] : nil
    }

    private static func hasSpaceThenText(_ text: Substring) -> Bool {
        guard let first = text.first, first.isWhitespace else { return false }
        return text.drop(while: \.isWhitespace).first != nil
    }

    private static func hasConfirmHint(_ bytes: [UInt8]) -> Bool {
        containsAny(bytes, confirmHints)
            || (containsAny(bytes, confirmSymbols) && containsAny(bytes, confirmVerbs))
    }

    private static func hasNavigationHint(_ bytes: [UInt8]) -> Bool {
        containsAny(bytes, navigationHints)
    }

    private static func isStandaloneFooter(_ bytes: [UInt8]) -> Bool {
        containsAny(bytes, standaloneFooterHints)
    }

    private static func containsAny(_ haystack: [UInt8], _ needles: [[UInt8]]) -> Bool {
        haystack.withUnsafeBytes { h in
            guard let hBase = h.baseAddress else { return false }
            let hLen = h.count
            for needle in needles where hLen >= needle.count {
                if needle.withUnsafeBytes({ memmem(hBase, hLen, $0.baseAddress, $0.count) != nil }) {
                    return true
                }
            }
            return false
        }
    }

    private static func stripFrame(_ line: String) -> String {
        var text = line.replacingOccurrences(of: "\u{0}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        while let last = text.last, last.isWhitespace || "│┃╮╯┤┘┐".contains(last) {
            text.removeLast()
        }
        let lead = text.prefix(while: { $0 == " " })
        if let border = text.dropFirst(lead.count).first, "│┃╭╰├└".contains(border) {
            text = String(lead) + String(text.dropFirst(lead.count + 1))
        }
        return text
    }
}
