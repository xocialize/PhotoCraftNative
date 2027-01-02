// make <base.pcraft> <upstream.pcraft>: open a native file in photocraft, add what only photocraft writes, save.
// check <upstream.pcraft> <resaved>:   open both in photocraft (the second a file or a directory bundle) and compare.
// open <file>...:                      what photocraft says to each file.
// resave <file> <out>:                 photocraft opens the file and saves it.
// render <file>...:                    photocraft's picture of each, as <file>.f32.
// hold <dir> <ms>, savedir <file> <dir> <wait ms>: the save lock, from photocraft's side.
use photocraft_algo::{Distribution, FilterParams, Halo};
use photocraft_color::PixelFormat;
use photocraft_compose::Buffer;
use photocraft_compose::filter_layer::{FilterLayerRenderer, set_renderer};
use photocraft_doc::{Document, Layer, LayerContent, Path, Subpath};
use photocraft_format::*;
use photocraft_raster::Surface;
use serde_json::{Value, json};
use std::sync::Arc;

fn find<'a>(layers: &'a mut [Layer], name: &str) -> Option<&'a mut Layer> {
    for l in layers.iter_mut() {
        if l.name == name {
            return Some(l);
        }
        if let LayerContent::Group(g) = &mut l.content
            && let Some(hit) = find(&mut g.children, name)
        {
            return Some(hit);
        }
    }
    None
}

fn find_json<'a>(layers: &'a mut Value, name: &str) -> Option<&'a mut Value> {
    for l in layers.as_array_mut()? {
        if l["name"] == name {
            return Some(l);
        }
        if l["content"]["kind"] == "group"
            && let Some(hit) = find_json(&mut l["content"]["children"], name)
        {
            return Some(hit);
        }
    }
    None
}

fn patched(bytes: &[u8]) -> Vec<u8> {
    rewritten(bytes, add_fields)
}

fn rewritten(bytes: &[u8], edit: fn(&mut Value)) -> Vec<u8> {
    let bundle = zip::ZipReader::new(bytes).unwrap();
    let mut out = zip::ZipWriter::new();
    for entry in &bundle.entries {
        let mut data = bundle.read(entry, usize::MAX).unwrap();
        if entry.name == "manifest.json" {
            let mut m: Value = serde_json::from_slice(&data).unwrap();
            edit(&mut m);
            data = serde_json::to_vec(&m).unwrap();
        }
        out.add(&entry.name, &data).unwrap();
    }
    out.finish().unwrap()
}

fn add_fields(m: &mut Value) {
    let d = &mut m["document"];
    d["ruler_origin"] = json!([12.5, -3.0]);
    d["patterns"][0]["source_mode"] = d["mode"].clone();
    let layers = &mut d["layers"];
    let tri = find_json(layers, "Tri").unwrap();
    tri["content"]["triangle_live"] = json!({"kind": "triangle", "rect": [400.0, 300.0, 200.0, 100.0], "corner_radius": 20.0});
    let arrow = find_json(layers, "Arrow").unwrap();
    arrow["content"]["live"] = Value::Null;
    arrow["content"]["arrow_live"] = json!({"kind": "arrowLine", "from": [10.0, 10.0], "to": [200.0, 10.0], "weight": 4.0,
        "start": false, "end": true, "width": 31.0, "length": 31.0, "concavity": 25.0});
    find_json(layers, "Poly").unwrap()["content"]["live"]["corner_radius"] = json!(6.0);
    let shape = find_json(layers, "Shape").unwrap();
    shape["content"]["density"] = json!(0.6);
    shape["content"]["feather"] = json!(2.5);
    shape["content"]["use_aligned_rendering"] = json!(true);
    let styled = find_json(layers, "Styled").unwrap();
    for item in styled["effects"]["items"].as_array_mut().unwrap() {
        if let Some(s) = item.get_mut("Stroke") {
            s["overprint"] = json!(true);
        }
        if let Some(b) = item.get_mut("BevelEmboss") {
            b["gloss_anti_alias"] = json!(true);
        }
    }
    let paint = find_json(layers, "Paint").unwrap();
    paint["xmp"] = json!("<x:layer/>");
    for item in paint["effects"]["items"].as_array_mut().unwrap() {
        if let Some(g) = item.get_mut("GradientOverlay") {
            let stops = g["gradient"]["stops"].clone();
            g["interpolation"] = json!({"method": "perceptual", "smoothness": 0.75, "stops": stops});
        }
    }
    find_json(layers, "Mixer").unwrap()["content"]["adjustment"]["ChannelMixer"]["cmyk"] =
        json!([[1.0, 0.0, 0.0, 0.0, 0.0], [0.0, 0.5, 0.25, 0.0, 0.1], [0.0, 0.0, 1.0, 0.0, 0.0], [0.0, 0.0, 0.0, 1.0, -0.2]]);
    find_json(layers, "Lookup").unwrap()["content"]["adjustment"]["ColorLookup"]["source"] = json!({"format": "cube", "bytes": [76, 85, 84, 95, 51, 68, 10]});
    find_json(layers, "Map").unwrap()["content"]["adjustment"]["GradientMap"]["source"] =
        json!({"stops": [[0.0, [0.0, 0.0, 0.0]], [1.0, [1.0, 1.0, 1.0]]], "midpoints": [0.3], "smoothness": 1.0, "method": "classic"});
    let style = &mut find_json(layers, "Type").unwrap()["content"]["runs"][0]["style"];
    style["baseline"] = json!("Superscript");
    style["rotate_roman"] = json!(true);
}

/// What photocraft gained between 610c86b96 and d91b3ffe44 (AB-R-1415), by manifest edit: the content kinds and enum values
/// that used to stop a file opening, and every member added since.
fn add_newer(m: &mut Value) {
    let d = &mut m["document"];
    d["content_credentials"] = json!(true);
    d["mask_overlay"] = json!({"color": d["channels"][0]["color"].clone(), "opacity": 0.25});
    let layers = &mut d["layers"];
    let mut next = 900_001u64;
    let mut add = |name: &str, content: Value| {
        let mut l = find_json(layers, "Mixer").unwrap().clone();
        (l["id"], l["name"], l["content"]) = (json!(next), json!(name), content);
        next += 1;
        layers.as_array_mut().unwrap().push(l);
    };
    let filter = |command: &str, params: Value| json!({"kind": "filter", "filter": {"command": command, "params": params}});
    add("F Gauss", filter("filter.blur.gaussianBlur", json!({"radius": 2.5})));
    add("F Gauss wide", filter("filter.blur.gaussianBlur", json!({"radius": 400, "future": [1, 2]})));
    add("F Motion", filter("filter.blur.motionBlur", json!({"angle": 135, "distance": 12})));
    add("F Noise", filter("filter.noise.addNoise", json!({"amount": 20, "distribution": "gaussian", "monochromatic": true, "seed": 7})));
    add("F Noise flat", filter("filter.noise.addNoise", json!({})));
    add("F Median", filter("filter.noise.median", json!({"radius": 3})));
    add("F Edges", filter("filter.stylize.findEdges", Value::Null));
    let adjust = |kind: &str, v: Value| json!({"kind": "adjustment", "adjustment": {kind: v}});
    add("A Light", adjust("Light", json!({"exposure": 0.5, "contrast": 12.0, "highlights": -20.0, "shadows": 15.0, "whites": 3.0, "blacks": -4.0})));
    add("A Clarity", adjust("ClarityDehaze", json!({"clarity": 30.0, "dehaze": -10.0})));
    add("A Grain", adjust("Grain", json!({"amount": 40.0, "size": 30.0, "roughness": 60.0, "seed": -5})));
    add("A Grain plain", adjust("Grain", json!({"amount": 10.0, "size": 25.0, "roughness": 50.0})));
    add("A Vibrance", adjust("Vibrance", json!({"vibrance": 10.0, "saturation": 5.0, "temperature": 20.0, "tint": -8.0, "use_legacy": false})));
    add("A Hue", adjust("HueSaturation", json!({"hue": 10.0, "saturation": 20.0, "lightness": 5.0, "colorize": false, "inactive": [40.0, 30.0, 1.0]})));
    add("A RAW", adjust("RawDevelop", json!({"settings": {}})));
    let layers = &mut d["layers"];
    let dark = json!({"mode": "Rgb", "c": [0.0, 0.0, 0.0, 0.0], "alpha": 1.0});
    let light = json!({"mode": "Rgb", "c": [1.0, 1.0, 1.0, 0.0], "alpha": 1.0});
    let styled = find_json(layers, "Styled").unwrap();
    for item in styled["effects"]["items"].as_array_mut().unwrap() {
        if let Some(s) = item.get_mut("Stroke") {
            s["paint"] = json!({"Gradient": {"stops": [[0.0, dark], [1.0, light]], "opacity_stops": [], "style": "ShapeBurst", "angle": 90.0,
                "scale": 1.0, "reverse": true, "align": true, "offset": [0.0, 0.0]}});
            s["fill"] = json!({"dither": true, "interpolation": {"method": "linear", "smoothness": 0.5, "stops": [[0.0, dark], [1.0, light]]},
                "link": false, "phase": [3.0, -2.0]});
        }
    }
    find_json(layers, "Poly").unwrap()["content"]["live"]["fills_box"] = json!(true);
    find_json(layers, "Paint").unwrap()["psd_rect"] = json!({"x0": 1, "y0": 2, "x1": 30, "y1": 40});
    if let Some(g) = find_json(layers, "Gradient").unwrap()["content"]["fill"].get_mut("Gradient") {
        g["interpolation"] = json!({"method": "perceptual", "smoothness": 0.5, "stops": g["stops"].clone()});
    }
    let text = &mut find_json(layers, "Type").unwrap()["content"];
    text["runs"][0]["style"]["digits"] = json!("Western");
    let paragraph = &mut text["paragraphs"][0]["style"];
    paragraph["word_spacing"] = json!({"minimum": 0.7, "desired": 1.1, "maximum": 1.4});
    paragraph["letter_spacing"] = json!({"minimum": 0.0, "desired": 0.05, "maximum": 0.1});
    paragraph["glyph_scaling"] = json!({"minimum": 0.97, "desired": 1.0, "maximum": 1.03});
    paragraph["hyphenate_limit"] = json!(4);
    paragraph["list"] = json!({"tier": 1, "start": 3});
    text["fractional_widths"] = json!(false);
    text["dynamic"] = json!({"layout": "Arch", "word_spacing": 1.5, "line_spacing": 0.5, "position": "Centered", "reverse": true});
    let smart = &mut find_json(layers, "Smart").unwrap()["content"];
    smart["interpolation"] = json!("bilinear");
    smart["svgz_as_vector"] = json!(true);
    smart["drawn_interpolation"] = json!("bilinear");
    // A size hint belongs to a linked source.
    find_json(layers, "Linked").unwrap()["content"]["source_size"] = json!({"width": 64, "height": 48});
    d["paths"][0]["symmetry"] = json!({"preset": "vertical", "active": true});
    d["slices"] = json!({"groupName": "page", "list": [{"id": 7, "name": "hero", "rect": {"x0": 2, "y0": 3, "x1": 40, "y1": 50}, "matte": true}]});
    d["patterns"][0]["source_table"] = json!({"colors": [[1, 2, 3], [4, 5, 6]], "transparent": 1});
    d["metadata"]["linked_stamps"] = json!([{"path": "/tmp/linked.psd", "size": 4096, "modified_secs": 1_700_000_000u64, "modified_nanos": 5}]);
}

fn make(base: &str, upstream: &str) {
    let bytes = std::fs::read(base).unwrap();
    load_from_bytes(&bytes).expect("photocraft opens the native file");
    let mut doc = load_from_bytes(&patched(&bytes)).expect("photocraft opens the extended file");
    // What a manifest edit cannot add: fields whose data are blobs or tiles.
    doc.metadata.import_conversion = Some(Arc::new(photocraft_doc::import_conversion::ImportConversion::Opaque {
        schema_version: photocraft_doc::import_conversion::CONVERSION_SCHEMA_VERSION + 7,
        record: Arc::new(b"{\"future\":true}".to_vec()),
        attachments: vec![Arc::new(vec![1, 2, 3, 4, 5]), Arc::new(b"second".to_vec())],
    }));
    let stroke = match &find(&mut doc.layers, "Shape").unwrap().content {
        LayerContent::Shape(s) => s.stroke.clone(),
        _ => panic!("a shape"),
    };
    // The native base document's plain shapes have no rendered pixels; photocraft's always do, and a host needs them to
    // know where a shape is. They borrow the one cache the base document has.
    let cache = match &find(&mut doc.layers, "Shape").unwrap().content {
        LayerContent::Shape(s) => s.cache.clone(),
        _ => None,
    };
    for name in ["Poly", "Tri", "Arrow"] {
        if let LayerContent::Shape(s) = &mut find(&mut doc.layers, name).unwrap().content {
            s.cache = cache.clone();
        }
    }
    let group = find(&mut doc.layers, "Group").unwrap();
    group.frame = Some(Box::new(photocraft_doc::Frame {
        path: Path::new(vec![Subpath::polygon(&[(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)])]),
        transform: photocraft_geom::Affine { m: [100.0, 0.0, 0.0, 80.0, 10.0, 20.0] },
        stroke: stroke.clone(),
    }));
    if let LayerContent::Group(g) = &mut group.content {
        g.frame_stroke = stroke;
    }
    if let LayerContent::Smart(s) = &mut find(&mut doc.layers, "Smart").unwrap().content {
        s.vector_preview = Some(photocraft_doc::VectorPreview { source_hash: [7; 32], svg: Arc::new(b"<svg xmlns='http://www.w3.org/2000/svg'/>".to_vec()) });
    }
    let paint = find(&mut doc.layers, "Paint").unwrap();
    let (id, pixels) = (paint.id, paint.surface().unwrap().clone());
    doc.color_indices = photocraft_doc::ColorIndices::new(id, &pixels, photocraft_geom::Rect { x0: 0, y0: 0, x1: 4, y1: 2 }, &[0, 1, 1, 0, 1, 0, 0, 1]);
    assert!(doc.color_indices.is_some());
    let mut doc = load_from_bytes(&rewritten(&save_to_bytes(&doc, &SaveOptions::default()).unwrap(), add_newer)).expect("photocraft opens its newer members");
    let paint = find(&mut doc.layers, "Paint").unwrap();
    let mut other = paint.surface().unwrap().clone();
    other.fill_rect(photocraft_geom::Rect { x0: 0, y0: 0, x1: 3, y1: 3 }, &[0.5, 0.25, 0.75, 1.0]);
    paint.generative = Some(photocraft_doc::Generative::new("a second sky", vec![paint.surface().unwrap().clone(), other]).into());
    if let LayerContent::Smart(sm) = &mut find(&mut doc.layers, "Smart").unwrap().content {
        sm.warp = photocraft_geom::warp::Warp::cylinder(&[10.0, 80.0, 90.0, 20.0, 0.3, 0.3, 0.25], [0.0, 0.0, 100.0, 100.0]);
        assert!(sm.warp.is_some());
    }
    doc.channels[0].indicates = photocraft_doc::ColorIndicates::SelectedAreas;
    let saved = save_to_bytes(&doc, &SaveOptions::default()).unwrap();
    assert_eq!(load_from_bytes(&saved).unwrap(), doc, "photocraft's own round trip");
    let m = serde_json::to_value(read_manifest(&saved).unwrap()).unwrap();
    for key in ["color_indices", "ruler_origin"] {
        assert!(!m["document"][key].is_null(), "{key} was saved");
    }
    assert!(!m["document"]["metadata"]["import_conversion"].is_null());
    std::fs::write(upstream, &saved).unwrap();
    std::fs::write(format!("{upstream}.manifest.json"), serde_json::to_vec_pretty(&m).unwrap()).unwrap();
    println!("made {upstream}: {} bytes", saved.len());
}

fn diff(path: &str, a: &Value, b: &Value, out: &mut Vec<String>) {
    match (a, b) {
        (Value::Object(x), Value::Object(y)) => {
            let mut keys: Vec<&String> = x.keys().chain(y.keys()).collect();
            keys.sort();
            keys.dedup();
            for k in keys {
                diff(&format!("{path}.{k}"), x.get(k).unwrap_or(&Value::Null), y.get(k).unwrap_or(&Value::Null), out);
            }
        }
        (Value::Array(x), Value::Array(y)) if x.len() == y.len() => {
            for (i, (p, q)) in x.iter().zip(y).enumerate() {
                diff(&format!("{path}[{i}]"), p, q, out);
            }
        }
        _ if a == b => {}
        _ => {
            let show = |v: &Value| {
                let s = v.to_string();
                if s.len() > 90 { format!("{}…", &s[..90]) } else { s }
            };
            out.push(format!("{path}: {} -> {}", show(a), show(b)));
        }
    }
}

fn open(path: &str) -> Document {
    if std::path::Path::new(path).is_dir() { load_path(std::path::Path::new(path)).expect("photocraft opens the bundle") } else { load_from_bytes(&std::fs::read(path).unwrap()).expect("photocraft opens the file") }
}

fn check(upstream: &str, resaved: &str) {
    let (a, b) = (open(upstream), open(resaved));
    // Saved again by photocraft, so both manifests are in its own schema and tiles are named by content.
    let m = |d: &Document| serde_json::to_value(read_manifest(&save_to_bytes(d, &SaveOptions::default()).unwrap()).unwrap()).unwrap();
    let mut out = Vec::new();
    diff("", &m(&a), &m(&b), &mut out);
    for line in &out {
        println!("DIFF {line}");
    }
    println!("{resaved}: documents equal = {}, manifest differences = {}", a == b, out.len());
    if std::path::Path::new(resaved).is_dir() {
        for name in ["composite/full.png", "save.lock"] {
            println!("  {name} present = {}", std::path::Path::new(resaved).join(name).exists());
        }
    }
}

/// photocraft-engine's filter layer renderer (crates/engine-core/src/filter_layer.rs, filters.rs) for the three filters
/// PhotoCraftNative writes: its engine crate would bring in the whole application.
struct Filters;

fn filter_params(f: &photocraft_doc::FilterLayer) -> FilterParams {
    let n = |k: &str, d: f32| f.params.get(k).and_then(Value::as_f64).map_or(d, |v| v as f32);
    match f.command.as_str() {
        "filter.blur.gaussianBlur" => FilterParams::GaussianBlur { radius: n("radius", 1.0).clamp(0.1, 1000.0) },
        "filter.blur.motionBlur" => FilterParams::MotionBlur { angle: n("angle", 0.0).clamp(-360.0, 360.0), distance: n("distance", 10.0).clamp(1.0, 2000.0) },
        "filter.sharpen.unsharpMask" => FilterParams::UnsharpMask {
            amount: n("amount", 50.0).clamp(1.0, 500.0),
            radius: n("radius", 1.0).clamp(0.1, 1000.0),
            threshold: n("threshold", 0.0).clamp(0.0, 255.0),
        },
        "filter.other.highPass" => FilterParams::HighPass { radius: n("radius", 10.0).clamp(0.1, 1000.0) },
        "filter.blur.surfaceBlur" => FilterParams::SurfaceBlur { radius: n("radius", 5.0).clamp(1.0, 100.0), threshold: n("threshold", 15.0).clamp(2.0, 255.0) },
        "filter.noise.addNoise" => FilterParams::AddNoise {
            amount: n("amount", 12.5).clamp(0.1, 400.0),
            distribution: if f.params["distribution"] == "gaussian" { Distribution::Gaussian } else { Distribution::Uniform },
            monochromatic: f.params["monochromatic"] == true,
            seed: f.params["seed"].as_u64().unwrap_or(0) as u32,
        },
        other => panic!("{other} isn't drawn here"),
    }
}

impl FilterLayerRenderer for Filters {
    fn reach(&self, filter: &photocraft_doc::FilterLayer, canvas: photocraft_geom::Rect) -> Option<i32> {
        match filter_params(filter).halo_for(canvas) {
            Halo::Radius(r) => Some(r),
            Halo::Bounds => None,
        }
    }

    fn apply(&self, filter: &photocraft_doc::FilterLayer, input: &Buffer, canvas: photocraft_geom::Rect) -> Option<Buffer> {
        let mut surface = Surface::new(PixelFormat::RGBA32F);
        surface.write_region(input.rect, input.px.as_flattened());
        let out = photocraft_algo::apply_in(&surface, &filter_params(filter), input.rect, canvas, None, canvas);
        let mut result = Buffer::transparent(input.rect);
        out.read_rgba_into(input.rect, &mut result.px);
        Some(result)
    }
}

/// Each file composited by photocraft, as raw 32-bit RGBA beside it (`<file>.f32`).
fn render(files: &[String]) {
    set_renderer(&Filters);
    for path in files {
        let b = photocraft_compose::flatten(&open(path));
        let bytes: Vec<u8> = b.px.as_flattened().iter().flat_map(|v| v.to_le_bytes()).collect();
        std::fs::write(format!("{path}.f32"), bytes).unwrap();
        println!("{path}: {}x{}", b.rect.width(), b.rect.height());
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args[1].as_str() {
        "make" => make(&args[2], &args[3]),
        "check" => check(&args[2], &args[3]),
        // open <file>...: what photocraft says to each.
        "open" => {
            for path in &args[2..] {
                match load_from_bytes(&std::fs::read(path).unwrap()) {
                    Ok(doc) => println!("{path}: opens, {} layers", doc.layers.len()),
                    Err(e) => println!("{path}: {e}"),
                }
            }
        }
        // resave <file> <out>: photocraft opens the file and saves it, so what photocraft has no field for is gone.
        "resave" => {
            let doc = open(&args[2]);
            for l in doc.layers.iter().filter(|l| matches!(l.content, LayerContent::Filter(_) | LayerContent::Adjustment(_))) {
                println!("{}: {:?}", l.name, l.content);
            }
            std::fs::write(&args[3], save_to_bytes(&doc, &SaveOptions::default()).unwrap()).unwrap();
        }
        // render <file>...: photocraft's own picture of each.
        "render" => render(&args[2..]),
        // hold <dir> <ms>: take the bundle's save lock as a photocraft save does (the same call) and keep it that long.
        "hold" => {
            let dir = std::path::Path::new(&args[2]);
            std::fs::create_dir_all(dir).unwrap();
            let file = std::fs::OpenOptions::new().read(true).write(true).create(true).truncate(false).open(dir.join("save.lock")).unwrap();
            match file.try_lock() {
                Ok(()) => println!("held"),
                Err(e) => println!("not held: {e:?}"),
            }
            std::thread::sleep(std::time::Duration::from_millis(args[3].parse().unwrap()));
        }
        // savedir <file> <dir> <wait ms>: photocraft's own directory save of <file>'s document, waiting that long.
        "savedir" => {
            let doc = open(&args[2]);
            let mut writer = PcraftWriter::new();
            writer.set_lock_wait(std::time::Duration::from_millis(args[4].parse().unwrap()));
            match writer.save_dir(&doc, std::path::Path::new(&args[3]), &SaveOptions::default()) {
                Ok(_) => println!("photocraft saved"),
                Err(e) => println!("photocraft refused: {e}"),
            }
        }
        _ => panic!("make | check | open | resave | render | hold | savedir"),
    }
}
