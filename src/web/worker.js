// Dedicated Worker entry for a nanoui WASM command drawing to an
// OffscreenCanvas. startWorker() transfers canvases and forwards DOM input.
import { start } from "./nanoui.js";

let runtime;
let readyPromise;
let receiveReplacement;
let earlyResize;

function requestReplacement() {
  return new Promise(resolve => {
    receiveReplacement = resolve;
    self.postMessage({ replaceCanvas: true });
  });
}

async function replyRpc({ id, method, args }) {
  if (!runtime && readyPromise) {
    try { await readyPromise; } catch {}
  }
  if (!runtime) {
    self.postMessage({ rpcReply: { id, ok: false, error: "Runtime is not initialized" } });
    return;
  }
  try {
    const value = await runtime.rpc.call(method, ...(Array.isArray(args) ? args : []));
    try { self.postMessage({ rpcReply: { id, ok: true, value } }); }
    catch (error) {
      self.postMessage({ rpcReply: { id, ok: false, error: error?.message ?? String(error) } });
    }
  } catch (error) {
    self.postMessage({ rpcReply: { id, ok: false, error: error?.message ?? String(error) } });
  }
}

self.onmessage = async ({ data }) => {
  try {
    if (Object.hasOwn(data, "fallbackCanvas")) {
      const receive = receiveReplacement;
      receiveReplacement = undefined;
      receive?.(data.fallbackCanvas);
    } else if (data.canvas || data.type === "start") {
      readyPromise = start({
        canvas: data.canvas,
        url: data.url ?? "./counter.wasm",
        baseUrl: data.baseUrl,
        imageConcurrency: data.imageConcurrency,
        width: data.width,
        height: data.height,
        scale: data.scale ?? 1,
        gpu: data.gpu ?? "auto",
        cpu: Boolean(data.cpu),
        cpuFallback: Boolean(data.cpuFallback),
        replaceOffscreenCanvas: requestReplacement,
        onError: error => self.postMessage({ error: error.message }),
      });
      runtime = await readyPromise;
      if (earlyResize) runtime.host.resize(...earlyResize);
      self.postMessage({ ready: true, backend: runtime.backend });
    } else if (data.rpcCall) {
      await replyRpc(data.rpcCall);
    } else if (data.info) {
      if (!runtime) {
        self.postMessage({ id: data.info, starting: true });
        return;
      }
      const exports = {};
      for (const name of data.read ?? []) {
        const read = runtime.exports[name];
        if (typeof read !== "function" || read.length !== 0 || name.startsWith("_") || name.startsWith("nanoui_")) continue;
        const value = read();
        if (value !== undefined) exports[name] = Number(value);
      }
      self.postMessage({
        id: data.info,
        backend: runtime.backend,
        renderer: runtime.backend === "canvas2d" ? "Canvas 2D" : runtime.backend === "webgl2" ? "WebGL2" : "WebGPU",
        frames: runtime.exports.nanoui_web_frames(),
        callbacks: runtime.host.stats.callbacks,
        value: Number(runtime.exports.counter_value?.() ?? 0),
        generation: runtime.gpu?.generation ?? 0,
        images: runtime.images?.stats,
        exports,
      });
    } else if (data.resize) {
      if (runtime) runtime.host.resize(...data.resize);
      else earlyResize = data.resize;
    } else if (data.pointer) runtime?.host.pointer(...data.pointer);
    else if (data.pinch) runtime?.host.pinch(...data.pinch);
    else if (data.wheel) runtime?.host.wheel(...data.wheel);
    else if (data.key) runtime?.host.key(...data.key);
    else if (data.destroy) {
      runtime?.destroy();
      receiveReplacement?.(null);
      self.postMessage({ destroyed: true });
      self.close();
    }
  } catch (error) {
    self.postMessage({ error: error?.message ?? String(error) });
  }
};
