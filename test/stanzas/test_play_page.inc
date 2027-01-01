; Through the real router: the
; play page is public and self-contained, and the seat names the bearer,
; the DOS controller and whom it can be handed to.

(test
 (name test_play_page)
 (modules test_play_page)
 ; The route embeds the markup, style and script assembled in lib/server.
 (deps (source_tree %{workspace_root}/config/prompts)
       (source_tree ../assets/play)
       ../dashboard/src/lib/play-room-receipt.mjs
       ../dashboard/src/lib/sse-wire.mjs)
 (action (run %{test}))
 (libraries machine_worker_fixture masc.machine_configuration masc_test_deps alcotest yojson h2 bigstringaf unix eio eio_main masc.masc_core masc.dos_lane masc.server))

(rule
 (alias runtest-test_play_page_client)
 ; The build joins the parts; they are named so that a change to one runs this.
 (deps (:cases (glob_files play_page/*.test.cjs)) play_page/fixture.cjs
       ../dashboard/src/lib/play-room-receipt.mjs
       ../dashboard/src/lib/sse-wire.mjs
       ../lib/server/play-client.mjs (glob_files ../assets/play/*.mjs))
 (action (run node --test %{cases})))

(alias
 (name runtest)
 (deps (alias runtest-test_play_page_client)))
