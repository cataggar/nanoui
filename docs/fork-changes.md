# What this fork changes

This document lists how [cataggar/nanoui](https://github.com/cataggar/nanoui) differs from upstream, [justrach/nanoui](https://github.com/justrach/nanoui). It compares with upstream [v0.16.2](https://github.com/justrach/nanoui/releases/tag/v0.16.2) ([`c34e7dd8aa`](https://github.com/justrach/nanoui/commit/c34e7dd8aac741fd4bcf2c6527f3ecd4069a76b1)), which is merged in whole: nothing of upstream's is left out. Changes are grouped by area, each with its commits, pull requests, files, and whether it is worth sending upstream.

To see the whole difference:

```sh
git diff c34e7dd8aac741fd4bcf2c6527f3ecd4069a76b1 main
```

## At a glance

| Area | What it adds | Send upstream? |
| --- | --- | --- |
| [1. Toolchain](#1-toolchain-wazig-in-place-of-zig) | CI and releases build with wazig | No, except one line |
| [2. Embedding](#2-embedding-without-a-window) | The UI without `App`, `Window` or any dependency | Ask first |
| [3. Vector text](#3-vector-text) | Glyphs drawn from their curves, sharp at any zoom or turn | Ask first |
| [4. Grid](#4-grid-layout) | CSS-style rows and columns with spans | Yes, after asking |
| [5. Popovers and menus](#5-popovers-menus-and-floating-panels) | Anchored overlays; the arrow keys in menus | Keyboard: yes. The rest: ask first |
| [6. WebGL2](#6-webgl2) | A GPU renderer for browsers without WebGPU | Yes, after asking |
| [7. Canvas text input](#7-text-input-on-the-browser-canvas) | Keyboard, IME and clipboard without DOM fields | Ask first |
| [8. JavaScript bridge and RPC](#8-javascript-bridge-and-typed-rpc) | Zig and TypeScript calling each other, typed | Ask first |
| [9. Image cache](#9-image-cache-for-the-browser) | Pictures by URL, loaded off the frame | After WebGL2 |
| [10. Wasm tests and speed](#10-wasm-tests-and-speed) | The test suite on `wasm32-wasi`, a benchmark, fewer copies | Tests: yes |
| [11. Desktop hooks](#11-desktop-hooks) | Tab groups, repeating timers, sleep and wake, more stage holes | Holes: yes. The rest needs more hosts |
| [12. Fixes to upstream code](#12-fixes-to-upstream-code) | Bugs found while merging | Yes, now |

## What behaves differently from upstream

An app that moves between the two should know:

- **Render packets:** `Kind.color_text` is 13 in both. This fork adds `Kind.vector_text`, **14**. It was 13 here before the v0.16.2 merge, so a renderer that reads packets from an older version of this fork must be changed.
- **Text under a transform** (scale, rotation, spin, turn) is drawn as vector text. Set `Context.auto_vector_text = false` for upstream's behavior.
- **In the browser**, WebGL2 is tried after WebGPU and before Canvas 2D. Pass `gpu: 'webgpu'` to `start` to leave it out.
- **`kit.popover` and `kit.menu`** take the click that closes them. Upstream lets it through to what is under it.
- **`kit.menu`** follows the arrows, Home, End, Enter and Space.
- **`layout = true`** in `ui.motion` animates a box's size as well as its place.

## Which changes to send upstream

Upstream merges small, focused fixes from outside contributors often, and asks that a public `App` or `Options` feature reach every host or have an issue for each gap ([CONTRIBUTING.md](../CONTRIBUTING.md)). It has no issue or pull request about most of the areas below, so the large ones should start with a question, not a pull request.

**Send now.** Small, and upstream has the same problem:

1. The 32-bit overflow in `images_decode.fit` ([12](#12-fixes-to-upstream-code)). It affects upstream's browser builds today.
2. The font test that reads a freed name ([12](#12-fixes-to-upstream-code)).
3. `check-snapshot.sh` accepting Zig 0.17.1 ([1](#1-toolchain-wazig-in-place-of-zig)). Upstream's iOS script already does.
4. Stage holes: 32 in place of 4 ([11](#11-desktop-hooks)).

**Send next.** Useful to upstream as it is, with some work to separate it:

5. Keyboard navigation in `kit.menu` ([5](#5-popovers-menus-and-floating-panels)). Upstream asks for keyboard focus in every interactive widget, and its menu has none.
6. The tests on `wasm32-wasi` ([10](#10-wasm-tests-and-speed)). They are what found the overflow.

**Ask first.** Each adds public API or thousands of lines that upstream would have to maintain:

7. WebGL2 ([6](#6-webgl2)): the best fit of the large ones. It fills the gap between upstream's WebGPU and Canvas 2D, and is mostly new files.
8. Grid ([4](#4-grid-layout)): self-contained, and boxes that don't use it cost nothing.
9. Vector text ([3](#3-vector-text)) and embedding ([2](#2-embedding-without-a-window)): these cause most of the conflicts when merging upstream, so the fork gains the most if they are accepted. They also ask the most of upstream. If the answer is no, ask upstream to reserve `Kind` 14, so that the number does not move again.

**Keep here:** the wazig workflows and driver.

---

## 1. Toolchain: wazig in place of zig

Every CI job and the release workflow build with [wazig](https://github.com/wazig-dev/wazig) v1.0.0-beta.2, which is based on Zig 0.17.1 and takes the place of `zig`. Upstream builds with Zig 0.17.0. `minimum_zig_version` is still 0.17.0, but CI here does not test official Zig.

With [ghr](https://github.com/cataggar/ghr) 0.11.1 or later:

```sh
ghr install wazig-dev/wazig@v1.0.0-beta.2 '?alias=wazig:zig'
```

### Commits
- [`e65a741bee`](https://github.com/cataggar/nanoui/commit/e65a741bee2f876ac2d5dd7b7effc97de678a54c) — `build: use wazig v1.0.0-beta.2 in place of zig`
- [`37bd0d4e53`](https://github.com/cataggar/nanoui/commit/37bd0d4e53364e2192f2bed061b12e852df8c6b4) — `feat(web): support wazig (-fno-llvm +simd128), WASI tests, and Wasm optimizations` ([#12](https://github.com/cataggar/nanoui/pull/12))

### Key changes
- **Workflows:** `WAZIG_RELEASE` at the top of `ci.yml` and `release.yml` names the version. A `wazig` job builds the web targets with wazig's own WebAssembly backend and runs the tests in Wasmtime.
- **`tools/wazig/`:** a Python driver that runs `build.zig` in Wasmtime and compiles with `-fno-llvm`. `WAZIG_LLVM=1` uses LLVM.
- **`tools/wazig_llvm.zig`** builds x86_64 with LLVM when the compiler is wazig. v1.0.0-beta.2's own x86_64 backend, the default for Debug on Linux, gets some float comparisons wrong. An app's `build.zig` needs `defer @import("nanoui").useLlvmForWazig(b);` for the same reason, and `nui start` writes it.
- **`tools/ios/zig-lib.sh`** knows wazig's standard library. Like Zig's, it says that iOS can replace its process image, and has to be patched.
- **`tools/check-snapshot.sh`** accepts 0.17.0 and 0.17.1.

### Affected files
- `.github/workflows/ci.yml`, `.github/workflows/release.yml`
- `tools/wazig/{build.py,configurer.zig,json.zig}`, `tools/wazig_llvm.zig`, `tools/ios/zig-lib.sh`, `tools/check-snapshot.sh`

### Upstream
Keep it here, except for `check-snapshot.sh` accepting 0.17.1. The x86_64 and iOS fixes belong in wazig itself. For iOS, with `.ios` in `std.process.can_replace`, the script is not needed for wazig.

---

## 2. Embedding without a window

`-Dbackend=none|metal|d3d11|opengl|gles|webgpu` builds nanoui's UI as a library for a program that has its own window and frame loop, such as a game engine or an audio plug-in. There is no `App`, `Window` or webview, and no package is fetched. The default, `auto`, is upstream's build. [embedding.md](embedding.md) is the guide.

### Commits
- [`103ce3b9ca`](https://github.com/cataggar/nanoui/commit/103ce3b9ca5cb15a01c73810558012d2db4a36ab) — `feat(ui): standalone zero-dependency embeddable UI + render packet mode (-Dbackend=none)` ([#13](https://github.com/cataggar/nanoui/pull/13))

### Key changes
- **`ui.embed.Host`** takes input, IME, clipboard and size from its caller, builds frames, and says when it wants the next one.
- **`ui.contract`** describes the render packet: the 192-byte `Instance`, the atlases and what changed in them, the cursor, the caret for IME, and the accessibility items. Its layout is checked at compile time.
- **`ui.embed.pass`** draws a packet into the caller's own target with the CPU, Metal, Direct3D 11, OpenGL or WebGPU. `pass.Cpu.damageAt` finds what changed between two frames, moving parts included.
- **`wasm32-freestanding`** builds with no imports, which `zig build test-embed` checks.

### Affected files
- New: `src/backend.zig`, `src/ui/{contract,embed,embed_pass,metal_embed}.zig`, `src/ui/tests_embed.zig`, `tools/embed_{build,probe,wasm_check}.zig`, `examples/embedded/`, `docs/embedding.md`
- Changed: `build.zig`, `src/nanoui.zig`, `src/ui/ui.zig`, `src/ui/clock.zig`, `src/ui/images.zig`, `src/rt.zig`, where code that needs a platform is left out

### Upstream
Ask first. It is about 3,000 lines and a public binary layout that upstream would have to keep stable. It also needs a check in each new upstream file that assumes a platform, and those are what break when the fork merges upstream.

---

## 3. Vector text

Glyphs drawn on the GPU from their quadratic curves, after the Slug algorithm, in place of pictures of glyphs from an atlas. The text stays sharp while it is zoomed, rotated or turned, and needs no new atlas entry at each size.

### Commits
- [`22b332d30e`](https://github.com/cataggar/nanoui/commit/22b332d30ebe33c80fbeb0a2a5d03fb97750cdbc) — `feat(ui): add Slug GPU Bezier curve vector text rendering` ([#21](https://github.com/cataggar/nanoui/pull/21))

### Key changes
- **`TextStyle.vector`** asks for it. **`Context.auto_vector_text`**, on by default, uses it for text under a transform. Everything else still uses the atlas.
- **Every renderer** draws it, with tests that compare them: Metal, Direct3D 11, OpenGL, OpenGL ES, WebGPU, WebGL2 and the CPU.
- **Outlines** come from nanoui's TrueType and CFF reader, or from CoreText on Apple's systems. Color glyphs, and characters that the browser draws, stay pictures.
- **The glyph store** is one texture of up to 4 MiB. When it is full it starts again between frames.
- **Direct3D 11:** the store is bound to register `t7`, after upstream's gradients.

### Affected files
- New: `src/ui/slug*`, `src/ui/{paint_slug,raster_slug,raster_xform,metal_slug,d3d11_slug}.zig`, `src/ui/shader_slug.wgsl`, `src/ui/tt/{band,curve}.zig`, `src/ui/tests_{slug,glyph_kinds}.zig`
- Split from upstream's shaders to keep files under 600 lines: `src/ui/glass.{glsl,hlsl}`
- Changed: `src/ui/{paint,raster,raster_glyph,gpu,text_mac,text_tt,frame,canvas}.zig` and every renderer

### Upstream
Ask first. It is about 3,700 lines and touches every renderer. It is also the fork's largest source of merge conflicts. Apps that zoom or rotate text gain from it; others see no difference.

---

## 4. Grid layout

Two-dimensional layout next to upstream's flexbox: fixed, `fr` and `auto` tracks, spans, gaps, and automatic placement.

### Commits
- [`85d4058208`](https://github.com/cataggar/nanoui/commit/85d4058208b9f9ce64b8ad9f18b8c90c1a64eaba) — `feat(ui): add 2D CSS-style Grid layout with fixed/fr/auto tracks and spans` ([#17](https://github.com/cataggar/nanoui/pull/17))

### Key changes
- **`ui.grid`**, and on `ui.div`: `grid`, `gridCols`, `gridRows`, `rowGap`, `colGap`, `justifyItems`, `gridArea`, `gridCell`, `rowSpan` and `colSpan`.
- **Shared edges:** neighboring cells round to the same pixel, so no gap shows between them at any scale.
- **Text wraps** to its column's width, and rows are measured again after it does.
- **`ui.motion`'s `layout = true`** animates size as well as place, for an item that changes its span.

### Affected files
- New: `src/ui/{layout_grid,grid_types,tests_grid}.zig`, `examples/gallery/grid.zig`
- Changed: `src/ui/{layout,types,div,widgets,scroll}.zig`, `src/ui/motion/{layout,store}.zig`

### Upstream
Recommended, after asking. The layout pass is its own file, and a box without a grid pays for one null check. The change to `layout = true` affects apps that don't use a grid, so send it on its own.

---

## 5. Popovers, menus and floating panels

Overlays placed next to something, for apps that don't use `nanoui.kit`. The kit's own popover and menu are built on them.

### Commits
- [`88130fed42`](https://github.com/cataggar/nanoui/commit/88130fed42310024b1b2eabca9c9faa0089c7fe4) — `feat(ui): add anchored dropdown menu, popover, and floating panel primitives` ([#20](https://github.com/cataggar/nanoui/pull/20))
- [`cf3a7dcafa`](https://github.com/cataggar/nanoui/commit/cf3a7dcafa258ae5c10cc71bbe677bcabf8518f3) — `Merge upstream tag v0.16.2 into main`: joins upstream's submenus with the fork's keyboard

### Key changes
- **`ui.popover`, `ui.floatingPanel`, `ui.popupMenu`, `ui.dropdownMenu`**, and `ui.place` for placement alone. An overlay turns to the other side when it doesn't fit, and is placed from its real size on its first frame.
- **Closing:** Escape closes the topmost overlay. A click outside closes it and, unless `consume_outside` is false, goes no further.
- **Menus from the keyboard**, in `ui` and `kit`: the arrows, Home, End, Enter and Space. In `kit.menu`, Right or Enter goes into a submenu and Left comes back.
- **`kit.menu` keeps** upstream's submenus and the triangle that lets the pointer reach them.

### Affected files
- New: `src/ui/{popover,menu_popup}.zig`, `src/ui/tests_{popover,menu_popup}.zig`
- Changed: `src/kit/{overlay,menu,tests,tests_menu}.zig`, `src/ui/{context_hooks,frame,retain}.zig`

### Upstream
Send keyboard navigation in `kit.menu`, made to work on upstream's own overlay. Ask first about the `ui` primitives, because they do some of what the kit does, and about taking the click that closes an overlay, because it changes existing apps.

---

## 6. WebGL2

A second GPU renderer for the browser. Upstream has WebGPU, and Canvas 2D drawn by the CPU.

### Commits
- [`153ddc7e4b`](https://github.com/cataggar/nanoui/commit/153ddc7e4b88ed79706abb70ba0ad52af3d74f78) — `feat(web): add WebGL2 fallback and keyboard, EditContext IME, and clipboard support` ([#11](https://github.com/cataggar/nanoui/pull/11))
- [`cf3a7dcafa`](https://github.com/cataggar/nanoui/commit/cf3a7dcafa258ae5c10cc71bbe677bcabf8518f3) — `Merge upstream tag v0.16.2 into main`: joins it with upstream's Canvas 2D and Worker recovery

### Key changes
- **`gpu: 'auto' | 'webgpu' | 'webgl2'`** in `start`. `auto` tries WebGPU, then WebGL2, and then Canvas 2D if `cpuFallback` is set. If WebGPU is lost while the app runs, WebGL2 takes over on a new canvas.
- **The same Zig renderer** drives both. `webgl2.js` does the work of `gpu.js` with WebGL2 calls, and glass, layers, 3D LUTs and video textures work.
- **Checked pixel by pixel** against the CPU renderer, 72 cases for each GPU renderer (`tools/web/parity.mjs`).

### Affected files
- New: `src/web/{webgl2,webgl2_pass}.js`, `src/ui/webgl2*.glsl`, `src/ui/texture_post.glsl`
- Changed: `src/ui/{webgpu,webgpu_api,webgpu_texture}.zig`, `src/web/{nanoui,host,gpu,worker,worker_page}.js`

### Upstream
Recommended, after asking. Browsers and machines without WebGPU would get the GPU in place of the CPU. Send it without [canvas text input](#7-text-input-on-the-browser-canvas), which came in the same pull request here.

---

## 7. Text input on the browser canvas

Typing into nanoui's own fields on the canvas, with no DOM element over them. Upstream projects its fields into the DOM with `semantics: true`, which works here too.

### Commits
- [`153ddc7e4b`](https://github.com/cataggar/nanoui/commit/153ddc7e4b88ed79706abb70ba0ad52af3d74f78) ([#11](https://github.com/cataggar/nanoui/pull/11))

### Key changes
- **`ime: 'auto' | 'editcontext' | 'textarea'`:** `EditContext` where the browser has it, or else a hidden `<textarea>`. Neither is attached to a password field.
- **Editing keys and the clipboard:** select all, copy, cut, paste, undo and redo. Shortcuts that belong to the browser are left to it.
- **One owner for each key:** a DOM field that has focus handles its own keys, so nothing is typed twice.

### Affected files
- New: `src/web/text_input.js`, `src/web/{exports_input,utf16}.zig`
- Changed: `src/web/{host,input}.js`, `src/web/{web,exports}.zig`

### Upstream
Ask first. Upstream chose DOM fields, which screen readers and phone keyboards handle better. This is for apps that turn `semantics` off.

---

## 8. JavaScript bridge and typed RPC

Zig in the browser can hold JavaScript values, await promises, and call and be called by TypeScript with checked types.

### Commits
- [`2c23840278`](https://github.com/cataggar/nanoui/commit/2c238402789874d88cd648ebd0ee7cb571ff887b) — `feat(web): add zero-dependency JS value/Promise bridge and comptime TypeScript RPC` ([#19](https://github.com/cataggar/nanoui/pull/19))

### Key changes
- **`nanoui.web.js`:** handles to JavaScript values that catch use after release, plus calls, properties, bytes, exceptions and promises.
- **`nanoui.web.rpc`:** Zig services called from TypeScript, TypeScript services called from Zig, and events. It works across a Worker.
- **Declarations:** `nanoui.web.installWithOptions` writes a `.d.ts` for the app's services when it builds.
- **Pay for use:** a module that uses only the bridge imports nothing of the canvas.

### Affected files
- New: `src/web/{js,js_mock,rpc,rpc_marshal}.zig`, `src/web/{js,rpc}.js`, `src/web/nanoui.d.ts`, `tools/web/{dts_gen,rpc_schema,rpc_check,rpc_demo}.zig`
- Changed: `src/tsgen.zig`, `tools/web/build.zig`

### Upstream
Ask first. It is nearly all new files, so it costs little to keep here, but it is a lot of public API.

---

## 9. Image cache for the browser

`nanoui.web.ImageCache` loads pictures by URL without holding up a frame, and keeps a bounded number of them on the GPU. It is made for long lists of thumbnails.

### Commits
- [`05209b3280`](https://github.com/cataggar/nanoui/commit/05209b3280e671f9a80deac0e5d42a8a50f3ffd3) — `feat(web): add async URL image loader and bounded LRU GPU texture cache` ([#18](https://github.com/cataggar/nanoui/pull/18))
- [`c5ba6abe6f`](https://github.com/cataggar/nanoui/commit/c5ba6abe6fb076de96455f1e34ce6599e25fe121) — `fix(web): ship package build helpers in .zon and add ImageCache retry/fetch hooks` ([#25](https://github.com/cataggar/nanoui/pull/25))
- [`cf3a7dcafa`](https://github.com/cataggar/nanoui/commit/cf3a7dcafa258ae5c10cc71bbe677bcabf8518f3) — `Merge upstream tag v0.16.2 into main`: recovery when another renderer takes over

### Key changes
- **`cache.image(c, url, .{})`** shows a placeholder, then the picture, or an icon if it fails. `cache.get` gives the texture.
- **Limits** on entries and bytes. What is on screen is never dropped, and dropping a picture that is still loading cancels its request.
- **Losing the GPU:** pictures load again, also when WebGL2 replaces WebGPU. Canvas 2D has no textures, so there every picture shows its placeholder and nothing is fetched.
- **`imageFetch`** in `start` replaces `fetch`, for example to add a header.

### Affected files
- New: `src/web/{image_cache,image_cache_host,image_cache_tests,image_cache_widget_tests}.zig`, `src/web/images.js`
- Changed: `src/web/{gpu,host,nanoui}.js`

### Upstream
Wait for an answer about WebGL2, since it has code for both renderers. For upstream it should also draw on Canvas 2D.

---

## 10. Wasm tests and speed

### Commits
- [`37bd0d4e53`](https://github.com/cataggar/nanoui/commit/37bd0d4e53364e2192f2bed061b12e852df8c6b4) ([#12](https://github.com/cataggar/nanoui/pull/12))
- [`cf3a7dcafa`](https://github.com/cataggar/nanoui/commit/cf3a7dcafa258ae5c10cc71bbe677bcabf8518f3) — `Merge upstream tag v0.16.2 into main`: upstream's newer tests made to run there

### Key changes
- **The unit and widget tests run on `wasm32-wasi`** in Wasmtime: 1,140 pass and 45 are skipped. Tests that need threads or a real path have another way there, or skip.
- **SIMD:** web builds use `+simd128` (`-Dsimd128=false` turns it off).
- **`python3 tools/wazig/build.py run-web-bench`** measures six scenes without a browser and prints a hash of their pixels.
- **Fewer copies:** the CPU renderer, styled text and keyframes pass large structures by pointer, which wazig's WebAssembly backend gains the most from. The larger gains from this work, in CPU shadows, layout and paint, have been in upstream since v0.14.13.

[tools/web/MEASUREMENTS.md](../tools/web/MEASUREMENTS.md) has the numbers.

### Affected files
- New: `tools/web/bench.zig`, `tools/wazig/`
- Changed: `tools/web/build.zig`, `src/temp_path.zig`, `src/http_portable.zig`, `src/ui/{raster,raster_group,rich_tt,scroll}.zig`, `src/ui/motion/keyframes.zig`

### Upstream
Send the tests: upstream ships a browser target and doesn't run its tests on it. Send passing by pointer only with a measurement on upstream's own benchmarks.

---

## 11. Desktop hooks

### Commits
- [`b044541a1d`](https://github.com/cataggar/nanoui/commit/b044541a1ddad8c63a0bcb50e1a35b943449ecb1) — `Add stage holes and desktop hooks` ([#1](https://github.com/cataggar/nanoui/pull/1))

### Key changes

| Addition | Works on | Elsewhere |
| --- | --- | --- |
| Up to 32 stage holes, where upstream has 4. Each `ui.hole` is one: in a transparent window, clicks on it go to what is under it | macOS | holes are drawn, as upstream |
| `Window.addTab`, `tabCount`, `tabIndex`, `tabAt`, `moveTab`: native tab groups | macOS | no group: false, or one tab |
| `Window.performClose`: closes as the close button does | macOS | closes the window |
| `App.every`: a timer that repeats, also while a menu is open or a window is resized | macOS | returns null |
| `Options.on_appearance_change`, `on_sleep`, `on_wake` | macOS | accepted, never called |
| `shell.setCursorVisible` | macOS, Windows | does nothing |

### Affected files
- New: `src/{app_observers,app_options,app_timer,app_timer_none,window_tabs,window_tabs_none}.zig`, `src/tests_window_tabs.zig`
- Changed: `src/{app,window,desktop,host_contract}.zig` and each host's `app.zig`, `window.zig` and `desktop.zig`, `src/ui/{context,widgets}.zig`

### Upstream
Send the higher limit on stage holes. The others work on one or two hosts, and upstream asks for every host: write them for Windows and Linux first. Of those, `on_appearance_change` and `on_sleep`/`on_wake` have a system event to follow on both, so start there.

---

## 12. Fixes to upstream code

Found while merging v0.16.2. All are in [`cf3a7dcafa`](https://github.com/cataggar/nanoui/commit/cf3a7dcafa258ae5c10cc71bbe677bcabf8518f3).

| Fix | File | Send upstream? |
| --- | --- | --- |
| Scaling down a picture millions of pixels long overflows where `usize` has 32 bits, as in the browser: the wrong pixels, or a panic in a safe build | `src/ui/images_decode.zig` | Yes |
| A test keeps a font's name while the list that holds it grows, and reads freed memory | `src/ui/tt/tests.zig` | Yes |
| `ui.icon`'s message about an unknown name can't be built for `wasm32-freestanding`, which has nowhere to log | `src/ui/icon_set.zig` | With embedding |
| The browser file picker's and the semantic DOM's imports are left out of tests, so that they run in Wasmtime | `src/web/{file_bridge,interaction}.zig` | With the WASI tests |

---

## Keeping this up to date

After merging a new upstream release, change the version and commit at the top, and drop what upstream has since taken. Merge upstream with a merge commit, never a squash or a rebase, so that `git diff` and `git log` against upstream keep working. A change that adds or removes a difference from upstream should change this file too.
