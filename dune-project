(lang dune 3.22)

(using menhir 3.0)

(name masc)
(version 0.89.0)

; Local-sandbox-only: vendor/ocaml-msx carries a copy of the pinned
; ocaml-msx package so sandboxes whose opam switch lacks the pin can still
; build. Declaring the package here lets lib/msx_lane link
; ocaml-msx.msx from the vendored sources. Environments with the real pin
; installed find both the vendored and the pinned package at the same
; findlib names, so nothing changes for CI; the vendored directory stays
; uncommitted.
(package
 (name ocaml-msx)
 ; vendor/ is gitignored, so in every committed tree this package owns no
 ; stanzas. Without (allow_empty) the <pkg>.install validation that the
 ; default alias demands fails and plain `dune build` stops repo-wide,
 ; taking every public library and executable (browser_host included)
 ; out of the default build.
 (allow_empty))

; Format OCaml, and only OCaml. Nothing enforces formatting today:
; ocamlformat is disabled repo-wide (.ocamlformat) and the
; ocamlformat workflow this comment used to cite no longer exists. But
; `dune fmt` formats every language it knows, so it rewrote 18 dune files
; nobody checks, and the one blank line it added to lib/dune pushed the
; structure ratchet's then line-count metric past its baseline. The repo's
; own formatter broke the repo's own gate (#29253). That metric now counts
; library modules rather than file lines, but scoping formatting to OCaml
; alone is still what makes `dune fmt` safe to run.
(formatting
 (enabled_for ocaml))

(generate_opam_files true)
(implicit_transitive_deps false)
; A test or executable main module without an .mli gets an empty interface,
; so warnings 32 and 69 from the root dune file see it: a helper nothing
; calls, a test no suite lists and a field nothing reads stop the build
; there as they do in libraries (#52314).
(executables_implicit_empty_intf true)

(source
 (github jeong-sik/masc))

(authors "Jeongsik Yun")

(maintainers "Jeongsik Yun")

(license MIT)

(documentation https://github.com/jeong-sik/masc)

(package
 (name masc)
 (synopsis "Multi-Agent Shared Context MCP Server in OCaml")
 (description "Multi-Agent Shared Context: a harness for running several coding agents against one repository, with the shared workspace state served over MCP and a terminal UI")
 (depends
  (ocaml (= 5.5.2))
  ; [dune] dependency is implicit from [(lang dune 3.22)] above —
  ; declaring it again here makes the generated .opam emit
  ; [{>= "3.22" & >= "3.22"}] (audited continuous-loop iter #10).
  ; External dependencies (opam pin)
  (mcp_protocol (>= 1.3.0))
  (ws-direct-core (>= 0.2.0))
  (ws-direct-gluten (>= 0.2.0))
  (ws-direct-eio (>= 0.2.0))
  ; lib/msx_lane links ocaml-msx.msx. The generated masc.opam carried this
  ; dependency by hand while dune-project did not declare it, so every local
  ; `dune build` regenerated masc.opam without the line and left the worktree
  ; dirty -- and a run that nobody reverted took the dependency out (#34747).
  ; Path-pinned: `opam pin add ocaml-msx --kind=path <core repo>`, per bin/dune.
  ocaml-msx
  ; lib/dos_lane links ocaml-dos.dosmachine, the same way lib/msx_lane links
  ; the MSX core: a second machine keepers play on.
  ocaml-dos
  ; Native stdout colour capability detection links the system terminfo API.
  (conf-ncurses :build)
  ; Standard dependencies
  (cmarkit (= 0.4.0))
  (re (>= 1.10))
  (ptime (>= 1.2))
  ; Check the shadow log's JSON string syntax and UTF-8 before decoding
  ; whole seconds as integers. Already pinned in masc.opam.locked.
  (jsonm (and (>= 1.0.2) (< 2.0)))
  zarith
  fmt
  fpath
  ; Upper bound, not just a floor. yojson 3.0 landed through a floor-only
  ; constraint on a cache miss and broke every build on main (#28327); the
  ; repair raised the floor and left 3 -> 4 open (#28543). --locked pins the
  ; exact version now, so this is the answer for anything that resolves
  ; without the lock.
  (yojson
   (and
    (>= 3.0)
    (< 4.0)))
  ; Upper bound, for the same reason as yojson's. otoml 2.0.0 reached the
  ; Linux release build on 2026-12-11: the builder image's opam (2.1) does not
  ; apply masc.opam.locked to `opam install ./masc.opam --locked`, so the
  ; solver took the newest version a floor-only constraint allows, and a
  ; second `masc voice-local-setup --voice` appended a duplicate endpoint
  ; instead of editing the one already there (v0.83.58 candidate 55d4c7c224,
  ; RC 48725094659). This bound stays until that second call is shown to edit
  ; in place on 2.x.
  (otoml
   (and
    (>= 1.0)
    (< 2.0.0)))
  (yaml (= 3.2.0))
  (graphql (>= 0.14.0))
  (graphql_parser (>= 0.14.0))
  (cmdliner (>= 1.1))
  (base64 (>= 3.1.0))
  (http (>= 6.0.0))
  gluten
  (cohttp (>= 5.0))
  (cohttp-eio (>= 6.0))
  ; Pooled keep-alive HTTP transport. piaf provides
  ; per-endpoint persistent client (Client.t) + h1/h2 + Eio integration;
  ; multi-host pool layer (Host_key map, idle eviction, TLS cache) is
  ; built on top in lib/masc_http_client/pool.ml.  macOS install needs
  ; brew openssl@3 + CPATH=/opt/homebrew/opt/openssl@3/include
  ; LIBRARY_PATH=/opt/homebrew/opt/openssl@3/lib environment overrides
  ; (upstream piaf 0.2.0 missing conf-libssl dependency on macOS arm64).
  (piaf (= 0.2.0))
  (eio-ssl (>= 0.3.0))
  ;; Agent execution is built from packages/agent_core in this repository.
  ;; It is a private MASC library, not an independently versioned package.
  angstrom
  (uri (>= 4.4))
  ; 2.1.5 is the floor for the HTTPS listener. Before 2.1.4 a ClientHello with
  ; two SupportedVersion extensions raised Invalid_argument instead of failing
  ; the handshake (ocaml-tls #531). Before 2.1.5 each TLS 1.3 key update a
  ; peer sent added a session to a list the connection kept (#540), and data
  ; that ended on a 2^14 boundary was followed by an empty record (#539).
  (tls (>= 2.1.5))
  (tls-eio (>= 2.1.5))
  (domain-name (>= 0.4))
  (ipaddr (>= 5.6))
  (ca-certs (>= 0.2))
  (ppx_deriving_yojson (>= 3.6))
  (ppx_enumerate (>= v0.17.0))
  (ppx_inline_test (>= v0.17.0))
  (ppx_deriving (>= 5.2))
  (ppxlib (>= 0.30))
  (dune-build-info (>= 3.22))
  (sqlite3 (>= 5.4.2))
  ; 2.4.1 is the floor for the mirage-crypto family. Before 2.4.0 the NIST
  ; curves read their precomputed tables at secret-dependent offsets
  ; (OSEC-2026-17), and the HTTPS listener signs every TLS 1.3 handshake with
  ; its default self-signed P-256 key. 2.2.0 and 2.3.0 fixed OSEC-2026-12 (AEAD plaintext before the
  ; tag check), -13 and -15 (ECDSA public keys) and -14 (RSA Invalid_argument).
  ; masc calls Mirage_crypto_ec for Web Push (lib/web_push: P-256 key exchange
  ; and ES256 signatures). tls does for key exchange and x509 for signatures
  ; too. The four packages pin one another at {=version}.
  (mirage-crypto (>= 2.4.1))
  (mirage-crypto-rng (>= 2.4.1))
  (mirage-crypto-pk (>= 2.4.1))
  (mirage-crypto-ec (>= 2.4.1))
  (kdf (>= 1.0.0))
  ; tls 2.1.4 and later need x509 1.2.0. Its CN constructor takes a
  ; Common_name.t where 1.1.1 and earlier took a string, so the sources that
  ; build a name (lib/server/server_tls_material.ml) compile against 1.2 only.
  (x509 (>= 1.2))
  ; Upper bound, not just a floor. jose is below 1.0, so a minor release may
  ; change what lib/auth/oidc_id_token_signature.ml matches on. It verifies
  ; the RS256 signature of an OIDC ID token against the provider's JWKS.
  (jose (and (>= 0.11.0) (< 0.12.0)))
  (integers (>= 0.7))
  (zstd (>= 0.4))
  (decompress (>= 1.5.3))
  (checkseum (>= 0.5.2))
  (httpun (>= 0.2))
  (httpun-eio (>= 0.2))
  (httpun-ws (= 0.2.0))
  (bigstringaf (>= 0.10))
  (eio (>= 1.0))
  (eio_main (>= 1.0))
  (eio_posix (>= 0.16))
  ; Before 6.3.0, filter_map, reverse tail and cuts, and find/find_sub on a
  ; view with an offset returned bytes from the wrong place (OSEC-2026-20).
  (cstruct (>= 6.3.0))
  (digestif (>= 1.1))
  (eqaf (>= 0.10))
  optint
  (pbrt (and (>= 3.0) (< 4.0)))
  (h2 (>= 0.13))
  (h2-eio (>= 0.13))
  (alcotest (and :with-test (>= 1.6)))
  (astring :with-test)
  (gluten-eio :with-test)
  (httpun-types :with-test)
  (qcheck-core (and :with-test (>= 0.21)))
  (qcheck-alcotest (and :with-test (>= 0.21)))
  (bisect_ppx (and :with-test (>= 2.8)))
  (mtime (>= 2.0))
  (markup (>= 1.0.3))
  ; Document package identification (lib/media_format) reads ZIP central
  ; directories and expands at most four small parts, read as XML by xmlm.
  (zipc (= 0.2.0))
  (xmlm (= 1.4.0))
  (uutf (>= 1.0.0))
  (uucp (>= 17.0.0))
  (uunf (>= 17.0.0))
  (uuseg (>= 17.0.0))
  (uuidm (>= 0.9.10))
  ; Terminal emulator (matrix.vte) that reads a PTY login's output into
  ; the screen the TUI and dashboard draw. 0.x may change its API.
  (matrix (and (>= 0.2.0) (< 0.3.0)))
  ; Typed SSE event library (lib/sse_event/).
  ; atdgen runs at build-time (codegen for sse_event.atd →
  ; sse_event_{t,j}.{ml,mli}); atdgen-runtime is linked into the
  ; generated _j module.  The typed SSE library is production-required.
  (atdgen (and :build (>= 4.2.0)))
  (atdgen-runtime (>= 4.2.0))
  ; The page's audio thread runs the proved music rules as JavaScript
  ; (tools/music-rules).
  (js_of_ocaml-compiler (and :build (>= 6.4)))
  ; tools/atd-native-gen reads keeper_chat_wire.atd with the atd library
  ; and writes the native clients' wire types under apps/ (Swift and Kotlin).
  ; Build-time only; the drift rule runs in @check.
  (atd (and :build (>= 4.2.0)))
  ; OpenTelemetry observability + OTLP exporter.  MASC consumes the
  ; [opentelemetry.client] findlib library exposed by 0.13; newer package
  ; families use a different public library layout.
  (opentelemetry (= 0.13))
  ambient-context
  (ambient-context-eio (>= 0.2))
  ; Build-time embedder for default config seeds (init subcommand)
  (crunch (and :build (>= 4.0)))))
 
; Formatting

; The Linux Keeper chat app (docs/rfc/RFC-native-keeper-chat-clients.md D6).
; Only this package needs GTK. lablgtk3 comes from the jeong-sik/lablgtk fork
; that masc-desktop.opam.template pins, and apps/linux builds only with
; MASC_DESKTOP=on, which the template sets for opam. Every other build skips
; it, so (allow_empty) keeps its empty .install valid. Its version is its own
; (the Apple app is 0.1.0 too), so scripts/bump-version.sh, which rewrites
; masc.opam on a release, leaves masc-desktop.opam alone.
(package
 (name masc-desktop)
 (synopsis "Linux desktop app for chatting with masc Keepers (GTK3)")
 (description
  "A GTK3 window for a masc server's Keeper chat. It builds only with MASC_DESKTOP=on, which its opam file sets.")
 (allow_empty)
 (version 0.1.0)
 (depends
  (lablgtk3 (= 3.1.5))
  ; apps/linux/chat reads the chat wire with the types atdgen writes from
  ; lib/keeper_chat_wire/keeper_chat_wire.atd. Bounds as masc's above.
  (yojson
   (and
    (>= 3.0)
    (< 4.0)))
  (atdgen (and :build (>= 4.2.0)))
  (atdgen-runtime (>= 4.2.0))
  ; tools/atd-native-gen lists the ATD's open wire names for apps/linux/chat.
  (atd (and :build (>= 4.2.0)))
  ; apps/linux/net posts chat/stream with piaf on Eio, as the TUI does.
  (piaf (= 0.2.0))
  (eio (>= 1.0))
  (uri (>= 4.4))
  ; Eio_posix runs the worker domain, as masc settles on one backend
  ; (docs/rfc/RFC-a-fiber-that-suspends-while-holding-an-os-mutex-fails-at-unlock.md
  ; D6). piaf still pulls in eio_main.
  (eio_posix (>= 1.0))
  ; The stall watch reads a monotonic clock (apps/linux/session).
  (mtime (>= 2.0))
  (alcotest (and :with-test (>= 1.6)))
  (cstruct (and :with-test (>= 6.3.0)))))
