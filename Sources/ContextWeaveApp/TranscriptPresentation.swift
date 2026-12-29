import SwiftUI
import AppKit
import ContextWeaveCore

// MARK: - Tool activity grouping

struct ToolActivity: Identifiable {
    let id: String
    var name: String
    var callID: String?
    var input: String?
    var output: String?
    var didFinish: Bool
    var timestampMilliseconds: Int64?
    var resultTimestampMilliseconds: Int64?

    var isFailed: Bool {
        guard let output else { return false }
        let head = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("error")
            || head.hasPrefix("failed")
            || head.hasPrefix("exception")
            || head.contains("traceback (most recent call last)")
            || head.contains("\"success\": false")
            || head.contains("exit code: 1")
    }

    var preview: String? {
        if let input, !input.isEmpty {
            if let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] {
                for key in ["command", "cmd", "query", "path", "file_path", "pattern", "description"] {
                    if let value = object[key] as? String, !value.isEmpty { return String(value.prefix(160)) }
                    if let value = object[key] as? [String], !value.isEmpty { return String(value.joined(separator: " ").prefix(160)) }
                }
            }
            if let line = input.split(separator: "\n", maxSplits: 1).first {
                return String(line.prefix(160))
            }
        }
        if let output, !output.isEmpty, let line = output.split(separator: "\n", maxSplits: 1).first {
            return String(line.prefix(160))
        }
        return nil
    }

    var durationMilliseconds: Int64? {
        guard let start = timestampMilliseconds, let end = resultTimestampMilliseconds, end > start else { return nil }
        return end - start
    }
}

enum TranscriptEntry: Identifiable {
    case message(SessionMessage)
    case tool(ToolActivity)

    var id: String {
        switch self {
        case .message(let message): "message:\(message.id)"
        case .tool(let activity): "tool:\(activity.id)"
        }
    }
}

enum TranscriptBuilder {
    static func entries(from messages: [SessionMessage]) -> [TranscriptEntry] {
        // Tool calls and results stay in storage and in MCP handoff context,
        // but are not part of the user-facing conversation history.
        messages
            .filter { $0.role != .tool }
            .map { .message($0) }
    }
}

private enum ToolMessageParser {
    enum Kind { case call, result, combined, unknown }
    struct Parsed {
        let kind: Kind
        let name: String?
        let callID: String?
        let input: String?
        let output: String?
    }

    static func parse(_ content: String) -> Parsed? {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        guard let firstLine = lines.first.map(String.init) else { return nil }
        let first = firstLine.trimmingCharacters(in: .whitespaces)
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)

        if first.hasPrefix("Call ") {
            let header = headerParts(first, prefix: "Call ")
            return Parsed(kind: .call, name: header.name, callID: header.callID, input: rest.isEmpty ? nil : rest, output: nil)
        }
        if first.hasPrefix("Result") {
            let header = headerParts(first, prefix: "Result")
            return Parsed(kind: .result, name: nil, callID: header.callID, input: nil, output: rest.isEmpty ? nil : rest)
        }
        if first.hasPrefix("Tool: ") {
            let name = String(first.dropFirst("Tool: ".count)).trimmingCharacters(in: .whitespaces)
            var input = rest
            var output: String?
            if let resultRange = rest.range(of: "\nResult:") ?? rest.range(of: "Result:") {
                let before = String(rest[..<resultRange.lowerBound])
                output = String(rest[resultRange.upperBound...]).trimmingCharacters(in: .newlines)
                input = before
            }
            input = input
                .replacingOccurrences(of: "Arguments:", with: "")
                .trimmingCharacters(in: .newlines)
                .trimmingCharacters(in: .whitespaces)
            return Parsed(kind: .combined, name: name, callID: nil, input: input.isEmpty ? nil : input, output: output?.isEmpty == true ? nil : output)
        }

        let name = first.isEmpty ? nil : String(first.prefix(80))
        return Parsed(kind: .unknown, name: name, callID: nil, input: rest.isEmpty ? content : rest, output: nil)
    }

    private static func headerParts(_ line: String, prefix: String) -> (name: String?, callID: String?) {
        var value = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        if value.hasSuffix(":") { value.removeLast() }
        var callID: String?
        if let open = value.lastIndex(of: "["), value.hasSuffix("]") {
            callID = String(value[value.index(after: open)..<value.index(before: value.endIndex)])
            value = String(value[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return (value.isEmpty ? nil : value, callID)
    }
}

// MARK: - Messages

struct MessageCard: View {
    let message: SessionMessage
    let agent: String

    var body: some View {
        switch message.role {
        case .user:
            HStack(alignment: .top, spacing: 8) {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(roleTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Weave.thread)
                        MessageTime(milliseconds: message.timestampMilliseconds)
                    }
                    MessageBody(text: message.content)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Weave.thread.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Weave.thread.opacity(0.18))
                        )
                }
                ZStack {
                    Circle().fill(Weave.thread.opacity(0.14))
                    Image(systemName: "person.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Weave.thread)
                }
                .frame(width: 26, height: 26)
            }

        case .assistant:
            HStack(alignment: .top, spacing: 10) {
                AgentMark(agent: agent, size: 22)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(roleTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Weave.agent(agent))
                        MessageTime(milliseconds: message.timestampMilliseconds)
                        Spacer(minLength: 0)
                    }
                    MessageBody(text: message.content)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Weave.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Weave.agent(agent).opacity(0.22))
                )
            }

        case .system:
            HStack {
                Spacer(minLength: 0)
                VStack(spacing: 4) {
                    Text(message.content)
                        .font(.caption)
                        .foregroundStyle(Weave.muted)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                    MessageTime(milliseconds: message.timestampMilliseconds)
                }
                Spacer(minLength: 0)
            }

        case .tool:
            MessageBody(text: message.content)
        }
    }

    private var roleTitle: String {
        switch message.role {
        case .user: AppLanguage.text("handoff.role.user")
        case .assistant: AppLanguage.text("handoff.role.assistant")
        case .tool: AppLanguage.text("handoff.role.tool")
        case .system: AppLanguage.text("handoff.role.system")
        }
    }
}

private struct MessageTime: View {
    let milliseconds: Int64?

    var body: some View {
        if let milliseconds, milliseconds > 0 {
            Text(Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000).formatted(date: .omitted, time: .standard))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Weave.muted)
        }
    }
}

// MARK: - Tool card

struct ToolCallCard: View {
    let activity: ToolActivity
    let sessionActive: Bool
    @State private var isExpanded = false

    private enum Status { case running, completed, failed, pending }

    private var status: Status {
        if activity.didFinish {
            return activity.isFailed ? .failed : .completed
        }
        return sessionActive ? .running : .pending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .help(Text(AppLanguage.text(isExpanded ? "handoff.tool.collapse" : "handoff.tool.expand")))
            .accessibilityLabel(Text(AppLanguage.text(isExpanded ? "handoff.tool.collapse" : "handoff.tool.expand")))

            if isExpanded {
                Divider().overlay(Weave.line).padding(.vertical, 10)
                details
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Weave.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Weave.line))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Weave.harness.opacity(0.12))
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Weave.harness)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(activity.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    statusPill
                }
                if let preview = activity.preview {
                    Text(preview)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Weave.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let duration = durationText {
                Text(duration)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Weave.muted)
            }
            MessageTime(milliseconds: activity.timestampMilliseconds)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Weave.muted)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let input = activity.input, !input.isEmpty {
                section(title: AppLanguage.text("handoff.tool.input"), text: input)
            }
            if let output = activity.output, !output.isEmpty {
                section(title: AppLanguage.text("handoff.tool.output"), text: output)
            } else if status == .running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(AppLanguage.text("handoff.tool.waiting")).font(.caption).foregroundStyle(Weave.muted)
                }
            } else {
                Text(AppLanguage.text("handoff.tool.noOutput"))
                    .font(.caption)
                    .foregroundStyle(Weave.muted)
            }
        }
    }

    private func section(title: String, text: String) -> some View {
        let display = prettyText(text)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Weave.muted)
                Spacer(minLength: 0)
                CopyButton(text: display)
            }
            ScrollView {
                Text(display)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            }
            .frame(maxHeight: 240)
            .background(Weave.canvas.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func prettyText(_ text: String) -> String {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: pretty, encoding: .utf8) else { return text }
        return string
    }

    private var statusPill: some View {
        HStack(spacing: 4) {
            Circle().fill(statusColor).frame(width: 5, height: 5)
            Text(statusTitle).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(statusColor)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(statusColor.opacity(0.12)))
    }

    private var statusTitle: String {
        switch status {
        case .running: AppLanguage.text("handoff.tool.running")
        case .completed: AppLanguage.text("handoff.tool.completed")
        case .failed: AppLanguage.text("handoff.tool.failed")
        case .pending: AppLanguage.text("handoff.tool.pending")
        }
    }

    private var statusColor: Color {
        switch status {
        case .running: Weave.thread
        case .completed: .green
        case .failed: .red
        case .pending: Weave.muted
        }
    }

    private var durationText: String? {
        guard let milliseconds = activity.durationMilliseconds else { return nil }
        let seconds = Double(milliseconds) / 1000
        if seconds < 1 { return String(format: "%.0fms", seconds * 1000) }
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        return String(format: "%.0fs", seconds)
    }

    private var icon: String {
        let name = activity.name.lowercased()
        if name.contains("exec") || name.contains("shell") || name.contains("bash") || name.contains("terminal") || name.contains("command") {
            return "terminal"
        }
        if name.contains("read") || name.contains("grep") || name.contains("search") || name.contains("find") || name.contains("glob") {
            return "doc.text.magnifyingglass"
        }
        if name.contains("write") || name.contains("edit") || name.contains("patch") || name.contains("apply") {
            return "pencil.line"
        }
        if name.contains("web") || name.contains("fetch") || name.contains("http") {
            return "globe"
        }
        if name.contains("todo") || name.contains("plan") || name.contains("task") {
            return "checklist"
        }
        return "wrench.and.screwdriver"
    }
}

// MARK: - Message body and code blocks

private struct MessageBody: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(MessageMarkup.segments(text)) { segment in
                if let language = segment.language {
                    CodeBlock(code: segment.text, language: language)
                } else {
                    ForEach(MessageMarkup.blocks(segment.text)) { block in
                        MessageBlockView(block: block)
                    }
                }
            }
        }
    }
}

private struct MessageSegment: Identifiable {
    let id: Int
    let text: String
    let language: String?
}

private struct MessageBlock: Identifiable {
    enum Kind {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list([ListItem])
        case quote(String)
        case table(MarkdownTable)
        case divider
    }

    let id: Int
    let kind: Kind
}

private struct ListItem: Identifiable {
    let id: Int
    let marker: String
    let text: String
    let indent: Int
    let task: Bool?
}

private struct MarkdownTable {
    let headers: [String]
    let rows: [[String]]
}

private enum MessageMarkup {
    static func segments(_ text: String) -> [MessageSegment] {
        var output: [MessageSegment] = []
        var buffer: [String] = []
        var inCode = false
        var language = ""

        func flush() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            buffer.removeAll(keepingCapacity: true)
            guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            output.append(MessageSegment(id: output.count, text: joined, language: inCode ? (language.isEmpty ? "code" : language) : nil))
        }

        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                flush()
                if inCode {
                    inCode = false
                    language = ""
                } else {
                    inCode = true
                    language = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else {
                buffer.append(line)
            }
        }
        flush()
        if output.isEmpty {
            output.append(MessageSegment(id: 0, text: text, language: nil))
        }
        return output
    }

    static func blocks(_ text: String) -> [MessageBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var output: [MessageBlock] = []

        func append(_ kind: MessageBlock.Kind) {
            output.append(MessageBlock(id: output.count, kind: kind))
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                index += 1
                continue
            }

            if let heading = heading(line) {
                append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }
            if isDivider(line) {
                append(.divider)
                index += 1
                continue
            }
            if let _ = quoteContent(line) {
                var quoted: [String] = []
                while index < lines.count, let content = quoteContent(lines[index]) {
                    quoted.append(content)
                    index += 1
                }
                let value = quoted.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !value.isEmpty { append(.quote(value)) }
                continue
            }
            if let _ = listItem(line) {
                var items: [ListItem] = []
                while index < lines.count {
                    if let parsed = listItem(lines[index]) {
                        items.append(ListItem(id: items.count, marker: parsed.marker, text: parsed.text, indent: parsed.indent, task: parsed.task))
                        index += 1
                    } else if !lines[index].trimmingCharacters(in: .whitespaces).isEmpty,
                              let last = items.last,
                              lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") {
                        items[items.count - 1] = ListItem(id: last.id, marker: last.marker, text: last.text + "\n" + lines[index].trimmingCharacters(in: .whitespaces), indent: last.indent, task: last.task)
                        index += 1
                    } else {
                        break
                    }
                }
                append(.list(items))
                continue
            }
            if let table = table(lines, start: index) {
                append(.table(table.value))
                index = table.next
                continue
            }

            var paragraph: [String] = []
            while index < lines.count {
                let current = lines[index]
                if current.trimmingCharacters(in: .whitespaces).isEmpty { break }
                if !paragraph.isEmpty && isBlockStart(lines, at: index) { break }
                paragraph.append(current)
                index += 1
            }
            if paragraph.isEmpty {
                paragraph.append(line)
                index += 1
            }
            append(.paragraph(paragraph.joined(separator: "\n")))
        }
        return output
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let hashes = trimmed.prefix { $0 == "#" }
        guard !hashes.isEmpty, hashes.count <= 6 else { return nil }
        let remainder = trimmed.dropFirst(hashes.count)
        guard remainder.first == " " || remainder.first == "\t" else { return nil }
        let title = remainder.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (hashes.count, title)
    }

    private static func isDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3, let first = trimmed.first, "-*_".contains(first) else { return false }
        return trimmed.allSatisfy { $0 == first }
    }

    private static func quoteContent(_ line: String) -> String? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmed.first == ">" else { return nil }
        var content = trimmed.dropFirst()
        if content.first == " " { content = content.dropFirst() }
        return String(content)
    }

    private struct ParsedListItem {
        let marker: String
        let text: String
        let indent: Int
        let task: Bool?
    }

    private static func listItem(_ line: String) -> ParsedListItem? {
        let leading = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(leading.count)
        guard let first = rest.first else { return nil }
        var marker = ""
        var content = ""
        var task: Bool?

        if ["-", "*", "+"].contains(first) {
            let after = rest.dropFirst()
            guard after.first == " " || after.first == "\t" else { return nil }
            marker = "•"
            content = after.trimmingCharacters(in: .whitespaces)
        } else if first.isNumber {
            var cursor = rest.startIndex
            while cursor < rest.endIndex, rest[cursor].isNumber { cursor = rest.index(after: cursor) }
            guard cursor > rest.startIndex, cursor < rest.endIndex, (rest[cursor] == "." || rest[cursor] == ")") else { return nil }
            let punctuation = cursor
            let after = rest.index(after: cursor)
            guard after < rest.endIndex, rest[after] == " " || rest[after] == "\t" else { return nil }
            marker = String(rest[..<rest.index(after: punctuation)])
            content = rest[after...].trimmingCharacters(in: .whitespaces)
        } else {
            return nil
        }

        if content.hasPrefix("[ ] ") {
            task = false
            content = String(content.dropFirst(4))
        } else if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
            task = true
            content = String(content.dropFirst(4))
        }
        return ParsedListItem(marker: marker, text: content, indent: min(leading.count / 2, 8), task: task)
    }

    private static func isBlockStart(_ lines: [String], at index: Int) -> Bool {
        guard index < lines.count else { return false }
        let line = lines[index]
        if line.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        if heading(line) != nil || isDivider(line) || quoteContent(line) != nil || listItem(line) != nil { return true }
        return table(lines, start: index) != nil
    }

    private static func table(_ lines: [String], start: Int) -> (value: MarkdownTable, next: Int)? {
        guard start + 1 < lines.count, lines[start].contains("|"), isTableSeparator(lines[start + 1]) else { return nil }
        let headers = cells(lines[start])
        let separators = cells(lines[start + 1])
        guard !headers.isEmpty, headers.count == separators.count else { return nil }

        var rows: [[String]] = []
        var index = start + 2
        while index < lines.count {
            let line = lines[index]
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty, line.contains("|") else { break }
            if heading(line) != nil || isDivider(line) || quoteContent(line) != nil || listItem(line) != nil { break }
            var row = cells(line)
            if row.count < headers.count { row += Array(repeating: "", count: headers.count - row.count) }
            if row.count > headers.count { row = Array(row.prefix(headers.count)) }
            rows.append(row)
            index += 1
        }
        return (MarkdownTable(headers: headers, rows: rows), index)
    }

    private static func cells(_ line: String) -> [String] {
        var value = line.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("|") { value.removeFirst() }
        if value.hasSuffix("|") { value.removeLast() }
        return value.split(separator: "|", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let values = cells(line)
        guard !values.isEmpty else { return false }
        return values.allSatisfy { cell in
            let compact = cell.replacingOccurrences(of: " ", with: "")
            guard !compact.isEmpty else { return false }
            let core = compact.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return core.count >= 3 && core.allSatisfy { $0 == "-" }
        }
    }
}

private struct MarkdownInlineText: View {
    let text: String
    var font: Font = .body

    var body: some View {
        if let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attributed)
                .font(font)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(text)
                .font(font)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MessageBlockView: View {
    let block: MessageBlock

    var body: some View {
        switch block.kind {
        case .heading(let level, let text):
            MarkdownInlineText(text: text, font: headingFont(level))
                .padding(.top, level <= 2 ? 4 : 2)
        case .paragraph(let text):
            MarkdownInlineText(text: text)
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let task = item.task {
                            Image(systemName: task ? "checkmark.square.fill" : "square")
                                .font(.body)
                                .foregroundStyle(task ? Weave.thread : Weave.muted)
                        } else {
                            Text(item.marker)
                                .font(.body.monospacedDigit())
                                .foregroundStyle(Weave.muted)
                                .frame(minWidth: 18, alignment: .trailing)
                        }
                        MarkdownInlineText(text: item.text)
                    }
                    .padding(.leading, CGFloat(item.indent) * 14)
                }
            }
        case .quote(let text):
            MarkdownInlineText(text: text)
                .foregroundStyle(Weave.muted)
                .padding(.leading, 12)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Weave.thread.opacity(0.5))
                        .frame(width: 3)
                }
        case .table(let table):
            MarkdownTableView(table: table)
        case .divider:
            Divider().overlay(Weave.line).padding(.vertical, 2)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .system(size: 22, weight: .bold)
        case 2: .system(size: 19, weight: .bold)
        case 3: .system(size: 17, weight: .semibold)
        case 4: .system(size: 15, weight: .semibold)
        default: .system(size: 14, weight: .semibold)
        }
    }
}

private struct MarkdownTableView: View {
    let table: MarkdownTable

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                GridRow {
                    ForEach(table.headers.indices, id: \.self) { index in
                        MarkdownInlineText(text: table.headers[index], font: .caption.weight(.semibold))
                    }
                }
                ForEach(table.rows.indices, id: \.self) { rowIndex in
                    GridRow {
                        ForEach(table.rows[rowIndex].indices, id: \.self) { index in
                            MarkdownInlineText(text: table.rows[rowIndex][index], font: .callout)
                        }
                    }
                }
            }
            .padding(10)
        }
        .background(Weave.canvas.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Weave.line))
    }
}

private struct CodeBlock: View {
    let code: String
    let language: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Weave.muted)
                Spacer(minLength: 0)
                CopyButton(text: code)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider().overlay(Weave.line)
            ScrollView {
                Text(code)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: 320)
        }
        .background(Weave.canvas.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Weave.line))
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.caption2)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Weave.muted)
        .help(Text(AppLanguage.text(copied ? "handoff.copied" : "handoff.code.copy")))
        .accessibilityLabel(Text(AppLanguage.text(copied ? "handoff.copied" : "handoff.code.copy")))
    }
}
