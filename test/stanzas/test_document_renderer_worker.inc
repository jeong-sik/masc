(rule
 (alias runtest-test_document_renderer_worker)
 (deps ../assets/document-renderer/worker.py ../assets/document-renderer/hwpx_inline.py ../assets/document-renderer/hwpx_look.py
  ../assets/document-renderer/page_blocks.py ../assets/document-renderer/page_browser.py
  ../assets/document-renderer/page_export.py ../assets/document-renderer/page_letters.py
  ../assets/document-renderer/page_look.py ../assets/document-renderer/page_color.py
  ../assets/document-renderer/sheet_formula.py ../assets/document-renderer/slide_plan.py
  ../assets/document-renderer/slide_reference.py ../assets/document-renderer/word_reference.py
  ../assets/document-renderer/workbook.py ../assets/document-renderer/workbook_kept.py)
 (action (run python3 -I -B %{dep:test_document_renderer_worker.py})))

(alias
 (name runtest)
 (deps (alias runtest-test_document_renderer_worker)))
