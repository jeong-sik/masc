(test
 (name test_published_artifact)
 (modules test_published_artifact)
 (libraries masc masc.markup_document masc.agent_core.digest masc.sse_event masc_test_deps masc.server masc.auth masc.masc_core masc.masc_tool_blob_store
  masc.fs_compat masc.tool_types masc.masc_types
  alcotest bigstringaf eio eio_main eio.unix unix yojson httpun))

(test
 (name test_published_artifact_export)
 (modules test_published_artifact_export)
 (libraries masc masc.agent_core.digest masc.server masc.attachment_store masc.media_format masc.fs_compat masc.string_util
  alcotest eio eio_main yojson httpun))

(test
 (name test_artifact_foundation)
 (modules test_artifact_foundation)
 (libraries masc.artifact_foundation masc.markup_document masc.string_util alcotest))

(test
 (name test_published_artifact_share)
 (modules test_published_artifact_share)
 (libraries masc alcotest))

(test
 (name test_published_artifact_checks)
 (modules test_published_artifact_checks)
 (libraries masc masc.agent_core.digest masc.sse_event masc.masc_core masc.fs_compat
  alcotest eio eio_main eio.unix unix yojson))

(test
 (name test_artifact_drafts)
 (modules test_artifact_drafts)
 (libraries masc masc.draft_block masc.attachment_store masc.media_format masc.keeper_registry masc.masc_core masc.masc_random_id masc.fs_compat
  alcotest eio eio_main unix yojson zipc))

; Manual Test workflow suite=hwpx_draft_roundtrip. The driver builds the
; embedded document renderer, so only use it on a disposable hosted runner.
(executable
 (name hwpx_draft_roundtrip)
 (modules hwpx_draft_roundtrip)
 (libraries masc masc.server masc.artifact_foundation masc.agent_core.digest masc.attachment_store masc.media_format
  masc.fs_compat masc.agent_core.llm_provider masc_process base64 eio eio_main unix yojson))

(rule
 (alias runtest-hwpx_draft_roundtrip)
 (action
  (run python3 -I -B %{dep:hwpx_draft_roundtrip.py} %{exe:hwpx_draft_roundtrip.exe})))

(test
 (name test_artifact_discussion)
 (modules test_artifact_discussion)
 (libraries masc masc.draft_block masc.keeper_registry masc.masc_random_id
  alcotest yojson))

(test
 (name test_keeper_artifact_draft)
 (modules test_keeper_artifact_draft)
 (libraries masc masc.draft_block masc.attachment_store masc.keeper_registry masc.tool_types masc.masc_core masc.masc_types masc.masc_random_id masc.fs_compat
  masc.agent_core.digest masc.agent_core.llm_provider masc.string_util
  alcotest base64 eio eio_main unix yojson))

(test
 (name test_keeper_artifact_draft_bundle)
 (modules test_keeper_artifact_draft_bundle)
 (libraries masc masc_test_deps masc.masc_random_id masc.masc_process masc.masc_core masc.masc_types masc.masc_tool_blob_store
  alcotest eio eio_main unix yojson))
