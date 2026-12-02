(test
 (name test_artifact_draft_routes)
 (modules test_artifact_draft_routes)
 (libraries masc masc.server masc.draft_block masc.attachment_store masc.media_format
  masc.keeper_registry masc.sse_event masc.masc_workspace masc.masc_random_id masc.fs_compat
  alcotest eio eio_main unix yojson zipc))
