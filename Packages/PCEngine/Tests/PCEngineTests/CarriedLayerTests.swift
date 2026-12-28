// A layer a newer photocraft wrote that this version can't draw (`Adjustment.carried`): it changes nothing beneath it, can't be
// edited, is copied and saved as it was, and a PSD says that it left it out. MIT OR Apache-2.0, © ArtCraft Team and the
// PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
@testable import PCFormat
import PCFoundation
@testable import PCIO
import PCIOCore
import PCPSD
import Testing

@Suite struct CarriedLayerTests {
    static let clarity = CarriedAdjustment(form: .adjustment, kind: "ClarityDehaze", json: Array(#"{"ClarityDehaze":{"clarity":30.0,"dehaze":-10.0}}"#.utf8))

    /// A red canvas under the kept layer, which is active.
    func session() throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": 16, "height": 16, "background": "#c04020"])
        try s.edit("Open") { doc, active in
            let l = Layer(name: "Clarity", content: .adjustment(.carried(Self.clarity)))
            doc.layers.append(l)
            active = l.id
        }
        return s
    }

    func kept(_ s: Session) -> [CarriedAdjustment] {
        s.active!.doc.walk().compactMap { if case .adjustment(.carried(let c)) = $0.layer.content { c } else { nil } }
    }

    @Test func itChangesNothingBeneathIt() throws {
        let s = try session()
        let with = try StyleTestSupport.pixel(s, 8, 8)
        try s.execute("layer.hideLayers")
        #expect(try StyleTestSupport.pixel(s, 8, 8) == with)
    }

    @Test func itCantBeEditedButCanBeCopied() throws {
        let s = try session()
        let before = s.active!.doc
        do {
            try s.execute("layer.setAdjustment", ["clarity": 50])
            Issue.record("edited a layer this version can't draw")
        } catch { #expect("\(error)".contains("can't be edited"), "\(error)") }
        #expect(s.active!.doc == before)
        try s.execute("layer.duplicate")
        #expect(kept(s) == [Self.clarity, Self.clarity])
        try s.execute("layer.setProps", ["opacity": 0.4])
        #expect(s.active!.doc.layers.last?.opacity == 0.4 && kept(s).count == 2)
    }

    @Test func aPcraftKeepsItAndAPSDSaysItLeftItOut() throws {
        let s = try session()
        let doc = s.active!.doc
        #expect(try PcraftFormat.load(PcraftFormat.save(doc)) == doc)
        let options = EngineIO.options(s.services)
        let out = try DocumentIO.export(doc, as: "a.psd", options: options)
        #expect(out.warnings.contains { $0.contains("\"Clarity\"") && $0.contains("Clarity and Dehaze") && $0.contains(".pcraft") }, "\(out.warnings)")
        #expect(!(try PSDFile(bytes: out.bytes).compatibilityIssues().contains { $0.severity == .error }))
        // Opening the .pcraft says so too.
        let opened = try DocumentIO.importFile(name: "a.pcraft", bytes: try PcraftFormat.save(doc), options: options)
        #expect(opened.warnings.contains { $0.contains("\"Clarity\"") }, "\(opened.warnings)")
    }
}
