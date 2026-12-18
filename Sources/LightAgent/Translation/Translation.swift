import Foundation
import LightCore
import Observation

/// One in-memory translation thread. Each request sends only its own source
/// to OpenCode, even when several selections are waiting for a response.
@MainActor @Observable
final class Translation: Identifiable {
    private struct Turn {
        enum State {
            case pending(Task<Void, Never>)
            case translated(String)
            case failed
            case stopped
        }

        let original: Line
        let detected: TranslationSource?
        var state: State

        var task: Task<Void, Never>? {
            if case .pending(let task) = state { task } else { nil }
        }
    }

    let id = UUID().uuidString
    @ObservationIgnored private let client: OpenCodeClient
    private var turns: [Turn] = []
    // A retry or a language change belongs to the most recent request,
    // which may have been an edit in the middle of the thread.
    private var currentIndex = 0
    private var current: Turn? { turns.isEmpty ? nil : turns[currentIndex] }
    var composer = MessageDraft()
    var draft: String {
        get { composer.text }
        set { composer.text = newValue }
    }
    var model: ModelRef = .luna
    var target: TranslationTarget = .automatic
    var error: String?
    var detectedSource: TranslationSource? { current?.detected }
    var sourceID: String? { current?.original.id }
    var source: String { current?.original.text ?? "" }
    var result: String? {
        if case .translated(let text) = current?.state { text } else { nil }
    }
    var running: Bool { turns.contains { $0.task != nil } }
    var waiting: Bool { turns.last?.task != nil }
    var hasTimeline: Bool { !turns.isEmpty }
    var isEmpty: Bool { !hasTimeline && draft.isEmpty }
    var title: String { turns.first?.original.text ?? (draft.isEmpty ? "新翻译" : "未发送的草稿") }
    var count: Int { turns.count }
    var canEdit: Bool { hasTimeline && !running && composer.editingID == nil }

    var lines: [Line] {
        var rows: [Line] = []
        rows.reserveCapacity(turns.count * 2)
        for (index, turn) in turns.enumerated() {
            let id = turn.original.id
            rows.append(turn.original)
            switch turn.state {
            case .translated(let text):
                rows.append(Line(id: "\(id):result", role: .assistant, text: text))
            case .pending:
                // WebKit shows its activity indicator below the last source.
                if index != turns.count - 1 {
                    rows.append(Line(id: "\(id):pending", role: .notice, text: "正在翻译…"))
                }
            case .failed:
                if index != currentIndex || error == nil {
                    rows.append(Line(id: "\(id):error", role: .notice, text: "翻译失败，可编辑原文重试。"))
                }
            case .stopped:
                rows.append(Line(id: "\(id):stop", role: .notice, text: "已停止翻译"))
            }
        }
        return rows
    }

    var languageLabel: String {
        guard target == .automatic else { return target.rawValue }
        guard draft.isEmpty || draft == source else { return "自动识别" }
        switch detectedSource {
        case .chinese: return "中文 → 英文"
        case .english: return "英文 → 中文"
        case .other: return "自动 → 中文"
        case nil: return "自动识别"
        }
    }

    init(client: OpenCodeClient) { self.client = client }

    func edit(_ id: String) {
        guard canEdit, let turn = turns.first(where: { $0.original.id == id }) else { return }
        composer.edit(id, text: turn.original.text)
    }

    func run(_ input: String, replacing id: String? = nil, after connection: Task<Void, Never>? = nil) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let index: Int
        if let id {
            guard let existing = turns.firstIndex(where: { $0.original.id == id }) else { return }
            index = existing
            turns[index].task?.cancel()
        } else {
            index = turns.count
        }
        currentIndex = index
        error = nil
        let detected = target == .automatic ? TranslationSource(text) : nil
        let destination = detected?.target ?? target
        // Turns only append or change in place. Replacing a turn or clearing
        // the thread cancels its task before the index can be reused.
        let task = Task { [weak self, client, model] in
            do {
                await connection?.value
                try Task.checkCancellation()
                let output = try await client.translate(text, target: destination, model: model)
                try Task.checkCancellation()
                self?.turns[index].state = .translated(output)
            } catch {
                guard !Task.isCancelled, let self else { return }
                turns[index].state = .failed
                if index == currentIndex { self.error = userMessage(error) }
            }
        }
        let turn = Turn(
            original: Line(id: id ?? UUID().uuidString, role: .user, text: text),
            detected: detected, state: .pending(task))
        if index == turns.count {
            turns.append(turn)
        } else {
            turns[index] = turn
        }
    }

    func stop() {
        for index in turns.indices where turns[index].task != nil {
            turns[index].task?.cancel()
            turns[index].state = .stopped
        }
    }

    func clear() {
        stop()
        turns.removeAll()
        currentIndex = 0
        composer = MessageDraft()
        error = nil
    }
}
