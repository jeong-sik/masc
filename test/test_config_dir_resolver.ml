module Lib = Masc

open Alcotest

(* [Sys.is_directory] stats through a link, so a directory alias is walked into
   and then fails [Unix.rmdir] with ENOTDIR; a dangling link reads false from
   [Sys.file_exists] and is skipped, leaving the parent non-empty (#26648). Ask
   [Unix.lstat] instead: descend only a real directory, and give every other
   entry back its own link with [Sys.remove]. *)
let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
    Unix.rmdir path
  | _ -> Sys.remove path

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)

let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/" then ()
  else if Sys.file_exists dir then ()
  else begin
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755
  end

let write_file path content =
  let oc = open_out path in
  output_string oc content;
  close_out oc

let with_env name value f =
  let saved = Sys.getenv_opt name in
  (match value with
   | Some v -> Unix.putenv name v
   | None -> Unix.putenv name "");
  Fun.protect
    ~finally:(fun () ->
      match saved with
      | Some prior -> Unix.putenv name prior
      | None -> Unix.putenv name "")
    f

let make_config_root root =
  let config = Filename.concat root "config" in
  mkdir_p (Filename.concat config "prompts");
  mkdir_p (Filename.concat config "keepers");
  write_file (Filename.concat config "runtime.toml") "";
  config

let make_toml_only_config_root root =
  let config = Filename.concat root "config" in
  mkdir_p config;
  write_file
    (Filename.concat config "runtime.toml")
    {|
[providers.ollama]
display-name = "Ollama Local"
protocol = "ollama-http"
endpoint = "http://localhost:11434"

[models.qwen]
api-name = "qwen3.5:35b-a3b-nvfp4"
max-context = 128000
tools-support = true
streaming = true

[ollama.qwen]
is-default = true
max-concurrent = 1

[runtime.primary]
members = ["ollama.qwen"]
strategy = "failover"

[runtime.primary]
tiers = ["primary"]
strategy = "priority_tier"
fallback = true

[routes.keeper_turn]
target = "runtime.primary"
|};
  config

let make_inputs ?env_base_path ?env_config_dir
    ?(cwd = "/tmp/cwd") ?(executable_name = "/tmp/bin/masc") () =
  Config_dir_resolver.
    {
      cwd;
      executable_name;
      env_base_path;
      env_config_dir;
    }

let test_sanitize_inherited_test_env_opt_drops_captured_parent_shell_value () =
  let actual =
    Config_dir_resolver.sanitize_inherited_test_env_opt
      ~running_under_test_executable:true ~allow_inherited:false
      ~initial:(Some "/tmp/captured-shell/masc/config")
      ~current:(Some "/tmp/captured-shell/masc/config")
  in
  check (option string) "same captured parent-shell value ignored" None actual

let test_sanitize_inherited_test_env_opt_keeps_runtime_override () =
  let actual =
    Config_dir_resolver.sanitize_inherited_test_env_opt
      ~running_under_test_executable:true ~allow_inherited:false
      ~initial:(Some "/tmp/captured-shell/masc/config")
      ~current:(Some "/tmp/test-config-root")
  in
  check (option string) "runtime override preserved"
    (Some "/tmp/test-config-root") actual

let test_sanitize_inherited_test_base_path_opt_drops_captured_home_path () =
  let actual =
    Config_dir_resolver.sanitize_inherited_test_base_path_opt
      ~running_under_test_executable:true ~allow_inherited:false
      ~initial:(Some "/tmp/captured-home/ws")
      ~current:(Some "/tmp/captured-home/ws")
      ~home:(Some "/tmp/captured-home/ws")
  in
  check (option string) "same captured MASC_BASE_PATH ignored" None actual

let test_sanitize_inherited_test_base_path_opt_keeps_sibling_prefix_path () =
  let actual =
    Config_dir_resolver.sanitize_inherited_test_base_path_opt
      ~running_under_test_executable:true ~allow_inherited:false
      ~initial:(Some "/tmp/captured-home/ws2")
      ~current:(Some "/tmp/captured-home/ws2")
      ~home:(Some "/tmp/captured-home/ws")
  in
  check (option string) "sibling path preserved"
    (Some "/tmp/captured-home/ws2") actual

let test_sanitize_inherited_test_base_path_opt_keeps_process_temp_path () =
  let actual =
    Config_dir_resolver.sanitize_inherited_test_base_path_opt
      ~running_under_test_executable:true ~allow_inherited:false
      ~initial:(Some "/tmp/test-agent_core-worker-base")
      ~current:(Some "/tmp/test-agent_core-worker-base")
      ~home:(Some "/tmp/captured-home/ws")
  in
  check (option string) "process temp base preserved"
    (Some "/tmp/test-agent_core-worker-base") actual

let test_sanitize_inherited_test_env_opt_keeps_value_with_opt_in () =
  let actual =
    Config_dir_resolver.sanitize_inherited_test_env_opt
      ~running_under_test_executable:true ~allow_inherited:true
      ~initial:(Some "/tmp/captured-shell/masc/config")
      ~current:(Some "/tmp/captured-shell/masc/config")
  in
  check (option string) "opt-in preserves config-path override"
    (Some "/tmp/captured-shell/masc/config") actual

let test_inputs_from_env_honors_config_path_override_opt_in () =
  with_temp_dir "config-dir-inputs-env-config" @@ fun root ->
  let config = make_config_root root in
  with_env "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" (Some "true") @@ fun () ->
  with_env "MASC_CONFIG_DIR" (Some config) @@ fun () ->
  let inputs = Config_dir_resolver.inputs_from_env () in
  check (option string) "inputs preserve config env" (Some config)
    inputs.env_config_dir;
  let resolution = Config_dir_resolver.resolve_with inputs in
  check string "root source" "env"
    (Config_dir_resolver.source_to_string resolution.config_root.source)

let test_inputs_from_env_honors_base_path_override_opt_in () =
  with_temp_dir "config-dir-inputs-env-base" @@ fun root ->
  let base = Filename.concat root "base" in
  let _config = make_config_root (Filename.concat base Common.masc_dirname) in
  with_env "MASC_CONFIG_DIR" None @@ fun () ->
  with_env "MASC_BASE_PATH" (Some base) @@ fun () ->
  let inputs = Config_dir_resolver.inputs_from_env () in
  check (option string) "inputs preserve base env" (Some base)
    inputs.env_base_path;
  let resolution = Config_dir_resolver.resolve_with inputs in
  check string "root source" "local_masc"
    (Config_dir_resolver.source_to_string resolution.config_root.source)

let test_inputs_from_env_survives_deleted_cwd () =
  with_temp_dir "config-dir-deleted-cwd" @@ fun root ->
  let parent = Filename.concat root "parent" in
  let doomed = Filename.concat parent "doomed" in
  let base = Filename.concat root "base" in
  Unix.mkdir parent 0o755;
  Unix.mkdir doomed 0o755;
  let _config = make_config_root (Filename.concat base Common.masc_dirname) in
  with_env "MASC_CONFIG_DIR" None @@ fun () ->
  with_env "MASC_BASE_PATH" (Some base) @@ fun () ->
  let saved_cwd = Sys.getcwd () in
  Unix.chdir doomed;
  Fun.protect
    ~finally:(fun () ->
      Unix.chdir saved_cwd;
      Config_dir_resolver.reset ())
    (fun () ->
      Unix.rmdir doomed;
      let inputs = Config_dir_resolver.inputs_from_env () in
      check string "deleted cwd falls back to base path" base inputs.cwd;
      let resolution = Config_dir_resolver.resolve_with inputs in
      check string "root source" "local_masc"
        (Config_dir_resolver.source_to_string resolution.config_root.source))

let test_normalize_masc_base_path_input_canonicalizes_explicit_path () =
  let actual =
    Env_config_core.normalize_masc_base_path_input
      "/tmp/synthetic-masc-base/././/.masc//"
  in
  check string "canonical explicit base path" "/tmp/synthetic-masc-base" actual

let test_normalize_path_lexically_normal_paths () =
  List.iter
    (fun path ->
      check string path path (Env_config_core.normalize_path_lexically path))
    [ "/"; "alpha"; "alpha/beta"; "/alpha/beta";
      "/.config/.../..suffix/part.."; "/설정/keepér/파일.md";
      "~someone/docs"; "alpha\\beta" ]

let test_normalize_path_lexically_special_components () =
  List.iter
    (fun (path, expected) ->
      check string (Printf.sprintf "%S" path) expected
        (Env_config_core.normalize_path_lexically path))
    [ "", ""; " \t\r\n", ""; " /// ", "/";
      "/alpha//beta/", "/alpha/beta";
      "/alpha/./beta", "/alpha/beta";
      "/alpha/beta/../gamma", "/alpha/gamma";
      "/../../alpha", "/alpha";
      "alpha/../../beta", "../beta";
      "../..", "../.."; "../../..", "../../..";
      "../alpha/../../beta", "../../beta";
      "alpha/../../../beta", "../../beta";
      "./", "."; "alpha/.", "alpha"; "alpha/..", ".";
      " alpha beta / gamma ", "alpha beta / gamma" ]

let test_normalize_masc_base_path_input_strips_one_masc_component () =
  List.iter
    (fun (path, expected) ->
      check string path expected
        (Env_config_core.normalize_masc_base_path_input path))
    [ ".masc", "."; "/.masc", "/";
      "project/.masc", "project";
      "project/.masc/.masc", "project/.masc";
      "project/.masc/child", "project/.masc/child";
      "project/.masc-suffix", "project/.masc-suffix" ]

let test_relative_parent_paths_preserve_filesystem_targets () =
  with_temp_dir "config-relative-parent-target" @@ fun root ->
  let cwd = Filename.concat root "first/second" in
  let workspace = Filename.concat root "shared" in
  List.iter mkdir_p
    [ cwd; Filename.concat cwd "nested"; Filename.concat cwd "shared";
      Filename.concat workspace ".masc" ];
  List.iter
    (fun path ->
      let original = Unix.realpath (Filename.concat cwd path) in
      let normalized = Env_config_core.normalize_path_lexically path in
      check string path original (Unix.realpath (Filename.concat cwd normalized)))
    [ "../.."; "../../shared"; "nested/../../../shared" ];
  let base = Env_config_core.normalize_masc_base_path_input "../../shared/.masc" in
  check string "terminal .masc keeps the original workspace"
    (Unix.realpath workspace) (Unix.realpath (Filename.concat cwd base))

let test_env_override_valid () =
  with_temp_dir "config-dir-env" @@ fun root ->
  let config = make_config_root root in
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~env_config_dir:config ())
  in
  check string "status" "ready"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "env"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check bool "prompts exists" true resolution.prompts.exists

let test_env_override_valid_with_toml_only_root () =
  with_temp_dir "config-dir-env-toml" @@ fun root ->
  let config = make_toml_only_config_root root in
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~env_config_dir:config ())
  in
  check string "status" "warn"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "env"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check bool "prompts absent in toml-only root" false resolution.prompts.exists

let test_env_override_invalid_no_fallback () =
  let invalid = "/tmp/definitely-missing-masc-config-dir" in
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~env_config_dir:invalid ~cwd:"/tmp/other"
         ~executable_name:"/tmp/other/bin/masc" ())
  in
  check string "status" "invalid_env"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "invalid_env"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check bool "warnings present" true (resolution.warnings <> [])

let test_cwd_config_is_seed_only_not_fallback () =
  with_temp_dir "config-dir-cwd" @@ fun cwd ->
  let _config = make_config_root cwd in
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~cwd ~executable_name:"/tmp/nonexistent-masc" ())
  in
  check string "status" "missing"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "missing"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check bool "warnings present" true (resolution.warnings <> [])

let test_cwd_config_remains_seed_only () =
  with_temp_dir "config-dir-cwd-seed-only" @@ fun cwd ->
  let _config = make_config_root cwd in
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~cwd ~executable_name:"/tmp/nonexistent-masc" ())
  in
  check string "status" "missing"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "missing"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check bool "keepers hidden because repo config is not active"
    false resolution.keepers.exists

let test_executable_relative_config_is_seed_only_not_fallback () =
  with_temp_dir "config-dir-exe" @@ fun root ->
  let repo = Filename.concat root "repo" in
  let _config = make_config_root repo in
  let bin_dir = Filename.concat repo "bin" in
  mkdir_p bin_dir;
  let executable_name = Filename.concat bin_dir "masc" in
  write_file executable_name "#!/bin/sh\n";
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~cwd:"/tmp/nonexistent-cwd" ~executable_name ())
  in
  check string "status" "missing"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "missing"
    (Config_dir_resolver.source_to_string resolution.config_root.source)

let test_external_config_is_not_a_fallback () =
  with_temp_dir "config-dir-external" @@ fun external_root ->
  let external_config_root = Filename.concat external_root Common.masc_dirname in
  ignore (make_config_root external_config_root);
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~cwd:"/tmp/missing-cwd"
         ~executable_name:"/tmp/nonexistent-masc" ())
  in
  check string "status" "missing"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "missing"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check bool "prompts hidden" false resolution.prompts.exists

let test_local_masc_fallback_ignores_external_config () =
  with_temp_dir "config-dir-local" @@ fun root ->
  let target = Filename.concat root "target" in
  let local_config = make_config_root (Filename.concat target Common.masc_dirname) in
  let external_root = Filename.concat root "external" in
  ignore (make_config_root (Filename.concat external_root Common.masc_dirname));
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~cwd:root ~env_base_path:target
         ~executable_name:"/tmp/nonexistent-masc" ())
  in
  check string "status" "ready"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "local_masc"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check string "root path" local_config resolution.config_root.path

let test_local_masc_fallback_collapses_explicit_masc_dir () =
  with_temp_dir "config-dir-local-masc" @@ fun root ->
  let target = Filename.concat root "target" in
  let local_config = make_config_root (Filename.concat target Common.masc_dirname) in
  let resolution =
    Config_dir_resolver.resolve_with
      (make_inputs ~cwd:root
         ~env_base_path:(Filename.concat target Common.masc_dirname)
         ~executable_name:"/tmp/nonexistent-masc" ())
  in
  check string "status" "ready"
    (Config_dir_resolver.status_to_string resolution.status);
  check string "root source" "local_masc"
    (Config_dir_resolver.source_to_string resolution.config_root.source);
  check string "root path" local_config resolution.config_root.path

(* .masc/<sub> sub-directory accessors. The accessors derive
   layout from [base_path] without filesystem access, so we only check
   the constructed paths. *)

let test_rfc0121_masc_root () =
  check string "masc_root concats .masc"
    "/x/.masc"
    (Config_dir_resolver.masc_root ~base_path:"/x")

let test_rfc0121_auth_dir () =
  check string "auth_dir under .masc"
    "/x/.masc/auth"
    (Config_dir_resolver.auth_dir ~base_path:"/x")

let test_rfc0121_credentials_dir () =
  check string "credentials_dir under .masc"
    "/x/.masc/credentials"
    (Config_dir_resolver.credentials_dir ~base_path:"/x")

let test_rfc0121_repos_dir () =
  check string "repos under .masc"
    "/x/.masc/repos"
    (Config_dir_resolver.repos_dir ~base_path:"/x")

let test_rfc0121_tmp_dir () =
  check string "tmp under .masc"
    "/x/.masc/tmp"
    (Config_dir_resolver.tmp_dir ~base_path:"/x")

let test_rfc0121_locks_dir () =
  check string "locks under .masc"
    "/x/.masc/locks"
    (Config_dir_resolver.locks_dir ~base_path:"/x")

let test_wiki_dir () =
  check string "wiki under .masc"
    "/x/.masc/wiki"
    (Config_dir_resolver.wiki_dir ~base_path:"/x")

let test_event_queue_bulk_backups_dir () =
  check string "bulk backups under .masc"
    "/x/.masc/event-queue-bulk-backups"
    (Config_dir_resolver.event_queue_bulk_backups_dir ~base_path:"/x")

let test_rfc0121_repositories_toml () =
  check string "repositories.toml under .masc/config"
    "/x/.masc/config/repositories.toml"
    (Config_dir_resolver.repositories_toml_path ~base_path:"/x")

let test_runtime_toml_path_uses_explicit_base_path () =
  with_env "MASC_CONFIG_DIR" None (fun () ->
    check string "runtime.toml under explicit workspace config root"
      "/x/.masc/config/runtime.toml"
      (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:"/x"))

(* #53090: the server reads a Keeper declaration from the config root the
   workspace resolves to, so MASC_CONFIG_DIR moves it. Setup reads and
   writes imp in the workspace's own root, the one it starts its server
   with, and that path does not move. *)
let test_keeper_declaration_path_follows_config_dir () =
  let own_root = Config_dir_resolver.base_path_config_root ~cwd:"/x" "/x" in
  let own_declaration =
    Config_dir_resolver.keeper_toml_path_in_config_root ~config_root:own_root "imp"
  in
  check string "the workspace's own root" "/x/.masc/config/keepers/imp.toml"
    own_declaration;
  with_env "MASC_CONFIG_DIR" None (fun () ->
    check string "without MASC_CONFIG_DIR the server reads the workspace's own root"
      own_declaration
      (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:"/x" "imp"));
  with_env "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" (Some "true") (fun () ->
    with_env "MASC_CONFIG_DIR" (Some "/selected/config") (fun () ->
      check string "with MASC_CONFIG_DIR the server reads the selected root"
        "/selected/config/keepers/imp.toml"
        (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:"/x" "imp");
      check string "and the workspace's own root stays where setup writes"
        "/x/.masc/config/keepers/imp.toml"
        (Config_dir_resolver.keeper_toml_path_in_config_root
           ~config_root:(Config_dir_resolver.base_path_config_root ~cwd:"/x" "/x")
           "imp")))

let test_child_workspace_does_not_inherit_parent_config () =
  let inherited =
    [| "PATH=/bin"; "MASC_CONFIG_DIR=/mounted/read-only-config";
       "MASC_BASE_PATH=/mounted/parent"; "MASC_CONFIG_DIR=/other/parent";
       "MODEL_CREDENTIAL=value=with=equals" |]
  in
  let original = Array.copy inherited in
  let child = Config_dir_resolver.environment_for_workspace
      ~cwd:"/sandbox" ~base_path:"capture/.masc" ~env:inherited in
  check (list string) "child uses the workspace it will validate and start"
    [ "PATH=/bin"; "MODEL_CREDENTIAL=value=with=equals";
      "MASC_BASE_PATH=/sandbox/capture";
      "MASC_CONFIG_DIR=/sandbox/capture/.masc/config" ]
    (Array.to_list child);
  check (list string) "parent environment is unchanged"
    (Array.to_list original) (Array.to_list inherited)

let test_rfc0121_masc_root_agrees_with_common () =
  (* SSOT bridge — resolver helper must produce the same path as the
     pre-existing [Common] helper that callers historically used. *)
  let bp = "/some/where" in
  check string "resolver == Common"
    (Common.masc_dir_from_base_path ~base_path:bp)
    (Config_dir_resolver.masc_root ~base_path:bp)

let test_current_working_dir_returns_absolute () =
  let cwd = Config_dir_resolver.current_working_dir () in
  check bool "cwd is absolute" true (not (Filename.is_relative cwd))

let test_current_working_dir_survives_deleted_cwd () =
  with_temp_dir "config-dir-current-cwd-deleted" @@ fun root ->
  let home = Filename.concat root "home" in
  let doomed = Filename.concat root "doomed" in
  Unix.mkdir home 0o755;
  Unix.mkdir doomed 0o755;
  with_env "MASC_BASE_PATH" None @@ fun () ->
  with_env "HOME" (Some home) @@ fun () ->
  Config_dir_resolver.reset ();
  let saved_cwd = Sys.getcwd () in
  Unix.chdir doomed;
  Fun.protect
    ~finally:(fun () ->
      Unix.chdir saved_cwd;
      Config_dir_resolver.reset ())
    (fun () ->
      Unix.rmdir doomed;
      check string "deleted cwd falls back to HOME" home
        (Config_dir_resolver.current_working_dir ()))

let test_base_path_or_cwd_honors_env () =
  with_env "MASC_BASE_PATH" (Some "/tmp/masc-base-from-env") (fun () ->
    Config_dir_resolver.reset ();
    check string "base_path_or_cwd uses env" "/tmp/masc-base-from-env"
      (Config_dir_resolver.base_path_or_cwd ()))

let test_base_path_or_cwd_anchors_relative_env_to_cwd () =
  with_temp_dir "config-dir-relative-base" @@ fun root ->
  let cwd = Filename.concat root "cwd" in
  Unix.mkdir cwd 0o755;
  with_env "MASC_BASE_PATH" (Some "relative-root") (fun () ->
    Config_dir_resolver.reset ();
    let saved_cwd = Sys.getcwd () in
    Unix.chdir cwd;
    Fun.protect
      ~finally:(fun () ->
        Unix.chdir saved_cwd;
        Config_dir_resolver.reset ())
      (fun () ->
        (* The resolver anchors relative base_path to [Sys.getcwd ()],
           which returns the symlink-canonical cwd (on macOS the temp dir
           [/var/…] resolves to [/private/var/…]). Canonicalize the known
           cwd so the expected value matches the resolver's real anchor. *)
        check string "base_path_or_cwd anchors relative env under cwd"
          (Filename.concat (Unix.realpath cwd) "relative-root")
          (Config_dir_resolver.base_path_or_cwd ())))

let test_base_path_or_cwd_falls_back_to_cwd () =
  with_env "MASC_BASE_PATH" None (fun () ->
    Config_dir_resolver.reset ();
    check string "base_path_or_cwd falls back to cwd"
      (Config_dir_resolver.current_working_dir ())
      (Config_dir_resolver.base_path_or_cwd ()))

let test_resolve_publishes_one_immutable_snapshot_across_domains () =
  Config_dir_resolver.reset ();
  let resolutions =
    List.init 4 (fun _ -> Domain.spawn Config_dir_resolver.resolve)
    |> List.map Domain.join
  in
  match resolutions with
  | [] -> fail "expected concurrent resolver snapshots"
  | first :: rest ->
    check bool "all domains receive the published snapshot" true
      (List.for_all (fun resolution -> resolution == first) rest)

let test_reset_during_config_read () =
  with_temp_dir "config-dir-reset-during-read" @@ fun root ->
  let original = make_config_root (Filename.concat root "original") in
  let selected = make_config_root (Filename.concat root "selected") in
  with_env "MASC_CONFIG_DIR" (Some original) @@ fun () ->
  Config_dir_resolver.reset ();
  Fun.protect ~finally:Config_dir_resolver.reset @@ fun () ->
  let read_inputs () =
    let inputs = Config_dir_resolver.inputs_from_env () in
    if inputs.env_config_dir = Some original then begin
      Unix.putenv "MASC_CONFIG_DIR" selected;
      Config_dir_resolver.reset ()
    end;
    inputs
  in
  let resolved = Config_dir_resolver.For_testing.resolve_from read_inputs in
  check string "the interrupted read uses the newly selected root"
    selected resolved.config_root.path;
  check string "the next Keeper lookup also uses that root"
    (Filename.concat selected "keepers") (Config_dir_resolver.keepers_dir ())

(* The cleanup meets both link shapes this fixture can build: a live link into a
   directory and a dangling one. Either mistake leaves the parent behind, and a
   followed link would empty the target (#26648). *)
let test_rm_rf_unlinks_symlinks () =
  let fresh_dir prefix =
    let path = Filename.temp_file prefix "" in
    Sys.remove path;
    Unix.mkdir path 0o755;
    path
  in
  let root = fresh_dir "config-rm-rf-root" in
  let kept_dir = fresh_dir "config-rm-rf-kept" in
  Fun.protect
    ~finally:(fun () ->
      rm_rf root;
      rm_rf kept_dir)
  @@ fun () ->
  let kept = Filename.concat kept_dir "kept" in
  write_file kept "kept\n";
  Unix.mkdir (Filename.concat root "owner") 0o755;
  Unix.symlink kept_dir (Filename.concat root "live_link");
  Unix.symlink (Filename.concat root "gone") (Filename.concat root "dangling");
  rm_rf root;
  check bool "the tree is gone" false (Sys.file_exists root);
  check bool "the link target survived" true (Sys.file_exists kept);
  check int "the link target kept its bytes" 5 (Unix.stat kept).Unix.st_size

let test_canonical_owner_over_a_symlink_alias () =
  with_temp_dir "config-owner-alias" (fun root ->
    let owner = Filename.concat root "owner" in
    Unix.mkdir owner 0o755;
    let owner = Unix.realpath owner in
    let alias = Filename.concat root "alias" in
    Unix.symlink owner alias;
    Fun.protect ~finally:(fun () -> Unix.unlink alias; Config_dir_resolver.reset ()) (fun () ->
      let config = Filename.concat owner ".masc/config" in
      mkdir_p config;
      write_file (Filename.concat config "runtime.toml") "[runtime]\n";
      with_env "MASC_CONFIG_DIR" None (fun () ->
        with_env "MASC_BASE_PATH" (Some owner) (fun () ->
          Config_dir_resolver.reset ();
          let locked = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:owner in
          let resolved = Config_dir_resolver.resolve () in
          check string "runtime reader uses the exact admitted configuration path"
            locked (Filename.concat resolved.config_root.path Config_dir_resolver.runtime_toml_filename);
          check bool "the alias exists but is not the published owner" true
            (Sys.file_exists alias && not (String.equal alias owner))))))

(* What each kind of path reads as: a directory, a file, or neither when the
   path does not stat. *)
let test_existing_dir_and_file_read_each_kind_of_path () =
  with_temp_dir "config-existing-kinds" @@ fun root ->
  let directory = Filename.concat root "directory" in
  let file = Filename.concat root "file" in
  let missing = Filename.concat root "missing" in
  let dangling = Filename.concat root "dangling" in
  Unix.mkdir directory 0o755;
  Out_channel.with_open_bin file (fun channel -> Out_channel.output_string channel "x");
  Unix.symlink missing dangling;
  List.iter
    (fun (label, path, is_directory, is_file) ->
       check bool (label ^ ": a directory") is_directory (Env_config_core.existing_dir path);
       check bool (label ^ ": a file") is_file (Env_config_core.existing_file path))
    [ "a directory", directory, true, false
    ; "a file", file, false, true
    ; "a missing path", missing, false, false
    ; "a dangling link", dangling, false, false
    ]

let test_resolve_for_base_path_relative_does_not_double () =
  with_temp_dir "config-dir-rel-base-path" @@ fun root ->
  let saved_cwd = Sys.getcwd () in
  Unix.chdir root;
  Fun.protect
    ~finally:(fun () ->
      Unix.chdir saved_cwd;
      Config_dir_resolver.reset ())
    (fun () ->
      let cwd = Unix.getcwd () in
      let ws = Filename.concat cwd "ws" in
      let config = make_config_root (Filename.concat ws Common.masc_dirname) in
      let custom_cfg = Filename.concat ws "custom-cfg" in
      mkdir_p custom_cfg;
      with_env "MASC_BASE_PATH" None @@ fun () ->
      with_env "MASC_CONFIG_DIR" None @@ fun () ->
      let resolution = Config_dir_resolver.resolve_for_base_path ~base_path:"ws" in
      check string "status" "ready"
        (Config_dir_resolver.status_to_string resolution.status);
      check bool "config_root exists" true resolution.config_root.exists;
      check string "config_root path does not double ws" config
        resolution.config_root.path;
      with_env "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" (Some "true") @@ fun () ->
      with_env "MASC_CONFIG_DIR" (Some "custom-cfg") @@ fun () ->
      let overridden = Config_dir_resolver.resolve_for_base_path ~base_path:"ws" in
      check string "relative MASC_CONFIG_DIR anchors to resolved ws"
        custom_cfg overridden.config_root.path;
      check string "override source" "env"
        (Config_dir_resolver.source_to_string overridden.config_root.source))

let () =
  run "config_dir_resolver"
    [ ( "temp directory cleanup",
        [ test_case "rm_rf unlinks live and dangling links" `Quick
            test_rm_rf_unlinks_symlinks ] );
      ( "existing paths",
        [ test_case "a directory, a file, a missing path and a dangling link" `Quick
            test_existing_dir_and_file_read_each_kind_of_path ] );
      ("canonical owner", [test_case "config follows the admitted owner, not a symlink alias" `Quick test_canonical_owner_over_a_symlink_alias]);
      ( "resolution",
        [
          test_case "env override valid" `Quick test_env_override_valid;
          test_case "env override valid with toml-only root" `Quick
            test_env_override_valid_with_toml_only_root;
          test_case "env override invalid does not fallback" `Quick
            test_env_override_invalid_no_fallback;
          test_case "cwd config is seed-only, not fallback" `Quick
            test_cwd_config_is_seed_only_not_fallback;
          test_case "cwd config remains seed-only" `Quick
            test_cwd_config_remains_seed_only;
          test_case "exe-relative config is seed-only, not fallback" `Quick
            test_executable_relative_config_is_seed_only_not_fallback;
          test_case "local masc fallback ignores external config" `Quick
            test_local_masc_fallback_ignores_external_config;
          test_case "local masc fallback collapses explicit .masc dir"
            `Quick test_local_masc_fallback_collapses_explicit_masc_dir;
          test_case "external config is not a fallback" `Quick
            test_external_config_is_not_a_fallback;
          test_case "publishes one immutable snapshot across domains" `Quick
            test_resolve_publishes_one_immutable_snapshot_across_domains;
          test_case "reset while a config read is in progress" `Quick
            test_reset_during_config_read;
          test_case "resolve_for_base_path resolves relative base path once"
            `Quick test_resolve_for_base_path_relative_does_not_double;
        ] );
      ( "test_env_sanitization",
        [
          test_case "drops captured parent-shell config env by default" `Quick
            test_sanitize_inherited_test_env_opt_drops_captured_parent_shell_value;
          test_case "keeps runtime override" `Quick
            test_sanitize_inherited_test_env_opt_keeps_runtime_override;
          test_case "drops captured parent-shell base path by default" `Quick
            test_sanitize_inherited_test_base_path_opt_drops_captured_home_path;
          test_case "keeps sibling prefix base path" `Quick
            test_sanitize_inherited_test_base_path_opt_keeps_sibling_prefix_path;
          test_case "keeps process temp base path" `Quick
            test_sanitize_inherited_test_base_path_opt_keeps_process_temp_path;
          test_case "opt-in preserves config-path override" `Quick
            test_sanitize_inherited_test_env_opt_keeps_value_with_opt_in;
          test_case "inputs_from_env honors config-path override opt-in" `Quick
            test_inputs_from_env_honors_config_path_override_opt_in;
          test_case "inputs_from_env honors base-path override opt-in" `Quick
            test_inputs_from_env_honors_base_path_override_opt_in;
          test_case "inputs_from_env survives deleted cwd" `Quick
            test_inputs_from_env_survives_deleted_cwd;
          test_case "canonicalizes explicit base path" `Quick
            test_normalize_masc_base_path_input_canonicalizes_explicit_path;
          test_case "preserves normal lexical paths" `Quick
            test_normalize_path_lexically_normal_paths;
          test_case "reduces special lexical components" `Quick
            test_normalize_path_lexically_special_components;
          test_case "strips one terminal .masc component" `Quick
            test_normalize_masc_base_path_input_strips_one_masc_component;
          test_case "relative parents keep their filesystem targets" `Quick
            test_relative_parent_paths_preserve_filesystem_targets;
        ] );
      ( "rfc_0121_accessors",
        [
          test_case "masc_root" `Quick test_rfc0121_masc_root;
          test_case "auth_dir" `Quick test_rfc0121_auth_dir;
          test_case "credentials_dir" `Quick test_rfc0121_credentials_dir;
          test_case "repos_dir" `Quick test_rfc0121_repos_dir;
          test_case "tmp_dir" `Quick test_rfc0121_tmp_dir;
          test_case "locks_dir" `Quick test_rfc0121_locks_dir;
          test_case "wiki_dir" `Quick test_wiki_dir;
          test_case "event_queue_bulk_backups_dir" `Quick
            test_event_queue_bulk_backups_dir;
          test_case "repositories_toml under config" `Quick
            test_rfc0121_repositories_toml;
          test_case "runtime.toml uses explicit workspace config root" `Quick
            test_runtime_toml_path_uses_explicit_base_path;
          test_case "keeper declaration path follows MASC_CONFIG_DIR" `Quick
            test_keeper_declaration_path_follows_config_dir;
          test_case "child workspace does not inherit parent config" `Quick
            test_child_workspace_does_not_inherit_parent_config;
          test_case "masc_root agrees with Common" `Quick
            test_rfc0121_masc_root_agrees_with_common;
        ] );
      ( "path_ssot_helpers",
        [
          test_case "current_working_dir returns an absolute path" `Quick
            test_current_working_dir_returns_absolute;
          test_case "current_working_dir survives deleted cwd" `Quick
            test_current_working_dir_survives_deleted_cwd;
          test_case "base_path_or_cwd honors MASC_BASE_PATH" `Quick
            test_base_path_or_cwd_honors_env;
          test_case "base_path_or_cwd anchors relative MASC_BASE_PATH"
            `Quick test_base_path_or_cwd_anchors_relative_env_to_cwd;
          test_case "base_path_or_cwd falls back to cwd" `Quick
            test_base_path_or_cwd_falls_back_to_cwd;
        ] );
    ]
