(test
 (name test_document_renderer)
 (modules test_document_renderer)
 (deps ../assets/document-renderer/Dockerfile ../assets/document-renderer/hwpx_inline.py ../assets/document-renderer/hwpx_look.py
  ../assets/document-renderer/page_blocks.py ../assets/document-renderer/page_browser.py
  ../assets/document-renderer/page_export.py ../assets/document-renderer/page_letters.py
  ../assets/document-renderer/page_look.py ../assets/document-renderer/page_color.py
  ../assets/document-renderer/sheet_formula.py ../assets/document-renderer/slide_plan.py
  ../assets/document-renderer/slide_reference.py ../assets/document-renderer/word_reference.py
  ../assets/document-renderer/workbook.py ../assets/document-renderer/workbook_kept.py
  ../assets/document-renderer/worker.py
  ../dashboard/src/lib/artifact-masc-charts.ts
  fixtures/document_renderer/rhwp.hwp)
 (libraries alcotest eio eio_main ipaddr masc masc.agent_core.digest masc.attachment_store masc.fs_compat masc.masc_process
  masc.media_format unix yojson zipc))
