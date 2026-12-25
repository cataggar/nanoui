// Headless engine capability probe; unavailable adapters are reported explicitly.
import { firefox, webkit } from 'playwright';
import { serve } from './serve.mjs';
import { checkGalleryKeyboard } from './gallery_keyboard.mjs';
const host=await serve();
try{
  for(const [name,type,options]of[
    ['Firefox',firefox,{firefoxUserPrefs:{'dom.webgpu.enabled':true,'dom.webgpu.force-enabled':true,'gfx.webrender.all':true}}],['WebKit',webkit,{}],
  ]){
    let browser;
    try{
      browser=await type.launch({headless:true,...options});const page=await browser.newPage({viewport:{width:420,height:300}});
      await page.goto(host.url);const support=await page.evaluate(async()=>{
        const webgl2=!!document.createElement('canvas').getContext('webgl2');
        if(!navigator.gpu)return{webgpu:false,adapter:false,webgl2};
        const adapter=await navigator.gpu.requestAdapter().catch(()=>null);
        return{webgpu:true,adapter:!!adapter,webgl2};
      });
      await page.goto(host.url+'/counter.html');
      await page.waitForFunction(()=>window.nanoui?.exports.nanoui_web_frames()>0, undefined, {timeout:15000});
      await page.mouse.click(207,185);
      await page.waitForFunction(()=>Number(window.nanoui.exports.counter_value())===1);
      const result=await page.evaluate(async()=>{
        await window.nanoui.gpu?.check();
        return {
          backend:window.nanoui.backend,
          frames:window.nanoui.exports.nanoui_web_frames(),
          value:Number(window.nanoui.exports.counter_value()),
          renderer:window.nanoui.backend==="canvas2d" ? "Canvas 2D" : window.nanoui.backend==="webgl2" ? "WebGL2" : "WebGPU",
        };
      });
      console.log(name,JSON.stringify({...support,...result}));
      await page.evaluate(()=>window.nanoui.destroy());
      await checkGalleryKeyboard(await browser.newPage({viewport:{width:420,height:300}}), host.url);
      console.log(name, 'Gallery keyboard passed');
    }catch(error){console.log(name,JSON.stringify({error:error.message}));process.exitCode=1;}
    finally{await browser?.close();}
  }
}finally{await host.close();}
