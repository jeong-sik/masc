let () =
  (* Pin the prompt directory explicitly. Under dune the registry falls back to
     [DUNE_SOURCEROOT], but a test executable run directly has neither that
     variable nor a [config/prompts] under its cwd; the unified autonomous
     cycle then dies in setup with "missing prompt keeper.worldview", which
     reads like a lifecycle regression and has already been misattributed as
     one. Sibling keeper suites pin the same directory the same way. *)
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  (* A Keeper turn runs in the Keeper's own folder under the user config
     directory (Keeper_native_cwd). One throwaway folder serves the whole run,
     so the second turn of a test finds the folder of its first and resumes. *)
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Alcotest.run ~and_exit:false
    "keeper_claude_code_runtime"
    (List.concat
       [ Test_keeper_claude_code_runtime_inference.suites
       ; Test_keeper_claude_code_runtime_sessions.suites
       ; Test_keeper_claude_code_runtime_tools.suites
       ; Test_keeper_claude_code_runtime_refusals.suites
       ; Test_keeper_claude_code_runtime_login.suites
       ; Test_keeper_claude_code_runtime_writers.suites
       ; Test_keeper_claude_code_runtime_journals.suites
       ])
