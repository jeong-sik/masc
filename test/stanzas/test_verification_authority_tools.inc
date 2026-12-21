; The completion authority's lookup surface is confined to the
; producer under review, and every call resolves to a result or a stated error.

(test
 (name test_verification_authority_tools)
 (modules test_verification_authority_tools)
 (deps fixtures/verifier-image-lookup.png fixtures/verifier-video.mp4
  fixtures/verifier-booklet.pdf (source_tree %{workspace_root}/config/prompts)
  (env_var MASC_TEST_MEDIA_TOOLS))
 (libraries
  masc_test_deps
  ;; The producer runs on the remote_ssh profile: the fixture endpoint row is
  ;; rendered by the same encoder the strict decoder mirrors, and the fake
  ;; shim's result trailer by the same function the real shim uses, so a wire
  ;; change updates these fixtures or fails to compile.
  exec_ssh_protocol))
