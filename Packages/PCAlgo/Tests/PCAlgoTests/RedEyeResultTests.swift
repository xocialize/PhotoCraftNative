// Port of photocraft-algo (crates/algo/src/redeye.rs `mod tests`, redeye_neutral_result_tests.rs, redeye_search_area_tests.rs, redeye_flash_skin_tests.rs), MIT OR Apache-2.0, © ArtCraft Team and the PhotoCraft contributors.

import Foundation
@testable import PCAlgo
import Testing

private typealias Pixel = SIMD4<Float>

private func px8(_ r: Float, _ g: Float, _ b: Float) -> Pixel { Pixel(r / 255, g / 255, b / 255, 1) }

/// Whether pixel (`x`, `y`)'s centre lies within `r` of (`cx`, `cy`).
private func inDisc(_ x: Int, _ y: Int, _ cx: Float, _ cy: Float, _ r: Float) -> Bool { hypotf(Float(x) + 0.5 - cx, Float(y) + 0.5 - cy) <= r }

private func levels(_ p: Pixel) -> SIMD3<Int> { SIMD3((0..<3).map { Int((min(max(p[$0], 0), 1) * 255).rounded()) }) }

private func near(_ a: SIMD3<Int>, _ b: SIMD3<Int>, _ tol: Int) -> Bool { (0..<3).allSatisfy { abs(a[$0] - b[$0]) <= tol } }

private func isNeutral(_ q: SIMD3<Int>) -> Bool { abs(q.x - q.y) <= 10 && abs(q.x - q.z) <= 10 }

/// The largest colour difference between two pixel arrays, in 8-bit levels.
private func maxMove(_ a: [Pixel], _ b: [Pixel]) -> Float {
    zip(a, b).reduce(0) { m, p in max(m, abs(p.0.x - p.1.x), abs(p.0.y - p.1.y), abs(p.0.z - p.1.z)) } * 255
}

/// photocraft #12567: a click replaces the pupil with a dark neutral grey, darkest in the middle.
/// Pupil Size widens the dark core and Darken Amount sets its depth; neither changes the search. The
/// oracle is the issue's test document (8-bit values) with the issue's tolerances.
@Suite struct RedEyeNeutralResultTests {
    fileprivate static let skin = px8(200, 150, 120), white = px8(255, 255, 255), red = px8(210, 40, 40), orange = px8(230, 120, 60)
    fileprivate static let lash = px8(30, 30, 30), greyIris = px8(60, 60, 60)

    /// Eye A row y = 200 at Pupil 50 / Darken 50 in the reference (`x`, R, G, B).
    static let row5050: [(Int, SIMD3<Int>)] = [
        (182, [70, 64, 64]), (186, [55, 49, 49]), (190, [37, 34, 35]), (194, [25, 24, 24]), (198, [20, 20, 20]),
        (202, [22, 21, 21]), (206, [30, 29, 29]), (210, [45, 42, 42]), (214, [64, 54, 54]),
    ]

    /// The window the engine reads around a click at (200, 200): search radius plus halo.
    static let origin: (Int32, Int32) = (130, 130), side = 141

    static func highlight(_ x: Int, _ y: Int) -> Bool { (204..<208).contains(x) && (192..<196).contains(y) }

    /// An eye at (200, 200) in document coordinates: white r = 40, pupil r = 18 of `pupil`, and (for
    /// Eye A) the 4 × 4 highlight at x 204–207, y 192–195, as the engine's read window.
    fileprivate static func eye(_ pupil: Pixel, _ highlight: Bool) -> [Pixel] {
        (0..<side * side).map { i in
            let x = i % side + 130, y = i / side + 130
            if highlight && Self.highlight(x, y) { return white }
            return inDisc(x, y, 200, 200, 18) ? pupil : inDisc(x, y, 200, 200, 40) ? white : skin
        }
    }

    @discardableResult
    fileprivate static func click(_ px: inout [Pixel], _ pupil: Float = 50, _ darken: Float = 50, at: (Int32, Int32) = (200, 200)) -> UInt32 {
        RedEye.apply(&px, width: side, height: side, click: at, origin: origin, pupilSize: pupil, darken: darken)
    }

    /// The document pixel (x, y) as 8-bit RGB.
    fileprivate static func at(_ px: [Pixel], _ x: Int, _ y: Int) -> SIMD3<Int> { levels(px[(y - 130) * side + x - 130]) }

    fileprivate static func centre(_ px: [Pixel]) -> SIMD3<Int> { at(px, 199, 200) }

    fileprivate static func paint(_ px: inout [Pixel], _ c: Pixel, _ f: (Int, Int) -> Bool) {
        for i in px.indices where f(i % side + 130, i / side + 130) { px[i] = c }
    }

    @Test func eyeAAt5050TurnsDarkAndNeutralLikeTheReferenceRow() {
        let before = Self.eye(Self.red, true)
        var px = before
        #expect(Self.click(&px) > 900, "the whole pupil changes")
        for (x, want) in Self.row5050 { #expect(near(Self.at(px, x, 200), want, 15), "x \(x): \(Self.at(px, x, 200)) vs reference \(want)") }
        #expect(Self.centre(px).max() <= 30, "centre \(Self.centre(px))")
        let changed = zip(before, px).filter { $0 != $1 }
        #expect(changed.allSatisfy { isNeutral(levels($0.1)) }, "a changed pixel is not neutral")
        #expect(!changed.contains { $0.0 == Self.white }, "a white sclera or highlight pixel changed")
        #expect(!changed.contains { $0.0 == Self.skin }, "a skin pixel changed")
    }

    @Test func theOrangePupilTurnsNeutralGrey() {
        var px = Self.eye(Self.orange, false)
        #expect(Self.click(&px) > 900)
        #expect(near(Self.at(px, 200, 200), [70, 69, 69], 15), "centre \(Self.at(px, 200, 200))")
        let tinted = (182..<218).flatMap { y in (182..<218).map { Self.at(px, $0, y) } }.filter { !isNeutral($0) }
        #expect(tinted.isEmpty, "\(tinted.count) not neutral, e.g. \(tinted.first ?? .zero)")
    }

    /// Whether every pixel of Eye A's pupil lost its red.
    fileprivate static func noRedLeft(_ px: [Pixel]) -> Bool {
        (182..<218).allSatisfy { y in
            (182..<218).allSatisfy { x in !inDisc(x, y, 200, 200, 18) || highlight(x, y) || at(px, x, y) != [210, 40, 40] }
        }
    }

    @Test func pupilSizeWidensTheCoreAndDarkenSetsItsDepth() {
        func run(_ pupil: Float, _ darken: Float) -> Int {
            var px = Self.eye(Self.red, true)
            Self.click(&px, pupil, darken)
            #expect(Self.noRedLeft(px), "\(pupil)/\(darken): the whole pupil changes, not only a patch around the click")
            return Self.centre(px).x
        }
        let p1 = run(1, 50), p50 = run(50, 50), p100 = run(100, 50)
        #expect(p100 < p50 && p50 < p1, "centre by Pupil Size: 1 → \(p1), 50 → \(p50), 100 → \(p100)")
        let d1 = run(50, 1), d100 = run(50, 100)
        #expect(abs(d1 - 68) <= 15, "Darken 1 centre \(d1), reference 68")
        #expect(d100 <= 15, "Darken 100 centre \(d100)")
    }

    @Test func aSecondClickOnTheCorrectedEyeChangesAtMost5() {
        var px = Self.eye(Self.red, true)
        Self.click(&px)
        let once = px
        Self.click(&px)
        #expect(maxMove(once, px) <= 5)
    }

    /// Pupil Size 1 used to search only 8 px around the click and leave the rest of the pupil red.
    @Test func pupilSizeNoLongerLimitsTheSearch() {
        var a = Self.eye(Self.red, true), b = a
        #expect(Self.click(&a, 1) == Self.click(&b, 50))
    }

    @Test func aSecondClickOnTheHighlightLeavesTheSkinAlone() {
        // A first click on the highlight still finds and corrects the red pupil.
        var px = Self.eye(Self.red, true)
        #expect(Self.click(&px, at: (206, 194)) > 900)
        #expect(Self.centre(px).max() <= 30, "centre \(Self.centre(px))")
        // Clicking the same point again must not flood the skin around the eye.
        let once = px
        Self.click(&px, at: (206, 194))
        #expect(maxMove(once, px) <= 5)
    }

    /// A first click must still correct the red pupil: no red pixel left, dark neutral centre.
    fileprivate static func expectCorrected(_ px: [Pixel], _ n: UInt32, _ what: Comment) {
        #expect(n > 900, what)
        #expect(centre(px).max() <= 30, what)
        #expect(noRedLeft(px), what)
    }

    @Test func aFirstClickBetweenADarkLashAndThePupilCorrectsThePupil() {
        // The click at row 179 is 2 px from the lash on rows 176–177 and 3 px from the red.
        var px = Self.eye(Self.red, true)
        Self.paint(&px, Self.lash) { x, y in (190..<211).contains(x) && (176..<178).contains(y) }
        let n = Self.click(&px, at: (200, 179))
        Self.expectCorrected(px, n, "lash")
        #expect(Self.at(px, 200, 176) == [30, 30, 30], "the lash is left alone")
    }

    @Test func aFirstClickOnADarkGreyIrisRingCorrectsThePupil() {
        // A dark grey iris from the pupil edge (r 18) out to r 24; the click lands on the ring.
        var px = Self.eye(Self.red, true)
        Self.paint(&px, Self.greyIris) { x, y in inDisc(x, y, 200, 200, 24) && !inDisc(x, y, 200, 200, 18) }
        let n = Self.click(&px, at: (200, 179))
        Self.expectCorrected(px, n, "iris ring")
        #expect(Self.at(px, 200, 178) == [60, 60, 60], "the iris is left alone")
        // A second click on the corrected eye (now one dark disc with the iris) changes nothing.
        let once = px
        #expect(Self.click(&px, at: (206, 194)) == 0 && once == px)
    }

    @Test func aFirstClickOnADarkCoreInsideARedRingCorrectsTheRing() {
        var px = Self.eye(Self.red, false)
        Self.paint(&px, Self.lash) { x, y in inDisc(x, y, 200, 200, 6) }
        #expect(Self.click(&px) > 800, "the red ring changes")
        #expect(Self.at(px, 200, 188) != [210, 40, 40], "the ring kept its red")
    }

    @Test func aFirstClickOnTheHighlightNextToADarkFleckCorrectsThePupil() {
        // A single black pixel beside the highlight is nearer the click than any red.
        var px = Self.eye(Self.red, true)
        Self.paint(&px, px8(0, 0, 0)) { x, y in x == 206 && y == 193 }
        let n = Self.click(&px, at: (206, 194))
        Self.expectCorrected(px, n, "dark fleck")
        #expect(Self.at(px, 206, 193) == [0, 0, 0], "the fleck is left alone")
    }

    @Test func aFirstClickOnAThickGreyIrisCorrectsTheSmallRedPupil() {
        // A grey iris out to r 24 around a red pupil of r 8; the click lands on the grey.
        var px = Self.eye(Self.red, true)
        Self.paint(&px, Self.greyIris) { x, y in inDisc(x, y, 200, 200, 24) }
        Self.paint(&px, Self.red) { x, y in inDisc(x, y, 200, 200, 8) }
        let before = px
        #expect(Self.click(&px, at: (200, 179)) > 150, "the red pupil changes")
        #expect(Self.centre(px).max() <= 30, "centre \(Self.centre(px))")
        for y in 170..<231 {
            for x in 170..<231 {
                let q = Self.at(px, x, y)
                if inDisc(x, y, 200, 200, 8) ? !isNeutral(q) : q != Self.at(before, x, y) { Issue.record("(\(x),\(y)) \(q)") }
            }
        }
    }

    @Test func aSecondClickOnABrightCorrectedPupilLeavesTheSkinAlone() {
        // A light red pupil stays above the dark-neutral luminance after one correction.
        var px = Self.eye(px8(255, 153, 153), false)
        #expect(Self.click(&px) > 900, "the first click corrects the pupil")
        #expect(isNeutral(Self.centre(px)), "centre \(Self.centre(px))")
        let once = px
        Self.click(&px)
        #expect(maxMove(once, px) <= 5)
        #expect(Self.at(px, 200, 150) == [200, 150, 120], "the skin is left alone")
    }

    @Test func aClickOnSkinFillingASmallCanvasChangesNothing() {
        // The read window is clipped to the 64 × 64 canvas, so skin that fills it reaches the clipped
        // window edge and must still count as a miss, not as a pupil.
        let before = [Pixel](repeating: Self.skin, count: 64 * 64)
        var px = before
        #expect(RedEye.apply(&px, width: 64, height: 64, click: (32, 32), origin: (0, 0), pupilSize: 50, darken: 50) == 0)
        #expect(px == before, "the skin is left alone")
    }

    @Test func aPupilInsideAClippedCanvasIsStillCorrected() {
        var px = (0..<64 * 64).map { i in
            inDisc(i % 64, i / 64, 32, 32, 10) ? Self.red : inDisc(i % 64, i / 64, 32, 32, 22) ? Self.white : Self.skin
        }
        #expect(RedEye.apply(&px, width: 64, height: 64, click: (32, 32), origin: (0, 0), pupilSize: 50, darken: 50) > 250)
        let q = px[32 * 64 + 32]
        #expect(abs(q.x - q.y) < 1e-5 && abs(q.x - q.z) < 1e-5, "centre \(q) is not neutral")
        #expect(px[0] == Self.skin, "the skin is left alone")
    }
}

/// How far a click searches and what it does on plain skin (photocraft #12568).
@Suite struct RedEyeSearchAreaTests {
    fileprivate static let skin = px8(200, 150, 120), red = px8(210, 40, 40)

    fileprivate static func click(_ px: inout [Pixel], _ w: Int, _ h: Int, at: (Int32, Int32), origin: (Int32, Int32) = (0, 0), radius: Float,
                                  _ pupil: Float = 50, _ darken: Float = 50) -> UInt32 {
        RedEye.applyInWindow(&px, width: w, height: h, click: at, origin: origin, radius: radius, pupilSize: pupil, darken: darken)
    }

    @Test func nearerSkinDoesNotHideThePupilAndBlueIsUntouched() {
        var src = [Pixel](repeating: Self.skin, count: 800 * 600)
        for (cy, colour) in [(200, Self.red), (450, px8(40, 60, 120))] {
            for y in cy - 40..<cy + 40 {
                for x in 160..<240 {
                    let d = hypotf(Float(x) + 0.5 - 200, Float(y) + 0.5 - Float(cy))
                    if d < 40 { src[y * 800 + x] = d < 18 ? colour : Pixel(1, 1, 1, 1) }
                }
            }
        }
        func run(_ at: (Int32, Int32)) -> [Pixel] {
            var px = src
            _ = Self.click(&px, 800, 600, at: at, radius: RedEye.searchRadius(width: 800, height: 600))
            return px
        }
        let centre = run((200, 200))
        #expect(centre == run((230, 200)))
        #expect(src == run((200, 450)))
        #expect(src.indices.allSatisfy { (src[$0] != centre[$0]) == (src[$0] == Self.red) }, "the red pupil changes and nothing else")
    }

    @Test(arguments: [px8(100, 40, 35), px8(95, 35, 30)])
    func aDimRedPupilIsCorrectedInsteadOfABrighterPatchNearby(_ pupil: SIMD4<Float>) {
        var px = [Pixel](repeating: Self.skin, count: 81 * 81)
        for y in 36..<45 {
            for x in 36..<45 { px[y * 81 + x] = pupil }
            for x in 60..<69 { px[y * 81 + x] = Self.red }
        }
        let before = px
        _ = Self.click(&px, 81, 81, at: (40, 40), radius: 32)
        for (old, new) in zip(before, px) {
            if old == pupil { #expect(new.x < old.x && new.x == new.y && new.y == new.z, "\(old) became \(new)") } else if new != old { Issue.record("\(old) became \(new)") }
        }
    }

    @Test func aSquareCornerIsInReachButPixelsBeyondTheBoxAreNot() {
        var px = [Pixel](repeating: Pixel(1, 1, 1, 1), count: 201 * 201)
        for y in 160..<170 {
            for x in 160..<170 { px[y * 201 + x] = Self.red }
            px[y * 201 + 180] = Self.red
        }
        #expect(Self.click(&px, 201, 201, at: (100, 100), radius: RedEye.searchRadius(width: 800, height: 600)) == 100)
        #expect(px[165 * 201 + 180] == Self.red)
    }

    @Test(arguments: [(800, 600, 149, 4), (1800, 2400, 453, 8)])
    func plainSkinFadesSmoothlyWithDocumentSizeIndependentlyOfTheSettings(_ width: Int, _ height: Int, _ expected: Int, _ tolerance: Int) {
        let radius = RedEye.searchRadius(width: width, height: height)
        let mid = Int(radius) + 1, side = 2 * mid + 1
        func run(_ size: Float, _ darken: Float) -> [Pixel] {
            var px = [Pixel](repeating: Self.skin, count: side * side)
            _ = Self.click(&px, side, side, at: (0, 0), origin: (-Int32(mid), -Int32(mid)), radius: radius, size, darken)
            return px
        }
        let px = run(50, 50)
        for (size, darken) in [(1, 50), (100, 50), (50, 1), (50, 100)] as [(Float, Float)] { #expect(run(size, darken) == px, "\(size)/\(darken)") }
        let row = Array(px[mid * side..<(mid + 1) * side])
        let changed = row.filter { ($0.x * 255).rounded() != 200 }.count
        #expect(abs(changed - expected) <= tolerance, "\(changed)")
        for c in 0..<3 {
            #expect(abs(row[mid][c] * 255 - [170, 159, 152][c]) < 3)
            #expect((1..<side).allSatisfy { abs(row[$0][c] - row[$0 - 1][c]) * 255 <= 6 })
            #expect(px.allSatisfy { abs($0[c] - Self.skin[c]) * 255 <= 40 })
        }
        #expect(row[0] == Self.skin && row[side - 1] == Self.skin)
    }

    @Test func theLargestSearchFitsTheWindow() {
        #expect(RedEye.searchRadius(width: 800, height: 600) == 75 && RedEye.searchRadius(width: 60, height: 600) == 7)
        #expect(2 * (UInt32(RedEye.searchRadius(width: .max, height: .max)) + UInt32(RedEye.haloRadius())) < RedEye.maxWindow)
    }
}

/// A pupil that touches flash-lit, pinkish skin (photocraft #25049).
@Suite struct RedEyeFlashSkinTests {
    /// Skin under a flash: red enough for `isRedEye`, not for `skinTone`. `lidRed` is a redder patch
    /// of it, which still passes the first redness bar.
    fileprivate static let flashSkin = px8(225, 160, 150), lidRed = px8(225, 150, 140), red = px8(210, 40, 40)
    static let w = 400, h = 300

    /// An eye at (200, 150): white r = 40, brown iris r = 30, red pupil r = 16, with skin above row
    /// 142, so the lid covers the top 8 px of the pupil and the pupil touches the skin. With `patch`,
    /// the lid right above the pupil is redder.
    fileprivate static func eye(patch: Bool) -> [Pixel] {
        (0..<w * h).map { i in
            let x = i % w, y = i / w, d = hypotf(Float(x) + 0.5 - 200, Float(y) + 0.5 - 150)
            if y < 142 { return patch && y >= 138 && (194..<206).contains(x) ? lidRed : flashSkin }
            return d < 16 ? red : d < 30 ? px8(110, 75, 50) : d < 40 ? px8(235, 235, 230) : flashSkin
        }
    }

    fileprivate static func click(_ px: inout [Pixel]) -> UInt32 {
        RedEye.applyInWindow(&px, width: w, height: h, click: (200, 150), origin: (0, 0), radius: RedEye.searchRadius(width: 800, height: 600), pupilSize: 50, darken: 50)
    }

    @Test(arguments: [false, true])
    func aPupilUnderAnEyelidOfFlashLitSkinIsCorrectedAndTheSkinIsNot(_ patch: Bool) {
        let before = Self.eye(patch: patch)
        var px = before
        #expect(Self.click(&px) > 0)
        #expect(before.indices.allSatisfy { before[$0] == Self.red ? px[$0].x < before[$0].x && abs(px[$0].x - px[$0].y) < 1e-5 : px[$0] == before[$0] },
                "the pupil turns grey and only the pupil changes")
        // The corrected eye has no red left but the skin: a second click finds nothing.
        let once = px
        #expect(Self.click(&px) == 0 && px == once)
    }

    @Test func peelingTheSkinBetweenTwoRedBlocksCorrectsOnlyTheClickedOne() {
        // S flash skin, R red, B redder skin, N grey; a click at (2, 3). Peeling B leaves two blocks.
        let rows = ["SSSSSSSSSS", "SSSSSSSSSS", "SSRRBBRRSS", "NNRRNNRRNN", "NNNNNNNNNN", "NNNNNNNNNN"]
        let before: [Pixel] = rows.joined().map { $0 == "S" ? Self.flashSkin : $0 == "R" ? Self.red : $0 == "B" ? Self.lidRed : Pixel(0.5, 0.5, 0.5, 1) }
        var px = before
        #expect(RedEye.applyInWindow(&px, width: 10, height: 6, click: (2, 3), origin: (0, 0), radius: 64, pupilSize: 50, darken: 50) > 0)
        for y in 2..<4 {
            #expect(px[y * 10 + 2] != before[y * 10 + 2], "the clicked block changes")
            for x in 4..<8 { #expect(px[y * 10 + x] == before[y * 10 + x], "(\(x),\(y)) stays") }
        }
    }
}
