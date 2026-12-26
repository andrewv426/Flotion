import Testing
import FlotionCore
@testable import FlotionMCP

/// The first message a model sees lists every form on one line. A form's full guide is sent only when a call for it fails.
@Suite struct FlowGuideTests {
    @Test func formsAreListedOneLineEachAndGuidesStayOutOfTheFirstMessage() throws {
        let diagramTools = FlotionTools.definitions.filter { $0.name.hasSuffix("_diagram") && $0.name != "get_diagram" }
        #expect(diagramTools.count == 2)
        for tool in diagramTools {
            let description = tool.description ?? ""
            for form in FlowForms.all {
                let line = description.split(separator: "\n").first { $0.hasPrefix("- `\(form.name)`") }
                #expect(line != nil, "\(tool.name) does not list `\(form.name)`")
                #expect(!form.example.contains("\n") && !form.use.contains("\n"), "`\(form.name)` use or example spans lines")
                #expect(!description.contains(form.guide), "\(tool.name) sends the full guide of `\(form.name)` up front")
            }
        }
    }
}
