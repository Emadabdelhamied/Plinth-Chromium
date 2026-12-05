import Foundation
import Testing
@testable import PlinthChromiumApp

@Suite struct MarkdownWriterTests {
    func write(_ blocks: [MDBlock], _ change: (inout MarkdownOptions) -> Void = { _ in }) -> String {
        var options = MarkdownOptions()
        change(&options)
        return MarkdownWriter.write(MDDocument(blocks: blocks), options)
    }

    @Test func headingsInBothStyles() {
        let blocks: [MDBlock] = [.heading(1, [.text("Title")]), .heading(2, [.text("Part")]), .heading(3, [.text("Bit")])]
        #expect(write(blocks) == "# Title\n\n## Part\n\n### Bit\n")
        #expect(write(blocks) { $0.headingStyle = .setext } == "Title\n=====\n\nPart\n----\n\n### Bit\n")
        // The biggest heading can be moved down a level, and the rest with it.
        #expect(write(blocks) { $0.topHeadingLevel = 2 } == "## Title\n\n### Part\n\n#### Bit\n")
    }

    @Test func emphasisLinksAndCode() {
        let p: MDBlock = .paragraph([.text("A "), .strong([.text("bold ")]), .text("and "), .emphasis([.text("soft")]), .text(" "),
                                     .code("x`y"), .text(" "), .link([.text("site")], url: "https://a.example/b c")])
        #expect(write([p]) == "A **bold** and *soft* ``x`y`` [site](<https://a.example/b c>)\n")
        #expect(write([p]) { $0.emphasis = .underscore } == "A __bold__ and _soft_ ``x`y`` [site](<https://a.example/b c>)\n")
        #expect(write([p]) { $0.links = .textOnly } == "A **bold** and *soft* ``x`y`` site\n")
    }

    @Test func referenceLinksAreListedOnceAtTheEnd() {
        let blocks: [MDBlock] = [.paragraph([.link([.text("a")], url: "https://a.example"), .text(" "),
                                             .link([.text("b")], url: "https://b.example"), .text(" "),
                                             .link([.text("again")], url: "https://a.example")])]
        #expect(write(blocks) { $0.links = .reference }
                == "[a][1] [b][2] [again][1]\n\n[1]: https://a.example\n[2]: https://b.example\n")
    }

    @Test func escapesOnlyWhatMarkdownWouldMisread() {
        #expect(write([.paragraph([.text("a*b [c] <d> snake_case _lead 3.50 #1 C#")])])
                == "a\\*b \\[c\\] \\<d> snake_case \\_lead 3.50 #1 C#\n")
        // At the start of a paragraph: a list item, a heading or a quote.
        #expect(write([.paragraph([.text("1. not a list")])]) == "1\\. not a list\n")
        #expect(write([.paragraph([.text("- not a list")])]) == "\\- not a list\n")
        #expect(write([.paragraph([.text("# not a heading")])]) == "\\# not a heading\n")
        #expect(write([.paragraph([.text("> not a quote")])]) == "\\> not a quote\n")
        #expect(write([.paragraph([.text("-5 degrees")])]) == "-5 degrees\n")
        #expect(write([.paragraph([.text("a*b")])]) { $0.escapeText = false } == "a*b\n")
    }

    @Test func nestedListsAndLineBreaks() {
        let list: MDBlock = .list(ordered: false, start: 1, items: [
            [.paragraph([.text("one")]), .list(ordered: true, start: 3, items: [[.paragraph([.text("three")])], [.paragraph([.text("four")])]])],
            [.paragraph([.text("two"), .lineBreak, .text("more")])],
        ])
        #expect(write([list]) == "- one\n  3. three\n  4. four\n- two\\\n  more\n")
        #expect(write([list]) { $0.bullet = .star; $0.lineBreaks = .html } == "* one\n  3. three\n  4. four\n* two<br>\n  more\n")
        #expect(write([list]) { $0.lineBreaks = .spaces }.contains("- two  \n  more"))
    }

    @Test func codeBlocksInEveryStyle() {
        let code: MDBlock = .code(language: "dart", text: "void main() {}\n")
        #expect(write([code]) == "```dart\nvoid main() {}\n```\n")
        #expect(write([code]) { $0.codeBlocks = .tildes } == "~~~dart\nvoid main() {}\n~~~\n")
        #expect(write([code]) { $0.codeBlocks = .indented } == "    void main() {}\n")
        // A fence longer than any run of backticks inside.
        #expect(write([.code(language: nil, text: "```\nx\n```")]) == "````\n```\nx\n```\n````\n")
    }

    @Test func tablesInEveryStyle() {
        let table: MDBlock = .table(header: [[.text("Name")], [.text("Price")]],
                                    rows: [[[.text("Tea | hot")], [.text("3.50")]], [[.text("Cake")]]], alignments: [.none, .right])
        #expect(write([table]) == """
        | Name       | Price |
        | ---------- | ----: |
        | Tea \\| hot | 3.50  |
        | Cake       |       |

        """)
        #expect(write([table]) { $0.tables = .html } == """
        <table>
          <thead><tr><th>Name</th><th>Price</th></tr></thead>
          <tbody>
            <tr><td>Tea | hot</td><td>3.50</td></tr>
            <tr><td>Cake</td><td></td></tr>
          </tbody>
        </table>

        """)
        #expect(write([table]) { $0.tables = .text } == "Name\tPrice\nTea | hot\t3.50\nCake\t\n")
    }

    @Test func picturesAndPageBreaks() {
        let blocks: [MDBlock] = [.paragraph([.image(alt: "A cat", source: "Doc-images/cat.png")]), .pageBreak(2), .rule]
        #expect(write(blocks) == "![A cat](Doc-images/cat.png)\n\n---\n")
        #expect(write(blocks) { $0.images = .altText } == "A cat\n\n---\n")
        #expect(write(blocks) { $0.images = .drop } == "---\n")
        #expect(write(blocks) { $0.pageBreaks = .comment } == "![A cat](Doc-images/cat.png)\n\n<!-- page 2 -->\n\n---\n")
    }

    @Test func wrapsLongParagraphsButNeverBeforeAMarker() {
        let text = "one two three four five six seven eight nine ten - eleven"
        let out = write([.paragraph([.text(text)])]) { $0.wrap = 30 }
        let lines = out.split(separator: "\n")
        #expect(lines.count > 1)
        #expect(lines.allSatisfy { !$0.hasPrefix("- ") && $0.count <= 32 })
        #expect(out.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) == text)
        // Inside a list, the wrapped lines line up under the text.
        let list = write([.list(ordered: true, start: 1, items: [[.paragraph([.text("first item text that is long enough to wrap")])]])]) {
            $0.wrap = 30
        }
        #expect(list == "1. first item text that is\n   long enough to wrap\n")
    }

    @Test func frontMatterAndContents() {
        let doc = MDDocument(title: nil, blocks: [.heading(2, [.text("Intro")]), .paragraph([.text("Hi")]),
                                                  .heading(3, [.text("More Things!")]), .heading(2, [.text("Intro")])])
        var options = MarkdownOptions()
        options.frontMatter = true
        options.tableOfContents = true
        let out = MarkdownWriter.write(doc, options, source: "file \"a\".docx", date: Date(timeIntervalSince1970: 43_200))
        #expect(out.hasPrefix("---\ntitle: \"Intro\"\nsource: \"file \\\"a\\\".docx\"\nconverted: 1970-01-01\n---\n\n**Contents**\n\n"))
        #expect(out.contains("- [Intro](#intro)\n  - [More Things!](#more-things)\n- [Intro](#intro-1)"))
        #expect(out.hasSuffix("# Intro\n\nHi\n\n## More Things!\n\n# Intro\n"))
    }

    @Test func optionsFromAnOlderFileKeepTheirDefaults() throws {
        let options = try JSONDecoder().decode(MarkdownOptions.self, from: Data(#"{"bullet": "*", "wrap": 80, "links": "nonsense"}"#.utf8))
        #expect(options.bullet == .star)
        #expect(options.wrap == 80)
        #expect(options.links == .inline)
        #expect(options.mainContentOnly)
    }
}

@Suite struct MarkdownReaderTests {
    @Test func csvWithQuotesAndASemicolon() {
        let doc = MarkdownReaders.csv("name;price;note\nTea;3.50;\"hot; sweet\"\nCake;12;\"two\nlines\"\n", MarkdownOptions())
        #expect(MarkdownWriter.write(doc, MarkdownOptions()) == """
        | name | price | note         |
        | ---- | ----: | ------------ |
        | Tea  | 3.50  | hot; sweet   |
        | Cake | 12    | two<br>lines |

        """)
        #expect(MarkdownReaders.guessDelimiter("a\tb\tc\n1\t2\t3") == "\t")
        #expect(MarkdownReaders.guessDelimiter("a,b\n") == ",")
        #expect(MarkdownReaders.parseCSV("\u{FEFF}a,\"b \"\"q\"\"\"\r\n1,2", delimiter: ",") == [["a", "b \"q\""], ["1", "2"]])
    }

    @Test func csvWithoutAHeader() {
        var options = MarkdownOptions()
        options.csvHeader = false
        options.alignNumbers = false
        let doc = MarkdownReaders.csv("1,2\n3,4", options)
        #expect(MarkdownWriter.write(doc, options) == "|     |     |\n| --- | --- |\n| 1   | 2   |\n| 3   | 4   |\n")
    }

    @Test func jsonInEveryStyle() throws {
        var options = MarkdownOptions()
        #expect(MarkdownWriter.write(try MarkdownReaders.json(#"{"a":1}"#, options), options) == "```json\n{\n  \"a\": 1\n}\n```\n")
        options.jsonStyle = .outline
        #expect(MarkdownWriter.write(try MarkdownReaders.json(#"{"a": 1, "b": {"c": [1, "x"]}, "d": null}"#, options), options)
                == "- **a**: 1\n- **b**\n  - **c**\n    1. 1\n    2. x\n- **d**: `null`\n")
        options.jsonStyle = .table
        #expect(MarkdownWriter.write(try MarkdownReaders.json(#"[{"a": 1, "b": {"x": 1}}, {"a": 2, "c": true}]"#, options), options) == """
        | a   | b         | c    |
        | --- | --------- | ---- |
        | 1   | `{"x":1}` |      |
        | 2   |           | true |

        """)
        #expect(throws: JSONParseError.self) { try MarkdownReaders.json("{", options) }
    }

    @Test func plainTextAndCode() {
        let text = MarkdownReaders.text("First line\nsecond\n\n\nNext paragraph", MarkdownOptions())
        #expect(MarkdownWriter.write(text, MarkdownOptions()) == "First line\\\nsecond\n\nNext paragraph\n")
        var asCode = MarkdownOptions()
        asCode.textStyle = .codeBlock
        #expect(MarkdownWriter.write(MarkdownReaders.text("x", asCode), asCode) == "```\nx\n```\n")
        #expect(MarkdownWriter.write(MarkdownReaders.code("let a = 1", fileExtension: "SWIFT"), MarkdownOptions()) == "```swift\nlet a = 1\n```\n")
    }

    @Test func notebooks() throws {
        let doc = try FileToMarkdown.notebook(##"""
        {"cells": [{"cell_type": "markdown", "source": ["# Title\n", "Text"]},
                   {"cell_type": "code", "source": "print(1)", "outputs": [{"output_type": "stream", "text": ["1\n"]}]}],
         "metadata": {"language_info": {"name": "python"}}}
        """##)
        #expect(MarkdownWriter.write(doc, MarkdownOptions()) == "# Title\nText\n\n```python\nprint(1)\n```\n\n```text\n1\n```\n")
    }

    @Test func flatListItemsNestByLevel() {
        let blocks = FlatListItem.lists([
            .init(level: 0, ordered: false, start: 1, content: [.text("a")]),
            .init(level: 1, ordered: true, start: 1, content: [.text("a1")]),
            .init(level: 1, ordered: true, start: 2, content: [.text("a2")]),
            .init(level: 0, ordered: false, start: 1, content: [.text("b")]),
        ])
        #expect(MarkdownWriter.write(MDDocument(blocks: blocks), MarkdownOptions()) == "- a\n  1. a1\n  2. a2\n- b\n")
    }

    @Test func namesForFilesAndPictureFolders() {
        #expect(FileToMarkdown.sanitisedName("a/b:c?") == "a-b-c-")
        #expect(FileToMarkdown.sanitisedName("  ") == "Document")
        #expect(FileToMarkdown.imageFolder(for: "Report") == "Report-images")
    }
}

@Suite struct HTMLToMarkdownTests {
    static let page = """
    <!doctype html><html><head><title>Hello &amp; welcome</title><style>p{}</style></head><body>
    <nav><a href="/">Home</a></nav>
    <article><h1>Post</h1><div>Lead <b>bold</b> and <a href="/x">x</a></div>
    <p>Some <b>bold</b>, <i>italic</i> and <a href="../about">a link</a>.<br>Next line</p>
    <ul><li>One<li>Two<ul><li>Two A</li></ul></ul><ol start="3"><li>Three</li></ol>
    <pre><code class="language-dart">void main() {}</code></pre><blockquote><p>Quote</p></blockquote>
    <table><tr><th>Name</th><th>Age</th></tr><tr><td>Ada</td><td>36</td></tr></table>
    <img src="/pic.png" alt="A picture"><hr><p hidden>secret</p><p style="display: none">gone</p><script>x()</script>
    </article><footer>Foot</footer></body></html>
    """

    func convert(_ html: String = page, _ change: (inout MarkdownOptions) -> Void = { _ in }) -> (MDDocument, String) {
        var options = MarkdownOptions()
        change(&options)
        let doc = HTMLToMarkdown(options: options, base: URL(string: "https://example.com/blog/post")).convert(html)
        return (doc, MarkdownWriter.write(doc, options))
    }

    @Test func aWholePage() {
        let (doc, out) = convert()
        #expect(doc.title == "Hello & welcome")
        #expect(out == """
        # Post

        Lead **bold** and [x](https://example.com/x)

        Some **bold**, *italic* and [a link](https://example.com/about).\\
        Next line

        - One
        - Two
          - Two A

        3. Three

        ```dart
        void main() {}
        ```

        > Quote

        | Name | Age |
        | ---- | --- |
        | Ada  | 36  |

        ![A picture](https://example.com/pic.png)

        ---

        """)
    }

    @Test func menusAndFootersStayWhenAsked() {
        let (_, out) = convert { $0.mainContentOnly = false }
        #expect(out.contains("[Home](https://example.com/)"))
        #expect(out.contains("Foot"))
        #expect(!out.contains("secret") && !out.contains("gone") && !out.contains("x()"))
    }

    @Test func entitiesAndWhitespace() {
        #expect(HTMLTree.decodeEntities("&lt;a&gt; &amp;&nbsp;&#169; &#x41; &unknown;") == "<a> &\u{00A0}© A &unknown;")
        let (_, out) = convert("<p>  many \n\n spaces&nbsp;here </p>")
        #expect(out == "many spaces here\n")
    }

    @Test func treeClosesWhatBrowsersClose() {
        let root = HTMLTree.parse("<p>one<p>two<table><tr><td>a<td>b</table><!-- note --><br/><img src=x>")
        #expect(root.all("p").count == 2)
        #expect(root.all("td").count == 2)
        #expect(root.first("td")?.textContent == "a")
        #expect(root.first("img")?.attributes["src"] == "x")
        #expect(!root.textContent.contains("note"))
    }

    @Test func tablesWithSpansAndHeads() {
        let (_, out) = convert("<table><thead><tr><td>A</td><td>B</td><td>C</td></tr></thead>"
                               + "<tbody><tr><td colspan=2>wide</td><td>c</td></tr></tbody></table>")
        #expect(out == "| A    | B   | C   |\n| ---- | --- | --- |\n| wide |     | c   |\n")
    }
}
