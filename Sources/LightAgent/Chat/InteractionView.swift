import LightCore
import SwiftUI

struct PermissionView: View {
    let chat: Conversation
    let request: PermissionRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("OpenCode 请求使用 \(request.action)", systemImage: "lock.shield")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if let message = request.message { Text(message) }
                    ForEach(Array(request.resources.enumerated()), id: \.offset) { _, resource in
                        Text(resource).font(.system(.callout, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("拒绝") { chat.decide(allow: false) }
                Button("仅允许一次") { chat.decide(allow: true) }
            }
        }
        .disabled(chat.responding)
        .padding(13).frame(height: 148)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
}

struct FormView: View {
    let chat: Conversation
    let form: OpenForm
    @State private var answers: [String: Answer] = [:]
    @State private var custom: [String: String] = [:]

    private var visible: [OpenForm.Field] { form.fields.filter { $0.visible(given: answers) } }
    private var reply: [String: Answer] {
        var result: [String: Answer] = [:]
        for field in visible {
            let key = field.key
            if let text = custom[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                if field.type == "multiselect" {
                    result[key] = .choices(choices(key) + [text])
                } else if field.type == "number" || field.type == "integer" {
                    if let number = Double(text), number.isFinite, field.type != "integer" || number.rounded() == number
                    {
                        result[key] = .number(number)
                    }
                } else {
                    result[key] = .text(text)
                }
            } else if let answer = answers[key], answer != .text(""), answer != .choices([]) {
                result[key] = answer
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(form.title).font(.headline).lineLimit(2)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(visible, id: \.key) { field in
                        fieldView(field)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("取消") { chat.answer(nil) }
                Button("提交") { chat.answer(reply) }
                    .disabled(visible.contains { $0.required == true && reply[$0.key] == nil })
                    .buttonStyle(.borderedProminent)
            }
        }
        .onAppear {
            for field in form.fields {
                answers[field.key] = field.default
                if field.type == "boolean" && field.default == nil { answers[field.key] = .flag(false) }
                if case let .number(n) = field.default { custom[field.key] = String(n) }
            }
        }
        .disabled(chat.responding)
        .padding(13).frame(height: 214)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func choices(_ key: String) -> [String] {
        if case let .choices(array) = answers[key] { return array }
        return []
    }

    @ViewBuilder private func fieldView(_ field: OpenForm.Field) -> some View {
        let key = field.key
        VStack(alignment: .leading, spacing: 5) {
            if let title = field.title { Text(title).fontWeight(.medium) }
            if let note = field.description { Text(note).foregroundStyle(.secondary).textSelection(.enabled) }
            if field.type == "boolean" {
                Toggle("是", isOn: Binding(get: { answers[key] == .flag(true) }, set: { answers[key] = .flag($0) }))
            } else if field.type == "external" {
                if let link = field.url, let url = URL(string: link),
                    ["https", "http"].contains(url.scheme?.lowercased())
                {
                    Link(link, destination: url)
                }
            } else {
                let multi = field.type == "multiselect"
                ForEach(field.options ?? [], id: \.value) { option in
                    let chosen = multi ? choices(key).contains(option.value) : answers[key] == .text(option.value)
                    Button {
                        if multi {
                            answers[key] = .choices(
                                chosen ? choices(key).filter { $0 != option.value } : choices(key) + [option.value])
                        } else {
                            answers[key] = .text(option.value)
                            custom[key] = nil
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(option.label, systemImage: chosen ? "checkmark.circle.fill" : "circle")
                            if let description = option.description {
                                Text(description).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                    .buttonStyle(QuietButton(selected: chosen))
                }
                if field.options == nil || field.custom == true {
                    TextField(
                        field.placeholder ?? "输入回答",
                        text: Binding(
                            get: {
                                if let own = custom[key] { return own }
                                if field.options == nil, case let .text(text) = answers[key] { return text }
                                return ""
                            },
                            set: {
                                custom[key] = $0
                                if field.type == "string" {
                                    answers[key] = .text($0)
                                } else if !multi {
                                    answers[key] = nil
                                }
                            }), axis: .vertical
                    ).lineLimit(1...4)
                }
            }
        }
    }
}
