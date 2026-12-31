(rule
 (alias runtest-test_document_renderer_setup_cli)
 (deps test_document_renderer_setup_cli.py ../bin/main_eio.exe)
 (action (run python3 %{dep:test_document_renderer_setup_cli.py} %{dep:../bin/main_eio.exe})))

(alias
 (name runtest)
 (deps (alias runtest-test_document_renderer_setup_cli)))
