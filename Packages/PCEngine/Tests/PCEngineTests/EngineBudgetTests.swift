// Bounds on work a script, an action, a batch, an adjustment or a file can ask of the engine.
// Ported from the tests photocraft added after this port's base (#8954 `1c3db2e5c`: crates/engine/src
// automate_cmds/tests.rs, layer_copy_cmds/tests.rs, pixels_tests.rs, video_cmds/tests.rs; the
// playback budget's from `5338f1de4` and #10969), MIT OR Apache-2.0, © ArtCraft Team and the
// PhotoCraft contributors.

import Foundation
import PCDocument
@testable import PCEngine
import PCFoundation
import Testing

@Suite struct EngineBudgetTests {
    typealias Actions = ActionsCommands
    static func state(_ s: Session) -> Actions.ActionState { s.state[Actions.ActionStateKey.self] }

    static func tmp(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pcengine-budget-\(tag)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Playback

    /// photocraft `playback_budget_is_shared_by_nested_calls`.
    @Test func thePlaybackBudgetIsSharedByNestedCalls() {
        let s = Session()
        s.state[Actions.ActionStateKey.self].playbackSteps = Actions.maxPlaybackSteps - 1
        #expect(Actions.consumePlaybackStep(s))
        #expect(!Actions.consumePlaybackStep(s))
    }

    /// photocraft `disabled_steps_are_charged_to_the_playback_budget`: an action of mostly
    /// disabled steps, called over and over from a parent, is charged for every step it stores.
    @Test(.timeLimit(.minutes(2))) func disabledStepsAreChargedToThePlaybackBudget() throws {
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 8])
        let child = Actions.Action("Child", (0 ..< 1000).map { _ in CommandInvocation("select.all", .object([:])) }, disabled: Set(0 ..< 1000))
        let calls = Int(Actions.maxPlaybackSteps) / 1000 * 2
        let parent = Actions.Action("Parent", (0 ..< calls).map { _ in CommandInvocation("actions.play", ["action": "Child"]) })
        s.state[Actions.ActionStateKey.self].list = [child, parent]
        let r = try s.execute("actions.play", ["action": "Parent"])
        let failed = try #require(r["failed"]?["error"]?.stringValue)
        #expect(failed.contains("step limit"), "\(failed)")
        // Each call charges its 1000 stored steps plus the Play step itself.
        let ran = try #require(r["ran"]?.uint64Value)
        #expect(ran < Actions.maxPlaybackSteps / 1000, "\(ran)")
        // A top-level call starts its own count.
        #expect(try s.execute("actions.play", ["action": "Child"])["failed"] == nil)
    }

    // MARK: Scripts

    /// A script file in `dir` that calls each of `callees` through `file.scripts.browse`.
    static func scriptCalling(_ dir: URL, _ name: String, _ callees: [String]) throws -> String {
        let path = dir.appendingPathComponent("\(name).txt").path
        let steps: [JSONValue] = callees.map { ["file.scripts.browse", ["path": .string($0)]] }
        try Data(JSONValue.array(steps).serialized().utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    static func leaf(_ dir: URL) throws -> String {
        let path = dir.appendingPathComponent("leaf.txt").path
        try Data("prefs.get {\"path\":\"performance.historyStates\"}\n".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    /// photocraft `scripts_calling_scripts_share_one_step_budget`: eight levels, each calling the
    /// one below six times, is 6^8 (1.7 million) calls of the leaf.
    @Test(.timeLimit(.minutes(3))) func scriptsCallingScriptsShareOneStepBudget() throws {
        let dir = try Self.tmp("fanout")
        defer { try? FileManager.default.removeItem(at: dir) }
        var below = try Self.leaf(dir)
        for level in 0 ..< 8 { below = try Self.scriptCalling(dir, "level\(level)", [String](repeating: below, count: 6)) }
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 8])
        let r = try s.execute("file.scripts.browse", ["path": .string(below)])
        #expect(r["ok"] == false, "the budget stops the run")
        #expect(r.serialized().contains("steps in all"), "stopped by the budget, not by a failing step")
        #expect(Self.state(s).scriptDepth == 0)
        // The budget restarts with the next top-level script.
        let again = try s.execute("file.scripts.browse", ["script": "prefs.get {\"path\":\"performance.historyStates\"}"])
        #expect(again["ok"] == true)
    }

    /// photocraft `scripts_nested_deeper_than_the_limit_fail`.
    @Test func scriptsNestedDeeperThanTheLimitFail() throws {
        let dir = try Self.tmp("deep")
        defer { try? FileManager.default.removeItem(at: dir) }
        var below = try Self.leaf(dir)
        for level in 0 ..< 20 { below = try Self.scriptCalling(dir, "level\(level)", [below]) }
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 8])
        let r = try s.execute("file.scripts.browse", ["path": .string(below)])
        #expect(r["ok"] == false)
        #expect(r.serialized().contains("nested more than"), "\(r.serialized())")
        #expect(Self.state(s).scriptDepth == 0, "the depth is released")
    }

    /// A script playing actions in a row charges each played step to the script: every top-level
    /// playback restarts its own count, so the playback budget alone would never stop it.
    @Test func playedStepsAreChargedToTheScriptThatPlaysThem() throws {
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 8])
        s.state[Actions.ActionStateKey.self].list = [Actions.Action("A", (0 ..< 10).map { _ in CommandInvocation("select.all", .object([:])) })]
        s.state[Actions.ActionStateKey.self].scriptDepth = 1
        s.state[Actions.ActionStateKey.self].scriptSteps = AutomateCommands.maxScriptSteps - 4
        let r = try s.execute("actions.play", ["action": "A"])
        #expect(r["ran"]?.uint64Value == 4, "\(r.serialized())")
        #expect(r["failed"] != nil)
    }

    // MARK: Batch

    /// A batch inside a played action charges its inputs × steps to the playback tree before it
    /// reads a file; a top-level batch is not limited by it. More than four batches deep is refused.
    @Test func aBatchInsideAPlayedActionChargesThePlaybackTree() throws {
        let dir = try Self.tmp("batch")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Session()
        let p: JSONValue = ["steps": [["select.all", .object([:])], ["select.deselect", .object([:])]],
                            "input": [.string(dir.appendingPathComponent("missing.png").path)], "output": .string(dir.path)]
        s.state[Actions.ActionStateKey.self].playing = 1
        s.state[Actions.ActionStateKey.self].playbackStack = ["Outer"]
        s.state[Actions.ActionStateKey.self].playbackSteps = Actions.maxPlaybackSteps - 1
        #expect(throws: EngineError.self) { try s.execute("file.automate.batch", p) }
        s.state[Actions.ActionStateKey.self].playbackSteps = 10
        _ = try s.execute("file.automate.batch", p)
        #expect(Self.state(s).playbackSteps == 12, "two steps for the one input, spent or not")
        s.state[Actions.ActionStateKey.self] = Actions.ActionState()
        s.state[Actions.ActionStateKey.self].playbackSteps = Actions.maxPlaybackSteps
        _ = try s.execute("file.automate.batch", p)
        s.state[Actions.ActionStateKey.self].batchDepth = Actions.maxBatchDepth
        #expect(throws: EngineError.self) { try s.execute("file.automate.batch", p) }
    }

    // MARK: Adjustments

    /// Two small blocks two billion pixels apart: the content bounds are a grid of 6·10¹³ tiles
    /// that holds nothing, which no adjustment may materialize.
    static func distantBlocks(_ fmt: PixelFormat, _ value: Float) -> Surface {
        var s = Surface(format: fmt, defaultPixel: [Float](repeating: value, count: fmt.channels))
        let px = [Float](repeating: 0.25, count: fmt.channels)
        s.fill(PixelRect(x0: 0, y0: 0, x1: 10, y1: 10), with: px)
        s.fill(PixelRect(x0: 2_000_000_000, y0: 2_000_000_000, x1: 2_000_000_010, y1: 2_000_000_010), with: px)
        return s
    }

    static let far = PixelRect(x0: 2_000_000_005, y0: 2_000_000_005, x1: 2_000_000_006, y1: 2_000_000_006)

    /// photocraft `adjusting_a_layer_of_distant_blocks_visits_only_its_tiles`.
    @Test(.timeLimit(.minutes(1))) func adjustingALayerOfDistantBlocksVisitsOnlyItsTiles() throws {
        var s = Self.distantBlocks(.rgba8, 0)
        try Pixels.adjustSurface(&s, .invert, selection: nil, mode: .rgb)
        let p = s.readRegion(Self.far)
        // Straight colour inverted, alpha untouched.
        #expect(abs(p[0] - 0.75) < 0.01 && abs(p[3] - 0.25) < 0.01, "\(p)")
        #expect(s.tileCount == 2)
    }

    /// photocraft `adjusting_a_mask_of_distant_blocks_visits_only_its_tiles`.
    @Test(.timeLimit(.minutes(1))) func adjustingAMaskOfDistantBlocksVisitsOnlyItsTiles() throws {
        var m = Self.distantBlocks(.gray8, 1)
        try Pixels.adjustMask(&m, .invert, selection: nil)
        #expect(m.defaultPixelValue[0] < 0.01, "the default is inverted: \(m.defaultPixelValue)")
        #expect(abs(m.readRegion(Self.far)[0] - 0.75) < 0.01)
        // Through a selection of its own distant tiles, too.
        var sel = Surface(format: .gray8)
        sel.fill(PixelRect(x0: 0, y0: 0, x1: 10, y1: 10), with: [1])
        sel.fill(PixelRect(x0: 2_000_000_000, y0: 2_000_000_000, x1: 2_000_000_010, y1: 2_000_000_010), with: [1])
        try Pixels.adjustMask(&m, .invert, selection: sel)
        #expect(abs(m.readRegion(Self.far)[0] - 0.25) < 0.01)
    }

    /// photocraft `an_opaque_layer_of_distant_blocks_is_refused_not_half_adjusted`.
    @Test(.timeLimit(.minutes(1))) func anOpaqueLayerOfDistantBlocksIsRefusedNotHalfAdjusted() {
        var s = Self.distantBlocks(.rgba8, 1)
        let before = s
        #expect(throws: EngineError.self) { try Pixels.adjustSurface(&s, .invert, selection: nil, mode: .rgb) }
        #expect(s == before, "a refused adjustment leaves the layer as it was")
    }

    /// photocraft `a_selection_with_a_nonzero_default_over_distant_blocks_is_refused`.
    @Test(.timeLimit(.minutes(1))) func aSelectionWithANonzeroDefaultOverDistantBlocksIsRefused() {
        var m = Surface(format: .gray8, defaultPixel: [0.5])
        let sel = Self.distantBlocks(.gray8, 1)
        #expect(throws: EngineError.self) { try Pixels.adjustMask(&m, .invert, selection: sel) }
    }

    // MARK: Copy Layers, video, files

    /// photocraft `a_copied_group_cannot_nest_the_destination_past_the_group_depth_limit`.
    @Test func aCopiedGroupCannotNestTheDestinationPastTheGroupDepthLimit() throws { try onLargeStack(Self.copiedGroupDepthBody) }

    static func copiedGroupDepthBody() throws {
        let s = Session()
        try s.execute("file.new", ["width": 40, "height": 30])
        let paint = try #require(try s.execute("layer.new.layer", ["name": "paint"])["layer"]?.uint64Value)
        try s.execute("layer.groupLayers", ["layers": [.int(Int(paint))]])
        let st = try #require(s.active)
        let group = try #require(st.activeLayer)
        try s.execute("file.new", ["width": 60, "height": 50])
        // A destination whose active layer sits at the deepest legal level.
        let deep = try #require(try s.execute("layer.new.layer", ["name": "deep"])["layer"]?.uint64Value)
        var top = deep
        for _ in 0 ..< maxGroupDepthLimit { top = try #require(try s.execute("layer.groupLayers", ["layer": .int(Int(top))])["layer"]?.uint64Value) }
        try s.edit("pick") { _, active in active = LayerId(deep) }
        #expect(s.documents[1].doc.maxGroupDepth == maxGroupDepthLimit)
        _ = s.setActive(0)
        let before = s.documents[1].doc
        #expect(throws: EngineError.self) { try s.execute("layer.copyToDocument", ["document": 1, "layers": [.int(Int(group.rawValue))]]) }
        #expect(s.documents[1].doc == before, "nothing was copied")
    }

    /// photocraft `render_video_names_frames_after_the_leaf_of_the_document_name`.
    @Test func renderVideoNamesFramesAfterTheLeafOfTheDocumentName() {
        #expect(VideoCommands.safeStem("clip.mov") == "clip")
        #expect(VideoCommands.safeStem("../../outside/clip.png") == "clip")
        #expect(VideoCommands.safeStem("C:\\Users\\x\\clip.v2.gif") == "clip.v2")
        for hostile in ["..", "../..", "", "/", "a/..", ".hidden."] {
            let stem = VideoCommands.safeStem(hostile)
            #expect(!stem.contains("/") && !stem.contains("\\") && !stem.isEmpty && stem.contains { $0 != "." }, "\(hostile) -> \(stem)")
        }
    }

    /// A timeline loaded from a file can declare any duration; a blank video layer of it is refused.
    @Test func aBlankVideoLayerOfAnOversizedTimelineIsRefused() throws {
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 8])
        try s.edit("timeline") { doc, _ in doc.timeline = Timeline(duration: TimelineCommands.maxDuration + 1, fps: 30) }
        #expect(throws: EngineError.self) { try s.execute("layer.videoLayers.newBlankVideoLayer") }
        #expect(throws: EngineError.self) {
            try VideoCommands.renderVideoWith(s, ["dir": "out"], write: { _, _ in Issue.record("a frame was written") }, progress: { _, _ in true })
        }
    }

    /// A canvas past the flatten limit is refused before it is rendered.
    @Test func anOversizedCanvasIsNotFlattened() throws {
        let s = Session()
        let doc = Document(name: "huge", size: PixelSize(width: 300_000, height: 300_000), mode: .rgb, depth: .u8)
        #expect(throws: EngineError.self) { try FileCommands.flattenedChecked(s, doc, doc.pixelFormat, "file.place") }
    }

    /// The local file system reads regular files only, so a profile, script or footage path that
    /// names a device does not read without end.
    @Test(.timeLimit(.minutes(1))) func theLocalFileSystemReadsRegularFilesOnly() throws {
        #expect(throws: EngineError.self) { try LocalFileSystem().read("/dev/zero") }
        let s = Session()
        #expect(throws: (any Error).self) { try s.execute("file.scripts.browse", ["path": "/dev/zero"]) }
    }

    /// photocraft `b4d6d3f63`: a gated session's PSD save embeds no file a linked smart object
    /// names; an ungated one embeds it as before. Render Video's PSD frames follow the same rule.
    @Test func aGatedSessionsPSDSaveEmbedsNoLinkedFile() throws {
        let dir = try Self.tmp("linked")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Session()
        try s.execute("file.new", ["width": 8, "height": 8, "background": "#336699"])
        let linked = dir.appendingPathComponent("outside.png").path
        try FileCommands.saveDoc(s, try #require(s.active).doc, linked)
        let png = [UInt8](try Data(contentsOf: URL(fileURLWithPath: linked)))
        try s.execute("layer.smartObjects.convertToSmartObject")
        try s.edit("link") { doc, _ in
            guard case .smart(var so) = doc.layers[0].content else { return }
            so.source = .linked(path: linked)
            doc.layers[0].content = .smart(so)
        }
        let doc = try #require(s.active).doc
        guard case .smart(let so) = doc.layers[0].content, case .linked = so.source else { Issue.record("no linked smart object"); return }
        #expect(try FileCommands.encode(s, doc, "x.psd").0.firstRange(of: png) != nil, "a trusted save embeds the linked file")
        s.authorize = { _, _ in }
        let (bytes, warnings) = try FileCommands.encode(s, doc, "x.psd")
        #expect(bytes.firstRange(of: png) == nil, "the linked file is embedded")
        #expect(warnings.contains { $0.contains("written as pixels") }, "\(warnings)")
        // The save commands themselves (a save job), with the gate alone and the local file system.
        for cmd in ["file.saveAs", "file.saveACopy"] {
            let out = dir.appendingPathComponent("\(cmd).psd").path
            try s.execute(cmd, ["path": .string(out)])
            #expect([UInt8](try Data(contentsOf: URL(fileURLWithPath: out))).firstRange(of: png) == nil, "\(cmd) embedded the linked file")
        }
        var frames: [[UInt8]] = []
        _ = try VideoCommands.renderVideoWith(s, ["dir": "out", "format": "psd"], write: { _, b in frames.append(b) }, progress: { _, _ in true })
        #expect(frames.count == 1 && frames[0].firstRange(of: png) == nil)
        // A file system that grants only named files says so itself, gate or not.
        #expect(!DeniedFileSystem().readsDocumentPaths && LocalFileSystem().readsDocumentPaths)
    }

    /// photocraft `mixing_sparse_surfaces_far_apart_does_not_build_their_union` (#8949): 10¹⁰ px
    /// between two single pixels would be 160 GB of floats read densely.
    @Test(.timeLimit(.minutes(1))) func mixingSparseSurfacesFarApartDoesNotBuildTheirUnion() {
        let fmt = PixelFormat(mode: .rgb, sample: .f32, alpha: true)
        var base = Surface(format: fmt), filtered = Surface(format: fmt)
        base.fill(PixelRect(x0: 0, y0: 0, x1: 1, y1: 1), with: [0.2, 0.4, 0.6, 1])
        let far = PixelRect(x0: 100_000, y0: 100_000, x1: 100_001, y1: 100_001)
        filtered.fill(far, with: [1, 0, 0, 1])
        let mixed = SmartCommands.maskMix(base, filtered, LayerMask(surface: Surface(format: .gray8, defaultPixel: [1])))
        #expect(mixed.readRegion(far) == [1, 0, 0, 1])
        // The base's pixel is gone where the filtered result is clear, as in one dense pass.
        #expect(mixed.readRegion(PixelRect(x0: 0, y0: 0, x1: 1, y1: 1))[3] == 0)
    }

    /// photocraft `a_path_that_only_starts_with_color_settings_is_not_in_that_section`: the port
    /// validates every path against the defaults' shape, so these were never in the section.
    @Test func aPathThatOnlyStartsWithColorSettingsIsNotInThatSection() throws {
        let s = Session()
        for path in ["colorSettingsworkingRgb", "colorSettings.", "colorSettings..workingRgb"] {
            #expect(throws: (any Error).self, "\(path)") { try s.execute("prefs.set", ["path": .string(path), "value": "/dev/zero"]) }
        }
    }
}
