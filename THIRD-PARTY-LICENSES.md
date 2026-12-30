# Third-party notices

MASC source code is MIT-licensed. The bundled fonts retain their SIL Open Font
License 1.1 and copyright notices. Complete upstream notice wording ships
beside the font files in the dashboard public assets; Vite copies that directory
into the dashboard release bundle.

| Font family | Bundled notice | Upstream |
|---|---|---|
| JetBrains Mono | [OFL](dashboard/public/assets/fonts/JetBrainsMono-OFL.txt) | [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) |

The notices come from Google Fonts `ofl/<family>/OFL.txt`, checked against
copyright metadata in the bundled fonts on 2026-09-08, with trailing whitespace
normalized. Font subset filenames
and CSS weights do not change their license.

## Radio listener receipts

The radio package carries the browser sources of
[js-sha256 1.1.0](https://github.com/emn178/js-sha256/tree/0f3bc529d45a5b9580462506f4bdd5d3eb84942e)
under the MIT license. Each file includes the upstream license and copyright
notice. The receiver loads these modules from its own origin for ordinary HTTP.

| Upstream file | Receiver file | Upstream SHA-256 |
| --- | --- | --- |
| `src/core.mjs` | `addons/radio/site/sha256.mjs` | `73aa46b6f06b1f853bd82bcb86fe96988691400efacdfae7d9a36f2e86fe7007` |
| `src/shared.mjs` | `addons/radio/site/sha256_shared.mjs` | `36256ae7eba2517e1271789bb978ec19b3e47ec8b3bec1a8b7398122957a1b4d` |

The files match the published sources apart from the notice headers and the
relative import of `sha256_shared.mjs` in `sha256.mjs`.

## Statically linked OCaml libraries

The server, TUI and companion executables of a release link the OCaml runtime,
its standard library and opam packages statically. Each
`masc-runtime-<platform>.tar.gz` carries their notice files under
`licenses/ocaml/<package>/`, copied byte for byte from the top of its exact
source and from the files the package installed in the opam switch's doc
directory. A notice deeper in the source ships when it covers code vendored
into a linked library, such as libyaml in `yaml`. `licenses/ocaml/packages.json`
records each package's version, pinned commit, the SHA-256 of each file, where
it came from, and the nested notices left out with the reason.

`scripts/collect-ocaml-notices.py` takes the package set from dune's link rule
for each of those executables, so the set follows the build without a
hand-kept list. A linked package without a notice file stops the release, and
so does a nested notice that its `NESTED_NOTICES` table neither ships nor
excludes. The exceptions are the exact versions named in that script's
`NO_UPSTREAM_NOTICE`, whose upstream source has no such file; `packages.json`
lists them with that reason and no file.

## Music Studio

masc carries the page and the programs of Music Studio in its `music-studio`
package. They hold code of alphaTab 1.9.0 (MPL-2.0,
[source](https://github.com/CoderLine/alphaTab/tree/v1.9.0)),
fflate 0.8.4 (MIT, [source](https://github.com/101arrowz/fflate)) and other npm packages
under the MIT and ISC licences. `scripts/build-music-studio.sh` writes the name,
version, licence and notice of each package that is in them to
`studio/LICENSES.txt`, and every install puts that file in the package folder.

## Design Studio

masc carries the program that draws in its `design-studio` package. It holds
code of npm packages under the MIT and BSD-2-Clause licences. One of them,
harfbuzzjs 1.6.4, brings the font cutter of HarfBuzz 15.0.0, which has a licence
of its own, called "Old MIT"
([source](https://github.com/harfbuzz/harfbuzz/tree/15.0.0)).
`scripts/build-design-studio.sh` writes the name, version, licence and notice of
each package that is in it, and the notice of HarfBuzz, to
`engine/LICENSES.txt`, and every install puts that file in the package folder.
Fonts are not carried: the program fetches those that a page names from Google
Fonts to the machine that draws.

## masc-browser

`masc-browser`, the browser that masc runs itself, holds playwright-core 1.66.1
(Apache-2.0, [source](https://github.com/microsoft/playwright/tree/v1.66.1)) and
the npm packages that it brings. `scripts/build-masc-browser.sh` writes their
names, versions, licences and notices at the end of the program. Chromium is not
carried: the program starts the one that the machine has.

## alphaTex terminal companion

`scripts/install-alphatex.sh` installs locked npm packages with their notices:
alphaTab 1.9.0 (MPL-2.0), alphaSkia 3.5.147 and its native platform libraries
(BSD-3-Clause), and alphaTab's Bravura font (SIL OFL-1.1). The optional default
Sonivox SoundFont retains `@coderline/alphatab/dist/soundfont/LICENSE`.
The official-source test examples in `tools/alphatex/test/upstream.test.mjs`
are attributed to the alphaTab v1.8.4 source (MPL-2.0).

On Linux the companion's recording, playback and MIDI programs come in
`masc-alphatex-programs-linux-<arch>.tar.gz`. Beside them, `lib/` holds the
unmodified [Swift](https://www.swift.org) 6.4.4 runtime libraries that they load,
under the Apache License 2.0 with the Runtime Library Exception
(`SWIFT-LICENSE.txt`). One of these, `lib_FoundationICU.so`, contains
[ICU](https://icu.unicode.org) under the Unicode License V3 (`ICU-LICENSE.txt`).

## Dashboard icon shapes

`dashboard/src/shell/lane-addon-category-glyph-paths.ts` holds seven icon shapes copied from
[Lucide](https://github.com/lucide-icons/lucide) 1.14.0 (ISC, Copyright (c) 2026 Lucide Icons and
Contributors). The file carries the ISC notice; none of the seven is among the Lucide icons derived from
Feather.

## Letters of older page encodings

The `.txt` files of `lib/page_encoding` hold the letters of EUC-KR, GBK, Big5, Shift_JIS and the encodings of
one byte a letter, with their names. They are the index files of the
[Encoding Standard](https://encoding.spec.whatwg.org/) of 2024-09-18, laid out by byte. Copyright © WHATWG
(Apple, Google, Mozilla, Microsoft). In source code they are under the BSD 3-Clause License, which is in
[WHATWG-LICENSE](lib/page_encoding/WHATWG-LICENSE).

## Bundled Skill files

Built-in Skills ship inside the binary and are installed into a workspace's Skill
source. A file adapted from another project carries its notice in the same package.

| File | Notice | Upstream |
|---|---|---|
| `skills/root-cause-first/references/root-cause-tracing.md` | [MIT](skills/root-cause-first/references/superpowers-LICENSE.txt), Copyright (c) 2025 Jesse Vincent | [obra/superpowers](https://github.com/obra/superpowers) `skills/systematic-debugging/root-cause-tracing.md` |
