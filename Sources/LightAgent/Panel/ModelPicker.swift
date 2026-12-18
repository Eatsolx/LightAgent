import SwiftUI
import LightCore

struct ModelPicker: View {
    let assistant: Assistant
    @State private var filter = ""

    private struct Group: Identifiable {
        let id: String
        let entries: [ChatModel]
    }

    private static let names = [
        "openai": "OpenAI", "anthropic": "Anthropic", "opencode": "OpenCode",
        "opencode-go": "OpenCode Go", "google": "Google", "llmgateway": "LLM Gateway",
        "deepseek": "DeepSeek", "sglang": "SGLang", "openrouter": "OpenRouter",
    ]

    private var groups: [Group] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let models = assistant.catalog.filter { model in
            query.isEmpty || model.name.localizedCaseInsensitiveContains(query)
                || model.key.localizedCaseInsensitiveContains(query)
                || Self.names[model.providerID]?.localizedCaseInsensitiveContains(query) == true
        }
        let grouped = Dictionary(grouping: models, by: \.providerID)
        let preferred = assistant.selected?.providerID
        return grouped.keys.sorted { a, b in
            if a == preferred { return true }
            if b == preferred { return false }
            return a < b
        }.map { Group(id: $0, entries: grouped[$0] ?? []) }
    }

    var body: some View {
        let items = groups
        VStack(spacing: 9) {
            HStack {
                Text(assistant.isTranslation ? "翻译模型" : "对话模型").font(.headline)
                Spacer()
                if assistant.selected != .luna,
                    assistant.catalog.contains(where: { $0.key == ModelRef.luna.key && $0.variants.contains("none") })
                {
                    Button("恢复 Luna · 无思考") { assistant.choose(.luna) }
                        .buttonStyle(.link)
                }
                SymbolButton("arrow.clockwise", "刷新 OpenCode 模型", size: 13) { assistant.connect() }
                    .disabled(assistant.connecting)
            }
            .padding(.leading, 4)
            SearchBox(placeholder: "搜索模型或提供商", value: $filter)
            if items.isEmpty {
                if assistant.connecting {
                    ProgressView().frame(maxHeight: .infinity)
                } else {
                    EmptyMessage(title: assistant.catalog.isEmpty ? "尚未载入可用模型" : "没有匹配的模型")
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(items) { group in
                            Text(Self.names[group.id] ?? group.id)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8).padding(.top, 9).padding(.bottom, 4)
                            ForEach(group.entries, id: \.key) { model in
                                let selected = assistant.selected?.key == model.key
                                Button {
                                    let effort =
                                        assistant.isTranslation
                                        ? (assistant.selected?.variant ?? "none") : assistant.selected?.variant
                                    assistant.choose(model.reference(variant: effort))
                                } label: {
                                    CheckLabel(title: model.name, selected: selected)
                                }
                                .buttonStyle(QuietButton(selected: selected))
                                .help(model.key)
                            }
                        }
                    }
                    .padding(.trailing, 6)
                }
            }
        }
        .padding(12)
        .frame(width: 310, height: 378)
    }
}

struct CheckLabel: View {
    let title: String
    let selected: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 1)
            if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)) }
        }
        .font(.system(size: 13, weight: selected ? .medium : .regular))
        .padding(.horizontal, 10).frame(height: 32)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct EffortPicker: View {
    let assistant: Assistant

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("思考等级")
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 9).padding(.vertical, 6)
            if let model = assistant.selectedModel {
                ForEach([nil] + model.variants.map(Optional.some), id: \.self) { variant in
                    let selected = assistant.selected?.variant == variant
                    Button {
                        assistant.choose(model.reference(variant: variant))
                    } label: {
                        CheckLabel(title: Effort.title(variant), selected: selected)
                    }
                    .buttonStyle(QuietButton(selected: selected))
                }
            }
        }
        .padding(7).frame(width: 148)
    }
}

struct LanguagePicker: View {
    let assistant: Assistant

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(TranslationTarget.allCases, id: \.self) { target in
                let selected = assistant.translation.target == target
                Button {
                    assistant.setTarget(target)
                } label: {
                    CheckLabel(title: target == .automatic ? "自动 · 中英互译" : target.rawValue, selected: selected)
                }
                .buttonStyle(QuietButton(selected: selected))
                if target == .automatic { Divider().padding(.vertical, 3) }
            }
        }
        .padding(7).frame(width: 158)
    }
}
