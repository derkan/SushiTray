import XCTest
@testable import SushiTray

final class CommandTokenizerTests: XCTestCase {
    func testFullLineCommentsAreRemoved() {
        let command = """
        # launch notes
          # indented comment
        sushi serve --port 12345
        """
        XCTAssertEqual(CommandTokenizer.tokenize(command), ["sushi", "serve", "--port", "12345"])
    }

    func testTrailingCommentIsRemoved() {
        XCTAssertEqual(
            CommandTokenizer.tokenize("sushi serve --port 1 # keep this out"),
            ["sushi", "serve", "--port", "1"]
        )
    }

    func testHashInsideQuotesIsLiteral() {
        XCTAssertEqual(
            CommandTokenizer.tokenize("sushi serve --note '#a #b' --tag \"#c\""),
            ["sushi", "serve", "--note", "#a #b", "--tag", "#c"]
        )
    }

    func testHashInsideMultilineQuotesIsLiteral() {
        let command = "sushi serve --note \"first\n# still quoted\""
        XCTAssertEqual(
            CommandTokenizer.tokenize(command),
            ["sushi", "serve", "--note", "first\n# still quoted"]
        )
    }

    func testMidWordHashIsLiteral() {
        XCTAssertEqual(
            CommandTokenizer.tokenize("sushi serve --note a#b"),
            ["sushi", "serve", "--note", "a#b"]
        )
        XCTAssertEqual(
            CommandTokenizer.tokenize("sushi serve --note \"foo\"#bar"),
            ["sushi", "serve", "--note", "foo#bar"]
        )
    }

    func testEscapedHashIsLiteral() {
        XCTAssertEqual(
            CommandTokenizer.tokenize("sushi serve --note \\#hash"),
            ["sushi", "serve", "--note", "#hash"]
        )
    }

    func testCommentEndingWithBackslashDoesNotSwallowNextLine() {
        let command = """
        sushi serve \\
          --port 1 \\
          # why port 1? \\
          --model foo
        """
        XCTAssertEqual(
            CommandTokenizer.tokenize(command),
            ["sushi", "serve", "--port", "1", "--model", "foo"]
        )
    }

    func testCommentWithCrlfLineEndingIsRemoved() {
        XCTAssertEqual(CommandTokenizer.tokenize("# note\r\nsushi serve"), ["sushi", "serve"])
    }

    func testCommentOnlyCommandIsEmpty() {
        XCTAssertTrue(CommandTokenizer.tokenize("# just a note\n  # another").isEmpty)
        let result = ServeCommandParser.buildLaunchArguments(command: "# nothing here")
        guard case .failure(let error) = result else {
            return XCTFail("expected failure for a comment-only command")
        }
        XCTAssertEqual(error.message, "Empty serve command.")
    }

    func testLaunchArgumentsOmitParentPID() {
        // Sushi 1.10+ exits with "unrecognized argument '--parent-pid'".
        guard case .success(let spec) = ServeCommandParser.buildLaunchArguments(
            command: "/bin/echo serve --log-file /tmp/sushi-test.log"
        ) else {
            return XCTFail("expected a launch spec")
        }
        XCTAssertFalse(spec.args.contains("--parent-pid"))
    }

    func testCommentedOutFlagsDoNotAffectParsing() {
        let command = """
        # sushi serve --model /old/model --port 999 --log-file /tmp/old.log
        sushi serve --model ~/.sushi/models/new --port 12345
        """
        XCTAssertEqual(
            ServeCommandParser.modelPath(from: CommandTokenizer.tokenize(command)),
            PathExpanding.normalize("~/.sushi/models/new")
        )
        XCTAssertEqual(ServeCommandParser.connection(fromCommand: command).port, 12345)
        XCTAssertEqual(
            ServeCommandParser.logFilePath(fromCommand: command),
            PathExpanding.normalize(ServeCommandParser.defaultLogFile)
        )
    }

    func testLineContinuationAndQuotesStillWork() {
        let command = """
        sushi serve \\
          --model "My Model" \\
          --temp 1
        """
        XCTAssertEqual(
            CommandTokenizer.tokenize(command),
            ["sushi", "serve", "--model", "My Model", "--temp", "1"]
        )
    }

    func testSmartDashRestorationStillWorks() {
        XCTAssertEqual(
            CommandTokenizer.tokenize("sushi serve —model foo"),
            ["sushi", "serve", "--model", "foo"]
        )
    }
}