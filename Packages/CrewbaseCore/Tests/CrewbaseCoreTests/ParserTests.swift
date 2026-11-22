import XCTest
@testable import CrewbaseCore

func fixture(_ name: String) throws -> String {
    guard let url = Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures") else {
        throw XCTSkip("Missing fixture \(name)")
    }
    return try String(contentsOf: url, encoding: .utf8)
}

final class ClaudeParserTests: XCTestCase {
    func testSimpleReplyStreamsTextAndUsage() throws {
        var state = RunState()
        let outputs = ClaudeStreamParser().consumeAll(try fixture("claude-2.1.330-hi"), into: &state)

        XCTAssertEqual(state.text, "Hi there!")
        XCTAssertEqual(outputs, [.delta("Hi there!")])
        XCTAssertEqual(state.sessionId, "c23a8257-9f84-40e3-9c7c-038f8fa22d8a")
        XCTAssertEqual(state.costUsd, 0.00200404, accuracy: 1e-9)
        XCTAssertEqual(state.usage, TokenUsage(input: 2 + 8767, output: 7, cacheRead: 24694, cacheWrite: 8767))
        XCTAssertNil(state.error)
        XCTAssertTrue(state.steps.isEmpty)
    }

    func testRateLimitEventIsRecorded() throws {
        var state = RunState()
        _ = ClaudeStreamParser().consumeAll(try fixture("claude-2.1.330-hi"), into: &state)
        let fiveHour = try XCTUnwrap(state.rateLimit?.windows["five_hour"])
        XCTAssertEqual(fiveHour.utilization, 0.05, accuracy: 1e-9)
        XCTAssertEqual(fiveHour.resetsAt, 1_795_285_200)
    }

    func testToolUseBecomesSteps() throws {
        var state = RunState()
        let outputs = ClaudeStreamParser().consumeAll(try fixture("claude-2.1.330-tool"), into: &state)

        XCTAssertEqual(state.steps.count, 2)
        XCTAssertEqual(state.steps.first, Step(name: "Read", detail: "/tmp/crewbase-fixture/note.txt"))
        XCTAssertEqual(state.text, "hello")
        XCTAssertEqual(outputs.filter { if case .step = $0 { true } else { false } }.count, 2)
        XCTAssertEqual(state.costUsd, 0.00330738, accuracy: 1e-9)
    }

    func testRepeatedAssistantMessagesAreDeduplicatedByToolUseID() throws {
        let lines = try fixture("claude-2.1.330-tool").split(separator: "\n").map(String.init)
        let assistant = lines.filter { $0.contains(#""type":"assistant""#) }
        var state = RunState()
        let parser = ClaudeStreamParser()
        for line in lines + assistant + assistant { _ = parser.consume(line, into: &state) }
        XCTAssertEqual(state.steps.count, 2)
    }

    func testSubAgentEventsAreIgnored() {
        var state = RunState()
        let parser = ClaudeStreamParser()
        _ = parser.consume(#"{"type":"stream_event","parent_tool_use_id":"toolu_1","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"inner"}}}"#, into: &state)
        _ = parser.consume(#"{"type":"assistant","parent_tool_use_id":"toolu_1","message":{"content":[{"type":"tool_use","id":"x","name":"Grep","input":{"pattern":"a"}}]}}"#, into: &state)
        XCTAssertEqual(state.text, "")
        XCTAssertTrue(state.steps.isEmpty)
    }

    func testBlankLineBetweenMessagesAndCrewbasePrefix() {
        var state = RunState()
        let parser = ClaudeStreamParser()
        let delta: (String) -> String = { #"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#($0)"}}}"# }
        _ = parser.consume(delta("First."), into: &state)
        _ = parser.consume(#"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","id":"t1","name":"mcp__crewbase__save_memory","input":{"text":"likes tea"}}]}}"#, into: &state)
        _ = parser.consume(#"{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"message_start"}}"#, into: &state)
        _ = parser.consume(delta("Second."), into: &state)
        XCTAssertEqual(state.text, "First.\n\nSecond.")
        XCTAssertEqual(state.steps, [Step(name: "save_memory", detail: "likes tea")])
    }

    func testErrorResultAndFallbackText() {
        var state = RunState()
        _ = ClaudeStreamParser().consume(#"{"type":"result","is_error":true,"subtype":"error_during_execution","result":"Model not found"}"#, into: &state)
        XCTAssertEqual(state.error, "Model not found")

        var ok = RunState()
        _ = ClaudeStreamParser().consume(#"{"type":"result","is_error":false,"result":"Fallback text","total_cost_usd":0.5,"usage":{}}"#, into: &ok)
        XCTAssertEqual(ok.text, "Fallback text")
        XCTAssertEqual(ok.costUsd, 0.5)
    }

    func testMalformedLinesAreIgnored() {
        var state = RunState()
        XCTAssertTrue(ClaudeStreamParser().consume("not json", into: &state).isEmpty)
        XCTAssertTrue(ClaudeStreamParser().consume(#"{"type":"something_new"}"#, into: &state).isEmpty)
    }
}

final class CodexParserTests: XCTestCase {
    func testNewSessionWithShellStep() throws {
        var state = RunState()
        _ = CodexEventParser().consumeAll(try fixture("codex-0.167.0-new"), into: &state)
        XCTAssertEqual(state.sessionId, "01a1fe5e-32d1-7e61-9f99-8fd3c59d7030")
        XCTAssertEqual(state.text, "Hi there")
        XCTAssertEqual(state.steps, [Step(name: "Shell", detail: "/bin/zsh -lc 'cat note.txt'")])
        XCTAssertEqual(state.usage, TokenUsage(input: 54153 - 39808, output: 34, cacheRead: 39808, cacheWrite: 0))
        XCTAssertNil(state.error, "config warning items must not become errors")
        XCTAssertEqual(state.costUsd, 0)
    }

    func testResumeKeepsSessionID() throws {
        var state = RunState(sessionId: "01a1fe5e-32d1-7e61-9f99-8fd3c59d7030")
        _ = CodexEventParser().consumeAll(try fixture("codex-0.167.0-resume"), into: &state)
        XCTAssertEqual(state.sessionId, "01a1fe5e-32d1-7e61-9f99-8fd3c59d7030")
        XCTAssertEqual(state.text, "hello")
    }

    func testTurnFailedSetsError() throws {
        var state = RunState()
        _ = CodexEventParser().consumeAll(try fixture("codex-0.167.0-error"), into: &state)
        XCTAssertEqual(state.error, "The 'not-a-real-model' model is not supported when using Codex with a ChatGPT account.")
        XCTAssertEqual(state.text, "")
    }

    func testMultipleAgentMessagesAreSeparated() {
        var state = RunState()
        let p = CodexEventParser()
        _ = p.consume(#"{"type":"item.completed","item":{"type":"agent_message","text":"One"}}"#, into: &state)
        _ = p.consume(#"{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"a.txt"},{"path":"b.txt"}]}}"#, into: &state)
        _ = p.consume(#"{"type":"item.completed","item":{"type":"agent_message","text":"Two"}}"#, into: &state)
        XCTAssertEqual(state.text, "One\n\nTwo")
        XCTAssertEqual(state.steps, [Step(name: "Edit", detail: "a.txt, b.txt")])
    }
}

final class PlainTextParserTests: XCTestCase {
    func testStripsANSIAndJoinsLines() {
        var state = RunState()
        let p = PlainTextParser()
        _ = p.consume("\u{1B}[1mHello\u{1B}[0m", into: &state)
        _ = p.consume("world", into: &state)
        XCTAssertEqual(state.text, "Hello\nworld")
    }
}

final class PlanParserTests: XCTestCase {
    private func plans(_ outputs: [ParserOutput]) -> [[PlanItem]] {
        outputs.compactMap { if case .plan(let items) = $0 { items } else { nil } }
    }

    /// Captured from Claude Code 2.1.330 with CLAUDE_CODE_ENABLE_TODO_TOOLS=1 (TaskCreate/TaskUpdate).
    func testClaudeTaskToolsBecomeLivePlan() throws {
        var state = RunState()
        let outputs = ClaudeStreamParser().consumeAll(try fixture("claude-2.1.330-plan"), into: &state)
        let updates = plans(outputs)

        // Three creates, then in progress and completed for each of the three tasks.
        XCTAssertEqual(updates.count, 9)
        XCTAssertEqual(updates[2].map(\.text), ["Create a.txt", "Create b.txt", "Create c.txt"])
        XCTAssertEqual(updates[2].map(\.status), [.pending, .pending, .pending])
        XCTAssertEqual(updates[3].map(\.status), [.inProgress, .pending, .pending])
        XCTAssertEqual(updates[3][0].label(working: true), "Creating a.txt")
        XCTAssertEqual(updates[3][0].label(working: false), "Create a.txt")
        XCTAssertEqual(updates[3].currentItem?.text, "Create a.txt")
        XCTAssertEqual(updates[7].map(\.status), [.completed, .completed, .inProgress])

        let final = try XCTUnwrap(state.plan)
        XCTAssertEqual(final.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(final.completedCount, 3)
        XCTAssertNil(final.currentItem)
        // Plan tools stay out of the steps list; the Bash calls remain.
        XCTAssertFalse(state.steps.contains { ClaudePlanTools.names.contains($0.name) })
        XCTAssertEqual(state.steps.filter { $0.name == "Bash" }.count, 3)
    }

    func testClaudeTodoWriteReplacesPlan() {
        let line = #"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","id":"toolu_1","name":"TodoWrite","input":{"todos":[{"content":"Run the tests","status":"completed","activeForm":"Running the tests"},{"content":"Fix the bug","status":"in_progress","activeForm":"Fixing the bug"},{"content":"Open the PR","status":"pending","activeForm":"Opening the PR"}]}}]}}"#
        var state = RunState()
        let outputs = ClaudeStreamParser().consume(line, into: &state)
        XCTAssertEqual(plans(outputs).count, 1)
        XCTAssertEqual(state.plan?.map(\.status), [.completed, .inProgress, .pending])
        XCTAssertEqual(state.plan?.currentItem?.label(working: true), "Fixing the bug")
        XCTAssertTrue(state.steps.isEmpty)
    }

    func testClaudeTaskUpdateDeletesAndIgnoresUnknownIds() {
        var state = RunState()
        let parser = ClaudeStreamParser()
        _ = parser.consume(#"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","id":"t1","name":"TaskCreate","input":{"subject":"Read the code","activeForm":"Reading the code"}}]}}"#, into: &state)
        // An older result shape with no tool_use_result: the id comes from the text.
        _ = parser.consume(#"{"type":"user","parent_tool_use_id":null,"message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"Task #7 created successfully: Read the code"}]}}"#, into: &state)
        XCTAssertEqual(state.plan?.first?.id, "7")
        let unknown = parser.consume(#"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","id":"t2","name":"TaskUpdate","input":{"taskId":"99","status":"completed"}}]}}"#, into: &state)
        XCTAssertTrue(plans(unknown).isEmpty)
        _ = parser.consume(#"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","id":"t3","name":"TaskUpdate","input":{"taskId":"7","status":"deleted"}}]}}"#, into: &state)
        XCTAssertEqual(state.plan, [])
    }

    func testClaudeSubAgentPlansAreIgnored() {
        let line = #"{"type":"assistant","parent_tool_use_id":"toolu_parent","message":{"content":[{"type":"tool_use","id":"toolu_9","name":"TodoWrite","input":{"todos":[{"content":"Sub step","status":"pending","activeForm":"Sub stepping"}]}}]}}"#
        var state = RunState()
        XCTAssertTrue(ClaudeStreamParser().consume(line, into: &state).isEmpty)
        XCTAssertNil(state.plan)
    }

    /// Captured from `codex exec --json` 0.167.0 with `-c tools.update_plan={enabled=true}`.
    func testCodexTodoListBecomesLivePlan() throws {
        var state = RunState()
        let outputs = CodexEventParser().consumeAll(try fixture("codex-0.167.0-plan"), into: &state)
        let updates = plans(outputs)

        // Started and three updates; the closing item.completed repeats the last one and is dropped.
        XCTAssertEqual(updates.count, 4)
        XCTAssertEqual(updates[0].map(\.status), [.inProgress, .pending, .pending])
        XCTAssertEqual(updates[1].map(\.status), [.completed, .inProgress, .pending])
        XCTAssertEqual(updates[3].map(\.status), [.completed, .completed, .completed])
        XCTAssertEqual(state.plan?.map(\.text), ["create a.txt", "create b.txt", "create c.txt"])
        XCTAssertEqual(state.steps.filter { $0.name == "Shell" }.count, 3)
        XCTAssertFalse(state.text.isEmpty)
    }

    func testOldMetaWithoutPlanDecodes() throws {
        let json = #"{"steps":[{"name":"Read","detail":"a"}],"status":"done"}"#
        let meta = try JSONDecoder().decode(MessageMeta.self, from: Data(json.utf8))
        XCTAssertNil(meta.plan)
        var withPlan = meta
        withPlan.plan = [PlanItem(id: "1", text: "Ship it", activeForm: "Shipping it", status: .inProgress)]
        let round = try JSONDecoder().decode(MessageMeta.self, from: JSONEncoder().encode(withPlan))
        XCTAssertEqual(round.plan, withPlan.plan)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(withPlan), as: UTF8.self).contains(#""in_progress""#))
    }

    func testCodingPromptAsksDevelopersForPlan() {
        let dev = CodingPromptContext(workDir: "/tmp/r", projectName: "r", keepsPlan: true)
        let other = CodingPromptContext(workDir: "/tmp/r", projectName: "r")
        XCTAssertTrue(dev.promptSection.contains(CodingPromptContext.planLine))
        XCTAssertFalse(other.promptSection.contains(CodingPromptContext.planLine))
    }
}
