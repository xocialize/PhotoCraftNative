// The two halves of a round trip through photocraft itself (AB-T-0684), run by hand with photocraft's own format crate
// in between: `base` writes a native document for photocraft to open and extend; `resave` opens photocraft's file and
// saves it again, as an archive and as a directory bundle, for photocraft to open and compare. Both do nothing unless
// `PCRAFT_ORACLE_DIR` names a folder.

import Foundation
@testable import PCFormat
import PCDocument
import PCFoundation
import Testing

/// `richDoc` plus the layers photocraft's newer fields sit on: three adjustments, a Stroke and a Bevel style, a
/// polygon, a plain triangle path and a line.
func carryBaseDoc() -> Document {
    var d = richDoc(.rgb, .u8)
    let identity: [SIMD4<Float>] = [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0)]
    d.layers.append(Layer(name: "Mixer", content: .adjustment(.channelMixer(.init(matrix: identity)))))
    d.layers.append(Layer(name: "Lookup", content: .adjustment(.colorLookup(.init(name: "Tiny", lut: (0 ..< 24).map { Float($0) / 23 }, size: 2)))))
    d.layers.append(Layer(name: "Map", content: .adjustment(.gradientMap(.init(stops: [GradientMapStop(0, SIMD3(0, 0, 0)), GradientMapStop(1, SIMD3(1, 1, 1))])))))
    var styled = Layer.raster("Styled", format: d.pixelFormat)
    styled.withRaster { $0.setPixel(x: 3, y: 4, [1, 0.5, 0.25, 1]) }
    styled.effects.items.append(.stroke(StrokeFx(common: FxCommon(.normal, 1), size: 3, position: .outside, paint: .color(.black))))
    styled.effects.items.append(.bevelEmboss(Bevel()))
    d.layers.append(styled)
    d.layers.append(Layer(name: "Poly", content: .shape(ShapeLayer(
        path: VectorPath([.polygon([(50, 10), (90, 80), (10, 80)])]), fill: .solid(.black),
        live: .polygon(rect: SIMD4(10, 10, 80, 70), sides: 5, starRatio: 1)))))
    d.layers.append(Layer(name: "Tri", content: .shape(ShapeLayer(path: VectorPath([.polygon([(500, 300), (600, 400), (400, 400)])]), fill: .solid(.black)))))
    d.layers.append(Layer(name: "Arrow", content: .shape(ShapeLayer(
        path: VectorPath([.polygon([(10, 8), (200, 8), (200, 12), (10, 12)])]), fill: .solid(.black),
        live: .line(from: SIMD2(10, 10), to: SIMD2(200, 10), weight: 4)))))
    return d
}

@Suite struct PhotocraftCarryOracle {
    static var dir: URL? { ProcessInfo.processInfo.environment["PCRAFT_ORACLE_DIR"].map { URL(fileURLWithPath: $0) } }

    @Test func base() throws {
        guard let dir = Self.dir else { return }
        try Data(save(carryBaseDoc())).write(to: dir.appendingPathComponent("base.pcraft"))
    }

    /// Three files for `pcraft-oracle open` (AB-D-0304): a plain document whose manifest carries the `x-xocialize.requires`
    /// member, a document with every layer `PhotocraftForm` writes, and a ZIP64 archive.
    @Test func versions() throws {
        guard let dir = Self.dir else { return }
        let plain = try save(richDoc(.rgb, .u8))
        try Data(try withManifest(plain) { $0[Manifest.requiresKey] = ["something_native"] }).write(to: dir.appendingPathComponent("member.pcraft"))
        try Data(save(Self.ownLayers())).write(to: dir.appendingPathComponent("filter.pcraft"))
        let w = PcraftWriter()
        w.forceZip64 = true
        try Data(w.saveZip(richDoc(.rgb, .u8)).0).write(to: dir.appendingPathComponent("zip64.pcraft"))
    }

    static func ownLayers() -> Document {
        var d = FilterAdjustmentFormatTests.doc()
        d.layers.append(Layer(name: "Light", content: .adjustment(.brightnessContrast(.init(brightness: 9, contrast: 20, mode: .light, exposure: 1.5, whites: -10, blacks: 5, highlights: -30, shadows: 40)))))
        return d
    }

    /// `filter-photocraft.pcraft` is `filter.pcraft` as photocraft saved it again (`pcraft-oracle resave`), without the
    /// members it has no field for: the same document but for Light's unused Brightness and Grain, whose settings are
    /// then the nearest to photocraft's.
    @Test func ownLayersSavedByPhotocraft() throws {
        guard let dir = Self.dir, let bytes = try? Data(contentsOf: dir.appendingPathComponent("filter-photocraft.pcraft")) else { return }
        let ours = Self.ownLayers(), back = try load([UInt8](bytes))
        #expect(back.walk().map(\.layer.name) == ours.walk().map(\.layer.name))
        for (a, b) in zip(ours.walk(), back.walk()) {
            switch (a.layer.content, b.layer.content) {
            case (.adjustment(.filter(.grain(let g))), .adjustment(.filter(.grain(let h)))):
                print("grain \(g) -> \(h)")
                #expect(h.seed == g.seed && h.roughness == g.roughness)
            case (.adjustment(.brightnessContrast(var g)), .adjustment(.brightnessContrast(let h))) where g.mode == .light:
                g.brightness = 0
                #expect(g == h)
            case (.adjustment(let g), .adjustment(let h)): #expect(g == h, "\(a.layer.name)")
            default: break
            }
        }
    }

    /// The save lock against photocraft (AB-T-0694), in the folder `lock-bundle`. With `PCRAFT_ORACLE_LOCK=save`: one
    /// directory save waiting half a second, its outcome written to `native-lock.txt` (run while `pcraft-oracle hold`
    /// holds the lock, and again after). With `PCRAFT_ORACLE_LOCK=hold`: the lock taken here, `native-holding` written,
    /// and kept for eight seconds (run `pcraft-oracle savedir` meanwhile).
    @Test func lock() throws {
        guard let dir = Self.dir, let mode = ProcessInfo.processInfo.environment["PCRAFT_ORACLE_LOCK"] else { return }
        let bundle = dir.appendingPathComponent("lock-bundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        if mode == "hold" {
            let hold = try SaveLockTests.Hold(bundle)
            try Data().write(to: dir.appendingPathComponent("native-holding"))
            Thread.sleep(forTimeInterval: 8)
            hold.release()
            return
        }
        let w = PcraftWriter()
        w.lockWait = 0.5
        var outcome = "native saved"
        do { try w.saveDir(SaveLockTests.smallDoc("Native"), bundle) } catch { outcome = "native refused: \(error)" }
        try Data(outcome.utf8).write(to: dir.appendingPathComponent("native-lock.txt"))
    }

    @Test func resave() throws {
        guard let dir = Self.dir else { return }
        let source = dir.appendingPathComponent("upstream.pcraft")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let doc = try load([UInt8](Data(contentsOf: source)))
        try Data(save(doc)).write(to: dir.appendingPathComponent("resaved.pcraft"))
        let bundle = dir.appendingPathComponent("resaved-dir.pcraft")
        try? FileManager.default.removeItem(at: bundle)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        _ = try PcraftWriter().saveDir(doc, bundle)
    }
}
