import { createFilePicker } from "./files.js";
import { bindInput } from "./input.js";
import { createSemantics } from "./semantics.js";
import { createTextInput } from "./text_input.js";
import { createWebGL2, getWebGL2Context } from "./webgl2.js";
import { glyphImports } from "./host_glyphs.js";
import { createThemeHost } from "./host_theme.js";

const clipboardDecoder = new TextDecoder();
const cursors = [
  "default", "pointer", "text", "ew-resize", "ns-resize",
  "grab", "grabbing", "not-allowed", "crosshair", "default",
];

// Canvas lifecycle and event delivery. WebGPU falls back to WebGL2 and then
// Canvas 2D. A context-type change always installs a fresh canvas.
export function createHost(canvasOrOptions, maybeOptions = {}) {
  const isOptionsBag = Boolean(
    canvasOrOptions && typeof canvasOrOptions === "object" &&
    "canvas" in canvasOrOptions && typeof canvasOrOptions.getContext !== "function" &&
    typeof canvasOrOptions.addEventListener !== "function",
  );
  const options = isOptionsBag ? canvasOrOptions : maybeOptions;
  let canvas = isOptionsBag ? options.canvas : canvasOrOptions;
  const decoder = new TextDecoder();
  const theme = createThemeHost(options.themeRoot);
  const files = canvas.ownerDocument ? createFilePicker(canvas.ownerDocument) : null;
  let semantics, zigFile, textInput;
  let runtime, context, lastResize, unbindInput, unbindScheme;
  let cpu = Boolean(options.cpu);
  let frame = null, timer = null, stopped = false, lost = false, paused = true;
  let generation = 0, forceRecovery = false, lastCursor = "default";
  let inputEvents = [], clipboardText = "";
  const rendererListeners = [];
  const unwind = Symbol("nanoui.run");
  const stats = { callbacks: 0 };
  const raf = options.requestAnimationFrame ?? globalThis.requestAnimationFrame.bind(globalThis);
  const caf = options.cancelAnimationFrame ?? globalThis.cancelAnimationFrame.bind(globalThis);
  const getMemory = () => runtime?.exports?.memory ?? runtime?.memory ?? null;
  const onRenderer = (object, name, fn, opts) => {
    object.addEventListener(name, fn, opts);
    rendererListeners.push(() => object.removeEventListener(name, fn, opts));
  };

  function rendererName() {
    return runtime?.gpu?.backend ?? "canvas2d";
  }

  function syncCursor() {
    if (!canvas?.style || !runtime?.exports?.nanoui_web_cursor) return;
    const next = cursors[runtime.exports.nanoui_web_cursor()] ?? "default";
    if (next !== lastCursor) {
      lastCursor = next;
      canvas.style.cursor = next;
    }
  }

  function deliver(event) {
    if (event[0] === "pinch") runtime.exports.nanoui_web_pinch(...event.slice(1));
    else if (event[0] === "key") runtime.exports.nanoui_web_key(...event.slice(1));
    else if (event[0] === "access") runtime.exports.nanoui_web_access(...event.slice(1));
    else if (event[0] === "text") {
      const [, id, bytes, cut] = event;
      if (bytes.length <= 65536) {
        const e = runtime.exports;
        new Uint8Array(e.memory.buffer, e.nanoui_web_text_buffer(), bytes.length).set(bytes);
        e.nanoui_web_text(id, bytes.length, cut);
      }
    } else runtime.exports.nanoui_web_pointer(...event);
  }

  function runFrame(time = performance.now()) {
    if (stopped || lost || paused || !runtime) return 0;
    // Preserve button transitions across frames. A quick down/up in one
    // browser task must still produce a pressed frame for drags.
    while (inputEvents.length) {
      const event = inputEvents.shift();
      deliver(event);
      if (event[0] !== 0 && !(event[0] === "key" && event[1] === 3)) break;
    }
    const submitted = runtime.gpu?.stats?.frames;
    const more = runtime.exports.nanoui_web_frame(time);
    const sample = runtime.gpu?.stats?.samples?.at(-1);
    if (sample && runtime.gpu?.stats?.frames !== submitted) {
      sample.log_index = runtime.exports.nanoui_web_last_record();
    }
    syncCursor();
    textInput?.syncAfterFrame();
    return more;
  }

  function flushFrame() {
    if (stopped || lost || paused || !runtime) return false;
    const more = runFrame();
    if (more || inputEvents.length) request();
    return true;
  }

  function request() {
    if (stopped || lost || paused || frame !== null) return;
    if (timer !== null) { clearTimeout(timer); timer = null; }
    frame = raf(time => {
      frame = null;
      stats.callbacks++;
      const more = runFrame(time);
      if (more || inputEvents.length) request();
    });
  }

  function after(ms) {
    if (stopped || lost || frame !== null || timer !== null) return;
    timer = setTimeout(() => { timer = null; request(); }, Math.max(0, ms));
  }

  function resize(width, height, scale = options.scale ?? globalThis.devicePixelRatio ?? 1) {
    if (stopped || !runtime) return;
    if (width === undefined) {
      const rect = canvas.getBoundingClientRect?.();
      width = Math.round((rect?.width ?? canvas.width / scale) * scale);
      height = Math.round((rect?.height ?? canvas.height / scale) * scale);
    }
    if (![width, height, scale].every(Number.isFinite) || width < 1 || height < 1 || scale <= 0) return;
    lastResize = [width, height, scale];
    const cpuMaxScale = options.cpuMaxScale ?? 2;
    if (cpu && scale > cpuMaxScale) {
      const ratio = cpuMaxScale / scale;
      width = Math.max(1, Math.round(width * ratio));
      height = Math.max(1, Math.round(height * ratio));
      scale = cpuMaxScale;
    }
    if (cpu && width * height > 4096 * 4096) {
      const ratio = Math.sqrt((4096 * 4096) / (width * height));
      width = Math.max(1, Math.floor(width * ratio));
      height = Math.max(1, Math.floor(height * ratio));
      scale *= ratio;
    }
    if (canvas.width !== width) canvas.width = width;
    if (canvas.height !== height) canvas.height = height;
    runtime.exports.nanoui_web_resize(width, height, scale);
  }

  function pointer(kind, x, y, button = 0, mods = 0, clicks = 1) {
    if (stopped || lost) return;
    const event = [kind, x, y, button, mods, clicks];
    if (kind === 0 && inputEvents.at(-1)?.[0] === 0) inputEvents[inputEvents.length - 1] = event;
    else inputEvents.push(event);
    request();
  }

  function pinch(x, y, factor, dx = 0, dy = 0) {
    if (stopped || lost || !Number.isFinite(factor) || factor <= 0) return;
    const last = inputEvents.at(-1);
    if (last?.[0] === "pinch") {
      last[1] = x; last[2] = y; last[3] *= factor; last[4] += dx; last[5] += dy;
    } else inputEvents.push(["pinch", x, y, factor, dx, dy]);
    request();
  }

  function wheel(x, y, dx, dy) {
    if (!stopped && !lost) runtime.exports.nanoui_web_wheel(x, y, dx, dy);
  }

  function key(kind, code, mods, typed = 0) {
    if (stopped) return;
    if (kind === 2) {
      if (lost) inputEvents.length = 0;
    } else if (lost) return;
    inputEvents.push(["key", kind, code, mods, typed]);
    request();
  }

  async function pickFromZig(id, descriptor) {
    if (!files || stopped || zigFile) return;
    const e = runtime.exports;
    const token = e.nanoui_web_file_begin(id) >>> 0;
    if (!token) return;
    const operation = { token, abort: new AbortController() };
    zigFile = operation;
    let status = 2;
    try {
      const file = await files.pickFile({
        accept: descriptor.accept,
        maxBytes: descriptor.max_bytes,
        signal: operation.abort.signal,
      });
      if (zigFile !== operation || stopped) return;
      status = 0;
      if (file) {
        const name = new TextEncoder().encode(file.name);
        if (name.length === 0 || name.length > 4096) status = 2;
        else {
          const ptr = e.nanoui_web_file_reserve(token, name.length, file.bytes.length);
          status = 4;
          if (ptr) {
            const out = new Uint8Array(e.memory.buffer, ptr, name.length + file.bytes.length);
            out.set(name);
            out.set(file.bytes, name.length);
            status = 1;
          }
        }
      }
    } catch (error) {
      if (error instanceof RangeError) status = 3;
      else if (error.name === "InvalidStateError") status = 5;
      else if (error.name === "NotAllowedError") status = 6;
    } finally {
      if (zigFile === operation) {
        zigFile = null;
        if (!stopped) e.nanoui_web_file_finish(token, status);
      }
    }
  }

  function configure() {
    if (rendererName() === "webgl2") {
      runtime.gpu.setCanvas(canvas);
      return;
    }
    context.configure({
      device: runtime.gpu.device,
      format: options.format,
      alphaMode: "opaque",
      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING |
        GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST,
    });
    runtime.gpu.setCanvas(context);
  }

  function cancelFrame() {
    if (frame !== null) { caf(frame); frame = null; }
    if (timer !== null) { clearTimeout(timer); timer = null; }
  }

  function detachListeners() {
    unbindInput?.();
    unbindInput = null;
    unbindScheme?.();
    unbindScheme = null;
    textInput?.destroy();
    textInput = null;
  }

  function clearRendererListeners() {
    for (const off of rendererListeners.splice(0)) off();
  }

  async function freshCanvas() {
    if (canvas.ownerDocument) return canvas.parentNode && canvas.cloneNode(false);
    return options.replaceOffscreenCanvas?.();
  }

  function adoptCanvas(replacement, nextContext) {
    const previous = canvas;
    const restoreFocus = previous.ownerDocument?.activeElement === previous;
    detachListeners();
    clearRendererListeners();
    if (previous.ownerDocument) {
      for (const name of ["style", "tabindex"]) {
        const value = previous.getAttribute(name);
        if (value === null) replacement.removeAttribute(name);
        else replacement.setAttribute(name, value);
      }
      previous.replaceWith(replacement);
    }
    canvas = replacement;
    context = nextContext;
    semantics?.setCanvas(replacement);
    host.listen();
    if (restoreFocus) replacement.focus({ preventScroll: true });
  }

  function retireRenderer() {
    const previous = runtime.gpu;
    if (!previous) return;
    runtime.images?.rendererChanged?.();
    if (typeof previous.retire === "function") previous.retire();
    else previous.dispose?.();
    runtime._replaceGPU(null);
  }

  function useCpu(replacement) {
    const nextContext = replacement.getContext("2d", { alpha: false });
    if (!nextContext) return false;
    runtime.exports.nanoui_web_use_cpu();
    context?.unconfigure?.();
    retireRenderer();
    cpu = true;
    lost = false;
    paused = false;
    adoptCanvas(replacement, nextContext);
    request();
    return true;
  }

  async function useWebGL2(replacement) {
    const gl = getWebGL2Context(replacement);
    // Zig drops what the last renderer held when the generation moves on.
    const nextGeneration = (runtime.gpu?.generation ?? 0) + 1;
    runtime.exports.nanoui_web_use_cpu();
    context?.unconfigure?.();
    retireRenderer();
    const next = createWebGL2({
      gl,
      canvas: replacement,
      generation: nextGeneration,
      memory: getMemory,
      done(token, status) {
        runtime.exports.nanoui_gpu_done(token, status);
        runtime.onReadback?.(status);
      },
    });
    runtime._replaceGPU(next);
    cpu = false;
    adoptCanvas(replacement, gl);
    if (runtime.exports.nanoui_web_device()) throw new Error("Could not create the WebGL2 renderer");
    await next.ready();
    lost = false;
    paused = false;
    watchRenderer();
    request();
  }

  async function recoverFallback(operation, error) {
    if (stopped || operation !== generation) return;
    if (options.allowWebGLFallback && rendererName() !== "webgl2") {
      try {
        const replacement = await freshCanvas();
        if (stopped || operation !== generation) return;
        if (!replacement && !canvas.ownerDocument) {
          options.onError?.(error);
          return;
        }
        if (replacement && replacement !== canvas) {
          await useWebGL2(replacement);
          return;
        }
      } catch (webglError) {
        error = new AggregateError([error, webglError], "WebGPU recovery and WebGL2 fallback failed");
      }
    }
    if (options.cpuFallback) {
      try {
        const replacement = await freshCanvas();
        if (stopped || operation !== generation) return;
        if (replacement && replacement !== canvas && useCpu(replacement)) return;
      } catch (cpuError) {
        error = cpuError;
      }
    }
    options.onError?.(error);
  }

  async function replaceWebGL(device, operation = ++generation) {
    paused = true;
    cancelFrame();
    runtime.exports.nanoui_web_use_cpu();
    runtime.gpu.setDevice(device);
    if (device.canvas && device.canvas !== canvas) {
      adoptCanvas(device.canvas, device);
      paused = true;
      cancelFrame();
    }
    else {
      context = device;
      runtime.gpu.setCanvas(canvas);
    }
    if (runtime.exports.nanoui_web_device()) throw new Error("Could not recreate the WebGL2 renderer");
    await runtime.gpu.ready();
    if (stopped || operation !== generation) return;
    lost = false;
    paused = false;
    request();
  }

  function watchRenderer() {
    clearRendererListeners();
    if (rendererName() === "webgl2") {
      const current = ++generation;
      onRenderer(canvas, "webglcontextlost", event => {
        event.preventDefault();
        if (stopped || current !== generation) return;
        lost = true;
        paused = true;
        runtime.exports.nanoui_web_device_lost();
        runtime.exports.nanoui_web_cancel_input();
        cancelFrame();
        inputEvents = inputEvents.filter(([kind]) => kind === "text" || kind === "access");
        options.onDeviceLost?.({ backend: "webgl2", reason: "webglcontextlost" });
      });
      onRenderer(canvas, "webglcontextrestored", async () => {
        if (stopped || current !== generation) return;
        try { await restoreWebGL(current); }
        catch (error) { await recoverFallback(current, error); }
      });
      return;
    }
    const device = runtime.gpu?.device;
    if (!device?.lost?.then) return;
    const current = ++generation;
    device.lost.then(async info => {
      if (stopped || current !== generation) return;
      lost = true;
      paused = true;
      runtime.exports.nanoui_web_device_lost();
      runtime.exports.nanoui_web_cancel_input();
      cancelFrame();
      inputEvents = inputEvents.filter(([kind]) => kind === "text" || kind === "access");
      const recover = info.reason !== "destroyed" || forceRecovery;
      forceRecovery = false;
      options.onDeviceLost?.(info);
      if (!recover) return;
      let operation = current;
      if (!options.ownsDevice) return;
      try {
        const next = await options.acquireDevice();
        if (stopped || current !== generation) {
          next.destroy();
          return;
        }
        operation = ++generation;
        await replaceDevice(next, operation);
      } catch (error) {
        await recoverFallback(operation, error);
      }
    });
  }

  async function replaceDevice(device, operation = ++generation) {
    if (stopped || cpu || rendererName() !== "webgpu") {
      throw new Error("The canvas is not using WebGPU");
    }
    paused = true;
    cancelFrame();
    const previous = runtime.device;
    runtime.gpu.setDevice(device);
    if (options.ownsDevice && previous !== device) previous?.destroy?.();
    configure();
    if (runtime.exports.nanoui_web_device()) throw new Error("Could not recreate the WebGPU renderer");
    await Promise.race([
      runtime.gpu.ready(),
      device.lost.then(info => { throw new Error(info.message || "Replacement WebGPU device was lost"); }),
    ]);
    if (stopped || operation !== generation) return;
    lost = false;
    paused = false;
    watchRenderer();
    request();
  }

  async function restoreWebGL(operation) {
    await replaceWebGL(runtime.gpu.device, operation);
  }

  async function setDevice(device) {
    if (rendererName() === "webgl2") await replaceWebGL(device);
    else await replaceDevice(device);
  }

  function clipboardWrite(ptr, len) {
    const memory = getMemory();
    clipboardText = memory && len > 0
      ? clipboardDecoder.decode(new Uint8Array(memory.buffer, ptr, len))
      : "";
    textInput?.onClipboardWrite(clipboardText);
  }

  const host = {
    get canvas() { return canvas; },
    get clipboardText() { return clipboardText; },
    get input() { return textInput ?? null; },
    stats,
    unwind,
    requestFrame: request,
    frame: runFrame,
    flushFrame,
    resize,
    pointer,
    wheel,
    pinch,
    key,
    setDevice,
    pickFile: picker => files?.pickFile(picker) ?? Promise.reject(new Error("File picking requires a document")),
    pickFileBlob: picker => files?.pickFileBlob(picker) ?? Promise.reject(new Error("File picking requires a document")),
    imports: {
      cancel_file(token) {
        if (zigFile?.token !== (token >>> 0)) return;
        const operation = zigFile;
        zigFile = null;
        operation.abort.abort();
      },
      cpu_backend: () => Number(cpu),
      semantics_enabled: () => Number(!!semantics),
      publish_semantics(ptr, len) {
        const bytes = new Uint8Array(runtime.exports.memory.buffer, ptr, len);
        semantics?.publish(decoder.decode(bytes));
      },
      present_cpu(ptr, width, height) {
        if (!context || stopped) return;
        const pixels = new Uint8ClampedArray(runtime.exports.memory.buffer, ptr, width * height * 4);
        context.putImageData(new ImageData(pixels, width, height), 0, 0);
      },
      prefers_dark: () => Number(!!globalThis.matchMedia?.("(prefers-color-scheme: dark)").matches),
      page_theme: (dark, r, g, b, alpha) => theme.apply(dark, r, g, b, alpha),
      request_frame: request,
      request_after: after,
      now_ms: () => performance.now(),
      clipboard_write: clipboardWrite,
      run_forever() { throw unwind; },
      ...glyphImports(() => runtime, stats),
    },
    attach(value) {
      runtime = value;
      theme.attach(host);
      if (options.semantics && canvas.ownerDocument) {
        semantics = createSemantics(canvas, event => {
          if (stopped) return;
          inputEvents.push(event);
          request();
        }, pickFromZig);
      }
      if (cpu) {
        context = canvas.getContext("2d", { alpha: false });
        if (!context) throw new Error("Canvas 2D context is unavailable");
        return;
      }
      if (rendererName() === "webgpu") {
        context = canvas.getContext("webgpu");
        if (!context) throw new Error("Canvas WebGPU context is unavailable");
      } else context = runtime.gpu.device;
      configure();
      runtime.gpu.onTiming?.(sample => {
        if (sample.log_index !== undefined && sample.log_index !== 0xffffffff) {
          runtime.exports.nanoui_web_gpu_time(sample.log_index, sample.gpu_ms);
        }
      });
      watchRenderer();
    },
    listen() {
      paused = false;
      resize(...(lastResize ?? [options.width, options.height, options.scale]));
      if (!canvas.getBoundingClientRect) return;
      textInput = createTextInput({
        canvas,
        exports: runtime.exports,
        memory: getMemory,
        ime: options.ime ?? "auto",
        keyboard: options.keyboard,
        focusAt: (x, y) => semantics?.editorAt(x, y),
        requestFrame: request,
        flushFrame,
      });
      unbindInput = bindInput(canvas, { pointer, pinch, wheel, key, resize }, {
        keyboard: options.keyboard,
        keyTargets: semantics ? [semantics.root] : [],
        scale: options.scale,
        focusAt: (x, y) => semantics?.editorAt(x, y),
      });
      if (globalThis.matchMedia) {
        const schemeMedia = matchMedia("(prefers-color-scheme: dark)");
        const onScheme = () => runtime.exports.nanoui_web_theme_changed?.();
        schemeMedia.addEventListener("change", onScheme);
        unbindScheme = () => schemeMedia.removeEventListener("change", onScheme);
      }
    },
    debugLoseDevice() {
      if (rendererName() === "webgpu") {
        forceRecovery = true;
        runtime.gpu.device.destroy();
      } else {
        const extension = runtime?.gpu?.device?.getExtension?.("WEBGL_lose_context");
        if (extension) {
          extension.loseContext();
          setTimeout(() => { if (!stopped) extension.restoreContext(); }, 30);
        }
      }
    },
    destroy() {
      if (stopped) return;
      stopped = true;
      generation++;
      theme.destroy();
      inputEvents.length = 0;
      cancelFrame();
      detachListeners();
      clearRendererListeners();
      files?.destroy();
      zigFile = null;
      semantics?.destroy();
      runtime?.exports?.nanoui_web_destroy?.();
      context?.unconfigure?.();
      runtime?.gpu?.dispose?.();
      if (options.ownsDevice) runtime?.device?.destroy?.();
      if (canvas?.style) canvas.style.cursor = "";
    },
  };
  return host;
}
