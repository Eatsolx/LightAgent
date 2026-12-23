import LightCore
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var native: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct SettingsView: View {
    @Bindable var assistant: Assistant
    @State private var choosing: Assistant.Mode?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let choosing {
                    SymbolButton("chevron.left", "返回设置", size: 13) { self.choosing = nil }
                    Text(choosing == .chat ? "新对话默认模型" : "翻译默认模型")
                } else {
                    Text("设置").padding(.leading, 3)
                }
                Spacer()
                Button("完成") { assistant.popover = nil }
                    .buttonStyle(.link)
                    .padding(.trailing, 3)
            }
            .font(.headline).frame(height: 30)
            if let choosing {
                defaultPicker(choosing)
            } else {
                HStack {
                    Label("外观", systemImage: "circle.lefthalf.filled")
                    Spacer()
                    Picker("外观", selection: $assistant.appearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 235)
                }
                .padding(.horizontal, 4)
                Divider()
                Text("默认模型").font(.headline).padding(.leading, 3)
                VStack(spacing: 4) {
                    defaultRow(.chat)
                    defaultRow(.translation)
                }
                Divider()
                favorites
            }
        }
        .padding(16)
        .frame(width: 392, height: 480, alignment: .top)
    }

    private func defaultRow(_ mode: Assistant.Mode) -> some View {
        let fixed = assistant.fixedModels[mode]
        let model = assistant.models.first { $0.key == fixed?.key }
        let title = mode == .chat ? "新对话" : "翻译"
        return HStack(spacing: 5) {
            Label(title, systemImage: mode == .chat ? "bubble.left" : "translate")
                .frame(width: 72, alignment: .leading)
            Button {
                choosing = mode
            } label: {
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    if fixed != nil && model == nil && !assistant.models.isEmpty {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Text(model?.name ?? fixed?.id ?? "沿用上次选择")
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.right").font(.caption)
                }
                .padding(.horizontal, 8).frame(height: 30)
            }
            .buttonStyle(QuietButton())
            .accessibilityLabel("\(title)默认模型：\(model?.name ?? fixed?.id ?? "沿用上次选择")")
            .help(fixed?.key ?? "记住在小窗中选择的模型和思考等级")
            if let model, !model.variants.isEmpty {
                let effort = model.reference(variant: fixed?.variant).variant
                Menu {
                    ForEach([nil] + model.variants.map(Optional.some), id: \.self) { variant in
                        Button {
                            assistant.setDefault(model.reference(variant: variant), for: mode)
                        } label: {
                            if variant == effort {
                                Label(Effort.title(variant), systemImage: "checkmark")
                            } else {
                                Text(Effort.title(variant))
                            }
                        }
                    }
                } label: {
                    Label(Effort.title(effort), systemImage: "brain")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .frame(width: 84, height: 26)
                .background(.primary.opacity(0.065), in: Capsule())
                .accessibilityLabel("\(title)思考等级：\(Effort.title(effort))")
                .help("默认思考等级")
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private func defaultPicker(_ mode: Assistant.Mode) -> some View {
        let fixed = assistant.fixedModels[mode]
        Button {
            assistant.setDefault(nil, for: mode)
            choosing = nil
        } label: {
            CheckLabel(title: "沿用上次选择", selected: fixed == nil)
        }
        .buttonStyle(QuietButton(selected: fixed == nil))
        ModelList(models: assistant.models, preferred: fixed?.providerID) { model in
            let selected = fixed?.key == model.key
            Button {
                let preferNone = mode == .translation || model.key == ModelRef.luna.key
                let effort = selected ? fixed?.variant : (preferNone ? "none" : nil)
                assistant.setDefault(model.reference(variant: effort), for: mode)
                choosing = nil
            } label: {
                CheckLabel(title: model.name, selected: selected)
            }
            .buttonStyle(QuietButton(selected: selected))
        }
    }

    @ViewBuilder private var favorites: some View {
        HStack(spacing: 6) {
            Text("常用模型").font(.headline)
            if !assistant.favorites.isEmpty {
                Text("\(assistant.favorites.count)").foregroundStyle(.secondary)
            }
            Spacer()
            if !assistant.favorites.isEmpty {
                Button("清空常用") { assistant.favorites.removeAll() }.buttonStyle(.link)
            }
            SymbolButton("arrow.clockwise", "刷新 OpenCode 模型", size: 13) { assistant.connect() }
                .disabled(assistant.connecting)
        }
        .padding(.leading, 3)
        if assistant.connecting && assistant.models.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ModelList(models: assistant.models, preferred: nil) { model in
                let starred = assistant.favorites.contains(model.key)
                Button {
                    if starred { assistant.favorites.remove(model.key) } else { assistant.favorites.insert(model.key) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: starred ? "star.fill" : "star")
                            .foregroundStyle(starred ? Color.orange : Color.secondary)
                        Text(model.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(height: 30)
                }
                .buttonStyle(QuietButton())
                .accessibilityLabel((starred ? "移出常用：" : "加入常用：") + model.name)
            }
        }
        Text("标星后，小窗的模型菜单会优先显示常用模型。")
            .font(.caption).foregroundStyle(.secondary).padding(.leading, 3)
    }
}
