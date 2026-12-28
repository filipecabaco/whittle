// Reads the words in a PDF or a picture with what macOS has: PDFKit and Vision.
// Of a film or a recording it says how long it is, what's in it and the words in a few frames: AVFoundation.
// Run by lib/whittle/scan.ex: osascript -l JavaScript -e THIS KIND PATH BYTES
// KIND is pdf, image or media, which needs a PATH. With no PATH, BYTES bytes are read from standard input.
// It only reads, and prints one line: WHITTLE: and base64 of JSON, as a terminal may change anything else.
ObjC.import("Foundation");
ObjC.import("Vision");
ObjC.import("Quartz");

const PAGES = 200, SCANNED = 10, CHARS = 200000, FRAMES = 4, WIDE = 1024;

// Each line of text in a picture. Vision's confidence is 1 for a line it's sure of.
function words(handler) {
  const request = $.VNRecognizeTextRequest.alloc.init;
  request.recognitionLevel = 0;
  request.usesLanguageCorrection = true;
  request.automaticallyDetectsLanguage = true;
  if (!handler.performRequestsError($([request]), null)) return null;
  const lines = [], hard = [];
  for (let i = 0; i < request.results.count; i++) {
    const best = request.results.objectAtIndex(i).topCandidates(1);
    if (!best.count) continue;
    const text = best.objectAtIndex(0).string.js;
    lines.push(text);
    if (best.objectAtIndex(0).confidence <= 0.5) hard.push(text);
  }
  return { text: lines.join("\n"), hard: hard, scanned: true };
}

function picture(data) {
  if ($.CIImage.imageWithData(data).isNil()) return { error: "picture" };
  const read = words($.VNImageRequestHandler.alloc.initWithDataOptions(data, $({})));
  return read ? { pages: [read], count: 1 } : { error: "picture" };
}

function pdf(data) {
  const doc = $.PDFDocument.alloc.initWithData(data);
  if (doc.isNil()) return { error: "pdf" };
  if (doc.isLocked) return { error: "locked" };
  const pages = [];
  let scanned = 0, chars = 0;
  for (let i = 0; i < doc.pageCount && i < PAGES && chars < CHARS; i++) {
    const page = doc.pageAtIndex(i);
    const text = (page.string.js || "").trim();
    let read = { text: text, hard: [], scanned: false };
    // A page with next to no text of its own is most likely a scan.
    if (text.replace(/\s/g, "").length < 20) {
      if (scanned == SCANNED) break;
      scanned++;
      const box = page.boundsForBox(0).size;
      const scale = 2200 / Math.max(box.width, box.height, 1);
      const image = page.thumbnailOfSizeForBox($.NSMakeSize(box.width * scale, box.height * scale), 0);
      const seen = words($.VNImageRequestHandler.alloc.initWithDataOptions(image.TIFFRepresentation, $({})));
      if (seen && seen.text.length > text.length) read = seen;
    }
    chars += read.text.length;
    pages.push(read);
  }
  return { pages: pages, count: Number(doc.pageCount) };
}

// Frames are taken evenly through it, never the very first, which is often black.
function media(path) {
  ObjC.import("AVFoundation");
  ObjC.import("CoreMedia");
  ObjC.import("AppKit");
  $.NSBundle.bundleWithPath("/System/Library/Frameworks/AVFoundation.framework").load;
  const asset = $.NSClassFromString("AVURLAsset").assetWithURL($.NSURL.fileURLWithPath(path));
  const seconds = Number(asset.duration.value) / Number(asset.duration.timescale);
  if (!asset.tracks.count || !(seconds > 0)) return { error: "media" };
  let size = null, sound = false;
  for (let i = 0; i < asset.tracks.count; i++) {
    const track = asset.tracks.objectAtIndex(i);
    if (track.mediaType.js == "vide" && !size) size = [track.naturalSize.width, track.naturalSize.height];
    if (track.mediaType.js == "soun") sound = true;
  }
  const pages = [];
  if (size) {
    const maker = (most) => {
      const made = $.NSClassFromString("AVAssetImageGenerator").assetImageGeneratorWithAsset(asset);
      made.appliesPreferredTrackTransform = true;
      if (most) made.maximumSize = $.NSMakeSize(most, most);
      return (at) => made.copyCGImageAtTimeActualTimeError($.CMTimeMakeWithSeconds(at, 600), null, null);
    };
    const whole = maker(), small = maker(WIDE);
    for (let i = 0; i < FRAMES; i++) {
      const at = (seconds * (2 * i + 1)) / (2 * FRAMES);
      const image = whole(at), shown = small(at);
      if (!image || !shown) continue;
      const read = words($.VNImageRequestHandler.alloc.initWithCGImageOptions(image, $({}))) || { text: "", hard: [] };
      pages.push(Object.assign(read, { at: at, picture: jpeg(shown) }));
    }
  }
  return { media: { seconds: seconds, size: size, sound: sound }, pages: pages, count: pages.length };
}

// A frame as a JPEG, as base64, for a model that sees.
function jpeg(image) {
  const bitmap = $.NSBitmapImageRep.alloc.initWithCGImage(image);
  return bitmap.representationUsingTypeProperties(3, $({ NSImageCompressionFactor: 0.6 })).base64EncodedStringWithOptions(0).js;
}

function run(argv) {
  const [kind, path, bytes] = argv;
  if (kind == "media") return said(media(path));
  const data = path
    ? $.NSData.dataWithContentsOfFile(path)
    : $.NSFileHandle.fileHandleWithStandardInput.readDataOfLength(parseInt(bytes, 10));
  return said(data.isNil() || !Number(data.length) ? { error: "file" } : kind == "pdf" ? pdf(data) : picture(data));
}

function said(what) {
  return "WHITTLE:" + $(JSON.stringify(what)).dataUsingEncoding(4).base64EncodedStringWithOptions(0).js;
}
