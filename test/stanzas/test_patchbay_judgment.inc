; A patch's judge, asked about one tool call: the models its order gives, what
; each of them is told, and what their answers come to. The prompt is the one in
; config/prompts, read through DUNE_SOURCEROOT, so that directory is a
; dependency. A provider on loopback and a stand-in for the official client
; answer. Real files in a temporary directory.

(test
 (name test_patchbay_judgment)
 (modules test_patchbay_judgment)
 (deps (source_tree %{workspace_root}/config/prompts))
 (libraries
  alcotest
  cohttp
  eio
  eio_main
  exact_output_fixture
  masc
  masc_test_deps
  masc.outside_text_laws
  masc.patch_walk_laws
  masc.patch_walk_store
  masc.patchbay
  masc.patchbay_stage
  masc.runtime
  masc.tool_cable_laws))
