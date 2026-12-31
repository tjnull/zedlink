import SwiftUI
import UIKit

struct SessionIssueBanner: View {
    @EnvironmentObject private var session: SessionManager
    var body: some View {
        if !session.issue.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(ZLTheme.warning)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    if let help = ConnectionHelp.forMessage(session.issue) {
                        Text(help.title).font(.footnote.weight(.semibold))
                        Text(help.detail).font(.footnote).textSelection(.enabled)
                    } else {
                        Text(session.issue).font(.footnote).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let help = ConnectionHelp.forMessage(session.issue) {
                    Button {
                        dismissZedLinkKeyboard()
                        if help.action == .connections { session.showConnections = true }
                        else { Task { await session.refresh() } }
                    } label: {
                        VStack(spacing: 1) {
                            Image(systemName: help.action == .connections ? "network" : "arrow.clockwise")
                            Text(help.action == .connections ? "Connections" : "Retry")
                                .font(.caption2).fixedSize(horizontal: false, vertical: true)
                        }.frame(minWidth: 76, minHeight: 44)
                    }
                    .accessibilityLabel(help.action == .connections ? "Open Connections" : "Reconnect")
                    .disabled(help.action != .connections && (session.state == .connecting || session.state == .reconnecting))
                } else if session.notificationNeedsWorkspace || session.profile == nil {
                    Button {
                        session.clearIssue()
                        session.showConnections = true
                    } label: {
                        VStack(spacing: 1) {
                            Image(systemName: "network")
                            Text("Connections").font(.caption2).fixedSize(horizontal: false, vertical: true)
                        }.frame(minWidth: 76, minHeight: 44)
                    }
                        .accessibilityLabel("Open Connections")
                } else if session.state != .live {
                    Button { Task { await session.refresh() } } label: {
                        VStack(spacing: 1) {
                            Image(systemName: "arrow.clockwise")
                            Text("Retry").font(.caption2).fixedSize(horizontal: false, vertical: true)
                        }.frame(minWidth: 76, minHeight: 44)
                    }
                    .accessibilityLabel("Reconnect")
                    .disabled(session.state == .connecting || session.state == .reconnecting)
                }
                Button { session.clearIssue() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Dismiss error")
            }.padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 6)
                .background(ZLTheme.surface)
                .accessibilityIdentifier("session-error")
        }
    }
}

struct ReviewLine: Identifiable {
    enum Kind: Equatable { case plain, added, removed, header }
    let id: Int
    let text: String
    var kind: Kind {
        if text.hasPrefix("+++") || text.hasPrefix("---") || text.hasPrefix("@@") || text.hasPrefix("diff ") { return .header }
        if text.hasPrefix("+") { return .added }
        if text.hasPrefix("-") { return .removed }
        return .plain
    }
    static func lines(_ content: String) -> [ReviewLine] {
        content.components(separatedBy: "\n").enumerated().map { ReviewLine(id: $0.offset + 1, text: $0.element) }
    }
}

struct ReviewIndex {
    struct Section: Identifiable { let id: Int; let title: String }
    let lines: [ReviewLine]
    let sections: [Section]
    private(set) var matches: [Int] = []
    private(set) var hits: Set<Int> = []
    init(_ content: String) {
        lines = ReviewLine.lines(content)
        var sections: [Section] = [], start = 1, oldPath = ""
        for line in lines {
            if line.text.hasPrefix("diff --git ") { start = line.id }
            if line.text.hasPrefix("--- a/") { oldPath = String(line.text.dropFirst(6)) }
            if line.text.hasPrefix("+++ ") {
                let path = String(line.text.dropFirst(4))
                sections.append(Section(id: sections.contains(where: { $0.id == start }) ? line.id : start, title: path == "/dev/null" ? oldPath : path.hasPrefix("b/") ? String(path.dropFirst(2)) : path))
            }
        }
        self.sections = sections
    }
    mutating func find(_ query: String) {
        matches = query.isEmpty ? [] : lines.filter { $0.text.localizedCaseInsensitiveContains(query) }.map(\.id)
        hits = Set(matches)
    }
    static func nextMatch(_ current: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (current + delta + count) % count
    }
}

struct CodeReviewView: View {
    @EnvironmentObject private var session: SessionManager
    @State private var comment: ReviewComment?
    let content: String
    var title = "File"
    var diff = false
    var truncated = false
    var initialLine: Int? = nil
    var allowsExpansion = true
    @State private var wrap = true
    @State private var query = ""
    @State private var matchIndex = 0
    @State private var expanded = false
    @State private var index = ReviewIndex("")
    @State private var highlighted: [Int: AttributedString] = [:]
    @State private var scrollTarget: Int?
    @State private var scrollRequest = UUID()
    @State private var showingJump = false
    @State private var lineNumber = ""
    private func jump(_ line: Int) { scrollTarget = line; scrollRequest = UUID() }
    private func moveMatch(_ delta: Int) {
        guard !index.matches.isEmpty else { return }
        matchIndex = ReviewIndex.nextMatch(matchIndex, delta: delta, count: index.matches.count)
        jump(index.matches[matchIndex])
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                TextField("Find in \(diff ? "diff" : "file")", text: $query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("find-in-file")
                Text(index.matches.isEmpty ? "0" : "\(matchIndex + 1)/\(index.matches.count)").font(.caption.monospaced())
                Button { moveMatch(-1) } label: { Image(systemName: "chevron.up").frame(width: 44, height: 44) }
                    .disabled(index.matches.isEmpty).accessibilityLabel("Previous match")
                Button { moveMatch(1) } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
                    .disabled(index.matches.isEmpty).accessibilityLabel("Next match")
                Menu {
                    Toggle("Wrap lines", isOn: $wrap)
                    Button("Jump to line") { showingJump = true }
                    if diff, !index.sections.isEmpty {
                        Menu("Jump to file") { ForEach(index.sections) { section in Button(section.title) { jump(section.id) } } }
                    }
                    if diff {
                        Menu("Jump to hunk") {
                            ForEach(index.lines.filter { $0.text.hasPrefix("@@") }) { line in
                                Button(String(line.text.prefix(90))) { jump(line.id) }
                            }
                        }
                    }
                    if allowsExpansion { Button("Expand") { expanded = true } }
                    Button("Copy text") { UIPasteboard.general.string = content }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
            }.padding(.horizontal, 12)
            Hairline()
            ScrollViewReader { reader in
                ScrollView(wrap ? [.vertical] : [.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(index.lines) { line in
                            HStack(alignment: .top, spacing: 10) {
                                if diff {
                                    Button {
                                        let file = index.sections.last { $0.id <= line.id }?.title ?? title
                                        comment = ReviewComment(file: file, line: line, scope: session.operationScope,
                                                                revision: session.changesRevision)
                                    } label: {
                                        Text("\(line.id)").frame(width: 44, alignment: .trailing).contentShape(Rectangle())
                                    }.accessibilityLabel("Comment on diff line \(line.id)")
                                } else {
                                    Text("\(line.id)").foregroundStyle(ZLTheme.muted).frame(width: 38, alignment: .trailing)
                                }
                                Text(diff ? AttributedString(line.text.isEmpty ? " " : line.text) : highlighted[line.id] ?? AttributedString(line.text))
                                    .foregroundStyle(diff ? lineColor(line) : Color.primary)
                                    .frame(maxWidth: wrap ? .infinity : nil, alignment: .leading)
                                    .fixedSize(horizontal: !wrap, vertical: true)
                            }.font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .padding(.vertical, 3).padding(.horizontal, 8)
                                .background(index.hits.contains(line.id) ? ZLTheme.warning.opacity(0.25) : lineBackground(line)).id(line.id)
                        }
                    }
                }
                .task(id: content) {
                    index = ReviewIndex(content); index.find(query); matchIndex = 0
                    highlighted = diff ? [:] : Dictionary(uniqueKeysWithValues: index.lines.map { ($0.id, highlightedSource($0.text.isEmpty ? " " : $0.text)) })
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if let initialLine { reader.scrollTo(initialLine, anchor: .center) }
                }
                .onChange(of: query) { _, value in
                    index.find(value); matchIndex = 0
                    if let first = index.matches.first { jump(first) }
                }
                .onChange(of: scrollRequest) { _, _ in if let scrollTarget { reader.scrollTo(scrollTarget, anchor: .center) } }
            }
            if truncated { Label("Partial content · native size limit", systemImage: "exclamationmark.triangle").font(.caption).padding(8) }
        }
        .sheet(item: $comment) { ReviewCommentEditor(comment: $0) }
        .alert("Jump to line", isPresented: $showingJump) {
            TextField("Line number", text: $lineNumber).keyboardType(.numberPad)
            Button("Go") { if let line = Int(lineNumber), (1...max(1, index.lines.count)).contains(line) { jump(line) } }
                .disabled(Int(lineNumber).map { !(1...max(1, index.lines.count)).contains($0) } ?? true)
            Button("Cancel", role: .cancel) {}
        } message: { Text("Enter a line between 1 and \(index.lines.count).") }
        .fullScreenCover(isPresented: $expanded) {
            NavigationStack {
                CodeReviewView(content: content, title: title, diff: diff, truncated: truncated, initialLine: scrollTarget, allowsExpansion: false)
                    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { expanded = false } } }
            }
        }
    }
    private func lineColor(_ line: ReviewLine) -> Color {
        switch line.kind { case .added: ZLTheme.healthy; case .removed: ZLTheme.danger; case .header: ZLTheme.focus; case .plain: .primary }
    }
    private func lineBackground(_ line: ReviewLine) -> Color {
        guard diff else { return .clear }
        return switch line.kind { case .added: ZLTheme.healthy.opacity(0.08); case .removed: ZLTheme.danger.opacity(0.08); default: .clear }
    }
}

struct SessionModelControls: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    private var locked: Bool { session.settingsUnavailable != nil || session.updatingModel }

    var body: some View {
        NavigationStack {
            Form {
                SessionIssueBanner()
                if !session.controlsIssue.isEmpty {
                    Text(session.controlsIssue).font(.footnote).foregroundStyle(ZLTheme.warning)
                }
                if let settings = session.threadSettings {
                    Section {
                        if let thread = session.threads.first(where: { $0.id == session.selectedThreadID }) {
                            Label(thread.agentName, systemImage: "bubble.left.and.bubble.right").font(.headline)
                        }
                        if session.updatingModel {
                            ProgressView("Updating in Zed…")
                        } else if let reason = session.settingsUnavailable {
                            Label(reason, systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Changes apply to this conversation. Start a new session to switch agents.")
                    }
                    ModelSections(settings: settings, locked: locked) { selector, choice in
                        Task { await session.updateAgentSettings(selection: (selector, choice)) }
                    }
                    nativeSettings(settings)
                } else {
                    Text("Open a connected session to see model and reasoning choices.")
                }
                capabilities
            }
            .navigationTitle("Agent settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .refreshable { await session.refreshSessionControls() }
            .task { await session.refreshSessionControls() }
        }
    }

    private var capabilities: some View {
        Section("Available in this session") {
            LabeledContent("Image uploads", value: imageSupport)
            LabeledContent("View images", value: support("thread.image"))
            LabeledContent("Respond to approvals", value: support("approval.respond"))
            LabeledContent("Respond to input", value: support("elicitation.respond"))
            LabeledContent("Subagents", value: support("thread.subagents"))
            LabeledContent("Alerts", value: session.noticeInboxIssue.isEmpty && session.alertPreferences != nil ? "Gateway inbox" : "Check Activity")
            if !session.commands.isEmpty {
                DisclosureGroup("Slash commands (\(session.commands.count))") {
                    ForEach(session.commands) { command in
                        Text("/" + command.name).font(.body.monospaced())
                    }
                }
            }
            if let settings = session.threadSettings {
                LabeledContent("Model", value: settings.modelName ?? "Unreported")
                LabeledContent("Reasoning", value: settings.effortName ?? "Unreported")
            }
            Text("Availability follows the current Zed session and device access. Costs are not reported by this bridge.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func support(_ feature: String) -> String {
        session.capabilities.contains(feature) ? "Available" : "Unavailable"
    }

    private var imageSupport: String {
        guard session.capabilities.contains("thread.attachments") else { return "Unavailable" }
        guard let supported = session.supportsImages else { return "Model support unknown" }
        return supported ? "Available" : "Unavailable"
    }

    @ViewBuilder private func nativeSettings(_ settings: NativeThreadSettings) -> some View {
        if settings.thinkingSupported, let enabled = settings.thinkingEnabled {
            Section {
                Toggle("Model thinking", isOn: Binding(get: { enabled }, set: { value in
                    Task { await session.updateAgentSettings(thinking: value) }
                })).disabled(locked || !settings.thinkingCanDisable)
                if !settings.thinkingCanDisable { Text("This model requires thinking at the current level.").font(.caption) }
            }
        }
        if !settings.profiles.isEmpty {
            Section("Agent profile") {
                ForEach(settings.profiles) { profile in
                    Button { Task { await session.updateAgentSettings(profileID: profile.id) } } label: {
                        HStack { Text(profile.name); Spacer(); if profile.id == settings.profileID { Image(systemName: "checkmark") } }
                    }.disabled(locked)
                }
            }
        }
        Section("Context · last reported by Zed") {
            if let used = settings.usedTokens, let maximum = settings.maxTokens, maximum > 0 {
                LabeledContent("Used", value: "\(used.formatted()) / \(maximum.formatted()) tokens")
                ProgressView(value: min(Double(used) / Double(maximum), 1))
                    .tint(Double(used) / Double(maximum) >= 0.8 ? ZLTheme.warning : ZLTheme.focus)
                if let input = settings.inputTokens {
                    LabeledContent { Text("\(input.formatted()) tokens") } label: {
                        Label("Input", systemImage: "arrow.down")
                    }
                }
                if let output = settings.outputTokens {
                    LabeledContent { Text("\(output.formatted()) tokens") } label: {
                        Label("Output", systemImage: "arrow.up")
                    }
                }
                if let remaining = settings.remainingTokens {
                    LabeledContent("Remaining", value: "\(remaining.formatted()) tokens")
                }
                if Double(used) / Double(maximum) >= 0.8 {
                    Text("Context is filling up. Check desktop Zed's compaction state before sending a long prompt.")
                        .font(.caption).foregroundStyle(ZLTheme.warning)
                }
            } else {
                Text("Zed has not reported context usage for this thread yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ConversationScrollMetrics: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) { value.merge(nextValue(), uniquingKeysWith: { _, next in next }) }
}

func promptJPEG(_ image: UIImage) -> Data? {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return nil }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    for side: CGFloat in [1600, 1200, 900] {
        let scale = min(image.scale, side / max(size.width, size.height))
        let output = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        let resized = UIGraphicsImageRenderer(size: output, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: output))
            image.draw(in: CGRect(origin: .zero, size: output))
        }
        for quality: CGFloat in [0.86, 0.72, 0.55] {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= 1024 * 1024 { return data }
        }
    }
    return nil
}
