(* Write and Edit over the remote lane.

   A stub stands in for the endpoint's CLI: it decodes the framed request,
   answers a patch-source read from a file beside itself, records a write
   frame, and reports the exit the mode says. The handler must send the
   right payload with the content on stdin, at the translated path, and
   must type its failures by the exit codes the scripts choose. *)

open Alcotest
open Masc

let write_all fd content =
  let bytes = Bytes.unsafe_of_string content in
  let rec loop offset =
    if offset < Bytes.length bytes
    then
      let wrote = Unix.write fd bytes offset (Bytes.length bytes - offset) in
      loop (offset + wrote)
  in
  loop 0
;;

let read_exact fd length =
  let bytes = Bytes.create length in
  let rec loop offset =
    if offset < length
    then
      let got = Unix.read fd bytes offset (length - offset) in
      if got = 0 then failwith "remote write stub: truncated frame" else loop (offset + got)
  in
  loop 0;
  Bytes.unsafe_to_string bytes
;;

let save path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)
;;

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let source_read_script =
  match Keeper_sandbox_read_backend.confined_read_argv
          ~confined:{ path = "/app/example"; root = "/app" } Whole_file with
  | _ :: _ :: script :: _ -> script
  | _ -> failwith "confined_read_argv has no script"
;;

let stub_main () =
  let frame_path = Sys.argv.(2) in
  let mode = Sys.argv.(3) in
  if Array.mem "--probe" Sys.argv
  then (
    write_all Unix.stdout
      (Exec_ssh_protocol.render_probe
         { name = "masc-exec-shim"
         ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
         ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
         ; release = None
         ; source_identity = None
         ; boot_id = None
         } ^ "\n");
    exit 0);
  let header = read_exact Unix.stdin 8 in
  let body_len = Bytes.get_int64_be (Bytes.unsafe_of_string header) 0 |> Int64.to_int in
  let frame = header ^ read_exact Unix.stdin body_len in
  let trailer ?exit ?signal ?shim_error () =
    Exec_ssh_protocol.render_trailer
      { v = Exec_ssh_protocol.newest; exit; signal; timed_out = false; shim_error
      ; observed_syscalls = [] }
  in
  match Exec_ssh_protocol.decode_request frame with
  | Error error ->
    write_all Unix.stderr (trailer ~shim_error:error ());
    exit 1
  | Ok (request, _stdin) ->
    let is_source_read =
      match request.argv with
      | _ :: _ :: script :: _ -> String.equal script source_read_script
      | _ -> false
    in
    if is_source_read
    then (
      save (frame_path ^ ".read") frame;
      let source = frame_path ^ ".source" in
      if Sys.file_exists (frame_path ^ ".read-fails")
      then (
        write_all Unix.stderr ("cat: read error: Input/output error\n" ^ trailer ~exit:1 ());
        exit 0)
      else if Sys.file_exists source
      then (
        write_all Unix.stdout (read_file source);
        write_all Unix.stderr (trailer ~exit:0 ());
        exit 0)
      else (
        write_all Unix.stderr
          (trailer
             ~exit:
               (Keeper_sandbox_read_backend.confined_open_exit
                  Keeper_sandbox_read_backend.Path_missing)
             ());
        exit 0))
    else (
      save (frame_path ^ ".write") frame;
      match mode with
      | "ok" ->
        write_all Unix.stderr (trailer ~exit:0 ());
        exit 0
      | "fail" ->
        write_all Unix.stderr ("mv: cannot move: No space left on device\n" ^ trailer ~exit:1 ());
        exit 0
      | "escape" ->
        write_all Unix.stderr
          (trailer ~exit:Keeper_tool_filesystem_remote_write.declared_root_escape_exit ());
        exit 0
      | "source-changed" ->
        write_all Unix.stderr
          (trailer ~exit:Keeper_tool_filesystem_remote_write.patch_source_changed_exit ());
        exit 0
      | "replaced" ->
        write_all Unix.stderr
          (trailer ~exit:Keeper_tool_filesystem_remote_write.declared_root_changed_exit ());
        exit 0
      | "unavailable" ->
        write_all Unix.stderr
          (trailer ~exit:Keeper_tool_filesystem_remote_write.declared_root_unresolved_exit ());
        exit 0
      | "append unfinished" ->
        write_all Unix.stderr
          (trailer ~exit:Keeper_tool_filesystem_remote_write.append_in_place_failed_exit ());
        exit 0
      | "killed" ->
        write_all Unix.stderr (trailer ~signal:9 ());
        exit 0
      | "rename killed" ->
        write_all Unix.stderr (trailer ~exit:(128 + 9) ());
        exit 0
      | other -> failwith ("unknown remote write stub mode: " ^ other))
;;

let shell_quote s = "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

let temp_dir () =
  let path = Filename.temp_file "masc-remote-write-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path
;;

let make_stub ~dir ~mode =
  let frame_path = Filename.concat dir ("frame-" ^ mode) in
  let script_path = Filename.concat dir ("cli-" ^ mode) in
  save script_path
    (Printf.sprintf "#!/bin/sh\nexec %s --remote-write-stub %s %s \"$@\"\n"
       (shell_quote Sys.executable_name)
       (shell_quote frame_path)
       (shell_quote mode));
  Unix.chmod script_path 0o755;
  script_path, frame_path
;;

let with_eio f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw f))
;;

type fixture =
  { config : Workspace.config
  ; meta : Keeper_meta_contract.keeper_meta
  ; endpoint : Keeper_sandbox_remote.t
  ; frame_path : string
  }

let fixture ~mode =
  let base = temp_dir () in
  Fs_compat.mkdir_p (Filename.concat base ".masc/playground/keeper-a");
  let keepers_dir = Filename.concat base ".masc/config/keepers" in
  Fs_compat.mkdir_p keepers_dir;
  save (Filename.concat keepers_dir "keeper-a.toml")
    {|[keeper]
instructions = "remote write test keeper"
sandbox_profile = "remote_ssh"
remote_endpoint = "build-box"
|};
  let config = Workspace.default_config base in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "keeper-a" ]) with
    | Error error -> fail error
    | Ok meta ->
      { meta with
        Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
      }
  in
  let cli, frame_path = make_stub ~dir:base ~mode in
  let endpoint =
    Keeper_sandbox_remote.of_container_exec ~base_path:base ~keeper_name:"keeper-a"
      ~remote_root:"/masc-work" ~gh_config_dir:"/identity/gh" ~injected_env:[]
      ~env_allowlist:[]
      ~connect_timeout_sec:1 ~max_concurrent_sessions:2
      { prefix =
          [ cli; "exec"; "-i"; "--user"; "501:20"; "-w"; "/masc-work"
          ; "--env"
          ; "MASC_EXEC_SHIM_CONFIG=/opt/masc-exec-shim/masc-exec-shim.conf"
          ; "masc-keeper-vm-keeper-a"
          ]
      ; probe_prefix = None
      ; container_name = "masc-keeper-vm-keeper-a"
      ; shim_path = "/opt/masc-exec-shim/masc-exec-shim"
      }
  in
  { config; meta; endpoint; frame_path }
;;

(* For the calls that name no declared path. The Gate is asked about none of
   them. *)
let no_declared_path =
  Keeper_tool_filesystem_remote_write.Authorize_declared_roots
    (fun ~endpoint:_ ~requested_target ~mode:_ ~content_source:_ ~content:_ ~patch:_ ->
      failf "the Gate was asked about %s" requested_target)
;;

let handle ?named f args =
  Keeper_tool_filesystem_remote_write.handle_with_endpoint
    ~declared_root_writes:no_declared_path
    ~named ~endpoint:f.endpoint ~config:f.config ~meta:f.meta ~args:(`Assoc args)
;;

let write_frame f =
  match Exec_ssh_protocol.decode_request (read_file (f.frame_path ^ ".write")) with
  | Ok decoded -> decoded
  | Error error -> fail error
;;

let completed (result : Keeper_tool_execution.t) =
  match result.disposition with
  | Tool_result.Completed () -> true
  | Tool_result.Deferred () | Tool_result.Failed _ -> false
;;

let failed_as class_ (result : Keeper_tool_execution.t) =
  match result.disposition with
  | Tool_result.Failed actual -> actual = class_
  | Tool_result.Completed () | Tool_result.Deferred () -> false
;;

let member key (result : Keeper_tool_execution.t) =
  Yojson.Safe.Util.member key (Yojson.Safe.from_string result.raw_output)
;;

let remote_root = "/masc-work/keeper-a"
let remote_target = remote_root ^ "/src/a.ml"

let test_overwrite_sends_content_on_stdin () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  let result =
    handle f
      [ "path", `String "src/a.ml"; "mode", `String "overwrite"; "content", `String "hello\n" ]
  in
  check bool "completed" true (completed result);
  check bool "ok" true (member "ok" result = `Bool true);
  check bool "mode" true (member "mode" result = `String "overwrite");
  check bool "via names the profile" true (member "via" result = `String "remote_ssh");
  check string "the returned path names the guest's file" remote_target
    (Yojson.Safe.Util.to_string (member "path" result));
  check bool "evidence records the write" true
    (Option.is_some result.file_change_evidence);
  let request, stdin = write_frame f in
  check (list string) "atomic replace payload at the translated path"
    (Keeper_tool_filesystem_remote_write.write_argv ~mode:Replace_whole ~root:remote_root
       ~remote_path:remote_target)
    request.argv;
  check string "content travels on stdin" "hello\n" stdin;
  check string "runs from the keeper root" "/masc-work/keeper-a" request.cwd
;;

(* The endpoint a call named holds its own copy of the Keeper's tree. The
   write lands there and carries its change evidence, and it names no file of
   the Keeper's workspace; the same write on the Keeper's own endpoint does. *)
let test_a_write_on_a_named_endpoint_names_no_workspace_file () =
  with_eio @@ fun () ->
  let write ?named () =
    let f = fixture ~mode:"ok" in
    let result =
      handle ?named f
        [ "path", `String "src/a.ml"; "mode", `String "overwrite"; "content", `String "hello\n" ]
    in
    check bool "completed" true (completed result);
    check bool "the bytes were sent" true (Sys.file_exists (f.frame_path ^ ".write"));
    check bool "evidence records the write" true (Option.is_some result.file_change_evidence);
    result
  in
  check bool "a write on the Keeper's own endpoint names its file" true
    (Option.is_some (write ()).file_target);
  check bool "a write on a named endpoint names no workspace file" true
    (Option.is_none (write ~named:"elsewhere" ()).file_target)
;;

let test_append_uses_the_append_payload () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  let result =
    handle f [ "path", `String "src/a.ml"; "mode", `String "append"; "content", `String "tail\n" ]
  in
  check bool "completed" true (completed result);
  check bool "append records no whole-file evidence" true
    (Option.is_none result.file_change_evidence);
  let request, stdin = write_frame f in
  check (list string) "append payload"
    (Keeper_tool_filesystem_remote_write.write_argv ~mode:Append_tail ~root:remote_root
       ~remote_path:remote_target)
    request.argv;
  check string "content" "tail\n" stdin
;;

let test_patch_reads_then_replaces () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  let source = "let x = 1\nlet y = 1\n" in
  save (f.frame_path ^ ".source") source;
  let result =
    handle f
      [ "path", `String "src/a.ml"; "mode", `String "patch"
      ; "old_string", `String "let x = 1"; "new_string", `String "let x = 2" ]
  in
  check bool "completed" true (completed result);
  check bool "mode" true (member "mode" result = `String "patch");
  check bool "edit evidence" true (Option.is_some result.file_change_evidence);
  let read_request, _ =
    match Exec_ssh_protocol.decode_request (read_file (f.frame_path ^ ".read")) with
    | Ok decoded -> decoded
    | Error error -> fail error
  in
  check (list string) "the source is read inside the Keeper's folder"
    (Keeper_sandbox_read_backend.confined_read_argv
       ~confined:{ path = remote_target; root = remote_root } Whole_file)
    read_request.argv;
  let request, stdin = write_frame f in
  check (list string) "patched content replaces the source that was read"
    (Keeper_tool_filesystem_remote_write.write_argv
       ~mode:(Replace_source { source = Agent_core_sha256.digest_string source })
       ~root:remote_root ~remote_path:remote_target)
    request.argv;
  check string "patched body" "let x = 2\nlet y = 1\n" stdin
;;

(* The memo tool makes the same patch call on every lane. A Keeper whose tree
   is on another machine leaves its memo there. *)
let test_a_memo_goes_above_its_line_on_the_endpoint () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  let source = "let x = 1\n  let y = 1\n" in
  save (f.frame_path ^ ".source") source;
  let memo = "(* masc(keeper-a): why one *)" in
  let result =
    handle f
      [ "path", `String "src/a.ml"; "mode", `String "patch"
      ; "insert_before_line", `Int 2; "insert_text", `String memo ]
  in
  check bool ("completed: " ^ result.raw_output) true (completed result);
  check bool "the answer names the line and the memo" true
    (member "insert_before_line" result = `Int 2 && member "inserted" result = `String memo);
  check bool "edit evidence" true (Option.is_some result.file_change_evidence);
  let request, stdin = write_frame f in
  check (list string) "it replaces the source that was read"
    (Keeper_tool_filesystem_remote_write.write_argv
       ~mode:(Replace_source { source = Agent_core_sha256.digest_string source })
       ~root:remote_root ~remote_path:remote_target)
    request.argv;
  check string "the memo is above line 2, indented like it"
    "let x = 1\n  (* masc(keeper-a): why one *)\n  let y = 1\n" stdin
;;

(* A text capture keeps the first 8 MiB and the last 256 KiB of an output, and
   a patch writes the whole file back. *)
let test_patch_keeps_every_byte_of_a_source_past_the_text_capture () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  let rest =
    String.init
      (Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes + 1)
      (fun i -> if i mod 80 = 0 then '\n' else Char.chr (Char.code 'a' + (i mod 26)))
  in
  save (f.frame_path ^ ".source") ("let x = 1" ^ rest);
  let result =
    handle f
      [ "path", `String "src/a.ml"; "mode", `String "patch"
      ; "old_string", `String "let x = 1"; "new_string", `String "let x = 2" ]
  in
  check bool "completed" true (completed result);
  let _, stdin = write_frame f in
  let expected = "let x = 2" ^ rest in
  check int "length of the written file" (String.length expected) (String.length stdin);
  check bool "every byte is written back" true (String.equal expected stdin)
;;

(* What a refused patch write answers, on a guest or SSH endpoint alike. *)
let check_a_changed_patch_source_is_a_rejection label f =
  save (f.frame_path ^ ".source") "let x = 1\n";
  let result =
    handle f
      [ "path", `String "src/a.ml"; "mode", `String "patch"
      ; "old_string", `String "let x = 1"; "new_string", `String "let x = 2" ]
  in
  check bool (label ^ ": workflow rejection") true
    (failed_as Tool_result.Workflow_rejection result);
  check bool (label ^ ": the file is known to be untouched") true
    (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
  check bool (label ^ ": no edit is recorded") true (Option.is_none result.file_change_evidence)
;;

let test_a_patch_source_that_changed_is_a_rejection_before_any_effect () =
  with_eio @@ fun () ->
  check_a_changed_patch_source_is_a_rejection "guest" (fixture ~mode:"source-changed")
;;

let test_remote_patch_arguments_recover_but_write_failure_stays_runtime () =
  with_eio @@ fun () ->
  List.iter (fun mode ->
    let f = fixture ~mode in
    save (f.frame_path ^ ".source") "let x = 1\n";
    let edit old_string = handle f
        [ "path", `String "src/a.ml"; "mode", `String "patch"
        ; "old_string", `String old_string; "new_string", `String "let x = 2" ] in
    check bool "stale patch is workflow rejection" true
      (failed_as Tool_result.Workflow_rejection (edit "stale"));
    check bool "rejection does not write" false (Sys.file_exists (f.frame_path ^ ".write"));
    let corrected = edit "let x = 1" in
    check bool "corrected input reaches the write boundary" true
      (Sys.file_exists (f.frame_path ^ ".write"));
    match mode with
    | "ok" -> check bool "corrected patch succeeds" true (completed corrected)
    | _ -> check bool "actual write failure remains runtime" true
        (failed_as Tool_result.Runtime_failure corrected)) ["ok"; "fail"]
;;

let test_identical_remote_patch_does_not_write () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  save (f.frame_path ^ ".source") "let x = 1\n";
  let result = handle f
      [ "path", `String "src/a.ml"; "mode", `String "patch"
      ; "old_string", `String "let x = 1"; "new_string", `String "let x = 1" ] in
  check bool "completed without change" true (completed result);
  check bool "changed false" true (member "changed" result = `Bool false);
  check bool "zero bytes" true (member "bytes_written" result = `Int 0);
  check bool "no write dispatch" false (Sys.file_exists (f.frame_path ^ ".write"));
  check bool "no change evidence" true (Option.is_none result.file_change_evidence)
;;

let test_patch_without_a_source_is_a_workflow_rejection () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  let result =
    handle f
      [ "path", `String "src/missing.ml"; "mode", `String "patch"
      ; "old_string", `String "a"; "new_string", `String "b" ]
  in
  check bool "workflow rejection" true (failed_as Tool_result.Workflow_rejection result);
  check bool "names the fix" true
    (Astring.String.is_infix ~affix:"call Write with its full content" result.raw_output);
  (* Edit pins mode=patch and closes its schema, so a hint naming a mode
     field would send the caller to a parameter it cannot send. *)
  check bool "does not name a mode field" false
    (Astring.String.is_infix ~affix:"mode=" result.raw_output);
  check bool "nothing was written" false (Sys.file_exists (f.frame_path ^ ".write"))
;;

let test_endpoint_failure_is_a_runtime_failure () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"fail" in
  let result =
    handle f [ "path", `String "src/a.ml"; "mode", `String "overwrite"; "content", `String "x" ]
  in
  check bool "runtime failure" true (failed_as Tool_result.Runtime_failure result);
  check bool "carries the endpoint's stderr" true
    (Astring.String.is_infix ~affix:"No space left" result.raw_output)
;;

(* The endpoint may find that a name in the Keeper's folder is not a place in it,
   or that it is a folder: the call is wrong, not the endpoint. A payload that
   ends before its rename wrote no file, and the failure says so. Text that was
   on its way into the file itself, and a killed command, prove nothing. *)
let test_a_failed_write_in_the_keepers_folder_says_what_is_known () =
  with_eio @@ fun () ->
  List.iter
    (fun (stub, mode, class_, effect_disposition) ->
       let result =
         handle (fixture ~mode:stub)
           [ "path", `String "app/config.py"; "mode", `String mode; "content", `String "x" ]
       in
       check bool (stub ^ " has its own class") true (failed_as class_ result);
       check bool (stub ^ " says what is known of the file") true
         (result.failure_effect_disposition = effect_disposition);
       check bool (stub ^ " says that nothing was written only when that is known")
         (effect_disposition = Tool_result.Proven_pre_effect)
         (List.exists
            (fun affix -> Astring.String.is_infix ~affix result.raw_output)
            [ "No file was written"; "Nothing was written" ]);
       check bool "no write is recorded" true (Option.is_none result.file_change_evidence))
    [ "escape", "overwrite", Tool_result.Policy_rejection, Tool_result.Proven_pre_effect
    ; "replaced", "overwrite", Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect
    ; "unavailable", "append", Tool_result.Runtime_failure, Tool_result.Proven_pre_effect
    ; "fail", "append", Tool_result.Runtime_failure, Tool_result.Proven_pre_effect
    ; ( "append unfinished", "append", Tool_result.Runtime_failure
      , Tool_result.Effect_outcome_unknown )
    ; "killed", "append", Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
    ; "rename killed", "overwrite", Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
    ]
;;

let test_jail_and_mode_are_enforced_before_any_payload () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  let escape =
    handle f [ "path", `String "../keeper-b/x"; "mode", `String "overwrite"; "content", `String "x" ]
  in
  check bool "escape is refused" false (completed escape);
  let no_mode = handle f [ "path", `String "src/a.ml"; "content", `String "x" ] in
  check bool "absent mode is a policy rejection" true
    (failed_as Tool_result.Policy_rejection no_mode);
  check bool "no payload was sent" false (Sys.file_exists (f.frame_path ^ ".write"))
;;

(* #38593: a path the keeper's tree refuses may be under the endpoint's
   declared roots ([allowed_paths]). *)
let endpoint_config ~host =
  Exec_ssh_endpoint.
    { name = "build-box"
    ; host
    ; user = "masc"
    ; port = default_port
    ; identity_file = default_identity_file ~name:"build-box"
    ; known_hosts_file = default_known_hosts_file ~name:"build-box"
    ; remote_root = "/srv/masc/playground"
    ; connect_timeout_sec = 1
    ; max_concurrent_sessions = 2
    ; env_allowlist = []
    ; channel = Exec_ssh_endpoint.Shell; tenant = None
    ; private_home = false
    ; allowed_paths = [ "/app" ]
    }
;;

(* The guest fixture's stub as the shim of SSH endpoints. Every ssh leaves its
   argv, so a test can say which host a call was sent to. *)
let install_ssh f ~mode =
  let base = f.config.Workspace.base_path in
  Ssh_stand_in.install ~dir:base
    ~on_dial:
      (Printf.sprintf "printf '%%s\\n' \"$*\" >> %s" (shell_quote (f.frame_path ^ ".argv")))
    ~shim:
      (Printf.sprintf "#!/bin/sh\nexec %s \"$@\"\n"
         (shell_quote (Filename.concat base ("cli-" ^ mode))))
    ()
;;

(* The keeper's endpoint is an OpenSSH one. *)
let ssh_fixture endpoint ~mode =
  let f = fixture ~mode in
  let base = f.config.Workspace.base_path in
  let identity_file = Filename.concat base "id" in
  let known_hosts_file = Filename.concat base "known_hosts" in
  List.iter Ssh_stand_in.save_key [ identity_file; known_hosts_file ];
  let endpoint =
    Keeper_sandbox_remote.of_openssh ~base_path:base ~keeper_name:"keeper-a"
      { endpoint; workspace_keeper = None; ssh_bin = install_ssh f ~mode; identity_file; known_hosts_file }
  in
  { f with endpoint }
;;

(* It declares /app. *)
let declared_fixture ~mode = ssh_fixture (endpoint_config ~host:"host-a.invalid") ~mode

let test_a_changed_patch_source_is_a_rejection_over_ssh () =
  with_eio @@ fun () ->
  check_a_changed_patch_source_is_a_rejection "SSH" (declared_fixture ~mode:"source-changed")
;;

let test_ssh_success_names_the_endpoint_file () =
  with_eio @@ fun () ->
  let endpoint_path = "/srv/masc/playground/keeper-a/src/a.ml" in
  List.iter
    (fun (mode, path, fields, writes) ->
      let f = declared_fixture ~mode:"ok" in
      save (f.frame_path ^ ".source") "before\n";
      let result = handle f ([ "path", `String path; "mode", `String mode ] @ fields) in
      check bool "completed" true (completed result);
      check string "the returned path names the captured endpoint's file" endpoint_path
        (Yojson.Safe.Util.to_string (member "path" result));
      check bool "SSH response route" true (member "via" result = `String "remote_ssh");
      check bool "only changed operations write" writes
        (Sys.file_exists (f.frame_path ^ ".write"));
      if writes then (
        let request, _ = write_frame f in
        check string "response and actual write name the same file" endpoint_path
          (List.hd (List.rev request.argv))))
    [ "overwrite", "src/a.ml", [ "content", `String "after\n" ], true
    ; "append", endpoint_path, [ "content", `String "tail\n" ], true
    ; "patch", endpoint_path,
      [ "old_string", `String "before"; "new_string", `String "after" ], true
    ; "patch", endpoint_path,
      [ "old_string", `String "before"; "new_string", `String "before" ], false
    ]
;;

(* Runs the handler with a Gate that answers [decision] and records what it
   was asked: endpoint, target, mode, bytes, and whether it was a patch. *)
let handle_declared ?(while_deciding = Fun.id) f ~decision args =
  let asked = ref [] in
  let authorize ~endpoint ~requested_target ~mode ~content_source:_ ~content ~patch =
    asked :=
      ( endpoint.Exec_ssh_endpoint.host
      , requested_target
      , Keeper_tool_write_mode.to_string mode
      , content
      , Option.is_some patch )
      :: !asked;
    while_deciding ();
    Ok decision
  in
  let result =
    Keeper_tool_filesystem_remote_write.handle_with_endpoint
      ~declared_root_writes:
        (Keeper_tool_filesystem_remote_write.Authorize_declared_roots authorize)
      ~named:None ~endpoint:f.endpoint ~config:f.config ~meta:f.meta ~args:(`Assoc args)
  in
  result, List.rev !asked
;;

let allow =
  Keeper_gate.Allow { Keeper_gate.source = Keeper_gate.Keeper_always_allow; audit_receipts = [] }
;;

let asked_testable = Alcotest.(list (pair (pair string string) (pair string (pair string bool))))

let asked_as_pairs asked =
  List.map
    (fun (endpoint, target, mode, content, patched) ->
      (endpoint, target), (mode, (content, patched)))
    asked
;;

let nothing_written f = not (Sys.file_exists (f.frame_path ^ ".write"))

let test_declared_root_write_lands_when_the_gate_allows () =
  with_eio @@ fun () ->
  let f = declared_fixture ~mode:"ok" in
  let result, asked =
    handle_declared f ~decision:allow
      [ "path", `String "/app/out.txt"; "mode", `String "overwrite"; "content", `String "done\n" ]
  in
  check bool "completed" true (completed result);
  check bool "the path is the endpoint's" true (member "path" result = `String "/app/out.txt");
  check bool "the authorization travels with the result" true (Option.is_some result.metadata);
  check asked_testable "the Gate was asked once, with the endpoint path and bytes"
    [ ("host-a.invalid", "/app/out.txt"), ("overwrite", ("done\n", false)) ]
    (asked_as_pairs asked);
  let request, stdin = write_frame f in
  check (list string) "written at the endpoint path as itself"
    (Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode:Replace_whole
       ~endpoint_path:"/app/out.txt" ~roots:[ "/app" ])
    request.argv;
  check string "content" "done\n" stdin
;;

(* /tmp is closed unless declared in allowed_paths. When an operator declares
   /tmp or a subfolder below it, anyone on that machine can leave a link there,
   so a payload written there may end only in that admitting root. A link out
   of a root outside /tmp may lead to any other root the operator chose. *)
let test_a_tmp_write_requires_allowed_paths_and_stays_in_tmp () =
  with_eio @@ fun () ->
  List.iter
    (fun allowed_paths ->
      let f =
        ssh_fixture ~mode:"ok"
          { (endpoint_config ~host:"host-a.invalid") with
            Exec_ssh_endpoint.allowed_paths
          }
      in
      let result, asked =
        handle_declared f ~decision:allow
          [ "path", `String "/tmp/pr_body.md"
          ; "mode", `String "overwrite"
          ; "content", `String "done\n"
          ]
      in
      check bool "refused without /tmp in allowed_paths" true
        (failed_as Tool_result.Policy_rejection result);
      check int "the Gate is not asked" 0 (List.length asked);
      check bool "nothing written" true (nothing_written f))
    [ []; [ "/app" ] ];
  List.iter
    (fun (allowed_paths, path, roots) ->
      let f =
        ssh_fixture ~mode:"ok"
          { (endpoint_config ~host:"host-a.invalid") with
            Exec_ssh_endpoint.allowed_paths
          }
      in
      let result, asked =
        handle_declared f ~decision:allow
          [ "path", `String path; "mode", `String "overwrite"; "content", `String "done\n" ]
      in
      check bool "completed" true (completed result);
      check asked_testable "the Gate was asked once, with the endpoint path and bytes"
        [ ("host-a.invalid", path), ("overwrite", ("done\n", false)) ]
        (asked_as_pairs asked);
      let request, stdin = write_frame f in
      check (list string) "the payload is held to these roots"
        (Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode:Replace_whole
           ~endpoint_path:path ~roots)
        request.argv;
      check string "content" "done\n" stdin)
    [ [ "/tmp"; "/app" ], "/tmp/pr_body.md", [ "/tmp" ]
    ; [ "/tmp"; "/app" ], "/app/out.txt", [ "/tmp"; "/app" ]
    ; [ "/tmp/team"; "/app" ], "/tmp/team/pr_body.md", [ "/tmp/team" ]
    ]
;;

let test_declared_root_write_waits_when_the_gate_defers () =
  with_eio @@ fun () ->
  let f = declared_fixture ~mode:"ok" in
  let deferred =
    Keeper_gate.Deferred
      { operation = Keeper_gate.filesystem_write_gate_operation
      ; approval_id = "approval-1"
      ; reason = Keeper_gate.Human_requested
      ; audit_receipts = []
      }
  in
  let result, asked =
    handle_declared f ~decision:deferred
      [ "path", `String "/app/out.txt"; "mode", `String "overwrite"; "content", `String "done\n" ]
  in
  check bool "deferred" true
    (match result.disposition with
     | Tool_result.Deferred () -> true
     | Tool_result.Completed () | Tool_result.Failed _ -> false);
  check int "asked once" 1 (List.length asked);
  check bool "nothing written" true (nothing_written f)
;;

(* The judge of a tool cable stopped the write, or the Gate could not decide it:
   nothing is written, that is known, and the Keeper reads why. *)
let test_declared_root_write_that_may_not_run () =
  with_eio @@ fun () ->
  let stopped =
    Keeper_gate.Refused
      { Keeper_gate.taken =
          { Keeper_gate.patch_id = "a-patch"
          ; cable_id = "a-cable"
          ; judge_id = "a-judge"
          ; call_id = "a-call"
          }
      ; stop =
          Tool_cable_laws.Stop_judged
            (Patch_walk_laws.Off_instructions, "nobody asked for this file")
      }
  in
  let undecided =
    Keeper_gate.Unavailable
      (Keeper_gate.Approval_grant_consumption_in_progress "approval-1")
  in
  List.iter
    (fun (label, decision, class_, says) ->
      let f = declared_fixture ~mode:"ok" in
      let result, asked =
        handle_declared f ~decision
          [ "path", `String "/app/out.txt"
          ; "mode", `String "overwrite"
          ; "content", `String "done\n"
          ]
      in
      check bool (label ^ ": it failed") true (failed_as class_ result);
      check bool (label ^ ": before any effect") true
        (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
      check bool (label ^ ": it says why") true
        (String_util.contains_substring result.raw_output says);
      check int (label ^ ": asked once") 1 (List.length asked);
      check bool (label ^ ": nothing written") true (nothing_written f))
    [ "stopped", stopped, Tool_result.Workflow_rejection, "nobody asked for this file"
    ; "undecided", undecided, Tool_result.Dependency_unavailable, "gate_unavailable"
    ]
;;

(* The Gate that such a write really asks, with a patch's judge before it. *)
let test_a_tool_cable_decides_a_declared_root_write () =
  with_eio @@ fun () ->
  let f = declared_fixture ~mode:"ok" in
  let base_path = f.config.Workspace.base_path in
  let reset = Keeper_approval_queue.For_testing.reset_runtime_state in
  reset ();
  Fun.protect ~finally:reset @@ fun () ->
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue_result.install_error_to_string error));
  Tool_cable_fixture.(
    write ~base_path (patch ~keeper:f.meta.Keeper_meta_contract.name ()));
  let write () =
    Keeper_tool_filesystem_remote_write.handle_with_endpoint
      ~declared_root_writes:
        (Keeper_tool_filesystem_runtime_write_gate.declared_root_writes ~config:f.config
           ~meta:f.meta ())
      ~named:None ~endpoint:f.endpoint ~config:f.config ~meta:f.meta
      ~args:
        (`Assoc
           [ "path", `String "/app/out.txt"
           ; "mode", `String "overwrite"
           ; "content", `String "done\n"
           ])
  in
  Tool_cable_fixture.(with_host (fun () -> stops ~note:"nobody asked for this file"))
    (fun heard ->
      check bool "stopped" true (failed_as Tool_result.Workflow_rejection (write ()));
      check bool "nothing written" true (nothing_written f);
      check string "the judge was told that it persists"
        (Outside_text_vocabulary.effect_name Outside_text_laws.Persists)
        (Yojson.Safe.Util.to_string (Tool_cable_fixture.shown heard "effect")));
  Tool_cable_fixture.(with_host (fun () -> lets_run)) (fun _ ->
    check bool "let run" true (completed (write ())));
  check string "written once it was let run" "done\n" (snd (write_frame f))
;;

let test_undeclared_path_is_refused_without_asking () =
  with_eio @@ fun () ->
  let f = declared_fixture ~mode:"ok" in
  let result, asked =
    handle_declared f ~decision:allow
      [ "path", `String "/etc/cron.d/x"; "mode", `String "overwrite"; "content", `String "x" ]
  in
  check bool "the caller's path is refused" true (failed_as Tool_result.Policy_rejection result);
  check int "the Gate is not asked" 0 (List.length asked);
  check bool "nothing written" true (nothing_written f)
;;

let test_declared_root_patch_asks_with_the_patched_body () =
  with_eio @@ fun () ->
  let f = declared_fixture ~mode:"ok" in
  let source = "a = 1\nb = 1\n" in
  save (f.frame_path ^ ".source") source;
  let result, asked =
    handle_declared f ~decision:allow
      [ "path", `String "/app/conf.py"; "mode", `String "patch"
      ; "old_string", `String "a = 1"; "new_string", `String "a = 2" ]
  in
  check bool "completed" true (completed result);
  check asked_testable "the Gate sees the patched file"
    [ ("host-a.invalid", "/app/conf.py"), ("patch", ("a = 2\nb = 1\n", true)) ]
    (asked_as_pairs asked);
  let read_request, _ =
    match Exec_ssh_protocol.decode_request (read_file (f.frame_path ^ ".read")) with
    | Ok decoded -> decoded
    | Error error -> fail error
  in
  check (list string) "the source read carries the declared root first"
    (Keeper_sandbox_read_backend.confined_read_argv
       ~confined:{ path = "/app/conf.py"; root = "/app" } Whole_file)
    read_request.argv;
  let request, stdin = write_frame f in
  check (list string) "replaced at the endpoint path"
    (Keeper_tool_filesystem_remote_write.declared_root_write_argv
       ~mode:(Replace_source { source = Agent_core_sha256.digest_string source })
       ~endpoint_path:"/app/conf.py" ~roots:[ "/app" ])
    request.argv;
  check string "patched body" "a = 2\nb = 1\n" stdin
;;

(* The file is read again before the write. The Keeper reads what that reading
   found: another edit settles a change and does not help when the endpoint
   cannot read the file. *)
let test_a_declared_root_patch_is_not_written_over_a_later_change () =
  with_eio @@ fun () ->
  let module Guidance = Keeper_tool_filesystem_guidance in
  List.iter
    (fun (label, meanwhile, class_, says) ->
      let f = declared_fixture ~mode:"ok" in
      save (f.frame_path ^ ".source") "a = 1\nb = 1\n";
      let result, asked =
        handle_declared f ~decision:allow
          ~while_deciding:(fun () -> meanwhile f.frame_path)
          [ "path", `String "/app/conf.py"; "mode", `String "patch"
          ; "old_string", `String "a = 1"; "new_string", `String "a = 2" ]
      in
      check int (label ^ ": the Gate was asked") 1 (List.length asked);
      check bool (label ^ ": the edit is refused") true (failed_as class_ result);
      check bool (label ^ ": it says why: " ^ result.raw_output) true
        (Astring.String.is_infix ~affix:says
           (Yojson.Safe.Util.to_string (member "error" result)));
      check bool (label ^ ": nothing took effect") true
        (nothing_written f
         && result.failure_effect_disposition = Tool_result.Proven_pre_effect))
    [ ( "changed"
      , (fun frame_path -> save (frame_path ^ ".source") "a = 1\nb = 2\n")
      , Tool_result.Workflow_rejection
      , Guidance.patch_source_changed_text () )
    ; ( "gone"
      , (fun frame_path -> Sys.remove (frame_path ^ ".source"))
      , Tool_result.Workflow_rejection
      , Guidance.patch_target_missing_text () )
    ; ( "unreadable"
      , (fun frame_path -> save (frame_path ^ ".read-fails") "")
      , Tool_result.Runtime_failure
      , "Input/output error" )
    ]
;;

(* The write may wait for another write of the same file, and an edit reads its
   file again after the Gate's answer. The client can take the call back by then,
   and may have made it again. *)
let test_a_withdrawn_call_writes_nothing () =
  with_eio @@ fun () ->
  let edit =
    [ "path", `String "/app/conf.py"; "mode", `String "patch"
    ; "old_string", `String "a = 1"; "new_string", `String "a = 2" ]
  in
  let overwrite =
    [ "path", `String "/app/out.txt"; "mode", `String "overwrite"; "content", `String "x" ]
  in
  let writes_nothing label ~before ~while_deciding ~asked args =
    let f = declared_fixture ~mode:"ok" in
    save (f.frame_path ^ ".source") "a = 1\n";
    let call = Runtime_tool_withdrawal.create () in
    before call;
    let result, questions =
      Runtime_tool_withdrawal.during call (fun () ->
        handle_declared f ~decision:allow
          ~while_deciding:(fun () -> while_deciding call)
          args)
    in
    check int (label ^ ": the Gate was asked") asked (List.length questions);
    check bool (label ^ ": it is refused as withdrawn") true
      (failed_as Tool_result.Dependency_unavailable result
       && member "error" result
          = `String
              (Keeper_tool_filesystem_guidance.text
                 Keeper_tool_filesystem_guidance.Withdrawn_before_write));
    check bool (label ^ ": nothing took effect") true
      (nothing_written f
       && result.failure_effect_disposition = Tool_result.Proven_pre_effect)
  in
  let withdraw = Runtime_tool_withdrawal.withdraw in
  List.iter
    (fun (label, args) ->
      writes_nothing label ~before:withdraw ~while_deciding:ignore ~asked:0 args)
    [ "an edit, before its turn", edit; "a new file, before its turn", overwrite ];
  writes_nothing "an edit, before it is written" ~before:ignore ~while_deciding:withdraw
    ~asked:1 edit
;;

(* Only the endpoint the write runs on can declare a root. A runtime.toml that
   declares /app or /tmp does not make a guest endpoint's refused path writable. *)
let test_a_guest_endpoint_declares_no_roots () =
  with_eio @@ fun () ->
  let f = fixture ~mode:"ok" in
  save
    (Filename.concat f.config.Workspace.base_path ".masc/config/runtime.toml")
    (Exec_ssh_endpoint.to_toml (endpoint_config ~host:"host-a.invalid"));
  List.iter
    (fun path ->
       let result, asked =
         handle_declared f ~decision:allow
           [ "path", `String path; "mode", `String "overwrite"; "content", `String "x" ]
       in
       check bool (path ^ " refused") true (failed_as Tool_result.Policy_rejection result);
       check int "the Gate is not asked" 0 (List.length asked);
       check bool "nothing written" true (nothing_written f))
    [ "/app/out.txt"; "/tmp/out.txt" ]
;;

let test_declared_root_escape_is_refused_as_the_callers () =
  with_eio @@ fun () ->
  let f = declared_fixture ~mode:"escape" in
  let result, asked =
    handle_declared f ~decision:allow
      [ "path", `String "/app/linkdir/out.txt"; "mode", `String "overwrite"; "content", `String "x" ]
  in
  check int "the Gate was asked for the lexical path" 1 (List.length asked);
  check bool "a path that leads out through a link is the caller's" true
    (failed_as Tool_result.Policy_rejection result);
  check bool "the refusal says what happened" true
    (let raw = result.raw_output and needle = "path_outside_declared_root" in
     let n = String.length needle in
     let rec from i = i + n <= String.length raw && (String.sub raw i n = needle || from (i + 1)) in
     from 0)
;;

(* The rename is the payload's last step, so one that ran and failed wrote no
   file. The failure has to say so: an approved write that ends here is not one
   whose outcome nobody knows. When it or its rename was killed, nothing is
   proven. *)
let test_a_failed_payload_proves_that_nothing_was_written () =
  with_eio @@ fun () ->
  List.iter
    (fun (mode, class_, effect_disposition) ->
       let result, _ =
         handle_declared (declared_fixture ~mode) ~decision:allow
           [ "path", `String "/app/out.txt"; "mode", `String "overwrite"; "content", `String "x" ]
       in
       check bool (mode ^ " has its own class") true (failed_as class_ result);
       check bool (mode ^ " says what is known of the file") true
         (result.failure_effect_disposition = effect_disposition))
    [ "escape", Tool_result.Policy_rejection, Tool_result.Proven_pre_effect
    ; "replaced", Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect
    ; "unavailable", Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect
    ; "fail", Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect
    ; "killed", Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
    ; "rename killed", Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
    ]
;;

(* The declared-root payloads, run here as the endpoint would run them,
   against real symbolic links. The process runner is the server's own: once
   an earlier case in this executable has installed a SIGCHLD handler, as a
   full run does and a lone case does not, a bare [Unix.waitpid] here is cut
   short by EINTR; the runner polls the child and retries EINTR. *)
let run_payload ?timeout_sec ?env ~stdin argv =
  match argv with
  | "sh" :: _ ->
    let status, stdout, stderr =
      Process_eio.run_argv_with_stdin_and_status_split ?timeout_sec ?env ~stdin_content:stdin argv
    in
    print_string stdout;
    prerr_string stderr;
    status
  | _ -> fail "the payload is not an sh command"
;;

(* The payloads are written for the endpoint's GNU userland: [mv -T] and
   [stat -L -c], and for Linux's [/proc/self/fd]. macOS has no [/proc], and the
   BSD tools it ships take none of those forms, so there the payload's write step
   fails whatever a case checks, and the cases below that run it fail for that
   alone. They skip on macOS when the forms are missing, and on no other host:
   anywhere else a missing form is a failure to see, not a reason to go quiet.
   The forms are tried on scratch files and not through the payload, so a payload
   that breaks on a GNU host still fails the cases. *)
let host_is_macos () =
  run_payload ~stdin:"" [ "sh"; "-c"; "[ \"$(uname -s)\" = Darwin ]" ] = Unix.WEXITED 0
;;

let host_takes_the_payload_forms () =
  let dir = temp_dir () in
  match
    run_payload ~stdin:""
      [ "sh"
      ; "-c"
      ; "cd \"$1\" && [ -e /proc/self/fd/0 ] && : > a && : > b && stat -L -c %a a \
         && mv -f -T a b"
      ; "sh"
      ; dir
      ]
  with
  | Unix.WEXITED 0 -> true
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false
;;

let skip_on_macos_without_the_payload_forms () =
  if host_is_macos () && not (host_takes_the_payload_forms ())
  then (
    prerr_endline
      "skipped: this macOS host has no /proc/self/fd, or its mv or stat does not \
       take the GNU forms the declared-root payload uses";
    skip ())
;;

let test_declared_payload_does_not_follow_a_link_out_of_the_root () =
  skip_on_macos_without_the_payload_forms ();
  let root = temp_dir () in
  let app = Filename.concat root "app" in
  let outside = Filename.concat root "outside" in
  Unix.mkdir app 0o700;
  Unix.mkdir outside 0o700;
  let victim = Filename.concat outside "out.txt" in
  save victim "original";
  Unix.symlink outside (Filename.concat app "linkdir");
  Unix.symlink victim (Filename.concat app "link.txt");
  let payload mode path content =
    run_payload ~stdin:content
      (Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode
         ~endpoint_path:(Filename.concat app path) ~roots:[ app ])
  in
  let escaped = Unix.WEXITED Keeper_tool_filesystem_remote_write.declared_root_escape_exit in
  let overwrite = Keeper_tool_filesystem_remote_write.Replace_whole in
  let append = Keeper_tool_filesystem_remote_write.Append_tail in
  check bool "overwrite through a linked directory" true
    (payload overwrite "linkdir/out.txt" "x" = escaped);
  check bool "append through a linked directory" true
    (payload append "linkdir/out.txt" "x" = escaped);
  check bool "append to a linked file" true (payload append "link.txt" "x" = escaped);
  check bool "a new directory behind a link" true
    (payload overwrite "linkdir/new/deep.txt" "x" = escaped);
  check string "the file outside the root is untouched" "original" (read_file victim);
  check bool "no directory was made behind the link" false
    (Sys.file_exists (Filename.concat outside "new"));
  check bool "a path inside the root is written" true
    (payload overwrite "sub/ok.txt" "hello" = Unix.WEXITED 0);
  check string "with the bytes" "hello" (read_file (Filename.concat app "sub/ok.txt"));
  check bool "and appended to" true (payload append "sub/ok.txt" "+more" = Unix.WEXITED 0);
  check string "in place" "hello+more" (read_file (Filename.concat app "sub/ok.txt"));
  (* A name ending in a newline: a [$(...)] capture would drop it and resolve
     [x\n] as [x], which here is a link out of the root. *)
  let newline_dir = Filename.concat app "x\n" in
  Unix.mkdir newline_dir 0o700;
  Unix.symlink newline_dir (Filename.concat app "l");
  Unix.symlink outside (Filename.concat app "x");
  check bool "a directory whose name ends in a newline is written in" true
    (payload overwrite "l/nl.txt" "kept" = Unix.WEXITED 0);
  check string "inside the root" "kept" (read_file (Filename.concat newline_dir "nl.txt"));
  check bool "not behind the look-alike link" false
    (Sys.file_exists (Filename.concat outside "nl.txt"));
  Unix.mkdir (Filename.concat app "d.txt") 0o700;
  check bool "a target that is a directory" true (payload overwrite "d.txt" "x" = escaped);
  check bool "a root that does not exist is not an escape" true
    (run_payload ~stdin:"x"
       (Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode:overwrite
          ~endpoint_path:(Filename.concat root "absent/f.txt")
          ~roots:[ Filename.concat root "absent" ])
     = Unix.WEXITED Keeper_tool_filesystem_remote_write.declared_root_unresolved_exit)
;;

(* The file a patch was made from can hold other bytes by the time of the write,
   as many as before. A link can lead to another file by then. *)
let test_patch_payload_replaces_only_the_bytes_that_were_read () =
  skip_on_macos_without_the_payload_forms ();
  let source = "one two three" in
  let changed = Unix.WEXITED Keeper_tool_filesystem_remote_write.patch_source_changed_exit in
  let payload argv_of ~dir ~file read =
    run_payload ~stdin:"patched"
      (argv_of ~dir ~file
         (Keeper_tool_filesystem_remote_write.Replace_source
            { source = Agent_core_sha256.digest_string read }))
  in
  let check_payload name argv_of =
    let dir = Unix.realpath (temp_dir ()) in
    let file = Filename.concat dir "a.txt" in
    save file source;
    List.iter
      (fun (what, read) ->
        check bool (name ^ ": " ^ what ^ " replaces nothing") true
          (payload argv_of ~dir ~file read = changed);
        check string (name ^ ": the file keeps its bytes") source (read_file file);
        check (array string) (name ^ ": nothing is left beside it") [| "a.txt" |]
          (Sys.readdir dir))
      [ "a read that lost its end", "one two thre"; "a read of other bytes", "one two four!" ];
    check bool (name ^ ": the read of this file replaces it") true
      (payload argv_of ~dir ~file source = Unix.WEXITED 0);
    check string (name ^ ": with the patched bytes") "patched" (read_file file);
    Sys.remove file;
    check bool (name ^ ": a file that is gone is not made again") true
      (payload argv_of ~dir ~file source = changed);
    check (array string) (name ^ ": and its folder stays empty") [||] (Sys.readdir dir)
  in
  let keeper_tree ~dir ~file mode =
    Keeper_tool_filesystem_remote_write.write_argv ~mode ~root:dir ~remote_path:file
  in
  check_payload "Keeper tree" keeper_tree;
  check_payload "declared root" (fun ~dir ~file mode ->
    Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode ~endpoint_path:file
      ~roots:[ dir ]);
  let dir = Unix.realpath (temp_dir ()) in
  let read = Filename.concat dir "read.txt" and other = Filename.concat dir "other.txt" in
  let link = Filename.concat dir "link.txt" in
  save read source;
  save other "one two four!";
  Unix.symlink "other.txt" link;
  check bool "a link that leads elsewhere since the read replaces nothing" true
    (payload keeper_tree ~dir ~file:link source = changed);
  check (list string) "both files keep their bytes" [ source; "one two four!" ]
    (List.map read_file [ read; other ])
;;

(* No Gate is asked for a write in the Keeper's folder, so its payload stays in
   that folder. A folder as the target is refused, and a link there means what
   it means to the host handler. *)
let test_a_write_in_the_keepers_folder_stays_in_it () =
  skip_on_macos_without_the_payload_forms ();
  let base = Unix.realpath (temp_dir ()) in
  let root = Filename.concat base "keeper-a" in
  let shared = Filename.concat base "shared" in
  let in_root name = Filename.concat root name in
  List.iter (fun dir -> Unix.mkdir dir 0o700) [ root; shared; in_root "docs" ];
  let shared_file = Filename.concat shared "config.py" in
  save shared_file "original";
  Unix.symlink shared (in_root "app");
  Unix.symlink shared_file (in_root "out.txt");
  save (in_root "notes.md") "notes";
  Unix.symlink "notes.md" (in_root "link.md");
  let payload mode name =
    run_payload ~stdin:"+text"
      (Keeper_tool_filesystem_remote_write.write_argv ~mode ~root ~remote_path:(in_root name))
  in
  let refused = Unix.WEXITED Keeper_tool_filesystem_remote_write.declared_root_escape_exit in
  let written = Unix.WEXITED 0 in
  let patch_of source =
    Keeper_tool_filesystem_remote_write.Replace_source
      { source = Agent_core_sha256.digest_string source }
  in
  let is_link name = (Unix.lstat (in_root name)).Unix.st_kind = Unix.S_LNK in
  List.iter
    (fun (name, mode) ->
      check bool (name ^ " on a folder") true (payload mode "docs" = refused);
      check (array string) (name ^ " leaves nothing in the folder") [||]
        (Sys.readdir (in_root "docs"));
      check bool (name ^ " through a linked folder") true (payload mode "app/config.py" = refused);
      check bool (name ^ " in a new folder behind the link") true
        (payload mode "app/new/deep.txt" = refused))
    Keeper_tool_filesystem_remote_write.
      [ "Overwrite", Replace_whole; "Patch", patch_of "original"; "Append", Append_tail ];
  check bool "Patch of a link that leads out" true
    (payload (patch_of "original") "out.txt" = refused);
  check bool "Append to a link that leads out" true (payload Append_tail "out.txt" = refused);
  check (array string) "nothing is made outside" [| "config.py" |] (Sys.readdir shared);
  check string "the file outside keeps its bytes" "original" (read_file shared_file);
  Unix.link shared_file (in_root "hard.py");
  check bool "Append to a hard link" true (payload Append_tail "hard.py" = written);
  check string "adds to the name in the folder" "original+text" (read_file (in_root "hard.py"));
  check string "and not to the file outside" "original" (read_file shared_file);
  check bool "Append to a link in the folder" true (payload Append_tail "link.md" = written);
  check string "adds to the file it leads to" "notes+text" (read_file (in_root "notes.md"));
  check bool "Patch of that link" true (payload (patch_of "notes+text") "link.md" = written);
  check string "replaces the file it leads to" "+text" (read_file (in_root "notes.md"));
  check bool "and keeps the link" true (is_link "link.md");
  save (in_root "notes.md") "notes";
  check bool "Overwrite of that link" true (payload Replace_whole "link.md" = written);
  check bool "puts a file in its place" false (is_link "link.md");
  check string "with the bytes" "+text" (read_file (in_root "link.md"));
  check string "and leaves the file it led to" "notes" (read_file (in_root "notes.md"));
  check bool "a new file in a new folder" true (payload Replace_whole "src/new/a.ml" = written);
  check string "is written" "+text" (read_file (in_root "src/new/a.ml"))
;;

let executable_on_path name =
  let dirs = String.split_on_char ':' (Option.value ~default:"" (Sys.getenv_opt "PATH")) in
  match
    List.find_opt
      (fun dir ->
        let candidate = Filename.concat dir name in
        Sys.file_exists candidate && not (Sys.is_directory candidate))
      dirs
  with
  | Some dir -> Filename.concat dir name
  | None -> fail (name ^ " is not on PATH")
;;

(* An environment whose PATH runs [command] through a shim: the shim runs
   [swap], a shell line, then the real [command]. The payload's first
   [command] after its check is where the test changes the tree under it. *)
let env_with_shim ~command ~swap =
  let dir = temp_dir () in
  let shim = Filename.concat dir command in
  save shim
    (Printf.sprintf "#!/bin/sh\n%s\nexec %s \"$@\"\n" swap
       (Filename.quote (executable_on_path command)));
  Unix.chmod shim 0o755;
  let path = dir ^ ":" ^ Option.value ~default:"" (Sys.getenv_opt "PATH") in
  Array.append
    [| "PATH=" ^ path |]
    (Array.of_list
       (List.filter
          (fun binding -> not (String.starts_with ~prefix:"PATH=" binding))
          (Array.to_list (Unix.environment ()))))
;;

(* What the endpoint's tree looks like can change between the payload's
   check and its write. A file outside the root keeps its bytes, and no
   directory appears there, whichever moment the change lands at. *)
let test_declared_payload_does_not_write_through_a_later_link () =
  skip_on_macos_without_the_payload_forms ();
  let root = temp_dir () in
  let app = Filename.concat root "app" in
  let outside = Filename.concat root "outside" in
  Unix.mkdir app 0o700;
  Unix.mkdir outside 0o700;
  let victim = Filename.concat outside "out.txt" in
  save victim "original";
  let payload ?env mode path content =
    run_payload ?env ~stdin:content
      (Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode
         ~endpoint_path:(Filename.concat app path) ~roots:[ app ])
  in
  let changed = Unix.WEXITED Keeper_tool_filesystem_remote_write.declared_root_changed_exit in
  let overwrite = Keeper_tool_filesystem_remote_write.Replace_whole in
  let append = Keeper_tool_filesystem_remote_write.Append_tail in
  let q = Filename.quote in
  (* A hard link shares its inode with a file outside the root, so an append
     in place would change the outside bytes. *)
  let shared = Filename.concat outside "shared.txt" in
  save shared "original";
  Unix.link shared (Filename.concat app "hard.txt");
  check bool "append to a hard link" true (payload append "hard.txt" "+x" = Unix.WEXITED 0);
  check string "the hard-linked outside file keeps its bytes" "original" (read_file shared);
  check string "the name holds the appended bytes" "original+x"
    (read_file (Filename.concat app "hard.txt"));
  (* The target turns into a link after its bytes were opened. The name gets the
     appended file, and the link is not followed. *)
  let grow = Filename.concat app "grow.txt" in
  save grow "original";
  let env =
    env_with_shim ~command:"mktemp"
      ~swap:
        (Printf.sprintf "[ -L %s ] || { rm -f %s; ln -s %s %s; }" (q grow) (q grow) (q victim)
           (q grow))
  in
  check bool "append to a target that turned into a link" true
    (payload ~env append "grow.txt" "+x" = Unix.WEXITED 0);
  check string "the link's target keeps its bytes" "original" (read_file victim);
  check bool "the link is gone" true ((Unix.lstat grow).Unix.st_kind = Unix.S_REG);
  check string "the name holds the bytes that were opened and the tail" "original+x"
    (read_file grow);
  check bool "no temporary file is left" false
    (Array.exists
       (fun name -> String.starts_with ~prefix:".masc-write." name)
       (Sys.readdir app));
  (* A directory on the way is swapped for a link while the missing ones are
     made under it. *)
  let sub = Filename.concat app "sub" in
  let moved = Filename.concat app "sub.moved" in
  Unix.mkdir sub 0o700;
  let env =
    env_with_shim ~command:"mkdir"
      ~swap:
        (Printf.sprintf "[ -L %s ] || { mv %s %s; ln -s %s %s; }" (q sub) (q sub) (q moved)
           (q outside) (q sub))
  in
  check bool "a new directory under a directory swapped for a link" true
    (payload ~env overwrite "sub/new/deep.txt" "d" = Unix.WEXITED 0);
  check bool "no directory appears outside the root" false
    (Sys.file_exists (Filename.concat outside "new"));
  check string "the bytes land in the directory that was checked" "d"
    (read_file (Filename.concat moved "new/deep.txt"));
  (* The new file turns into a link as soon as it is made: to a file outside
     the root, to a name that leads nowhere yet, or to a directory that holds a
     file of the target's name. *)
  Unix.chmod victim 0o600;
  let fresh = Filename.concat outside "fresh.txt" in
  let folder = Filename.concat outside "folder" in
  Unix.mkdir folder 0o700;
  let namesake = Filename.concat folder "grow.txt" in
  save namesake "original";
  let env_with_new_file_swapped_for destination =
    env_with_shim ~command:"mktemp"
      ~swap:
        (Printf.sprintf "w=$(%s \"$@\") && rm -f \"$w\" && ln -s %s \"$w\" && echo \"$w\"; exit"
           (q (executable_on_path "mktemp")) (q destination))
  in
  List.iter
    (fun (mode, target, destination) ->
       check bool "a new file that turned into a link" true
         (payload ~env:(env_with_new_file_swapped_for destination) mode target "x" = changed);
       check string "the file outside keeps its bytes" "original" (read_file victim);
       check string "so does the file of the target's name" "original" (read_file namesake);
       check bool "no file appears outside the root" false (Sys.file_exists fresh))
    (List.concat_map
       (fun mode ->
          List.concat_map
            (fun target ->
               List.map (fun destination -> mode, target, destination) [ victim; fresh; folder ])
            [ "new.txt"; "grow.txt" ])
       [ overwrite; append ]);
  (* It turns into a link while its bytes are written, before its mode is set. *)
  let env =
    env_with_shim ~command:"cat"
      ~swap:
        (Printf.sprintf
           "%s \"$@\"; for w in ./.masc-write.*; do rm -f \"$w\"; ln -s %s \"$w\"; done; exit 0"
           (q (executable_on_path "cat")) (q victim))
  in
  List.iter
    (fun mode ->
       check bool "a new file swapped while it is written" true
         (payload ~env mode "new.txt" "x" = changed);
       check bool "what took its name does not become the target" false
         (Sys.file_exists (Filename.concat app "new.txt"));
       check bool "nor does it replace a file" true (payload ~env mode "grow.txt" "x" = changed);
       check string "which keeps its bytes" "original+x" (read_file grow);
       check string "the file outside still has its bytes" "original" (read_file victim);
       check int "and its mode" 0o600 (Unix.stat victim).Unix.st_perm)
    [ overwrite; append ];
  (* The target turns into a link right before its mode is read. A link says
     0777 of itself, which is no file's mode. *)
  let env =
    env_with_shim ~command:"stat"
      ~swap:(Printf.sprintf "rm -f %s; ln -s %s %s" (q grow) (q victim) (q grow))
  in
  check bool "overwrite of a target that turned into a link" true
    (payload ~env overwrite "grow.txt" "x" = Unix.WEXITED 0);
  check string "the name holds the new bytes" "x" (read_file grow);
  check int "with the mode of the file it led to" 0o600 (Unix.lstat grow).Unix.st_perm;
  check string "which keeps its own bytes" "original" (read_file victim);
  (* Another file takes the target's name after Append opened it. Its bytes are
     not the ones that were read, so they are not replaced. *)
  let newer = Filename.concat outside "newer.txt" in
  save newer "newer";
  let env =
    env_with_shim ~command:"readlink"
      ~swap:(Printf.sprintf "[ ! -e %s ] || mv -f %s %s" (q newer) (q newer) (q grow))
  in
  check bool "append to a name another file took" true
    (payload ~env append "grow.txt" "+x" = changed);
  check string "that file keeps its bytes" "newer" (read_file grow)
;;

(* A step that fails after the new file was made takes that file away again, so
   a write that is tried once more does not leave one more behind each time. *)
let test_payload_that_fails_leaves_nothing_behind () =
  skip_on_macos_without_the_payload_forms ();
  let app = Unix.realpath (temp_dir ()) in
  let target = Filename.concat app "out.txt" in
  let check_payload what ~env ~exit ~bytes =
    List.iter
      (fun argv ->
         save target "original";
         check bool what true (run_payload ~env ~stdin:"x" argv = Unix.WEXITED exit);
         check bool "the file holds what it should" true (List.mem (read_file target) bytes);
         check (array string) "and stands alone in its folder" [| "out.txt" |] (Sys.readdir app))
      Keeper_tool_filesystem_remote_write.
        [ declared_root_write_argv ~mode:Replace_whole ~endpoint_path:target ~roots:[ app ]
        ; declared_root_write_argv ~mode:Append_tail ~endpoint_path:target ~roots:[ app ]
        ; write_argv ~mode:Replace_whole ~root:app ~remote_path:target
        ]
  in
  List.iter
    (fun command ->
       check_payload (command ^ " fails the payload")
         ~env:(env_with_shim ~command ~swap:"exit 1") ~exit:1 ~bytes:[ "original" ])
    [ "stat"; "cat"; "flock"; "chmod"; "mv" ];
  (* The rename is done and its command is killed before it can say so. *)
  check_payload "a killed rename is told apart from one that failed"
    ~env:
      (env_with_shim ~command:"mv"
         ~swap:
           (Printf.sprintf "%s \"$@\"; kill -KILL $$" (Filename.quote (executable_on_path "mv"))))
    ~exit:(128 + 9) ~bytes:[ "x"; "originalx" ]
;;

(* An open of a named pipe waits for a writer, so a payload that opened one
   would hold the call until its time is up. It refuses the pipe first. *)
let test_payload_refuses_a_named_pipe () =
  skip_on_macos_without_the_payload_forms ();
  let app = Unix.realpath (temp_dir ()) in
  let pipe = Filename.concat app "pipe" in
  Unix.mkfifo pipe 0o600;
  List.iter
    (fun mode ->
       List.iter
         (fun argv ->
            check bool "the pipe is refused" true
              (run_payload ~timeout_sec:20.0 ~stdin:"x" argv
               = Unix.WEXITED Keeper_tool_filesystem_remote_write.declared_root_escape_exit))
         Keeper_tool_filesystem_remote_write.
           [ declared_root_write_argv ~mode ~endpoint_path:pipe ~roots:[ app ]
           ; write_argv ~mode ~root:app ~remote_path:pipe
           ])
    [ Keeper_tool_filesystem_remote_write.Replace_whole
    ; Keeper_tool_filesystem_remote_write.Replace_source
        { source = Agent_core_sha256.digest_string "x" }
    ; Keeper_tool_filesystem_remote_write.Append_tail
    ];
  check bool "it is still a pipe" true ((Unix.lstat pipe).Unix.st_kind = Unix.S_FIFO);
  check (array string) "and stands alone in its folder" [| "pipe" |] (Sys.readdir app)
;;

(* Anyone on the machine can put a link in the place of a folder below /tmp. A
   root declared there is written in only while it is that folder. *)
let test_declared_payload_does_not_follow_a_linked_root_below_tmp () =
  skip_on_macos_without_the_payload_forms ();
  let dir =
    Filename.temp_dir ~temp_dir:Exec_ssh_protocol.effect_shared_tmp "masc-remote-write-" ""
  in
  let team = Filename.concat dir "team" in
  let elsewhere = Filename.concat dir "elsewhere" in
  Unix.mkdir team 0o700;
  Unix.mkdir elsewhere 0o700;
  let check_each_mode what expected =
    List.iter
      (fun mode ->
         check bool what true
           (run_payload ~stdin:"x"
              (Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode
                 ~endpoint_path:(Filename.concat team "out.txt") ~roots:[ team ])
            = Unix.WEXITED expected))
      [ Keeper_tool_filesystem_remote_write.Replace_whole
      ; Keeper_tool_filesystem_remote_write.Append_tail
      ]
  in
  check_each_mode "the folder itself is written in" 0;
  Unix.rename team (Filename.concat dir "moved");
  Unix.symlink elsewhere team;
  check_each_mode "a link in its place is refused"
    Keeper_tool_filesystem_remote_write.declared_root_escape_exit;
  check bool "nothing lands where the link leads" false
    (Sys.file_exists (Filename.concat elsewhere "out.txt"))
;;

(* A process that has a file of the Keeper's folder open goes on writing to it
   after an append, as on the host. When the text stops on its way, a part of it
   may be in the file, and the payload's exit tells that from a write that never
   began. *)
let test_an_append_in_the_keepers_folder_stays_in_place () =
  skip_on_macos_without_the_payload_forms ();
  let root = Unix.realpath (temp_dir ()) in
  let file = Filename.concat root "log.txt" in
  save file "one";
  let before = Unix.stat file in
  let append ?env text =
    run_payload ?env ~stdin:text
      (Keeper_tool_filesystem_remote_write.write_argv ~mode:Append_tail ~root ~remote_path:file)
  in
  check bool "the append succeeds" true (append "+two" = Unix.WEXITED 0);
  check string "the text is at the end" "one+two" (read_file file);
  check int "of the same file" before.Unix.st_ino (Unix.stat file).Unix.st_ino;
  List.iter
    (fun (what, swap) ->
       check bool (what ^ " has its own exit") true
         (append ~env:(env_with_shim ~command:"cat" ~swap) "+three"
          = Unix.WEXITED Keeper_tool_filesystem_remote_write.append_in_place_failed_exit))
    [ "an append that fails", "exit 1"; "one that is killed", "kill -KILL $$" ];
  check (array string) "no other file is left" [| "log.txt" |] (Sys.readdir root)
;;

(* How many names a file has does not say which. Here the name in the folder
   goes away after the payload opened the file and before it counts, so a file
   with a second name outside is counted with one. The text goes neither there
   nor over the file that took the name. *)
let test_an_append_asks_for_the_name_again_after_the_count () =
  skip_on_macos_without_the_payload_forms ();
  let base = Unix.realpath (temp_dir ()) in
  let root = Filename.concat base "keeper-a" in
  let outside = Filename.concat base "outside.txt" in
  let file = Filename.concat root "log.txt" in
  let newer = Filename.concat root "newer.txt" in
  Unix.mkdir root 0o700;
  save outside "original";
  let check_append what ~before_the_count ~left =
    let env =
      env_with_shim ~command:"stat"
        ~swap:(Printf.sprintf "case \"$*\" in *%%h*) %s;; esac" before_the_count)
    in
    check bool (what ^ " ends the append") true
      (run_payload ~env ~stdin:"+text"
         (Keeper_tool_filesystem_remote_write.write_argv ~mode:Append_tail ~root ~remote_path:file)
       = Unix.WEXITED Keeper_tool_filesystem_remote_write.declared_root_changed_exit);
    check string "the file outside keeps its bytes" "original" (read_file outside);
    check (list (pair string string)) "the folder holds what the other command left" left
      (Array.to_list (Sys.readdir root)
       |> List.map (fun name -> name, read_file (Filename.concat root name)))
  in
  let remove = Printf.sprintf "rm -f %s" (Filename.quote file) in
  let replace = Printf.sprintf "mv -f %s %s" (Filename.quote newer) (Filename.quote file) in
  Unix.link outside file;
  check_append "a name that is taken away" ~before_the_count:remove ~left:[];
  Unix.link outside file;
  save newer "newer";
  check_append "a name that another file takes" ~before_the_count:replace
    ~left:[ "log.txt", "newer" ];
  save newer "newest";
  check_append "the only name of a file, taken by another," ~before_the_count:replace
    ~left:[ "log.txt", "newest" ]
;;

(* Two writes at once into one new folder: the other write may make it between
   this payload's look at the tree and its own [mkdir]. *)
let test_a_folder_that_another_write_makes_first_is_written_in () =
  skip_on_macos_without_the_payload_forms ();
  let root = Unix.realpath (temp_dir ()) in
  let file = Filename.concat root "new/a.txt" in
  let env =
    env_with_shim ~command:"mkdir"
      ~swap:
        (Printf.sprintf "%s -p %s"
           (Filename.quote (executable_on_path "mkdir"))
           (Filename.quote (Filename.dirname file)))
  in
  check bool "the write goes on" true
    (run_payload ~env ~stdin:"text"
       (Keeper_tool_filesystem_remote_write.write_argv
          ~mode:Keeper_tool_filesystem_remote_write.Replace_whole ~root ~remote_path:file)
     = Unix.WEXITED 0);
  check string "with the bytes" "text" (read_file file)
;;

(* Two writes of one file at once: an edit has compared the file and is about to
   rename, and another write comes to the endpoint. The two know nothing of each
   other, because they came by two names or from two servers. The later one goes by
   the file that the edit leaves. *)
let test_a_write_that_comes_during_an_edit_goes_by_what_the_edit_leaves () =
  skip_on_macos_without_the_payload_forms ();
  with_eio @@ fun () ->
  let edit =
    Keeper_tool_filesystem_remote_write.Replace_source
      { source = Agent_core_sha256.digest_string "source" }
  in
  let check_later what ~argv_of ~name mode ~exit ~left =
    let dir = Unix.realpath (temp_dir ()) in
    let signs = temp_dir () in
    let sign name = Filename.quote (Filename.concat signs name) in
    let shown name = Sys.file_exists (Filename.concat signs name) in
    let run ~command ~swap ~stdin ~name mode =
      Some
        (run_payload ~timeout_sec:20.0 ~env:(env_with_shim ~command ~swap) ~stdin
           (argv_of ~dir ~file:(Filename.concat dir name) mode))
    in
    save (Filename.concat dir "a.txt") "source";
    Unix.mkdir (Filename.concat dir "links") 0o700;
    Unix.symlink "../a.txt" (Filename.concat dir "links/a.txt");
    let first = ref None and later = ref None in
    Eio.Fiber.both
      (fun () ->
        first :=
          run ~command:"mv"
            ~swap:
              (Printf.sprintf ": > %s; until [ -e %s ]; do sleep 0.02; done"
                 (sign "compared") (sign "later is there"))
            ~stdin:"first" ~name:"a.txt" edit)
      (fun () ->
        while Option.is_none !first && not (shown "compared") do
          Eio_unix.sleep 0.01
        done;
        later :=
          run ~command:"flock" ~swap:(": > " ^ sign "later is there") ~stdin:"+later" ~name mode;
        (* A write that waits for nothing has ended, and the edit goes on. *)
        save (Filename.concat signs "later is there") "");
    check bool (what ^ ": the edit is written") true (!first = Some (Unix.WEXITED 0));
    check bool (what ^ ": how the later write ends") true (!later = Some (Unix.WEXITED exit));
    check string (what ^ ": what the file holds") left (read_file (Filename.concat dir "a.txt"));
    check (list string) (what ^ ": nothing is left beside it") [ "a.txt"; "links" ]
      (List.sort String.compare (Array.to_list (Sys.readdir dir)))
  in
  List.iter
    (fun (where, argv_of, name) ->
      let changed = Keeper_tool_filesystem_remote_write.patch_source_changed_exit in
      check_later (where ^ ", an edit") ~argv_of ~name edit ~exit:changed ~left:"first";
      check_later (where ^ ", an append") ~argv_of ~name
        Keeper_tool_filesystem_remote_write.Append_tail ~exit:0 ~left:"first+later";
      check_later (where ^ ", an overwrite") ~argv_of ~name:"a.txt"
        Keeper_tool_filesystem_remote_write.Replace_whole ~exit:0 ~left:"+later")
    [ ( "Keeper's folder"
      , (fun ~dir ~file mode ->
          Keeper_tool_filesystem_remote_write.write_argv ~mode ~root:dir ~remote_path:file)
      , "links/a.txt" )
    ; ( "declared root"
      , (fun ~dir ~file mode ->
          Keeper_tool_filesystem_remote_write.declared_root_write_argv ~mode
            ~endpoint_path:file ~roots:[ dir ])
      , "a.txt" )
    ]
;;

(* An approval is spent only on the Gate input it was given. Replay rebuilds
   the input from the endpoint configuration current then, so the same name
   pointing at another host is another input and needs its own approval. *)
let test_another_host_behind_the_name_is_another_gate_input () =
  let input ?(target = "/app/out.txt") ?(content = "x") host =
    Keeper_tool_filesystem_runtime.declared_root_write_gate_input
      ~endpoint:(endpoint_config ~host)
      ~requested_target:target
      ~mode:Keeper_tool_write_mode.Overwrite
      ~content_source:(Keeper_write_content.Text content)
      ~content
      ~patch:None
  in
  let original = input "host-a.invalid" in
  let matches = Keeper_tool_filesystem_runtime.replay_input_matches ~approved:original in
  check bool "the same endpoint gives the same input" true
    (matches (input "host-a.invalid"));
  check bool "another host gives another input" false
    (matches (input "host-b.invalid"));
  check bool "a different target cannot consume the approval" false
    (matches (input ~target:"/app/other.txt" "host-a.invalid"));
  check bool "a different body cannot consume the approval" false
    (matches (input ~content:"revised content" "host-a.invalid"));
  let repinned =
    Keeper_tool_filesystem_runtime.declared_root_write_gate_input
      ~endpoint:
        { (endpoint_config ~host:"host-a.invalid") with
          Exec_ssh_endpoint.known_hosts_file = "/etc/masc/ssh/another_known_hosts"
        }
      ~requested_target:"/app/out.txt"
      ~mode:Keeper_tool_write_mode.Overwrite
      ~content_source:(Keeper_write_content.Text "x")
      ~content:"x"
      ~patch:None
  in
  check bool "another pinned host key gives another input" false
    (matches repinned);
  match Keeper_tool_filesystem_runtime.approved_write_of_gate_input (input "host-a.invalid") with
  | Error error -> fail error
  | Ok approved ->
    check string "replays the endpoint path" "/app/out.txt"
      approved.Keeper_tool_filesystem_runtime.target;
    check bool "replays the mode" true
      (approved.Keeper_tool_filesystem_runtime.mode = Keeper_tool_write_mode.Overwrite);
    check (option string) "the approval names the endpoint it was given for" (Some "build-box")
      approved.Keeper_tool_filesystem_runtime.endpoint;
    (match
       Keeper_tool_filesystem_runtime.replay_args_of_gate_input (input "host-a.invalid")
     with
     | Error error -> fail error
     | Ok replay ->
       check bool "the replay names that endpoint to the handler" true
         (Yojson.Safe.Util.member "endpoint" replay = `String "build-box"))
;;

let test_replay_binds_patch_source_before_read () =
  let endpoint = endpoint_config ~host:"host-a.invalid" in
  let requested_target = "/app/out.txt" in
  let replace ?(old_string = "before") ?(new_string = "after") ?(replace_all = false) () =
    Keeper_tool_patch.Replace { old_string; new_string; replace_all }
  in
  let input ?(endpoint = endpoint) ?(requested_target = requested_target)
      ?(mode = Keeper_tool_write_mode.Patch) ?(patch = replace ()) content =
    Keeper_tool_filesystem_runtime.declared_root_write_gate_input
      ~endpoint ~requested_target ~mode ~content_source:Keeper_write_content.Patch_input
      ~content ~patch:(Some patch)
  in
  let approved = input "after\n" in
  let matches = Keeper_tool_filesystem_runtime.patch_replay_source_matches ~approved in
  check bool "matching operands can read before result bytes are known" true (matches (input ""));
  check bool "an unapproved endpoint cannot be contacted" false
    (Keeper_tool_filesystem_runtime.replay_endpoint_matches ~approved
       (endpoint_config ~host:"host-b.invalid"));
  check bool "the approved endpoint can be contacted" true
    (Keeper_tool_filesystem_runtime.replay_endpoint_matches ~approved endpoint);
  check bool "host-only approval cannot select an endpoint" false
    (Keeper_tool_filesystem_runtime.replay_endpoint_matches ~approved:(`Assoc []) endpoint);
  check bool "different target" false (matches (input ~requested_target:"/app/other.txt" ""));
  check bool "different mode" false (matches (input ~mode:Keeper_tool_write_mode.Overwrite ""));
  check bool "different search text" false (matches (input ~patch:(replace ~old_string:"other" ()) ""));
  check bool "different replacement" false (matches (input ~patch:(replace ~new_string:"other" ()) ""));
  check bool "different repeat policy" false (matches (input ~patch:(replace ~replace_all:true ()) ""));
  check bool "a line put in instead" false
    (matches
       (input ~patch:(Keeper_tool_patch.Insert_before_line { line = 1; text = "after" }) ""));
  check bool "final comparison still binds the resulting file" false
    (Keeper_tool_filesystem_runtime.replay_input_matches ~approved (input "different result\n"))
;;

(* The Keeper's own endpoint is [build-box]. [far-root] is shared, lies under
   another root and declares a path of its own; [solo] is a private account
   that is not this Keeper's. The stub answers for every host. *)
let far_root = "/Users/builder/masc"

let far_endpoint =
  Exec_ssh_endpoint.
    { (endpoint_config ~host:"far.invalid") with
      name = "far-root"
    ; identity_file = default_identity_file ~name:"far-root"
    ; known_hosts_file = default_known_hosts_file ~name:"far-root"
    ; remote_root = far_root
    ; allowed_paths = [ "/opt/far-data" ]
    }
;;

let with_env key value f =
  let prior = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect f ~finally:(fun () -> Unix.putenv key (Option.value prior ~default:""))
;;

let with_registered_endpoints f =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let fx = fixture ~mode:"ok" in
  let base = fx.config.Workspace.base_path in
  (* One leaf table for each endpoint: [Exec_ssh_endpoint.to_toml] prints a
     whole document, and two of those do not parse as one file. *)
  let table (endpoint : Exec_ssh_endpoint.t) =
    Printf.sprintf
      "[exec.ssh.endpoints.%s]\nhost = %S\nuser = %S\nremote_root = %S\nprivate_home = %b\nallowed_paths = [%s]\n"
      endpoint.Exec_ssh_endpoint.name endpoint.Exec_ssh_endpoint.host
      endpoint.Exec_ssh_endpoint.user endpoint.Exec_ssh_endpoint.remote_root
      endpoint.Exec_ssh_endpoint.private_home
      (String.concat ", "
         (List.map (Printf.sprintf "%S") endpoint.Exec_ssh_endpoint.allowed_paths))
  in
  save (Filename.concat base ".masc/config/runtime.toml")
    (String.concat "\n"
       (List.map table
          [ endpoint_config ~host:"host-a.invalid"
          ; far_endpoint
          ; { (endpoint_config ~host:"solo.invalid") with
              Exec_ssh_endpoint.name = "solo"
            ; private_home = true
            }
          ]));
  Ssh_stand_in.save_registered_keys ~base_path:base;
  Keeper_sandbox_ssh.For_testing.set_ssh_bin_override (Some (install_ssh fx ~mode:"ok"));
  Fun.protect
    ~finally:(fun () -> Keeper_sandbox_ssh.For_testing.set_ssh_bin_override None)
    (fun () -> f fx)
;;

(* What the stub was started with since this was last asked; an empty string
   means no ssh process started. *)
let take_argv fx =
  let path = fx.frame_path ^ ".argv" in
  if Sys.file_exists path
  then (
    let argv = read_file path in
    Sys.remove path;
    argv)
  else ""
;;

let take_write fx =
  let path = fx.frame_path ^ ".write" in
  if Sys.file_exists path
  then (
    let request, stdin = write_frame fx in
    Sys.remove path;
    Some (request, stdin))
  else None
;;

let infix affix text = Astring.String.is_infix ~affix text

(* An Edit or Write that names an endpoint is sent to that endpoint and
   writes in this Keeper's folder under that endpoint's root. A call that may
   not name the endpoint is refused before ssh starts, and a call that names
   nothing writes on the Keeper's own endpoint. *)
let test_edit_and_write_reach_the_endpoint_the_call_names () =
  with_registered_endpoints @@ fun fx ->
  let call ?(meta = fx.meta) ?(declared = no_declared_path) fields =
    Keeper_tool_filesystem_remote_write.handle ~declared_root_writes:declared
      ~turn_sandbox_factory:None ~config:fx.config ~meta ~args:(`Assoc fields)
  in
  let overwrite = [ "path", `String "src/a.ml"; "mode", `String "overwrite"; "content", `String "x\n" ] in
  let named name fields = ("endpoint", `String name) :: fields in
  let keeper_file remote_root =
    Filename.concat
      (Keeper_sandbox_remote.keeper_root ~remote_root
         ~keeper_name:fx.meta.Keeper_meta_contract.name)
      "src/a.ml"
  in
  let check_sent label ~reached ~not_reached ~path (result : Keeper_tool_execution.t) =
    check bool (label ^ " completed: " ^ result.raw_output) true (completed result);
    check string (label ^ " names the file on the endpoint it wrote") path
      (Yojson.Safe.Util.to_string (member "path" result));
    let argv = take_argv fx in
    check bool (label ^ " started ssh for " ^ reached) true (infix reached argv);
    check bool (label ^ " started no ssh for " ^ not_reached) false (infix not_reached argv);
    match take_write fx with
    | None -> fail (label ^ " sent no write")
    | Some (request, _stdin) ->
      check bool (label ^ " wrote the file it names") true (List.mem path request.argv)
  in
  let far_write = call (named "far-root" overwrite) in
  check_sent "Write on a named endpoint" ~reached:"far.invalid" ~not_reached:"host-a.invalid"
    ~path:(keeper_file far_root) far_write;
  check bool "a write on a named endpoint names no file of the Keeper workspace" true
    (Option.is_none far_write.file_target);
  (* The result of a write on another endpoint says which one. *)
  let result_endpoint = member Keeper_tool_call_endpoint.result_field in
  check bool "the Write result names the endpoint it wrote on" true
    (result_endpoint far_write = `String "far-root");
  save (fx.frame_path ^ ".source") "before\n";
  let far_edit =
    call
      (named "far-root"
         [ "path", `String "src/a.ml"; "mode", `String "patch"
         ; "old_string", `String "before"; "new_string", `String "after" ])
  in
  check_sent "Edit on a named endpoint" ~reached:"far.invalid" ~not_reached:"host-a.invalid"
    ~path:(keeper_file far_root) far_edit;
  check bool "the Edit result names the endpoint it wrote on" true
    (result_endpoint far_edit = `String "far-root");
  let own_write = call overwrite in
  check_sent "a call that names nothing" ~reached:"host-a.invalid" ~not_reached:"far.invalid"
    ~path:(keeper_file "/srv/masc/playground") own_write;
  check bool "a write in the Keeper's own tree names that file" true
    (Option.is_some own_write.file_target);
  check bool "the result of a write that names nothing has no endpoint field" true
    (result_endpoint own_write = `Null);
  (* #56962: a failure the endpoint answered names it too. With no source
     file there, the patch source read runs on the endpoint and fails. *)
  Sys.remove (fx.frame_path ^ ".source");
  let missing_source fields =
    call
      (fields
       @ [ "path", `String "src/a.ml"; "mode", `String "patch"
         ; "old_string", `String "before"; "new_string", `String "after" ])
  in
  let far_missing = missing_source [ "endpoint", `String "far-root" ] in
  check bool ("an Edit that failed on a named endpoint failed: " ^ far_missing.raw_output) true
    (failed_as Tool_result.Workflow_rejection far_missing);
  check bool "an Edit that failed on a named endpoint names it" true
    (result_endpoint far_missing = `String "far-root");
  let own_missing = missing_source [] in
  check bool ("an Edit that failed on its own endpoint failed: " ^ own_missing.raw_output) true
    (failed_as Tool_result.Workflow_rejection own_missing);
  check bool "an Edit that failed on its own endpoint names no other endpoint" true
    (result_endpoint own_missing = `Null);
  ignore (take_argv fx : string);
  let check_refused label ~needle (result : Keeper_tool_execution.t) =
    check bool (label ^ " is the caller's refusal: " ^ result.raw_output) true
      (failed_as Tool_result.Policy_rejection result);
    check bool (label ^ " says why: " ^ result.raw_output) true (infix needle result.raw_output);
    check bool (label ^ " names no endpoint") true (result_endpoint result = `Null);
    check string (label ^ " started no ssh") "" (take_argv fx);
    check bool (label ^ " wrote nothing") true (Option.is_none (take_write fx))
  in
  check_refused "naming an unregistered endpoint" ~needle:"remote_ssh_endpoint_unknown"
    (call (named "nowhere" overwrite));
  check_refused "naming a private account that is not the Keeper's"
    ~needle:"remote_ssh_endpoint_private_home" (call (named "solo" overwrite));
  check_refused "naming a blank endpoint" ~needle:"must name an endpoint"
    (call (named "  " overwrite));
  check_refused "a microVM Keeper naming an endpoint"
    ~needle:"endpoint_requires_remote_ssh_sandbox"
    (call
       ~meta:
         { fx.meta with
           Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Micro_vm
         }
       (named "far-root" overwrite));
  (* A path only [far-root] declares is decided by the Gate for [far-root],
     and is no declared path of the Keeper's own endpoint. *)
  let asked = ref [] in
  let declared =
    Keeper_tool_filesystem_remote_write.Authorize_declared_roots
      (fun ~endpoint ~requested_target ~mode:_ ~content_source:_ ~content:_ ~patch:_ ->
         asked :=
           (endpoint.Exec_ssh_endpoint.name, endpoint.Exec_ssh_endpoint.host, requested_target)
           :: !asked;
         Ok allow)
  in
  let far_data =
    [ "path", `String "/opt/far-data/out.txt"; "mode", `String "overwrite"; "content", `String "x" ]
  in
  check_sent "a declared path of the named endpoint" ~reached:"far.invalid"
    ~not_reached:"host-a.invalid" ~path:"/opt/far-data/out.txt"
    (call ~declared (named "far-root" far_data));
  check (list (triple string string string)) "the Gate was asked about the endpoint that was written"
    [ "far-root", "far.invalid", "/opt/far-data/out.txt" ] !asked;
  asked := [];
  check bool "the Keeper's own endpoint does not declare that path" false
    (completed (call ~declared far_data));
  check bool "an undeclared path asks nobody" true (!asked = []);
  check string "an undeclared path starts no ssh" "" (take_argv fx);
  (* The approval of that write replays on the endpoint it names. *)
  match
    Keeper_tool_filesystem_runtime.replay_args_of_gate_input
      (Keeper_tool_filesystem_runtime.declared_root_write_gate_input ~endpoint:far_endpoint
         ~requested_target:"/opt/far-data/out.txt" ~mode:Keeper_tool_write_mode.Overwrite
         ~content_source:(Keeper_write_content.Text "x") ~content:"x" ~patch:None)
  with
  | Error error -> fail error
  | Ok (`Assoc replay) ->
    check_sent "the replay of an approved write" ~reached:"far.invalid"
      ~not_reached:"host-a.invalid" ~path:"/opt/far-data/out.txt" (call ~declared replay);
    check (list (triple string string string)) "the replay asks about the approved endpoint"
      [ "far-root", "far.invalid", "/opt/far-data/out.txt" ] !asked
  | Ok _ -> fail "replay arguments are not an object"
;;

(* A Keeper on this host's shared tree reaches no endpoint: an Edit or Write
   that names one is refused, and nothing is written on the host. *)
let test_a_shared_tree_write_cannot_name_an_endpoint () =
  with_registered_endpoints @@ fun fx ->
  let meta =
    { fx.meta with Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Docker }
  in
  let result =
    Keeper_tool_filesystem_runtime.handle_file_write_with_outcome ~turn_sandbox_factory:None
      ~config:fx.config ~meta
      ~publication_recovery:
        { Keeper_publication_recovery_availability.provider =
            Keeper_publication_recovery_availability.non_runtime_provider
        ; keeper_name = meta.Keeper_meta_contract.name
        }
      ~args:
        (`Assoc
            [ "path", `String "blocked.txt"; "mode", `String "overwrite"
            ; "content", `String "x"; "endpoint", `String "far-root" ])
      ()
  in
  check bool ("the call is refused as the caller's: " ^ result.raw_output) true
    (failed_as Tool_result.Policy_rejection result);
  check bool "the refusal says which sandbox may name one" true
    (infix "endpoint_requires_remote_ssh_sandbox" result.raw_output);
  check string "no ssh started" "" (take_argv fx);
  check bool "nothing was written in the host tree" false
    (Sys.file_exists
       (Filename.concat (Keeper_sandbox.host_root_abs_of_meta ~config:fx.config meta) "blocked.txt"))
;;

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--remote-write-stub"
  then stub_main ()
  else
    run "keeper_tool_filesystem_remote_write"
      [ ( "remote write"
        , [ test_case "Edit and Write reach the endpoint the call names" `Quick
              test_edit_and_write_reach_the_endpoint_the_call_names
          ; test_case "a shared tree write cannot name an endpoint" `Quick
              test_a_shared_tree_write_cannot_name_an_endpoint
          ; test_case "a write on a named endpoint names no workspace file" `Quick
              test_a_write_on_a_named_endpoint_names_no_workspace_file
          ; test_case "overwrite sends content on stdin" `Quick
              test_overwrite_sends_content_on_stdin
          ; test_case "append uses the append payload" `Quick
              test_append_uses_the_append_payload
          ; test_case "patch arguments recover and I/O stays runtime" `Quick test_remote_patch_arguments_recover_but_write_failure_stays_runtime
          ; test_case "identical remote patch does not write" `Quick test_identical_remote_patch_does_not_write
          ; test_case "patch reads then replaces" `Quick test_patch_reads_then_replaces
          ; test_case "a memo goes above its line on the endpoint" `Quick
              test_a_memo_goes_above_its_line_on_the_endpoint
          ; test_case "patch keeps every byte of a source past the text capture" `Quick
              test_patch_keeps_every_byte_of_a_source_past_the_text_capture
          ; test_case "a patch source that changed is a rejection before any effect" `Quick
              test_a_patch_source_that_changed_is_a_rejection_before_any_effect
          ; test_case "a patch source that changed is a rejection over SSH" `Quick
              test_a_changed_patch_source_is_a_rejection_over_ssh
          ; test_case "SSH successes name the endpoint file" `Quick test_ssh_success_names_the_endpoint_file
          ; test_case "declared root write lands when the Gate allows" `Quick
              test_declared_root_write_lands_when_the_gate_allows
          ; test_case "a /tmp write requires allowed_paths and stays in /tmp" `Quick
              test_a_tmp_write_requires_allowed_paths_and_stays_in_tmp
          ; test_case "declared root write waits when the Gate defers" `Quick
              test_declared_root_write_waits_when_the_gate_defers
          ; test_case "declared root write that may not run" `Quick
              test_declared_root_write_that_may_not_run
          ; test_case "a tool cable decides a declared root write" `Quick
              test_a_tool_cable_decides_a_declared_root_write
          ; test_case "undeclared path is refused without asking" `Quick
              test_undeclared_path_is_refused_without_asking
          ; test_case "declared root patch asks with the patched body" `Quick
              test_declared_root_patch_asks_with_the_patched_body
          ; test_case "a declared root patch is not written over a later change" `Quick
              test_a_declared_root_patch_is_not_written_over_a_later_change
          ; test_case "a withdrawn call writes nothing" `Quick
              test_a_withdrawn_call_writes_nothing
          ; test_case "replaying a patch binds its source before opening it" `Quick
              test_replay_binds_patch_source_before_read
          ; test_case "a guest endpoint declares no roots" `Quick
              test_a_guest_endpoint_declares_no_roots
          ; test_case "another host behind the name is another Gate input" `Quick
              test_another_host_behind_the_name_is_another_gate_input
          ; test_case "a declared root escape is refused as the caller's" `Quick
              test_declared_root_escape_is_refused_as_the_callers
          ; test_case "a failed payload proves that nothing was written" `Quick
              test_a_failed_payload_proves_that_nothing_was_written
          ; test_case "the patch payload replaces only the bytes that were read" `Quick
              test_patch_payload_replaces_only_the_bytes_that_were_read
          ; test_case "a write in the Keeper's folder stays in it" `Quick
              test_a_write_in_the_keepers_folder_stays_in_it
          ; test_case "a failed write in the Keeper's folder says what is known" `Quick
              test_a_failed_write_in_the_keepers_folder_says_what_is_known
          ; test_case "the declared payload does not follow a link out of the root" `Quick
              test_declared_payload_does_not_follow_a_link_out_of_the_root
          ; test_case "the declared payload does not write through a later link" `Quick
              test_declared_payload_does_not_write_through_a_later_link
          ; test_case "a payload that fails leaves nothing behind" `Quick
              test_payload_that_fails_leaves_nothing_behind
          ; test_case "a payload refuses a named pipe" `Quick test_payload_refuses_a_named_pipe
          ; test_case "the declared payload does not follow a linked root below /tmp" `Quick
              test_declared_payload_does_not_follow_a_linked_root_below_tmp
          ; test_case "an append in the Keeper's folder stays in place" `Quick
              test_an_append_in_the_keepers_folder_stays_in_place
          ; test_case "an append asks for the name again after the count" `Quick
              test_an_append_asks_for_the_name_again_after_the_count
          ; test_case "a folder that another write makes first is written in" `Quick
              test_a_folder_that_another_write_makes_first_is_written_in
          ; test_case "a write that comes during an edit goes by what the edit leaves" `Quick
              test_a_write_that_comes_during_an_edit_goes_by_what_the_edit_leaves
          ; test_case "patch without a source is a workflow rejection" `Quick
              test_patch_without_a_source_is_a_workflow_rejection
          ; test_case "endpoint failure is a runtime failure" `Quick
              test_endpoint_failure_is_a_runtime_failure
          ; test_case "jail and mode are enforced before any payload" `Quick
              test_jail_and_mode_are_enforced_before_any_payload
          ] )
      ]
