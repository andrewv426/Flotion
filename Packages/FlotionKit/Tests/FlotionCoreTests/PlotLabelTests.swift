import Foundation
import Testing
@testable import FlotionCore

/// A label may contain `=`: the value is what follows the last `=`. A bad name gets one short message.
@Suite struct PlotLabelTests {
    private func labels(_ scene: FlowScene) -> Set<String> {
        Set(scene.steps.flatMap(\.marks).map(\.text).filter { !$0.isEmpty })
    }

    @Test func seriesLabelMayContainEquals() throws {
        let source = """
        plot
        x: X = 0..6
        curve f: λ = 1 = exp(-x)
        """
        #expect(FlowForms.validate(source).isEmpty, "\(FlowForms.validate(source))")
        let scene = try FlowScene(source: source)
        #expect(labels(scene).contains("λ = 1"), "\(labels(scene))")
    }

    @Test func axisTitleMayContainEquals() throws {
        let source = """
        plot
        x: Ratio a = b = 0..6
        curve f: F = exp(-x)
        """
        #expect(FlowForms.validate(source).isEmpty, "\(FlowForms.validate(source))")
        let scene = try FlowScene(source: source)
        #expect(labels(scene).contains("Ratio a = b"), "\(labels(scene))")
    }

    @Test func setLabelMayContainEquals() throws {
        let source = """
        plot bars
        k0: Zero = 0.05
        step "Change"
          set k0: Zero = 1 = 0.1
        """
        #expect(FlowForms.validate(source).isEmpty, "\(FlowForms.validate(source))")
        let scene = try FlowScene(source: source)
        #expect(labels(scene).contains("Zero = 1"), "\(labels(scene))")
    }

    @Test func badNameGetsOneShortMessageWithTheReadersValues() {
        let source = """
        plot bars
        0 = 0.05
        1 = 0.1
        """
        let issues = FlowForms.validate(source)
        let names = issues.filter { $0.line == 2 || $0.line == 3 }
        #expect(names.count == 2, "\(issues)")
        #expect(names.contains { $0.line == 2 && $0.message.contains("Try `k0: 0 = 0.05`") }, "\(issues)")
        #expect(names.contains { $0.line == 3 && $0.message.contains("Try `k1: 1 = 0.1`") }, "\(issues)")
        #expect(names.allSatisfy { $0.message.contains("start with a letter") && $0.message.count < 120 }, "\(issues)")
    }
}
