import Foundation
import LightCore
import Observation

/// One stateless OpenCode generation. The sent source and the next draft
/// have separate lifetimes, including while connecting, stopped or offline.
@MainActor @Observable
final class Translation {
    @ObservationIgnored private let client: OpenCodeClient
    @ObservationIgnored private var task: Task<Void, Never>?
    var composer = MessageDraft()
    var draft: String {
        get { composer.text }
        set { composer.text = newValue }
    }
    var model: ModelRef = .luna
    var target: TranslationTarget = .automatic
    private(set) var detectedSource: TranslationSource?
    var error: String?
    private(set) var result: String?
    private(set) var source = ""
    private(set) var running = false
    private(set) var stopped = false
    private(set) var requestID = UUID()
    var sourceID: String { "\(requestID.uuidString):source" }
    var hasTimeline: Bool { !source.isEmpty }
    var canEdit: Bool { hasTimeline && !running && composer.editingID == nil }
    var lines: [Line] {
        guard hasTimeline else { return [] }
        var rows = [Line(id: sourceID, role: .user, text: source)]
        if let result {
            rows.append(Line(id: "\(requestID.uuidString):result", role: .assistant, text: result))
        } else if stopped {
            rows.append(Line(id: "\(requestID.uuidString):stop", role: .notice, text: "已停止翻译"))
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

    func run(_ input: String, after connection: Task<Void, Never>? = nil) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        task?.cancel()
        requestID = UUID()
        result = nil
        error = nil
        stopped = false
        source = text
        detectedSource = target == .automatic ? TranslationSource(text) : nil
        let destination = detectedSource?.target ?? target
        running = true
        task = Task { [model] in
            do {
                await connection?.value
                try Task.checkCancellation()
                let output = try await client.translate(text, target: destination, model: model)
                try Task.checkCancellation()
                result = output
            } catch {
                guard !Task.isCancelled else { return }
                self.error = userMessage(error)
            }
            running = false
        }
    }

    func stop() {
        guard running else { return }
        task?.cancel()
        task = nil
        running = false
        stopped = true
    }

    func clear() {
        stop()
        stopped = false
        composer = MessageDraft()
        source = ""
        detectedSource = nil
        result = nil
        error = nil
    }
}
