(test
 (name test_document_renderer)
 (modules test_document_renderer)
 (deps ../assets/document-renderer/Dockerfile ../assets/document-renderer/hwpx_inline.py
  ../assets/document-renderer/worker.py)
 (libraries alcotest masc masc.agent_core.digest masc.attachment_store masc.fs_compat masc.media_format unix yojson zipc))
