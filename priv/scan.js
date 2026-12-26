// Reads the words in a PDF or a picture with what macOS has: PDFKit and Vision.
// Run by lib/whittle/scan.ex: osascript -l JavaScript -e THIS KIND PATH BYTES
// KIND is pdf or image. With no PATH, BYTES bytes are read from standard input.
// It only reads, and prints one line: WHITTLE: and base64 of JSON, as a terminal may change anything else.
ObjC.import("Foundation");
ObjC.import("Vision");
ObjC.import("Quartz");

const PAGES = 200, SCANNED = 10, CHARS = 100000;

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

function run(argv) {
  const [kind, path, bytes] = argv;
  const data = path
    ? $.NSData.dataWithContentsOfFile(path)
    : $.NSFileHandle.fileHandleWithStandardInput.readDataOfLength(parseInt(bytes, 10));
  const said = data.isNil() || !Number(data.length) ? { error: "file" } : kind == "pdf" ? pdf(data) : picture(data);
  return "WHITTLE:" + $(JSON.stringify(said)).dataUsingEncoding(4).base64EncodedStringWithOptions(0).js;
}
