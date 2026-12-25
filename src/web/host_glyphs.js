// Browser-font fallback for characters nanoui's registered fonts do not have.
let glyphCanvas, glyphContext;
const decoder = new TextDecoder();
const font = px => `${px}px system-ui, -apple-system, "Segoe UI", "Noto Sans", "Noto Sans CJK SC", "PingFang SC", "Hiragino Sans", "Microsoft YaHei", sans-serif`;

function context() {
  if (glyphContext === undefined) {
    glyphContext = null;
    try {
      if (typeof OffscreenCanvas === "function") {
        glyphCanvas = new OffscreenCanvas(64, 64);
        glyphContext = glyphCanvas.getContext("2d", { willReadFrequently: true }) ?? null;
      }
    } catch { glyphContext = null; }
  }
  return glyphContext;
}

export function glyphImports(runtime, stats) {
  const text = (ptr, len) => decoder.decode(new Uint8Array(runtime().exports.memory.buffer, ptr, len));
  return {
    glyph_measure(ptr, len, size) {
      const g = context();
      if (!g) return 0;
      g.font = font(size);
      return g.measureText(text(ptr, len)).width;
    },
    glyph_box(ptr, len, px, out) {
      const g = context();
      if (!g) return 0;
      g.font = font(px);
      const m = g.measureText(text(ptr, len));
      const left = Math.ceil(m.actualBoundingBoxLeft ?? 0) + 1;
      const right = Math.ceil(m.actualBoundingBoxRight ?? m.width) + 1;
      const ascent = Math.ceil(m.actualBoundingBoxAscent ?? m.fontBoundingBoxAscent ?? px * 0.9) + 1;
      const descent = Math.ceil(m.actualBoundingBoxDescent ?? m.fontBoundingBoxDescent ?? px * 0.25) + 1;
      new Float32Array(runtime().exports.memory.buffer, out, 4).set([left + right, ascent + descent, ascent, left]);
      return 1;
    },
    glyph_draw(ptr, len, px, out, width, height, ascent, left) {
      const g = context();
      if (!g) return 0;
      stats.fallbackGlyphs = (stats.fallbackGlyphs ?? 0) + 1;
      if (glyphCanvas.width < width) glyphCanvas.width = width;
      if (glyphCanvas.height < height) glyphCanvas.height = height;
      g.clearRect(0, 0, width, height);
      g.font = font(px);
      g.fillStyle = "#fff";
      g.textBaseline = "alphabetic";
      g.fillText(text(ptr, len), left, ascent);
      const pixels = g.getImageData(0, 0, width, height).data;
      new Uint8Array(runtime().exports.memory.buffer, out, width * height * 4).set(pixels);
      return 1;
    },
  };
}
