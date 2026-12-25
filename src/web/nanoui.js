import { createGPU } from "./gpu.js";
import { createWebGL2, getWebGL2Context } from "./webgl2.js";
import { createWASI } from "./wasi.js";
import { createHost } from "./host.js";
import { createImageLoader } from "./images.js";
import { createJSBridge } from "./js.js";
import { createRPC, createWorkerRPC } from "./rpc.js";

export { createWorkerRPC };

function isWebGL2Device(device) {
  return Boolean(
    device && ((typeof WebGL2RenderingContext !== "undefined" && device instanceof WebGL2RenderingContext) ||
      typeof device.createVertexArray === "function"),
  );
}

async function acquireWebGPUAdapter() {
  const navGpu = globalThis.navigator?.gpu;
  if (!navGpu?.requestAdapter) return null;
  let adapter = null;
  try { adapter = await navGpu.requestAdapter({ powerPreference: "high-performance" }); } catch {}
  if (!adapter) {
    try { adapter = await navGpu.requestAdapter({ forceFallbackAdapter: true }); } catch {}
  }
  return adapter;
}

async function acquireWebGPUDevice(withFeatures = false) {
  const adapter = await acquireWebGPUAdapter();
  if (!adapter) throw new Error("WebGPU is unavailable");
  if (!withFeatures) return adapter.requestDevice();
  const requiredFeatures = ["timestamp-query", "float32-filterable", "texture-formats-tier1"]
    .filter(feature => adapter.features?.has(feature));
  return adapter.requestDevice({ requiredFeatures });
}

function createScratchCanvas() {
  if (typeof OffscreenCanvas !== "undefined") return new OffscreenCanvas(1, 1);
  if (typeof document !== "undefined") return document.createElement("canvas");
  throw new Error("No canvas is available");
}

function rendererSlot(initial) {
  const slot = { current: initial };
  const empty = {
    backend: () => 2,
    device: () => 0,
    device_generation: () => 0,
  };
  const imports = new Proxy(Object.create(null), {
    get(_target, name) {
      return (...args) => {
        const fn = slot.current?.imports?.[name] ?? empty[name];
        if (typeof fn !== "function") throw new Error(`GPU resources are unavailable: ${String(name)}`);
        return fn(...args);
      };
    },
  });
  const facade = new Proxy(Object.create(null), {
    get(_target, name) {
      if (name === "imports") return imports;
      const value = slot.current?.[name];
      return typeof value === "function" ? value.bind(slot.current) : value;
    },
    set(_target, name, value) {
      if (!slot.current) return false;
      slot.current[name] = value;
      return true;
    },
  });
  return { slot, imports, facade };
}

function validateGpuPreference(gpu) {
  if (!["auto", "webgpu", "webgl2"].includes(gpu)) {
    throw new Error(`Unsupported GPU preference: ${gpu}`);
  }
}

// Reactor loader, usable in either the main thread or a dedicated Worker.
// Inject a GPUDevice or WebGL2RenderingContext to share it with a compositor.
export async function load({
  url,
  baseUrl,
  imageConcurrency = 6,
  imageFetch,
  gpu: gpuPref = "auto",
  cpu = false,
  canvas,
  device,
  format,
  imports = {},
  asyncPipelines = false,
  host: rpcHost,
}) {
  validateGpuPreference(gpuPref);
  if (!cpu && device && gpuPref === "webgpu" && isWebGL2Device(device)) throw new TypeError("WebGPU needs a GPUDevice");
  if (!cpu && device && gpuPref === "webgl2" && !isWebGL2Device(device)) throw new TypeError("WebGL2 needs a WebGL2RenderingContext");
  let ownsDevice = false;
  let renderer = null;
  let activeDevice = device;
  let useWebGL2 = !cpu && (gpuPref === "webgl2" || (gpuPref === "auto" && isWebGL2Device(device)));

  if (!cpu && useWebGL2) {
    if (!activeDevice) activeDevice = getWebGL2Context(canvas ?? createScratchCanvas());
  } else if (!cpu) {
    try {
      if (!activeDevice) {
        activeDevice = await acquireWebGPUDevice(false);
        ownsDevice = true;
      }
    } catch (error) {
      if (gpuPref === "webgpu") throw error;
      useWebGL2 = true;
      activeDevice = getWebGL2Context(canvas ?? createScratchCanvas());
    }
  }

  let instance;
  const runtime = {};
  const done = (token, status) => {
    instance.exports.nanoui_gpu_done(token, status);
    runtime.onReadback?.(status);
  };
  const getMemory = () => instance?.exports?.memory;
  const getExports = () => instance?.exports;
  if (!cpu) {
    renderer = useWebGL2
      ? createWebGL2({ gl: activeDevice, canvas, memory: getMemory, done })
      : createGPU({
          device: activeDevice,
          format: format ?? globalThis.navigator?.gpu?.getPreferredCanvasFormat?.() ?? "bgra8unorm",
          asyncPipelines,
          memory: getMemory,
          done,
        });
  }
  const renderers = rendererSlot(renderer);
  const images = createImageLoader({
    gpu: renderers.facade,
    memory: getMemory,
    getExports,
    baseUrl: baseUrl ?? (typeof location !== "undefined" ? location.href : undefined),
    maxConcurrent: imageConcurrency,
    fetchImage: imageFetch,
  });
  const js = createJSBridge(getMemory, getExports);
  const rpc = createRPC({ js, memory: getMemory, exports: getExports, host: rpcHost });

  try {
    const response = await fetch(url);
    if (!response.ok) throw new Error(`Loading wasm: HTTP ${response.status}`);
    ({ instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {
      wasi_snapshot_preview1: createWASI(getMemory),
      nanoui_gpu: renderers.imports,
      nanoui_images: images.imports,
      nanoui_js: js.imports,
      ...imports,
    }));
    instance.exports._initialize?.();
    rpc.attach();
  } catch (error) {
    images.dispose();
    try { rpc.destroy(); } catch {}
    try { js.destroy(); } catch {}
    renderer?.dispose();
    if (ownsDevice && !useWebGL2) activeDevice?.destroy?.();
    throw error;
  }

  Object.assign(runtime, {
    instance,
    exports: instance.exports,
    gpu: renderer,
    images,
    js,
    rpc,
    _replaceGPU(next) {
      renderers.slot.current = next;
      runtime.gpu = next;
    },
    destroy() {
      images.dispose();
      rpc.destroy();
      js.destroy();
      renderers.slot.current?.dispose?.();
      if (ownsDevice && !useWebGL2) activeDevice?.destroy?.();
    },
  });
  Object.defineProperties(runtime, {
    backend: { get: () => runtime.gpu?.backend ?? "canvas2d", enumerable: true },
    memory: { get: () => instance.exports.memory, enumerable: true },
    device: { get: () => runtime.gpu?.device, enumerable: true },
  });
  return runtime;
}

export async function start(options) {
  const { canvas, gpu: gpuPref = "auto" } = options;
  validateGpuPreference(gpuPref);
  if (!options.cpu && options.device && gpuPref === "webgpu" && isWebGL2Device(options.device)) throw new TypeError("WebGPU needs a GPUDevice");
  if (!options.cpu && options.device && gpuPref === "webgl2" && !isWebGL2Device(options.device)) throw new TypeError("WebGL2 needs a WebGL2RenderingContext");
  const acquireDevice = () => acquireWebGPUDevice(true);
  let cpu = Boolean(options.cpu);
  let useWebGL2 = !cpu && (gpuPref === "webgl2" || (gpuPref === "auto" && isWebGL2Device(options.device)));
  let device = options.device;
  let ownsDevice = false;

  if (!cpu && useWebGL2) {
    try { device = device ?? getWebGL2Context(canvas); }
    catch (error) {
      if (!options.cpuFallback) throw error;
      cpu = true;
      device = undefined;
    }
  } else if (!cpu) {
    try {
      if (!device) {
        device = await acquireDevice();
        ownsDevice = true;
      }
      if (!canvas?.getContext?.("webgpu")) throw new Error("Canvas WebGPU context is unavailable");
    } catch (webgpuError) {
      if (ownsDevice) device?.destroy?.();
      device = undefined;
      ownsDevice = false;
      if (gpuPref === "webgpu") {
        if (!options.cpuFallback) throw webgpuError;
        cpu = true;
      } else {
        try {
          useWebGL2 = true;
          device = getWebGL2Context(canvas);
        } catch (webglError) {
          if (!options.cpuFallback) throw new AggregateError([webgpuError, webglError], "WebGPU and WebGL2 are unavailable");
          cpu = true;
        }
      }
    }
  }

  const format = useWebGL2
    ? "rgba8unorm"
    : (options.format ?? globalThis.navigator?.gpu?.getPreferredCanvasFormat?.() ?? "bgra8unorm");
  const host = createHost(canvas, {
    ...options,
    format,
    cpu,
    ownsDevice,
    acquireDevice,
    allowWebGLFallback: gpuPref === "auto",
  });
  const resolvedBaseUrl = options.baseUrl ?? (typeof document !== "undefined" ? document.baseURI : undefined);
  let runtime;
  try {
    runtime = await load({
      ...options,
      baseUrl: resolvedBaseUrl,
      cpu,
      gpu: useWebGL2 ? "webgl2" : "webgpu",
      canvas,
      asyncPipelines: !cpu && !useWebGL2,
      device,
      format,
      imports: { ...options.imports, nanoui_web: host.imports },
    });
    runtime.js.setWake(() => host.imports.request_frame());
    host.attach(runtime);
    try { runtime.exports._start(); }
    catch (error) { if (error !== host.unwind) throw error; }
    runtime.rpc.attach();
    await runtime.gpu?.ready();
    host.listen();
    Object.defineProperty(runtime, "canvas", { get: () => host.canvas, enumerable: true });
    return Object.assign(runtime, {
      host,
      setDevice: host.setDevice,
      requestFrame: host.requestFrame,
      destroy() {
        runtime.images?.dispose?.();
        runtime.rpc.destroy();
        host.destroy();
        runtime.js.destroy();
      },
    });
  } catch (error) {
    runtime?.images?.dispose?.();
    runtime?.rpc?.destroy();
    host.destroy();
    runtime?.js?.destroy();
    if (!runtime && ownsDevice) device?.destroy?.();
    throw error;
  }
}
