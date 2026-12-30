// The params PhotoCraftNative extends past photocraft's catalogue (which keeps photocraft's own notation): the
// catalogue tests compare a command's params with this entry when it has one. MIT OR Apache-2.0, © ArtCraft Team
// and the PhotoCraft contributors.

@testable import PCEngine

enum PhotocraftExtensions {
    /// Command id → its params as PCEngine registers them.
    static let params: [String: String] = [
        // AB-T-0292: Image Size's enlarger slot.
        "image.imageSize": #"{"width":px,"height":px,"resolution":ppi,"resample":"automatic|preserveDetails|bicubicSmoother|bicubicSharper|bicubicAutomatic|bicubic|nearest|bilinear|lanczos|none"="bicubic","enlarger":bool=false} → {width,height,enlarger?} (the document's size after the command; "none" changes the resolution only. enlarger: to a size larger on both axes, each pixel layer runs the host's ×2 enlarger (PCIntelligence's enlarge slot) until both axes reach the target, then resample fits it; enlarger reports {used,engine,passes,intermediate,fit,fitsUp,layers,chain}, or {used:false,reason} when it falls back to resample alone)"#,
        // AB-T-0300: Scale Effects on any layer.
        "layer.layerStyle.scaleEffects": ##"{"layer":id?,"scale":1..1000=100} (every effect of the layer, shown or hidden)"##,
        // AB-T-0279: the Magic Wand's Sample Size.
        "select.magicWand": #"{"x":px,"y":px,"tolerance":0..255=32,"sampleSize":1|3|5|11|31|51|101=1 (Point Sample, or the N by N Average),"contiguous":bool=true,"antiAlias":bool=true,"sampleAllLayers":bool=false,"mode":"replace|add|subtract|intersect"="replace"} (samples the visible alpha, Quick Mask, or layer mask when that is the picture)"#,
        // AB-T-0279: a Polygonal Lasso step.
        "select.lasso": #"{"points":[[x,y],…],"mode":"replace|add|subtract|intersect"="replace","antiAlias":bool=true,"feather":px=0,"polygonal":bool=false (the step is "Polygonal Lasso")}"#,
        // AB-T-0285: Release takes the clipped run above out too.
        "layer.releaseClippingMask": #"{"layer":id?} (no layer: every selected layer; each takes the layers clipped above it out too)"#,
        // AB-R-1213: whole-layer transforms while a selection is active.
        "edit.transform": ##"{"layer":id?,"rect":[x0,y0,x1,y1]? (source frame; default = layer content ∩ selection),"quad":[[x,y]×4]? (where the frame's corners go, clockwise from top-left),"matrix":[a,b,c,d,e,f]? (affine alternative),"interpolation":"bicubic|bilinear|nearest"="bicubic","target":"pixels"|"mask"|"quickMask"|{"channel":i}=Channels panel target (an unlinked mask, an alpha channel or the Quick Mask transforms alone; a linked mask moves with its layer),"selection":"use|ignore"="use" (ignore: the whole layer transforms and the selection stays where it is)}"##,
        // photocraft's `stepName`, taken after the catalogue's revision (AB-T-0686 item 5).
        "select.transformSelection": #"{"rect":[x0,y0,x1,y1]? (frame; default = selection bounds),"quad"|"corners":[[x,y]×4]? (where the frame's corners go: distort/perspective),"matrix":[a,b,c,d,e,f]?,"scaleX":%=100,"scaleY":%=100,"rotate":deg=0,"skewX":deg=0,"skewY":deg=0,"dx":px=0,"dy":px=0,"stepName":"Move Selection"? (History step name for a plain move; the UI sends it for a drag of the outline; default "Transform Selection"; any other value is refused),"reference":"center|topLeft|top|topRight|left|right|bottomLeft|bottom|bottomRight"|[x,y]="center","style"|"mesh"|"grid"|"warp":… (warp, as edit.transform.warp),"interpolation":"bilinear|bicubic|nearest"="bilinear"}"#,
        // AB-R-1213: a host's Preserve Transparency.
        "filter.blur.gaussianBlur": ##"{"radius":0.1..1000=1,"preserveTransparency":bool=false (a pixel layer keeps its alpha, as a transparency-locked one does)}"##,
        // photocraft #31169, taken after the catalogue's revision.
        "edit.cut": ##"{"target":"quickMask"|{"channel":i}?=Channels panel target} (a targeted colour channel, alpha channel or Quick Mask cuts that channel only; the Quick Mask needs a selection)"##,
        // photocraft #17641, taken after the catalogue's revision: a saved channel stores the gray it shows.
        "channel.new": ##"{"name":str?,"fill":"black|white|selection"?,"color":"#rrggbb"="#ff0000","opacity":0..100=50,"indicates":"masked|selected"="masked"} (a channel stores the gray it shows: no fill is nothing selected, black under masked and white under selected; selection stores the selection the same way)"##,
        "channel.options": ##"{"channel":index|name|"quickMask","name":str?,"indicates":"masked|selected|spot"?,"color":"#rrggbb"?,"opacity":0..100?,"solidity":0..100?} (switching an alpha channel between masked and selected inverts its gray, so it keeps the selection it loads)"##,
        // photocraft #14999, taken after the catalogue's revision: Shape Burst. And its `overprint`.
        "layer.layerStyle.stroke": ##"{"size":px=3,"position":"outside|inside|center","color":"#rrggbb","from":"#rrggbb","to":"#rrggbb","style":"linear|radial|angle|reflected|diamond|shapeburst","angle":deg,"opacity":0..100,"blend":str,"overprint":bool=false (blend with the layer and the strokes underneath; otherwise the stroke replaces them; one stroke with it counts for all),"add":bool}"##,
        // photocraft #4112, taken after the catalogue's revision: Cylinder.
        "edit.transform.warp": ##"{"layer":id?,"rect":[x0,y0,x1,y1]? (warp box; default = layer content ∩ selection),"style":"custom|none|arc|arcLower|arcUpper|arch|bulge|shellLower|shellUpper|flag|wave|fish|rise|fisheye|inflate|squeeze|twist|cylinder","bend":%=50,"hDistort":%,"vDistort":%,"vertical":bool,"mesh":{"us":[0,…,1],"vs":[0,…,1],"points":[[x,y]…]} ((3c+1)×(3r+1) control points, row-major, document px),"values":[left,bottom,right,top,topDepth,bottomDepth,wrap]? (cylinder: silhouettes and edges in document px, the ellipses' depths in half-axis units, wrap 0..1; horizontal only),"grid":[cols,rows]?,"warp":{full warp object}?,"interpolation":"bicubic|bilinear|nearest"} — on a type layer a style (or none) sets its Warp Text and the type stays editable"##,
        "layer.smartObjects.warp": ##"{"layer":id?,"rect":[x0,y0,x1,y1]? (warp box; default = layer content ∩ selection),"style":"custom|none|arc|arcLower|arcUpper|arch|bulge|shellLower|shellUpper|flag|wave|fish|rise|fisheye|inflate|squeeze|twist|cylinder","bend":%=50,"hDistort":%,"vDistort":%,"vertical":bool,"mesh":{"us":[0,…,1],"vs":[0,…,1],"points":[[x,y]…]} ((3c+1)×(3r+1) control points, row-major, document px),"values":[left,bottom,right,top,topDepth,bottomDepth,wrap]? (cylinder: silhouettes and edges in document px, the ellipses' depths in half-axis units, wrap 0..1; horizontal only),"grid":[cols,rows]?,"warp":{full warp object}?,"interpolation":"bicubic|bilinear|nearest"} — on a type layer a style (or none) sets its Warp Text and the type stays editable"##,
        // photocraft #7437 (502d055c6), taken after the catalogue's revision.
        "file.saveACopy": ##"{"path":str (format from the extension),"quality":0..12? (JPEG),"layers":bool=true,"overwrite":bool=false (replace the document's own file),"tiffLayers":bool=false (TIFF: keep the layers; flat by default),"tgaBits":24|32? (TGA: 32 writes the alpha channel, or else the transparency, as the alpha; unset, 32 with an alpha channel or transparency, else 24)}"##,
        // photocraft #14075, taken after the catalogue's revision: Package doesn't write into an existing folder.
        "file.package": ##"{"dir":folder,"format":"pcraft|psd|psb"="pcraft","overwrite":bool=false (replace the package this document already has there)} → {folder, document, links, missing} (copies the document and its linked files into <dir>/<name>/, relinked to Links/)"##,
        // photocraft #17250: closing an Edit Contents document no longer saves it.
        "layer.smartObjects.editContents": #"{"layer":id?} → opens the contents as a new document; saving it (layer.smartObjects.saveContents, or file.save with no path) updates the smart object; closing it without saving discards the unsaved edits"#,
        // photocraft #26917: Convert to Linked changes the target layer only.
        "layer.smartObjects.convertToLinked": #"{"layer":id?,"path":str} (writes the contents there and links this layer only: other copies of the smart object stay embedded)"#,
    ]

    /// The params a command registered from `c` should have.
    static func expected(_ c: PhotocraftCommand) -> String { params[c.id] ?? c.params }
}
