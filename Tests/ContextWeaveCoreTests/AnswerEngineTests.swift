import XCTest
@testable import ContextWeaveCore

final class AnswerEngineTests: XCTestCase {
    func testEndpointCredentialsCannotCrossProvidersProtocolsOrAddresses() {
        for url in ["http://example.org", "https://name:pass@example.org", "https://example.org/?key=x", "https://example.org/#key", "http://localhost.example.org"] {
            XCTAssertFalse(ModelProviderEndpoint.isSafe(url))
        }
        XCTAssertTrue(ModelProviderEndpoint.isSafe("http://127.0.0.1:9000"))
        var endpoint = ModelProviderEndpoint(format: .anthropic, baseURL: "https://example.org")
        let key = endpoint.credentialID(providerID: "one")
        XCTAssertNotEqual(key, endpoint.credentialID(providerID: "two"))
        endpoint.format = .openAIChat
        XCTAssertNotEqual(key, endpoint.credentialID(providerID: "one"))
        endpoint.format = .anthropic
        endpoint.baseURL += "/v2"
        XCTAssertNotEqual(key, endpoint.credentialID(providerID: "one"))
    }

    private static func fakeCLI(_ script: String, timeout: TimeInterval = 2, provider: AnswerProviderRoute? = nil) async throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try ("#!/bin/sh\n" + script).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return try await AnswerRunner.run(agent: "claude", prompt: "PRIVATE", timeout: timeout, executable: url.path, provider: provider).text
    }

    @MainActor func testTimeoutAndCancellationInterruptBlockedRead() async throws {
        let start = Date()
        do { _ = try await Self.fakeCLI("exec /bin/sleep 5", timeout: 0.15); XCTFail() }
        catch AnswerEngineError.timeout {}
        let task = Task { try await Self.fakeCLI("exec /bin/sleep 5") }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        do { _ = try await task.value; XCTFail() }
        catch AnswerEngineError.cancelled {}
        catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    @MainActor func testProviderEchoIsMaskedAndSettingsRemoved() async throws {
        let route = AnswerProviderRoute(name: "Test", format: .anthropic, baseURL: "https://example.invalid",
                                        apiKey: "fixture-token", model: "demo")
        let result = try await Self.fakeCLI("""
        case "$*" in *fixture-token*) exit 1;; esac
        while [ "$#" -gt 1 ]; do
          if [ "$1" = "--settings" ]; then
            test "$(/usr/bin/stat -f %Lp "$2")" = "600" || exit 2
            echo "fixture-token $2"
            exit 0
          fi
          shift
        done
        exit 3
        """, provider: route)
        XCTAssertTrue(result.hasPrefix("[REDACTED] "))
        XCTAssertFalse(FileManager.default.fileExists(atPath: String(result.dropFirst("[REDACTED] ".count))))
    }

    @MainActor func testStderrCannotBlockOrExposePrivateDetails() async throws {
        let answer = try await Self.fakeCLI("""
        case "$*" in *PRIVATE*) exit 1;; esac
        /bin/dd if=/dev/zero bs=65536 count=16 >&2
        /bin/cat
        """)
        XCTAssertEqual(answer, "PRIVATE")
        do { _ = try await Self.fakeCLI("echo PRIVATE >&2; exit 1"); XCTFail() }
        catch { XCTAssertFalse(error.localizedDescription.contains("PRIVATE")) }
    }

    func testPromptEmbedsContextAndQuestionInChinese() {
        let prompt = AnswerPrompt.build(context: "CTX-EXCERPT", question: "为什么失败？", chinese: true)
        XCTAssertTrue(prompt.contains("CTX-EXCERPT"))
        XCTAssertTrue(prompt.contains("为什么失败？"))
        XCTAssertTrue(prompt.contains("用户问题"))
    }

    func testPromptEmbedsContextAndQuestionInEnglish() {
        let prompt = AnswerPrompt.build(context: nil, question: "Why did it fail?", chinese: false)
        XCTAssertTrue(prompt.contains("Why did it fail?"))
        XCTAssertFalse(prompt.contains("nil"))
    }

    func testCodexArgumentsAreReadOnlyHeadless() {
        let arguments = AnswerAgent.arguments(for: "codex", prompt: "Q")
        XCTAssertEqual(arguments, ["exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral", "Q"])
    }

    func testClaudeArgumentsAreHeadlessJSON() {
        let arguments = AnswerAgent.arguments(for: "claude", prompt: "Q")
        XCTAssertEqual(arguments, ["-p", "--output-format", "json", "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--disable-slash-commands", "Q"])
    }

    func testUnsupportedAgentHasNoInvocation() {
        XCTAssertNil(AnswerAgent.arguments(for: "cursor", prompt: "Q"))
        XCTAssertTrue(AnswerAgent.executableNames(for: "cursor").isEmpty)
        XCTAssertNil(AnswerAgent.resolveExecutable("cursor"))
    }

    func testParseCodexCollectsAgentMessages() throws {
        let stdout = """
        {"type":"thread.started","thread_id":"t1"}
        {"type":"item.completed","item":{"type":"reasoning","text":"thinking"}}
        {"type":"item.completed","item":{"type":"agent_message","text":"答案第一段"}}
        {"type":"item.completed","item":{"type":"command_execution","command":"ls"}}
        {"type":"item.completed","item":{"type":"agent_message","text":"答案第二段"}}
        {"type":"turn.completed"}
        """
        let answer = try AnswerAgent.parse("codex", stdout: stdout)
        XCTAssertEqual(answer, "答案第一段\n\n答案第二段")
    }

    func testParseCodexDeduplicatesRepeatedMessages() throws {
        let stdout = """
        {"type":"item.completed","item":{"type":"agent_message","text":"same answer"}}
        {"type":"item.completed","item":{"type":"agent_message","text":"same answer"}}
        """
        XCTAssertEqual(try AnswerAgent.parse("codex", stdout: stdout), "same answer")
    }

    func testParseCodexThrowsWithoutAgentMessage() {
        let stdout = """
        {"type":"thread.started","thread_id":"t1"}
        {"type":"item.completed","item":{"type":"reasoning","text":"thinking"}}
        """
        XCTAssertThrowsError(try AnswerAgent.parse("codex", stdout: stdout))
    }

    func testParseClaudeReadsResultEnvelope() throws {
        let stdout = #"{"type":"result","subtype":"success","is_error":false,"result":"最终回答","duration_ms":10}"#
        XCTAssertEqual(try AnswerAgent.parse("claude", stdout: stdout), "最终回答")
    }

    func testParseClaudeSurfacesErrorEnvelope() {
        let stdout = #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"boom"}"#
        XCTAssertThrowsError(try AnswerAgent.parse("claude", stdout: stdout)) { error in
            XCTAssertEqual((error as? AnswerEngineError)?.errorDescription, "Agent reported an error")
        }
    }

    func testParseClaudeFallsBackToPlainText() throws {
        XCTAssertEqual(try AnswerAgent.parse("claude", stdout: "  plain answer  \n"), "plain answer")
    }

    func testParseClaudeThrowsOnEmptyOutput() {
        XCTAssertThrowsError(try AnswerAgent.parse("claude", stdout: "   \n"))
    }
}
