// Keep the Chromium revision-dependent launch flags together. All launchers
// are headless, and CI fails if these flags stop exposing a WebGPU adapter.
export function chromiumOptions({hardware=false}={}) {
  return {headless:true,executablePath:process.env.NANOUI_BROWSER_BIN,args:hardware?[
    '--enable-unsafe-webgpu','--use-angle=metal','--ignore-gpu-blocklist',
  ]:[
    '--enable-unsafe-webgpu','--use-gl=angle','--use-angle=swiftshader',
    '--enable-unsafe-swiftshader','--ignore-gpu-blocklist',
    '--enable-features=Vulkan','--use-vulkan=swiftshader',
  ]};
}

// An init script that hides WebGPU and WebGL2, leaving Canvas 2D.
export const forceCpu = () => {
  Object.defineProperty(navigator, 'gpu', { value: undefined, configurable: true });
  const getContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function(type, ...args) {
    return type === 'webgl2' ? null : getContext.call(this, type, ...args);
  };
};
