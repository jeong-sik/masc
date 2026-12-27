### Added

- Design Studio engine now supports named medium presets `og` (`1200x630`), `poster` (`1080x1350`), `card` (`1080x1080`), `a4` (`794x1123`), and `email` (`600`) alongside `slide` (`1920x1080`), including `dark` variants.
- Design Studio releases now bundle a zero-dependency Node ESM `verify.mjs` script (listed in `release.json` and `DESIGN.md`) that checks SHA-256 hashes, byte sizes, file completeness, and token consistency in consumer CI.

### Changed

- Design Studio measures and draws a page on a phone (a width under 700px without a height) with a finger: `pointer: coarse`, `hover: none` and five touch points. Every other frame keeps the mouse.
- Design Studio looks at both ends of a range such as `@media (400px <= width < 700px)`, where it looked at one of them before.
- Design Studio releases have a second style sheet for each part whose outermost elements are plain ones, `components/<part>.scoped.css`, which holds inside that part alone (`@scope`) for a site that takes the part without the page. `sheet.html` and the React page load the styles as they were written. The custom element of a part stays where it is put, so React can change its attributes and what stands inside it, and gives way to what the part draws in `sheet.html`.
