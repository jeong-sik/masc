(rule
 (alias runtest-test_document_renderer_worker)
 (deps ../assets/document-renderer/worker.py ../assets/document-renderer/hwpx_inline.py)
 (action (run python3 -I -B %{dep:test_document_renderer_worker.py})))

(alias
 (name runtest)
 (deps (alias runtest-test_document_renderer_worker)))
