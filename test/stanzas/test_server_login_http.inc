; The login routes over the server's HTTP/1 router (plan C3-8c): a browser's
; requests as bytes to a router holding Server_login_http's routes over a zone
; on real files. The test plays GitHub through the routes' transport functions;
; no network. It checks the cookies, the origin, the form, the query and the
; body bound the server reads, what it writes (two set-cookie lines, the
; content length), the route table, and the query credential check of
; Server_auth. The MCP endpoint of a person (plan S1b-1a) is driven the same
; way, with a PAT and with a browser session.
;
; There is no (action ...) field, so the targeted CI runner builds the
; executable before the suite starts and only the run is under the timeout.

(test
 (name test_server_login_http)
 (modules
   test_server_login_http
   test_server_login_http_access
   test_server_login_http_browser
   test_server_login_http_fixture
   test_server_login_http_keys
   test_server_login_http_mcp
   test_server_login_http_patch_plan
   test_server_login_http_patch_rehearsal
   test_server_login_http_patch_samples
   test_server_login_http_world_reviews
   test_server_login_http_observers)
 (deps (source_tree %{workspace_root}/config/prompts)
       (source_tree fixtures/patch_assistant_eval) (source_tree fixtures/patch_assistant_edits))
 (libraries masc_test_deps account_page_reading test_runtime_codex_app_server_fixture patch_assistant_cases
   masc.build_version masc.goal_measure masc.markup_document masc.masc_schedule masc.mcp_transport_protocol masc.patchbay masc.patchbay_stage masc.sse_wire digestif ptime))
