import Foundation

/// Codex keeps working on a question asked with `request_user_input_async` and parks it above the composer.
public enum QueuedQuestions {
    public static func collapsed(in screen: String) -> Int? {
        let lines = screen.components(separatedBy: "\n").map(InteractivePrompt.clean).filter { !$0.isEmpty }.suffix(30)
        guard let header = lines.lastIndex(where: isHeader) else { return nil }
        for (line, hint) in zip(lines[header...], lines[header...].dropFirst()) {
            guard let match = line.firstMatch(of: /^\s*\? (\d+) questions?(?:\s·.*)?$/),
                hint.lowercased().contains(/(?:⇧|shift ?\+ ?)(?:←|left) to answer$/)
            else { continue }
            return Int(match.1)
        }
        return nil
    }

    public static func isOpen(in screen: String) -> Bool {
        openFooter(screen.components(separatedBy: "\n").map(InteractivePrompt.clean)) != nil
    }

    static func read(_ lines: [String]) -> InteractivePrompt? {
        guard let footer = openFooter(lines), let header = lines[..<footer].lastIndex(where: isHeader) else {
            return nil
        }
        var paragraphs = lines[(header + 1)..<footer].split(separator: "", omittingEmptySubsequences: true).map {
            Array($0)
        }
        var position = InteractivePrompt.QueuePosition(index: 1, total: 1)
        if let progress = paragraphs.first?.first?.wholeMatch(of: /\s*(\d+) of (\d+)/) {
            position = .init(index: Int(progress.1) ?? 1, total: Int(progress.2) ?? 1)
            paragraphs[0].removeFirst()
            paragraphs.removeAll(where: \.isEmpty)
        }
        let body = paragraphs.flatMap { $0 }
        var options: [InteractivePrompt.Option] = []
        var question = body
        if let first = body.lastIndex(where: { InteractivePrompt.optionRow($0)?.0.number == 1 }) {
            question = Array(body[..<first])
            for line in body[first...] {
                if var option = InteractivePrompt.optionRow(line)?.0, option.number == options.count + 1 {
                    option.label = join([option.label, option.detail])
                    option.detail = ""
                    options.append(option)
                } else {
                    options[options.count - 1].label = join([options[options.count - 1].label, line])
                }
            }
            options[options.count - 1].freeText = true
        } else {
            guard paragraphs.count > 1, let typed = paragraphs.last.map(join) else { return nil }
            question = paragraphs.dropLast().flatMap { $0 }
            options = [answerField(typed == "Type your answer" ? nil : typed)]
        }
        guard !question.isEmpty, options.contains(where: \.highlighted) else { return nil }
        var prompt = InteractivePrompt(question: join(question), options: options)
        prompt.queued = position
        return prompt
    }

    public static func prompt(title: String, options labels: [String], at position: InteractivePrompt.QueuePosition)
        -> InteractivePrompt
    {
        var options = labels.enumerated().map {
            InteractivePrompt.Option(number: $0.offset + 1, label: plain($0.element), highlighted: $0.offset == 0)
        }
        options.append(
            labels.isEmpty ? answerField(nil) : .init(number: labels.count + 1, label: "Other", freeText: true))
        var prompt = InteractivePrompt(question: plain(title), options: options)
        prompt.queued = position
        return prompt
    }

    private static func answerField(_ typed: String?) -> InteractivePrompt.Option {
        .init(number: 1, label: typed ?? "Type something.", highlighted: true, freeText: true)
    }

    private static func openFooter(_ lines: [String]) -> Int? {
        let tail = lines.indices.filter { !lines[$0].isEmpty }.suffix(4)
        guard let footer = tail.last(where: { lines[$0].contains(/^\s*enter submit\b/) }),
            lines[footer...].contains(where: { $0.contains(/main prompt|prev question/) })
        else { return nil }
        return footer
    }

    private static func isHeader(_ line: String) -> Bool {
        line.contains(/^\s*•\s+Queued follow-up inputs$/)
    }

    private static func plain(_ text: String) -> String {
        join([text.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")])
    }

    private static func join(_ lines: [String]) -> String {
        lines.flatMap { $0.split(whereSeparator: \.isWhitespace) }.joined(separator: " ")
    }
}
