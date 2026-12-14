import SwiftUI

struct ModelSummary: View {
    let agent: String
    let settings: NativeThreadSettings
    let updating: Bool

    var body: some View {
        HStack(spacing: 10) {
            if updating {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "slider.horizontal.3").foregroundStyle(ZLTheme.focus)
            }
            VStack(alignment: .leading, spacing: 2) {
                if settings.modelName != nil {
                    Text(agent).font(.caption).foregroundStyle(.secondary)
                }
                Text(settings.modelName ?? agent).font(.subheadline.weight(.medium)).lineLimit(2)
            }
            Spacer(minLength: 2)
            if let effort = settings.effortName {
                Label(effort, systemImage: "brain").font(.caption.weight(.medium))
                    .foregroundStyle(ZLTheme.focus)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(ZLTheme.focus.opacity(0.12), in: Capsule())
            }
            Image(systemName: "chevron.up").font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44).contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Agent settings")
        .accessibilityValue([agent, settings.modelName, settings.effortName].compactMap { $0 }.joined(separator: ", "))
    }
}

struct ModelSections: View {
    let settings: NativeThreadSettings
    let locked: Bool
    let select: (ModelSelector, ModelSelector.Choice) -> Void

    var body: some View {
        ForEach(settings.selectors.filter { $0.category == .model }) { selector in
            Section {
                if selector.choices.isEmpty {
                    LabeledContent(selector.name, value: selector.selectedName ?? "Configured in Zed")
                } else {
                    NavigationLink {
                        ModelList(selector: selector, locked: locked, select: select)
                    } label: {
                        LabeledContent {
                            Text(selector.selectedName ?? "Choose").foregroundStyle(ZLTheme.focus)
                        } label: {
                            Label(selector.name, systemImage: "cpu")
                        }
                    }.accessibilityIdentifier("model-picker")
                }
            } footer: {
                if !selector.editable { Text("This session reports its model as read-only.") }
            }
        }
        ForEach(settings.selectors.filter { $0.category == .effort }) { selector in
            Section {
                if selector.choices.isEmpty {
                    Text(selector.selectedName ?? "Configured in Zed")
                }
                ForEach(selector.choices) { choice in
                    ModelChoiceRow(choice: choice, selected: choice.id == selector.current) {
                        select(selector, choice)
                    }.disabled(locked || !selector.editable)
                }
            } header: {
                Label(selector.name, systemImage: "brain")
            } footer: {
                if settings.thinkingEnabled == false {
                    Text("Turn on thinking to adjust the level.")
                } else if !selector.editable {
                    Text("This session reports its reasoning level as read-only.")
                } else {
                    Text("Higher levels can take longer and use more tokens.")
                }
            }
        }
        if settings.external && settings.selectors.isEmpty {
            Section {
                Label("Managed in desktop Zed", systemImage: "desktopcomputer")
                Text("This session hasn’t shared model or reasoning choices. Check the agent’s controls in Zed and your ZedLink desktop version.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        } else if settings.external && !settings.selectors.contains(where: { $0.category == .effort }) {
            Text("This model doesn’t offer a separate reasoning level.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct ModelList: View {
    let selector: ModelSelector
    let locked: Bool
    let select: (ModelSelector, ModelSelector.Choice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let choices = selector.choices.filter { $0.matches(query) }
        let groups = Dictionary(grouping: choices) { $0.group ?? "" }
        List {
            ForEach(groups.keys.sorted(), id: \.self) { group in
                Section {
                    ForEach(groups[group] ?? []) { choice in
                        ModelChoiceRow(choice: choice, selected: choice.id == selector.current) {
                            select(selector, choice)
                            dismiss()
                        }.disabled(locked || !selector.editable)
                    }
                } header: {
                    if !group.isEmpty { Text(group) }
                }
            }
        }
        .overlay { if choices.isEmpty { ContentUnavailableView.search(text: query) } }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Model or provider")
        .navigationTitle(selector.name)
    }
}

private struct ModelChoiceRow: View {
    let choice: ModelSelector.Choice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(choice.name).foregroundStyle(.primary)
                    if let detail = choice.detail, !detail.isEmpty {
                        Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(ZLTheme.focus) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("choice-" + choice.id)
    }
}

#if DEBUG
/// A disconnected SwiftUI fixture for the manual simulator workflow.
struct ModelPickerDemo: View {
    @State private var model = "quick"
    @State private var effort = "low"

    private var sample: NativeThreadSettings {
        let levels = model == "quick" ? ["low"] : ["low", "high"]
        let modelRow: [String: Any] = [
            "id": "engine", "category": "model", "name": "Model", "current": model,
            "editable": true, "choices": [
                ["id": "quick", "name": "Quick", "group": "Demo", "description": "Short replies and small edits"],
                ["id": "deep", "name": "Deep", "group": "Demo", "description": "Multi-step tasks and code review"]
            ]
        ]
        let levelRow: [String: Any] = [
            "id": "effort", "category": "thought_level", "name": "Reasoning", "current": effort,
            "editable": true, "choices": levels.map { ["id": $0, "name": $0.capitalized] }
        ]
        return NativeThreadSettings.parse(["configuration_owner": "external_agent",
             "selector_revision": "demo", "selectors": [modelRow, levelRow]])
    }

    var body: some View {
        NavigationStack {
            Form {
                Text("DEMO PREVIEW · No live connection")
                ModelSummary(agent: "Sample ACP", settings: sample, updating: false)
                ModelSections(settings: sample, locked: false) { selector, choice in
                    if selector.category == .model {
                        model = choice.id
                        effort = "low"
                    } else {
                        effort = choice.id
                    }
                }
            }.navigationTitle("Agent settings").navigationBarTitleDisplayMode(.inline)
        }
    }
}
#endif
