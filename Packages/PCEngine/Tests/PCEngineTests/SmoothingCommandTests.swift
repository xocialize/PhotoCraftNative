// Port of photocraft (crates/engine/tests/it/brush_smoothing.rs; #2138, #29314), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.
//
// Smoothing in the painting commands: the switch, the tools that have none, and Stroke Path, which follows its path.

import Testing
import PCDocument
import PCFoundation
import PCPaint
@testable import PCEngine

@Suite struct SmoothingCommandTests {
    func session(_ w: Int = 200, _ h: Int = 200) throws -> Session {
        let s = Session()
        try s.execute("file.new", ["width": .int(w), "height": .int(h), "depth": 8, "mode": "rgb"])
        return s
    }

    @Test func theSwitchIsAnOptionOfTheBrush() throws {
        let s = try session()
        try s.execute("tools.setBrush", ["brush": ["smoothing": ["enabled": false, "amount": 0.6, "pulledString": true]]])
        let off = s.tools.brush.smoothing
        #expect(!off.enabled && off.amount == 0.6 && off.pulledString)
        try s.execute("tools.setBrush", ["preset": .string(s.tools.presets[0].name)])
        #expect(s.tools.brush.smoothing == off, "picking a preset keeps the tool's smoothing")
        // A stroke's own amount turns it on for that stroke; `false` turns it off.
        #expect(try !BrushCommands.resolveBrush(s, [:], "paint.stroke").smoothing.enabled)
        let on = try BrushCommands.resolveBrush(s, ["smoothing": 0.4], "paint.stroke").smoothing
        #expect(on.enabled && on.amount == 0.4 && !s.tools.brush.smoothing.enabled)
        try s.execute("tools.setBrush", ["brush": ["smoothing": ["enabled": true]]])
        let line = try BrushCommands.resolveBrush(s, ["smoothing": false], "paint.stroke").smoothing
        #expect(!line.enabled && line.amount == 0.6)
        #expect(throws: (any Error).self) { try s.execute("tools.setBrush", ["brush": ["smoothing": ["enabled": "no"]]]) }
    }

    @Test func someToolsHaveNoSmoothing() throws {
        let s = try session()
        s.tools.brush.smoothing = Smoothing(amount: 0.5)
        for cmd in ["paint.cloneStamp", "paint.healingBrush", "paint.spotHealing", "paint.dodge", "paint.smudge"] {
            let (stroke, _) = try RetouchCommands.parseBrush(s, ["points": [[10, 10], [90, 90]], "smoothing": 50], cmd)
            #expect(stroke.brush.smoothing.enabled == ["paint.dodge", "paint.smudge"].contains(cmd), "\(cmd)")
        }
        for cmd in ["paint.colorReplacement", "paint.backgroundEraser", "paint.mixerBrush"] {
            #expect(try BrushCommands.resolveBrush(s, ["smoothing": 0.5], cmd).smoothing.enabled == (cmd == "paint.mixerBrush"), "\(cmd)")
        }
        #expect(try !BrushCommands.pencilBrush(s, ["block": true]).smoothing.enabled)
    }

    /// With Smoothing off a sparse stroke is the polygon through its points; at 0 % it is the curve.
    @Test func zeroRoundsAndFalseDoesNot() throws {
        func inked(_ smoothing: JSONValue) throws -> Float {
            let s = try session()
            try s.execute("paint.stroke", ["points": [[20, 100], [100, 20], [180, 100]], "size": 6, "hardness": 1, "color": "#000000",
                                           "brush": ["pressureSize": false], "smoothing": smoothing])
            let d = try #require(s.active?.doc)
            guard case .raster(let surf) = d.layer(try #require(s.active?.activeLayer))?.content else { return -1 }
            // Halfway along the first leg, on the straight line.
            return surf.readRegion(PixelRect(x: 60, y: 60, width: 1, height: 1))[0]
        }
        #expect(try inked(false) < 0.05 && inked(0) > 0.9)
    }

    @Test func pointsSayWhetherTheyAreAPens() throws {
        let p = try BrushCommands.parsePoints(["points": [[1, 2], [1, 2, 0.5], [1, 2, 1, 0, 0, 0, 8, 1, 0], ["x": 1, "y": 2], ["x": 1, "y": 2, "pressure": 1]]], "t")
        #expect(p.map(\.pressurePresent) == [false, true, false, false, true])
    }

    /// Stroke Path follows its path with every tool, whatever the tool brush's Smoothing: the pixels are those of a brush
    /// without any. (The fourteen tools that paint through their own command used to take it along.)
    @Test func strokePathFollowsItsPathWithEveryTool() throws {
        func stroked(_ tool: String, _ amount: Float) throws -> [Float] {
            let s = try session()
            try s.execute("edit.fill", ["color": "#a08060"])
            try s.execute("paint.stroke", ["points": [[10, 40], [190, 60]], "size": 50, "hardness": 1, "color": "#c03020", "smoothing": false])
            s.tools.brush.smoothing = Smoothing(enabled: amount > 0, amount: amount)
            try s.execute("path.set", ["path": ["subpaths": [["closed": false, "knots": [[20, 40], [100, 170], [180, 40]]]]]])
            try s.execute("path.stroke", ["tool": .string(tool), "size": 12, "hardness": 60, "source": [60, 60], "color": "#00ff40"])
            let d = try #require(s.active?.doc)
            guard case .raster(let surf) = d.layer(try #require(s.active?.activeLayer))?.content else { return [] }
            return surf.readRegion(PixelRect(x: 0, y: 0, width: 200, height: 200))
        }
        for tool in ["brush", "pencil", "eraser"] + VectorCommands.strokePathTools.map(\.0) {
            let off = try stroked(tool, 0)
            #expect(try !off.isEmpty && stroked(tool, 0.5) == off, "\(tool)")
        }
    }
}
