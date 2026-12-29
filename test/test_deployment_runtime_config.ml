open Alcotest

(* [validate-runtime-config] is what the deployment gate runs on the
   runtime.toml a workspace's server reads (#39311). Each case runs the built
   helper on a throwaway BasePath, as the gate does. The variables that set
   the seeding and the model catalog are cleared for every case. *)

let read path = In_channel.with_open_bin path In_channel.input_all
let write path text = Out_channel.with_open_bin path (fun out -> output_string out text)

let absolute path =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

(* [cwd] is where the helper starts, for a relative BasePath. The output files
   go under [root]. *)
let run_exe ?cwd exe root args =
  let stdout_path = Filename.concat root "stdout" in
  let stderr_path = Filename.concat root "stderr" in
  let output = Unix.openfile stdout_path [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o600 in
  let errors = Unix.openfile stderr_path [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o600 in
  let exe = absolute exe in
  let previous_cwd = Sys.getcwd () in
  let status = Fun.protect
    ~finally:(fun () -> Sys.chdir previous_cwd; Unix.close output; Unix.close errors)
    (fun () ->
      Option.iter Sys.chdir cwd;
      let pid = Unix.create_process exe (Array.of_list (exe :: args)) Unix.stdin output errors in
      snd (Masc_test_deps.waitpid_nointr pid)) in
  status, read stdout_path ^ read stderr_path

let invoke ?cwd exe root argument extra =
  run_exe ?cwd exe root ("validate-runtime-config" :: "--base-path" :: argument :: extra)

let run_helper exe root extra = invoke exe root root extra

let with_env pairs f =
  List.fold_right
    (fun (key, value) f () -> Masc_test_deps.with_process_env key value f)
    pairs f ()

let lease_root root = Filename.concat root "lease-root"

let with_workspace f =
  let root = Filename.temp_dir "preflight-runtime-config-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Unix.mkdir (lease_root root) 0o700;
    with_env
      [ "MASC_CONFIG_BOOTSTRAP", None
      ; "MASC_BASE_PATH_LEASE_DIR", Some (lease_root root) ]
      (fun () -> f root))

let write_runtime_config root text =
  let config = Filename.concat root ".masc/config" in
  Fs_compat.mkdir_p config;
  write (Filename.concat config "runtime.toml") text

let seed () = read (Sys.getenv "MASC_TEST_RUNTIME_SEED")

let reports output expected =
  check bool ("reports " ^ expected ^ ": " ^ output) true
    (String_util.contains_substring output expected)

let passes label (status, output) =
  check bool (label ^ ": " ^ output) true (status = Unix.WEXITED 0);
  output

let refuses label (status, output) =
  check bool (label ^ ": " ^ output) true (status <> Unix.WEXITED 0);
  output

let test_seed_passes exe () = with_workspace (fun root ->
  write_runtime_config root (seed ());
  let ambient = Filename.concat root "ambient-workspace" in
  let ambient_runtime = Filename.concat ambient ".masc/config/runtime.toml" in
  let ambient_bytes = "[unterminated table\n" in
  write_runtime_config ambient ambient_bytes;
  (* The other workspace the helper could have found is the recorded
     default: one config home holds a record naming [ambient], the other
     holds none. *)
  let config_home name = Filename.concat root name in
  Fs_compat.mkdir_p (Filename.concat (config_home "recorded") "masc");
  Fs_compat.mkdir_p (config_home "unrecorded");
  write (Filename.concat (config_home "recorded") "masc/default-base-path")
    (Unix.realpath ambient ^ "\n");
  List.iter (fun (label, xdg) ->
    with_env
      [ "XDG_CONFIG_HOME", Some (config_home xdg) ]
      (fun () ->
        let output = passes label (run_helper exe root []) in
        reports output
          ("runtime.toml accepted path="
           ^ Filename.concat (Unix.realpath root) ".masc/config/runtime.toml");
        reports output "no model is connected yet";
        check string "preflight did not connect a model" (seed ())
          (read (Filename.concat root ".masc/config/runtime.toml"));
        check string "the conflicting workspace is unchanged" ambient_bytes
          (read ambient_runtime)))
    [ "the shipped seed passes without a recorded workspace", "unrecorded"
    ; "the CLI workspace wins over a conflicting recorded workspace", "recorded" ])

let test_named_order_must_exist exe () = with_workspace (fun root ->
  let source = "[runtime]\ndefault = \"missing_order\"\n" in
  write_runtime_config root source;
  let output =
    refuses "a missing order is not a workspace waiting for its first model"
      (run_helper exe root [ "--allow-empty-workspace" ])
  in
  reports output "missing_order";
  check string "refusal left the file alone" source
    (read (Filename.concat root ".masc/config/runtime.toml")))

(* A persistently invalid source, independent of the retired read-bound
   key. The valid shipped seed is otherwise unchanged. *)
let invalid_source_seed () =
  seed ()
  ^ "\n[[skills.sources]]\nid = \"preflight-invalid\"\nanchor = \"base-path\"\npath = \"../escape\"\naccess = \"read-only\"\n"

let test_preview_separate_from_deployment exe () = with_workspace (fun root ->
  let live = Filename.concat root ".masc/config/runtime.toml" in
  let old = "[typesafeai]\nenabled = false\n" in
  write_runtime_config root old;
  let candidate = Filename.concat root "candidate.toml" in
  let preview () =
    run_exe exe root ["preview-runtime-config"; "--base-path"; root; candidate]
  in
  let proposed = seed () in
  write candidate proposed;
  let (_ : string) = passes "the replacement can check a separate file" (preview ()) in
  check string "the old reader still has its own table" old (read live);
  check string "the helper did not publish or edit the copy" proposed (read candidate);
  let (_ : string) = refuses "the real gate still sees the old table" (run_helper exe root []) in
  (* A proposed file cannot evade the selected workspace's other checks. *)
  let retired = Filename.concat root ".masc/runtime_params.json" in
  write retired {|{"slack.trigger_policy":"mention_only"}|};
  let (_ : string) = refuses "the workspace still has retired settings" (preview ()) in
  Sys.remove retired;
  write_runtime_config root proposed;
  let rejected = invalid_source_seed () in
  write candidate rejected;
  let (_ : string) = refuses "the preview checks the proposed Skill sources" (preview ()) in
  check string "the failed preview left the new workspace file alone" proposed (read live);
  check string "the refused source is available for correction" rejected (read candidate);
  let (_ : string) = passes "only the workspace file can pass the gate" (run_helper exe root []) in
  let (_ : string) = refuses "the gate takes no candidate argument" (run_helper exe root [candidate]) in
  Sys.remove candidate;
  Unix.symlink live candidate;
  let (_ : string) = refuses "a symlink is not an independent copy" (preview ()) in
  check string "the symlink target is intact" proposed (read live))

let test_preview_paths exe () = with_workspace (fun root ->
  let workspace = Filename.concat (absolute root) "workspace" in
  let candidate = "next.toml" in
  let preview base path =
    run_exe ~cwd:root exe root ["preview-runtime-config"; "--base-path"; base; path]
  in
  let proposed = seed () in
  write_runtime_config workspace "[typesafeai]\n";
  write (Filename.concat workspace candidate) "[unterminated\n";
  write (Filename.concat root candidate) proposed;
  let (_ : string) =
    passes "a relative proposal is read from the caller's directory" (preview workspace candidate)
  in
  let (_ : string) =
    refuses "the parent directory is not the existing workspace" (preview (absolute root) candidate)
  in
  check bool "the parent was not bootstrapped" false (Sys.file_exists (Filename.concat root ".masc"));
  let (_ : string) = refuses "missing proposal" (preview workspace "absent.toml") in
  let (_ : string) = refuses "directory as proposal" (preview workspace ".") in
  check string "the proposal is unchanged" proposed (read (Filename.concat root candidate)))

let test_invalid_source_refused exe () = with_workspace (fun root ->
  write_runtime_config root (invalid_source_seed ());
  let output = refuses "an escaping Skill source is refused" (run_helper exe root []) in
  reports output "skills.sources[";
  reports output ".path contains a parent-directory component";
  reports output "runtime.toml refused path=";
  reports output (Filename.concat root ".masc/config/runtime.toml"))

(* A relative BasePath names the same file as the absolute one. Before it was
   made absolute, the resolver read <dir>/<dir>/.masc/config and found nothing
   there. *)
let test_relative_base_path_reads_the_file exe () = with_workspace (fun root ->
  write_runtime_config root (invalid_source_seed ());
  let output =
    refuses "a relative BasePath reads the real file"
      (invoke ~cwd:(Filename.dirname root) exe root (Filename.basename root) [])
  in
  reports output ".path contains a parent-directory component";
  reports output (Filename.concat root ".masc/config/runtime.toml"))

(* The raw save checks the Keeper settings before the runtime half, and boot
   refuses to start on them, so a key the registry does not know is refused
   here too. *)
let test_unknown_keeper_setting_refused exe () = with_workspace (fun root ->
  write_runtime_config root (seed () ^ "\n[turn]\ntemperatur = 0.4\n");
  let output = refuses "an unknown Keeper setting is refused" (run_helper exe root []) in
  reports output "turn.temperatur:")

(* Only the unrecognized table should prevent deployment. The same file
   without that table still reports each retired setting. *)
let test_unowned_table_blocks_deployment exe () = with_workspace (fun root ->
  let sample = read (Sys.getenv "MASC_TEST_RUNTIME_WITH_RETIRED_KEYS") in
  write_runtime_config root (sample ^ "\n[workspace_only.views.main]\nenabled = true\n");
  let output = refuses "a table with no reader is refused" (run_helper exe root []) in
  reports output "workspace_only";
  write_runtime_config root sample;
  let output = passes "the remaining keys only warn" (run_helper exe root []) in
  List.iter
    (fun key -> reports output (key ^ ": no longer used; the line can be deleted"))
    [ "bootstrap.listener_retry_interval_sec"
    ; "operator.refresh_interval_sec"
    ; "operator.cache_ttl_sec"
    ; "operator.cache_stale_grace_factor"
    ; "operator.cache_background_revalidate"
    ; "dashboard.execution_timeout_sec"
    ; "dashboard.execution_trust_timeout_sec"
    ; "dashboard.shell_light_timeout_sec"
    ; "dashboard.shell_prewarm_inner_timeout_sec"
    ; "dashboard.shell_prewarm_outer_timeout_sec"
    ; "dashboard.shell_timeout_sec"
    ; "turn.crash_persist_drain_interval_sec"
    ])

let test_dev_origin_settings exe () = with_workspace (fun root ->
  let configure origins =
    match Toml_line_editor.edit_table_scalar (seed ())
        ~path:"transport" ~key:"dev_mutation_origins" ~value:(Some origins) with
    | Ok source -> write_runtime_config root source
    | Error problem -> fail (Toml_line_editor.refusal_message problem)
  in
  configure "http://localhost:4173, http://127.0.0.1:5173/path";
  let output = refuses "a development Origin with a path is refused" (run_helper exe root []) in
  reports output "transport.dev_mutation_origins:";
  List.iter (fun origins ->
    configure origins;
    ignore (passes "a valid development Origin list is accepted" (run_helper exe root [])))
    [" , http://localhost:4173, https://[::1]:5173, "; ""])

(* Boot keeps running a file with a step whose model neither the catalog nor
   the file describes: a walk goes past that step to the next one. *)
let passed_over_runtime_toml =
  {|[runtime]
default = "good"
[runtime.assignments]
affected = "missing_then_good"
healthy = "good"
[runtime.orders.good]
steps = [{ service = "openai-responses", model = "gpt-5.6-luna" }]
[runtime.orders.missing_then_good]
steps = [
  { service = "fixture", model = "missing" },
  { service = "openai-responses", model = "gpt-5.6-luna" },
]
[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
[providers.openai-responses.credentials]
type = "env"
key = "OPENAI_API_KEY"
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9"
|}

let test_passed_over_step_refused exe () = with_workspace (fun root ->
  write_runtime_config root passed_over_runtime_toml;
  let output =
    with_env [ "OPENAI_API_KEY", Some "synthetic-no-network" ] (fun () ->
      refuses "a step boot goes past is refused" (run_helper exe root []))
  in
  reports output "runtime.orders.missing_then_good.steps.1.model")

let declared_order =
  {|[runtime.orders.good]
steps = [{ service = "openai-responses", model = "gpt-5.6-luna" }]
[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
[providers.openai-responses.credentials]
|}

let with_default = "[runtime]\ndefault = \"good\"\n"

let test_configured_order_requires_default exe () = with_workspace (fun root ->
  with_env [ "OPENAI_API_KEY", Some "synthetic-no-network" ] (fun () ->
    let order = declared_order ^ "type = \"env\"\nkey = \"OPENAI_API_KEY\"\n" in
    write_runtime_config root order;
    ignore (refuses "a declared order requires a default" (run_helper exe root []));
    write_runtime_config root (with_default ^ order);
    let output = passes "an order with a usable account passes" (run_helper exe root []) in
    check bool "the model is configured" false
      (String_util.contains_substring output "no model is connected yet")))

let unread_key_runtime_toml =
  with_default ^ declared_order ^ {|
type = "file"
path = "/nowhere/no-such-key"
|}

let test_passed_over_account_refused exe () = with_workspace (fun root ->
  write_runtime_config root unread_key_runtime_toml;
  let output = refuses "an account boot goes past is refused" (run_helper exe root []) in
  reports output "providers.openai-responses.credentials";
  write_runtime_config root
    (seed ()
     ^ {|
[providers.unused]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
[providers.unused.credentials]
type = "file"
path = "/nowhere/no-such-key"
|});
  ignore (passes "an account nobody calls is no reason to refuse" (run_helper exe root [])))

(* Boot writes this build's runtime.toml where it is missing unless seeding is
   off, so absence alone refuses nothing. *)
let test_absent_is_seeded_by_boot exe () = with_workspace (fun root ->
  Fs_compat.mkdir_p (Filename.concat root ".masc");
  let output = passes "boot seeds a missing runtime.toml" (run_helper exe root []) in
  reports output "boot_writes_seed=yes")

let test_absent_without_seeding_needs_empty_workspace exe () =
  with_workspace (fun root ->
    Fs_compat.mkdir_p (Filename.concat root ".masc");
    with_env [ "MASC_CONFIG_BOOTSTRAP", Some "skip" ] (fun () ->
      let output =
        refuses "an absent runtime.toml boot does not write is refused"
          (run_helper exe root [])
      in
      reports output "MASC_CONFIG_BOOTSTRAP=skip";
      reports output "--allow-empty-workspace";
      let output =
        passes "an intentional new workspace passes"
          (run_helper exe root ["--allow-empty-workspace"])
      in
      reports output "empty_workspace=allowed"))

(* MASC_CONFIG_BOOTSTRAP=empty starts a new config root without runtime.toml,
   but boot still refills one that already exists. The helper reads that from
   boot's own decision. *)
let test_empty_bootstrap_follows_boot exe () = with_workspace (fun root ->
  Fs_compat.mkdir_p (Filename.concat root ".masc");
  with_env [ "MASC_CONFIG_BOOTSTRAP", Some "empty" ] (fun () ->
    let output =
      refuses "empty bootstrap of a new config root is refused" (run_helper exe root [])
    in
    reports output "MASC_CONFIG_BOOTSTRAP=empty";
    Fs_compat.mkdir_p (Filename.concat root ".masc/config/keepers");
    let output =
      passes "empty bootstrap refills an existing config root" (run_helper exe root [])
    in
    reports output "boot_writes_seed=yes"))

(* install-local-build checks the workspace masc itself would use when none is
   named, and asks the helper which one that is, so the order lives in
   Workspace_root alone. *)
let test_resolve_workspace_follows_masc exe () = with_workspace (fun root ->
  let workspace = Filename.concat root "recorded workspace" in
  Fs_compat.mkdir_p (Filename.concat workspace ".masc/config");
  let canonical = Unix.realpath workspace in
  let xdg = Filename.concat root "xdg" in
  Fs_compat.mkdir_p (Filename.concat xdg "masc");
  let resolve extra = run_exe ~cwd:root exe root ("resolve-workspace" :: extra) in
  with_env [ "XDG_CONFIG_HOME", Some xdg ] (fun () ->
    let help = passes "resolve-workspace help identifies a capable helper"
        (resolve [ "--help" ]) in
    reports help "resolve-workspace";
    let output = passes "no workspace is an answer" (resolve []) in
    reports output "workspace=none";
    write (Filename.concat xdg "masc/default-base-path") (canonical ^ "\n");
    let output = passes "the recorded default" (resolve []) in
    reports output "workspace=resolved";
    reports output ("root=" ^ canonical);
    reports output "source=persisted_default";
    let output = passes "a named workspace" (resolve [ "--base-path"; workspace ]) in
    reports output "source=explicit_cli"))

(* The sweep deletes a kept image once two runs in a row found it named nowhere.
   Given the [.masc] folder, it has to look where the workspace keeps the names. *)
let test_image_sweep_reads_the_named_workspace exe () = with_workspace (fun root ->
  let image = String.make 64 'a' in
  let kept = Filename.concat root ".masc/config/keepers/sample.vision" in
  let messages = Filename.concat root ".masc/messages" in
  List.iter Fs_compat.mkdir_p [ kept; messages ];
  write (Filename.concat kept image) "image bytes";
  write (Filename.concat messages "turn.json") (Printf.sprintf {|{"artifact":"%s"}|} image);
  let sweep label =
    let (_ : string) =
      passes label
        (run_exe exe root
           [ "vision-kept-maintenance"; "--base-path"; Filename.concat root ".masc" ])
    in
    ()
  in
  sweep "the first sweep runs";
  sweep "the second sweep runs";
  check bool "the image a message names stays" true
    (Sys.file_exists (Filename.concat kept image)))

(* A deployment command that a signal ends makes the helper exit the way a
   shell reports it: 128 plus the host signal number (#52223). [$$] is the
   command itself. [$PPID] is the helper, which forwards the signal to the
   command's process group. The [lease-handoff] preparation fails here, so
   its next executable never runs. *)
let signalled_commands =
  [ "kill -TERM $$", 143
  ; "kill -KILL $$", 137
  ; "kill -TERM $PPID; exec sleep 5", 143 ]

let lease_run root = [ "lease-run"; "--base-path"; root ]

let lease_handoff root =
  [ "lease-handoff"; "--base-path"; root; "--next-executable"; "/bin/sh" ]

let test_signalled_command_exit_code exe subcommand () = with_workspace (fun root ->
  List.iter (fun (script, expected) ->
    let status, output =
      run_exe exe root (subcommand root @ [ "--"; "/bin/sh"; "-c"; script ])
    in
    match status with
    | Unix.WEXITED code -> check int (script ^ ": " ^ output) expected code
    | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
      fail ("the helper itself did not exit after " ^ script ^ ": " ^ output))
    signalled_commands)

(* The real helper A owns the lease while its preparation waits for EOF on
   stdin. Its environment reports A's PID only after acquisition. Both pipes
   are close-on-exec apart from the child's standard streams, so closing our
   writer releases the preparation even when an assertion fails. *)
let with_lease_holder exe root f =
  let command_input, release = Unix.pipe ~cloexec:true () in
  let ready, command_output = Unix.pipe ~cloexec:true () in
  let errors_path = Filename.concat root "holder-stderr" in
  let errors = Unix.openfile errors_path
      [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC; Unix.O_CLOEXEC] 0o600 in
  let exe = absolute exe in
  let arguments = Array.of_list
      (exe :: lease_run root @ ["--"; "/bin/sh"; "-c";
        "printf '%s\\n' \"$MASC_DEPLOYMENT_LEASE_OWNER_PID\"; IFS= read -r released; exit 0"]) in
  let pid =
    try Unix.create_process exe arguments command_input command_output errors with
    | exn -> (* cancel-guard-ok: Unix.create_process performs no Eio operation. *)
      List.iter Unix.close [command_input; release; ready; command_output; errors];
      raise exn
  in
  List.iter Unix.close [command_input; command_output; errors];
  let ready = Unix.in_channel_of_descr ready in
  let release = Unix.out_channel_of_descr release in
  let ended = ref None in
  let result = Fun.protect
      ~finally:(fun () ->
        close_out_noerr release;
        close_in_noerr ready;
        ended := Some (snd (Masc_test_deps.waitpid_nointr pid)))
      (fun () ->
        let reported = input_line ready |> int_of_string in
        check int "the acquired lease belongs to helper A" pid reported;
        f pid)
  in
  (match !ended with
   | Some (Unix.WEXITED 0) -> ()
   | Some (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) | None ->
     fail ("the actual lease holder did not finish cleanly: " ^ read errors_path));
  result

(* Find the actual helper-created lease under this test's otherwise empty
   override, without copying the product's inode-derived filename algorithm. *)
let rec lease_files path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Sys.readdir path |> Array.to_list |> List.concat_map (fun name ->
      lease_files (Filename.concat path name))
  | Unix.S_REG -> [path]
  | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
    fail "the fixture lease root contains an unexpected file kind"

let verify_owner exe root owner =
  run_exe exe root ["verify-lease-owner"; "--base-path"; root;
    "--owner-pid"; string_of_int owner]

let test_lease_owner_uses_kernel exe () = with_workspace (fun root ->
  let parent_pid = Unix.getpid () in
  let path = with_lease_holder exe root (fun holder_pid ->
    let path = match lease_files (lease_root root) with
      | [path] -> path
      | [] | _ :: _ -> fail "the actual helper did not create exactly one lease file" in
    let (_ : string) = passes "the actual acquired owner passes"
        (verify_owner exe root holder_pid) in
    List.iter (fun advisory ->
      write path advisory;
      let (_ : string) = refuses "the live parent C is not lease holder A"
          (verify_owner exe root parent_pid) in
      check string "a refused observation preserves advisory bytes" advisory (read path);
      let (_ : string) = passes "the kernel owner passes independently of advisory bytes"
          (verify_owner exe root holder_pid) in
      check string "an accepted observation preserves advisory bytes" advisory (read path))
      [Printf.sprintf "%d\n" parent_pid; ""; "not a process identity\n"];
    path) in
  (* A has actually exited and released its lock before these observations. *)
  List.iter (fun advisory ->
    write path advisory;
    let (_ : string) = refuses "an unlocked lease is not owned by the live parent"
        (verify_owner exe root parent_pid) in
    check string "unlocked verification never rewrites the PID file" advisory (read path))
    [Printf.sprintf "%d\n" parent_pid; ""; "not a process identity\n"];
  Unix.unlink path;
  let (_ : string) = refuses "a removed lease remains absent"
      (verify_owner exe root parent_pid) in
  check bool "the removed lease file was not recreated" false (Sys.file_exists path))

let test_lease_owner_absence_is_read_only exe () = with_workspace (fun root ->
  Unix.rmdir (lease_root root);
  let (_ : string) = refuses "a never-held lease is not an owner proof"
      (verify_owner exe root (Unix.getpid ())) in
  check bool "the lease override was not created" false (Sys.file_exists (lease_root root));
  check bool "the runtime directory was not created" false
    (Sys.file_exists (Filename.concat root ".masc")))

let test_lease_owner_rejects_invalid_and_self exe () = with_workspace (fun root ->
  Unix.rmdir (lease_root root);
  List.iter (fun owner ->
    let (_ : string) = refuses "a nonpositive expected owner is refused"
        (verify_owner exe root owner) in ()) [0; -1];
  let (_ : string) = refuses "the verifying helper cannot name itself as another owner"
      (run_exe "/bin/sh" root ["-c";
        "exec \"$1\" verify-lease-owner --base-path \"$2\" --owner-pid \"$$\"";
        "verify-self"; absolute exe; root]) in
  check bool "invalid and self observations create no lease paths" false
    (Sys.file_exists (lease_root root));
  let malformed_root = "not a lease directory\n" in
  write (lease_root root) malformed_root;
  let (_ : string) = refuses "an invalid lease boundary is not an owner proof"
      (verify_owner exe root (Unix.getpid ())) in
  check string "a rejected lease boundary is unchanged" malformed_root
    (read (lease_root root)))

let test_settings_kept_apart_refused exe () = with_workspace (fun root ->
  write_runtime_config root (seed ());
  let kept = Filename.concat root ".masc/runtime_params.json" in
  List.iter (fun text ->
    write kept text;
    let (_ : string) = passes ("a file that holds no setting: " ^ text) (run_helper exe root []) in
    ())
    [ ""; "{}\n" ];
  write kept {|{"slack.trigger_policy": "mention_only", "schedule.terminal_retention_days": 30}|};
  let output = refuses "settings left in the file are refused" (run_helper exe root []) in
  reports output kept;
  reports output "slack.trigger_policy, schedule.terminal_retention_days";
  List.iter (fun text ->
    write kept text;
    let (_ : string) = refuses ("a file nobody can read: " ^ text) (run_helper exe root []) in
    ())
    [ "{"; "[]" ];
  Sys.remove kept;
  let (_ : string) = passes "the check passes once the file is gone" (run_helper exe root []) in
  ())

let () =
  let exe = Sys.getenv "MASC_TEST_DEPLOYMENT_PREFLIGHT_EXE" in
  run "deployment runtime config"
    ["validate-runtime-config",
     [test_case "the shipped seed passes" `Quick (test_seed_passes exe);
      test_case "preview a replacement without changing the file checked by deployment" `Quick
        (test_preview_separate_from_deployment exe);
      test_case "preview resolves the proposal separately from an existing workspace" `Quick
        (test_preview_paths exe);
      test_case "a named default order must exist even in a new workspace" `Quick
        (test_named_order_must_exist exe);
      test_case "an escaping Skill source is refused" `Quick
        (test_invalid_source_refused exe);
      test_case "settings kept outside runtime.toml are refused" `Quick
        (test_settings_kept_apart_refused exe);
      test_case "a relative BasePath reads the real file" `Quick
        (test_relative_base_path_reads_the_file exe);
      test_case "an unknown Keeper setting is refused" `Quick
        (test_unknown_keeper_setting_refused exe);
      test_case "an unowned table blocks deployment, keys with warnings do not" `Quick
        (test_unowned_table_blocks_deployment exe);
      test_case "development Origins are checked before deployment" `Quick
        (test_dev_origin_settings exe);
      test_case "a step boot goes past is refused" `Quick (test_passed_over_step_refused exe);
      test_case "a configured order requires a default" `Quick
        (test_configured_order_requires_default exe);
      test_case "an account boot goes past is refused" `Quick
        (test_passed_over_account_refused exe);
      test_case "boot seeds a missing runtime.toml" `Quick
        (test_absent_is_seeded_by_boot exe);
      test_case "an unseeded absent runtime.toml needs an empty workspace" `Quick
        (test_absent_without_seeding_needs_empty_workspace exe);
      test_case "empty bootstrap follows boot's config-root decision" `Quick
        (test_empty_bootstrap_follows_boot exe);
      test_case "resolve-workspace follows masc's order" `Quick
        (test_resolve_workspace_follows_masc exe)];
     "maintenance",
     [test_case "the image sweep reads the workspace a .masc path names" `Quick
        (test_image_sweep_reads_the_named_workspace exe)];
     "kernel lease owner verification",
     [test_case "the real holder wins over advisory PID bytes and free files stay unchanged" `Quick
        (test_lease_owner_uses_kernel exe);
      test_case "an absent lease creates no paths" `Quick
        (test_lease_owner_absence_is_read_only exe);
      test_case "nonpositive and self owner expectations are refused" `Quick
        (test_lease_owner_rejects_invalid_and_self exe)];
     "signalled deployment command",
     [test_case "lease-run exits 128 plus the host signal number" `Quick
        (test_signalled_command_exit_code exe lease_run);
      test_case "lease-handoff preparation exits 128 plus the host signal number" `Quick
        (test_signalled_command_exit_code exe lease_handoff)]]
