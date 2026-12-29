import BrainKit
import Combine
import MonitorKit
import SwiftUI
import VoiceKit

extension VoiceBrainSession {
    var isOnChanges: AnyPublisher<Bool, Never> {
        $brain
            .map { brain in brain?.$mode.map { $0 != .off }.eraseToAnyPublisher() ?? Just(false).eraseToAnyPublisher() }
            .switchToLatest()
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}

struct VoiceBrainBarHost: View {
    @ObservedObject var session: VoiceBrainSession

    var body: some View {
        if let brain = session.brain {
            VoiceBrainBar(brain: brain, testEars: session.testEars, expanded: $session.expanded)
        }
    }
}

struct VoiceBrainBar: View {
    @ObservedObject var brain: VoiceBrain
    let testEars: TextEars?
    @ObservedObject private var mic = MicModeMonitor.shared
    @Binding var expanded: Bool
    @State private var testInput = ""

    var body: some View {
        if brain.isOn {
            VStack(spacing: 6) {
                MicModeHint()
                HStack(spacing: 10) {
                    Button {
                        expanded = true
                    } label: {
                        VoiceOrb(
                            phase: brain.phase, input: brain.inputLevel, output: brain.outputLevel, muted: brain.muted
                        )
                        .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Expand voice mode")
                    .accessibilityIdentifier("voice.orb")
                    if let waiting = brain.waitingPrompts.first {
                        VoicePromptStrip(waiting: waiting) { number in
                            Task { await brain.answer(waiting, option: number) }
                        }
                    } else if let pending = brain.pendingSend {
                        VoicePendingSendStrip(pending: pending) { send in
                            Task { await brain.resolvePendingSend(send: send) }
                        }
                    } else if let pending = brain.pendingConfirmation {
                        VoicePendingConfirmationStrip(pending: pending) { confirm in
                            Task { await brain.resolvePendingConfirmation(confirm: confirm) }
                        }
                    } else {
                        Text(VoiceBrainText.caption(brain))
                            .font(.callout)
                            .foregroundStyle(PocketshellTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("voice.caption")
                    }
                    if mic.active == .voiceIsolation {
                        Image(systemName: mic.active.symbol)
                            .font(.footnote)
                            .foregroundStyle(PocketshellTheme.secondary)
                            .accessibilityLabel("Voice Isolation is on")
                            .accessibilityIdentifier("voice.micMode.compact")
                    }
                    VoiceBrainControls(brain: brain, compact: true)
                }
                if let testEars {
                    TextField("say…", text: $testInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit {
                            testEars.submit(testInput)
                            testInput = ""
                        }
                        .accessibilityIdentifier("voice.testInput")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(PocketshellTheme.surface)
            .overlay(alignment: .top) { Rectangle().fill(PocketshellTheme.divider).frame(height: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("voice.bar")
            .accessibilityHidden(expanded)
            .fullScreenCover(isPresented: $expanded) {
                VoiceBrainFullView(brain: brain, onCollapse: { expanded = false })
            }
        }
    }
}

struct VoiceBrainFullView: View {
    @ObservedObject var brain: VoiceBrain
    let onCollapse: () -> Void

    var body: some View {
        let caption = VoiceBrainText.caption(brain)
        let lines = Transcript.lines(brain.conversation.messages, live: caption)
        let asking = brain.waitingPrompts.first
        let orb: CGFloat = asking != nil ? 64 : lines.isEmpty ? 220 : 120
        VStack(spacing: 20) {
            HStack {
                Button(action: onCollapse) {
                    Image(systemName: "chevron.down")
                        .font(.title2)
                        .foregroundStyle(PocketshellTheme.secondary)
                }
                .accessibilityLabel("Collapse voice mode")
                .accessibilityIdentifier("voice.collapse")
                Spacer()
                VStack(spacing: 6) {
                    Text(brain.hostName)
                        .font(.headline)
                        .foregroundStyle(PocketshellTheme.ink)
                    MicModeButton()
                }
                Spacer()
                Color.clear.frame(width: 28, height: 28)
            }
            if lines.isEmpty, asking == nil { Spacer(minLength: 0) }
            VoiceOrb(phase: brain.phase, input: brain.inputLevel, output: brain.outputLevel, muted: brain.muted)
                .frame(width: orb, height: orb)
                .onTapGesture(perform: onCollapse)
                .accessibilityIdentifier("voice.orb.large")
            if let asking {
                ScrollView {
                    VoicePromptCard(waiting: asking) { number in
                        Task { await brain.answer(asking, option: number) }
                    }
                }
                .scrollIndicators(.hidden)
            } else {
                transcript(lines: lines, caption: caption)
            }
            if let pending = brain.pendingSend {
                VoicePendingSendCard(pending: pending) { send in
                    Task { await brain.resolvePendingSend(send: send) }
                }
            } else if let pending = brain.pendingConfirmation {
                VoicePendingConfirmationCard(pending: pending) { confirm in
                    Task { await brain.resolvePendingConfirmation(confirm: confirm) }
                }
            }
            if let detail = brain.detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(PocketshellTheme.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .accessibilityIdentifier("voice.detail")
            }
            VoiceBrainControls(brain: brain, compact: false)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PocketshellTheme.paper)
        .animation(.easeOut(duration: 0.2), value: lines.isEmpty)
    }

    private func transcript(lines: [TranscriptLine], caption: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(lines) { line in
                        TranscriptRow(line: line)
                    }
                    Text(caption)
                        .font(.title3)
                        .multilineTextAlignment(lines.isEmpty ? .center : .leading)
                        .foregroundStyle(PocketshellTheme.ink)
                        .frame(maxWidth: .infinity, alignment: lines.isEmpty ? .center : .leading)
                        .accessibilityIdentifier("voice.caption.full")
                        .id(Self.live)
                }
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(Self.live, anchor: .bottom) }
            .onChange(of: lines.count) { proxy.scrollTo(Self.live, anchor: .bottom) }
            .onChange(of: caption) { proxy.scrollTo(Self.live, anchor: .bottom) }
        }
    }

    private static let live = "live"
}

private struct VoicePromptStrip: View {
    let waiting: WaitingPrompt
    let onAnswer: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(waiting.agentName): \(PromptSpeech.spokenQuestion(waiting.prompt).question)")
                .font(.caption)
                .foregroundStyle(PocketshellTheme.ink)
                .lineLimit(1)
                .accessibilityIdentifier("voice.prompt.question")
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(waiting.prompt.options, id: \.number) { option in
                        Button {
                            onAnswer(option.number)
                        } label: {
                            Text("\(option.number). \(option.label)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(option.freeText ? PocketshellTheme.secondary : PocketshellTheme.ink)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .frame(height: 18)
                                .background(
                                    option.highlighted
                                        ? PocketshellTheme.accentTint : PocketshellTheme.secondarySurface,
                                    in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Option \(option.number), \(option.label)")
                        .accessibilityIdentifier("voice.prompt.option.\(option.number)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 34)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.prompt")
    }
}

private struct VoicePendingSendStrip: View {
    let pending: PendingSend
    let onResolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Send to \(pending.agentName): \(pending.text)")
                .font(.caption)
                .foregroundStyle(PocketshellTheme.ink)
                .lineLimit(1)
                .accessibilityIdentifier("voice.send.text")
            HStack(spacing: 6) {
                VoiceChip(title: "Send", highlighted: true) { onResolve(true) }
                    .accessibilityIdentifier("voice.send.confirm")
                VoiceChip(title: "Cancel", highlighted: false) { onResolve(false) }
                    .accessibilityIdentifier("voice.send.cancel")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 34)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.send")
    }
}

private struct VoicePendingSendCard: View {
    let pending: PendingSend
    let onResolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Send to \(pending.agentName)?")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PocketshellTheme.secondary)
            Text(pending.text)
                .font(.body)
                .foregroundStyle(PocketshellTheme.ink)
                .lineLimit(8)
                .accessibilityIdentifier("voice.send.full.text")
            HStack(spacing: 10) {
                VoiceChip(title: "Send", highlighted: true) { onResolve(true) }
                    .accessibilityIdentifier("voice.send.full.confirm")
                VoiceChip(title: "Cancel", highlighted: false) { onResolve(false) }
                    .accessibilityIdentifier("voice.send.full.cancel")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PocketshellTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.send.full")
    }
}

struct UnsentMessageCard: View {
    let hostID: String
    let onSend: (UnsentMessage) async -> String?
    @ObservedObject var unsent = BrainSettings.unsentMessages
    @State private var sending = false
    @State private var expanded = false
    @State private var failure: String?

    var body: some View {
        if let message = unsent.on(hostID).first {
            VStack(alignment: .leading, spacing: 6) {
                Text("Not sent to \(message.agentName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PocketshellTheme.accentDark)
                    .lineLimit(1)
                Text(message.text)
                    .font(.callout)
                    .foregroundStyle(PocketshellTheme.ink)
                    .lineLimit(expanded ? 14 : 3)
                    .onTapGesture { expanded.toggle() }
                    .accessibilityIdentifier("voice.unsent.text")
                if let failure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(PocketshellTheme.secondary)
                        .lineLimit(2)
                        .accessibilityIdentifier("voice.unsent.failure")
                }
                HStack(spacing: 10) {
                    Button("Send") {
                        sending = true
                        Task {
                            failure = await onSend(message)
                            sending = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("voice.unsent.send")
                    Button("Discard") {
                        failure = nil
                        unsent.remove(message.id)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("voice.unsent.discard")
                }
                .font(.callout.weight(.semibold))
                .controlSize(.small)
                .tint(PocketshellTheme.accent)
                .disabled(sending)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PocketshellTheme.surface)
            .overlay(alignment: .top) { Rectangle().fill(PocketshellTheme.divider).frame(height: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("voice.unsent")
        }
    }
}

private struct VoicePendingConfirmationStrip: View {
    let pending: PendingConfirmation
    let onResolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(pending.question)
                .font(.caption)
                .foregroundStyle(PocketshellTheme.ink)
                .lineLimit(1)
                .accessibilityIdentifier("voice.confirm.question")
            HStack(spacing: 6) {
                VoiceChip(title: "Confirm", highlighted: true) { onResolve(true) }
                    .accessibilityIdentifier("voice.confirm.accept")
                VoiceChip(title: "Cancel", highlighted: false) { onResolve(false) }
                    .accessibilityIdentifier("voice.confirm.cancel")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 34)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.confirm")
    }
}

private struct VoicePendingConfirmationCard: View {
    let pending: PendingConfirmation
    let onResolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Confirm action")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PocketshellTheme.secondary)
            Text(pending.question)
                .font(.body)
                .foregroundStyle(PocketshellTheme.ink)
                .lineLimit(8)
                .accessibilityIdentifier("voice.confirm.full.question")
            HStack(spacing: 10) {
                VoiceChip(title: "Confirm", highlighted: true) { onResolve(true) }
                    .accessibilityIdentifier("voice.confirm.full.accept")
                VoiceChip(title: "Cancel", highlighted: false) { onResolve(false) }
                    .accessibilityIdentifier("voice.confirm.full.cancel")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PocketshellTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.confirm.full")
    }
}

private struct VoiceChip: View {
    let title: String
    let highlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PocketshellTheme.ink)
                .padding(.horizontal, 10)
                .frame(height: 18)
                .background(
                    highlighted ? PocketshellTheme.accentTint : PocketshellTheme.secondarySurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct VoicePromptCard: View {
    let waiting: WaitingPrompt
    let onAnswer: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(waiting.agentName + (waiting.prompt.header.map { " · \($0)" } ?? ""))
                .font(.caption.weight(.semibold))
                .foregroundStyle(PocketshellTheme.waitingText)
            ForEach(Array(waiting.prompt.context.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption.monospaced())
                    .foregroundStyle(PocketshellTheme.secondary)
            }
            Text(waiting.prompt.question)
                .font(.body)
                .foregroundStyle(PocketshellTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("voice.prompt.full.question")
            ForEach(waiting.prompt.options, id: \.number) { option in
                Button {
                    onAnswer(option.number)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(option.number). \(option.label)")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(option.freeText ? PocketshellTheme.secondary : PocketshellTheme.ink)
                        if !option.detail.isEmpty {
                            Text(option.detail)
                                .font(.caption)
                                .foregroundStyle(PocketshellTheme.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        option.highlighted ? PocketshellTheme.accentTint : PocketshellTheme.secondarySurface,
                        in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voice.prompt.full.option.\(option.number)")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PocketshellTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voice.prompt.full")
    }
}

private struct TranscriptRow: View {
    let line: TranscriptLine

    var body: some View {
        let user = line.speaker == .user
        Text(line.text)
            .font(.body)
            .foregroundStyle(PocketshellTheme.secondary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, user ? 12 : 0)
            .padding(.vertical, user ? 8 : 0)
            .background(user ? PocketshellTheme.surface : .clear, in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
            .padding(.leading, user ? 40 : 0)
            .accessibilityLabel((user ? "You: " : "Assistant: ") + line.text)
            .accessibilityIdentifier("voice.transcript.line")
    }
}

private struct VoiceBrainControls: View {
    @ObservedObject var brain: VoiceBrain
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 12 : 48) {
            Button {
                brain.setMuted(!brain.muted)
            } label: {
                Image(systemName: brain.muted ? "mic.slash.fill" : "mic.fill")
                    .font(compact ? .title3 : .largeTitle)
                    .foregroundStyle(brain.muted ? PocketshellTheme.accent : PocketshellTheme.secondary)
                    .frame(width: compact ? 30 : 64, height: compact ? 30 : 64)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(brain.muted ? "Unmute" : "Mute")
            .accessibilityIdentifier(compact ? "voice.mute" : "voice.mute.full")
            Button {
                brain.end(reason: "end button")
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(compact ? .title2 : .largeTitle)
                    .foregroundStyle(compact ? PocketshellTheme.secondary : Color.red)
                    .frame(width: compact ? 30 : 64, height: compact ? 30 : 64)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End voice mode")
            .accessibilityIdentifier(compact ? "voice.end" : "voice.end.full")
        }
    }
}

enum VoiceBrainText {
    @MainActor
    static func caption(_ brain: VoiceBrain) -> String {
        if let caption = brain.caption, !caption.text.isEmpty { return caption.text }
        switch brain.mode {
        case .off: return ""
        case .starting: return "Starting…"
        case .dictation(let reason): return reason
        case .conversing: break
        }
        if brain.muted { return "Muted" }
        switch brain.phase {
        case .listening: return "Listening…"
        case .userSpeaking: return "Hearing you…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking…"
        }
    }
}

struct VoiceOrb: View {
    let phase: TurnTaking.Phase
    let input: Float
    let output: Float
    let muted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                draw(in: &canvas, size: size, time: time)
            }
        }
        .animation(.easeOut(duration: 0.15), value: input)
        .animation(.easeOut(duration: 0.15), value: output)
    }

    private var energy: Double {
        switch phase {
        case .speaking: Double(max(output, 0.25))
        case .userSpeaking, .listening: muted ? 0 : Double(input)
        case .thinking: 0.15
        }
    }

    private func draw(in canvas: inout GraphicsContext, size: CGSize, time: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 2
        let base = radius * (0.62 + 0.18 * energy)
        let accent = muted ? PocketshellTheme.muted : PocketshellTheme.accent
        let glow = Path(
            ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        canvas.fill(
            glow,
            with: .radialGradient(
                Gradient(colors: [accent.opacity(0.28 + 0.3 * energy), accent.opacity(0)]),
                center: center, startRadius: base * 0.6, endRadius: radius))
        var blob = Path()
        let lobes = phase == .speaking ? 5.0 : 3.0
        let wobble = (phase == .thinking ? 0.05 : 0.04 + 0.1 * energy) * base
        for step in 0...72 {
            let angle = Double(step) / 72 * 2 * .pi
            let swing = sin(angle * lobes + time * 2.2) * wobble + cos(angle * 2 - time * 1.3) * wobble * 0.6
            let point = CGPoint(x: center.x + cos(angle) * (base + swing), y: center.y + sin(angle) * (base + swing))
            if step == 0 { blob.move(to: point) } else { blob.addLine(to: point) }
        }
        blob.closeSubpath()
        canvas.fill(
            blob,
            with: .linearGradient(
                Gradient(colors: [accent, accent.opacity(0.55), PocketshellTheme.waiting.opacity(muted ? 0.2 : 0.7)]),
                startPoint: CGPoint(x: center.x - base, y: center.y - base),
                endPoint: CGPoint(x: center.x + base, y: center.y + base)))
        if phase == .thinking {
            var ring = Path()
            ring.addArc(
                center: center, radius: base * 1.18, startAngle: .radians(time * 3),
                endAngle: .radians(time * 3 + 1.6), clockwise: false)
            canvas.stroke(
                ring, with: .color(accent.opacity(0.8)),
                style: StrokeStyle(lineWidth: max(1.5, radius * 0.06), lineCap: .round))
        }
        let shine = Path(
            ellipseIn: CGRect(
                x: center.x - base * 0.45, y: center.y - base * 0.6, width: base * 0.5, height: base * 0.32))
        canvas.fill(shine, with: .color(.white.opacity(0.22)))
    }
}
