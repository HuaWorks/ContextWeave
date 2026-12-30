import SwiftUI
import AppKit
import ContextWeaveCore

struct HandoffSheet: View {
    let item: SessionSummary
    @EnvironmentObject private var model: HandoffModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var target = ""
    @State private var direct = false
    @State private var prepared: (path: String, text: String, direct: Bool)?
    @State private var failed = false
    @State private var launching = false
    @State private var commands: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(AppLanguage.text("transfer.start")).font(.title2.bold())
            Text(item.title).lineLimit(1).foregroundStyle(.secondary)
            HStack {
                Picker("", selection: $direct) {
                    Text(AppLanguage.text("transfer.mcp")).tag(false)
                    Text(AppLanguage.text("transfer.direct")).tag(true)
                }.labelsHidden().pickerStyle(.segmented)
                if !commands.isEmpty {
                    Picker(AppLanguage.text("transfer.target"), selection: $target) {
                        ForEach(commands.keys.sorted(), id: \.self) { id in
                            Text(HandoffModel.agentName(id)).tag(id)
                        }
                    }.frame(width: 245)
                }
            }
            if commands.isEmpty {
                Text(AppLanguage.text("transfer.unavailable")).foregroundStyle(.orange)
            } else if let executable = commands[target] {
                Text(executable).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            }
            ScrollView {
                if let prepared, prepared.direct == direct {
                    Text(prepared.text).font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if !failed { ProgressView() }
            }.padding(12).background(Weave.card).clipShape(RoundedRectangle(cornerRadius: 10))
            if failed { Text(AppLanguage.text("transfer.failed")).foregroundStyle(.red) }
            Text(AppLanguage.text(direct ? "transfer.warning" : "transfer.mcpHint"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(AppLanguage.text("ask.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(AppLanguage.text("transfer.confirm")) { launch() }
                    .buttonStyle(.borderedProminent)
                    .disabled(prepared?.direct != direct || commands[target] == nil || launching)
            }
        }
        .padding(24).frame(width: 680, height: 540)
        .task {
            for id in HandoffService.supportedAgents where settings.settings.agentEnabled(id) {
                if let name = HandoffLaunch.command(id)?.first, let path = AnswerAgent.resolveExecutable(names: [name]) {
                    commands[id] = path
                }
            }
            target = commands.keys.sorted().first { $0 != item.id.agent } ?? commands.keys.first ?? ""
        }
        .task(id: direct) {
            let mode = direct
            prepared = nil
            failed = false
            guard let project = item.stableProjectID else { failed = true; return }
            do {
                let (path, text) = try await model.handoff(project: project, session: item.id, direct: mode)
                guard !Task.isCancelled else { return }
                var directory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
                      text.utf8.count <= HandoffLaunch.promptLimit else { failed = true; return }
                prepared = (path, text, mode)
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func launch() {
        guard let prepared, prepared.direct == direct, let executable = commands[target],
              settings.settings.agentEnabled(target), !launching else { return }
        launching = true
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("cw-handoff-" + UUID().uuidString)
        let command = folder.appendingPathComponent("Continue.command")
        do {
            let script = try HandoffLaunch.terminalScript(executable: executable, target: target, workspace: prepared.path)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data(prepared.text.utf8).write(to: folder.appendingPathComponent("prompt"), options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent("prompt").path)
            try Data(script.utf8).write(to: command, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                throw CocoaError(.fileNoSuchFile)
            }
            NSWorkspace.shared.open([command], withApplicationAt: terminal, configuration: .init()) { _, error in
                Task { @MainActor in
                    if error == nil { dismiss() }
                    else { try? FileManager.default.removeItem(at: folder); failed = true; launching = false }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { try? FileManager.default.removeItem(at: folder) }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            failed = true
            launching = false
        }
    }
}
