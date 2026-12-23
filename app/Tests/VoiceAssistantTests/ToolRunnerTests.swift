import XCTest
@testable import VoiceAssistantLibrary

/// Runs the Brain's tools on a pretend Mac.
@MainActor
final class ToolRunnerTests: XCTestCase {
    private var mac: FakeMac!
    private var keyboard: FakeKeyboard!
    private var clipboard: FakeClipboard!
    private var spoken: [String] = []

    override func setUp() async throws {
        mac = FakeMac()
        mac.screens = ["Notes": [TextBox(label: "", text: "", isLong: true)]]
        mac.here.box = 0
        keyboard = FakeKeyboard(mac)
        clipboard = FakeClipboard()
        spoken = []
    }

    /// Runs a reply's tools in order, as the conversation does.
    @discardableResult
    private func run(_ words: String, _ tools: String...) async throws -> [ToolTurn.Outcome] {
        let actions = ToolActions(
            change: { text, instruction in instruction == "fail" ? nil : "\(text) [\(instruction)]" },
            extract: { _, fields, _ in
                let fields = fields.isEmpty ? ["name", "phone"] : fields
                return [DataRecord(fields.map { ($0, "\($0) 1") }), DataRecord(fields.map { ($0, "\($0) 2") })]
            },
            speak: { [weak self] text in await MainActor.run { self?.spoken.append(text) } },
            history: { query in query == "tea" ? "You: tea? Beluga: Green." : "" }
        )
        let turn = ToolTurn(ToolRunner(clipboard: clipboard, keyboard: keyboard, places: mac), app: mac.frontApp(), words: words, actions: actions)
        turn.patience = 0.1
        var outcomes: [ToolTurn.Outcome] = []
        for tool in tools {
            let call = try XCTUnwrap(ToolCall.parse(tool), tool)
            outcomes.append(try await turn.run(call))
        }
        return outcomes
    }

    private func failure(_ words: String, _ tools: String...) async -> StepError? {
        do {
            for tool in tools { try await run(words, tool) }
            return nil
        } catch {
            return error as? StepError
        }
    }

    // MARK: Put

    func testCopyAndType() async throws {
        try await run("copy buy milk", #"{"t":"put","w":"Buy milk.","to":"clipboard"}"#)
        XCTAssertEqual(clipboard.text, "Buy milk.")
        let did = try await run("type that and copy it", #"{"t":"put","w":"See you at six.","to":["cursor","clipboard"]}"#)
        XCTAssertEqual(mac.typed, ["See you at six."])
        XCTAssertEqual(clipboard.text, "See you at six.")
        XCTAssertEqual(did, [.did("copied 4 words, typed 4 words")], "The clipboard comes first")
    }

    func testPasteChangedAndReadAloud() async throws {
        clipboard.text = "good morning"
        try await run("paste it in French", #"{"t":"put","from":"clipboard","change":"in French","to":"cursor"}"#)
        XCTAssertEqual(mac.typed, ["good morning [in French]"])
        try await run("read me my clipboard", #"{"t":"put","from":"clipboard","to":"voice"}"#)
        XCTAssertEqual(spoken, ["good morning"])
    }

    func testBoxIsReplacedAndEndIsAdded() async throws {
        mac.screens["Notes"] = [TextBox(text: "old words", isLong: true)]
        try await run("fix this", #"{"t":"put","from":"box","change":"fixed","to":"box"}"#)
        XCTAssertEqual(mac.typed, ["old words [fixed]"])
        try await run("add this", #"{"t":"put","w":"More.","to":"end"}"#)
        XCTAssertEqual(mac.typed, ["old words [fixed]\nMore."])
        try await run("empty this", #"{"t":"put","w":"","to":"box"}"#)
        XCTAssertEqual(mac.typed, [""])
    }

    func testNamedBox() async throws {
        mac.screens["Notes"] = [TextBox(label: "To"), TextBox(label: "Subject", text: "Old"), TextBox(label: "Message body", text: "Sent from my Mac", isLong: true)]
        try await run("subject is lunch", #"{"t":"put","w":"Lunch","to":{"box":"subject"}}"#)
        XCTAssertEqual(mac.typed[1], "Lunch", "A one-line box takes the new words")
        try await run("write hi in the message", #"{"t":"put","w":"Hi. ","to":{"box":"message"}}"#)
        XCTAssertTrue(mac.typed[2].contains("Sent from my Mac"), "A long box keeps what it has")
        try await run("make the subject shorter", #"{"t":"put","from":{"box":"subject"},"change":"shorter","to":"box"}"#)
        XCTAssertEqual(mac.typed[1], "Lunch [shorter]")
        let missing = await failure("put hi in notes", #"{"t":"put","w":"Hi","to":{"box":"notes"}}"#)
        XCTAssertEqual(missing, .notFound("no box called notes. Boxes here: To, Subject, Message body."))
    }

    func testReadsElsewhereThenComesBack() async throws {
        mac.tabs = ["Chrome": ["BBC News", "Gmail"]]
        mac.pages["BBC News"] = "The sun is out."
        try await run("put my BBC tab in this note", #"{"t":"put","from":{"tab":"BBC News","at":"page"},"to":"cursor"}"#)
        XCTAssertEqual(mac.here.app, "Notes")
        XCTAssertEqual(mac.typed, ["The sun is out."])
        XCTAssertEqual(mac.log, ["tab BBC News", "back to Notes"])
    }

    func testTypesInAnotherAppAndSendsThere() async throws {
        mac.screens["Slack"] = [TextBox(label: "Message Sam")]
        mac.hasSendButton = true
        try await run("send crack on in Slack", #"{"t":"put","w":"Crack on.","to":{"app":"Slack","at":"cursor"}}"#, #"{"t":"send"}"#)
        XCTAssertEqual(mac.here.app, "Slack")
        XCTAssertEqual(mac.log, ["app Slack", "send button"])
        XCTAssertEqual(mac.typed, [""])
    }

    func testHandOver() async throws {
        let file = URL(fileURLWithPath: "/tmp/budget.pdf")
        mac.selectedFiles = [file]
        try await run("open this in VS Code", #"{"t":"put","from":"files","to":{"app":"VS Code"}}"#)
        XCTAssertEqual(mac.log, ["handed budget.pdf to VS Code"])
        try await run("copy this file", #"{"t":"put","from":"files","to":"clipboard"}"#)
        XCTAssertEqual(clipboard.content, .files([file]))
        // An app that takes neither: typed in its box, else copied.
        let noBox = await failure("put hi in Mail", #"{"t":"put","w":"Hi","to":{"app":"Mail"}}"#)
        XCTAssertEqual(noBox, .failed("Mail has no text box ready, so I copied it. Paste it in."))
        XCTAssertEqual(clipboard.text, "Hi")
    }

    func testAnAppNameMayBeATab() async throws {
        mac.tabs = ["Chrome": ["Trello - Board"]]
        try await run("go to Trello", #"{"t":"go","to":{"app":"Trello"}}"#)
        XCTAssertEqual(mac.here.tab, "Trello - Board")
        try await run("go to my Slack tab", #"{"t":"go","to":{"tab":"Slack"}}"#)
        XCTAssertEqual(mac.here.app, "Slack")
        let missing = await failure("go to Zed", #"{"t":"go","to":{"app":"Zed"}}"#)
        XCTAssertEqual(missing, .notFound("no app called Zed."))
    }

    func testAddsToAFileAndNeverWritesOverOne() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("todo.txt")
        try "Buy milk".write(to: file, atomically: true, encoding: .utf8)
        mac.files["todo.txt"] = file
        try await run("add eggs to my todo file", #"{"t":"put","w":"Buy eggs","to":{"file":"todo.txt","at":"end"}}"#)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Buy milk\nBuy eggs\n")
        try await run("save this as todo", #"{"t":"put","w":"New","to":{"file":"todo.txt"}}"#)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Buy milk\nBuy eggs\n")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("todo 2.txt"), encoding: .utf8), "New")
    }

    func testNewFilesStayInTheHomeFolder() async {
        let home = URL(fileURLWithPath: "/home/none")
        XCTAssertEqual(FileNames.new("todo", home: home)?.path, "/home/none/Downloads/todo.txt")
        XCTAssertEqual(FileNames.new("~/Desktop/a.md", home: home)?.path, "/home/none/Desktop/a.md")
        for bad in ["/etc/hosts", "../x", ".ssh/config", "Library/LaunchAgents/x.plist", "Desktop/../../x"] {
            XCTAssertNil(FileNames.new(bad, home: home), bad)
        }
    }

    // MARK: What stops it

    func testFailuresSayWhy() async {
        var failed = await failure("paste", #"{"t":"put","from":"clipboard","to":"cursor"}"#)
        XCTAssertEqual(failed, .failed("The clipboard is empty."))
        clipboard.content = .concealed
        failed = await failure("paste", #"{"t":"put","from":"clipboard","to":"cursor"}"#)
        XCTAssertEqual(failed, .failed("That clipboard item is private, so I left it alone."))
        keyboard.isBroken = true
        failed = await failure("type hi", #"{"t":"put","w":"Hi","to":"cursor"}"#)
        XCTAssertEqual(failed, .failed("I couldn't type here."))
        keyboard.block = .secureInput
        failed = await failure("type hi", #"{"t":"put","w":"Hi","to":"cursor"}"#)
        XCTAssertEqual(failed, .failed("That's a password box, so I left it alone."))
    }

    func testNeverTypesWithNoBox() async {
        mac.screens["Notes"] = [TextBox(label: "Title"), TextBox(label: "Body")]
        mac.here.box = nil
        let failed = await failure("type hi", #"{"t":"put","w":"Hi","to":"cursor"}"#)
        XCTAssertEqual(failed, .notFound("no box has the cursor. Boxes here: Title, Body."))
        XCTAssertEqual(mac.log, [])
        mac.screens["Notes"] = [TextBox(label: "Search")]
        try? await run("type hi", #"{"t":"put","w":"Hi","to":"cursor"}"#)
        XCTAssertEqual(mac.typed, ["Hi"], "The only box on screen")
    }

    func testAFailedStepStopsTheRest() async {
        mac.screens["Notes"] = [TextBox(label: "Title", text: "Draft")]
        do {
            try await run("send it to Zed", #"{"t":"go","to":{"app":"Zed"}}"#, #"{"t":"send"}"#)
            XCTFail("It should stop")
        } catch {}
        XCTAssertEqual(keyboard.pressed, [])
        XCTAssertEqual(mac.typed, ["Draft"])
    }

    func testTerminal() async {
        mac.here = .init(app: "Terminal", box: 0)
        mac.screens["Terminal"] = [TextBox(text: "$ ")]
        try? await run("type npm test", #"{"t":"put","w":"npm test\n","to":"cursor"}"#)
        XCTAssertEqual(mac.typed, ["$ npm test"], "Never a new line: it would run")
        let lines = await failure("type both", #"{"t":"put","w":"cd app\nls","to":"cursor"}"#)
        XCTAssertEqual(lines, .failed("That's several lines, so I won't type it in a terminal."))
        let send = await failure("send it", #"{"t":"send"}"#)
        XCTAssertEqual(send, .failed("I won't press return in a terminal."))
    }

    // MARK: Send and keys

    func testSendNeedsTheWordAndEmptiesTheBox() async throws {
        mac.screens["Notes"] = [TextBox(text: "Draft")]
        let unasked = await failure("yeah, do it", #"{"t":"send"}"#)
        XCTAssertEqual(unasked, .failed("I didn't send it: you didn't say send."))
        XCTAssertEqual(keyboard.pressed, [])
        keyboard.returnSends = false
        let stuck = await failure("send it", #"{"t":"send"}"#)
        XCTAssertEqual(stuck, .failed("I didn't see it send."))
        keyboard.returnSends = true
        try await run("send it", #"{"t":"send"}"#)
        XCTAssertEqual(mac.typed, [""])
        let empty = await failure("send it", #"{"t":"send"}"#)
        XCTAssertEqual(empty, .notFound("the box is empty, so there is nothing to send."))
    }

    func testKeysMustBeNamedAndAllowed() async throws {
        try await run("press tab twice, tab", #"{"t":"keys","k":["tab","tab"]}"#)
        XCTAssertEqual(keyboard.pressed, ["tab", "tab"])
        for (words, keys) in [("what's the weather", "[\"return\"]"), ("quit this", "[\"cmd+q\"]"), ("press enter", "[\"return\",\"return\",\"return\",\"return\"]")] {
            let failed = await failure(words, "{\"t\":\"keys\",\"k\":\(keys)}")
            XCTAssertEqual(failed, .failed("I can't press that."), words)
        }
        // "Search for…" in a search box may press return.
        mac.screens["Notes"] = [TextBox(label: "Search", isSearch: true)]
        try await run("search for owls in here", #"{"t":"put","w":"owls","to":"cursor"}"#, #"{"t":"keys","k":["return"]}"#)
        XCTAssertEqual(keyboard.pressed.last, "return")
    }

    // MARK: Data

    func testFillsAForm() async throws {
        mac.screens["Notes"] = [TextBox(label: "City"), TextBox(label: "Country")]
        try await run("Rome in city and Italy in country", #"{"t":"data","w":{"country":"Italy","city":"Rome"},"to":"form"}"#)
        XCTAssertEqual(mac.typed, ["Rome", "Italy"])
        let missing = await failure("fill it", #"{"t":"data","w":{"city":"Oslo","planet":"Earth"},"to":"form"}"#)
        XCTAssertEqual(missing, .notFound("no box called planet. Boxes here: City, Country."))
        XCTAssertEqual(mac.typed, ["Rome", "Italy"], "A wrong name types nothing at all")
        clipboard.text = "Oslo, Norway"
        try await run("fill this in from my clipboard", #"{"t":"data","from":"clipboard","to":"form"}"#)
        XCTAssertEqual(mac.typed, ["City 1", "Country 1"])
    }

    func testTablesAndTheBrain() async throws {
        clipboard.text = "Ana 1, Ben 2"
        try await run("as a table", #"{"t":"data","from":"clipboard","fields":["name"],"to":"clipboard"}"#)
        XCTAssertEqual(clipboard.text, "name\nname 1\nname 2")
        let found = try await run("who is second", #"{"t":"data","from":"clipboard","record":2,"to":"brain"}"#)
        XCTAssertEqual(found, [.found(#"data: [{"name":"name 2","phone":"phone 2"}]"#)])
    }

    func testRecords() async {
        let records = DataRecord.parse("Here:\n[{\"z\":\"1, 2\",\"a\":3},{\"a\":\"x\\ty\"}]")
        XCTAssertEqual(records?.first?.fields.map(\.name), ["z", "a"], "In the order written")
        XCTAssertEqual(DataRecord.table(records ?? [], form: "csv"), "z,a\n\"1, 2\",3\n,x\ty")
        XCTAssertEqual(DataRecord.table(records ?? [], form: ""), "z\ta\n1, 2\t3\n\tx y")
        XCTAssertNil(DataRecord.parse("Sorry, nothing there."))
    }

    // MARK: Go, search and look

    func testLinksAndSearches() async throws {
        clipboard.text = "See https://example.com/a?b=1, thanks"
        try await run("open the link I copied", #"{"t":"go","from":"clipboard"}"#)
        try await run("search for salt & pepper", #"{"t":"search","q":"salt & pepper"}"#)
        try await run("on Amazon", #"{"t":"search","in":"Amazon","q":"boots"}"#)
        XCTAssertEqual(mac.log, ["open https://example.com/a?b=1", "open https://www.google.com/search?q=salt%20%26%20pepper",
                                 "open https://www.amazon.co.uk/s?k=boots"])
        let unknown = await failure("search Netflix", #"{"t":"search","in":"Netflix","q":"owls"}"#)
        XCTAssertEqual(unknown, .notFound("I don't know how to search Netflix. Sites I know: Google, Wikipedia, Amazon, eBay, YouTube, GitHub, Maps, DuckDuckGo."))
        XCTAssertNil(GoTargets.link("flights to Cyprus"))
        XCTAssertEqual(GoTargets.link("google.com")?.absoluteString, "https://google.com")
    }

    func testLookupsTellTheBrain() async throws {
        clipboard.text = "Gate B at 5"
        let found = try await run("when is it", #"{"t":"read","from":"clipboard"}"#, #"{"t":"history","q":"tea"}"#, #"{"t":"history","q":"zebras"}"#)
        XCTAssertEqual(found, [.found(#"clipboard: "Gate B at 5""#), .found(#"history: "You: tea? Beluga: Green.""#),
                               .found("nothing in past conversations about zebras.")])
    }

    func testLongTextShowsTheStartAndTheLinesAskedAbout() async {
        let text = (1...600).map { "Line \($0) about nothing much." }.joined(separator: "\n") + "\nRefunds take 14 days.\nBye."
        let shown = ToolText.excerpt(text, question: "How long do refunds take?")
        XCTAssertLessThan(shown.count, 4_200)
        XCTAssertTrue(shown.hasPrefix("Line 1 about"))
        XCTAssertTrue(shown.contains("Refunds take 14 days."))
        XCTAssertEqual(ToolText.excerpt("Short.", question: "What?"), "Short.")
    }
}
