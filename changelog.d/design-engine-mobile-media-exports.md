### Added

- Design Studio engine now supports named medium presets `og` (`1200x630`), `poster` (`1080x1350`), `card` (`1080x1080`), `a4` (`794x1123`), and `email` (`600`) alongside `slide` (`1920x1080`), including `dark` variants.
- Design Studio releases now bundle a zero-dependency Node ESM `verify.mjs` script (listed in `release.json` and `DESIGN.md`) that checks SHA-256 hashes, byte sizes, file completeness, and token consistency in consumer CI.

### Changed

- Design Studio phone frames (`!fixed && width < 700`) now emulate mobile layout (`mobile: true`), 5-point touch (`Emulation.setTouchEmulationEnabled`), and coarse-pointer/no-hover media features (`pointer: coarse`, `hover: none`, `any-pointer: coarse`, `any-hover: none`), with explicit resets on non-phone frames so emulation state never leaks across frames.
- Design Studio breakpoint discovery now extracts `@container` width and `inline-size` queries (including Media Queries Level 4 range syntax) alongside `@media`.
- Design Studio release exports now scope part CSS in `@layer components` and `@scope` (hoisting global at-rules such as `@keyframes`), and custom elements render non-destructively into their host with `display: contents` and `observedAttributes` so VDOM frameworks can reconcile them without losing host nodes.
