open Alcotest

(* What the operator's window currently says. The store takes the window as an
   argument -- it is reachable from a raw Domain, where reading a setting
   raises -- so every caller names it. These cases are not about the window and
   pass what production passes. *)
let history_retained () =
  File_setting.(read checkpoint_history_retained)

(* The Gate replay/resolution wording lives in managed prompt templates
   under the config/prompts/keeper.gate_replay prefix; without a loaded
   registry the
   execution path falls back to bare data and the wording assertions below
   see nothing. *)
let () =
  let prompt_dir = Masc_test_deps.source_path "config/prompts" in
  Prompt_registry.set_markdown_dir prompt_dir;
  Masc.Prompt_defaults.init ()
;;

module KET = Masc.Keeper_tool_dispatch_runtime

(* No connector cable holds an answer in these cases. *)
let no_answer_cable _ ~draft:_ = Ok ()

(* Calls that do not name a surface run under the one a Keeper with no
   [tool_deny] and the Docker profile is handed: every model-visible Tool. *)
let execute_call_on_full_surface ~config =
  KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
    ~release_post:no_answer_cable
    ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
    ~config
;;

let execute_descriptor_on_full_surface ~config =
  KET.execute_keeper_tool_descriptor_for_capability_surface_with_outcome ~principal:None
    ~release_post:no_answer_cable
    ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
    ~config
;;

module KTE = Masc.Keeper_tool_execution
module KES = Masc.Keeper_tool_shared_runtime
module KTD = Masc.Keeper_tool_descriptor

(* [Masc.Keeper_tool_call_log.read_recent] answers [Error Index_unavailable]
   when the read index cannot be read (audit F397); here the rows are the
   subject, so that failure fails the case. *)
let tool_call_rows ?keeper_name ?n () =
  match Masc.Keeper_tool_call_log.read_recent ?keeper_name ?n () with
  | Ok rows -> rows
  | Error (Masc.Keeper_tool_call_log.Index_unavailable detail) -> Alcotest.fail detail
module Workspace = Masc.Workspace
module Publication_availability =
  Masc.Keeper_publication_recovery_availability
module Recovery_test = Fs_compat_test_support.Publication_recovery_for_testing
module Capability_write_test = Fs_compat_test_support.Capability_write_for_testing

let tool_ok ?(tool_name = "") message =
  Tool_result.make_ok ~tool_name ~start_time:(Tool_timing.start ()) ~data:(`String message) ()
;;

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir path =
  (* [Unix.lstat], not [Sys.is_directory]: the latter follows symlinks, so a
     directory link under the swept root would make this loop enumerate the
     *target* and delete its entries, then fail its rmdir with ENOTDIR. That
     failure used to be swallowed by the [with _ -> ()] below, so the cleanup
     stopped halfway and the case still ended green. [S_LNK] falls through to
     [Unix.unlink], which removes the link itself. A dangling link is unlinked
     too instead of being skipped: [Sys.file_exists] reads false for it, which
     would leave it in place for the parent rmdir to trip over. *)
  let rec rm target =
    match Unix.lstat target with
    | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> ()
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Sys.readdir target
      |> Array.iter (fun name -> rm (Filename.concat target name));
      Unix.rmdir target
    | _ -> Unix.unlink target
  in
  try rm path with _ -> ()

(* #26648: [cleanup_dir] must unlink symlinks instead of following them. The
   fixture leaves a live directory link ([escape-link], created by the visible
   cwd projection case) under the swept root. A following cleanup enumerated
   the link target, deleted its entries, then failed its rmdir with ENOTDIR,
   and [try rm path with _ -> ()] hid that — so the cleanup stopped halfway and
   the case still ended green, leaking a temp tree on every run.

   Two shapes pin the behaviour, and the target's contents pin the blast
   radius: following the link empties [outside], unlinking it leaves the target
   alone. [dangling] covers the second half of the old guard —
   [Sys.file_exists] reads false for a dangling link, so the old code skipped
   it and the parent rmdir tripped over the leftover entry. *)
let test_cleanup_dir_unlinks_symlinks_without_following () =
  let outside = Filename.temp_file "cleanup-dir-outside-" "" in
  Sys.remove outside;
  Unix.mkdir outside 0o755;
  let keep = Filename.concat outside "keep.txt" in
  let oc = open_out keep in
  output_string oc "x";
  close_out oc;
  let root = Filename.temp_file "cleanup-dir-root-" "" in
  Sys.remove root;
  Unix.mkdir root 0o755;
  let nested = Filename.concat root "nested" in
  Unix.mkdir nested 0o755;
  Unix.symlink outside (Filename.concat root "dir_link");
  Unix.symlink (Filename.concat nested "missing") (Filename.concat root "dangling");
  Fun.protect
    ~finally:(fun () -> try cleanup_dir outside with _ -> ())
    (fun () ->
      cleanup_dir root;
      check bool "a tree holding a directory link is fully removed" false
        (Sys.file_exists root);
      check bool "the link target still exists" true (Sys.file_exists outside);
      check bool "the link target's entries are untouched" true
        (Sys.file_exists keep))
;;

let mkdir_p path =
  let rec loop dir =
    if dir = "" || dir = "." || Sys.file_exists dir then
      ()
    else (
      loop (Filename.dirname dir);
      Unix.mkdir dir 0o755)
  in
  loop path

let write_file path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) @@ fun () ->
  output_string oc content

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) @@ fun () ->
  really_input_string ic (in_channel_length ic)

let fetch_artifact_exn ~base_path artifact_ref =
  let store = Tool_blob_store.create ~base_path in
  match Tool_blob_store.fetch store ~sha256:artifact_ref.Tool_output.sha256 with
  | Ok (Some payload) -> payload
  | Ok None -> fail "durable replay artifact is missing"
  | Error error -> fail (Tool_blob_store.fetch_error_to_string error)
;;

let resolution_input_exn resolution replay_delivery =
  let replay_delivery = Option.map (fun (id, outcome) ->
    id, { Masc.Keeper_gate_replay.outcome; terminal_effect_receipt = None }) replay_delivery in
  match Masc.Keeper_gate_replay.resolution_input ~resolution ~replay_delivery with
  | Ok input -> input
  | Error error -> fail (Masc.Keeper_gate_replay.resolution_input_error_to_string error)
;;

let project_replay_message_exn ~base_path
    (message : Masc.Keeper_gate_replay.model_message) =
  match message.replay_evidence with
  | [] | _ :: _ :: _ -> fail "model message requires one replay evidence"
  | [ evidence ] ->
    (match
       Masc.Keeper_gate_replay.project_model_input
         ~base_path
         evidence
         [ Agent_core.Types.user_msg message.text ]
     with
     | Ok [ _canonical; projected ] ->
       Agent_core.Types.text_of_content projected.content
     | Ok _ -> fail "replay projection did not append exact evidence"
     | Error detail -> fail (Agent_core.Error.to_string detail))
;;

let make_meta ?(name = "keeper-exec-tools") () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [
          ("name", `String name);
          ("trace_id", `String "keeper-exec-tools-trace");
        ])
  with
  | Ok meta ->
    (* The decoder leaves a placeholder here that its own file calls a bug to
       read as authority, and nothing overwrote it, so every case ran under
       whatever that placeholder was -- Docker. What this suite measures is
       tool dispatch, not a backend. *)
    { meta with
      sandbox_profile = Masc_test_deps.fixture_sandbox_profile ();
      (* The image the live cases check the host for; [with_exec_fixture]
         promotes it in each case's workspace catalog. *)
      sandbox_image = Some "base";
    }
  | Error err -> failwith ("make_meta failed: " ^ err)

(* replay_approved_effect fails closed when a guest profile is dispatched
   without a turn sandbox factory (#33345), so every replay site wires
   [Masc_test_deps.fixture_turn_sandbox_factory], the one factory helper the
   suites share. *)

(* Durable HITL intake reads the recipient's metadata to decide whether the
   Keeper exists (#31717), so a fixture that only registers in the in-memory
   registry has its operator decision refused as [Hitl_recipient_absent] and
   never writes the resolution journal the replay then looks for. *)
let create_keeper_meta_exn ~sw ~config (meta : Masc.Keeper_meta_contract.keeper_meta) =
  (match
     Masc.Keeper_owner_registry.install_from_store
       ~sw
       ~operation_runner:None
       config
   with
   | Ok _ -> ()
   | Error error ->
     failwith
       ("keeper owner inventory install failed: "
        ^ Masc.Keeper_owner_registry.install_error_to_string error));
  (match
     Masc.Keeper_owner_registry.create_meta ~base_path:config.Workspace.base_path meta
   with
   | Ok _ -> ()
   | Error error ->
     failwith
       ("create_keeper_meta failed: "
        ^ Masc.Keeper_owner_registry.command_error_to_string error));
  (* #36066 refuses a keeper nothing declares; the official-client runtimes
     read the declaration through [resolve_native_posture] before any turn. *)
  Masc_test_deps.declare_fixture_keeper
    ~base_path:config.Workspace.base_path
    ~sandbox_profile:None
    meta.name
;;

let playground_file ~config ~meta name =
  let root = KES.keeper_playground_root ~config ~meta in
  mkdir_p root;
  Filename.concat root name

let make_ctx () =
  Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"test"

(* The tag the runtime asks the daemon for, read off the constant that names
   it rather than written out again: this probe used to inspect
   masc-keeper-sandbox:local while a sandboxed run reached for
   masc-sandbox:general, so a host holding the first one answered "available"
   and the run failed on the second. *)
let docker_shares_a_temp_workspace =
  lazy
    (let dir = temp_dir "mount-premise" in
     let sentinel = Filename.concat dir "mount-premise" in
     let shared =
       try
         Fun.protect
           ~finally:(fun () -> cleanup_dir dir)
           (fun () ->
              write_file sentinel "visible";
              Sys.command
                (Printf.sprintf
                   "docker run --rm -v %s:/masc-mount-premise:ro %s cat \
                    /masc-mount-premise/mount-premise >/dev/null 2>&1"
                   (Filename.quote dir)
                   (Filename.quote Masc_test_deps.live_sandbox_image_tag))
              = 0)
       with _ -> false
     in
     if not shared
     then
       Printf.eprintf
         "SKIPPING cases requiring live sandbox: this host's docker does not share \
          %s into a container, so a case's temp workspace arrives empty and \
          every read answers \"No such file or directory\". A colima context \
          mounts $HOME only; add this path to its mount list, or run the suite \
          from a workspace under a shared path.\n%!"
         (Filename.dirname dir);
     shared)

let is_sandbox_available =
  lazy (
    match Masc_test_deps.fixture_sandbox_profile () with
    | Masc.Keeper_types_profile.Docker ->
      (try
         Sys.command
           (Printf.sprintf
              "docker image inspect %s > /dev/null 2>&1"
              (Filename.quote Masc_test_deps.live_sandbox_image_tag))
         = 0
         && Lazy.force docker_shares_a_temp_workspace
       with _ -> false)
    | _ -> false
  )

let with_exec_fixture
      ?keeper_id
      ?(process = false)
      ?(always_allow = false)
      ?(bind_eio_context = false)
      ?(require_sandbox = false)
      name
      fn
  =
  if require_sandbox && not (Lazy.force is_sandbox_available)
  then Alcotest.skip ()
  else
  let dir = temp_dir name in
  Fun.protect
    ~finally:(fun () ->
      if bind_eio_context then Time_compat.clear_clock ();
      cleanup_dir dir)
    (fun () ->
      Eio_main.run @@ fun env ->
      (* [Eio_context.with_test_env] scopes its own registry only. Code that
         sleeps through [Time_compat] needs the same live clock until this
         fixture's switch has fully shut down. *)
      if bind_eio_context then Time_compat.set_clock (Eio.Stdenv.clock env);
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run @@ fun sw ->
      if process
      then
        Process_eio.init
          ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / dir)
          ~proc_mgr:(Eio.Stdenv.process_mgr env)
          ~clock:(Eio.Stdenv.clock env);
      let config = Masc.Workspace.default_config dir in
      Masc_test_deps.write_sandbox_image_catalog ~base_path:config.base_path
        [ "base", Masc_test_deps.live_sandbox_image_tag ];

      (match
         Masc.Keeper_approval_queue.install_persistence
           ~base_path:config.base_path
       with
       | Ok _ -> ()
       | Error error ->
         fail
           ("Gate persistence fixture failed: "
            ^ Masc.Keeper_approval_queue_result.install_error_to_string error));
      let meta =
        let meta = make_meta () in
        let meta = { meta with keeper_id } in
        if always_allow then { meta with always_allow = Some true } else meta
      in
      create_keeper_meta_exn ~sw ~config meta;
      ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
      (* The Memory tools write through the Keeper's Memory writer. *)
      Masc_test_deps.ensure_memory_writer ~sw ~config meta.name;
      Fun.protect
        ~finally:(fun () ->
          Masc.Keeper_registry.For_testing.unregister ~base_path:config.base_path meta.name)
        (fun () ->
          Masc_test_deps.with_fixture_sandbox ~config ~meta @@ fun () ->
          Masc_test_deps.with_publication_recovery_registry
            ~sw
            ~fs:(Eio.Stdenv.fs env)
            ~registry_root:dir
            (fun publication_recovery_registry ->
               let publication_recovery =
                 { Publication_availability.provider =
                     Publication_availability.constant
                       (Publication_availability.Available
                          publication_recovery_registry)
                 ; keeper_name = meta.name
                 }
               in
               let run () =
                 if process && bind_eio_context then Eio_context.set_env env;
                 fn
                   ~config
                   ~meta
                   ~publication_recovery
                   ~ctx_work:(make_ctx ())
               in
               if bind_eio_context
               then
                 Eio_context.with_test_env
                   ~net:(Eio.Stdenv.net env)
                   ~clock:(Eio.Stdenv.clock env)
                   ~mono_clock:(Eio.Stdenv.mono_clock env)
                   ~sw
                   run
               else run ())))

let parse_json raw =
  let cleaned =
    String.split_on_char '
' raw
    |> List.filter (fun line ->
         not (String.starts_with ~prefix:"failure_class=" (String.trim line)))
    |> String.concat "
"
    |> String.trim
  in
  try Yojson.Safe.from_string cleaned with
  | Yojson.Json_error err -> fail ("invalid json: " ^ err)

let structured_tool_output_exn ~base_path content =
  let read_manifest (reference : Tool_output.artifact_ref) =
    if not (String.equal reference.mime Tool_output.artifact_manifest_mime)
    then fail "tool output reference is not a typed result manifest";
    let bytes = fetch_artifact_exn ~base_path reference in
    check int "typed result manifest retains exact bytes" reference.bytes (String.length bytes);
    let payload =
      try Yojson.Safe.from_string bytes with
      | Yojson.Json_error detail -> fail ("invalid durable result manifest: " ^ detail)
    in
    (match Tool_output.artifact_manifest_of_json payload with
     | Tool_output.Decoded_artifact_manifest { structured_content; _ } ->
       structured_content
     | Tool_output.Not_artifact_manifest -> fail "typed result manifest is absent"
     | Tool_output.Invalid_artifact_manifest { detail } -> fail detail)
  in
  match Tool_output.decode_from_agent_core content with
  | Tool_output.Not_marker ->
    (match parse_json content with
     | `Assoc fields when List.mem_assoc "artifact_manifest" fields ->
       let names = List.map fst fields |> List.sort String.compare in
       if names <> [ "artifact_manifest"; "structured_content" ]
          && names <> [ "artifact_manifest"; "content"; "structured_content" ]
       then fail "inline result envelope has missing, duplicate or unknown fields";
       (match List.assoc_opt "structured_content" fields,
              List.assoc_opt "artifact_manifest" fields,
              List.assoc_opt "content" fields with
        | Some inline, Some manifest, (None | Some (`String _)) ->
          let reference = match Tool_output.normalized_artifact_ref_of_json manifest with
            | Tool_output.Decoded_normalized_artifact_ref reference -> reference
            | Tool_output.Not_normalized_artifact_ref ->
              fail "inline result envelope has no canonical manifest reference"
            | Tool_output.Invalid_normalized_artifact_ref { detail } -> fail detail in
          let canonical = read_manifest reference in
          check bool "inline structured result matches its durable manifest" true
            (Yojson.Safe.equal (Yojson.Safe.sort inline) (Yojson.Safe.sort canonical));
          canonical
        | Some _, Some _, Some _ | Some _, None, _ | None, _, _ ->
          fail "inline result envelope has invalid fields")
     | payload -> payload)
  | Tool_output.Invalid_marker { detail } -> fail detail
  | Tool_output.Decoded reference -> read_manifest reference

let outcome_label = function
  | Tool_result.Completed () -> "success"
  | Tool_result.Deferred () -> "deferred"
  | Tool_result.Failed _ -> "failure"

let json_list_contains name = function
  | `List values ->
      List.exists
        (function
          | `String value -> String.equal value name
          | _ -> false)
        values
  | _ -> false

let json_bool_field ~default field json =
  Yojson.Safe.Util.(member field json |> to_bool_option)
  |> Option.value ~default

let json_string_field ~default field json =
  Yojson.Safe.Util.(member field json |> to_string_option)
  |> Option.value ~default

let check_success_result label result =
  if not (String.equal "success" (outcome_label result.KTE.disposition))
  then
    fail
      (Printf.sprintf
         "%s expected success, got %s: %s"
         label
         (outcome_label result.KTE.disposition)
         result.KTE.raw_output);
  let json = Yojson.Safe.from_string result.KTE.raw_output in
  check bool (label ^ " ok") true (json_bool_field ~default:false "ok" json);
  json

(* A declaration closes its arguments unless it opts out, so a key the
   declaration does not name is refused before any handler runs. These two
   tools carried no flag and answered an undeclared key as if it had been
   read. *)
let check_undeclared_key_refused ~label ~key result =
  check string (label ^ " outcome") "failure" (outcome_label result.KTE.disposition);
  let json =
    match result.KTE.data with
    | Some data -> data
    | None -> fail (label ^ " refusal omitted typed data")
  in
  let error =
    Yojson.Safe.Util.(member "error" json |> to_string_option) |> Option.value ~default:""
  in
  check bool (label ^ " names unsupported fields") true
    (String_util.contains_substring error "unsupported field");
  check bool (label ^ " names " ^ key) true (String_util.contains_substring error key);
  json
;;

let test_tasks_list_refuses_an_undeclared_owner () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_tasks_list_undeclared_owner"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       ignore
         (Masc_test_deps.add_task config ~created_by:"dispatch-observation-test"
            ~title:"listed task" ~priority:3 ~description:"");
       let invoke input =
         execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ~name:"keeper_tasks_list" ~input ()
       in
       let declared = invoke (`Assoc []) in
       check string "the call without the key lists tasks" "success"
         (outcome_label declared.KTE.disposition);
       let refused = invoke (`Assoc [ "owner", `String "someone-else" ]) in
       let json = check_undeclared_key_refused ~label:"keeper_tasks_list" ~key:"owner" refused in
       check bool "the refusal carries no task list" true
         (Yojson.Safe.Util.member "snapshot" json = `Null))
;;

let test_write_refuses_an_undeclared_mode () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_write_undeclared_mode"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let path = playground_file ~config ~meta "mode-target.txt" in
       let original = "original line\n" in
       write_file path original;
       let result =
         execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "content", `String "appended line\n"
                ; "mode", `String "append"
                ])
           ()
       in
       ignore (check_undeclared_key_refused ~label:"Write" ~key:"mode" result);
       check string "the file keeps its content" original (read_file path))
;;

let test_public_read_rejects_unsupported_range_fields () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_read_rejects_range_fields"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"Read"
          ~input:
            (`Assoc
               [ "file_path", `String "lib/keeper/keeper_transition_audit.ml"
               ; "start_line", `Int 255
               ])
          ()
      in
      check string "runtime outcome" "failure"
        (outcome_label result.disposition);
      let json =
        match result.data with
        | Some data -> data
        | None -> fail "validation rejection omitted typed data"
      in
      let error =
        Yojson.Safe.Util.(member "error" json |> to_string_option)
        |> Option.value ~default:""
      in
      check bool "error mentions unsupported field" true
        (String_util.contains_substring error "unsupported field");
      check bool "error mentions start_line" true
        (String_util.contains_substring error "start_line");
      check string "validation source" "agent_core_tool_middleware"
        Yojson.Safe.Util.(member "validation" json |> to_string);
      check string "failure class" "policy_rejection"
        Yojson.Safe.Util.(member "failure_class" json |> to_string);
      check bool "dispatch does not add a tutor" true
        Yojson.Safe.Util.(member "tool_tutor" json = `Null);
      check bool "did not reach file runtime" false
        (match Yojson.Safe.Util.member "path_resolution" json with
         | `Assoc _ -> true
         | _ -> false))

let test_public_read_accepts_offset_without_enrichment () =
  with_exec_fixture
    ~require_sandbox:true
    "keeper_tool_dispatch_runtime_read_accepts_offset"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let playground = KES.keeper_default_write_root ~config ~meta in
      let file_path = Filename.concat playground "offset-window.txt" in
      mkdir_p playground;
      write_file file_path "one\ntwo\nthree\n";
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"Read"
          ~input:
            (`Assoc
               [ "file_path", `String "offset-window.txt"
               ; "offset", `Int 2
               ])
          ()
      in
      let json = check_success_result "offset Read" result in
      check string "offset is a 1-based line coordinate" "two\nthree\n"
        (json_string_field ~default:"" "content" json))

let test_surface_read_rejects_duplicate_dispatch_fields () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_surface_read_rejects_duplicates"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run input =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_surface_read"
          ~input
          ()
      in
      let duplicate_mode =
        run
          (`Assoc
             [ "surface", `String "discord"
             ; "mode", `String "channel"
             ; "mode", `String "local" ])
      in
      let duplicate_channel =
        run
          (`Assoc
             [ "surface", `String "discord"
             ; "mode", `String "channel"
             ; "channel_id", `String "123"
             ; "channel_id", `String "456" ])
      in
      check bool "duplicate fields produce validation output" true
        (String_util.contains_substring duplicate_mode.raw_output "error_code");
      check string "duplicate mode is named"
        "keeper_surface_read arguments contains duplicate field \"mode\""
        Yojson.Safe.Util.(member "message" (parse_json duplicate_mode.raw_output) |> to_string);
      check bool "duplicate channel produces validation output" true
        (String_util.contains_substring duplicate_channel.raw_output "error_code");
      check string "duplicate channel is not silently selected"
        "keeper_surface_read arguments contains duplicate field \"channel_id\""
        Yojson.Safe.Util.(member "message" (parse_json duplicate_channel.raw_output) |> to_string);
      (* A refusal is a failed call, not a completed one carrying error text,
         and a field the caller can correct is a policy rejection. *)
      let failure_class (result : KET.executed_tool_result) =
        match result.disposition with
        | Tool_result.Failed class_ -> Some (Tool_result.tool_failure_class_to_string class_)
        | Tool_result.Completed () | Tool_result.Deferred () -> None
      in
      check (option string) "a duplicate field is the caller's to fix"
        (Some "policy_rejection") (failure_class duplicate_mode);
      check (option string) "a blank lane label is the caller's to fix"
        (Some "policy_rejection") (failure_class (run (`Assoc [ "surface", `String " " ]))))

(* The Discord bindings file of the workspace at [base_path], its folder made. *)
let discord_bindings_file ~base_path =
  let dir = Common.connector_state_dir_of_base ~base_path Common.Connector_discord in
  mkdir_p dir;
  Filename.concat dir Common.connector_bindings_filename
;;

let test_discord_surface_read_remains_available_during_inbox_failure () =
  with_exec_fixture
    "keeper_discord_surface_read_inbox_failure"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let module Inbox = Masc.Keeper_discord_passive_inbox in
      let base_path = config.Workspace.base_path in
      let channel_id = "300000000000000001" in
      let guild_id = Some "100" in
      let bindings_path = discord_bindings_file ~base_path in
      write_file bindings_path
        (Channel_gate_discord_binding.encode
           [ { target = Channel channel_id
             ; keeper_name = meta.name
             ; stance = Channel_gate_discord_binding.default_stance
             } ]
         |> Yojson.Safe.to_string);
      let conversation_id = Masc.Keeper_discord_conversation.id ~guild_id ~channel_id in
      let surface =
        Masc.Surface_ref.Discord
          { guild_id; channel_id; channel_name = None; parent_channel_id = None; thread_id = None }
      in
      let retain message_id content =
        Inbox.retain ~base_path ~keeper_name:meta.name ~current_owner:(fun () -> true)
          ~attention:{ author_is_user_message = true; prepare = (fun ~redact:_ message ~refresh:_ -> Ok message)
                     ; reauthorize = (fun () -> Ok ()); confirm = (fun () -> Ok ()) }
          ~conversation_id ~message_id ~surface ~author_id:"500000000000000005"
          ~display_name:None ~content
      in
      let handled () =
        let result =
          Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
            ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
            ~args:(`Assoc [ "surface", `String "discord"; "mode", `String "local" ])
        in
        (match result.disposition with
         | Tool_result.Completed () -> ()
         | Tool_result.Failed _ | Tool_result.Deferred () -> fail result.raw_output);
        parse_json result.raw_output
      in
      let contents response =
        let open Yojson.Safe.Util in
        response |> member "messages" |> to_list
        |> List.map (fun row -> row |> member "content" |> to_string)
      in
      (match retain "101" "already committed" with Ok _ -> () | Error detail -> fail detail);
      (match Inbox.replay ~base_path ~keeper_name:meta.name ~scope:All with
       | Ok () -> ()
       | Error detail -> fail detail);
      let path = Inbox.For_testing.path ~base_path in
      let saved = path ^ ".saved" in
      Unix.rename path saved;
      Unix.mkdir path 0o700;
      Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename saved path) (fun () ->
        check bool "blocked SQLite preserves the admission for replay" true
          (Result.is_error (retain "102" "original waiting payload"));
        let response = handled () in
        check (list string) "the real tool still reads committed history" ["already committed"]
          (contents response);
        (match Yojson.Safe.Util.member "passive_replay_error" response with
         | `String _ -> ()
         | _ -> fail "expected an inbox warning"));
      let response = handled () in
      check (list string) "the recovered payload appears once"
        ["already committed"; "original waiting payload"] (contents response);
      check bool "recovery clears the warning" true
        (Yojson.Safe.Util.member "passive_replay_error" response = `Null))
;;

let test_discord_surface_read_rest_failure_causes () =
  let module Rest = Discord_rest_client in
  let check_failure label error expected_code expected_class =
    let result = Masc.Keeper_surface_call.discord_rest_error error in
    let code =
      Yojson.Safe.Util.(member "error_code" (parse_json result.raw_output) |> to_string)
    in
    check string (label ^ " code") expected_code code;
    match result.disposition with
    | Tool_result.Failed class_ ->
      check string (label ^ " class") expected_class
        (Tool_result.tool_failure_class_to_string class_)
    | Tool_result.Completed () | Tool_result.Deferred () ->
      fail (label ^ " unexpectedly completed")
  in
  let http code = Rest.Http_status { request_id = "test"; code; body_bytes = 0 } in
  let api http_status =
    Rest.Discord_api { request_id = "test"; http_status; code = 0 }
  in
  List.iter
    (fun (label, error, code, class_) -> check_failure label error code class_)
    [ "network", Rest.Network "dns", "external_service_unavailable", "dependency_unavailable"
    ; "HTTP invalid form", http 400, "validation_error", "policy_rejection"
    ; "HTTP auth", http 401, "auth_required", "policy_rejection"
    ; "API permission", api 403, "permission_denied", "policy_rejection"
    ; "HTTP missing", http 404, "not_found", "policy_rejection"
    ; "API conflict", api 409, "conflict", "workflow_rejection"
    ; "API rate limit", api 429, "rate_limited", "dependency_unavailable"
    ; "HTTP gateway timeout", http 504, "timeout", "dependency_unavailable"
    ; "API outage", api 503, "external_service_unavailable", "dependency_unavailable"
    ; ( "unusable response"
      , Rest.Other { request_id = "test"; reason = "body"; body_bytes = 0 }
      , "internal_error"
      , "runtime_failure" )
    ]

let test_discord_server_lists_join_ids_and_names () =
  let view = Masc.Keeper_surface_discord_read.For_testing.discord_live_read_view in
  let check_view mode data expected =
    match view ~mode (Yojson.Safe.from_string data) with
    | Ok actual ->
      check string mode (Yojson.Safe.to_string (Yojson.Safe.from_string expected))
        (Yojson.Safe.to_string actual)
    | Error message -> fail (mode ^ ": " ^ message)
  in
  check_view "emojis"
    {|[{"id":"11","name":"blob","animated":false,"available":true,"roles":[],"managed":false}]|}
    {|[{"id":"11","name":"blob","animated":false,"available":true}]|};
  check_view "roles"
    {|[{"id":"22","name":"ops","permissions":"8","mentionable":true,"managed":false}]|}
    {|[{"id":"22","name":"ops","mentionable":true,"managed":false}]|};
  check_view "channels"
    {|[{"id":"33","name":"design","type":0,"parent_id":"30","permission_overwrites":[]}]|}
    {|[{"id":"33","name":"design","type":0,"parent_id":"30"}]|};
  match view ~mode:"emojis" (Yojson.Safe.from_string {|[{"name":"no-id"}]|}) with
  | Error _ -> ()
  | Ok _ -> fail "a list item without an id is not a server list"

(* A live Discord read hands over who wrote what it shows. A preview under an
   account's message, a counted reaction and a forwarded copy come without a
   writer, and so does whatever a server list names. *)
let test_discord_live_read_names_its_writers () =
  let module L = Outside_text_laws in
  let check_writers label mode data expected =
    match
      Masc.Keeper_surface_discord_read.For_testing.discord_live_read_writers ~mode
        (Yojson.Safe.from_string data)
    with
    | Ok writers -> check bool label true (writers = expected)
    | Error message -> fail (label ^ ": " ^ message)
  in
  check_writers "each message names its author" "messages"
    {|[{"id":"1","author":{"id":"11"},"content":"a","embeds":[],"reactions":[]},
       {"id":"2","author":{"id":"12","bot":true},"content":"b","embeds":[{"type":"rich"}]},
       {"id":"3","author":{"id":"13"},"webhook_id":"13","content":"c"}]|}
    [ L.Discord_account "11"; L.Bot_app "12"; L.Bot_app "13" ];
  check_writers "a quoted message names its own author" "messages"
    {|[{"id":"4","author":{"id":"12","bot":true},"content":"b",
        "referenced_message":{"id":"1","author":{"id":"11"},"content":"a"}}]|}
    [ L.Bot_app "12"; L.Discord_account "11" ];
  check_writers "what comes without a writer is anyone's" "messages"
    {|[{"id":"5","author":{"id":"11"},"embeds":[{"type":"article"}]},
       {"id":"6","author":{"id":"12","bot":true},"reactions":[{"count":2}]},
       {"id":"7","author":{"id":"14"},"message_snapshots":[{"message":{"content":"a"}}]},
       {"id":"8","content":"no author"}]|}
    [ L.Discord_account "11"
    ; L.Unknown_writer
    ; L.Bot_app "12"
    ; L.Unknown_writer
    ; L.Discord_account "14"
    ; L.Unknown_writer
    ; L.Unknown_writer
    ];
  check_writers "each member is an account" "members"
    {|[{"user":{"id":"11"},"nick":"n"},{"user":{"id":"12","bot":true}}]|}
    [ L.Discord_account "11"; L.Bot_app "12" ];
  check_writers "one member is an account" "member" {|{"user":{"id":"11"}}|}
    [ L.Discord_account "11" ];
  check_writers "a channel does not say who named it" "channel" {|{"id":"33","name":"a"}|}
    [ L.Unknown_writer ]

let test_discord_surface_read_channel_selection_causes () =
  with_exec_fixture
    "keeper_surface_read_channel_selection_causes"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let path = discord_bindings_file ~base_path:config.base_path in
      let run fields =
        Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
          ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
          ~args:(`Assoc (("surface", `String "discord") :: ("mode", `String "channel") :: fields))
      in
      let check_failure label fields expected_code expected_class =
        let result = run fields in
        let code =
          Yojson.Safe.Util.(member "error_code" (parse_json result.raw_output) |> to_string)
        in
        check string (label ^ " code") expected_code code;
        match result.disposition with
        | Tool_result.Failed class_ ->
          check string (label ^ " class") expected_class
            (Tool_result.tool_failure_class_to_string class_)
        | Tool_result.Completed () | Tool_result.Deferred () ->
          fail (label ^ " unexpectedly completed")
      in
      check_failure "no binding" [] "precondition_failed" "workflow_rejection";
      write_file path
        (Yojson.Safe.to_string
           (Channel_gate_discord_binding.encode
              (List.map
                 (fun channel_id ->
                    { Channel_gate_discord_binding.target = Channel channel_id
                    ; keeper_name = "keeper-exec-tools"
                    ; stance = Channel_gate_discord_binding.default_stance
                    })
                 [ "123"; "456" ])));
      check_failure "ambiguous binding" [] "validation_error" "policy_rejection";
      check_failure "foreign channel" [ "channel_id", `String "999" ]
        "validation_error" "policy_rejection";
      check_failure "wrong channel type" [ "channel_id", `Int 123 ]
        "validation_error" "policy_rejection";
      write_file path "{";
      check_failure "unreadable binding" [] "internal_error" "runtime_failure")

(* keeper_surface_read mode=thread, surface=slack. Everything below is refused
   before a channel is chosen, a token is read or Slack is called, so no
   binding store, token file or network is involved. *)
let test_slack_thread_read_refuses_bad_input_before_any_io () =
  with_exec_fixture
    "keeper_surface_read_slack_thread_validation"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let run fields =
        Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
          ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
          ~args:(`Assoc (("mode", `String "thread") :: fields))
      in
      let check_refused label fields =
        let result = run fields in
        let code =
          Yojson.Safe.Util.(member "error_code" (parse_json result.raw_output) |> to_string)
        in
        check string (label ^ " code") "validation_error" code;
        match result.disposition with
        | Tool_result.Failed class_ ->
          check string (label ^ " class") "policy_rejection"
            (Tool_result.tool_failure_class_to_string class_)
        | Tool_result.Completed () | Tool_result.Deferred () ->
          fail (label ^ " unexpectedly completed")
      in
      let slack = "surface", `String "slack" in
      let ts = "thread_ts", `String "1700000000.000100" in
      check_refused "wrong surface" [ "surface", `String "discord"; ts ];
      check_refused "no surface" [ ts ];
      check_refused "no thread_ts" [ slack ];
      check_refused "thread_ts not a string" [ slack; "thread_ts", `Int 1 ];
      check_refused "thread_ts not a ts" [ slack; "thread_ts", `String "yesterday" ];
      check_refused "empty cursor" [ slack; ts; "cursor", `String "" ])

(* mode=emojis is served by the surface it names. Both are refused before a
   binding store, a token or the network is asked. *)
let test_emoji_read_goes_to_the_surface_it_names () =
  with_exec_fixture
    "keeper_surface_read_emojis_by_surface"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let refusal surface =
        let result =
          Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
            ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
            ~args:
              (`Assoc [ "mode", `String "emojis"; "surface", `String surface; "query", `Int 1 ])
        in
        Yojson.Safe.Util.(member "message" (parse_json result.raw_output) |> to_string)
      in
      check string "slack reads the query" "query must be a string" (refusal "slack");
      check string "a surface without emojis"
        "mode='emojis' requires surface='slack' or surface='discord'" (refusal "dashboard"))

(* mode=messages is served by the surface it names, as mode=emojis is: a
   Slack channel's read refuses its own bad input, and a surface with no
   channel to read is refused. Neither asks a binding store, a token or the
   network. *)
let test_messages_read_goes_to_the_surface_it_names () =
  with_exec_fixture
    "keeper_surface_read_messages_by_surface"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let refusal fields =
        let result =
          Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
            ~continuation_channel:None ~config ~meta
            ~principal:Outside_text_laws.Nobody
            ~args:(`Assoc (("mode", `String "messages") :: fields))
        in
        Yojson.Safe.Util.(member "message" (parse_json result.raw_output) |> to_string)
      in
      check string "slack reads the cursor"
        "cursor must not be empty; leave it out to read the first page"
        (refusal [ "surface", `String "slack"; "cursor", `String "" ]);
      check string "slack reads the limit" "limit must be an integer"
        (refusal [ "surface", `String "slack"; "limit", `String "20" ]);
      check string "a surface without channels"
        "mode='messages' requires surface='slack' or surface='discord'"
        (refusal [ "surface", `String "dashboard" ]))

let test_slack_thread_read_rest_errors_map_to_codes () =
  let module Rest = Slack_rest_client in
  List.iter
    (fun (label, error, expected) ->
      check string label expected
        (Tool_args.error_code_to_string
           (Masc.Keeper_slack_thread_read.error_code_of_rest_error error)))
    [ ( "network"
      , Rest.Network
          (Masc_http_client.Request_failed
             (Masc_http_client.Pool.Exchange_failed "dns"))
      , "external_service_unavailable" )
    ; "HTTP 429", Rest.Http_status { code = 429; body = "" }, "rate_limited"
    ; "HTTP 500", Rest.Http_status { code = 500; body = "" }, "external_service_unavailable"
    ; "access withdrawn", Rest.Delivery_withdrawn, "precondition_failed"
    ; "Slack refusal", Rest.refusal_of_code "not_in_channel", "precondition_failed"
    ; "unusable response", Rest.Other "body", "internal_error"
    ]

let test_board_runtime_rejects_unknown_route () =
  let meta = make_meta ~name:"keeper-board-runtime-guard" () in
  let raw =
    Masc.Keeper_tool_board_runtime.handle_board_tool
      ~meta
      ~result_projection:Tool_output.default_model_projection
      ~name:"masc_board_not_registered"
      ~args:(`Assoc [])
  in
  let json = Yojson.Safe.from_string raw in
  check string
    "unknown Board route is explicit"
    "unknown_board_tool"
    Yojson.Safe.Util.(member "error" json |> to_string)
;;

(* #31728 removed the per-keeper tool surface, and with it the descriptor's
   tool group -- every name used to be filed under board/fs/memory/... and
   there is no such field any more. The list therefore says which names the
   model can call, and the group axis is gone rather than collapsed into one
   constant key. Absence is checked against the whole payload, not against a
   group that no longer exists, because a lookup on a missing key answers
   "not there" for every name and proves nothing. *)
let test_keeper_tools_list_names_the_model_visible_tools () =
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let list_result =
    Masc.Keeper_tool_in_process_runtime.handle_tools_list
      ~capability_surface
      ~args:(`Assoc [])
      ()
  in
  let active_names =
    Yojson.Safe.Util.(
      parse_json list_result.KTE.raw_output
      |> member "tools"
      |> member "active"
      |> to_list)
    |> List.map (fun row -> Yojson.Safe.Util.(row |> member "name" |> to_string))
  in
  let names name = List.mem name active_names in
  let is_model_visible name =
    List.exists
      (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
      (Masc.Keeper_tool_policy.keeper_model_tool_schemas ())
  in
  check bool "board tool is named" true (names "masc_board_post");
  check bool "voice tool is named" true (names "keeper_voice_speak");
  check bool "task tool is named" true (names "keeper_task_claim");
  check bool "surface read is named" true (names "keeper_surface_read");
  check bool "tools_list is named" true (names "keeper_tools_list");
  check bool "Grep is named" true (names "Grep");
  check bool "Read is named" true (names "Read");
  check bool "memory tool is named" true (names "keeper_memory_search");
  check bool "MASC task tool tracks the model schemas"
    (is_model_visible "masc_transition") (names "masc_transition");
  check bool "MASC plan tool tracks the model schemas"
    (is_model_visible "masc_plan_get_task") (names "masc_plan_get_task");
  check bool "a board-looking name nobody registered is absent" false
    (String_util.contains_substring list_result.KTE.raw_output "masc_board_fake");
  check bool "the internal Grep route is not a model name" false
    (names "tool_search_files");
  let string_member field obj =
    Yojson.Safe.Util.(member field obj |> to_string)
  in
  let list_member_contains field expected obj =
    json_list_contains expected Yojson.Safe.Util.(member field obj)
  in
  let descriptor_for_internal internal_name =
    match KTD.descriptors_for_internal internal_name with
    | descriptor :: _ -> descriptor
    | [] -> fail ("missing registered descriptor for " ^ internal_name)
  in
  let find_descriptor internal_name =
    `Assoc (KTD.discovery_fields (descriptor_for_internal internal_name))
  in
  let tools_list = find_descriptor "keeper_tools_list" in
  check string
    "tools_list schema authority is the TOML registry"
    "canonical_registry"
    (string_member "input_schema_source" tools_list);
  let execute_descriptor = descriptor_for_internal "tool_execute" in
  let execute_fields = KTD.discovery_fields execute_descriptor in
  check string "discovery_fields internal name" "tool_execute"
    (match List.assoc_opt "internal_name" execute_fields with
     | Some (`String internal_name) -> internal_name
     | _ -> fail "discovery_fields missing internal_name");
  let execute = `Assoc execute_fields in
  check string "Execute public name" "Execute"
    (string_member "public_name" execute);
  check string "Execute executor" "shell_ir"
    (string_member "executor" execute);
  check (list string) "Execute is offered only under its public name"
    [ "Execute" ] (KTD.keeper_model_names execute_descriptor);
  check string "Execute model projection" "preferred_public_name"
    (string_member "keeper_model_projection" execute);
  let policy = Yojson.Safe.Util.member "policy" execute in
  check bool "Execute policy group omitted" true
    (Yojson.Safe.Util.member "policy_group" policy = `Null);
  let schema_shape = Yojson.Safe.Util.member "schema_shape" execute in
  check bool "Execute schema properties include argv" true
    (list_member_contains "properties" "argv" schema_shape);
  check bool "Execute schema properties omit retired executable" false
    (list_member_contains "properties" "executable" schema_shape);
  check bool "Execute schema properties omit retired pipeline" false
    (list_member_contains "properties" "pipeline" schema_shape);
  check bool "Execute schema properties include command" true
    (list_member_contains "properties" "command" schema_shape);
  check bool "Execute schema has no shape errors" true
    (Yojson.Safe.Util.member "schema_errors" schema_shape = `Null);
  let examples = Yojson.Safe.Util.(member "examples" execute |> to_list) in
  let execute_properties =
    Yojson.Safe.Util.(member "properties" schema_shape |> to_list)
    |> List.map Yojson.Safe.Util.to_string
  in
  List.iter
    (fun example ->
       Yojson.Safe.Util.(member "input" example |> to_assoc)
       |> List.iter (fun (key, _) ->
         check bool ("example input property is declared: " ^ key) true
           (List.mem key execute_properties)))
    examples;
  let example_with_program program =
    List.exists
      (fun example ->
         match Yojson.Safe.Util.(member "input" example |> member "argv" |> to_list) with
         | `String argv0 :: _ -> String.equal program argv0
         | _ -> false)
      examples
  in
  check int "Execute has one neutral typed example" 1 (List.length examples);
  check bool "Execute example uses an opaque program identity" true
    (example_with_program "program");
  List.iter
    (fun product_name ->
       check bool ("Execute example excludes product identity " ^ product_name) false
         (example_with_program product_name))
    [ "gh"; "git"; "rg" ];
  check bool "Execute examples use neutral cwd placeholders" true
    (List.for_all
       (fun example ->
          String.equal
            "<allowed-directory>"
            Yojson.Safe.Util.(member "input" example |> member "cwd" |> to_string))
       examples);
  let grep = find_descriptor "tool_search_files" in
  check bool "non-execute descriptor omits examples field" true
    (Yojson.Safe.Util.member "examples" grep = `Null);
  let grep_policy = Yojson.Safe.Util.member "policy" grep in
  check bool "Grep policy group omitted" true
    (Yojson.Safe.Util.member "policy_group" grep_policy = `Null);
  check (list string) "Grep is offered only under its public name"
    [ "Grep" ] (KTD.keeper_model_names (descriptor_for_internal "tool_search_files"));
  let malformed_execute =
    { (descriptor_for_internal "tool_execute") with
      KTD.input_schema =
        `Assoc
          [ "properties", `String "not-an-object"
          ; "required", `List [ `String "ok"; `Int 1; `String "  " ]
          ; "oneOf", `List [ `String "not-an-object"; `Assoc [ "required", `String "bad" ] ]
          ]
    }
  in
  let malformed_shape =
    Yojson.Safe.Util.(
      `Assoc (KTD.discovery_fields malformed_execute) |> member "schema_shape")
  in
  check bool "malformed schema surfaces property error" true
    (list_member_contains
       "schema_errors"
       "properties: expected object, got string"
       malformed_shape);
  check bool "malformed schema surfaces required error" true
    (list_member_contains
       "schema_errors"
       "required: expected non-empty string, got int"
       malformed_shape);
  check bool "malformed schema surfaces whitespace required error" true
    (list_member_contains
       "schema_errors"
       "required: expected non-empty string, got string"
       malformed_shape);
  check bool "malformed schema surfaces oneOf case error" true
    (list_member_contains
       "schema_errors"
       "oneOf[0]: expected object, got string"
       malformed_shape);
  check bool "malformed schema surfaces oneOf required-shape error" true
    (list_member_contains
       "schema_errors"
       "oneOf[1].required: expected string array, got string"
       malformed_shape);
  let one_of_execute =
    { (descriptor_for_internal "tool_execute") with
      KTD.input_schema =
        `Assoc
          [ "properties", `Assoc [ "argv", `Assoc []; "command", `Assoc [] ]
          ; "oneOf"
          , `List
              [ `Assoc [ "required", `List [ `String "argv" ] ]
              ; `Assoc [ "required", `List [] ]
              ]
          ]
    }
  in
  let one_of_shape =
    Yojson.Safe.Util.(
      `Assoc (KTD.discovery_fields one_of_execute) |> member "schema_shape")
  in
  let one_of_required =
    Yojson.Safe.Util.(member "one_of_required" one_of_shape |> to_list)
  in
  check int "oneOf shape keeps both branches" 2 (List.length one_of_required);
  (match one_of_required with
   | [ argv_branch; empty_branch ] ->
     check bool "oneOf argv branch retained" true
       (json_list_contains "argv" argv_branch);
     check int "oneOf empty-required branch retained" 0
       Yojson.Safe.Util.(empty_branch |> to_list |> List.length)
   | _ -> fail "expected exactly two oneOf required branches");
  let empty_shape =
    Yojson.Safe.Util.(
      `Assoc
        (KTD.discovery_fields
           { (descriptor_for_internal "tool_execute") with
             KTD.input_schema = `Assoc []
           })
      |> member "schema_shape")
  in
  check int "empty schema has no properties" 0
    Yojson.Safe.Util.(member "properties" empty_shape |> to_list |> List.length);
  check int "empty schema has no required names" 0
    Yojson.Safe.Util.(member "required" empty_shape |> to_list |> List.length);
  check bool "empty schema has no shape errors" true
    (Yojson.Safe.Util.member "schema_errors" empty_shape = `Null);
  let old_search =
    Masc.Keeper_tool_in_process_runtime.handle_tools_list
      ~capability_surface
      ~args:(`Assoc [ "query", `String "time" ])
      ()
  in
  (match old_search.KTE.disposition with
   | Tool_result.Failed Tool_result.Policy_rejection -> ()
   | Tool_result.Failed class_ ->
     failf
       "retired list query has wrong failure class: %s"
       (Tool_result.tool_failure_class_to_string class_)
   | Tool_result.Completed () | Tool_result.Deferred () ->
     fail "keeper_tools_list still accepted query");
  check string
    "list query rejection is typed"
    "unexpected_arguments"
    (match old_search.data with
     | Some data ->
       Yojson.Safe.Util.(data |> member "error" |> member "kind" |> to_string)
     | None -> fail "list query omitted typed rejection data")

let test_execute_with_outcome_missing_file_is_failure () =
  with_exec_fixture ~require_sandbox:true "keeper_tool_dispatch_runtime_missing_file"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let repo_dir =
        Filename.concat
          (Filename.concat (KES.keeper_playground_root ~config ~meta) "repos")
          "masc-mcp"
      in
      mkdir_p (Filename.concat repo_dir ".git");
      let result =
        execute_call_on_full_surface
          ~config ~meta ~publication_recovery ~ctx_work
          ~name:"Read"
          ~input:(`Assoc [ ("file_path", `String "config/runtime.toml") ])
          ()
      in
      check string "missing file outcome" "failure"
        (outcome_label result.disposition);
      let json = Yojson.Safe.from_string result.raw_output in
      check string "input path preserved" "config/runtime.toml"
        Yojson.Safe.Util.(member "input_file_path" json |> to_string);
      check bool "raw error remains explicit" true
        (Yojson.Safe.Util.member "error" json <> `Null);
      check bool "no inferred path advice" true
        Yojson.Safe.Util.(member "path_resolution" json = `Null);
      check bool "no inferred repository list" true
        Yojson.Safe.Util.(member "available_repos" json = `Null))

let check_publication_write_rejected label result =
  check string (label ^ " outcome") "failure" (outcome_label result.KTE.disposition);
  (match result.disposition with
   | Tool_result.Failed Tool_result.Runtime_failure -> ()
   | Tool_result.Failed failure_class ->
     failf
       "%s wrong failure class: %s"
       label
       (Tool_result.tool_failure_class_to_string failure_class)
   | Tool_result.Completed () -> fail (label ^ " unexpectedly succeeded")
   | Tool_result.Deferred () -> fail (label ^ " unexpectedly deferred"));
  check string
    (label ^ " concise message")
    "publication recovery registry is still initializing"
    result.raw_output;
  let json =
    match result.data with
    | Some data -> data
    | None -> fail (label ^ " omitted typed failure data")
  in
  check string
    (label ^ " typed error")
    "publication_recovery_unavailable"
    Yojson.Safe.Util.(member "error" json |> to_string);
  check string
    (label ^ " exact state")
    "initializing"
    Yojson.Safe.Util.(member "state" json |> to_string);
  check string
    (label ^ " stable category")
    "registry_initializing"
    Yojson.Safe.Util.(member "category" json |> to_string);
  check bool
    (label ^ " write not executed")
    false
    Yojson.Safe.Util.(member "write_executed" json |> to_bool);
  check bool
    (label ^ " keeper remains active")
    true
    Yojson.Safe.Util.(member "keeper_active" json |> to_bool)
;;

let check_publication_recovery_failure
      ~label
      ~expected_message
      ~state
      ~category
      ~sentinels
      ~target
      result
  =
  check string (label ^ " outcome") "failure" (outcome_label result.KTE.disposition);
  (match result.disposition with
   | Tool_result.Failed Tool_result.Runtime_failure -> ()
   | Tool_result.Failed failure_class ->
     failf
       "%s returned wrong failure class: %s"
       label
       (Tool_result.tool_failure_class_to_string failure_class)
   | Tool_result.Completed () -> fail (label ^ " unexpectedly wrote a file")
   | Tool_result.Deferred () -> fail (label ^ " unexpectedly deferred"));
  check string (label ^ " stable message") expected_message result.raw_output;
  let data =
    match result.data with
    | Some data -> data
    | None -> fail (label ^ " omitted typed failure data")
  in
  check string
    (label ^ " typed error")
    "publication_recovery_unavailable"
    Yojson.Safe.Util.(member "error" data |> to_string);
  check string
    (label ^ " data failure class")
    "runtime_failure"
    Yojson.Safe.Util.(member "failure_class" data |> to_string);
  check string
    (label ^ " state")
    state
    Yojson.Safe.Util.(member "state" data |> to_string);
  check string
    (label ^ " category")
    category
    Yojson.Safe.Util.(member "category" data |> to_string);
  check bool
    (label ^ " write not executed")
    false
    Yojson.Safe.Util.(member "write_executed" data |> to_bool);
  check bool
    (label ^ " keeper remains active")
    true
    Yojson.Safe.Util.(member "keeper_active" data |> to_bool);
  let public_output = result.raw_output ^ Yojson.Safe.to_string data in
  List.iter
    (fun (sentinel_label, sentinel) ->
       check bool
         (label ^ " " ^ sentinel_label ^ " is absent from tool output")
         false
         (String_util.contains_substring public_output sentinel))
    sentinels;
  check bool (label ^ " created no file") false (Sys.file_exists target)
;;

let test_initializing_recovery_isolates_only_publication_writes () =
  with_exec_fixture
    ~require_sandbox:true
    ~always_allow:true
    "keeper_tool_dispatch_recovery_initializing"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work ->
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Initializing)
         ; keeper_name = meta.name
         }
       in
       let existing_path = playground_file ~config ~meta "existing.txt" in
       let untouched = "original bytes" in
       write_file existing_path untouched;
       let execute ~name ~input =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name
           ~input
           ()
       in
       (* [mode] belongs to the handler-shape Write input, which only the
          descriptor entry accepts; a model-name call takes the Write schema. *)
       let write_descriptor =
         match KTD.find_public "Write" with
         | Some descriptor -> descriptor
         | None -> fail "Write descriptor missing"
       in
       let execute_write_handler_input ~input =
         execute_descriptor_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~descriptor:write_descriptor
           ~input
           ()
       in
       let lane_result = execute ~name:"keeper_lane_status" ~input:(`Assoc []) in
       check string
         "non-file tool continues"
         "success"
         (outcome_label lane_result.disposition);
       let read_result =
         execute
           ~name:"Read"
           ~input:(`Assoc [ "file_path", `String existing_path ])
       in
       check string
         "read continues"
         "success"
         (outcome_label read_result.disposition);
       check int
         "non-file and read-only tools perform no recovery acquisition"
         0
         (Atomic.get provider_reads);
       let append_existing =
         execute_write_handler_input
           ~input:
             (`Assoc
                [ "path", `String existing_path
                ; "mode", `String "append"
                ; "content", `String " + appended"
                ])
       in
       check string
         "append to an existing file remains recovery-independent"
         "success"
         (outcome_label append_existing.disposition);
       check string
         "append publishes exact bytes while recovery initializes"
         (untouched ^ " + appended")
         (read_file existing_path);
       let append_created_path =
         playground_file ~config ~meta "append-created.txt"
       in
       let append_created =
         execute_write_handler_input
           ~input:
             (`Assoc
                [ "path", `String append_created_path
                ; "mode", `String "append"
                ; "content", `String "created by append"
                ])
       in
       check_publication_write_rejected "append-create" append_created;
       check bool "append-create publishes nothing without recovery" false
         (Sys.file_exists append_created_path);
       check int
         "only append-create acquires publication recovery"
         1
         (Atomic.get provider_reads);
       let still_live = execute ~name:"keeper_lane_status" ~input:(`Assoc []) in
       check string "non-publication tools continue after create refusal" "success"
         (outcome_label still_live.disposition);
       let invalid_write =
         execute
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String ""
                ; "content", `String "must not be published"
                ])
       in
       check string
         "invalid Write is rejected"
         "failure"
         (outcome_label invalid_write.disposition);
       check int "invalid Write performs no additional recovery acquisition" 1
         (Atomic.get provider_reads);
       let write_path = playground_file ~config ~meta "must-not-exist.txt" in
       let write_result =
         execute
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String write_path
                ; "content", `String "must not be published"
                ])
       in
       check_publication_write_rejected "Write" write_result;
       check int "Write reads provider exactly once" 2 (Atomic.get provider_reads);
       check bool "Write created no file" false (Sys.file_exists write_path);
       let edit_result =
         execute
           ~name:"Edit"
           ~input:
             (`Assoc
                [ "file_path", `String existing_path
                ; "old_string", `String (untouched ^ " + appended")
                ; "new_string", `String "mutated"
                ])
       in
       check_publication_write_rejected "Edit" edit_result;
       check int "Edit reads provider exactly once" 3 (Atomic.get provider_reads);
       check string "Edit preserved exact bytes" (untouched ^ " + appended")
         (read_file existing_path))
;;

let test_identical_keeper_invocations_join_across_production_boundaries () =
  with_exec_fixture
    ~bind_eio_context:true
    "keeper_tool_observation_exact_invocation"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let net =
         match Eio_context.get_net_opt () with
         | Some net -> net
         | None -> fail "test Eio net missing"
       in
       Masc.Keeper_tool_call_log.reset_for_testing ();
       Masc.Keeper_execution_join.For_testing.clear ();
       Masc.Keeper_tool_call_log.init ~base_path:config.base_path ();
       Masc.Keeper_chat_store.append_user_message
         ~base_dir:config.base_path
         ~keeper_name:meta.name
         ~content:
           (String.make
              (Masc.Tool_bridge.default_externalize_threshold_bytes + 1)
              'x')
         ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
         ();
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect
         ~finally:(fun () ->
           Masc.Keeper_execution_join.For_testing.clear ();
           Masc.Keeper_tool_call_log.reset_for_testing ();
           bundle.cleanup ())
         (fun () ->
            let trace_id = "keeper-tool-observation-exact-invocation" in
            let turn_ctx_cell = Masc.Keeper_tool_call_log.create_turn_ctx_cell () in
            Masc.Keeper_tool_call_log.set_turn_context
              ~cell:turn_ctx_cell
              ~agent_name:meta.name
              ~trace_id
              ~turn:0
              ~keeper_turn_id:1
              ();
            let callback_saw_committed_row = ref true in
            let ready_callbacks : (string * int * int * string) list ref = ref [] in
            let hooks =
              Masc.Keeper_hooks_agent_core.make_hooks
                ~config
                ~meta_ref:(ref meta)
                ~turn_ctx_cell
                ~trace_id
                ~keeper_turn_id:1
                ~on_tool_result_ready:
                  (fun ~tool_call_id ~turn ~planned_index ~execution_id ~is_error:_ ->
                     let execution_id = Ids.Execution_id.to_string execution_id in
                     let committed =
                       tool_call_rows
                         ~keeper_name:meta.name
                         ~n:8
                         ()
                       |> List.exists (function
                         | `Assoc fields ->
                           (match List.assoc_opt "execution_id" fields with
                            | Some (`String stored) -> String.equal stored execution_id
                            | _ -> false)
                         | _ -> false)
                     in
                     if not committed then callback_saw_committed_row := false;
                     ready_callbacks :=
                       (tool_call_id, turn, planned_index, execution_id)
                       :: !ready_callbacks)
                ()
            in
            let event_bus = Agent_core.Event_bus.create () in
            let subscription =
              Agent_core.Event_bus.subscribe
                ~config:
                  (Agent_core.Event_bus.subscription_config
                     ~capacity:8
                     ~overflow:Agent_core.Event_bus.Drop_oldest
                   |> Result.get_ok)
                event_bus
            in
            let agent =
              Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
                ~net
                ~config:
                  { (Agent_core.Types.default_config ~model:"test-model") with
                    name = meta.name
                  }
                ~tools:bundle.tools
                ~options:{ Agent_core.Agent.default_options with hooks }
                ()
            in
            let execute_identical_occurrence () =
              let options = Agent_core.Agent.options agent in
              match
                Agent_core.Agent_tools.execute_tools
                  ~context:(Agent_core.Agent.context agent)
                  ~tools:
                    (Agent_core.Tool_set.to_list (Agent_core.Agent.tools agent))
                  ~hooks:options.hooks
                  ?tool_approval:options.tool_approval
                  ~event_bus:(Some event_bus)
                  ~tracer:options.tracer
                  ~agent_name:meta.name
                  ~turn_count:0
                  ~usage:(Agent_core.Agent.state agent).usage
                  [ Llm_provider.Types.ToolUse
                      { id = ""
                      ; name = "keeper_surface_read"
                      ; input =
                          `Assoc
                            [ "surface", `String "dashboard"
                            ; "limit", `Int 1
                            ]
                      }
                  ]
              with
              | Ok
                  { Agent_core.Agent_tools.completed_results = [ result ]
                  ; completion = Agent_core.Agent_tools.Continue_after_batch
                  } ->
                result
              | Ok _ -> fail "identical Keeper invocation returned an unexpected report"
              | Error _ -> fail "identical Keeper invocation failed"
            in
            (* Both calls deliberately have the same provider id, turn, planned
               index, tool and input. Their heap identity is the only occurrence
               discriminator, and neither completion is bridged until both hooks
               have registered their joins. *)
            let first = execute_identical_occurrence () in
            let second = execute_identical_occurrence () in
            check bool
              "production dispatch creates distinct invocation objects"
              false
              (first.invocation == second.invocation);
            check string
              "provider ids are structurally identical"
              (Agent_core.Tool_contract.Invocation.tool_use_id first.invocation)
              (Agent_core.Tool_contract.Invocation.tool_use_id second.invocation);
            check int
              "turns are structurally identical"
              (Agent_core.Tool_contract.Invocation.turn first.invocation)
              (Agent_core.Tool_contract.Invocation.turn second.invocation);
            check int
              "planned indices are structurally identical"
              (Agent_core.Tool_contract.Invocation.planned_index first.invocation)
              (Agent_core.Tool_contract.Invocation.planned_index second.invocation);
            check bool
              "schedules are structurally identical"
              true
              (Agent_core.Tool_contract.Invocation.schedule first.invocation
               = Agent_core.Tool_contract.Invocation.schedule second.invocation);
            check bool
              "completion contracts are structurally identical"
              true
              (Agent_core.Tool_contract.Invocation.completion first.invocation
               = Agent_core.Tool_contract.Invocation.completion second.invocation);
            let original_result_bytes =
              List.map
                (fun (result : Agent_core.Agent_tools.tool_execution_result) ->
                   match Tool_output.decode_from_agent_core result.content with
                   | Tool_output.Decoded reference ->
                     let original =
                       fetch_artifact_exn
                         ~base_path:config.base_path
                         reference
                     in
                     check bool
                       "externalized result is smaller than its original payload"
                       true
                       (String.length result.content < String.length original);
                     String.length original
                   | Tool_output.Not_marker ->
                     fail "production Keeper result was not externalized"
                   | Tool_output.Invalid_marker { detail } ->
                     failf "production Keeper result has invalid marker: %s" detail)
                [ first; second ]
            in
            let expected_original_bytes =
              match original_result_bytes with
              | [ first_bytes; second_bytes ] ->
                check int
                  "identical reads externalize the same original byte count"
                  first_bytes
                  second_bytes;
                first_bytes
              | _ -> fail "expected original byte counts for two Keeper results"
            in
            let completion_json =
              Agent_core.Event_bus.drain subscription
              |> List.filter_map (fun (event : Agent_core.Event_bus.event) ->
                match event.payload with
                | Agent_core.Event_bus.ToolCompleted _ ->
                  Masc.Keeper_event_bridge.native_event_to_json event
                | _ -> None)
            in
            check int
              "both production completions reach the bridge"
              2
              (List.length completion_json);
            let string_member key = function
              | `Assoc fields ->
                (match List.assoc_opt key fields with
                 | Some (`String value) -> Some value
                 | _ -> None)
              | _ -> None
            in
            let event_execution_ids =
              List.map
                (fun json ->
                   match
                     Option.bind
                       (match json with
                        | `Assoc fields -> List.assoc_opt "payload" fields
                        | _ -> None)
                       (string_member "execution_id")
                   with
                   | Some execution_id -> execution_id
                   | None -> fail "bridged Keeper completion has no execution_id")
                completion_json
            in
            check int
              "each occurrence keeps a distinct execution id"
              2
              (List.length (List.sort_uniq String.compare event_execution_ids));
            let log_rows =
              tool_call_rows
                ~keeper_name:meta.name
                ~n:2
                ()
            in
            check int "both calls reach the durable tool log" 2 (List.length log_rows);
            let log_execution_ids =
              List.map
                (fun row ->
                   match string_member "execution_id" row with
                   | Some execution_id -> execution_id
                   | None -> fail "durable Keeper tool row has no execution_id")
                log_rows
            in
            let ready_callbacks = List.rev !ready_callbacks in
            check bool
              "result-ready callbacks observe their committed rows"
              true
              !callback_saw_committed_row;
            check int
              "one result-ready callback per execution"
              2
              (List.length ready_callbacks);
            List.iter
              (fun (tool_call_id, turn, planned_index, _) ->
                 check string "callback preserves opaque provider id" "" tool_call_id;
                 check int "callback preserves Agent Core turn" 0 turn;
                 check int "callback preserves planned index" 0 planned_index)
              ready_callbacks;
            let callback_execution_ids =
              List.map (fun (_, _, _, execution_id) -> execution_id) ready_callbacks
            in
            check
              (list string)
              "callback and durable-log joins agree"
              (List.sort String.compare log_execution_ids)
              (List.sort String.compare callback_execution_ids);
            check
              (list string)
              "event and durable-log joins agree"
              (List.sort String.compare log_execution_ids)
              (List.sort String.compare event_execution_ids);
            List.iter
              (fun row ->
                 match row with
                 | `Assoc fields ->
                   (match List.assoc_opt "result_bytes" fields with
                    | Some (`Int bytes) ->
                      check int
                        "handler original-byte observation reaches durable row"
                        expected_original_bytes
                        bytes
                    | _ -> fail "durable Keeper tool row has no result_bytes")
                 | _ -> fail "durable Keeper tool row is not an object")
              log_rows;
            check int
              "post hooks consume both handler observations"
              0
              (Masc.Keeper_tool_call_log.pending_truncation_count_for_testing ());
            check int
              "bridge consumes both exact joins"
              0
              (Masc.Keeper_execution_join.For_testing.size ())))
;;

let test_manual_gate_does_not_defer_internal_memory_write () =
  with_exec_fixture
    "keeper_tool_dispatch_manual_memory_write_no_gate"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
       let keepers_dir =
         Config_dir_resolver.keepers_dir_for_base_path
           ~base_path:config.base_path
       in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"keeper_memory_write"
           ~input:
             (`Assoc
                [ "title", `String "internal memory"
                ; "content", `String "persists without external Gate approval"
                ])
           ()
       in
       check string
         "Manual Gate memory write outcome"
         "success"
         (outcome_label result.KTE.disposition);
       (match
          Masc.Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name
        with
        | Ok (Some { facts = [ fact ]; _ }) ->
          check string "internal write commits the exact claim"
            "**internal memory** persists without external Gate approval" fact.claim
        | Ok (Some { facts; _ }) -> failf "expected one current fact, got %d" (List.length facts)
        | Ok None -> fail "internal memory write committed no snapshot"
        | Error detail -> fail detail);
       (match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [] -> ()
        | Ok entries ->
          failf
            "internal memory write unexpectedly created %d Gate approvals"
            (List.length entries)
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)))
;;

let test_publication_initialization_crash_is_redacted () =
  let exception Sensitive_initialization_crash of string in
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_recovery_crash_redaction"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work ->
       let sensitive = "private-publication-bootstrap-cause" in
       let exception_ = Sensitive_initialization_crash sensitive in
       let backtrace = Printexc.get_callstack 32 in
       let publication_recovery =
         { Publication_availability.provider =
             Publication_availability.constant
               (Publication_availability.Initialization_crashed
                  (exception_, backtrace))
         ; keeper_name = meta.name
         }
       in
       let path = playground_file ~config ~meta "crash-must-not-write.txt" in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "content", `String "must not be published"
                ])
           ()
       in
       (match result.disposition with
        | Tool_result.Failed Tool_result.Runtime_failure -> ()
        | Tool_result.Failed failure_class ->
          failf
            "crashed initialization returned wrong failure class: %s"
            (Tool_result.tool_failure_class_to_string failure_class)
        | Tool_result.Completed () -> fail "crashed initialization unexpectedly wrote a file"
        | Tool_result.Deferred () -> fail "crashed initialization unexpectedly deferred");
       check string
         "crash message is concise and redacted"
         "publication recovery registry initialization crashed"
         result.raw_output;
       let data =
         match result.data with
         | Some data -> data
         | None -> fail "crashed initialization omitted typed failure data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "crash data contains only the public typed projection"
         (`Assoc
            [ "error", `String "publication_recovery_unavailable"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "initialization_crashed"
            ; "category", `String "registry_initialization_crashed"
            ; ( "detail"
              , `String "publication recovery registry initialization crashed" )
            ; "write_executed", `Bool false
            ; "keeper_active", `Bool true
            ])
         data;
       let rendered_data = Yojson.Safe.to_string data in
       let exception_text = Printexc.to_string exception_ in
       let backtrace_text = Printexc.raw_backtrace_to_string backtrace in
       check bool
         "exception payload is absent from message"
         false
         (String_util.contains_substring result.raw_output exception_text);
       check bool
         "exception payload is absent from data"
         false
         (String_util.contains_substring rendered_data exception_text);
       if backtrace_text <> ""
       then (
         check bool
           "backtrace is absent from message"
           false
           (String_util.contains_substring result.raw_output backtrace_text);
         check bool
           "backtrace is absent from data"
           false
           (String_util.contains_substring rendered_data backtrace_text));
       check bool "crashed initialization created no file" false
         (Sys.file_exists path))
;;

let test_publication_reconciliation_evidence_is_redacted () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_recovery_evidence_redaction"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let registry =
         match publication_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let fs =
         match Fs_compat.get_fs_opt () with
         | Some fs -> fs
         | None -> fail "fixture did not install its Eio filesystem"
       in
       let workspace_stat =
         Eio.Path.stat ~follow:true Eio.Path.(fs / config.base_path)
       in
       let operation_id_text = "c3f1589a-e8d4-4a91-aad2-5b6bc54528a7" in
       let operation_id =
         match Uuidm.of_string operation_id_text with
         | Some operation_id -> operation_id
         | None -> fail "test operation ID is not a UUID"
       in
       let allowed_root_sentinel =
         Filename.concat config.base_path "private-allowed-root-path-sentinel"
       in
       (match
          Recovery_test.seed_prepared
            ~registry:(registry)
            ~owner:meta.name
            ~operation_id
            ~allowed_root_path:allowed_root_sentinel
            ~allowed_root_device:workspace_stat.dev
            ~allowed_root_inode:workspace_stat.ino
            ~parent_components:[]
            ~parent_device:workspace_stat.dev
            ~parent_inode:workspace_stat.ino
            ~target_leaf:"redaction-target.txt"
            ~permissions:0o600
        with
        | Ok () -> ()
       | Error error ->
          fail (Recovery_test.fixture_error_to_string error));
       (match
          Recovery_test.write_raw_record
            ~registry:(registry)
            ~owner:meta.name
            ~area:Recovery_test.Forensic
            ~record_name:operation_id_text
            ~raw:"{not-the-derived-forensic-record"
        with
        | Ok () -> ()
        | Error error ->
          fail (Recovery_test.fixture_error_to_string error));
       let target = playground_file ~config ~meta "must-not-write.txt" in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String "must not be published"
                ])
           ()
       in
       check_publication_recovery_failure
         ~label:"blocked recovery"
         ~expected_message:
           "publication recovery lane is blocked by reconciliation"
         ~state:"lane_unavailable"
         ~category:"lane_reconciliation_blocked"
         ~sentinels:
           [ "allowed-root path", allowed_root_sentinel
           ; "operation ID", operation_id_text
           ]
         ~target
         result)
;;

let test_publication_registry_evidence_is_redacted () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_registry_evidence_redaction"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work ->
       let fs =
         match Fs_compat.get_fs_opt () with
         | Some fs -> fs
         | None -> fail "fixture did not install its Eio filesystem"
       in
       let registry_path_sentinel =
         Filename.concat
           config.base_path
           "private-registry-exception-path-sentinel"
       in
       let registry_error =
         Eio.Switch.run @@ fun sw ->
         match
           Fs_compat.Publication_recovery.open_registry
             ~sw
             ~fs
             ~registry_root:Eio.Path.(fs / registry_path_sentinel)
         with
         | Error error -> error
         | Ok _ -> fail "missing registry root unexpectedly opened"
       in
       let publication_recovery =
         { Publication_availability.provider =
             Publication_availability.constant
               (Publication_availability.Registry_unavailable registry_error)
         ; keeper_name = meta.name
         }
       in
       let target = playground_file ~config ~meta "registry-must-not-write.txt" in
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String "must not be published"
                ])
           ()
       in
       check_publication_recovery_failure
         ~label:"unavailable registry"
         ~expected_message:"publication recovery registry is unavailable"
         ~state:"registry_unavailable"
         ~category:"registry_unavailable"
         ~sentinels:[ "registry path evidence", registry_path_sentinel ]
         ~target
         result)
;;

let test_publication_write_rereads_live_provider_after_initialization () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_recovery_transition"
    (fun ~config ~meta ~publication_recovery:fixture_recovery ~ctx_work ->
       let registry =
         match fixture_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let state = Atomic.make Publication_availability.Initializing in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Atomic.get state)
         ; keeper_name = meta.name
         }
       in
       let path = playground_file ~config ~meta "after-initialization.txt" in
       let execute () =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "content", `String "available"
                ])
           ()
       in
       let initializing = execute () in
       check_publication_write_rejected "initializing Write" initializing;
       check bool "initializing Write created no file" false (Sys.file_exists path);
       Atomic.set state (Publication_availability.Available registry);
       let available = execute () in
       check string
         "next Write uses available provider"
         "success"
         (outcome_label available.disposition);
       check string "next Write published exact bytes" "available" (read_file path);
       check int "provider was reread once for each Write" 2
         (Atomic.get provider_reads);
       let edit =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Edit"
           ~input:
             (`Assoc
                [ "file_path", `String path
                ; "old_string", `String "available"
                ; "new_string", `String "edited"
                ])
           ()
       in
       check string
         "next Edit uses available provider"
         "success"
         (outcome_label edit.disposition);
       check string "next Edit published exact bytes" "edited" (read_file path);
       check int "Edit performs exactly one additional provider read" 3
         (Atomic.get provider_reads))
;;

let test_publication_write_cancellation_releases_exact_lane () =
  let exception Cancel_write in
  let dir = temp_dir "keeper_tool_dispatch_recovery_cancel" in
  let registry_dir = Filename.concat dir "recovery" in
  let workspace_dir = Filename.concat dir "workspace" in
  Unix.mkdir registry_dir 0o755;
  Unix.mkdir workspace_dir 0o755;
  let target_path = Filename.concat workspace_dir "target.txt" in
  write_file target_path "old";
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio.Switch.run @@ fun sw ->
       let fs = Eio.Stdenv.fs env in
       let registry_root = Eio.Path.(fs / registry_dir) in
       let registry =
         match
           Fs_compat.Publication_recovery.open_registry
             ~sw
             ~fs
             ~registry_root
         with
         | Ok registry -> registry
         | Error error ->
           fail
             (Fs_compat.Publication_recovery.registry_error_to_string error)
       in
       (match Fs_compat.Publication_recovery.discover_owners registry with
        | Ok [] -> ()
        | Ok _ -> fail "fresh recovery registry contained an owner"
        | Error error ->
          fail
            (Fs_compat.Publication_recovery.discovery_error_to_string
               error));
       let keeper_name = "publication-write-cancel" in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Available registry)
         ; keeper_name
         }
       in
       let parent = Eio.Path.(fs / workspace_dir) in
       let parent_stat = Eio.Path.stat ~follow:true parent in
       let recovery_target =
         match
           Fs_compat.capability_publication_target
             ~allowed_root_path:workspace_dir
             ~allowed_root_device:parent_stat.dev
             ~allowed_root_inode:parent_stat.ino
             ~parent_components:[]
             ~target_leaf:"target.txt"
             ~permissions:0o644
         with
         | Ok target -> target
         | Error error ->
           fail
             (Fs_compat.capability_publication_target_error_to_string error)
       in
       let cancellation_hook_observed = Atomic.make false in
       (match
          Publication_availability.with_access
            publication_recovery
            (fun publication_recovery_access ->
               Eio.Cancel.sub (fun cancellation_context ->
                 Capability_write_test.replace_capability_file
                   ~before_stage:(function
                     | Fs_compat.Acquire_mutation_lease ->
                       Atomic.set cancellation_hook_observed true;
                       Eio.Cancel.cancel cancellation_context Cancel_write;
                       Eio.Fiber.check ()
                     | _ -> ())
                   ~recovery:publication_recovery_access
                   ~parent
                   ~target:recovery_target
                   "cancelled"))
        with
        | exception Eio.Cancel.Cancelled Cancel_write ->
          ()
        | exception exn ->
          fail ("wrong cancellation evidence: " ^ Printexc.to_string exn)
        | Error unavailable ->
          fail
            (Publication_availability.unavailable_to_string unavailable)
        | Ok
            (Fs_compat.Publication_recovery.Lane_released
              (Error error)) ->
          fail (Fs_compat.capability_write_error_to_string error)
        | Ok
            (Fs_compat.Publication_recovery.Lane_released (Ok ()))
        | Ok (Fs_compat.Publication_recovery.Lane_release_failed _) ->
          fail "cancelled publication write returned normally");
       check bool "cancellation occurred inside the real store borrow" true
         (Atomic.get cancellation_hook_observed);
       check int "cancelled write reads provider exactly once" 1
         (Atomic.get provider_reads);
       check string "cancelled write preserves target" "old" (read_file target_path);
       (match
          Publication_availability.with_access
            publication_recovery
            (fun publication_recovery_access ->
               Fs_compat.replace_capability_file
                 ~recovery:publication_recovery_access
                 ~parent
                 ~target:recovery_target
                 "recovered")
        with
        | Ok
            (Fs_compat.Publication_recovery.Lane_released (Ok ())) ->
          ()
        | Ok
            (Fs_compat.Publication_recovery.Lane_released
              (Error error)) ->
          fail (Fs_compat.capability_write_error_to_string error)
        | Ok (Fs_compat.Publication_recovery.Lane_release_failed _) ->
          fail "successful publication failed to release its lane"
        | Error unavailable ->
          fail
            (Publication_availability.unavailable_to_string unavailable));
       check int "next write reacquires the same owner exactly once" 2
         (Atomic.get provider_reads);
       check string "next write succeeds after cancellation cleanup" "recovered"
         (read_file target_path))
;;

let test_real_publication_release_failure_preserves_effect_truth () =
  let exception Injected_release_failure of string in
  let exception Injected_write_failure of string in
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_release_failure_effect_truth"
    (fun ~config ~meta ~publication_recovery:fixture_recovery ~ctx_work ->
       let registry =
         match fixture_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Available registry)
         ; keeper_name = meta.name
         }
       in
       let target = playground_file ~config ~meta "release-effect.txt" in
       let execute_at target content =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String content
                ])
           ()
       in
       let execute content = execute_at target content in
       let warmup = execute "warmup" in
       check string "warmup Write succeeds" "success"
         (outcome_label warmup.disposition);
       let release_fault =
         match
           Recovery_test.lane_scope_release_fault
             ~owner:meta.name
             ~exception_:
               (Injected_release_failure
                  "private-release-failure-evidence")
         with
         | Ok fault -> fault
         | Error error ->
           fail (Recovery_test.validation_error_to_string error)
       in
       let committed =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           execute "committed")
       in
       (match committed.disposition with
        | Tool_result.Failed Tool_result.Runtime_failure -> ()
        | Tool_result.Failed failure_class ->
          failf
            "cleanup failure received wrong class: %s"
            (Tool_result.tool_failure_class_to_string failure_class)
        | Tool_result.Completed () -> fail "cleanup failure was reported as success"
        | Tool_result.Deferred () -> fail "cleanup failure was reported as deferred");
       check string
         "committed effect and cleanup failure are both explicit"
         "filesystem publication committed, but publication recovery lane cleanup failed"
         committed.raw_output;
       let committed_data =
         match committed.data with
         | Some data -> data
         | None -> fail "cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "committed cleanup failure has the exact typed public projection"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Bool true
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc [ "outcome", `String "success" ] )
            ])
         committed_data;
       check string "committed bytes reached the real target" "committed"
         (read_file target);
       let recovered = execute "recovered" in
       check string "same Keeper lane recovers on the next Write" "success"
         (outcome_label recovered.disposition);
       check string "recovered Write publishes exact bytes" "recovered"
         (read_file target);
       let write_fault =
         Recovery_test.replace_dispatch_fault
           ~stage:Recovery_test.Before_parent_sync
           ~exception_:
             (Injected_write_failure "private-write-failure-evidence")
       in
       let failed_after_replace =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           Recovery_test.with_replace_dispatch_fault write_fault (fun () ->
             execute "replaced-before-failure"))
       in
       (match failed_after_replace.disposition with
        | Tool_result.Failed Tool_result.Runtime_failure -> ()
        | Tool_result.Failed failure_class ->
          failf
            "post-replace cleanup failure received wrong class: %s"
            (Tool_result.tool_failure_class_to_string failure_class)
        | Tool_result.Completed () -> fail "post-replace cleanup failure was reported as success"
        | Tool_result.Deferred () -> fail "post-replace cleanup failure was reported as deferred");
       check string
         "post-replace callback and cleanup failures remain explicit"
         "filesystem publication produced an observable filesystem effect before the publication callback and recovery lane cleanup both failed"
         failed_after_replace.raw_output;
       let failed_after_replace_data =
         match failed_after_replace.data with
         | Some data -> data
         | None -> fail "post-replace cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "post-replace cleanup failure preserves exact typed effect truth"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Bool true
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc
                  [ "outcome", `String "failure"
                  ; "failure_class", `String "runtime_failure"
                  ; "filesystem_target_effect", `String "target_replaced"
                  ; "filesystem_created_parent_effects", `List []
                  ] )
            ])
         failed_after_replace_data;
       check string
         "post-replace failure retains the bytes observed on disk"
         "replaced-before-failure"
         (read_file target);
       let recovered_after_callback_failure =
         execute "recovered-after-callback-failure"
       in
       check string
         "same Keeper lane recovers after callback and cleanup failure"
         "success"
         (outcome_label recovered_after_callback_failure.disposition);
       let unknown_fault =
         Recovery_test.remove_staging_payload_before_publish ()
       in
       let unknown_target_effect =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           Recovery_test.with_replace_dispatch_fault unknown_fault (fun () ->
             execute "must-not-replace-existing-target"))
       in
       check string
         "unknown target effect is not guessed as executed or unchanged"
         "filesystem publication callback and publication recovery lane cleanup both failed"
         unknown_target_effect.raw_output;
       let unknown_target_effect_data =
         match unknown_target_effect.data with
         | Some data -> data
         | None -> fail "unknown-target cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "unknown target effect remains indeterminate in the public projection"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Null
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc
                  [ "outcome", `String "failure"
                  ; "failure_class", `String "runtime_failure"
                  ; "filesystem_target_effect", `String "target_state_unknown"
                  ; "filesystem_created_parent_effects", `List []
                  ] )
            ])
         unknown_target_effect_data;
       check string
         "failed real rename preserves the prior target bytes"
         "recovered-after-callback-failure"
         (read_file target);
       let recovered_after_unknown = execute "recovered-after-unknown" in
       check string
         "same Keeper lane recovers after indeterminate target observation"
         "success"
         (outcome_label recovered_after_unknown.disposition);
       let created_parent =
         playground_file ~config ~meta "created-parent-effect"
       in
       let nested_target = Filename.concat created_parent "child.txt" in
       let unchanged_fault =
         Recovery_test.replace_dispatch_fault
           ~stage:Recovery_test.Before_publish_replace
           ~exception_:
             (Injected_write_failure "private-before-publish-evidence")
       in
       let parent_effect =
         Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
           Recovery_test.with_replace_dispatch_fault unchanged_fault (fun () ->
             execute_at nested_target "must-not-reach-target"))
       in
       check string
         "created parent remains an observed effect when target is unchanged"
         "filesystem publication produced an observable filesystem effect before the publication callback and recovery lane cleanup both failed"
         parent_effect.raw_output;
       let parent_effect_data =
         match parent_effect.data with
         | Some data -> data
         | None -> fail "created-parent cleanup failure omitted typed data"
       in
       check
         (testable Yojson.Safe.pp Yojson.Safe.equal)
         "created-parent effect joins with the unchanged target effect"
         (`Assoc
            [ "error", `String "publication_recovery_cleanup_failed"
            ; "failure_class", `String "runtime_failure"
            ; "state", `String "lane_release_failed"
            ; ( "detail"
              , `String
                  "publication recovery lane cleanup failed after the publication callback returned" )
            ; "write_executed", `Bool true
            ; "keeper_active", `Bool true
            ; ( "publication_result"
              , `Assoc
                  [ "outcome", `String "failure"
                  ; "failure_class", `String "runtime_failure"
                  ; "filesystem_target_effect", `String "target_unchanged"
                  ; ( "filesystem_created_parent_effects"
                    , `List
                        [ `Assoc
                            [ ( "target_effect"
                              , `String "directory_created_requested_mode" )
                            ; "child_sync", `String "succeeded"
                            ; "parent_sync", `String "succeeded"
                            ]
                        ] )
                  ] )
            ])
         parent_effect_data;
       check bool "created parent remains on disk" true
         (Sys.file_exists created_parent && Sys.is_directory created_parent);
       check bool "failed pre-publish target remains absent" false
         (Sys.file_exists nested_target);
       check int "each real Write reads the provider exactly once" 8
         (Atomic.get provider_reads))
;;

let test_real_directory_release_failure_preserves_effect_truth () =
  let exception Injected_release_failure of string in
  let exception Injected_directory_failure of string in
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_directory_release_effect_truth"
    (fun ~config ~meta ~publication_recovery:fixture_recovery ~ctx_work ->
       let registry =
         match fixture_recovery.provider () with
         | Publication_availability.Available registry -> registry
         | Publication_availability.Initializing
         | Publication_availability.Registry_unavailable _
         | Publication_availability.Initialization_crashed _
         | Publication_availability.Non_runtime ->
           fail "fixture did not provide its exact recovery registry"
       in
       let provider_reads = Atomic.make 0 in
       let publication_recovery =
         { Publication_availability.provider =
             (fun () ->
                Atomic.incr provider_reads;
                Publication_availability.Available registry)
         ; keeper_name = meta.name
         }
       in
       let execute target content =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"Write"
           ~input:
             (`Assoc
                [ "file_path", `String target
                ; "content", `String content
                ])
           ()
       in
       let warmup_target = playground_file ~config ~meta "lane-warmup.txt" in
       let warmup = execute warmup_target "warmup" in
       check string "directory matrix warmup succeeds" "success"
         (outcome_label warmup.disposition);
       let release_fault =
         match
           Recovery_test.lane_scope_release_fault
             ~owner:meta.name
             ~exception_:
               (Injected_release_failure
                  "private-directory-release-failure-evidence")
         with
         | Ok fault -> fault
         | Error error ->
           fail (Recovery_test.validation_error_to_string error)
       in
       let run_case
             ~label
             ~stage
             ~expected_message
             ~expected_target_effect
             ~expected_write_executed
             ~expected_directory_exists
         =
         let parent = playground_file ~config ~meta label in
         let target = Filename.concat parent "child.txt" in
         let fault =
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .created_directory_fault
             ~stage
             ~exception_:(Injected_directory_failure label)
         in
         let result =
           Recovery_test.with_lane_scope_release_fault release_fault (fun () ->
             Masc.Keeper_tool_filesystem_runtime.For_testing
             .with_created_directory_fault
               fault
               (fun () -> execute target "must-not-reach-target"))
         in
         (match result.disposition with
          | Tool_result.Failed Tool_result.Runtime_failure -> ()
          | Tool_result.Failed failure_class ->
            failf
              "%s returned wrong failure class: %s"
              label
              (Tool_result.tool_failure_class_to_string failure_class)
          | Tool_result.Completed () -> failf "%s unexpectedly succeeded" label
          | Tool_result.Deferred () -> failf "%s unexpectedly deferred" label);
         check string (label ^ " message") expected_message result.raw_output;
         let data =
           match result.data with
           | Some data -> data
           | None -> failf "%s omitted typed data" label
         in
         check
           (testable Yojson.Safe.pp Yojson.Safe.equal)
           (label ^ " exact typed projection")
           (`Assoc
              [ "error", `String "publication_recovery_cleanup_failed"
              ; "failure_class", `String "runtime_failure"
              ; "state", `String "lane_release_failed"
              ; ( "detail"
                , `String
                    "publication recovery lane cleanup failed after the publication callback returned" )
              ; "write_executed", expected_write_executed
              ; "keeper_active", `Bool true
              ; ( "publication_result"
                , `Assoc
                    [ "outcome", `String "failure"
                    ; "failure_class", `String "runtime_failure"
                    ; ( "filesystem_directory_target_effect"
                      , `String expected_target_effect )
                    ; "filesystem_created_parent_effects", `List []
                    ] )
              ])
           data;
         check bool (label ^ " directory state") expected_directory_exists
           (Sys.file_exists parent && Sys.is_directory parent);
         check bool (label ^ " target remains absent") false
           (Sys.file_exists target)
       in
       let recover_lane content =
         let result = execute warmup_target content in
         check string "same Keeper lane recovers between directory cases"
           "success"
           (outcome_label result.disposition)
       in
       run_case
         ~label:"directory-unchanged"
         ~stage:
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .Before_create_directory
         ~expected_message:
           "filesystem publication left the target unchanged, but publication recovery lane cleanup failed"
         ~expected_target_effect:"directory_unchanged"
         ~expected_write_executed:(`Bool false)
         ~expected_directory_exists:false;
       recover_lane "recovered-after-directory-unchanged";
       run_case
         ~label:"directory-state-unknown"
         ~stage:
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .Before_inspect_created_directory
         ~expected_message:
           "filesystem publication callback and publication recovery lane cleanup both failed"
         ~expected_target_effect:"directory_state_unknown"
         ~expected_write_executed:`Null
         ~expected_directory_exists:true;
       recover_lane "recovered-after-directory-unknown";
       run_case
         ~label:"directory-created-validated"
         ~stage:
           Masc.Keeper_tool_filesystem_runtime.For_testing
           .Before_apply_directory_permissions
         ~expected_message:
           "filesystem publication produced an observable filesystem effect before the publication callback and recovery lane cleanup both failed"
         ~expected_target_effect:"directory_created_validated"
         ~expected_write_executed:(`Bool true)
         ~expected_directory_exists:true;
       check int "each directory matrix Write reads the provider exactly once" 6
         (Atomic.get provider_reads))
;;

(* The constitution tools reach their handler only if the name routes through
   the descriptor to Tool_constitution_write / Tool_constitution_remove. The
   constitution suites call the runtime functions directly, so that hop was
   carried by the exhaustive match alone: a descriptor pointed at the wrong
   handler still compiles. This drives it the way a keeper does, by name. *)
let test_constitution_tools_dispatch_by_name () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_constitution"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run name input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name ~input ()
      in
      let written =
        run "keeper_constitution_write"
          (`Assoc [ "text", `String "open before you record" ])
      in
      let written_json = check_success_result "keeper_constitution_write" written in
      let article_id = json_string_field ~default:"" "article_id" written_json in
      check bool "the write returns a minted article id" true
        (String.length article_id = 34);
      (* The handler wrote into this world, not somewhere else. *)
      let ledger =
        match
          Masc.World_constitution_store.load ~base_path:config.Workspace.base_path
            ~resolve_subject:(fun _ -> true)
        with
        | Ok ledger -> ledger
        | Error error ->
          fail (Masc.World_constitution_store.read_error_to_string error)
      in
      check int "the world holds the norm" 1
        (List.length ledger.Masc.World_constitution_store.articles);
      let removed =
        run "keeper_constitution_remove"
          (`Assoc [ "article_id", `String article_id ])
      in
      ignore (check_success_result "keeper_constitution_remove" removed);
      let after =
        match
          Masc.World_constitution_store.load ~base_path:config.Workspace.base_path
            ~resolve_subject:(fun _ -> true)
        with
        | Ok ledger -> ledger.Masc.World_constitution_store.articles
        | Error error ->
          fail (Masc.World_constitution_store.read_error_to_string error)
      in
      check int "taking it back empties the world" 0 (List.length after))
;;

(* A removal carries its digest both ways: the answer names what left, and
   the ledger line keeps why. *)
let test_constitution_remove_leaves_a_reasoned_digest () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_constitution_digest"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run name input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name ~input ()
      in
      let written =
        run "keeper_constitution_write"
          (`Assoc [ "text", `String "record the reason with the removal" ])
      in
      let written_json =
        check_success_result "keeper_constitution_write" written
      in
      let article_id =
        json_string_field ~default:"" "article_id" written_json
      in
      let removed =
        run "keeper_constitution_remove"
          (`Assoc
            [ "article_id", `String article_id
            ; "reason", `String "superseded by the board's new rule"
            ])
      in
      let removed_json =
        check_success_result "keeper_constitution_remove" removed
      in
      check string "the answer names what left"
        "record the reason with the removal"
        (json_string_field ~default:"" "removed_text" removed_json);
      check string "the answer echoes why"
        "superseded by the board's new rule"
        (json_string_field ~default:"" "reason" removed_json);
      let path =
        Masc.World_constitution_store.ledger_path
          ~base_path:config.Workspace.base_path
      in
      let lines = In_channel.with_open_text path In_channel.input_lines in
      (match List.rev lines with
      | [] -> fail "the ledger holds no line"
      | last :: _ -> (
        match
          Masc.World_constitution_wire.entry_of_json
            (Yojson.Safe.from_string last)
        with
        | Ok (Masc.World_constitution_types.Removed { reason; _ }) -> (
          match reason with
          | Some why ->
            check string "the ledger keeps why"
              "superseded by the board's new rule" why
          | None -> fail "the removal line carries no reason")
        | Ok (Masc.World_constitution_types.Added _) ->
          fail "the last ledger line is not the removal"
        | Ok (Masc.World_constitution_types.Replaced _) ->
          fail "the last ledger line is not the removal"
        | Error error ->
          fail (Masc.World_constitution_wire.decode_error_to_string error))))
;;

let test_constitution_history_is_visible_to_later_keeper () =
  with_exec_fixture "keeper_constitution_history_reader"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run ~meta name input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name ~input ()
        |> check_success_result name in
      let path = Masc.World_constitution_store.ledger_path ~base_path:config.Workspace.base_path in
      let empty = run ~meta "keeper_constitution_read" (`Assoc []) in
      check int "fresh world has no history" 0
        (List.length Yojson.Safe.Util.(empty |> member "entries" |> to_list));
      check bool "read does not create the ledger" false (Sys.file_exists path);
      let remove text reason =
        let written = run ~meta "keeper_constitution_write" (`Assoc ["text", `String text]) in
        let id = json_string_field ~default:"" "article_id" written in
        let args = ("article_id", `String id) :: (match reason with
          | None -> [] | Some reason -> ["reason", `String reason]) in
        ignore (run ~meta "keeper_constitution_remove" (`Assoc args));
        id in
      let first = remove "Retired norm from the earlier turn." (Some "Replaced by the board agreement.") in
      let second = remove "Another withdrawn norm." None in
      (* A broken ledger row must remain visible as a diagnostic to the reader,
         without concealing the successfully decoded moves around it. *)
      let out = open_out_gen [Open_wronly; Open_append] 0o600 path in
      Fun.protect ~finally:(fun () -> close_out_noerr out) (fun () -> output_string out "not-json\n");
      let before = In_channel.with_open_bin path In_channel.input_all in
      let later = {meta with name="later-reader"} in
      let history = run ~meta:later "keeper_constitution_read" (`Assoc []) in
      check int "withdrawn norms stay out of force" 0
        Yojson.Safe.Util.(history |> member "articles_held" |> to_int);
      let entries = Yojson.Safe.Util.(history |> member "entries" |> to_list) in
      let entries = List.map (fun json -> match Masc.World_constitution_wire.entry_of_json json with
        | Ok entry -> entry
        | Error error -> fail (Masc.World_constitution_wire.decode_error_to_string error)) entries in
      (match entries with
       | [Masc.World_constitution_types.Added old;
          Masc.World_constitution_types.Removed removed;
          Masc.World_constitution_types.Added another;
          Masc.World_constitution_types.Removed reasonless] ->
         check string "later reader sees the original norm" "Retired norm from the earlier turn." old.text;
         check string "removal joins its original norm" first
           (Masc.World_constitution_types.Article_id.to_string removed.id);
         check string "remover identity is retained" meta.name removed.by;
         check bool "removal time is retained" true (removed.at >= old.at);
         check (option string) "later reader sees why" (Some "Replaced by the board agreement.") removed.reason;
         check string "second original is retained" "Another withdrawn norm." another.text;
         check string "second removal is not coalesced" second
           (Masc.World_constitution_types.Article_id.to_string reasonless.id);
         check (option string) "absent reason is not invented" None reasonless.reason
       | _ -> fail "ordered write/remove history is missing");
      let unreadable = Yojson.Safe.Util.(history |> member "unreadable_ledger_lines" |> to_list) in
      check int "broken row remains observable" 1 (List.length unreadable);
      check int "diagnostic names the original line" 5
        Yojson.Safe.Util.(List.hd unreadable |> member "line" |> to_int);
      check string "history read never changes the ledger" before
        (In_channel.with_open_bin path In_channel.input_all);
      Unix.unlink path;
      Unix.mkdir path 0o700;
      let unavailable = execute_call_on_full_surface ~config ~meta:later
        ~publication_recovery ~ctx_work ~name:"keeper_constitution_read" ~input:(`Assoc []) () in
      (match unavailable.KTE.disposition with
       | Tool_result.Failed Tool_result.Runtime_failure -> ()
       | _ -> fail "unreadable ledger did not return a typed runtime failure"))
;;

let test_model_visible_local_tools_dispatch_to_runtime_handlers () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "keeper_tool_dispatch_runtime_model_tools"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let playground = KES.keeper_default_write_root ~config ~meta in
      let visible_file_path = "model-visible.txt" in
      let file_path = Filename.concat playground visible_file_path in
      let run name input =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name
          ~input
          ()
      in
      let write_result =
        run
          "Write"
          (`Assoc
             [ "file_path", `String visible_file_path
             ; "content", `String "alpha\nbeta\n"
             ])
      in
      ignore (check_success_result "Write" write_result);
      check string "Write changed disk" "alpha\nbeta\n" (read_file file_path);
      let read_result =
        run
          "Read"
          (`Assoc
             [ "file_path", `String visible_file_path; "limit", `Int 4096 ])
      in
      let read_json = check_success_result "Read" read_result in
      check string "Read returns file content" "alpha\nbeta\n"
        (json_string_field ~default:"" "content" read_json);
      let edit_result =
        run
          "Edit"
          (`Assoc
             [ "file_path", `String visible_file_path
             ; "old_string", `String "alpha"
             ; "new_string", `String "gamma"
             ])
      in
      ignore (check_success_result "Edit" edit_result);
      check string "Edit changed disk" "gamma\nbeta\n" (read_file file_path);
      let grep_result =
        run
          "Grep"
          (`Assoc
             [ "pattern", `String "gamma"; "path", `String visible_file_path ])
      in
      let grep_json = check_success_result "Grep" grep_result in
      check string "Grep translates to rg op" "rg"
        (json_string_field ~default:"" "op" grep_json);
      check bool "Grep returns real match" true
        (String_util.contains_substring grep_result.raw_output visible_file_path);
      check bool "Grep match includes content" true
        (String_util.contains_substring grep_result.raw_output "gamma");
      let execute_result =
        run
          "Execute"
          (`Assoc
             [ "argv", `List [ `String "pwd" ]
             ; "cwd", `String playground
             ; "timeout_sec", `Float 5.0
             ])
      in
      let execute_json = check_success_result "Execute" execute_result in
      check bool "Execute used typed Shell IR" true
        (json_bool_field ~default:false "typed" execute_json);
      let observed_cwd =
        json_string_field ~default:"" "output" execute_json |> String.trim
      in
      check string "Execute ran in requested cwd"
        (Masc.Keeper_sandbox.container_root meta.name)
        observed_cwd;
      let execute_at cwd =
        run "Execute"
          (`Assoc [ "argv", `List [ `String "pwd" ]; "cwd", `String cwd ])
      in
      let roundtrip = execute_at observed_cwd |> check_success_result "Execute cwd roundtrip" in
      check string "the returned cwd can be used verbatim on the next call"
        observed_cwd
        (json_string_field ~default:"" "output" roundtrip |> String.trim);
      mkdir_p (Filename.concat playground "nested");
      let nested = Filename.concat observed_cwd "nested" in
      let nested_result = execute_at nested |> check_success_result "Execute nested visible cwd" in
      check string "a directory below the returned cwd stays in the sandbox" nested
        (json_string_field ~default:"" "output" nested_result |> String.trim);
      let outside = Filename.concat config.base_path "outside-cwd" in
      mkdir_p outside;
      Unix.symlink outside (Filename.concat playground "escape-link");
      List.iter
        (fun cwd ->
          let rejected = execute_at cwd in
          check string "visible cwd projection does not widen the sandbox"
            "cwd_outside_sandbox"
            (json_string_field ~default:"" "code" (parse_json rejected.raw_output)))
        [ Filename.concat (Filename.dirname observed_cwd) "outside-fixture-owner"
        ; Filename.concat observed_cwd "escape-link"
        ])

let test_grep_resolves_relative_path_against_cwd () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "keeper_tool_dispatch_runtime_grep_cwd"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let playground = KES.keeper_default_write_root ~config ~meta in
      let sub_dir = "grep-cwd-sub" in
      let file_name = "grep-cwd-sample.txt" in
      mkdir_p (Filename.concat playground sub_dir);
      write_file (Filename.concat playground file_name) "root-token-alpha\n";
      write_file
        (Filename.concat (Filename.concat playground sub_dir) file_name)
        "sub-token-beta\n";
      let grep_result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name:"Grep"
          ~input:
            (`Assoc
               [ "pattern", `String "token"
               ; "path", `String file_name
               ; "cwd", `String sub_dir
               ])
          ()
      in
      ignore (check_success_result "Grep with cwd" grep_result);
      check bool "Grep finds the file under cwd" true
        (String_util.contains_substring grep_result.raw_output "sub-token-beta");
      check bool "Grep does not read the same name at the workspace root" false
        (String_util.contains_substring grep_result.raw_output "root-token-alpha"))

let test_keeper_task_claim_accepts_specific_task_id () =
  with_exec_fixture "keeper_tool_dispatch_specific_task_claim"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Workspace.init config ~agent_name:(Some meta.name));
      ignore
        (Masc_test_deps.add_task config ~title:"higher priority task" ~priority:1
           ~description:"should not be claimed by explicit task_id");
      ignore
        (Masc_test_deps.add_task config ~title:"requested task" ~priority:3
           ~description:"must be claimed by explicit task_id");
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_task_claim"
          ~input:(`Assoc [ "task_id", `String "task-002" ])
          ()
      in
      check string "specific claim outcome" "success" (outcome_label result.disposition);
      let json = Yojson.Safe.from_string result.raw_output in
      let claimed_task = Yojson.Safe.Util.member "claimed_task" json in
      check string "claimed requested task" "task-002"
        Yojson.Safe.Util.(member "task_id" claimed_task |> to_string);
      let tasks = Workspace.get_tasks_raw config in
      let task_status task_id =
        match
          List.find_opt
            (fun (task : Masc_domain.task) -> String.equal task.id task_id)
            tasks
        with
        | None -> fail (Printf.sprintf "missing %s" task_id)
        | Some task -> task.Masc_domain.task_status
      in
      (match task_status "task-001" with
       | Masc_domain.Todo -> ()
       | _ -> fail "higher priority task should remain todo");
      match task_status "task-002" with
      | Masc_domain.Claimed { assignee; _ }
      | Masc_domain.InProgress { assignee; _ } ->
        check string "assignee" meta.name assignee
      | _ -> fail "requested task should be claimed or auto-started")

let test_keeper_task_claim_explicit_unclaimable_rejects_without_auto_claim () =
  with_exec_fixture "keeper_tool_dispatch_unclaimable_task_claim"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Workspace.init config ~agent_name:(Some meta.name));
      ignore
        (Masc_test_deps.add_task config ~title:"higher priority unclaimed task" ~priority:1
           ~description:"must stay todo when an explicit claim is rejected");
      ignore
        (Masc_test_deps.add_task config ~title:"already claimed task" ~priority:3
           ~description:"owned by another keeper");
      ignore
        (Masc_test_deps.add_task config ~title:"pending verification task" ~priority:3
           ~description:"awaiting verdict");
      (match Workspace.claim_task_r config ~agent_name:"other-keeper" ~task_id:"task-002" () with
       | Ok _ -> ()
       | Error err -> fail (Masc_domain.masc_error_to_string err));
      let backlog = Workspace_backlog.read_backlog_r config |> Result.get_ok in
      let updated_tasks =
        List.map
          (fun (task : Masc_domain.task) ->
             if String.equal task.id "task-003"
             then
               { task with
                 task_status =
                   Masc_domain.AwaitingVerification
                     { assignee = "other-keeper"
                     ; started_at = "2026-11-22T00:00:00Z"
                     ; submitted_at = "2026-11-22T00:01:00Z"
                     ; verification_id = "vrf-test-003"
                     }
               }
             else task)
          backlog.tasks
      in
      Workspace_backlog.write_backlog config { backlog with tasks = updated_tasks };
      let task_status task_id =
        match
          List.find_opt
            (fun (task : Masc_domain.task) -> String.equal task.id task_id)
            (Workspace.get_tasks_raw config)
        with
        | None -> fail (Printf.sprintf "missing %s" task_id)
        | Some task -> task.Masc_domain.task_status
      in
      let check_todo label =
        match task_status "task-001" with
        | Masc_domain.Todo -> ()
        | _ -> fail (Printf.sprintf "%s: P1 task-001 was silently auto-claimed" label)
      in
      let run_claim input =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_task_claim"
          ~input
          ()
      in
      List.iter
        (fun (label, input, expected_class) ->
           let result = run_claim input in
           (match result.disposition with
            | Tool_result.Failed actual when actual = expected_class -> ()
            | Tool_result.Failed other ->
              failf
                "%s: expected %s, got %s (%s)"
                label
                (Tool_result.tool_failure_class_to_string expected_class)
                (Tool_result.tool_failure_class_to_string other)
                result.raw_output
            | Tool_result.Completed () | Tool_result.Deferred () ->
              failf "%s: expected typed rejection, got %s" label result.raw_output);
           check_todo label)
        [ "already claimed task_id", `Assoc [ "task_id", `String "task-002" ], Tool_result.Workflow_rejection
        ; "unknown task_id", `Assoc [ "task_id", `String "task-999" ], Tool_result.Workflow_rejection
        ; "awaiting_verification task_id", `Assoc [ "task_id", `String "task-003" ], Tool_result.Workflow_rejection
        ; "whitespace-only task_id", `Assoc [ "task_id", `String "   " ], Tool_result.Workflow_rejection
        ; "unsupported alias field", `Assoc [ "task", `String "task-002" ], Tool_result.Policy_rejection
        ])

let test_keeper_task_claim_omitted_task_id_auto_claims_highest_priority () =
  with_exec_fixture "keeper_tool_dispatch_auto_task_claim"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      ignore (Workspace.init config ~agent_name:(Some meta.name));
      ignore
        (Masc_test_deps.add_task config ~title:"higher priority task" ~priority:1
           ~description:"must be auto-claimed when task_id is omitted");
      ignore
        (Masc_test_deps.add_task config ~title:"lower priority task" ~priority:3
           ~description:"must remain todo");
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_task_claim"
          ~input:(`Assoc [])
          ()
      in
      check string "auto-claim outcome" "success" (outcome_label result.disposition);
      let json = Yojson.Safe.from_string result.raw_output in
      let claimed_task = Yojson.Safe.Util.member "claimed_task" json in
      check string "auto-claimed highest priority task" "task-001"
        Yojson.Safe.Util.(member "task_id" claimed_task |> to_string);
      let tasks = Workspace.get_tasks_raw config in
      let task_status task_id =
        match
          List.find_opt
            (fun (task : Masc_domain.task) -> String.equal task.id task_id)
            tasks
        with
        | None -> fail (Printf.sprintf "missing %s" task_id)
        | Some task -> task.Masc_domain.task_status
      in
      (match task_status "task-001" with
       | Masc_domain.Claimed { assignee; _ }
       | Masc_domain.InProgress { assignee; _ } ->
         check string "assignee" meta.name assignee
       | _ -> fail "highest priority task should be auto-claimed");
      match task_status "task-002" with
      | Masc_domain.Todo -> ()
      | _ -> fail "lower priority task should remain todo")

(* A name no descriptor offers the model is outside every surface. The answer
   says so in one typed error and guesses nothing. *)
let test_unknown_tool_returns_exact_error () =
  with_exec_fixture "keeper_tool_dispatch_runtime_unknown_tool"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"Glob"
          ~input:(`Assoc [ "pattern", `String "*.ml" ])
          ()
      in
      check string "runtime outcome" "failure" (outcome_label result.disposition);
      check bool "an unknown name is a policy rejection" true
        (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
      let json = Yojson.Safe.from_string result.raw_output in
      check string "exact unknown tool error" "tool_outside_frozen_capability_surface"
        Yojson.Safe.Util.(member "error" json |> to_string);
      check string "an unknown name has no inventory row" "outside_tool_surface"
        Yojson.Safe.Util.(member "availability" json |> to_string);
      check string "requested tool preserved" "Glob"
        Yojson.Safe.Util.(member "tool" json |> to_string);
      check bool "no guessed suggestions" true
        Yojson.Safe.Util.(member "did_you_mean" json = `Null);
      check bool "no tutor" true
        Yojson.Safe.Util.(member "tool_tutor" json = `Null))

let test_model_visible_web_search_dispatches_to_misc_runtime () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_web_search"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [
            ("brave", `Error "offline");
            ( "searxng",
              `Hits
                [
                  ( "OCaml Eio runtime",
                    "https://example.com/eio",
                    "Fiber <b>runtime</b> evidence" );
                ] );
          ]
        (fun () ->
          let result =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~name:"WebSearch"
              ~input:
                (`Assoc
                  [
                    ("query", `String "ocaml eio runtime test");
                    ("limit", `Int 3);
                  ])
              ()
          in
          check string "web search outcome" "success"
            (outcome_label result.disposition);
          let json = parse_json result.raw_output in
          let result_json = Yojson.Safe.Util.member "result" json in
          check string "status" "ok"
            Yojson.Safe.Util.(member "status" json |> to_string);
          check string "query preserved" "ocaml eio runtime test"
            Yojson.Safe.Util.(member "query" result_json |> to_string);
          check string "fallback provider selected" "searxng"
            Yojson.Safe.Util.(member "engine" result_json |> to_string);
          check string "simulated provider url" "test://searxng"
            Yojson.Safe.Util.(member "search_url" result_json |> to_string);
          check int "result count" 1
            Yojson.Safe.Util.(member "result_count" result_json |> to_int);
          match Yojson.Safe.Util.(member "results" result_json |> to_list) with
          | [ hit ] ->
            check string "hit title" "OCaml Eio runtime"
              Yojson.Safe.Util.(member "title" hit |> to_string);
            check string "snippet cleaned" "Fiber runtime evidence"
              Yojson.Safe.Util.(member "snippet" hit |> to_string)
          | _ -> fail "expected one web search hit"))

let test_model_visible_web_fetch_dispatches_to_misc_runtime () =
  with_exec_fixture ~always_allow:true "keeper_tool_dispatch_web_fetch"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let requested_url = "https://example.com/model-web-fetch" in
      let html =
        {|
<!doctype html>
<html>
  <head>
    <title>Alias Title &amp; More</title>
    <meta name="description" content="Alias description &amp; detail">
  </head>
  <body>
    <h1>Alias Fetch</h1>
    <p>Body <b>content</b> &amp; proof.</p>
  </body>
</html>|}
      in
      Masc.Tool_misc.with_web_fetch_http_get_for_test
        (fun ~timeout_sec ~headers ~max_response_bytes url ->
          check int "timeout forwarded" 7 timeout_sec;
          check int "max response bytes forwarded" 2_000_000 max_response_bytes;
          check string "url forwarded" requested_url url;
          check bool "user agent header present" true
            (List.exists
               (fun (key, value) ->
                 String.equal key "User-Agent"
                 && String_util.contains_substring value "MASC-FetchWeb")
               headers);
          Ok (Some 200, html))
        (fun () ->
          let result =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~name:"WebFetch"
              ~input:
                (`Assoc
                  [
                    ("url", `String requested_url);
                    ("timeout", `Int 7);
                    ("extractMode", `String "markdown");
                    ("maxChars", `Int 200);
                  ])
              ()
          in
          check string "web fetch alias outcome" "success"
            (outcome_label result.disposition);
          let json = parse_json result.raw_output in
          check string "status" "ok"
            Yojson.Safe.Util.(member "status" json |> to_string);
          check string "url" requested_url
            Yojson.Safe.Util.(member "url" json |> to_string);
          check int "http status" 200
            Yojson.Safe.Util.(member "http_status" json |> to_int);
          check string "extract mode" "markdown"
            Yojson.Safe.Util.(member "extract_mode" json |> to_string);
          check bool "not truncated" false
            Yojson.Safe.Util.(member "truncated" json |> to_bool);
          check string "title" "Alias Title & More"
            Yojson.Safe.Util.(member "title" json |> to_string);
          check string "description" "Alias description & detail"
            Yojson.Safe.Util.(member "description" json |> to_string);
          check bool "heading rendered as markdown" true
            (String_util.contains_substring
               Yojson.Safe.Util.(member "text" json |> to_string)
               "# Alias Fetch");
          check bool "body text cleaned" true
            (String_util.contains_substring
               Yojson.Safe.Util.(member "text" json |> to_string)
               "Body content & proof.")))

(* The agent-core lane builds its bundle from the descriptor registry, and the
   ask tools had none: a Keeper running in-process could not see masc_ask, and
   a call under that name died as unknown_tool. The descriptor projects the
   name; this proves the rest of the lane -- dispatch, the store's registered-
   Keeper guard, and the durable row -- carries it. *)
let test_model_visible_masc_ask_records_the_question () =
  with_exec_fixture "keeper_tool_dispatch_masc_ask"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"masc_ask"
          ~input:
            (`Assoc
              [ ( "questions"
                , `List
                    [ `Assoc
                        [ "header", `String "deploy"
                        ; "prompt", `String "Roll forward or roll back?"
                        ; "mode", `String "single"
                        ; ( "choices"
                          , `List
                              [ `Assoc [ "label", `String "roll forward" ]
                              ; `Assoc [ "label", `String "roll back" ]
                              ] )
                        ]
                    ; `Assoc
                        [ "header", `String "announce"
                        ; "prompt", `String "Who should hear about it first?"
                        ; "mode", `String "single"
                        ; "free_text", `Bool true
                        ]
                    ] )
              ; "context", `String "the release window closes tonight"
              ])
          ()
      in
      check string "masc_ask outcome" "success" (outcome_label result.disposition);
      let json = parse_json result.raw_output in
      check string "recorded under the asking keeper" meta.name
        Yojson.Safe.Util.(member "keeper_name" json |> to_string);
      check int "the reply says one ask is open" 1
        Yojson.Safe.Util.(member "open_count" json |> to_int);
      match
        Masc.Keeper_ask_store.rows ~base_path:config.base_path ~keeper_name:meta.name
      with
      | [ _, (ask, resolution) ] ->
        check string "the store row names the keeper" meta.name
          ask.Masc.Keeper_ask.keeper_name;
        check bool "the row is still open" true
          (resolution = Masc.Keeper_ask.Open);
        (* The call named no ids. The handler numbers questions and choices
           by position, so an answer still has an id to name. *)
        check (list string) "questions are numbered by position" [ "q1"; "q2" ]
          (List.map
             (fun (q : Masc.Keeper_ask.question) -> q.Masc.Keeper_ask.question_id)
             ask.Masc.Keeper_ask.questions);
        check (list (list string)) "choices are numbered by position within their question"
          [ [ "c1"; "c2" ]; [] ]
          (List.map
             (fun (q : Masc.Keeper_ask.question) ->
               List.map
                 (fun (c : Masc.Keeper_ask.choice) -> c.Masc.Keeper_ask.choice_id)
                 q.Masc.Keeper_ask.choices)
             ask.Masc.Keeper_ask.questions)
      | _ -> fail "expected exactly one recorded ask")

let test_public_masc_web_fetch_rejects_localhost_after_gate () =
  with_exec_fixture
    ~always_allow:true
    "keeper_tool_dispatch_web_fetch_reaches_localhost"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let fetch_calls = ref 0 in
      Masc.Tool_misc.with_web_fetch_http_get_for_test
        (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ url ->
          incr fetch_calls;
          check string "local url forwarded" "http://127.0.0.1:8935/health" url;
          Ok (Some 200, "healthy"))
        (fun () ->
          let result =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~name:"WebFetch"
              ~input:(`Assoc [ ("url", `String "http://127.0.0.1:8935/health") ])
              ()
          in
          check string "web fetch local outcome" "failure"
            (outcome_label result.disposition);
          check bool
            "localhost rejection is a workflow error"
            true
            (result.disposition = Tool_result.Failed Tool_result.Workflow_rejection);
          check bool
            "localhost rejection names the loopback boundary"
            true
            (String_util.contains_substring result.raw_output "loopback address");
          check int "localhost never reaches HTTP" 0 !fetch_calls))

let test_manual_gate_defers_web_tools_before_network () =
  with_exec_fixture "keeper_tool_dispatch_manual_web_gate"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let fetch_calls = ref 0 in
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [ ( "searxng"
            , `Hits [ "unexpected", "https://example.com", "unexpected" ] )
          ]
        (fun () ->
          Masc.Tool_misc.with_web_fetch_http_get_for_test
            (fun ~timeout_sec:_ ~headers:_ ~max_response_bytes:_ _url ->
              incr fetch_calls;
              Ok (Some 200, "unexpected"))
            (fun () ->
              let search =
                execute_call_on_full_surface
                  ~config
                  ~meta
                  ~publication_recovery
                  ~ctx_work
                  ~name:"WebSearch"
                  ~input:(`Assoc [ "query", `String "manual gate" ])
                  ()
              in
              let fetch =
                execute_call_on_full_surface
                  ~config
                  ~meta
                  ~publication_recovery
                  ~ctx_work
                  ~name:"WebFetch"
                  ~input:(`Assoc [ "url", `String "http://127.0.0.1:8935/health" ])
                  ()
              in
              List.iter
                (fun result ->
                   check string "Manual Gate outcome" "deferred"
                     (outcome_label result.KTE.disposition);
                   match result.KTE.disposition with
                   | Tool_result.Deferred () -> ()
                   | Tool_result.Completed () | Tool_result.Failed _ ->
                     fail "Manual Gate lost its canonical deferred disposition")
                [ search; fetch ];
              check int "Manual Gate executes no WebFetch callback" 0 !fetch_calls)))

let test_approved_web_search_grant_executes_exact_request () =
  with_exec_fixture "keeper_tool_dispatch_approved_web_search"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let input = `Assoc [ "query", `String "hourly scheduled search" ] in
      let first =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"WebSearch"
          ~input
          ()
      in
      (match first.disposition with
       | Tool_result.Deferred () -> ()
       | Tool_result.Completed () | Tool_result.Failed _ ->
         fail "approval-gated WebSearch did not defer before execution");
      let approval_id =
        match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [ entry ] -> entry.id
        | Ok entries ->
          failf "expected one pending WebSearch approval, got %d" (List.length entries)
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      in
      (match
         Masc.Keeper_approval_queue.resolve_with_policy
           ~base_path:config.base_path
           ~id:approval_id
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
           ~source:Keeper_approval_queue_rules_types.Auto_judge
           ()
       with
       | Ok _ -> ()
       | Error error ->
         fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
      let resolution : Keeper_event_queue.hitl_resolution =
        { approval_id
        ; decision = Keeper_event_queue.Hitl_approved
        ; channel =
            Keeper_continuation_channel.unrouted
              "approved WebSearch test"
        }
      in
      let grant =
        match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
        | Some grant -> grant
        | None -> fail "approved WebSearch resolution did not create a grant"
      in
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [ ( "searxng"
            , `Hits
                [ ( "Scheduled result"
                  , "https://example.com/scheduled"
                  , "approved exact WebSearch"
                  )
                ] )
          ]
        (fun () ->
          let second =
            execute_call_on_full_surface
              ~config
              ~meta
              ~publication_recovery
              ~ctx_work
              ~gate_grant:grant
              ~name:"WebSearch"
              ~input
              ()
          in
          check string "approved WebSearch executes" "success"
            (outcome_label second.disposition));
      match
        Masc.Keeper_approval_queue.approved_resolution_request
          ~base_path:config.base_path
          ~id:approval_id
      with
      | Ok None -> ()
      | Ok (Some _) ->
        fail "approved WebSearch did not consume its one-shot grant"
      | Error error ->
        fail (Masc.Keeper_approval_queue_result.grant_error_to_string error))

let test_approved_web_search_replays_without_model_resubmission () =
  with_exec_fixture "keeper_tool_dispatch_replayed_web_search"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let input =
        `Assoc
          [ "query", `String "approved replay search"
          ; "limit", `Int 1
          ]
      in
      let deferred =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"WebSearch"
          ~input
          ()
      in
      (match deferred.disposition with
       | Tool_result.Deferred () -> ()
       | Tool_result.Completed () | Tool_result.Failed _ ->
         fail "approval-gated WebSearch did not defer before replay");
      let approval_id =
        match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [ entry ] -> entry.id
        | Ok entries ->
          failf
            "expected one pending replay approval, got %d"
            (List.length entries)
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
      in
      (match
         Masc.Keeper_approval_queue.resolve_with_policy
           ~base_path:config.base_path
           ~id:approval_id
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
           ~source:Keeper_approval_queue_rules_types.Auto_judge
           ()
       with
       | Ok _ -> ()
       | Error error ->
         fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
      let resolution : Keeper_event_queue.hitl_resolution =
        { approval_id
        ; decision = Keeper_event_queue.Hitl_approved
        ; channel =
            Keeper_continuation_channel.unrouted
              "replayed WebSearch test"
        }
      in
      let grant =
        match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
        | Some grant -> grant
        | None -> fail "approved replay resolution did not create a grant"
      in
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:
          [ ( "searxng"
            , `Hits
                [ ( "Replayed result"
                  , "https://example.com/replayed"
                  , "approved WebSearch replay"
                  )
                ] )
        ]
        (fun () ->
          let bundle =
            Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
              ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
              ~config
              ~meta
              ~publication_recovery
              ~ctx_snapshot:ctx_work
              ~hitl_resolutions:(Masc.Keeper_hitl_resolution_batch.singleton resolution)
              ()
          in
          Fun.protect
            ~finally:bundle.cleanup
            (fun () ->
               match List.filter_map Masc.Keeper_gate_replay.input_replay_execution
                 bundle.gate_replay_inputs with
               | [ { outcome =
                       Masc.Keeper_gate_replay.Applied
                         { operation = "network_read"
                         ; output_ref
                         ; journal =
                             Masc.Keeper_gate_replay.Replay_journal_recorded
                         }
                   ; _
                   } ] ->
                 let output =
                   fetch_artifact_exn
                     ~base_path:config.base_path
                     output_ref
                 in
                 check bool
                   "stored WebSearch effect executed"
                   true
                   (String_util.contains_substring output "Replayed result")
               | [ { outcome = Masc.Keeper_gate_replay.Applied _; _ } ] ->
                 fail
                   "replayed WebSearch did not durably journal its exact result"
               | [ { outcome; _ } ] ->
                 failf
                   "stored WebSearch effect was not replayed: %s"
                   (Masc.Keeper_gate_replay.outcome_to_string outcome)
               | [] | _ :: _ :: _ ->
                 fail
                   "production tool bundle dropped the approved replay outcome"));
      (match
         Masc.Keeper_approval_queue.approved_resolution_request
           ~base_path:config.base_path
           ~id:approval_id
       with
       | Ok None -> ()
       | Ok (Some _) ->
         fail "replayed WebSearch did not consume its one-shot grant"
       | Error error ->
         fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
      (match
         Masc.Keeper_approval_queue.approved_resolution_delivery
           ~base_path:config.base_path
           ~id:approval_id
       with
       | Ok
           { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_applied
                   { artifact_ref = output_ref; _ })); _ } ->
         let replay_store = Tool_blob_store.create ~base_path:config.base_path in
         (match
            Tool_blob_store.fetch replay_store ~sha256:output_ref.sha256
          with
          | Ok (Some output) ->
            check bool
              "replayed WebSearch output survives behind the durable reference"
              true
              (String_util.contains_substring output "Replayed result")
          | Ok None -> fail "durable replay output artifact is missing"
          | Error error ->
            fail (Tool_blob_store.fetch_error_to_string error));
         let model_message =
           Masc.Keeper_gate_replay.user_message_with_hitl_resolution
             ~base_path:config.base_path
             ~user_message:"continue"
             (Some resolution)
         in
         let projected_message =
           project_replay_message_exn
             ~base_path:config.base_path
             model_message
         in
         let projected_evidence =
           projected_message
           |> String.split_on_char '\n'
           |> List.rev
           |> List.find (fun line ->
                let line = String.trim line in
                not (String.equal line "") && not (Tool_output.is_marker line))
           |> Yojson.Safe.from_string
         in
         check bool
           "durable replay output stays outside the provider-only projection"
           false
           (String_util.contains_substring projected_message "Replayed result");
         (match
            projected_evidence
            |> Yojson.Safe.Util.member "untrusted_tool_output_ref"
            |> Tool_output.normalized_artifact_ref_of_json
          with
          | Tool_output.Decoded_normalized_artifact_ref decoded ->
            check string
              "provider-only projection keeps the durable replay identity"
              output_ref.sha256
              decoded.sha256
          | Tool_output.Not_normalized_artifact_ref ->
            fail "provider replay evidence lost its artifact reference"
          | Tool_output.Invalid_normalized_artifact_ref { detail } ->
            fail detail);
         check bool
           "model is forbidden to request the consumed operation again"
           true
           (String_util.contains_substring
              model_message.text
              "Do not request the approved operation again")
       | Ok _ -> fail "durable WebSearch replay result was missing"
       | Error error ->
         fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
      match
        Masc.Keeper_gate_replay.replay_approved_effect
          ~config
          ~meta
          ~publication_recovery
          ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~release_post:no_answer_cable
          ~grant
          ~approval_id
          ()
      with
      | Masc.Keeper_gate_replay.Applied
          { journal =
              Masc.Keeper_gate_replay.Replay_journal_already_recorded
          ; _
          } ->
        ()
      | outcome ->
        failf
          "consumed WebSearch did not reuse its durable outcome: %s"
          (Masc.Keeper_gate_replay.outcome_to_string outcome))

let test_durable_connector_replay_settles_terminal_turn () =
  with_exec_fixture "keeper_durable_connector_replay_terminal"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let input =
         `Assoc
           [ "connector", `String "discord"
           ; "channel_id", `String "D-approved"
           ; "content", `String "approved reply already delivered"
           ; "mention_user_ids", `List []
           ]
       in
       let approval_id =
         match
           Masc.Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
             ~keeper_name:meta.name
             ~tool_name:"connector_post"
             ~call_summary:None
             ~input
             ~base_path:config.base_path
             ()
         with
         | Ok submission -> submission.approval_id
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
       in
       (match
          Masc.Keeper_approval_queue.resolve_with_policy
            ~base_path:config.base_path
            ~id:approval_id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~source:Keeper_approval_queue_rules_types.Auto_judge
            ()
        with
        | Ok _ -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
       (match
          Masc.Keeper_approval_queue.consume_approved_resolution
            ~base_path:config.base_path
            ~id:approval_id
            ~keeper_name:meta.name
            ~tool_name:"connector_post"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _)
        | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed ->
          ()
        | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching ->
          fail "exact connector approval did not match"
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let output_ref =
         Tool_blob_store.put_durable
           (Tool_blob_store.create ~base_path:config.base_path)
           ~bytes:(Masc.Keeper_surface_post.ok_json ~surface:"discord" ())
           ~mime:"application/json"
       in
       (match
          Masc.Keeper_approval_queue.record_consumed_resolution_replay
            ~base_path:config.base_path
            ~id:approval_id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
                { artifact_ref = output_ref; retained_artifacts = [] })
        with
        | Ok Masc.Keeper_approval_queue_result.Replay_recorded
        | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
          ()
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let resolution : Keeper_event_queue.hitl_resolution =
         { approval_id
         ; decision = Keeper_event_queue.Hitl_approved
         ; channel =
             Keeper_continuation_channel.unrouted
               "durable connector replay terminal test"
         }
       in
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ~hitl_resolutions:(Masc.Keeper_hitl_resolution_batch.singleton resolution)
           ()
       in
       Fun.protect ~finally:bundle.cleanup @@ fun () ->
       match bundle.terminal_effect_state () with
       | Masc.Keeper_tools_agent_core.Terminal_effect_completed
           (Masc.Keeper_tool_execution.Surface_post_completed
              (Masc.Keeper_surface_post.To_discord { channel_id })) ->
         check string
           "durable replay settles the exact approved target"
           "D-approved"
           channel_id
       | ( Masc.Keeper_tools_agent_core.Terminal_effect_open
         | Masc.Keeper_tools_agent_core.Deferred_tool_result
         | Masc.Keeper_tools_agent_core.External_effect_deferred
         | Masc.Keeper_tools_agent_core.Terminal_effect_completed _
         | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ) ->
         fail "durable connector replay remained eligible for visible delivery")

let approved_web_search_resolution
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~tool_call_id
  =
  let input =
    `Assoc
      [ "query", `String ("repair exact search " ^ tool_call_id)
      ; "limit", `Int 1
      ]
  in
  let deferred =
    execute_call_on_full_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~gate_context:(fun () ->
        { Masc.Keeper_gate.turn_id = Some 18
        ; origin = Keeper_approval_origin.unavailable
        ; snapshot = `Assoc []
        })
      ~name:"WebSearch"
      ~input
      ()
  in
  (match deferred.disposition with
   | Tool_result.Deferred () -> ()
   | Tool_result.Completed () | Tool_result.Failed _ ->
     fail "repair fixture WebSearch did not defer");
  let approval_id =
    match
      Masc.Keeper_approval_queue.list_pending_entries_for_workspace
        ~base_path:config.Workspace.base_path
    with
    | Ok [ entry ] -> entry.id
    | Ok entries ->
      failf "expected one repair approval, got %d" (List.length entries)
    | Error error ->
      fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Masc.Keeper_approval_queue.resolve_with_policy
       ~base_path:config.base_path
       ~id:approval_id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Auto_judge
       ()
   with
   | Ok _ -> ()
   | Error error ->
     fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
  let resolution : Keeper_event_queue.hitl_resolution =
    { approval_id
    ; decision = Keeper_event_queue.Hitl_approved
    ; channel =
        Keeper_continuation_channel.unrouted "Gate replay repair test"
    }
  in
  input, approval_id, resolution
;;

let approve_stored_replay_resolution ~config ~meta ~tool_name ~input =
  let approval_id = match Masc.Keeper_approval_queue.submit_pending
    ~base_path:config.Masc.Workspace.base_path ~keeper_name:meta.Masc.Keeper_meta_contract.name
    ~tool_name ~input ~call_summary:None ~origin:Keeper_approval_origin.unavailable () with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error) in
  (match Masc.Keeper_approval_queue.resolve_with_policy ~base_path:config.base_path
    ~id:approval_id ~decision:Keeper_approval_queue_rules_types.Decision.Approve
    ~source:Keeper_approval_queue_rules_types.Human_operator () with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
  { Keeper_event_queue.approval_id; decision = Keeper_event_queue.Hitl_approved
  ; channel = Keeper_continuation_channel.unrouted "stored cohort fixture" }
;;

let test_fresh_approval_cohort_replays_each_exact_grant () =
  with_exec_fixture "keeper_gate_replay_fresh_cohort"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let module Batch = Masc.Keeper_hitl_resolution_batch in
      let module Replay = Masc.Keeper_gate_replay in
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let approve tool_call_id =
        let _, _, resolution = approved_web_search_resolution
          ~config ~meta ~publication_recovery ~ctx_work ~tool_call_id in resolution in
      let first = approve "cohort-first" in
      let second = approve "cohort-second" in
      let make sources = Batch.of_resolutions ~base_path:config.base_path
        ~keeper_name:meta.name sources in
      let batch = match make [ first; second ] with
        | Ok batch -> batch | Error error -> fail (Batch.join_error_to_string error) in
      check bool "unrouted cohort does not invent a shared reply route" false
        (Keeper_continuation_channel.same_route first.channel second.channel);
      check bool "multiple approvals have no representative singleton grant" true
        (Option.is_none (Batch.singleton_resolution batch));
      let other_meta = { meta with name = meta.name ^ "-other"; always_allow = Some true } in
      let wrong_owner = Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:[ "searxng", `Error "scope refusal must precede every effect" ] (fun () ->
          Replay.replay_resolution_inputs ~config ~meta:other_meta ~publication_recovery
            ~turn_sandbox_factory:None ~release_post:no_answer_cable batch) in
      (match List.map Replay.input_replay_execution wrong_owner with
       | [ Some { outcome = Replay.Repair_required { stage = Replay.Invalid_resolution_state; _ }; _ } ] -> ()
       | _ -> fail "another Keeper's AlwaysAllow policy must not spend this cohort");
      List.iter (fun (r : Keeper_event_queue.hitl_resolution) ->
        match Masc.Keeper_approval_queue.approved_resolution_request
          ~base_path:config.base_path ~id:r.approval_id with
        | Ok (Some _) -> ()
        | Ok None | Error _ ->
          fail "scope refusal must leave every original grant unconsumed") [ first; second ];
      (match make [ first; first ] with
       | Error (Batch.Duplicate_resolution id) -> check string "duplicate owner" first.approval_id id
       | Ok _ | Error _ -> fail "duplicate approval was admitted twice");
      let route name = match Keeper_continuation_channel.dashboard ~thread_id:name with
        | Ok channel -> channel | Error detail -> fail detail in
      (match make [ { first with channel = route "one" }; { second with channel = route "two" } ] with
       | Error Batch.Different_reply_partitions -> ()
       | Ok _ | Error _ -> fail "different reply destinations entered one cohort");
      (match make [ first; { second with decision = Keeper_event_queue.Hitl_rejected "denied" } ] with
       | Error (Batch.Single_only { reason = Batch.Rejected_resolution; _ }) -> ()
       | Ok _ | Error _ -> fail "rejection entered the evidence-only cohort");
      let terminal = approve_stored_replay_resolution ~config ~meta
        ~tool_name:"connector_post" ~input:(`Assoc []) in
      (match make [ first; terminal ] with
       | Error (Batch.Single_only { reason = Batch.Terminal_operation "connector_post"; _ }) -> ()
       | Ok _ | Error _ -> fail "terminal connector replay entered a shared continuation");
      Masc.Tool_misc.with_web_search_simulation_for_test
        ~outcomes:[ "searxng", `Hits [ "cohort result", "https://example.com/cohort", "exact replay" ] ]
        (fun () ->
          let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
            ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
            ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work ~hitl_resolutions:batch () in
          Fun.protect ~finally:bundle.cleanup (fun () ->
            let model inputs = Replay.compose_model_message ~base_path:config.base_path
              ~user_message:"Continue both approved effects." ~inputs in
            let initial = model bundle.gate_replay_inputs in
            check (list string) "each actual replay keeps its source order"
              [ first.approval_id; second.approval_id ]
              (List.map (fun (r : Keeper_event_queue.hitl_resolution) -> r.approval_id) initial.resolutions);
            List.iter (fun input ->
              match Replay.input_replay_execution input with
              | Some { outcome = Replay.Applied { journal = Replay.Replay_journal_recorded; _ }
                     ; terminal_effect_receipt = None } -> ()
              | None | Some _ -> fail "each cohort member must finish its own nonterminal replay")
              bundle.gate_replay_inputs;
            let canonical model = List.map (fun evidence ->
              match Replay.approval_input evidence with
              | Ok input -> input
              | Error error -> fail (Masc.Keeper_approval_input_admission.error_to_string error))
              model.Replay.replay_evidence in
            check int "both independent canonical inputs survive" 2 (List.length (canonical initial));
            let recovered = Masc.Tool_misc.with_web_search_simulation_for_test
              ~outcomes:[ "searxng", `Error "a consumed effect must not run again" ] (fun () ->
                Replay.replay_resolution_inputs ~config ~meta ~publication_recovery
                  ~turn_sandbox_factory:bundle.turn_sandbox_factory
                  ~release_post:no_answer_cable batch |> model) in
            check bool "same-turn recovery retains both durable results without new effects" true
              (canonical initial = canonical recovered);
            match make [ first; second ] with
            | Error (Batch.Single_only { reason = Batch.Recovery_resolution; _ }) -> ()
            | Ok _ | Error _ -> fail "new intake must recover consumed history individually")))
;;

(* The Keeper makes a reviewed call itself. Approvals of such calls reach one
   turn unspent, each told with its own call, and share it with no call that the
   host makes. *)
let test_reviewed_calls_share_a_turn () =
  with_exec_fixture "keeper_gate_replay_reviewed_cohort"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let module Batch = Masc.Keeper_hitl_resolution_batch in
      let module Queue = Masc.Keeper_approval_queue in
      let module Replay = Masc.Keeper_gate_replay in
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let reviewed thread : Keeper_event_queue.hitl_resolution =
        let approval_id = match Queue.submit_pending ~base_path:config.base_path
          ~keeper_name:meta.name ~tool_name:(Masc.Keeper_gate.scoped_review_operation Judge_first)
          ~input:(`Assoc [ "tool", `String "label"; "arguments", `String thread ])
          ~call_summary:None ~origin:Keeper_approval_origin.unavailable () with
          | Ok submission -> submission.approval_id
          | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error) in
        (match Queue.resolve_with_policy ~base_path:config.base_path ~id:approval_id
          ~decision:Keeper_approval_queue_rules_types.Decision.Approve
          ~source:Keeper_approval_queue_rules_types.Auto_judge ~created_by:"auto_judge:run" () with
         | Ok _ -> ()
         | Error error -> fail (Queue.resolve_error_to_string error));
        { approval_id; decision = Keeper_event_queue.Hitl_approved
        ; channel = Keeper_continuation_channel.unrouted "reviewed cohort fixture" } in
      let first = reviewed "thread-one" in
      let second = reviewed "thread-two" in
      let make = Batch.of_resolutions ~base_path:config.base_path ~keeper_name:meta.name in
      let _, _, hosted = approved_web_search_resolution
        ~config ~meta ~publication_recovery ~ctx_work ~tool_call_id:"reviewed-cohort-host" in
      (match make [ first; hosted ] with
       | Error Batch.Different_kinds -> ()
       | Ok _ | Error _ -> fail "a call of the host entered a turn of reviewed calls");
      let batch = match make [ first; second ] with
        | Ok batch -> batch | Error error -> fail (Batch.join_error_to_string error) in
      let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work ~hitl_resolutions:batch () in
      Fun.protect ~finally:bundle.cleanup (fun () ->
        (match List.map Replay.input_replay_execution bundle.gate_replay_inputs with
         | [ Some { outcome = Replay.Not_applicable; _ }
           ; Some { outcome = Replay.Not_applicable; _ } ] -> ()
         | _ -> fail "the host must leave each reviewed call to the Keeper");
        let told = Replay.compose_model_message ~base_path:config.base_path
          ~user_message:"" ~inputs:bundle.gate_replay_inputs in
        List.iter (fun thread ->
          check bool ("the turn is told of " ^ thread) true
            (String_util.contains_substring told.text thread)) [ "thread-one"; "thread-two" ];
        List.iter (fun (r : Keeper_event_queue.hitl_resolution) ->
          match Queue.approved_resolution_request ~base_path:config.base_path ~id:r.approval_id with
          | Ok (Some _) -> ()
          | Ok None | Error _ -> fail "telling the turn must not spend an approval")
          [ first; second ]))
;;

(* A stored call that cannot be read is told as failed, and the batch goes on.
   A result that the store does not take holds the batch at its approval: the
   next visit writes that result, and only then starts what comes after it. *)
let test_cohort_repair_retains_completed_prefix_and_unstarted_suffix () =
  with_exec_fixture "keeper_gate_replay_cohort_repair"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let module Batch = Masc.Keeper_hitl_resolution_batch in
      let module Replay = Masc.Keeper_gate_replay in
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let approve tool_call_id =
        let _, _, resolution = approved_web_search_resolution
          ~config ~meta ~publication_recovery ~ctx_work ~tool_call_id in resolution in
      let first = approve "repair-prefix" in
      let unread = approve_stored_replay_resolution ~config ~meta ~tool_name:"network_read"
        ~input:(`Assoc [ "capability", `String "unknown-capability"; "input", `Assoc [] ]) in
      let held = approve "held-result" in
      let last = approve "unstarted-suffix" in
      let sources = [ first; unread; held; last ] in
      let batch = match Batch.of_resolutions ~base_path:config.base_path
        ~keeper_name:meta.name sources with
        | Ok batch -> batch | Error error -> fail (Batch.join_error_to_string error) in
      let visit name =
        Masc.Tool_misc.with_web_search_simulation_for_test
          ~outcomes:[ "searxng", `Hits [ name, "https://example.com/" ^ name, "applied once" ] ]
          (fun () -> Replay.replay_resolution_inputs ~config ~meta ~publication_recovery
            ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
            ~release_post:no_answer_cable batch) in
      let unspent () = List.map (fun (r : Keeper_event_queue.hitl_resolution) ->
        match Masc.Keeper_approval_queue.approved_resolution_request
          ~base_path:config.base_path ~id:r.approval_id with
        | Ok request -> Option.is_some request
        | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)) sources in
      let saved = ref 0 in
      let initial = Replay.For_testing.with_replay_evidence_persister
        (fun ~base_path payload ->
          incr saved;
          if !saved < 3 then Replay.For_testing.persist_replay_artifact ~base_path payload
          else Error "the store does not take the third result")
        (fun () -> visit "first-visit") in
      (match List.map Replay.input_replay_execution initial with
       | [ Some { outcome = Replay.Applied _; _ }
         ; Some { outcome = Replay.Failed _; _ }
         ; Some { outcome = Replay.Repair_required { stage = Replay.Evidence_storage; _ }; _ } ] -> ()
       | _ -> fail "each approval up to the held result has an outcome of its own");
      check (list bool) "only the approval after the held result is unspent"
        [ false; false; false; true ] (unspent ());
      (match List.map Replay.input_replay_execution (visit "second-visit") with
       | [ Some { outcome = Replay.Applied _; _ }
         ; Some { outcome = Replay.Failed _; _ }
         ; Some { outcome = Replay.Applied { output_ref = kept; _ }; _ }
         ; Some { outcome = Replay.Applied { output_ref = started; _ }; _ } ] ->
         let from name artifact_ref = String_util.contains_substring
           (fetch_artifact_exn ~base_path:config.base_path artifact_ref) name in
         check bool "the held result is the one its own call returned" true (from "first-visit" kept);
         check bool "the suffix starts after it" true (from "second-visit" started)
       | _ -> fail "the next visit did not write the held result and go on");
      check (list bool) "every approval is spent" [ false; false; false; false ] (unspent ()))
;;

let test_blob_failure_repairs_journal_without_second_effect () =
  with_exec_fixture "keeper_gate_replay_blob_repair"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let _, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-blob-repair"
       in
       let grant () =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None -> fail "approved repair resolution did not create a grant"
       in
       let first =
         Masc.Tool_misc.with_web_search_simulation_for_test
           ~outcomes:
             [ ( "searxng"
               , `Hits
                   [ ( "Exactly once"
                     , "https://example.com/once"
                     , "single effect"
                     )
                   ] )
             ]
         @@ fun () ->
         Masc.Keeper_gate_replay.For_testing.with_replay_evidence_persister
           (fun ~base_path:_ _ -> Error "forced blob failure")
         @@ fun () ->
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Repair_required
            { stage = Masc.Keeper_gate_replay.Evidence_storage; _ } ->
          ()
        | outcome ->
          failf
            "blob failure was terminalized: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       (match
          Masc.Keeper_approval_queue.approved_resolution_delivery
            ~base_path:config.base_path
            ~id:approval_id
        with
        | Ok
            { progress = Spent None; _ } ->
          ()
        | Ok _ -> fail "blob failure wrote a terminal replay placeholder"
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Applied
           { journal = Masc.Keeper_gate_replay.Replay_journal_recorded
           ; output_ref
           ; _
           } ->
         let output =
           fetch_artifact_exn
             ~base_path:config.base_path
             output_ref
         in
         check bool
           "journal-only repair persisted the exact prior outcome"
           true
           (String_util.contains_substring output "Exactly once")
       | outcome ->
         failf
           "in-memory journal-only repair failed: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome))
;;

let test_journal_failure_retries_only_persistence () =
  with_exec_fixture "keeper_gate_replay_journal_repair"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let _, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-journal-repair"
       in
       let grant () =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved journal-repair resolution created no grant"
       in
       let replay_path =
         Masc.Keeper_approval_queue.For_testing.replay_results_store_path
           ~base_path:config.base_path
       in
       mkdir_p (Filename.dirname replay_path);
       Unix.mkdir replay_path 0o755;
       let first =
         Masc.Tool_misc.with_web_search_simulation_for_test
           ~outcomes:
             [ ( "searxng"
               , `Hits
                   [ ( "Journal once"
                     , "https://example.com/journal-once"
                     , "single effect before journal failure"
                     )
                   ] )
             ]
         @@ fun () ->
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Repair_required
            { stage = Masc.Keeper_gate_replay.Replay_journal; _ } ->
          ()
       | outcome ->
         failf
           "journal failure entered provider flow: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome));
       (match
          Masc.Keeper_approval_queue.approved_resolution_delivery
            ~base_path:config.base_path
            ~id:approval_id
        with
        | Ok
            { progress = Spent None; _ } ->
          ()
        | Ok _ ->
          fail "journal failure changed the exact approval state"
        | Error error ->
          failf
            "replay sidecar failure blocked the whole Gate store: %s"
            (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       Unix.rmdir replay_path;
       match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Applied
           { journal = Masc.Keeper_gate_replay.Replay_journal_recorded; _ } ->
         ()
       | outcome ->
         failf
           "journal-only repair reran or lost the outcome: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome))
;;

let test_unknown_effect_is_durable_and_not_replayed () =
  with_exec_fixture "keeper_gate_replay_unknown_effect"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let _, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-failed-effect"
       in
       let grant () =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved failed-effect resolution created no grant"
       in
       let first =
         Masc.Tool_misc.with_web_search_simulation_for_test
           ~outcomes:[ "searxng", `Error "forced exact failure" ]
         @@ fun () ->
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Indeterminate
            { journal = Masc.Keeper_gate_replay.Replay_journal_recorded; _ } ->
          ()
        | outcome ->
          failf
            "unknown effect was not durably recorded: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:(grant ())
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Indeterminate
           { journal =
               Masc.Keeper_gate_replay.Replay_journal_already_recorded
           ; _
           } ->
         ()
       | outcome ->
         failf
           "durable indeterminate effect was executed again: %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome))
;;

let test_consumed_without_outcome_is_terminal_indeterminate () =
  with_exec_fixture "keeper_gate_replay_unknown_restart"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let input, approval_id, resolution =
         approved_web_search_resolution
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~tool_call_id:"web-search-crash-gap"
       in
       let grant =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved crash-gap resolution did not create a grant"
       in
       let request : Masc.Keeper_gate.request =
         { keeper_name = meta.name
         ; operation = "network_read"
         ; call_summary = None
         ; input =
             `Assoc
               [ "capability", `String "web_search"
               ; "input", input
               ]
         ; base_path = config.base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       (match
          Masc.Keeper_gate.decide
            ~cycle_grant:grant
            ~keeper_always_allow:false
            request
        with
        | Masc.Keeper_gate.Allow _ -> ()
        | Masc.Keeper_gate.Deferred _ | Masc.Keeper_gate.Unavailable _ ->
          fail "crash-gap fixture did not consume its approval");
       let restarted_grant =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None ->
           fail "approved restart resolution did not create a grant"
       in
       let first =
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant:restarted_grant
           ~approval_id
           ()
       in
       (match first with
        | Masc.Keeper_gate_replay.Indeterminate
            { journal = Masc.Keeper_gate_replay.Replay_journal_recorded
            ; _
            } ->
          ()
        | outcome ->
          failf
            "consumed outcome gap did not settle fail-closed: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       match
         Masc.Keeper_approval_queue.approved_resolution_delivery
           ~base_path:config.base_path
           ~id:approval_id
       with
       | Ok
           { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_indeterminate _)); _ } ->
         ()
       | Ok _ -> fail "restart gap did not persist its terminal uncertainty"
       | Error error ->
         fail (Masc.Keeper_approval_queue_result.grant_error_to_string error))
;;

(* The review of an approved post is a model run, and a stop or a restart can
   end it. Nothing was sent by then, so the approval waits for the next wake.
   A text the cable holds would be held again, so that one ends its approval. *)
let test_interrupted_review_leaves_the_approval_of_a_post () =
  with_exec_fixture "keeper_gate_replay_interrupted_review"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let channel_id = "123456789012345678" in
       let here =
         Keeper_continuation_channel.discord ~guild_id:None ~channel_id ~parent_channel_id:None
           ~thread_id:None ~user_id:"100001" ()
         |> Result.get_ok
       in
       let request : Masc.Keeper_gate.request =
         { keeper_name = meta.name
         ; operation = Masc.Keeper_gate.connector_post_gate_operation
         ; call_summary = None
         ; input =
             Masc.Keeper_connector_post_replay.connector_post_gate_input
               ~connector:"discord"
               ~channel_id
               ~content:"the answer"
               ~mention_user_ids:[]
               ()
         ; base_path = config.base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = Some here
         }
       in
       let approval_id =
         match Masc.Keeper_gate.decide ~keeper_always_allow:false request with
         | Masc.Keeper_gate.Deferred { approval_id; _ } -> approval_id
         | Masc.Keeper_gate.Allow _ | Masc.Keeper_gate.Unavailable _ ->
           fail "the post did not wait for a person"
       in
       (match
          Masc.Keeper_approval_queue.resolve_with_policy
            ~base_path:config.base_path
            ~id:approval_id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~source:Keeper_approval_queue_rules_types.Human_operator
            ()
        with
        | Ok _ -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
       let resolution : Keeper_event_queue.hitl_resolution =
         { approval_id; decision = Keeper_event_queue.Hitl_approved; channel = here }
       in
       let wake release_post =
         let grant =
           match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
           | Some grant -> grant
           | None -> fail "the approved post has no grant"
         in
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:None
           ~release_post
           ~continuation_channel:here
           ~grant
           ~approval_id
           ()
       in
       let approval () =
         match
           Masc.Keeper_approval_queue.approved_resolution_delivery
             ~base_path:config.base_path
             ~id:approval_id
         with
         | Ok delivery -> delivery
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.grant_error_to_string error)
       in
       (match wake (fun _ ~draft:_ -> raise (Eio.Cancel.Cancelled Exit)) with
        | outcome ->
          failf
            "an interrupted review settled the post: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome)
        | exception Eio.Cancel.Cancelled Exit -> ());
       (match approval () with
        | { progress = Unspent; _ } ->
          ()
        | _ -> fail "an interrupted review spent the approval");
       (match wake (fun _ ~draft:_ -> Error "its review blocked it") with
        | Masc.Keeper_gate_replay.Failed { detail_ref; _ } ->
          check bool "the next wake asked the cable, and the Keeper reads why" true
            (String_util.contains_substring
               (fetch_artifact_exn ~base_path:config.base_path detail_ref)
               "its review blocked it")
        | outcome ->
          failf
            "a held post did not settle as failed: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       match approval () with
       | { progress = Spent (Some (Masc.Keeper_approval_queue_result.Replay_failed _)); _ } ->
         ()
       | _ -> fail "a held post did not end its approval")
;;

let test_unsupported_approved_operation_retains_exact_model_issued_path () =
  with_exec_fixture "keeper_gate_replay_unsupported"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail detail);
       let exact_tail =
         "UNSUPPORTED-BEGIN\n"
         ^ String.make (512 * 1024) 'x'
         ^ "\nUNSUPPORTED-END"
       in
       let request : Masc.Keeper_gate.request =
         { keeper_name = meta.name
         ; operation = "unreplayed_operation"
         ; call_summary = None
         ; input = `Assoc [ "message", `String exact_tail ]
         ; base_path = config.base_path
         ; sandbox_profile = None
         ; causal_context = None
         ; task_id = None
         ; continuation_channel = None
         }
       in
       let approval_id =
         match
           Masc.Keeper_gate.decide
             ~keeper_always_allow:false
             request
         with
         | Masc.Keeper_gate.Deferred { approval_id; _ } -> approval_id
         | Masc.Keeper_gate.Allow _ | Masc.Keeper_gate.Unavailable _ ->
           fail "unsupported replay fixture did not defer"
       in
       (match
          Masc.Keeper_approval_queue.resolve_with_policy
            ~base_path:config.base_path
            ~id:approval_id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~source:Keeper_approval_queue_rules_types.Auto_judge
            ()
        with
        | Ok _ -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
       let resolution : Keeper_event_queue.hitl_resolution =
         { approval_id
         ; decision = Keeper_event_queue.Hitl_approved
         ; channel =
             Keeper_continuation_channel.unrouted
               "unsupported Gate replay test"
         }
       in
       let grant =
         match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
         | Some grant -> grant
         | None -> fail "unsupported approval did not create a grant"
       in
       let outcome =
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant
           ~approval_id
           ()
       in
       (match outcome with
        | Masc.Keeper_gate_replay.Not_applicable -> ()
        | outcome ->
          failf
            "unsupported approval did not retain its model-issued path: %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome));
       (match
          Masc.Keeper_approval_queue.approved_resolution_delivery
            ~base_path:config.base_path
            ~id:approval_id
        with
        | Ok
            { progress = Unspent; _ } ->
          ()
        | Ok _ -> fail "unsupported approval consumed its authorization"
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let model_message =
         Masc.Keeper_gate_replay.compose_model_message
           ~base_path:config.base_path
           ~user_message:"continue"
           ~inputs:[ resolution_input_exn resolution (Some (approval_id, outcome)) ]
       in
       let model_message = model_message.Masc.Keeper_gate_replay.text in
       check bool
         "unsupported exact input remains in the model-issued path"
         true
         (String_util.contains_substring model_message "UNSUPPORTED-END");
       check bool
         "unsupported approval does not invent operator repair"
         false
         (String_util.contains_substring model_message "Operator repair is required"))
;;

let workflow_rejection_message =
  "Invalid task state: Self-approval not allowed: verifier must be a different agent"

let test_tool_result_does_not_infer_task_fsm_rejections_from_message () =
  let result =
    Tool_result.error
      ~failure_class:Tool_result.Runtime_failure
      ~tool_name:"masc_transition"
      ~start_time:(Tool_timing.start ())
      workflow_rejection_message
  in
  match (Tool_result.failure_class result) with
  | Some Tool_result.Runtime_failure -> ()
  | Some cls ->
    fail
      (Printf.sprintf
         "expected runtime_failure, got %s"
         (Tool_result.tool_failure_class_to_string cls))
  | None -> fail "expected failure_class"

(* The parser tests below assert the Execute parser's own wording, which the
   closed Execute schema would pre-empt on a model-name call. They enter at the
   descriptor entry, which takes its input as given. *)
let execute_descriptor () =
  match KTD.find_public "Execute" with
  | Some descriptor -> descriptor
  | None -> fail "Execute descriptor missing"

let execute_descriptor_raw
      ~config ~meta ~publication_recovery ~ctx_work ~descriptor ~input
  =
  let result =
    execute_descriptor_on_full_surface
      ~config ~meta ~publication_recovery ~ctx_work ~descriptor ~input ()
  in
  result.KTE.raw_output

let test_manual_gate_defers_tool_execute_before_process () =
  with_exec_fixture
    ~require_sandbox:true
    "keeper_tool_dispatch_manual_execute_gate"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match
         Masc.Keeper_gate_mode.set
           config
           ~actor:"test"
           Masc.Keeper_gate_mode.Manual
       with
       | Ok _ -> ()
       | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
      let marker = playground_file ~config ~meta "must-not-execute" in
      let result =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name:"Execute"
          ~input:
            (`Assoc
               [ "argv", `List [ `String "touch"; `String marker ]
               ; "cwd", `String (KES.keeper_playground_root ~config ~meta)
               ; "timeout_sec", `Float 5.0
               ])
          ()
      in
      (match result.KTE.disposition with
       | Tool_result.Deferred () -> ()
       | Tool_result.Completed () -> fail "Manual Gate executed tool_execute"
       | Tool_result.Failed _ -> fail "Manual Gate turned tool_execute into failure");
      let data = Option.value ~default:`Null result.KTE.data in
      check string
        "Gate decision remains typed domain evidence"
        "deferred"
        Yojson.Safe.Util.(data |> member "gate" |> member "decision" |> to_string);
      check bool "Manual Gate starts no process" false (Sys.file_exists marker))

(* RFC a-desk-runs-an-outside-runner-as-its-owner D6: an approved
   [run_in_background] Execute is started in the background by Gate replay,
   after its approval is consumed, instead of holding the turn until it ends. *)
let approval_audit_count ~base_path event =
  match Keeper_approval.Audit.read_recent ~base_path () with
  | Error error -> fail (Keeper_approval.Audit.read_error_to_string error)
  | Ok rows ->
    List.length
      (List.filter
         (fun row -> Yojson.Safe.Util.member "event" row = `String event)
         rows)
;;

let pending_approval_ids ~config =
  match
    Masc.Keeper_approval_queue.list_pending_entries_for_workspace
      ~base_path:config.Workspace.base_path
  with
  | Ok entries ->
    List.map (fun (entry : Keeper_approval_queue_rules_types.pending_approval) -> entry.id) entries
  | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
;;

let wait_until ~what poll =
  let rec go attempts =
    match poll () with
    | Some value -> value
    | None when attempts = 0 -> failf "timed out waiting for %s" what
    | None ->
      Eio_unix.sleep 0.1;
      go (attempts - 1)
  in
  go 600
;;

let background_command_input ~config ~meta command =
  `Assoc
    [ "command", `String command
    ; "cwd", `String (KES.keeper_playground_root ~config ~meta)
    ; "timeout_sec", `Float 60.0
    ; "run_in_background", `Bool true
    ]
;;

let test_approved_background_execute_refused_start_settles_failed () =
  with_exec_fixture ~keeper_id:(Keeper_id.Uid.generate ()) "keeper_gate_replay_background_refused"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
      check bool "this fixture's route cannot receive tool-result receipts" false
        (Masc.Keeper_client_tool_outbox_wake.route_can_consume meta);
      let marker = playground_file ~config ~meta "background-refused-marker" in
      let cwd = KES.keeper_playground_root ~config ~meta in
      let gate_input =
        Masc.Keeper_tool_execute_runtime.execute_gate_input
          ~stdin:None
          ~input:(background_command_input ~config ~meta "touch background-refused-marker")
          ~cwd
          ~sandbox_profile:"docker"
          ~sandbox_target:"docker:fixture"
          ~ssh_endpoint:None
          ~network_mode:Keeper_types_profile_sandbox.Network_none
      in
      let resolution =
        approve_stored_replay_resolution ~config ~meta ~tool_name:"tool_execute"
          ~input:gate_input
      in
      let approval_id = resolution.approval_id in
      let grant =
        match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
        | Some grant -> grant
        | None -> fail "approved resolution did not create a grant"
      in
      (match
         Masc.Keeper_gate_replay.replay_approved_effect
           ~config
           ~meta
           ~publication_recovery
           ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~release_post:no_answer_cable
           ~grant
           ~approval_id
           ()
       with
       | Masc.Keeper_gate_replay.Failed { detail_ref; _ } ->
         check bool "the background owner refused the start" true
           (String_util.contains_substring
              (fetch_artifact_exn ~base_path:config.base_path detail_ref)
              "Nothing was started")
       | outcome ->
         failf "a refused background start settled as %s"
           (Masc.Keeper_gate_replay.outcome_to_string outcome));
      check bool "the approval was consumed before the start" true
        (Masc.Keeper_approval_queue.approved_resolution_request
           ~base_path:config.base_path ~id:approval_id
         = Ok None);
      check bool "the command did not run" false (Sys.file_exists marker);
      check (list string) "no second approval was asked" [] (pending_approval_ids ~config);
      check int "no run was allowed" 0
        (approval_audit_count ~base_path:config.base_path "gate_allowed"))
;;

let receipt_route_toml = {|[providers.codex]
protocol = "codex-app-server"
command = "/bin/false"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "codex" }]
[runtime.services.codex.models.codex]
max-context = 400000
|}

let test_approved_background_execute_starts_on_a_worker () =
  with_exec_fixture
    ~keeper_id:(Keeper_id.Uid.generate ())
    ~require_sandbox:true
    ~process:true
    ~bind_eio_context:true
    "keeper_gate_replay_background_start"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
      let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
      Fun.protect
        ~finally:(fun () ->
          Runtime_config_commit.For_testing.restore runtime_snapshot;
          Llm_provider.Catalog_snapshot.publish catalog_snapshot)
      @@ fun () ->
      let runtime_path = Filename.concat config.Workspace.base_path "runtime.toml" in
      Fs_compat.save_file runtime_path receipt_route_toml;
      (match Runtime.init_default ~config_path:runtime_path with
       | Ok () -> ()
       | Error detail -> fail detail);
      check bool "tool-result receipts can reach this Keeper" true
        (Masc.Keeper_client_tool_outbox_wake.route_can_consume meta);
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> ()
       | Error detail -> fail detail);
      let marker = playground_file ~config ~meta "background-replay-marker" in
      let started_request_id (output : string) =
        let json = Yojson.Safe.from_string output in
        check string "the call returns a start record" "started"
          Yojson.Safe.Util.(json |> member "status" |> member "kind" |> to_string);
        Yojson.Safe.Util.(json |> member "request_id" |> to_string)
      in
      (* The Keeper asks for a background run; the worker's Gate decision
         parks it for the operator. *)
      let first =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
          ~name:"Execute"
          ~input:
            (background_command_input ~config ~meta
               "sleep 5; echo run >> background-replay-marker")
          ()
      in
      ignore (started_request_id first.KTE.raw_output : string);
      let approval_id =
        wait_until ~what:"the worker's approval request" (fun () ->
          match pending_approval_ids ~config with
          | [ id ] -> Some id
          | [] | _ :: _ :: _ -> None)
      in
      (match
         Masc.Keeper_approval_queue.resolve_with_policy
           ~base_path:config.base_path
           ~id:approval_id
           ~decision:Keeper_approval_queue_rules_types.Decision.Approve
           ~source:Keeper_approval_queue_rules_types.Human_operator
           ()
       with
       | Ok _ -> ()
       | Error error -> fail (Masc.Keeper_approval_queue.resolve_error_to_string error));
      let grant =
        match
          Masc.Keeper_gate.cycle_grant_of_resolution
            { Keeper_event_queue.approval_id
            ; decision = Keeper_event_queue.Hitl_approved
            ; channel = Keeper_continuation_channel.unrouted "background replay test"
            }
        with
        | Some grant -> grant
        | None -> fail "approved resolution did not create a grant"
      in
      let request_id =
        match
          Masc.Keeper_gate_replay.replay_approved_effect
            ~config
            ~meta
            ~publication_recovery
            ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
            ~release_post:no_answer_cable
            ~grant
            ~approval_id
            ()
        with
        | Masc.Keeper_gate_replay.Applied { output_ref; _ } ->
          started_request_id (fetch_artifact_exn ~base_path:config.base_path output_ref)
        | outcome ->
          failf "an approved background run settled as %s"
            (Masc.Keeper_gate_replay.outcome_to_string outcome)
      in
      check bool "replay returned before the command ended" false (Sys.file_exists marker);
      wait_until ~what:"the replayed run's receipt" (fun () ->
        match
          Masc.Keeper_client_tool_outbox.load
            ~base_path:config.base_path
            ~keeper_name:meta.name
            ~viewer:Masc.Keeper_client_tool_outbox.Every_receipt
        with
        | Ok snapshot ->
          if Masc.Keeper_client_tool_outbox.contains_call snapshot ~call_id:request_id
          then Some ()
          else None
        | Error detail -> fail detail);
      check string "the approved command ran exactly once" "run\n"
        (Fs_compat.load_file marker);
      check (list string) "no second approval was asked" [] (pending_approval_ids ~config);
      check int "the approval was consumed once" 1
        (approval_audit_count ~base_path:config.base_path "grant_consumed");
      check int "the worker's run was allowed once" 1
        (approval_audit_count ~base_path:config.base_path "gate_allowed"))
;;

let test_tool_execute_raw_cmd_requires_typed_shell_ir () =
  with_exec_fixture "tool_execute_raw_cmd_requires_typed_shell_ir"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let input =
        `Assoc
          [ ( "cmd"
            , `String "cat .masc/state/backlog.json 2>/dev/null | head -5" )
          ]
      in
      let run () =
        execute_descriptor_raw ~config ~meta ~publication_recovery ~ctx_work
          ~descriptor:(execute_descriptor ()) ~input
      in
      let outputs = List.init 4 (fun _ -> run ()) in
      List.iter
        (fun raw ->
           let json = Yojson.Safe.from_string raw in
           check string "cmd is refused by the parser, which lists command"
             "$.cmd is not a supported typed Execute field; accepted: argv, \
              command, shell, cwd, timeout_sec, intent, run_in_background, endpoint, \
              stdin_result"
             Yojson.Safe.Util.(member "error" json |> to_string);
           check bool "typed marker" true
             Yojson.Safe.Util.(member "typed" json |> to_bool))
        outputs;
      match outputs with
      | first :: rest ->
        List.iter (check string "repeated failures stay byte-identical" first) rest
      | [] -> fail "expected dispatch outputs")

(* task-777: #29813 advertised the shell form in the schema while a key
   pre-check in the dispatch refused any call that used it. The admission is
   the parser now, so a schema-conformant command call must reach execution. *)
let test_tool_execute_command_form_is_admitted_and_runs () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "tool_execute_command_form_runs"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let input =
        `Assoc [ "command", `String "printf begin- && printf end" ]
      in
      let raw =
        (execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ?turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
           ~name:"Execute" ~input ())
          .KTE.raw_output
      in
      let json = Yojson.Safe.from_string raw in
      check bool "command form executes" true
        Yojson.Safe.Util.(member "ok" json |> to_bool);
      check string "the and-chain ran both commands" "begin-end"
        Yojson.Safe.Util.(member "output" json |> to_string))

let test_tool_execute_empty_input_names_both_forms () =
  with_exec_fixture "tool_execute_empty_input_names_forms"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let raw =
        execute_descriptor_raw ~config ~meta ~publication_recovery ~ctx_work
          ~descriptor:(execute_descriptor ()) ~input:(`Assoc [])
      in
      let json = Yojson.Safe.from_string raw in
      check string "no-source refusal names every form"
        "$.argv or $.command is required"
        Yojson.Safe.Util.(member "error" json |> to_string))

let keeper_delegate_descriptor () =
  match KTD.descriptors_for_internal "masc_keeper_delegate" with
  | [ descriptor ] -> descriptor
  | _ -> fail "masc_keeper_delegate descriptor missing"

let test_agent_core_handler_threads_eio_context_to_keeper_dispatch () =
  let dir = temp_dir "agent-core-handler-eio-context" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let net = Eio.Stdenv.net env in
      let clock = Eio.Stdenv.clock env in
      let mono_clock = Eio.Stdenv.mono_clock env in
      Eio.Switch.run @@ fun root_sw ->
      Eio_context.with_test_env ~net ~clock ~mono_clock ~sw:root_sw @@ fun () ->
      Eio.Switch.run @@ fun turn_sw ->
      Eio_context.with_turn_switch turn_sw @@ fun () ->
      let config = Workspace.default_config dir in
      let meta = make_meta () in
      create_keeper_meta_exn ~sw:root_sw ~config meta;
      ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
      Masc_test_deps.with_publication_recovery_registry
        ~sw:root_sw
        ~fs:(Eio.Stdenv.fs env)
        ~registry_root:dir
        (fun publication_recovery_registry ->
      let publication_recovery =
        { Publication_availability.provider =
            Publication_availability.constant
              (Publication_availability.Available
                 publication_recovery_registry)
        ; keeper_name = meta.name
        }
      in
      let previous_dispatch = !(Masc.Keeper_dispatch_ref.dispatch) in
      let saw_turn_sw = Atomic.make false in
      let saw_clock = Atomic.make false in
      let saw_provider = Atomic.make false in
      let delegated_data =
        `Assoc [ "run_ref", `Assoc [ "run_id", `String "test-run" ] ]
      in
      Fun.protect
        ~finally:(fun () ->
          Masc.Keeper_dispatch_ref.dispatch := previous_dispatch;
          Masc.Keeper_registry.For_testing.unregister ~base_path:config.base_path meta.name)
        (fun () ->
          Masc.Keeper_dispatch_ref.dispatch :=
            (fun ~config:_ ~caller:_
                 ~publication_recovery_provider:observed_provider
                 ?sw ?clock ?proc_mgr:_ ?net:_ ?mcp_session_id:_
                 ?authorize_external_effect:_
                 ~name ~args:_ () ->
              check string "keeper dispatch tool" "masc_keeper_delegate" name;
              Atomic.set saw_turn_sw
                (match sw with Some sw -> sw == turn_sw | None -> false);
              Atomic.set saw_clock (Option.is_some clock);
              Atomic.set saw_provider
                (observed_provider == publication_recovery.provider);
              Some
                (Tool_result.make_ok
                   ~tool_name:name
                   ~start_time:(Tool_timing.start ())
                   ~data:delegated_data
                   ()));
          let handler =
            Masc.Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
              ~release_post:no_answer_cable
              ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
              ~name:"masc_keeper_delegate"
              ~descriptor:(keeper_delegate_descriptor ())
              ~model_name:"masc_keeper_delegate"
              ~input_schema:(keeper_delegate_descriptor ()).KTD.input_schema
              ~config
              ~meta
              ~publication_recovery
              ~ctx_snapshot:(make_ctx ())
              ~keeper_turn_id:(fun () -> None)
              ()
          in
          let result =
            handler
              (`Assoc
                [ "target", `String "keeper-target"
                ; "prompt", `String "hello"
                ])
          in
          check bool "handler succeeds" true (Tool_result.is_success result);
          check
            (testable Yojson.Safe.pp Yojson.Safe.equal)
            "handler preserves producer data without a second outcome envelope"
            delegated_data
            (Tool_result.data result);
          check bool "turn switch reaches keeper dispatch" true (Atomic.get saw_turn_sw);
          check bool "clock reaches keeper dispatch" true (Atomic.get saw_clock);
          check bool "live provider reaches keeper dispatch" true
            (Atomic.get saw_provider))))

(* A handler is built with the bundle, before the turn fills the context the
   tool-call ledger reads its keeper turn from, so it asks for the keeper
   turn when a call runs and broadcasts the call under that turn. A call
   refused at input validation broadcasts too, which makes it the shortest
   run through the handler. *)
let test_agent_core_handler_broadcasts_the_keeper_turn_asked_per_call () =
  let dir = temp_dir "agent-core-handler-keeper-turn" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let config = Workspace.default_config dir in
      let meta = make_meta () in
      let keeper_turn_id = ref None in
      let handler =
        Masc.Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
          ~release_post:no_answer_cable
          ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
          ~name:"test_keeper_turn_probe"
          ~input_schema:
            (`Assoc
              [ "type", `String "object"
              ; "properties", `Assoc [ "x", `Assoc [ "type", `String "string" ] ]
              ; "required", `List [ `String "x" ]
              ])
          ~config
          ~meta
          ~publication_recovery:
            { Publication_availability.provider =
                Publication_availability.non_runtime_provider
            ; keeper_name = meta.name
            }
          ~ctx_snapshot:(make_ctx ())
          ~keeper_turn_id:(fun () -> !keeper_turn_id)
          ()
      in
      keeper_turn_id := Some 2275;
      let before = Masc.Sse.current_id () in
      let result = handler (`Assoc []) in
      check bool "the call is refused at validation" false (Tool_result.is_success result);
      let broadcast_turns =
        Masc.Sse.get_events_after_for_test before
        |> List.filter_map (fun (delivery : Masc.Sse.delivery) ->
          match delivery.payload with
          | `Assoc fields
            when List.assoc_opt "type" fields = Some (`String "keeper_tool_call") ->
            Some (List.assoc_opt "keeper_turn_id" fields)
          | _ -> None)
      in
      check bool "one broadcast, under the turn asked when the call ran" true
        (broadcast_turns = [ Some (`Int 2275) ]))

let registered_dispatch_probe_tool = "test_keeper_registered_dispatch_probe"

let probe_input_schema =
  `Assoc [ ("type", `String "object"); ("properties", `Assoc []) ]

let register_probe_schema tool_name =
  Tool_dispatch.register_module_tag
    ~schemas:
      [ ({ name = tool_name
         ; description = "test registered dispatch probe"
         ; input_schema = probe_input_schema
         }
          : Masc_domain.tool_schema )
      ]
    ~tag:Tool_dispatch.Mod_misc

let register_registered_dispatch_probe () =
  register_probe_schema registered_dispatch_probe_tool;
  Tool_dispatch.register
    ~tool_name:registered_dispatch_probe_tool
    ~handler:(fun ~name ~args:_ ->
      tool_ok ~tool_name:name
        (Yojson.Safe.to_string
           (`Assoc
             [ ("ok", `Bool true)
             ; ("tool", `String name)
             ; ("route", `String "registered")
             ])))

let workflow_rejection_probe_tool = "test_keeper_workflow_rejection_probe"

let register_workflow_rejection_probe () =
  register_probe_schema workflow_rejection_probe_tool;
  Tool_dispatch.register
    ~tool_name:workflow_rejection_probe_tool
    ~handler:(fun ~name ~args:_ ->
      Tool_result.error
        ~failure_class:Tool_result.Workflow_rejection
        ~tool_name:name
        ~start_time:(Tool_timing.start ())
        workflow_rejection_message)

let register_typed_outcome_probe name make_result =
  register_probe_schema name;
  Tool_dispatch.register
    ~tool_name:name
    ~handler:(fun ~name ~args:_ -> make_result name)
;;

(* The registered backend keeps the producer's typed outcome. Wiki tools
   reach their handlers through it. *)
let execute_registered_probe ~fixture ~name ~make_result =
  register_typed_outcome_probe name make_result;
  with_exec_fixture fixture
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
    match
      Masc.Keeper_tool_registered_runtime.handle_registered_tool_with_outcome
        ~config
        ~keeper_name:meta.name
        ~name
        ~args:(`Assoc [])
    with
    | Some execution -> execution
    | None -> fail ("registered probe " ^ name ^ " did not dispatch"))
;;

let test_success_payload_with_error_data_stays_success () =
  let raw = {|{"ok":true,"error":"diagnostic data only"}|} in
  let result =
    execute_registered_probe
      ~fixture:"keeper_typed_success_error_data"
      ~name:"test_keeper_typed_success_error_data"
      ~make_result:(fun name ->
        Tool_result.make_ok
          ~tool_name:name
          ~start_time:(Tool_timing.start ())
          ~data:(`String raw)
          ())
  in
  check string "producer success remains success" "success"
    (outcome_label result.disposition);
  check string "opaque success payload preserved" raw result.raw_output
;;

let test_malformed_json_looking_success_stays_success () =
  let raw = {|{"unterminated|} in
  let result =
    execute_registered_probe
      ~fixture:"keeper_typed_success_malformed_payload"
      ~name:"test_keeper_typed_success_malformed_payload"
      ~make_result:(fun name ->
        Tool_result.make_ok
          ~tool_name:name
          ~start_time:(Tool_timing.start ())
          ~data:(`String raw)
          ())
  in
  check string "producer success ignores payload syntax" "success"
    (outcome_label result.disposition);
  check string "malformed-looking payload preserved" raw result.raw_output
;;

let test_only_typed_producer_failure_is_failure () =
  let raw = {|{"ok":true,"result":"looks successful"}|} in
  let result =
    execute_registered_probe
      ~fixture:"keeper_typed_failure_success_payload"
      ~name:"test_keeper_typed_failure_success_payload"
      ~make_result:(fun name ->
        Tool_result.make_err
          ~tool_name:name
          ~class_:Tool_result.Workflow_rejection
          ~start_time:(Tool_timing.start ())
          ~data:(`String raw)
          raw)
  in
  check string "producer failure remains failure" "failure"
    (outcome_label result.disposition);
  check string "success-looking failure payload preserved" raw result.raw_output;
  (match result.disposition with
   | Tool_result.Failed class_ ->
     check string "typed failure class preserved" "workflow_rejection"
       (Tool_result.tool_failure_class_to_string class_)
   | Tool_result.Completed () -> fail "expected typed producer failure"
   | Tool_result.Deferred () -> fail "expected typed producer failure, got deferred")
;;

let test_registered_tool_dispatch_without_masc_prefix () =
  register_registered_dispatch_probe ();
  check bool "probe has no masc_ prefix" false
    (String.starts_with ~prefix:"masc_" registered_dispatch_probe_tool);
  with_exec_fixture "keeper_tool_dispatch_registered_dispatch"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      match
        Masc.Keeper_tool_registered_runtime.handle_registered_tool_with_outcome
          ~config
          ~keeper_name:meta.name
          ~name:registered_dispatch_probe_tool
          ~args:(`Assoc [])
      with
      | None -> fail "expected registered keeper tool dispatch"
      | Some execution ->
        let json = Yojson.Safe.from_string execution.raw_output in
        check string "registered tool name" registered_dispatch_probe_tool
          Yojson.Safe.Util.(member "tool" json |> to_string);
        check string "registered route" "registered"
          Yojson.Safe.Util.(member "route" json |> to_string))

let test_registered_dispatch_preserves_workflow_failure_class () =
  register_workflow_rejection_probe ();
  with_exec_fixture "keeper_tool_dispatch_registered_workflow_rejection"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      match
        Masc.Keeper_tool_registered_runtime.handle_registered_tool_with_outcome
          ~config
          ~keeper_name:meta.name
          ~name:workflow_rejection_probe_tool
          ~args:(`Assoc [])
      with
      | None -> fail "expected registered keeper tool dispatch"
      | Some execution ->
        (match execution.disposition with
         | Tool_result.Failed Tool_result.Workflow_rejection -> ()
         | Tool_result.Failed class_ ->
           fail
             ("unexpected failure class: "
              ^ Tool_result.tool_failure_class_to_string class_)
         | Tool_result.Completed () -> fail "expected typed failure"
         | Tool_result.Deferred () -> fail "expected typed failure, got deferred");
        check bool "error message preserved" true
          (String_util.contains_substring execution.raw_output "Self-approval"))

(* ── Agent Core descriptor execution mode ───────────────────────────

   WebSearch/WebFetch hit external rate-limited APIs. They must not be
   assigned an inferred execution mode merely because they are read-only. *)

let make_dummy_agent_core_tool name =
  Masc.Tool_bridge.agent_core_tool_of_masc
    ~name
    ~description:"descriptor probe"
    ~input_schema:
      (`Assoc
         [ "type", `String "object"
         ; "properties", `Assoc []
         ; "required", `List []
         ])
    (fun _ -> Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ~data:(`String "") ())
  |> Result.get_ok
;;

let test_descriptor_route_miss_payload_is_typed_runtime_failure () =
  let descriptor =
    match KTD.descriptors_for_internal "tool_execute" with
    | [ descriptor ] -> descriptor
    | [] -> fail "missing tool_execute descriptor"
    | _ :: _ :: _ -> fail "duplicate tool_execute descriptors"
  in
  let payload =
    KET.For_testing.descriptor_route_invariant_payload
      ~tool_name:"Execute"
      descriptor
  in
  (match
     KET.For_testing.descriptor_route_kind ~descriptor ~output:None
   with
   | KET.For_testing.Invariant -> ()
   | KET.For_testing.Output ->
     fail "resolved descriptor without output must be a route invariant failure");
  check bool "descriptor route miss is not ok" false
    Yojson.Safe.Util.(member "ok" payload |> to_bool);
  check string
    "descriptor route miss has typed error"
    "keeper_tool_descriptor_route_invariant"
    Yojson.Safe.Util.(member "error" payload |> to_string);
  check string
    "descriptor route miss is a runtime failure"
    "runtime_failure"
    Yojson.Safe.Util.(member "failure_class" payload |> to_string);
  check string "descriptor identity is retained" "agent.execute"
    Yojson.Safe.Util.(member "descriptor_id" payload |> to_string);
  check string "executor identity is retained" "shell_ir"
    Yojson.Safe.Util.(member "executor" payload |> to_string);
  check string "runtime handler identity is retained" "tool_execute"
    Yojson.Safe.Util.(member "runtime_handler" payload |> to_string)
;;

let check_no_inferred_descriptor ~msg name =
  let tool = make_dummy_agent_core_tool name in
  match Agent_core.Tool.descriptor tool with
  | None -> ()
  | Some _ -> fail (Printf.sprintf "%s: inferred descriptor for %s" msg name)
;;

let test_catalog_metadata_does_not_infer_agent_core_descriptors () =
  List.iter
    (fun name -> check_no_inferred_descriptor ~msg:"generic bridge" name)
    [ "masc_web_search"; "masc_web_fetch"; "tool_read_file"; "tool_search_files" ]
;;

let find_tool_by_name tools name =
  List.find_opt
    (fun (t : Agent_core.Tool.t) -> String.equal t.Agent_core.Tool.schema.Agent_core.Types.name name)
    tools
;;

let check_bundle_has_canonical_descriptor ~msg tools name =
  match find_tool_by_name tools name with
  | None -> fail (Printf.sprintf "%s: %s not in bundle" msg name)
  | Some t ->
    (match Agent_core.Tool.descriptor t with
     | Some _ -> ()
     | None -> fail (Printf.sprintf "%s: %s lost its canonical descriptor" msg name))
;;

let test_model_visible_tools_keep_canonical_agent_core_descriptors () =
  with_exec_fixture
    "model_visible_agent_core_descriptors"
    (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
       let tools =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tools
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:(make_ctx ())
           ()
       in
       List.iter
         (fun name ->
            check_bundle_has_canonical_descriptor ~msg:"model-visible" tools name)
         [ "WebSearch"; "WebFetch"; "Grep"; "Read" ])
;;

let terminal_surface_post tools =
  match find_tool_by_name tools "keeper_surface_post" with
  | Some tool -> tool
  | None -> fail "keeper_surface_post missing from Keeper tool bundle"
;;

let test_surface_post_bundle_names_reader_and_repeat_cost () =
  with_exec_fixture
    "surface_post_model_description"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let description =
         (terminal_surface_post bundle.tools).Agent_core.Tool.schema.description
       in
       let help_description =
         match
           List.find_opt
             (fun (schema : Masc_domain.tool_schema) ->
                String.equal schema.name "keeper_surface_post")
             Tool_shard_types.surface_tools
         with
         | Some schema -> schema.description
         | None -> fail "keeper_surface_post missing from help schema projection"
       in
       check string
         "help and Agent Core projections use the same description"
         help_description
         description)
;;

let test_invalid_surface_post_input_stays_correction_capable () =
  with_exec_fixture
    ~bind_eio_context:true
    "surface_post_invalid_input"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let surface_post = terminal_surface_post bundle.tools in
       (match
          Agent_core.Tool.execute
            surface_post
            (`Assoc
               [ "surface", `String "dashboard"
               ; "content", `String ""
               ])
        with
        | Error _ -> ()
        | Ok _ -> fail "handler-level invalid terminal input unexpectedly succeeded");
       (match bundle.terminal_effect_state () with
        | Masc.Keeper_tools_agent_core.Terminal_effect_open -> ()
        | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
          fail "invalid terminal input unexpectedly deferred a tool result"
        | Masc.Keeper_tools_agent_core.External_effect_deferred ->
          fail "invalid terminal input unexpectedly deferred an external effect"
        | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
          fail "invalid terminal input completed the terminal effect"
        | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
          fail "invalid terminal input poisoned the terminal effect");
       (match
          Agent_core.Tool.execute
            surface_post
            (`Assoc
               [ "surface", `String "dashboard"
               ; "content", `String "corrected terminal delivery"
               ])
        with
        | Ok _ -> ()
        | Error error ->
          failf "corrected terminal input failed: %s" error.Agent_core.Types.message);
       (match bundle.terminal_effect_state () with
        | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ -> ()
        | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
          fail "corrected terminal input left the terminal effect open"
        | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
          fail "corrected terminal input unexpectedly deferred a tool result"
        | Masc.Keeper_tools_agent_core.External_effect_deferred ->
          fail "corrected terminal input unexpectedly deferred an external effect"
        | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
          fail "corrected terminal input failed the terminal effect");
       let chat_path =
         Filename.concat
           (Filename.concat
              (Common.masc_dir_from_base_path ~base_path:config.base_path)
              "keeper_chat")
           (meta.name ^ ".jsonl")
       in
       Unix.unlink chat_path;
       Unix.mkdir chat_path 0o755;
       (match
          Agent_core.Tool.execute
            surface_post
            (`Assoc
               [ "surface", `String "dashboard"
               ; "content", `String "later terminal failure"
               ])
        with
        | Error _ -> ()
        | Ok _ -> fail "forced later terminal failure unexpectedly succeeded");
       match bundle.terminal_effect_state () with
       | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ -> ()
       | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
         fail "later failure reopened the completed terminal effect"
       | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
         fail "later failure unexpectedly became a generic defer"
       | Masc.Keeper_tools_agent_core.External_effect_deferred ->
         fail "later failure unexpectedly became an external defer"
        | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
         fail "later failure was hidden by the completed terminal effect")
;;

(* Memory calls share a provider batch with another tool through the real
   handlers and the batch planner. A claim commits, a retraction of a fact the
   snapshot does not hold is refused before the store, and a store that
   stopped refuses the next write and retraction before either commits. Every
   failure comes back to the model naming what committed, and none of them
   ends the turn. *)
let test_memory_calls_in_a_mixed_batch_answer_the_model_whatever_they_committed () =
  with_exec_fixture
    "memory_calls_mixed_batch"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect ~finally:bundle.cleanup
       @@ fun () ->
       let tools =
         List.map
           (fun name ->
              match find_tool_by_name bundle.tools name with
              | Some tool -> tool
              | None -> failf "%s missing from Keeper tool bundle" name)
           [ "keeper_memory_write"; "keeper_memory_retract"; "keeper_lane_status" ]
       in
       let run_batch label calls =
         match
           Agent_core.Agent_tools.execute_tools
             ~context:(Agent_core.Context.create ())
             ~tools
             ~hooks:Agent_core.Hooks.empty
             ~event_bus:None
             ~tracer:Agent_core.Tracing.null
             ~agent_name:meta.name
             ~turn_count:1
             ~usage:Agent_core.Types.empty_usage
             (List.map
                (fun (id, name, input) -> Llm_provider.Types.ToolUse { id; name; input })
                calls)
         with
         | Error _ -> failf "%s: the batch returned an execution failure" label
         | Ok { Agent_core.Agent_tools.completed_results; completion } ->
           (match completion with
            | Agent_core.Agent_tools.Continue_after_batch -> ()
            | Agent_core.Agent_tools.Terminal_completed _ ->
              failf "%s: a memory call completed the turn" label
            | Agent_core.Agent_tools.Terminal_failed _ ->
              failf "%s: a memory call failed the turn" label);
           (match bundle.terminal_effect_state () with
            | Masc.Keeper_tools_agent_core.Terminal_effect_open -> ()
            | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
              failf "%s: a memory call deferred a tool result" label
            | Masc.Keeper_tools_agent_core.External_effect_deferred ->
              failf "%s: a memory call deferred an external effect" label
            | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
              failf "%s: a memory call closed the turn" label
            | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
              failf "%s: a memory call failed the turn" label);
           check int (label ^ ": every call ran") (List.length calls) (List.length completed_results);
           fun id ->
             match
               List.find_opt
                 (fun (result : Agent_core.Agent_tools.tool_execution_result) ->
                    String.equal
                      (Agent_core.Tool_contract.Invocation.tool_use_id result.invocation)
                      id)
                 completed_results
             with
             | Some result -> result
             | None -> failf "%s: no result for %s" label id
       in
       let succeeded label (result : Agent_core.Agent_tools.tool_execution_result) =
         check bool (label ^ " succeeded") false
           (Agent_core.Types.tool_result_outcome_is_error result.outcome)
       in
       let failed_naming disposition label
             (result : Agent_core.Agent_tools.tool_execution_result) =
         check bool (label ^ " is an error result") true
           (Agent_core.Types.tool_result_outcome_is_error result.outcome);
         let payload = parse_json result.content in
         check string (label ^ " names what committed")
           (Tool_result.failure_effect_disposition_to_string disposition)
           Yojson.Safe.Util.(member "effect_disposition" payload |> to_string);
         check bool (label ^ " says what committed") false
           (String.equal "" Yojson.Safe.Util.(member "what_committed" payload |> to_string))
       in
       let lane_status id = id, "keeper_lane_status", `Assoc [] in
       let keepers_dir =
         Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
       in
       let first =
         run_batch
           "first batch"
           [ "write-kept", "keeper_memory_write", `Assoc [ "content", `String "a claim the batch keeps" ]
           ; ( "retract-missing"
             , "keeper_memory_retract"
             , `Assoc
                 [ "memory_id", `String ("sha256:" ^ String.make 64 '0')
                 ; "reason", `String "no such fact was ever written"
                 ] )
           ; lane_status "lane-first"
           ]
       in
       succeeded "the claim" (first "write-kept");
       failed_naming Tool_result.Proven_pre_effect "the missing retraction"
         (first "retract-missing");
       succeeded "lane status beside memory calls" (first "lane-first");
       let kept_id =
         match
           Masc.Keeper_memory_os_current.read_for_keepers_dir
             ~keepers_dir
             ~keeper_id:meta.name
         with
         | Ok (Some { facts = [ fact ]; _ }) -> Masc.Keeper_memory_os_types.memory_id fact
         | Ok (Some { facts; _ }) ->
           failf "the batch committed %d facts, not one" (List.length facts)
         | Ok None -> fail "the claim persisted no snapshot"
         | Error detail -> fail detail
       in
       (* A directory where the snapshot file belongs stops the Keeper's store,
          whatever user the test runs as: the writer reads the snapshot before
          it appends, so the write that finds the directory commits nothing,
          and the stopped store takes no retraction either. *)
       let snapshot_path =
         Masc.Keeper_memory_os_current.path_for_keepers_dir
           ~keepers_dir
           ~keeper_id:meta.name
       in
       Unix.unlink snapshot_path;
       Unix.mkdir snapshot_path 0o755;
       let second =
         run_batch
           "stopped store batch"
           [ ( "write-stopped"
             , "keeper_memory_write"
             , `Assoc [ "content", `String "a claim the store cannot take" ] )
           ; ( "retract-stopped"
             , "keeper_memory_retract"
             , `Assoc
                 [ "memory_id", `String kept_id
                 ; "reason", `String "the store is stopped"
                 ] )
           ; lane_status "lane-second"
           ]
       in
       failed_naming Tool_result.Proven_pre_effect "the write the stopped store refused"
         (second "write-stopped");
       failed_naming Tool_result.Proven_pre_effect "the retraction the stopped store refused"
         (second "retract-stopped");
       succeeded "lane status beside failed memory calls" (second "lane-second"))
;;

(* The one failure a memory call used to end the turn on was a proven
   post-effect one. No store here produces it, so the callback the bundle hands
   every ordinary handler is driven directly with each disposition, beside a
   file write whose applied change still ends the turn. *)
let test_a_failed_memory_call_never_ends_the_turn () =
  let failure disposition =
    { Masc.Keeper_tools_agent_core.failure_class = Tool_result.Runtime_failure
    ; effect_disposition = disposition
    ; detail =
        Keeper_terminal_effect_detail.Tool_failed
          { internal_tool_name = "keeper_memory_write"; message = "memory store failed" }
    }
  in
  let marks handler disposition =
    let marked = ref 0 in
    Masc.Keeper_tools_agent_core_bundle.For_testing.ordinary_on_failed
      ~mark_terminal_effect_failed:(fun (_ : Masc.Keeper_tools_agent_core.terminal_effect_failure) ->
        incr marked)
      handler
      (failure disposition);
    !marked
  in
  List.iter
    (fun (label, handler) ->
       List.iter
         (fun disposition ->
            check int
              (Printf.sprintf
                 "a %s failure with %s keeps the turn"
                 label
                 (Tool_result.failure_effect_disposition_to_string disposition))
              0
              (marks handler disposition))
         [ Tool_result.Proven_pre_effect
         ; Tool_result.Proven_post_effect
         ; Tool_result.Effect_outcome_unknown
         ])
    [ "memory write", KTD.Tool_memory_write; "memory retract", KTD.Tool_memory_retract
    ; "browser-level action", KTD.Tool_browser_act ];
  check int
    "an applied file write ends the turn"
    1
    (marks KTD.Tool_write_file Tool_result.Proven_post_effect);
  (* The rest of the table: a write ends the turn only when its change is proven
     applied, and a handler that may leave a running effect ends it on any
     failure it cannot prove clean. *)
  List.iter
    (fun disposition ->
       check int
         (Printf.sprintf
            "a file write that did not prove its change with %s keeps the turn"
            (Tool_result.failure_effect_disposition_to_string disposition))
         0
         (marks KTD.Tool_write_file disposition))
    [ Tool_result.Proven_pre_effect; Tool_result.Effect_outcome_unknown ];
  check int
    "a spawn that cannot prove it left nothing running ends the turn"
    1
    (marks KTD.Tool_execute Tool_result.Effect_outcome_unknown);
  check int
    "a spawn refused before it ran keeps the turn"
    0
    (marks KTD.Tool_execute Tool_result.Proven_pre_effect)
;;

let with_openai_tool_call_server ?second_response ~tool_name ~tool_input f =
  let sw =
    match Eio_context.get_switch_opt () with
    | Some sw -> sw
    | None -> fail "test Eio switch missing"
  in
  let net =
    match Eio_context.get_net_opt () with
    | Some net -> net
    | None -> fail "test Eio net missing"
  in
  let provider_call_count = ref 0 in
  let tool_arguments = Yojson.Safe.to_string tool_input in
  let response_body =
    `Assoc
      [ "id", `String "surface-post-failure-tool-use"
      ; "object", `String "chat.completion"
      ; "created", `Int 0
      ; "model", `String "surface-post-failure-model"
      ; ( "choices"
        , `List
            [ `Assoc
                [ "index", `Int 0
                ; ( "message"
                  , `Assoc
                      [ "role", `String "assistant"
                      ; "content", `Null
                      ; ( "tool_calls"
                        , `List
                            [ `Assoc
                                [ "id", `String "surface-post-failure-call"
                                ; "type", `String "function"
                                ; ( "function"
                                  , `Assoc
                                      [ "name", `String tool_name
                                      ; "arguments", `String tool_arguments
                                      ] )
                                ] ] )
                      ] )
                ; "finish_reason", `String "tool_calls"
                ] ] )
      ; ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int 1
            ; "completion_tokens", `Int 1
            ; "total_tokens", `Int 2
            ] )
      ]
    |> Yojson.Safe.to_string
  in
  let handler _conn _request body =
    ignore Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all);
    incr provider_call_count;
    if !provider_call_count = 1
    then Cohttp_eio.Server.respond_string ~status:`OK ~body:response_body ()
    else (
      (* A caller that expects the turn to continue supplies the next answer;
         without one, a second call is the failure the test is looking for. *)
      match second_response with
      | Some body -> Cohttp_eio.Server.respond_string ~status:`OK ~body ()
      | None ->
        Cohttp_eio.Server.respond_string
          ~status:`Internal_server_error
          ~body:{|{"error":"terminal failure re-entered the provider"}|}
          ())
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | _ -> fail "loopback completion fixture did not expose a TCP port"
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  let result = f ~sw ~net ~base_url in
  result, !provider_call_count
;;

(* The returned SDK boundary is continuation evidence, not a label inferred
   from stop_reason. Exercise the real HTTP -> tool -> sink -> yield path. *)
let test_cooperative_boundary_result ~with_sink ~fail_sink () =
  with_exec_fixture ~bind_eio_context:true "cooperative_boundary_result"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
      let tool_calls = ref 0 in
      let attempt_agent_ref = ref None in
      let observed_boundary = ref None in
      let sink_stages = ref [] in
      let tool = Agent_core.Tool.create ~name:"boundary_probe"
        ~description:"Return one local tool result" ~parameters:[]
        (fun _ -> incr tool_calls; Ok {content="boundary result"; content_blocks = None; _meta = None}) in
      let result, provider_calls =
        with_openai_tool_call_server ~tool_name:"boundary_probe" ~tool_input:(`Assoc [])
          (fun ~sw ~net ~base_url ->
            let provider_cfg = Llm_provider.Provider_config.make
              ~kind:Llm_provider.Provider_config.OpenAI_compat
              ~model_id:"boundary-model" ~base_url ~api_key:"test-key"
              ~request_path:"/chat/completions" ~tool_stream:false () in
            let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:"boundary-runtime"
              ~provider_cfg ~system_prompt:"Execute the local probe." ~tools:[tool] in
            let sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
              sink_stages := snapshot.stage :: !sink_stages;
              if fail_sink && snapshot.stage = Agent_core.Agent.After_tool_results_appended
              then Error "injected tool-boundary checkpoint failure"
              else Ok () in
            let config = {config with Runtime_agent.checkpoint_sink =
                (if with_sink then Some sink else None)} in
            Runtime_agent.run_blocks ~sw ~net ~config ~agent_ref:attempt_agent_ref
              ~cooperative_yield_probe:(fun boundary ->
                observed_boundary := Some boundary;
                Ok (Runtime_agent.Yield Runtime_agent.Durable_stimulus_waiting))
              ~execution_capture:(Runtime_agent.execution_capture config)
              [Agent_core.Types.Text "run probe"]
            |> Result.map_error Runtime_agent.run_failure_error)
      in
      check int "one actual provider call" 1 provider_calls;
      check int "one completed local tool" 1 !tool_calls;
      if fail_sink then (
        check bool "failed sink never reaches cooperative boundary" true
          (Option.is_none !observed_boundary);
        match result with
        | Error _ ->
          let agent = match !attempt_agent_ref with Some agent -> agent | None -> fail "failed producer lost its actual agent" in
          let sidecar = `Assoc ["original_task",`String "failed-boundary-task"] in
          let checkpoint = Masc.Keeper_turn_driver.For_testing.checkpoint_after_attempt
            ~session_id:"failed-boundary-session" ~working_context:sidecar (Some agent) |> Option.get in
          check string "failed producer retains admitted session identity" "failed-boundary-session" checkpoint.session_id;
          check bool "failed producer retains original working context" true (checkpoint.working_context=Some sidecar);
          check bool "completed tool result survives failed checkpoint persistence" true
            (List.exists (fun (message : Agent_core.Types.message) ->
              List.exists (function Agent_core.Types.ToolResult _ -> true | _ -> false) message.content) checkpoint.messages);
          check bool "failed spawn cannot reuse a prior attempt's installed agent" true
            (Masc.Keeper_turn_driver.For_testing.checkpoint_after_attempt ~agent_before_attempt:agent
              ~session_id:"wrong-next-session" (Some agent) = None);
          let fresh = Agent_core.Agent.clone agent in
          check bool "newly installed attempt owns its own checkpoint" true
            (Option.is_some (Masc.Keeper_turn_driver.For_testing.checkpoint_after_attempt
              ~agent_before_attempt:agent ~session_id:"next-owned-session" (Some fresh)))
        | Ok _ -> fail "failed checkpoint sink produced a resumable runtime result")
      else match result with
      | Error error -> fail (Agent_core.Error.to_string error)
      | Ok result ->
        (match result.cooperative_boundary, !observed_boundary, result.checkpoint with
         | Some actual, Some expected, Some checkpoint ->
           check int "exact yielded turn survives adapter" expected.turn actual.turn;
           check bool "exact SDK stage survives adapter" true
             (actual.checkpoint_stage = expected.checkpoint_stage);
           check int "boundary joins returned checkpoint turn" checkpoint.turn_count actual.turn;
           check bool "the tool-result stage is carried" true
             (actual.checkpoint_stage = Agent_core.Agent.After_tool_results_appended);
           check bool "sink presence remains distinct from boundary presence" with_sink
             (List.mem actual.checkpoint_stage !sink_stages)
         | _ -> fail "runtime dropped the actual yielded boundary or checkpoint"))
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window, R2 and R3. The
   provider answers each request with one tool call and reports the next
   count of [prompt_tokens] ([None] reports no usage), then answers plainly.
   The probe is the one the attempt installs, over Agent Core's real order:
   AfterTurn records the count, the tool runs, then the boundary asks. *)
let with_counted_tool_call_server ~tool_name ~prompt_tokens f =
  let sw =
    match Eio_context.get_switch_opt () with
    | Some sw -> sw
    | None -> fail "test Eio switch missing"
  in
  let net =
    match Eio_context.get_net_opt () with
    | Some net -> net
    | None -> fail "test Eio net missing"
  in
  let provider_call_count = ref 0 in
  let usage = function
    | None -> []
    | Some count ->
      [ ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int count
            ; "completion_tokens", `Int 1
            ; "total_tokens", `Int (count + 1)
            ] )
      ]
  in
  let body ~index ~message ~finish_reason count =
    `Assoc
      ([ "id", `String (Printf.sprintf "rollover-response-%d" index)
       ; "object", `String "chat.completion"
       ; "created", `Int 0
       ; "model", `String "rollover-model"
       ; ( "choices"
         , `List
             [ `Assoc
                 [ "index", `Int 0
                 ; "message", message
                 ; "finish_reason", `String finish_reason
                 ] ] )
       ]
       @ usage count)
    |> Yojson.Safe.to_string
  in
  let tool_call index =
    `Assoc
      [ "role", `String "assistant"
      ; "content", `Null
      ; ( "tool_calls"
        , `List
            [ `Assoc
                [ "id", `String (Printf.sprintf "rollover-call-%d" index)
                ; "type", `String "function"
                ; ( "function"
                  , `Assoc [ "name", `String tool_name; "arguments", `String "{}" ] )
                ] ] )
      ]
  in
  let handler _conn _request request_body =
    ignore Eio.Buf_read.(of_flow ~max_size:max_int request_body |> take_all);
    let index = !provider_call_count in
    incr provider_call_count;
    let body =
      match List.nth_opt prompt_tokens index with
      | Some count -> body ~index ~message:(tool_call index) ~finish_reason:"tool_calls" count
      | None ->
        body ~index
          ~message:(`Assoc [ "role", `String "assistant"; "content", `String "done" ])
          ~finish_reason:"stop" (Some 1)
    in
    Cohttp_eio.Server.respond_string ~status:`OK ~body ()
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | _ -> fail "loopback rollover fixture did not expose a TCP port"
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let result = f ~sw ~net ~base_url:(Printf.sprintf "http://127.0.0.1:%d" port) in
  result, !provider_call_count
;;

module Keeper_turn_continuity = Masc.Keeper_turn_continuity
module Keeper_turn_input_limit = Masc.Keeper_turn_input_limit
module Keeper_carried_range = Masc.Keeper_carried_range

let rollover_history =
  Keeper_turn_continuity.Keeper_history { trace_id = "rollover-trace"; continuity = Keeper_turn_continuity.No_read_end }
;;

let declared_window max_context () =
  Option.bind max_context (fun max_context ->
    Keeper_turn_input_limit.input_limit_of_provider_config
      (Llm_provider.Provider_config.make ~kind:Llm_provider.Provider_config.OpenAI_compat
         ~model_id:"rollover-model" ~base_url:"http://127.0.0.1:1" ~max_context ()))
;;

(* The probe the attempt installs, over a watch the test drives as the
   attempt does: the opening request is composed ([opening_on_ledger] says
   whether it read a ledger), every AfterTurn tells the watch its count, then
   Agent Core runs the tools and asks at the boundary. *)
let rollover_probe ?(request_input = rollover_history)
      ?(past_input_limit = Keeper_turn_input_limit.Rolls_over)
      ?(continues = Masc.Keeper_turn_log_store.No_rolled_over_turn) ?(opening_on_ledger = true)
      ~max_context ~watch inner =
  Keeper_turn_input_limit.watch_invocation_started watch;
  Keeper_turn_input_limit.watch_composed watch ~opens_turn:true ~on_ledger:opening_on_ledger;
  Keeper_turn_input_limit.closing_at_input_limit ~keeper_name:"rollover-keeper" ~runtime_id:"rollover-runtime"
    ~request_input ~past_input_limit ~continues ~input_limit:(declared_window max_context) ~watch
    (Some inner)
;;

(* Runs one turn under the attempt's probe. Returns the run, the provider
   calls it made, and the ordinal of each provider turn AfterTurn saw. *)
let run_under_rollover_probe
      ?request_input
      ?past_input_limit
      ?continues
      ?opening_on_ledger
      ?(inner = fun (_ : Agent_core.Agent.Advanced.tool_boundary) -> Ok Runtime_agent.Continue)
      ~max_context
      ~prompt_tokens
      ()
  =
  let watch = Keeper_turn_input_limit.rollover_watch () in
  let answered_turns = ref [] in
  let tool =
    Agent_core.Tool.create ~name:"rollover_probe" ~description:"Return one local tool result"
      ~parameters:[]
      (fun _ -> Ok { content = "probe result"; content_blocks = None; _meta = None })
  in
  let result, provider_calls =
    with_counted_tool_call_server ~tool_name:"rollover_probe" ~prompt_tokens
      (fun ~sw ~net ~base_url ->
         let provider_cfg =
           Llm_provider.Provider_config.make
             ~kind:Llm_provider.Provider_config.OpenAI_compat
             ~model_id:"rollover-model" ~base_url ~api_key:"test-key"
             ~request_path:"/chat/completions" ~tool_stream:false ?max_context ()
         in
         let hooks =
           { Agent_core.Hooks.empty with
             after_turn =
               Some
                 (function
                   | Agent_core.Hooks.AfterTurn { turn; response; _ } ->
                     Keeper_turn_input_limit.watch_answered watch
                       ~input_tokens:
                         (Option.map
                            (fun (usage : Agent_core.Types.api_usage) -> usage.input_tokens)
                            response.Agent_core.Types.usage);
                     answered_turns := turn :: !answered_turns;
                     Agent_core.Hooks.Continue
                   | Agent_core.Hooks.AfterRestoredTurn _
                   | Agent_core.Hooks.BeforeTurn _
                   | Agent_core.Hooks.BeforeTurnParams _
                   | Agent_core.Hooks.PreToolUse _
                   | Agent_core.Hooks.PostToolUse _
                   | Agent_core.Hooks.PostToolUseFailure _
                   | Agent_core.Hooks.OnStop _
                   | Agent_core.Hooks.OnError _
                   | Agent_core.Hooks.OnToolError _ -> Agent_core.Hooks.Continue)
           }
         in
         let config =
           Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
             ~name:"rollover-runtime" ~provider_cfg ~system_prompt:"Run the probe."
             ~tools:[ tool ]
         in
         let config = { config with Runtime_agent.hooks = Some hooks } in
         let cooperative_yield_probe =
           rollover_probe ?request_input ?past_input_limit ?continues ?opening_on_ledger
             ~max_context ~watch inner
         in
         Runtime_agent.run_blocks ~sw ~net ~config ?cooperative_yield_probe
           ~execution_capture:(Runtime_agent.execution_capture config)
           [ Agent_core.Types.Text "run the probe" ]
         |> Result.map_error Runtime_agent.run_failure_error)
  in
  result, provider_calls, List.rev !answered_turns
;;

let stop_name (result : (Runtime_agent.run_result, Agent_core.Error.t) result) =
  match result with
  | Ok run -> Masc.Keeper_execution_receipt_types.stop_reason_to_string run.Runtime_agent.stop_reason
  | Error error -> "error: " ^ Agent_core.Error.to_string error
;;

let expect_rolled_over label ~provider_calls_expected ~peak (result, provider_calls, answered_turns) =
  check int (label ^ ": no request after the count passed the limit") provider_calls_expected
    provider_calls;
  match result, List.rev answered_turns with
  | Ok { Runtime_agent.stop_reason =
           Runtime_agent.Rolled_over
             { peak_tokens; input_limit; provider_turn_ordinal; turns_used = _ }
       ; checkpoint
       ; cooperative_boundary
       ; _
       }, last_answered :: _ ->
    check int (label ^ ": the count of the request the boundary follows") peak peak_tokens;
    check int (label ^ ": the declared limit") 400_000 input_limit;
    check int (label ^ ": the provider turn the run yielded at") last_answered provider_turn_ordinal;
    check bool (label ^ ": the rolled-over run keeps its checkpoint") true (Option.is_some checkpoint);
    check bool (label ^ ": the rollover is a cooperative boundary") true
      (Option.is_some cooperative_boundary)
  | Ok _, _ | Error _, _ -> failf "%s: the turn stopped as %s" label (stop_name result)
;;

let expect_completed label ~prompt_tokens (result, provider_calls, (_ : int list)) =
  check int (label ^ ": every tool call is answered") (List.length prompt_tokens + 1) provider_calls;
  match result with
  | Ok { Runtime_agent.stop_reason = Runtime_agent.Completed _; _ } -> ()
  | Ok _ | Error _ -> failf "%s: stopped as %s" label (stop_name result)
;;

let test_a_turn_past_the_input_limit_rolls_over_at_the_tool_boundary () =
  with_exec_fixture ~bind_eio_context:true "rollover_past_limit"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       (match declared_window (Some 400_000) () with
        | Some limit ->
          check int "the declared window is the input limit" 400_000
            (Llm_provider.Input_budget.to_int limit)
        | None -> fail "a declared 400,000 window resolves an input limit");
       expect_rolled_over "380,000 then 401,000" ~provider_calls_expected:2 ~peak:401_000
         (run_under_rollover_probe ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 380_000; Some 401_000 ] ()))
;;

let test_the_rollover_closes_nothing_it_cannot_count () =
  with_exec_fixture ~bind_eio_context:true "rollover_counts_only"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       let completes label ?request_input ?past_input_limit ~max_context prompt_tokens =
         expect_completed label ~prompt_tokens
           (run_under_rollover_probe ?request_input ?past_input_limit ~max_context ~prompt_tokens ())
       in
       completes "a count equal to the limit fits" ~max_context:(Some 400_000)
         [ Some 380_000; Some 400_000 ];
       completes "no usage, no rollover" ~max_context:(Some 400_000) [ Some 380_000; None ];
       completes "no declared window, no rollover" ~max_context:None
         [ Some 380_000; Some 401_000 ];
       completes "a completion review does not roll over"
         ~request_input:(Keeper_turn_continuity.Sessionless Masc.Keeper_request_source.Completion_review) ~max_context:(Some 400_000)
         [ Some 380_000; Some 401_000 ];
       (* A run with no lane continuation has no next turn to hand off to. *)
       completes "a run with no lane continuation does not roll over"
         ~past_input_limit:Keeper_turn_input_limit.Runs_to_size_refusal ~max_context:(Some 400_000)
         [ Some 380_000; Some 401_000 ])
;;

let test_a_deferred_result_at_the_same_boundary_stays_a_wait () =
  with_exec_fixture ~bind_eio_context:true "rollover_inner_first"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       let result, provider_calls, _ =
         run_under_rollover_probe
           ~inner:(fun _ -> Ok (Runtime_agent.Yield Runtime_agent.Durable_stimulus_waiting))
           ~max_context:(Some 400_000) ~prompt_tokens:[ Some 401_000 ] ()
       in
       check int "the wait stops at the first boundary" 1 provider_calls;
       match result with
       | Ok { Runtime_agent.stop_reason = Runtime_agent.Yielded_to_durable_stimulus _; _ } -> ()
       | Ok _ | Error _ ->
         failf "the deferred result at the limit stopped as %s" (stop_name result))
;;

(* R7 and D7. A turn that continues a rolled-over one does not roll over
   again when its opening request read a ledger and still passed the limit.
   Without a ledger at that request, or with an opening request under the
   limit, it rolls over as any turn does; so does a turn with no marker whose
   first request passes the limit. *)
let test_a_continuing_turn_rolls_over_again_only_when_the_size_signal_could_not_run () =
  with_exec_fixture ~bind_eio_context:true "rollover_continuation"
    (fun ~config:_ ~meta:_ ~publication_recovery:_ ~ctx_work:_ ->
       let continues = Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn in
       expect_completed "opened on a ledger past the limit: no second rollover"
         ~prompt_tokens:[ Some 401_000; Some 402_000 ]
         (run_under_rollover_probe ~continues ~opening_on_ledger:true ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 401_000; Some 402_000 ] ());
       expect_rolled_over "opened on a ledger under the limit, then grew past it"
         ~provider_calls_expected:2 ~peak:401_000
         (run_under_rollover_probe ~continues ~opening_on_ledger:true ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 380_000; Some 401_000 ] ());
       expect_rolled_over "opened without a ledger past the limit" ~provider_calls_expected:1
         ~peak:401_000
         (run_under_rollover_probe ~continues ~opening_on_ledger:false ~max_context:(Some 400_000)
            ~prompt_tokens:[ Some 401_000 ] ());
       expect_rolled_over "no marker, first request past the limit" ~provider_calls_expected:1
         ~peak:401_000
         (run_under_rollover_probe ~max_context:(Some 400_000) ~prompt_tokens:[ Some 401_000 ] ()))
;;

(* A boundary an invocation reaches before an answer of its own follows a
   restored response: the count the watch held belongs to another
   invocation, and the boundary closes nothing. *)
let test_a_boundary_before_any_answer_of_its_invocation_closes_nothing () =
  let watch = Keeper_turn_input_limit.rollover_watch () in
  Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 401_000);
  match
    rollover_probe ~max_context:(Some 400_000) ~watch (fun _ -> Ok Runtime_agent.Continue)
  with
  | None -> fail "a heartbeat turn's probe was not wrapped"
  | Some probe ->
    (match
       probe
         { Agent_core.Agent.Advanced.turn = 1
         ; checkpoint_stage = Agent_core.Agent.After_tool_results_appended
         }
     with
     | Ok Runtime_agent.Continue -> ()
     | Ok (Runtime_agent.Yield _) -> fail "a restored response's boundary rolled the turn over"
     | Error error -> fail (Agent_core.Error.to_string error));
    Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 401_000);
    (match
       probe
         { Agent_core.Agent.Advanced.turn = 2
         ; checkpoint_stage = Agent_core.Agent.After_tool_results_appended
         }
     with
     | Ok (Runtime_agent.Yield (Runtime_agent.Input_limit_passed { peak_tokens = 401_000; _ })) ->
       ()
     | Ok (Runtime_agent.Yield _ | Runtime_agent.Continue) | Error _ ->
       fail "the invocation's own answer past the limit did not roll the turn over")
;;

(* #58097: mid-attempt failover onto a binding with a smaller declared context
   window must check the switched binding's input limit and must not let the
   initial runtime's ledger suppress rollover via R7. *)
let test_mid_attempt_failover_uses_active_binding_input_limit () =
  let watch = Keeper_turn_input_limit.rollover_watch () in
  let active_runtime = ref "wide-runtime" in
  let active_window = ref (Some 1_000_000) in
  Keeper_turn_input_limit.watch_invocation_started watch;
  Keeper_turn_input_limit.watch_composed watch ~opens_turn:true ~on_ledger:true;
  match
    Keeper_turn_input_limit.closing_at_input_limit
      ~keeper_name:"rollover-keeper"
      ~runtime_id:"wide-runtime"
      ~active_runtime_id:(fun () -> !active_runtime)
      ~request_input:rollover_history
      ~past_input_limit:Keeper_turn_input_limit.Rolls_over
      ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
      ~input_limit:(fun () -> declared_window !active_window ())
      ~watch
      (Some (fun _ -> Ok Runtime_agent.Continue))
  with
  | None -> fail "rollover probe was not wrapped"
  | Some probe ->
    let boundary =
      { Agent_core.Agent.Advanced.turn = 1
      ; checkpoint_stage = Agent_core.Agent.After_tool_results_appended
      }
    in
    Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 442_312);
    (match probe boundary with
     | Ok Runtime_agent.Continue -> ()
     | Ok (Runtime_agent.Yield _) -> fail "442,312 fits inside the initial 1,000,000 window"
     | Error error -> fail (Agent_core.Error.to_string error));
    active_runtime := "glm-runtime";
    active_window := Some 400_000;
    Keeper_turn_input_limit.watch_answered watch ~input_tokens:(Some 442_312);
    (match probe { boundary with turn = 2 } with
     | Ok
         (Runtime_agent.Yield
            (Runtime_agent.Input_limit_passed
               { peak_tokens = 442_312; input_limit = 400_000 })) -> ()
     | Ok (Runtime_agent.Yield _ | Runtime_agent.Continue) | Error _ ->
       fail "switching mid-attempt onto a 400,000 binding must roll over at 442,312")
;;

(* #58097: a direct continuation resuming a closed checkpoint that rolled over
   on its first tool round sees the same [turn_boundary] on Turn 2, yet its
   opening request must still count as opening the turn so [past_max_context]
   shrinks the carried window and [watch_composed] arms R7. *)
let test_opens_turn_for_request_handles_equal_boundary_after_rollover () =
  let module Ledger = Masc.Keeper_model_input_ledger in
  let request : Ledger.request =
    { prefix_digest = "prefix"
    ; first_atom = 0
    ; atom_count = 3
    ; ends = Ledger.Carried_atoms { front_digest = "d0"; end_digest = "d2" }
    ; tail_bytes = 0
    ; turn_context = true
    ; turn_boundary = Some 2
    ; finished_turn = Ledger.Carried_whole
    ; demote_before = 0
    ; working_state = None
    }
  in
  let digest_at = function
    | 0 -> Some "d0"
    | 1 -> Some "d1"
    | 2 -> Some "d2"
    | _ -> None
  in
  let ledger =
    (Ledger.observe ~digest_at None request
       (Ledger.usage_of_counts ~input_tokens:442_312 ~cache_read_input_tokens:None))
      .Ledger.ledger
  in
  check bool "equal boundary without rollover does not open a turn" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.No_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:true ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "equal boundary opens the first request after a rollover" true
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:true ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "later composition in the same attempt does not reopen the turn" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:false ~turn_context:true ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "post-tool request without turn context does not open a turn" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:false ~turn_boundary:(Some 2)
       (Some ledger));
  check bool "advanced boundary opens a turn without rollover marker" true
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.No_rolled_over_turn
       ~first_composition_in_attempt:false ~turn_context:true ~turn_boundary:(Some 3)
       (Some ledger));
  check bool "no ledger follows turn_context when true" true
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.No_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:true ~turn_boundary:(Some 2)
       None);
  check bool "no ledger follows turn_context when false" false
    (Keeper_carried_range.opens_turn_for_request
       ~continues:Masc.Keeper_turn_log_store.Continues_a_rolled_over_turn
       ~first_composition_in_attempt:true ~turn_context:false ~turn_boundary:(Some 2)
       None)
;;

(* A Gate deferral parks the search and the turn keeps going: the model gets
   the deferred tool result and answers in the same turn. The parked call is
   replayed by the host once the approval resolves. *)
let test_deferred_web_search_keeps_the_turn_going () =
  with_exec_fixture
    ~bind_eio_context:true
    "deferred_web_search_yield"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       (match
          Masc.Keeper_gate_mode.set
            config
            ~actor:"test"
            Masc.Keeper_gate_mode.Manual
        with
        | Ok _ -> ()
        | Error detail -> fail ("failed to select Manual Gate mode: " ^ detail));
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let runtime_result, provider_call_count =
         with_openai_tool_call_server
           ~second_response:
             (Yojson.Safe.to_string
                (`Assoc
                    [ "id", `String "deferred-effect-followup"
                    ; "object", `String "chat.completion"
                    ; "created", `Int 0
                    ; "model", `String "deferred-effect-model"
                    ; ( "choices"
                      , `List
                          [ `Assoc
                              [ "index", `Int 0
                              ; ( "message"
                                , `Assoc
                                    [ "role", `String "assistant"
                                    ; ( "content"
                                      , `String "search parked; continuing" )
                                    ] )
                              ; "finish_reason", `String "stop"
                              ] ] )
                    ; ( "usage"
                      , `Assoc
                          [ "prompt_tokens", `Int 1
                          ; "completion_tokens", `Int 1
                          ; "total_tokens", `Int 2
                          ] )
                    ]))
           ~tool_name:"WebSearch"
           ~tool_input:
             (`Assoc [ "query", `String "hourly scheduled search" ])
         @@ fun ~sw ~net ~base_url ->
         let provider_cfg =
           Llm_provider.Provider_config.make
             ~kind:Llm_provider.Provider_config.OpenAI_compat
             ~model_id:"deferred-effect-model"
             ~base_url
             ~api_key:"test-key"
             ~request_path:"/chat/completions"
             ~tool_stream:false
             ()
         in
         let runtime_config =
           Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
             ~name:"deferred-effect-runtime"
             ~provider_cfg
             ~system_prompt:"Search for the requested tool."
             ~tools:bundle.tools
         in
         Runtime_agent.run_blocks
           ~sw
           ~net
           ~config:runtime_config
           ~cooperative_yield_probe:(fun _boundary ->
             Masc.Keeper_agent_run.terminal_effect_boundary_decision
               (bundle.terminal_effect_state ()))
           ~execution_capture:(Runtime_agent.execution_capture runtime_config)
           [ Agent_core.Types.Text "search for the tool" ]
         |> Result.map_error Runtime_agent.run_failure_error
       in
       check int
         "the turn continued past the parked effect"
         2
         provider_call_count;
       (match
          Masc.Keeper_approval_queue.list_pending_entries_for_workspace
            ~base_path:config.base_path
        with
        | Ok [ { tool_name = "network_read"; _ } ] -> ()
        | Ok entries ->
          failf
            "deferred WebSearch produced %d unexpected approval rows"
            (List.length entries)
        | Error error ->
          fail
            (Masc.Keeper_approval_queue_result.storage_error_to_string error));
       (match runtime_result with
        | Ok { Runtime_agent.stop_reason = Runtime_agent.Completed _; cooperative_boundary; _ } ->
          check bool "parked call does not invent a cooperative yield" true
            (Option.is_none cooperative_boundary)
        | Ok result ->
          failf
            "parked effect returned stop_reason=%s"
            (Masc.Keeper_execution_receipt_types.stop_reason_to_string
               result.Runtime_agent.stop_reason)
        | Error error ->
          failf
            "parked effect failed instead of continuing: %s"
            (Agent_core.Error.to_string error));
       match bundle.terminal_effect_state () with
       | Masc.Keeper_tools_agent_core.External_effect_deferred -> ()
       | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
         fail "Gate deferred effect became a generic tool defer"
       | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
         fail "deferred effect was not observed at the tool boundary"
       | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
         fail "deferred effect became terminal completion"
       | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
         fail "deferred effect became terminal failure")
;;

let test_surface_post_append_failure_does_not_complete_terminal_effect () =
  with_exec_fixture
    ~bind_eio_context:true
    "surface_post_append_failure"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let chat_path =
         Filename.concat
           (Filename.concat
              (Common.masc_dir_from_base_path ~base_path:config.base_path)
              "keeper_chat")
           (meta.name ^ ".jsonl")
       in
       mkdir_p (Filename.dirname chat_path);
       Unix.mkdir chat_path 0o755;
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let surface_post =
         match find_tool_by_name bundle.tools "keeper_surface_post" with
         | Some tool -> tool
         | None -> fail "keeper_surface_post missing from Keeper tool bundle"
       in
       let chat_broadcast_count = ref 0 in
       let subscriber_id = "surface-post-append-failure" in
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun (ev : Masc.Sse.external_event) ->
            let event = ev.Masc.Sse.ext_frame in
           if String_util.contains_substring event "\"type\":\"keeper_chat_appended\""
           then incr chat_broadcast_count)
         ();
       Fun.protect
         ~finally:(fun () -> Masc.Sse.unsubscribe_external subscriber_id)
         (fun () ->
            let result =
              Agent_core.Tool.execute
                surface_post
                (`Assoc
                   [ "surface", `String "dashboard"
                   ; "content", `String "must remain undelivered"
                   ])
            in
            (match result with
             | Error error ->
               check bool
                 "append failure is an Agent Core runtime error"
                 true
                 (error.Agent_core.Types.error_class
                  = Some Agent_core.Types.Unknown);
               let error_detail =
                 Yojson.Safe.Util.
                   (parse_json error.Agent_core.Types.message
                    |> member "error"
                    |> to_string)
               in
               check bool
                 "raw append failure retains the exact full chat target"
                 true
                 (String_util.contains_substring error_detail chat_path);
               (* The diagnostic above keeps the coordinate, so the redaction
                  that guards what leaves the workspace has to still bite on an
                  absolute path token: that is the half this change must not
                  weaken. *)
               check bool
                 "an absolute server path token is still redacted"
                 true
                 (String_util.contains_substring
                    (Keeper_request_failure.sanitize_person_text
                       ("durable append failed argument=\"" ^ chat_path ^ "\""))
                    "[REDACTED_PATH]")
             | Ok _ -> fail "durable dashboard append failure became Completed");
            check int
              "failed append emits no keeper chat broadcast"
              0
              !chat_broadcast_count;
            let terminal_state = bundle.terminal_effect_state () in
            (match terminal_state with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool
                 "terminal failure retains the runtime failure class"
                 true
                 (failure.failure_class = Tool_result.Runtime_failure);
               check bool
                 "terminal failure retains unknown effect outcome"
                 true
                 (failure.effect_disposition
                  = Tool_result.Effect_outcome_unknown);
               check bool
                 "terminal failure retains the exact full chat target"
                 true
                 (match failure.detail with
                  | Keeper_terminal_effect_detail.Tool_failed { message; _ } ->
                    String_util.contains_substring message chat_path
                  | _ -> false)
             | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
               fail "failed surface delivery left the terminal effect open"
             | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
               fail "failed surface delivery became a generic defer"
             | Masc.Keeper_tools_agent_core.External_effect_deferred ->
               fail "failed surface delivery became an external defer"
       | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
               fail "failed surface delivery set terminal completion");
            let first_terminal_failure =
              match terminal_state with
              | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure -> failure
              | Masc.Keeper_tools_agent_core.Terminal_effect_open
              | Masc.Keeper_tools_agent_core.Deferred_tool_result
              | Masc.Keeper_tools_agent_core.External_effect_deferred
             | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
                fail "failed surface delivery lost its terminal failure"
            in
            Unix.rmdir chat_path;
            (match
               Agent_core.Tool.execute
                 surface_post
                 (`Assoc
                    [ "surface", `String "dashboard"
                    ; "content", `String "later successful delivery"
                    ])
             with
             | Ok _ -> ()
             | Error error ->
               failf
                 "later successful terminal call failed: %s"
                 error.Agent_core.Types.message);
            (match bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool
                 "first terminal failure is not overwritten"
                 true
                 (failure = first_terminal_failure)
             | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
               fail "later success reopened the failed terminal effect"
             | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
               fail "later success changed failure into a generic defer"
             | Masc.Keeper_tools_agent_core.External_effect_deferred ->
               fail "later success changed failure into an external defer"
             | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
               fail "later success overwrote the failed terminal effect");
            Unix.unlink chat_path;
            Unix.mkdir chat_path 0o755;
            let runtime_bundle =
              Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
                ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
                ~config
                ~meta
                ~publication_recovery
                ~ctx_snapshot:ctx_work
                ()
            in
            let broadcasts_before_runtime_failure = !chat_broadcast_count in
            let runtime_error, provider_call_count =
              with_openai_tool_call_server
                ~tool_name:"keeper_surface_post"
                ~tool_input:
                  (`Assoc
                     [ "surface", `String "dashboard"
                     ; "content", `String "must remain undelivered"
                     ])
              @@ fun ~sw ~net ~base_url ->
              let provider_cfg =
                Llm_provider.Provider_config.make
                  ~kind:Llm_provider.Provider_config.OpenAI_compat
                  ~model_id:"surface-post-failure-model"
                  ~base_url
                  ~api_key:"test-key"
                  ~request_path:"/chat/completions"
                  ~tool_stream:false
                  ()
              in
              let runtime_config =
                Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
                  ~name:"surface-post-failure-runtime"
                  ~provider_cfg
                  ~system_prompt:"Deliver the requested dashboard reply."
                  ~tools:runtime_bundle.tools
              in
              match
                Runtime_agent.run_blocks
                  ~sw
                  ~net
                  ~config:runtime_config
                  ~cooperative_yield_probe:(fun _boundary ->
                    Masc.Keeper_agent_run.terminal_effect_boundary_decision
                      (runtime_bundle.terminal_effect_state ()))
                  ~execution_capture:(Runtime_agent.execution_capture runtime_config)
                  [ Agent_core.Types.Text "deliver the dashboard reply" ]
                |> Result.map_error Runtime_agent.run_failure_error
              with
              | Error error -> error
              | Ok _ -> fail "terminal failure reached ordinary provider completion"
            in
            check int
              "terminal failure makes exactly one provider call"
              1
              provider_call_count;
            (match
               Keeper_internal_error.classify_masc_internal_error runtime_error
             with
             | Some
                 (Keeper_internal_error.Terminal_effect_failed
                    { failure_class = Tool_result.Runtime_failure
                    ; effect_disposition = Tool_result.Effect_outcome_unknown
                    ; detail =
                        Keeper_terminal_effect_detail.Agent_core_terminal_effect { detail }
                    }) ->
               (* The provider loop fails the terminal tool inside Agent Core
                  before the boundary probe runs, so the runtime error carries
                  Agent Core's detail rather than the bundle's own. *)
               check bool
                 "Runtime_agent error retains the exact full chat target"
                 true
                 (String_util.contains_substring detail chat_path)
             | Some other ->
               failf
                 "Runtime_agent returned %s instead of an Agent Core terminal effect failure"
                 (match Keeper_internal_error.summary_of_masc_internal_error other with
                  | Some summary -> summary
                  | None -> Keeper_internal_error.kind_of_masc_internal_error other)
             | None -> fail "Runtime_agent flattened the typed terminal failure");
            (* The run's error keeps Agent Core's effect disposition and takes
               the bundle's class and detail, which name the tool's own
               failure rather than its result text. *)
            (match
               Keeper_internal_error.classify_masc_internal_error
                 (Masc.Keeper_agent_run.terminal_effect_failure_error
                    runtime_error
                    (runtime_bundle.terminal_effect_state ()))
             with
             | Some
                 (Keeper_internal_error.Terminal_effect_failed
                    { failure_class = Tool_result.Runtime_failure
                    ; effect_disposition = Tool_result.Effect_outcome_unknown
                    ; detail = Keeper_terminal_effect_detail.Tool_failed { message; _ }
                    }) ->
               check bool
                 "the run error's typed detail retains the exact full chat target"
                 true
                 (String_util.contains_substring message chat_path)
             | Some other ->
               failf
                 "the run error became %s instead of the bundle's typed terminal failure"
                 (match Keeper_internal_error.summary_of_masc_internal_error other with
                  | Some summary -> summary
                  | None -> Keeper_internal_error.kind_of_masc_internal_error other)
             | None -> fail "the run error lost its terminal failure");
            (match runtime_bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool
                 "runtime terminal state retains Runtime_failure"
                 true
                 (failure.failure_class = Tool_result.Runtime_failure);
               check bool
                 "runtime terminal state retains unknown effect outcome"
                 true
                 (failure.effect_disposition
                  = Tool_result.Effect_outcome_unknown);
               check bool
                 "runtime terminal state retains the exact full chat target"
                 true
                 (match failure.detail with
                  | Keeper_terminal_effect_detail.Tool_failed { message; _ } ->
                    String_util.contains_substring message chat_path
                  | _ -> false)
             | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
               fail "runtime terminal failure was not recorded"
             | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
               fail "runtime terminal failure became a generic defer"
             | Masc.Keeper_tools_agent_core.External_effect_deferred ->
               fail "runtime terminal failure became an external defer"
             | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
               fail "runtime terminal failure became completion");
            check int
              "runtime failure emits no keeper chat broadcast"
              broadcasts_before_runtime_failure
              !chat_broadcast_count;
            let exact_route =
              Keeper_runtime_failure_route.route_of_error
                ~boundary:Keeper_runtime_failure_route.Agent_core_execution
                runtime_error
            in
             (match exact_route with
             | Keeper_runtime_failure_route.Exhausted_visible_alive
                 { terminal =
                     Keeper_runtime_failure_route.Terminal_effect_runtime_failure } ->
               ()
             | _ -> fail "typed terminal failure did not reach its exact route");
            let transient_terminal_error =
              Keeper_internal_error.core_error_of_masc_internal_error
                (Keeper_internal_error.Terminal_effect_failed
                   { failure_class = Tool_result.Dependency_unavailable
                   ; effect_disposition = Tool_result.Effect_outcome_unknown
                   ; detail =
                       Keeper_terminal_effect_detail.Tool_failed
                         { internal_tool_name = "keeper_surface_post"
                         ; message = "unknown transient terminal effect"
                         }
                   })
            in
            (match
               Keeper_runtime_failure_route.route_of_error
                 ~boundary:Keeper_runtime_failure_route.Agent_core_execution
                 transient_terminal_error
             with
             | Keeper_runtime_failure_route.Exhausted_visible_alive
                 { terminal =
                     Keeper_runtime_failure_route.Terminal_effect_dependency_unavailable } ->
               ()
             | Keeper_runtime_failure_route.Retry_after_observed _ ->
               fail "unknown transient terminal effect was requeued"
             | _ -> fail "unknown transient terminal effect lost its exact route");
            (* A settlement assertion used to close this case: a failed
               terminal delivery must not Ack the source lease. #25969 replaced
               claim/settle with peek/ack, so nothing computes a settlement and
               "do not acknowledge" is expressed by not calling [ack_pending].
               The exact-route assertions above still cover the classification
               this case exists for. See #25980. *)
            ()))
;;

let composition_descriptor name =
  Masc.Keeper_tool_descriptor.all_descriptors ()
  |> List.find_opt (fun descriptor ->
    Masc.Keeper_tool_descriptor.keeper_model_names descriptor
    |> List.exists (String.equal name))
  |> function
  | Some descriptor -> descriptor
  | None -> fail ("composition descriptor missing: " ^ name)
;;

let composition_invocation_at ~turn ~completion =
  Agent_core.Tool_contract.Invocation.create
    ~tool_use_id:"composition-parent"
    ~turn
    ~schedule:
      { Agent_core.Tool_contract.planned_index = 0
      ; batch_index = 0
      ; batch_size = 1
      ; execution_mode = Agent_core.Tool_contract.Serial
      }
    ~completion
;;

let composition_invocation = composition_invocation_at ~turn:7

let test_frozen_surface_lists_and_searches_operator_only_tool () =
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let list_result =
    Masc.Keeper_tool_in_process_runtime.handle_tools_list
      ~capability_surface
      ~args:(`Assoc [])
      ()
  in
  check bool "complete inventory list completes" true
    (list_result.disposition = Tool_result.Completed ());
  let inventory = parse_json list_result.raw_output in
  let tool_names_filed_under availability =
    match Yojson.Safe.Util.(inventory |> member "tools" |> member availability) with
    | `Null -> []
    | `List rows ->
      List.map (fun row -> Yojson.Safe.Util.(row |> member "name" |> to_string)) rows
    | _ -> fail ("keeper_tools_list filed " ^ availability ^ " as a non-list")
  in
  check bool "operator-only Tool is listed under its availability" true
    (List.mem "masc_keeper_up" (tool_names_filed_under "not_model_invocable"));
  check bool "operator-only Tool is not listed as active" false
    (List.mem "masc_keeper_up" (tool_names_filed_under "active"));
  let search_result =
    Masc.Keeper_tool_in_process_runtime.handle_capability_search
      ~capability_surface
      ~args:(`Assoc [ "query", `String "masc_keeper_up" ])
      ()
  in
  check bool "operator-only inventory search completes" true
    (search_result.disposition = Tool_result.Completed ());
  let matches =
    match search_result.data with
    | Some data -> Yojson.Safe.Util.(data |> member "matches" |> to_list)
    | None -> fail "operator-only inventory search omitted typed data"
  in
  let found =
    List.exists
      (fun row ->
         let capability =
           Yojson.Safe.Util.(row |> member "candidate" |> member "capability")
         in
         String.equal
           "masc_keeper_up"
           Yojson.Safe.Util.(capability |> member "internal_name" |> to_string)
         && String.equal
              "not_model_invocable"
              Yojson.Safe.Util.(capability |> member "availability" |> to_string))
      matches
  in
  check bool "operator-only Tool search retains typed availability" true found
;;

let execution_data_exn label (result : KET.executed_tool_result) =
  match result.data with
  | Some data -> data
  | None -> fail (label ^ " omitted typed execution data")
;;

let check_frozen_surface_rejection label (result : KET.executed_tool_result) =
  check string (label ^ " outcome") "failure" (outcome_label result.disposition);
  check bool
    (label ^ " is a policy rejection")
    true
    (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
  check bool
    (label ^ " is proven pre-effect")
    true
    (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
  let data = execution_data_exn label result in
  check string
    (label ^ " typed error")
    "tool_outside_frozen_capability_surface"
    Yojson.Safe.Util.(data |> member "error" |> to_string)
;;

(* A surface with no deny and a sandbox that runs every Tool holds every
   model-visible descriptor. What it still does not hold is a name registered
   only in [Tool_dispatch] with no descriptor behind it, which is what this
   covers; a denied or sandbox-refused Tool is covered below. *)
let test_frozen_surface_direct_dispatch_rejects_registered_only_tool () =
  with_exec_fixture "frozen-surface-direct-excluded"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  register_registered_dispatch_probe ();
  let registered_result =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name:registered_dispatch_probe_tool
      ~input:(`Assoc [])
      ()
  in
  check_frozen_surface_rejection
    "registered-only fallback"
    registered_result;
  check string "a name with no inventory row reads outside the surface"
    "outside_tool_surface"
    Yojson.Safe.Util.(
      execution_data_exn "registered-only fallback" registered_result
      |> member "availability"
      |> to_string)
;;

(* MASC tools are off when the surface was frozen without them or when the
   Keeper's meta sets masc_tools_enabled to false (e.g. person Keepers). Either
   way dispatch fails closed with a masc_tools_disabled Policy_rejection before
   any execution effect. *)
let masc_surface ~detail masc_tools =
  Masc.Keeper_capability_surface.create_with_policy
    ~masc_tools
    ~tool_deny:[]
    ~skill_names:None
    ~global_skill_catalog:Masc.Keeper_skill_catalog.empty
    ~skill_inventory:
      (Masc.Keeper_skill_inventory.of_snapshot
         (Skill_catalog_snapshot.config_unreadable ~detail))
;;

(* A turn with the Board reads runs those and refuses every other name before
   any effect, a Board write included. *)
let test_board_reads_surface_runs_reads_only () =
  with_exec_fixture "board-reads-surface"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface =
    masc_surface ~detail:"Board_reads test snapshot" Masc.Keeper_masc_tools.Board_reads
  in
  let call name input =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name
      ~input
      ()
  in
  let listed = call "masc_board_list" (`Assoc []) in
  check string "the Board list runs" "success" (outcome_label listed.disposition);
  List.iter
    (fun name ->
       let refused = call name (`Assoc []) in
       check_frozen_surface_rejection name refused;
       check bool (name ^ " is proven pre-effect") true
         (refused.failure_effect_disposition = Tool_result.Proven_pre_effect))
    [ "masc_board_comment"; "masc_board_post"; "keeper_lane_status" ];
  let module M = Masc.Keeper_masc_tools in
  check bool "a wider surface than the Keeper may have runs nothing" false
    (M.covers ~keeper:M.Board_reads ~surface:M.Full);
  check bool "nor does any surface once the Keeper may have none" false
    (M.covers ~keeper:M.No_tools ~surface:M.Board_reads)
;;

let test_long_board_answer_is_cut_inline () =
  let maximum_bytes = 400 in
  let cut raw =
    (Masc.Keeper_tool_board_runtime.For_testing.cut_to_inline
       ~result_projection:(Tool_output.Inline_up_to { maximum_bytes })
       (KTE.success raw)).raw_output
  in
  check string "an answer that fits is untouched" "short" (cut "short");
  let whole = String.concat "" (List.init 400 (fun _ -> "가")) in
  let shown = cut whole in
  check bool "a longer one fits the ceiling" true (String.length shown <= maximum_bytes);
  check bool "it is still UTF-8" true (String.is_valid_utf_8 shown);
  check bool "it says how long the whole is" true
    (String_util.contains_substring shown "the whole answer is 1200 bytes")
;;

let test_masc_tools_disabled_rejects_dispatch () =
  with_exec_fixture "masc-tools-disabled"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let disabled_surface =
    masc_surface ~detail:"No_tools test snapshot" Masc.Keeper_masc_tools.No_tools
  in
  check bool "disabled surface has no MASC tool" false
    (Masc.Keeper_masc_tools.any (Masc.Keeper_capability_surface.masc_tools disabled_surface));
  check int "disabled surface exposes zero descriptors" 0
    (List.length (Masc.Keeper_capability_surface.descriptors disabled_surface));
  let check_disabled label (result : KET.executed_tool_result) =
    check string (label ^ " outcome") "failure" (outcome_label result.disposition);
    check bool (label ^ " is policy rejection") true
      (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
    check bool (label ^ " is proven pre-effect") true
      (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
    let data = execution_data_exn label result in
    check string (label ^ " error") "masc_tools_disabled"
      Yojson.Safe.Util.(data |> member "error" |> to_string)
  in
  check_disabled "frozen call"
    (KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
       ~release_post:no_answer_cable
       ~capability_surface:disabled_surface
       ~config
       ~meta
       ~publication_recovery
       ~ctx_work
       ~name:"keeper_lane_status"
       ~input:(`Assoc [])
       ());
  check_disabled "frozen descriptor"
    (KET.execute_keeper_tool_descriptor_for_capability_surface_with_outcome ~principal:None
       ~release_post:no_answer_cable
       ~capability_surface:disabled_surface
       ~config
       ~meta
       ~publication_recovery
       ~ctx_work
       ~descriptor:(composition_descriptor "keeper_lane_status")
       ~input:(`Assoc [])
       ());
  let disabled_meta = { meta with masc_tools_enabled = Some false } in
  check_disabled "meta-disabled call"
    (execute_call_on_full_surface
       ~config
       ~meta:disabled_meta
       ~publication_recovery
       ~ctx_work
       ~name:"keeper_lane_status"
       ~input:(`Assoc [])
       ())
;;

(* A Tool the profile denies keeps an inventory row, and calling it by name
   answers with that row's reason, the same words [keeper_tools_list] shows for
   it. *)
let test_frozen_surface_rejection_names_the_inventory_reason () =
  with_exec_fixture "frozen-surface-rejection-reason"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let call ~capability_surface name =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name
      ~input:(`Assoc [])
      ()
  in
  let denied =
    call
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ~tool_deny:[ "keeper_lane_status" ] ())
      "keeper_lane_status"
  in
  check_frozen_surface_rejection "denied Tool" denied;
  check string "a denied call names the deny" "denied_by_profile"
    Yojson.Safe.Util.(
      execution_data_exn "denied Tool" denied |> member "availability" |> to_string)
;;

(* The name entry resolves a call name by the names the model is offered. A
   model-visible tool that is not one of the public Execute/Read/Edit names is
   checked against its declared schema before its handler can run. *)
let test_name_entry_checks_an_internal_model_name () =
  with_exec_fixture ~always_allow:true "name-entry-internal-name"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let result =
         execute_call_on_full_surface
           ~config
           ~meta
           ~publication_recovery
           ~ctx_work
           ~name:"keeper_tasks_list"
           ~input:(`Assoc [ "task_ids", `String "task-1" ])
           ()
       in
       check bool "the wrong-typed key is a policy rejection" true
         (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
       let data = execution_data_exn "keeper_tasks_list" result in
       let open Yojson.Safe.Util in
       check string "the refusal comes from input validation"
         "agent_core_tool_middleware"
         (data |> member "validation" |> to_string);
       check string "the reason is the argument type" "invalid_args"
         (data |> member "reason" |> to_string);
       check bool "the handler did not run, so no task rows came back" true
         (data |> member "snapshot" = `Null))

(* A name that belongs to a descriptor but is not what the model sees: the
   internal name behind a public one, an operator-only name and a transport
   alias. The surface holds none of them as a model name, so the entry refuses
   each before any handler runs. *)
let test_name_entry_refuses_names_the_model_never_sees () =
  with_exec_fixture ~always_allow:true "name-entry-not-shown"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       List.iter
         (fun name ->
            let result =
              execute_call_on_full_surface
                ~config
                ~meta
                ~publication_recovery
                ~ctx_work
                ~name
                ~input:(`Assoc [])
                ()
            in
            check_frozen_surface_rejection name result;
            check string (name ^ " names the tool") name
              Yojson.Safe.Util.(
                execution_data_exn name result |> member "tool" |> to_string))
         [ "tool_read_file"; "masc_status"; "masc_tasks" ])

let validation_passes ~tool =
  List.fold_left
    (fun total reason ->
       total
       +. Masc.Otel_metric_store.metric_value_or_zero
            Masc.Otel_metric_store.metric_tool_input_validation
            ~labels:[ "tool", tool; "result", "pass"; "reason", reason ]
            ())
    0.0
    [ "valid"; "normalized"; "empty_schema"; "external_schema_subset" ]

let check_one_more_validation_pass ~tool ~before =
  check (float 0.0001)
    (tool ^ " input is checked once per call")
    (before +. 1.0)
    (validation_passes ~tool)

let test_name_entry_checks_a_call_once () =
  with_exec_fixture ~always_allow:true "name-entry-checks-once"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let before = validation_passes ~tool:"keeper_tasks_list" in
       ignore
         (execute_call_on_full_surface
            ~config
            ~meta
            ~publication_recovery
            ~ctx_work
            ~name:"keeper_tasks_list"
            ~input:(`Assoc [])
            ());
       check_one_more_validation_pass ~tool:"keeper_tasks_list" ~before)

let test_bundle_checks_a_call_once () =
  with_exec_fixture
    ~require_sandbox:true
    ~always_allow:true
    ~bind_eio_context:true
    "bundle-checks-once"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let path = playground_file ~config ~meta "checked-once.txt" in
       let file_text = "one check" in
       write_file path file_text;
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ()
       in
       Fun.protect ~finally:bundle.cleanup @@ fun () ->
       let read =
         match find_tool_by_name bundle.tools "Read" with
         | Some tool -> tool
         | None -> fail "Read missing from the bundle"
       in
       let before = validation_passes ~tool:"tool_read_file" in
       (match Agent_core.Tool.execute read (`Assoc [ "file_path", `String path ]) with
        | Ok output ->
          check bool "the Read call returns the file" true
            (String_util.contains_substring output.Agent_core.Types.content file_text)
        | Error error ->
          failf "the Read call failed: %s" error.Agent_core.Types.message);
       check_one_more_validation_pass ~tool:"tool_read_file" ~before)

let test_frozen_surface_direct_dispatch_accepts_included_exact_descriptor () =
  with_exec_fixture "frozen-surface-direct-included"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let descriptor = composition_descriptor "keeper_lane_status" in
  let result =
    KET.execute_keeper_tool_descriptor_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~descriptor
      ~input:(`Assoc [])
      ()
  in
  check string "included descriptor completes" "success"
    (outcome_label result.disposition);
  let name_result =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name:"keeper_lane_status"
      ~input:(`Assoc [])
      ()
  in
  check string "included exposed name completes" "success"
    (outcome_label name_result.disposition)
;;

(* Direct descriptor dispatch takes the descriptor object from its caller, so
   a copy that keeps a registered id can present fields the surface does not
   hold. The surface refuses it. *)
let test_frozen_surface_rejects_same_id_counterfeit_descriptor () =
  with_exec_fixture "frozen-surface-counterfeit-descriptor"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let canonical = composition_descriptor "keeper_lane_status" in
  let counterfeit =
    { canonical with description = canonical.description ^ " (counterfeit)" }
  in
  check string "counterfeit retains the registered id" canonical.id counterfeit.id;
  check bool "counterfeit is not canonical" false (counterfeit == canonical);
  let result =
    KET.execute_keeper_tool_descriptor_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~descriptor:counterfeit
      ~input:(`Assoc [])
      ()
  in
  check_frozen_surface_rejection "counterfeit descriptor" result
;;

let test_frozen_surface_production_bundle_executes_public_read () =
  with_exec_fixture ~require_sandbox:true "frozen-surface-production-read"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let playground = KES.keeper_default_write_root ~config ~meta in
  let relative_path = "frozen-bundle-read.txt" in
  let expected_content = "canonical frozen bundle content\n" in
  mkdir_p playground;
  write_file (Filename.concat playground relative_path) expected_content;
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  let bundle =
    Masc.Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface ~principal:None
      ~release_post:no_answer_cable
      ~config
      ~meta
      ~publication_recovery
      ~ctx_snapshot:ctx_work
      ~capability_surface
      () |> Result.get_ok
  in
  Fun.protect
    ~finally:bundle.cleanup
    (fun () ->
       let read_tool =
         match find_tool_by_name bundle.tools "Read" with
         | Some tool -> tool
         | None -> fail "production capability bundle omitted public Read"
       in
       match
         Agent_core.Tool.execute
           read_tool
           (`Assoc [ "file_path", `String relative_path; "limit", `Int 4096 ])
       with
       | Error error ->
         failf
           "production capability bundle Read failed: %s"
           error.Agent_core.Types.message
       | Ok output ->
         let payload = parse_json output.content in
         check string
           "production capability bundle returns fixture content"
           expected_content
           Yojson.Safe.Util.(payload |> member "content" |> to_string))
;;

let test_frozen_surface_name_dispatch_rejects_non_exposed_alias () =
  with_exec_fixture "frozen-surface-name-alias"
  @@ fun ~config ~meta ~publication_recovery ~ctx_work ->
  let capability_surface = Masc_test_deps.keeper_capability_surface () in
  check bool
    "Read descriptor is active in the fixture"
    true
    (Masc.Keeper_capability_surface.descriptors capability_surface
     |> List.exists (fun descriptor ->
       Masc.Keeper_tool_descriptor.keeper_model_names descriptor
       |> List.exists (String.equal "Read")));
  let result =
    KET.execute_keeper_tool_call_for_capability_surface_with_outcome ~principal:None
      ~release_post:no_answer_cable
      ~capability_surface
      ~config
      ~meta
      ~publication_recovery
      ~ctx_work
      ~name:"tool_read_file"
      ~input:(`Assoc [ "path", `String "outside.txt" ])
      ()
  in
  check_frozen_surface_rejection "non-exposed internal alias" result
;;

let test_tools_search_error_reaches_agent_core_as_typed_payload () =
  with_exec_fixture
    "tools-search-agent-core-error"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let tools =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tools
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let tool =
         match find_tool_by_name tools "keeper_capability_search" with
         | Some tool -> tool
         | None -> fail "keeper_capability_search is absent from Agent Core bundle"
       in
       let reject input =
         match
           Agent_core.Tool.execute
             ~invocation:
               (composition_invocation
                  ~completion:Agent_core.Tool_contract.Continue_after_success)
             tool
             input
         with
         | Ok _ -> fail "invalid capability search unexpectedly completed"
         | Error error ->
           check
             (option bool)
             "policy rejection remains deterministic"
             (Some true)
             (Option.map
                (fun class_ -> class_ = Agent_core.Types.Deterministic)
                error.Agent_core.Types.error_class);
           parse_json error.Agent_core.Types.message
           |> Yojson.Safe.Util.member "masc.payload"
       in
       let empty = reject (`Assoc [ "query", `String "  " ]) in
       check string
         "Agent Core receives the typed search error kind"
         "empty_query"
         Yojson.Safe.Util.(empty |> member "error" |> member "kind" |> to_string);
       let wrong_type = reject (`Assoc [ "query", `Int 3 ]) in
       check string
         "descriptor validation reaches Agent Core as typed data"
         "invalid_args"
         Yojson.Safe.Util.(wrong_type |> member "reason" |> to_string))
;;


let test_direct_execute_artifact_manifest_survives_maintenance () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "direct-shell-ir-artifact"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let execute =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tools
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
         |> List.find_opt (fun (tool : Agent_core.Tool.t) ->
           String.equal tool.schema.name "Execute")
         |> function
         | Some tool -> tool
         | None -> fail "direct Execute tool is absent"
       in
       let oversized =
         String.make (Masc.Tool_bridge.default_externalize_threshold_bytes + 1) 'd'
       in
       let output =
         match
           Agent_core.Tool.execute
             ~invocation:
               (composition_invocation
                  ~completion:Agent_core.Tool_contract.Continue_after_success)
             execute
             (`Assoc [ "argv", `List [ `String "printf"; `String oversized ] ])
         with
         | Ok output -> output.Agent_core.Types.content
         | Error error -> fail error.Agent_core.Types.message
       in
       (* The output is over the lane's ceiling, so the payload holds three
          artifact references instead of the text. That payload is small and
          reaches the model beside its manifest's reference. *)
       let manifest_ref =
         match Tool_output.decode_structured_reference output with
         | Tool_output.Result_envelope_manifest reference -> reference
         | Tool_output.No_structured_reference
         | Tool_output.Structured_handle _
         | Tool_output.Invalid_structured_handle _
         | Tool_output.Invalid_result_envelope_manifest _ ->
           fail "direct Execute did not send its artifact result as an envelope"
       in
       let durable_checkpoint =
         Filename.concat
           (Common.masc_dir_from_base_path ~base_path:config.base_path)
           "keepers/direct-execute/checkpoint.json"
       in
       Fs_compat.mkdir_p (Filename.dirname durable_checkpoint);
       Fs_compat.save_file
         durable_checkpoint
         (Yojson.Safe.to_string (`Assoc [ "tool_result", `String output ]));
       let structured =
         structured_tool_output_exn ~base_path:config.base_path output
       in
       let output_ref =
         Yojson.Safe.Util.member "output_artifact" structured
         |> Tool_output.normalized_artifact_ref_of_json
         |> function
         | Tool_output.Decoded_normalized_artifact_ref reference -> reference
         | Tool_output.Not_normalized_artifact_ref ->
           fail "direct Execute manifest lost its child output reference"
         | Tool_output.Invalid_normalized_artifact_ref { detail } -> fail detail
       in
       check bool
         "the model reads that the command succeeded without a second call"
         true
         (Yojson.Safe.equal (Yojson.Safe.Util.member "ok" structured) (`Bool true));
       check bool "the output's preview reaches the model" true
         (String.length output_ref.preview > 0);
       (* stderr is empty, so stdout is the same bytes as the output. *)
       (match
          Yojson.Safe.Util.member "stdout_artifact" structured
          |> Tool_output.normalized_artifact_ref_of_json
        with
        | Tool_output.Decoded_normalized_artifact_ref stdout_ref ->
          check string "stdout has the output's address" output_ref.sha256 stdout_ref.sha256;
          check string "and does not repeat its preview" "" stdout_ref.preview
        | Tool_output.Not_normalized_artifact_ref ->
          fail "direct Execute result has no stdout reference"
        | Tool_output.Invalid_normalized_artifact_ref { detail } -> fail detail);
       let maintenance mode =
         match Tool_blob_maintenance.run ~scope:Server_tool_blob_scope.scope ~base_path:config.base_path ~mode with
         | Ok report -> report
         | Error error -> fail (Tool_blob_maintenance.error_to_string error)
       in
       let observed = maintenance Tool_blob_maintenance.Observe_only in
       check bool
         "direct checkpoint roots manifest and child streams"
         true
         (observed.live_references >= 3);
       ignore (maintenance Tool_blob_maintenance.Delete_previous_candidates);
       check string
         "direct Execute child survives both maintenance passes"
         oversized
         (fetch_artifact_exn ~base_path:config.base_path output_ref);
       check bool
         "manifest itself survives both maintenance passes"
         true
         (match
            Tool_blob_store.fetch
              (Tool_blob_store.create ~base_path:config.base_path)
              ~sha256:manifest_ref.sha256
          with
          | Ok (Some _) -> true
          | Ok None | Error _ -> false))
;;

let test_direct_execute_post_effect_artifact_failure_closes_official_client_loop () =
  with_exec_fixture
    ~require_sandbox:true
    ~process:true
    ~always_allow:true
    "direct-shell-ir-post-effect-artifact-failure"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect
         ~finally:bundle.cleanup
         (fun () ->
            let blob_root =
              Tool_blob_store.create ~base_path:config.base_path
              |> Tool_blob_store.root_dir
            in
            Fs_compat.mkdir_p (Filename.dirname blob_root);
            Fs_compat.save_file blob_root "artifact persistence is blocked";
            let marker = playground_file ~config ~meta "execute-invocations" in
            let oversized =
              String.make
                (Masc.Tool_bridge.default_externalize_threshold_bytes + 1)
                'p'
            in
            let terminal_error = ref None in
            let projected =
              match
                Masc.Keeper_official_client_host.dynamic_tools ~continuation_channel:None ~result_scope:None
                  ~arrived_stimuli:Masc.Keeper_official_client_host.Arrived_stimuli_disabled
                  ~accepts_image_input:true
                  ~content_transport:Runtime_official_client_tool.Codex
                  ~tool_approval:None
                  ~pre_tool_rejects:(ref [])
                  ~runtime_label:"test-official-client"
                  ~keeper_name:meta.name
                  ~turn_count:1
                  ~tools:bundle.tools
                  ~loading_plan:Masc.Keeper_official_client_host.All_on_demand ~hooks:Agent_core.Hooks.empty
                  ~event_bus:None
                  ~context_injector:None
                  ~context:(Some (Agent_core.Context.create_sync ()))
                  ~terminal_effect_state:bundle.terminal_effect_state
                  ~terminal_error
                  ~raw_trace_run:None
                  ()
              with
              | Ok (tools, _) -> tools
              | Error error -> fail (Agent_core.Error.to_string error)
            in
            let execute =
              projected
              |> List.find_opt
                   (fun (tool : Masc.Keeper_official_client_host.dynamic_tool) ->
                      String.equal tool.name "Execute")
              |> function
              | Some tool -> tool
              | None -> fail "direct Execute tool was not projected"
            in
            let result =
              execute.call
                ~call_id:"direct-execute-post-effect-failure"
                (`Assoc
                   [ "command", `String
                       ("printf x >> execute-invocations; printf %s "
                        ^ Filename.quote oversized)
                   ])
            in
            check bool "artifact persistence failure is visible" false result.success;
            check string
              "the process effect occurs exactly once before settlement"
              "x"
              (read_file marker);
            (match bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed
                 { effect_disposition = Tool_result.Proven_post_effect; _ } ->
               ()
             | _ -> fail "ordinary Execute post-effect failure left bundle open");
            match result.abort_turn with
            | Some
                (Masc.Keeper_official_client_host.Terminal_tool_boundary
                  { tool_name = "Execute"
                  ; outcome =
                      Masc.Keeper_official_client_host.Terminal_failed
                        { effect_disposition = Tool_result.Proven_post_effect; _ }
                  }) ->
              ()
            | Some
                (Masc.Keeper_official_client_host.Terminal_tool_boundary _)
            | None ->
              fail "direct Execute post-effect failure remained provider-retryable"))
;;

let test_direct_pre_effect_and_readonly_failures_remain_correction_capable () =
  with_exec_fixture
    ~process:true
    ~always_allow:true
    "direct-pre-effect-correction"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       Fun.protect
         ~finally:bundle.cleanup
         (fun () ->
            let terminal_error = ref None in
            let projected =
              match
                Masc.Keeper_official_client_host.dynamic_tools ~continuation_channel:None ~result_scope:None
                  ~arrived_stimuli:Masc.Keeper_official_client_host.Arrived_stimuli_disabled
                  ~accepts_image_input:true
                  ~content_transport:Runtime_official_client_tool.Codex
                  ~tool_approval:None
                  ~pre_tool_rejects:(ref [])
                  ~runtime_label:"test-official-client"
                  ~keeper_name:meta.name
                  ~turn_count:1
                  ~tools:bundle.tools
                  ~loading_plan:Masc.Keeper_official_client_host.All_on_demand ~hooks:Agent_core.Hooks.empty
                  ~event_bus:None
                  ~context_injector:None
                  ~context:(Some (Agent_core.Context.create_sync ()))
                  ~terminal_effect_state:bundle.terminal_effect_state
                  ~terminal_error
                  ~raw_trace_run:None
                  ()
              with
              | Ok (tools, _) -> tools
              | Error error -> fail (Agent_core.Error.to_string error)
            in
            let call name input =
              let tool =
                projected
                |> List.find_opt
                     (fun (tool : Masc.Keeper_official_client_host.dynamic_tool) ->
                        String.equal tool.name name)
                |> function
                | Some tool -> tool
                | None -> failf "%s was not projected" name
              in
              tool.call ~call_id:("correction-" ^ name) input
            in
            let invalid_execute =
              call "Execute" (`Assoc [ "argv", `List [ `String "" ] ])
            in
            check bool "invalid Execute is a failure" false invalid_execute.success;
            check
              (option string)
              "pre-effect Execute failure keeps the turn open"
              None
              (Option.map
                 (fun _ -> "abort")
                 invalid_execute.abort_turn);
            let invalid_write =
              call
                "Write"
                (`Assoc
                   [ "file_path", `String ""
                   ; "content", `String "must not be written"
                   ])
            in
            check bool "invalid Write is a failure" false invalid_write.success;
            check
              (option string)
              "unaudited ordinary producer keeps its prior correction behavior"
              None
              (Option.map (fun _ -> "abort") invalid_write.abort_turn);
            let missing_artifact =
              call
                "keeper_artifact_read"
                (`Assoc [ "sha256", `String (String.make 64 '0') ])
            in
            check bool "missing artifact is a failure" false missing_artifact.success;
            check
              (option string)
              "read-only failure keeps the turn open"
              None
              (Option.map
                 (fun _ -> "abort")
                 missing_artifact.abort_turn);
            match bundle.terminal_effect_state () with
            | Masc.Keeper_tools_agent_core.Terminal_effect_open -> ()
            | _ -> fail "correction-capable failures poisoned terminal state"))
;;

(* The masc_* tools route through the workspace dispatch ref, which
   Mcp_server_eio_execute fills from its own module initializer. Nothing
   else in this executable names that module, so the linker drops it and those
   tools fail before emitting anything. Naming one value links it. *)
let _links_workspace_dispatch_registration =
  Masc.Mcp_server_eio_execute.lane_access_for_caller

let test_lane_status_observation_per_profile () =
  let module Profile = Masc.Keeper_types_profile in
  with_exec_fixture
    ~always_allow:true
    "lane-status-observations"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       List.iter
         (fun (sandbox_profile, observation_field) ->
            let meta = { meta with sandbox_profile } in
            let result =
              execute_call_on_full_surface
                ~config ~meta ~publication_recovery ~ctx_work
                ~name:"keeper_lane_status" ~input:(`Assoc []) ()
            in
            check string "status observation completes without a guest"
              "success" (outcome_label result.KTE.disposition);
            match result.KTE.data with
            | None -> fail "lane status lost its structured observation"
            | Some data ->
              check string "the selected profile reaches the producer"
                (Profile.sandbox_profile_to_string sandbox_profile)
                Yojson.Safe.Util.(data |> member "profile" |> to_string);
              (match Yojson.Safe.Util.member observation_field data with
               | `String detail ->
                 check bool "the profile-specific observation is present"
                   true (String.length detail > 0)
               | _ -> fail "lane status lost its profile-specific observation"))
         [ Profile.Docker, "note"
         ; Profile.Micro_vm, "unreachable"
         ; Profile.Remote_ssh, "unreachable"
         ])

(* The paging alternatives of [keeper_tasks_list] run through the Keeper
   handler: a truncated first page, an unchanged revision and a last page. *)
let test_tasks_list_pages_through_dispatch () =
  with_exec_fixture ~always_allow:true "tasks-list-pages"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let invoke input =
         let result = execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work
           ~name:"keeper_tasks_list" ~input () in
         check string "tasks producer succeeds" "success" (outcome_label result.KTE.disposition);
         match result.KTE.data with
         | None -> fail "tasks producer returned no structured data"
         | Some data -> data
       in
       let open Yojson.Safe.Util in
       let empty = invoke (`Assoc []) in
       check (list string) "empty producer snapshot" []
         (empty |> member "snapshot" |> to_list |> List.map (fun row -> row |> member "id" |> to_string));
       List.iter (fun title -> ignore (Masc_test_deps.add_task config
         ~created_by:"dispatch-observation-test" ~title ~priority:3 ~description:""))
         [ "first alternative"; "second alternative" ];
       let first = invoke (`Assoc [ "limit", `Int 1 ]) in
       check bool "first page is truncated" true (first |> member "truncated" |> to_bool);
       let cursor = first |> member "next_cursor" |> to_string in
       let revision = first |> member "revision" |> to_string in
       let unchanged = invoke (`Assoc [ "limit", `Int 1; "if_revision", `String revision ]) in
       check string "conditional producer branch" "unchanged" (unchanged |> member "kind" |> to_string);
       check bool "unchanged carries no snapshot or cursor" true
         (member "snapshot" unchanged = `Null && member "next_cursor" unchanged = `Null);
       let last = invoke (`Assoc [ "limit", `Int 1; "cursor", `String cursor ]) in
       check bool "last page is not truncated" false (last |> member "truncated" |> to_bool);
       check bool "last page omits cursor" true (member "next_cursor" last = `Null);
       let rows data = data |> member "snapshot" |> to_list in
       check int "one row on each page" 1 (List.length (rows first));
       check int "one final row" 1 (List.length (rows last));
       check bool "continuation does not repeat the first row" true (rows first <> rows last))
;;

let test_metric_observation_through_dispatch () =
  with_exec_fixture ~always_allow:true "metric-observations"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       ignore (Workspace.init config ~agent_name:None);
       let name = "exact-unobserved-metric-agent" in
       let input = `Assoc [ "agent_name", `String name ] in
       let invoke tool_name =
         execute_call_on_full_surface
           ~config ~meta ~publication_recovery ~ctx_work ~name:tool_name ~input () in
       let success_data tool_name =
         let result = invoke tool_name in
         check string "metric producer succeeds" "success" (outcome_label result.KTE.disposition);
         match result.KTE.data with
         | None -> fail "metric producer returned no data"
         | Some data -> data in
       let open Yojson.Safe.Util in
       let missing_metrics = invoke "masc_get_metrics" in
       check bool "missing metrics is a tool failure, not a success-schema value" true
         (outcome_label missing_metrics.KTE.disposition <> "success");
       let metric = Masc.Metrics_store_eio.create_metric ~agent_id:name ~task_id:"pending-observation" () in
       (match Masc.Metrics_store_eio.record config metric with
        | Ok Masc.Metrics_store_eio.Written -> ()
        | Ok Enqueued -> Masc.Metrics_store_eio.flush_pending ()
        | Error error -> fail (Masc.Metrics_store_eio.record_error_to_string error));
       let observed = success_data "masc_get_metrics" in
       check int "actual pending observation emitted" 1 (observed |> member "record_count" |> to_int);
       List.iter (fun field -> check bool (field ^ " remains null without an outcome") true
         (member field observed = `Null))
         [ "avg_completion_time_s"; "task_success_rate"; "error_rate"; "handoff_task_success_rate" ])
;;

let test_native_filesystem_approval_preserves_producer_boundary () =
  with_exec_fixture "native-filesystem-approval-boundary"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
       | Ok _ -> () | Error detail -> fail detail);
      let invoke name input =
        (match Masc.Keeper_tool_approval_policy.verdict_for ~identity_tool_index:Masc.Keeper_identity_tool_index.empty
           ~tool_name:name ~input with
         | Masc.Keeper_tool_approval_policy.Run -> ()
         | Masc.Keeper_tool_approval_policy.Ask _ -> fail "duplicate native approval intercepted filesystem call");
        execute_call_on_full_surface ~config ~meta ~publication_recovery
          ~ctx_work ~name ~input () in
      let target = playground_file ~config ~meta "result.txt" in
      let write = invoke "Write" (`Assoc ["file_path", `String target; "content", `String "first"]) in
      check string "confined write authorized by producer" "success" (outcome_label write.disposition);
      let edit = invoke "Edit" (`Assoc ["file_path", `String target;
        "old_string", `String "first"; "new_string", `String "second"]) in
      check string "confined edit authorized by producer" "success" (outcome_label edit.disposition);
      check string "actual file changed" "second" (Fs_compat.load_file target);
      let outside = Filename.concat config.Workspace.base_path "operator-owned.txt" in
      let denied = invoke "Write" (`Assoc ["file_path", `String outside; "content", `String "unauthorized"]) in
      check string "native delegation never bypasses confinement" "failure" (outcome_label denied.disposition);
      check bool "external file untouched" false (Sys.file_exists outside);
      (* The external filesystem effect authority still durably defers requests
         in Manual mode; allowing the native hook does not grant that authority. *)
      match Masc.Keeper_gate.decide ~keeper_always_allow:false
        { keeper_name = meta.Masc.Keeper_meta_contract.name
        ; operation = Masc.Keeper_gate.filesystem_write_gate_operation
        ; input = `Assoc ["path", `String outside]
        ; call_summary = Some "test external filesystem authorization"
        ; sandbox_profile = None; base_path = config.base_path
        ; causal_context = None; task_id = None; continuation_channel = None } with
      | Masc.Keeper_gate.Deferred { approval_id; _ } ->
          check bool "durable approval identity exists" true (String.length approval_id > 0)
      | Masc.Keeper_gate.Allow _ -> fail "Manual Gate authorized an unapproved external effect"
      | Masc.Keeper_gate.Unavailable reason -> fail (Masc.Keeper_gate.unavailable_reason_to_string reason))
;;

let test_workspace_memory_read_dispatch () =
  with_exec_fixture "keeper-workspace-memory-read"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let invoke input =
        execute_call_on_full_surface ~config ~meta
          ~publication_recovery ~ctx_work ~name:"keeper_workspace_memory_read" ~input () in
      let empty = invoke (`Assoc []) |> check_success_result "empty workspace" in
      check string "missing ledger is explicit" "missing"
        Yojson.Safe.Util.(member "workspace_memory" empty |> member "status" |> to_string);
      let module Ledger = Masc.Workspace_memory_ledger in
      let pending owner claim : Ledger.pending_fact =
        { fact = Ledger.Ordinary { keeper_id = owner;
            claim_sha256 = Agent_core_sha256.hex claim }; claim } in
      let writer = pending "writer" "PDF completed" in
      let reviewer = pending "reviewer" "PDF incomplete" in
      let selected = [writer; reviewer] in
      let assignments : Ledger.assignment list = List.map (fun (row : Ledger.pending_fact) ->
        { Ledger.fact = row.fact; decision = Ledger.Create_conflict "Owners disagree on PDF completion" }) selected in
      let ledger = match Ledger.apply Ledger.empty ~selected assignments with
        | Ok ledger -> ledger
        | Error error -> fail (Ledger.apply_error_to_string error) in
      (match Ledger.save ~base_path:config.base_path ledger with
       | Ok () -> () | Error detail -> fail detail);
      let inventory = invoke (`Assoc []) |> check_success_result "inventory" in
      check int "inventory counts without listing conflicts" 1
        Yojson.Safe.Util.(member "workspace_memory" inventory |> member "conflict_count" |> to_int);
      check bool "inventory omits conflict bodies" true
        Yojson.Safe.Util.(member "workspace_memory" inventory |> member "conflicts" = `Null);
      let searched = invoke (`Assoc ["query", `String "PDF"])
        |> check_success_result "search current concern" in
      check int "query finds the conflict" 1
        Yojson.Safe.Util.(member "workspace_memory" searched |> member "matches" |> to_list |> List.length);
      let listed = invoke (`Assoc ["view", `String "index"]) |> check_success_result "list ledger" in
      let actual = Yojson.Safe.Util.(member "workspace_memory" listed |> member "conflicts" |> to_list) in
      check int "conflict summary is available" 1 (List.length actual);
      let id = Yojson.Safe.Util.(List.hd actual |> member "id" |> to_string) in
      let mixed = invoke (`Assoc ["id", `String id; "query", `String "PDF"]) in
      check string "selectors are exclusive" "failure" (outcome_label mixed.disposition);
      let fetched = invoke (`Assoc ["id", `String id]) |> check_success_result "read one conflict" in
      let members = Yojson.Safe.Util.(member "workspace_memory" fetched |> member "members" |> to_list) in
      check int "only the selected conflict's two members are returned" 2 (List.length members);
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
      Fs_compat.mkdir_p keepers_dir;
      let writer_store = Masc.Keeper_memory_os_current.path_for_keepers_dir
        ~keepers_dir ~keeper_id:"writer" in
      Fs_compat.save_file writer_store "{broken";
      let with_gap = invoke (`Assoc ["id", `String id]) |> check_success_result "read with one corrupt store" in
      let members = Yojson.Safe.Util.(member "workspace_memory" with_gap |> member "members" |> to_list) in
      let writer = List.find (fun row ->
        Yojson.Safe.Util.(member "keeper_id" row |> to_string) = "writer") members in
      check string "corrupt store is unknown, not observed absent" "unavailable"
        Yojson.Safe.Util.(member "source_state" writer |> to_string);
      let invalid = invoke (`Assoc ["id", `String "../private"]) in
      check string "unknown ID is a read, not a path" "success" (outcome_label invalid.disposition);
      let path = Filename.concat (Ledger.directory ~base_path:config.base_path) "ledger.json" in
      let channel = open_out_bin path in output_string channel "broken"; close_out channel;
      let corrupt = invoke (`Assoc []) in
      check string "corrupt store is failure" "failure" (outcome_label corrupt.disposition))
;;

(* Model responses are a real app-server process fixture. Gate authority and
   replay below use the existing Keeper dispatcher and durable stores. *)
let native_gate_fixture ?(refuse_resumed_input=false) ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~deferred () =
  let write path text = Out_channel.with_open_bin path (fun out -> output_string out text) in
  let capture = Filename.concat config.Workspace.base_path "native-gate-requests.jsonl" in
  let command = Filename.concat config.base_path "native-gate-codex" in
  write command (Printf.sprintf {|#!/usr/bin/env python3
import json, sys
if '--masc-warmup' in sys.argv:
    sys.exit(0)
capture = %S
refuse_resumed_input = %s
resumed = False
turn = 'original-turn'
def emit(x): print(json.dumps(x), flush=True)
def finish():
    item = {'type':'agentMessage','id':'final','text':'native Gate fixture finished','phase':'final_answer'}
    emit({'method':'item/completed','params':{'threadId':'gate-thread','turnId':turn,'completedAtMs':1,'item':item}})
    emit({'method':'turn/completed','params':{'threadId':'gate-thread','turn':{'id':turn,'items':[item],'status':'completed'}}})
for line in sys.stdin:
    r = json.loads(line)
    with open(capture,'a') as out: out.write(json.dumps(r)+'\n')
    method, ident = r.get('method'), r.get('id')
    if method == 'initialize':
        emit({'id':ident,'result':{'userAgent':'fixture/0.147.0','codexHome':'/tmp/codex','platformFamily':'unix','platformOs':'linux'}})
    elif method == 'account/read':
        emit({'id':ident,'result':{'account':{'type':'chatgpt','email':'fixture@example.test','planType':'pro'},'requiresOpenaiAuth':True}})
    elif method in ('thread/start','thread/resume'):
        resumed = method == 'thread/resume'
        turn = 'resumed-turn' if resumed else 'original-turn'
        emit({'id':ident,'result':{'thread':{'id':'gate-thread'},'model':'gate-fixture'}})
    elif method == 'thread/inject_items':
        emit({'id':ident,'result':{}})
    elif method == 'turn/start' and resumed and refuse_resumed_input:
        emit({'id':ident,'error':{'code':-32602,'message':'Input exceeds the maximum length','data':{'input_error_code':'input_too_large','actual_chars':2000000,'max_chars':1048576}}})
    elif method == 'turn/start':
        emit({'id':ident,'result':{'turn':{'id':turn}}})
        if resumed: finish()
        else: emit({'id':'gate-call','method':'item/tool/call','params':{'threadId':'gate-thread','turnId':turn,'callId':'gate-call','tool':'WebSearch','namespace':None,'arguments':{}}})
    elif method is None and ident == 'gate-call': finish()
|} capture (if refuse_resumed_input then "True" else "False"));
  Unix.chmod command 0o700;
  let config_path = Filename.concat config.base_path "native-gate-runtime.toml" in
  write config_path (Printf.sprintf {|
[providers.official]
protocol = "codex-app-server"
command = %S
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "primary" }]
[runtime.orders.gate]
steps = [{ service = "codex", model = "gate-fixture" }]
[runtime.services.codex.models.gate-fixture]
max-context = 400000
[runtime.services.codex.models.primary]
max-context = 400000
|} command);
  let executions = ref 0 in
  let tool = Agent_core.Tool.create ~name:"WebSearch" ~description:"Actual deferred Gate receipt" ~parameters:[]
    (fun _ -> incr executions;
      Ok {Agent_core.Types.content=deferred.Masc.Keeper_tool_execution.raw_output; content_blocks=None; _meta=None}) in
  let run ?continuation ?(goal_blocks=None) ?(on_runtime_ready=(fun () -> ())) ~goal ~on_transmitted () =
    let saved = Runtime_config_commit.For_testing.snapshot () in
    (* The Keeper's Codex folder is made in the user config directory. *)
    Masc_test_deps.with_user_config_dir @@ fun _ ->
    Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) (fun () ->
      (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
      on_runtime_ready ();
      let native_runtime = match Runtime.get_runtime_by_id "official.gate-fixture" with
        | Some runtime -> runtime
        | None -> fail "native Gate fixture runtime missing" in
      let native_config = match native_runtime.Runtime_instance.execution with
        | Runtime_execution.Codex_app_server config -> config
        | Agent_core _ | Claude_code _ | Acp _ ->
          fail "native Gate fixture runtime missing" in
      Masc.Keeper_codex_runtime.run ~read_retained_media:None ~outbox_viewer:Masc.Keeper_client_tool_outbox.Unowned_only ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id })
        ~context_window:(Some (Runtime_instance.max_context_of_runtime native_runtime))
        ~configured_reasoning_effort:native_runtime.model.reasoning_effort
        ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input
          ~runtime:native_runtime) ?official_client_continuation:continuation
        ~runtime_id:"official.gate-fixture" ~keeper_name:meta.Masc.Keeper_meta_contract.name
        ~turn_start:(Masc.Keeper_carried_front.Turn_boundary { end_atom = 0 }) ~history_front:Masc.Keeper_turn_history.starts_whole
        ~pre_tool_rejects:(ref []) ~base_path:config.base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path:config.base_path) ~goal ~goal_blocks
        ~system_prompt:"Inspect the exact Gate result and continue the original operation after its resolution."
        ~tools:[tool] ~initial_messages:[] ~model_input_projection:None
        ~on_transmitted_model_input:on_transmitted ~hooks:None ~context_injector:None
        ~context:(Some (Agent_core.Context.create ())) ~event_bus:None ~raw_trace:None ~on_event:None
        ~effect_cell:(Masc.Keeper_official_client_attempt.Effect_cell.create ())
        ~account:(Masc_test_deps.authorized_account native_config.account_home)
        ~config:native_config ()) in
  run, capture, executions

let test_direct_gate_current_history_resume ?(through_cycle=false) ?(failed_producer=false) ?(source_unavailable=false) ?(retention_rollover=false) ?(advance_native=false) ?(recover_binding=false) ?(recover_retention=false) ?one_shot ?(native_output_rejected=false) ?(native_resume_refused=false) ?(native_blocks=false) ?(native=false) ?(checkpoint_failure=false) ?(runtime_failure=false) ?(binding_failure=false) decision () =
  with_exec_fixture ~process:native ~bind_eio_context:native "direct_gate_current_history"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let require label = function Ok value -> value | Error _ -> fail (label ^ " failed") in
      let module Registry = Masc.Keeper_owner_registry in
      let module Gate = Masc.Keeper_direct_gate_continuation in
      let module Checkpoint = Masc.Keeper_checkpoint_store in
      let base_path = config.Workspace.base_path and keeper_name = meta.name in
      let owner = Registry.get ~base_path ~keeper_name |> require "owner" in
      let operation_id = Keeper_chat_operation.Operation_id.of_string "original-gate-operation"
        |> require "operation ID" in
      let input = `Assoc ["message", `String "Finish the original research";
        "task_id", `String "research-task"; "attachments", `List [`String "original-attachment"];
        "channel", `String "original-channel"] in
      let canonical = Keeper_chat_operation.canonical_json input |> require "canonical input" in
      Registry.submit_operation ~base_path ~keeper_name ~operation_id ~source:(`Assoc []) ~input:canonical
        |> require "submit original" |> ignore;
      let claimed = Masc.Keeper_owner.claim_next_operation owner |> require "claim original" in
      check bool "original claim" true (Option.is_some claimed);
      Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual |> require "manual mode" |> ignore;
      check bool "non-Gate errors do not require a fabricated producer receipt" false
        (Gate.suspend ~source:(Error "no checkpoint was produced") ~config ~keeper_name ~operation_id
          ~session_dir:"unused-with-no-gate" ~session_id:"unused-with-no-gate" ~approval_ids:[] () |> require "no Gate transition");
      let human_review = match one_shot with Some `Human_review -> true | Some `Ordinary | None -> false in
      let one_shot = Option.is_some one_shot in
      let operation = if human_review then Masc.Keeper_gate.(scoped_review_operation Person_only) else "unreplayed_operation" in
      let one_shot_request : Masc.Keeper_gate.request =
        {keeper_name; operation; call_summary=None;
         input=`Assoc ["message", `String "Exact one-shot input"];
         base_path; sandbox_profile=None; causal_context=None; task_id=None;
         continuation_channel=None} in
      let request_review ?cycle_grant () =
        let authorize ~answer ~(approved : Keeper_approval_queue_rules_types.pending_approval) =
          if answer = Masc.Keeper_approval_queue_grant.Answered_by_person "reviewer"
             && Yojson.Safe.equal approved.input one_shot_request.input
          then Masc.Keeper_gate.Eligible else Masc.Keeper_gate.Ineligible in
        Masc.Keeper_gate.decide_review ?cycle_grant ~authorize one_shot_request |> require "request human review" in
      let deferred = if one_shot then (
        let decision = if human_review then request_review ()
          else Masc.Keeper_gate.decide ~keeper_always_allow:false one_shot_request in
        match decision with
        | Masc.Keeper_gate.Deferred {approval_id; _} ->
          Masc.Keeper_tool_execution.deferred_external_effect_data ~approval_id
            (Masc.Keeper_gate.decision_to_yojson decision)
        | _ -> fail "one-shot fixture did not defer")
        else execute_call_on_full_surface ~config ~meta ~publication_recovery ~ctx_work
          ~gate_context:(fun () -> {Masc.Keeper_gate.turn_id=Some 18; origin=Keeper_approval_origin.unavailable; snapshot=`Assoc []})
          ~name:"WebSearch" ~input:(`Assoc ["query", `String "original research evidence"; "limit", `Int 1]) () in
      let approval_id = match deferred.deferred_kind with
        | Some (Masc.Keeper_tool_execution.External_effect_deferred {approval_id=Some id}) -> id
        | None | Some Masc.Keeper_tool_execution.Generic_deferred
        | Some (Masc.Keeper_tool_execution.External_effect_deferred {approval_id=None}) -> fail "producer lost typed Gate identity" in
      let native_settlement = ref None in
      let native_fixture = if native then Some (native_gate_fixture ~refuse_resumed_input:native_resume_refused ~config ~meta ~deferred ()) else None in
      let () = match native_fixture with
        | None -> ()
        | Some (run, _, executions) ->
          let actual = run ~goal:"Finish the original research" ~on_transmitted:(fun _ -> ()) () in
          native_settlement := actual.Masc.Keeper_codex_runtime.outcome.settled_session;
          (match actual.Masc.Keeper_codex_runtime.outcome.result with Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
          check int "native tool receives the actual deferred Gate receipt once" 1 !executions in
      let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
      let root = Masc.Keeper_fs.session_base_dir config in
      ignore (Masc.Keeper_fs.ensure_dir root);
      let session_dir = Filename.concat root session_id in
      ignore (Masc.Keeper_fs.ensure_dir session_dir);
      let context = Agent_core.Context.create_sync () in
      let scope = Keeper_execution_scope_id.direct_operation operation_id in
      let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
        (Keeper_repetition_snapshot.Fresh scope) |> require "original scope" in
      let frame = if native then
        let observation = Keeper_repetition_snapshot.observation ~tool_name:"Write"
          ~input_fingerprint:(Some (String.make 64 'a')) ~output_fingerprint:(Some (String.make 64 'b'))
          |> require "prior applied effect" in
        Keeper_repetition_snapshot.record frame ~scope observation |> require "prior effect ownership"
        else frame in
      let saved_frame = if native then
        let other = Keeper_chat_operation.Operation_id.of_string "old-agent-core-operation" |> require "old operation" in
        Keeper_repetition_snapshot.admit frame (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation other))
          |> require "old canonical scope" else frame in
      Masc.Keeper_repetition_scope.save context saved_frame;
      let original = Masc.Keeper_context_runtime.checkpoint_of_context ctx_work in
      let original = {original with Agent_core.Checkpoint.session_id; context;
        messages=[Agent_core.Types.user_msg "Finish the original research";
          Agent_core.Types.assistant_msg "Earlier completed effect receipt remains available"]} in
      Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ~history_retained:(history_retained ()) ~session_dir original |> require "original checkpoint" |> ignore;
      if checkpoint_failure then (
        let channel = open_out_bin (Filename.concat session_dir "accepted-checkpoints") in
        output_string channel "retention destination is not a directory";
        close_out channel);
      let runtime_lane = if runtime_failure then Some
        (Masc.Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"frozen-direct-assignment"
          ~failed_runtime_id:"primary.fixture" ~next_runtime_id:"alternate.fixture"
          ~later_runtime_ids:["final.fixture"]
          ~failure:(Agent_core.Error.Internal "fixture typed runtime failure")) else None in
      let source = if native then
        Gate.Returned_official_client {settled_session=(match !native_settlement with Some value -> value | None -> fail "native producer dropped settlement");frame}
        else if failed_producer || runtime_failure then
          Gate.Captured_agent_core (Masc.Keeper_turn_history.exact_snapshot ~expected_session_id:meta.runtime.trace_id (Masc.Keeper_turn_history.Full original) |> require "failed producer immutable capture")
        else Gate.Returned_agent_core (Masc.Keeper_turn_history.Full original) in
      let unavailable_path = if not source_unavailable then None else
        Some (if native then Masc.Keeper_official_client_session_store.path ~base_path ~keeper_name |> require "native source path"
          else Checkpoint.agent_core_checkpoint_path ~session_dir ~session_id) in
      Option.iter (fun path -> Unix.rename path (path ^ ".held")) unavailable_path;
      let suspend () = Gate.suspend ~source:(Ok source) ?runtime_lane ~config ~keeper_name ~operation_id ~session_dir ~session_id ~approval_ids:[approval_id] () in
      check bool "actual yield parks the same operation" true
        ((if binding_failure then Masc.Keeper_approval_queue.For_testing.with_unavailable_workspace ~base_path suspend
          else suspend ()) |> require "suspend");
      Option.iter (fun path -> Unix.rename (path ^ ".held") path) unavailable_path;
      check bool "unresolved request is not claimable" true
        ((Masc.Keeper_owner.claim_next_operation owner |> require "pending claim") = None);
      if checkpoint_failure || binding_failure then (
        let binding = match Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "durable binding" with
          | Some value -> value | None -> fail "missing unresolved Gate binding" in
        check bool "producer approval identity retained before lookup" true (binding.approval_ids = [approval_id]);
        check bool "only an observed exact source becomes a recovery candidate" (not binding_failure)
          (Option.is_some binding.unconfirmed_wait);
        (match runtime_lane, binding.runtime_suffix with
         | None, None -> ()
         | Some expected, Some actual ->
           check string "runtime assignment retained without checkpoint authority" expected.assignment_id actual.assignment_id;
           check bool "runtime suffix retained without checkpoint authority" true
             (expected.next_runtime_id :: expected.later_runtime_ids = actual.next_runtime_id :: actual.later_runtime_ids)
         | None, Some _ | Some _, None -> fail "lost frozen suffix during Gate binding failure");
        let original_operation = Registry.exact_operation ~base_path ~keeper_name operation_id |> require "retained original" in
        check bool "retention failure preserves original input" true
          (match original_operation with Some (operation : Keeper_chat_operation.t) -> operation.input=Some canonical | None -> false);
        check bool "unconfirmed checkpoint is explicit nonterminal state" true
          ((Gate.pending ~base_path ~keeper_name ~operation_id |> require "pending reconciliation")
           = Some Gate.Checkpoint_reconciliation);
        Masc.Keeper_approval_queue.resolve_with_policy ~base_path ~id:approval_id ~decision
          ~source:Keeper_approval_queue_rules_types.Auto_judge () |> require "resolved despite retention failure" |> ignore;
        (if binding_failure then
           Masc.Keeper_approval_queue.For_testing.with_unavailable_workspace ~base_path
             (fun () -> Gate.reconcile ~config ~meta)
         else Gate.reconcile ~config ~meta) |> require "do not invent checkpoint";
        check bool "approval cannot authorize missing checkpoint replay" true
          ((Masc.Keeper_owner.claim_next_operation owner |> require "no blind retry") = None);
        if retention_rollover then (
          let independent = Keeper_chat_operation.Operation_id.of_string "independent-history-rollover" |> require "rollover operation" in
          let independent_frame = Keeper_repetition_snapshot.admit frame
            (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation independent)) |> require "rollover scope" in
          for index = 1 to 20 do
            let context = Agent_core.Context.create_sync () in
            Masc.Keeper_repetition_scope.save context independent_frame;
            let later = {original with Agent_core.Checkpoint.context;
              turn_count=original.turn_count + index;
              messages=original.messages @ List.init index (fun offset ->
                Agent_core.Types.user_msg ("Independent history " ^ string_of_int (offset + 1)));
              created_at=original.created_at +. float_of_int index} in
            (match Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
              ~history_retained:(history_retained ()) ~session_dir later |> require "rolling history during accepted-store outage" with
             | Checkpoint.Saved _ -> ()
             | _ -> fail "rolling history was not installed")
          done);
        if recover_retention then (
          Unix.unlink (Filename.concat session_dir "accepted-checkpoints");
          if retention_rollover then (
            let binding = Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "durable original payload" |> Option.get in
            let reference = match Keeper_semantic_execution.preparation_checkpoint binding.preparation with
              | Keeper_semantic_execution.Agent_core reference -> reference
              | Keeper_semantic_execution.Official_client _ -> fail "rollover changed source owner" in
            let holds_original name =
              let bytes = In_channel.with_open_bin (Filename.concat session_dir name) In_channel.input_all in
              match Checkpoint.exact_snapshot_of_head_bytes ~session_dir
                ~expected_session_id:reference.Keeper_checkpoint_ref.trace_id bytes with
              | Ok snapshot -> Keeper_checkpoint_ref.equal reference (Checkpoint.exact_snapshot_reference snapshot)
              | Error _ -> false in
            check bool "original source was actually pruned from rolling history" false
              (List.exists holds_original (Checkpoint.list_agent_core_history_files ~session_dir)))));
      if advance_native then (
        let module Native = Masc.Keeper_official_client_session_store in
        let expected = Native.load ~base_path ~keeper_name |> require "original native owner" |> Option.get in
        let claimed = Native.claim ~base_path ~keeper_name ~expected:(Some expected)
          ~client_kind:expected.client_kind ~runtime_id:expected.runtime_id
          ~owner_epoch:(Native.process_epoch ()) ~tool_surface_sha256:expected.tool_surface_sha256
          ~updated_at:100. |> require "independent native claim" in
        let active = Native.mark_active ~base_path ~keeper_name ~expected:claimed
          ~session_id:"independent-native-session" ~updated_at:101. |> require "independent native session" in
        let starting = Native.mark_turn_starting ~base_path ~keeper_name ~expected:active
          ~session_id:"independent-native-session" ~updated_at:101.5 |> require "independent native admission" in
        let started = Native.mark_turn_started ~base_path ~keeper_name ~expected:starting
          ~session_id:"independent-native-session" ~turn_id:"independent-native-turn"
          ~turn_count:(expected.turn_count + 1) ~updated_at:102. |> require "independent native turn" in
        Native.settle ~base_path ~keeper_name ~expected:started ~session_id:"independent-native-session"
          ~turn_id:"independent-native-turn" ~updated_at:103. |> require "independent native settlement" |> ignore;
        Gate.reconcile ~config ~meta |> require "reconcile after the replacement";
        check bool "the decision releases the request although its conversation is replaced" true
          (Option.is_some (Masc.Keeper_owner.claim_next_operation owner |> require "claim the decided request"));
        (match Gate.load ~config ~meta ~operation_id ~session_dir with
         | Error (Gate.Next_turn_goes_on (Gate.Conversation_elsewhere _)) -> ()
         | Error (Gate.Next_turn_goes_on (Gate.Could_not_go_on why) | Gate.Wait_unreadable why) -> fail why
         | Error (Gate.Decision_unusable _) -> fail "the replaced conversation cost the request its decision"
         | Ok _ -> fail "a later native session took the place of the original one");
        check bool "the refused request keeps its answer for the next turn" true
          (match Registry.direct_gate_state ~base_path ~keeper_name ~operation_id |> require "refused wait" with
           | Some {Keeper_semantic_execution.resolution=Some _; _} -> true
           | Some {Keeper_semantic_execution.resolution=None; _} | None -> false));
      if recover_binding then (
        Gate.reconcile ~config ~meta |> require "recover original preparation after authority repair";
        check bool "repaired preparation leaves unresolved binding state" true
          ((Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "repaired binding") = None));
      if (not checkpoint_failure && not binding_failure) || recover_retention || recover_binding then (
      (* A different completed turn appends history while the original waits. *)
      let newer_context = if recover_retention then (
        let independent = Keeper_chat_operation.Operation_id.of_string "independent-during-retention-failure" |> require "independent operation" in
        let context = Agent_core.Context.create_sync () in
        let independent_frame = Keeper_repetition_snapshot.admit frame
          (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation independent)) |> require "independent scope" in
        Masc.Keeper_repetition_scope.save context independent_frame; context) else original.context in
      let intermediate = if retention_rollover then List.init 20 (fun offset ->
        Agent_core.Types.user_msg ("Independent history " ^ string_of_int (offset + 1))) else [] in
      let newer = {original with Agent_core.Checkpoint.messages=original.messages @ intermediate @
        [Agent_core.Types.user_msg "Independent newer user context"];
        turn_count=original.turn_count + (if retention_rollover then 21 else 1);
        context=newer_context; created_at=original.created_at +. 21.} in
      (match Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ~history_retained:(history_retained ()) ~session_dir newer |> require "newer history" with
       | Checkpoint.Saved _ -> ()
       | _ -> fail "newer history was not installed");
      let before_reconcile = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
        |> require "current checkpoint before reconciliation" in
      Gate.reconcile ~config ~meta |> require "pending reconciliation";
      let after_reconcile = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
        |> require "current checkpoint after reconciliation" in
      check bool "source retention leaves the newer canonical unchanged" true
        (Keeper_checkpoint_ref.equal (Checkpoint.exact_snapshot_reference before_reconcile)
           (Checkpoint.exact_snapshot_reference after_reconcile));
      if not recover_retention && not recover_binding then (
        check bool "no resolution invented" true
          ((Masc.Keeper_owner.claim_next_operation owner |> require "still pending") = None);
        (if human_review then
           let reviewer ~keeper =
             check string "review names the suspended Keeper" keeper_name keeper;
             Some (Authz_types.User_id.of_string "reviewer" |> require "reviewer identity") in
           Masc.Keeper_approval_queue.resolve_as_reviewer ~base_path ~id:approval_id ~decision ~reviewer ()
         else Masc.Keeper_approval_queue.resolve_with_policy ~base_path ~id:approval_id ~decision
           ~source:Keeper_approval_queue_rules_types.Auto_judge ())
        |> require "authoritative resolution" |> ignore)
      else if recover_retention then (
        check bool "confirmed recovery leaves unresolved binding state" true
          ((Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "reconciled binding") = None);
        let state = Registry.direct_gate_state ~base_path ~keeper_name ~operation_id |> require "confirmed exact wait" |> Option.get in
        let reference = match state.waiting.checkpoint with Keeper_semantic_execution.Agent_core value -> value
          | Keeper_semantic_execution.Official_client _ -> fail "Agent Core source changed owner" in
        let retained = Checkpoint.load_retained_exact_snapshot ~session_dir ~reference |> require "history bytes became durable continuation" in
        check bool "exact original history was restored, not the newer canonical" true
          ((Checkpoint.exact_snapshot_checkpoint retained).messages = original.messages));
      (match decision with
       | Keeper_approval_queue_rules_types.Decision.Approve -> ()
       | Keeper_approval_queue_rules_types.Decision.Reject _ ->
         Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
         Masc.Keeper_approval_queue.install_persistence ~base_path |> require "restore rejected authority" |> ignore);
      if through_cycle then (
        (* An approval wakes the Keeper, and only the heartbeat's event line
           requester consumes that wake. The cycle it starts resolves the
           Gate before asking for a turn (#55659 review P1); with warmup not
           yet elapsed the cycle stops there. *)
        let env = match Eio_context.get_env_opt () with
          | Some env -> env | None -> fail "the native fixture binds the Eio env" in
        let registry_entry = match Masc.Keeper_registry.get ~base_path keeper_name with
          | Some entry -> entry | None -> fail "the fixture registers its Keeper" in
        (* The cycle names its wake from the meta's runtime assignment, so the
           default runtime is installed as at server start. *)
        let saved = Runtime_config_commit.For_testing.snapshot () in
        Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) @@ fun () ->
        (match Runtime.init_default
                 ~config_path:(Filename.concat config.base_path "native-gate-runtime.toml") with
         | Ok () -> () | Error detail -> fail detail);
        Eio.Switch.run @@ fun sw ->
        let ctx : _ Masc.Keeper_types_profile.context =
          { config; agent_name = "operator"; sw; clock = Eio.Stdenv.clock env
          ; proc_mgr = None; net = None
          ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider } in
        ignore (Masc.Keeper_heartbeat_loop.run_keepalive_unified_turn
          ~periodic_due:(fun () -> false) ~ctx ~registry_entry ~meta_after_triage:meta
          ~stop:(Atomic.make false) ~proactive_warmup_elapsed:false
          ~shared_context:(Agent_core.Context.create_sync ())
          ~deferred_runtime_lane:(fun ~assignment_id:_ -> None)
          ~on_deferred_runtime_consumed:(fun _ -> ())
          ~settle_deferred_runtime_lane:(fun _ -> ())
          : Masc.Keeper_heartbeat_loop.keepalive_turn_outcome))
      else Gate.reconcile ~config ~meta |> require "resolution wake";
      let claimed : Keeper_chat_operation.t =
        match Masc.Keeper_owner.claim_next_operation owner |> require "reclaim original" with
        | Some operation -> operation | None -> fail "resolved original request not ready" in
      check bool "same operation and complete original input" true
        (Keeper_chat_operation.Operation_id.equal operation_id claimed.operation_id && claimed.input=Some canonical);
      let load_admission () =
        match Gate.load ~config ~meta ~operation_id ~session_dir with
        | Ok (Some value) -> value
        | Ok None -> fail "missing Gate admission"
        | Error
            ( Gate.Wait_unreadable why | Gate.Decision_unusable why
            | Gate.Next_turn_goes_on (Gate.Conversation_elsewhere why | Gate.Could_not_go_on why) ) ->
          failf "admit current history: %s" why
      in
      let admission =
        match runtime_lane with
        | None -> load_admission ()
        | Some _ ->
          let runtime_config = Filename.concat base_path "gate-retry-runtime.toml" in
          Out_channel.with_open_text runtime_config (fun channel ->
            Printf.fprintf channel {|
[runtime]
default = "main"

[runtime.assignments]
%S = "frozen-direct-assignment"

[providers.primary]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.alternate]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"

[providers.final]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"

[runtime.orders.main]
steps = [{ service = "primary", model = "fixture" }]

[runtime.orders.frozen-direct-assignment]
steps = [
  { service = "primary", model = "fixture" },
  { service = "alternate", model = "fixture" },
  { service = "final", model = "fixture" },
]

[runtime.services.primary.models.fixture]
max-context = 200000
tools-support = false

[runtime.services.alternate.models.fixture]
max-context = 200000
tools-support = false

[runtime.services.final.models.fixture]
max-context = 200000
tools-support = false
|} keeper_name);
          let saved = Runtime_config_commit.For_testing.snapshot () in
          Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) (fun () ->
            (match Runtime.init_default ~config_path:runtime_config with
             | Ok () -> ()
             | Error detail -> failf "initialize Gate retry fixture: %s" detail);
            load_admission ())
      in
      (match runtime_lane, Gate.runtime_lane admission with
       | None, None -> ()
       | Some expected, Some actual ->
         check string "same frozen runtime assignment survives approval" expected.assignment_id actual.assignment_id;
         check bool "frozen candidate suffix survives approval" true
           (expected.next_runtime_id :: expected.later_runtime_ids = actual.next_runtime_id :: actual.later_runtime_ids)
       | None, Some _ | Some _, None -> fail "simultaneous Gate/runtime obligation lost");
      let checkpoint = match Gate.checkpoint admission with Some value -> value | None -> original in
      if not native then check bool "newer history survives" true
        (List.mem (Agent_core.Types.user_msg "Independent newer user context") checkpoint.messages);
      let native_replay_delivery = ref None in
      let checkpoint = match decision with
        | Keeper_approval_queue_rules_types.Decision.Reject _ -> checkpoint
        | Keeper_approval_queue_rules_types.Decision.Approve ->
          let resolution = Gate.resolution admission in
          let grant = match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
            | Some value -> value | None -> fail "no approved grant" in
          let replay () = Masc.Keeper_gate_replay.replay_approved_effect ~config ~meta ~publication_recovery
            ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
            ~release_post:no_answer_cable
            ~grant ~approval_id () in
          let outcome = Masc.Tool_misc.with_web_search_simulation_for_test
            ~outcomes:["searxng", `Hits ["Research evidence", "https://example.com/evidence", "actual source evidence"]]
            replay in
          native_replay_delivery := Some (approval_id, outcome);
          (match outcome with
           | Masc.Keeper_gate_replay.Not_applicable when one_shot -> ()
           | Masc.Keeper_gate_replay.Applied _ when not one_shot -> ()
           | Masc.Keeper_gate_replay.Applied _ | Masc.Keeper_gate_replay.Not_applicable | Masc.Keeper_gate_replay.Applied_with_warning _
           | Masc.Keeper_gate_replay.Failed _ | Masc.Keeper_gate_replay.Indeterminate _
           | Masc.Keeper_gate_replay.Repair_required _ | Masc.Keeper_gate_replay.Resolution_absent _ ->
             fail (Masc.Keeper_gate_replay.outcome_to_string outcome));
          (* A second entry uses the consumed grant's saved outcome. *)
          ignore (replay ());
          let model = Masc.Keeper_gate_replay.user_message_with_hitl_resolution ~base_path
            ~user_message:"Finish the original research" (Some resolution) in
          if one_shot then (
            check bool "one-shot instruction has no invented replay evidence" true
              (model.replay_evidence = []);
            check bool "one-shot instruction retains typed approval" true
              (model.instruction_resolutions = [ resolution ]);
            if not native then
              check bool "the history tells the model to make its approved call" true
                (List.exists (fun (message : Agent_core.Types.message) ->
                   message.content = model.resolution_blocks) checkpoint.messages);
            checkpoint)
          else
            let evidence = match model.replay_evidence with
              | [ value ] -> value
              | [] | _ :: _ :: _ -> fail "replay evidence is not singular" in
            let identity, message = Masc.Keeper_gate_replay.approval_input evidence |> require "evidence identity" in
            if native then checkpoint else
            Masc.Keeper_approval_input_checkpoint.admit ~keeper_name:meta.name ~session_dir ~identity ~message
              (Masc.Keeper_turn_history.Full checkpoint) |> require "durable model evidence" in
      (match native_fixture with
       | Some (run, capture, executions) ->
         let check_runtime_selection () =
           check string "fixture primary differs from the runtime that actually yielded" "main"
             (Masc.Keeper_meta_contract.runtime_id_of_meta meta);
           check string "production direct-turn selection resumes actual fallback runtime" "official.gate-fixture"
             (Masc.Keeper_turn.For_testing.resolve_direct_turn_runtime_id ~meta ~resume_lane:None
                ~gate_resume:(Some admission) |> require "native resume runtime selection") in
         let continuation = Gate.official_client admission |> Option.get in
         let execution = Masc.Keeper_repetition_scope.Execution.direct_operation operation_id in
         Masc.Keeper_repetition_scope.Execution.resume execution continuation.frame |> require "restore original native scope";
         let prepared_target = Agent_core.Context.create () in
         Masc.Keeper_repetition_scope.Execution.prepare execution ~source:original.context
           ~target:prepared_target |> require "original observations survive stale canonical scope";
         let prior = Masc.Keeper_repetition_scope.load prepared_target |> require "prepared scope frame"
           |> fun frame -> Keeper_repetition_snapshot.observations frame
             ~scope:(Masc.Keeper_repetition_scope.Execution.scope execution)
           |> require "original scope observations" in
         check bool "prior applied effect remains in original scope" true
           (List.map (fun (observation : Keeper_repetition_snapshot.observation) ->
              observation.tool_name) prior = ["Write"]);
         let prepared_prompt = "Finish the original research\n\n[Retained paste correction]\nExact pasted context remains in this turn." in
         let model = Masc.Keeper_gate_replay.compose_model_message ~base_path
           ~user_message:prepared_prompt
           ~inputs:[ resolution_input_exn (Gate.resolution admission) !native_replay_delivery ] in
         (* Only an approved resolution can own a replay, so the unrelated
            input stays approved even when the admitted decision is a denial. *)
         let unrelated = { (Gate.resolution admission) with approval_id = "unrelated-repair";
           decision = Keeper_event_queue.Hitl_approved } in
         let unrelated_outcome = Masc.Keeper_gate_replay.Repair_required
           { operation = "tool_execute"; stage = Resolution_lookup; detail = "unrelated repair" } in
         let mixed = Masc.Keeper_gate_replay.compose_model_message ~base_path
           ~user_message:prepared_prompt
           ~inputs:
             [ resolution_input_exn (Gate.resolution admission) !native_replay_delivery
             ; resolution_input_exn unrelated (Some (unrelated.approval_id, unrelated_outcome)) ] in
         (match Gate.observe_native_input ~prepared:mixed ~config
           ~user_message:"Finish the original research" admission ~transmitted:mixed.text with
          | Error _ -> ()
          | Ok () -> fail "direct Gate accepted a second resolution with no evidence projection");
         (match !native_replay_delivery with
          | None | Some (_, Masc.Keeper_gate_replay.Not_applicable) ->
            let require_instruction_rejected label hitl_resolution =
              let wrong = Masc.Keeper_gate_replay.compose_model_message ~base_path
                ~user_message:prepared_prompt
                ~inputs:(Option.to_list hitl_resolution
                  |> List.map (fun resolution -> resolution_input_exn resolution None)) in
              match Gate.observe_native_input ~prepared:wrong ~config
                ~user_message:"Finish the original research" admission ~transmitted:wrong.text with
              | Error _ -> () | Ok () -> fail label in
            require_instruction_rejected "plain input without resolution was admitted" None;
            let wrong_resolution = {(Gate.resolution admission) with approval_id="another-approval"} in
            require_instruction_rejected "unrelated resolution identity was admitted" (Some wrong_resolution)
          | Some (_, outcome) ->
            let reread = Masc.Keeper_gate_replay.user_message_with_hitl_resolution ~base_path
              ~user_message:prepared_prompt (Some (Gate.resolution admission)) in
            check bool "fresh delivery and reread have distinct journal wording" true (model.text <> reread.text);
            let wrong = Masc.Keeper_gate_replay.append_model_evidence ~approval_id:"another-approval"
              ~user_message:prepared_prompt outcome in
            (match Gate.observe_native_input ~prepared:wrong ~config
               ~user_message:"Finish the original research" admission ~transmitted:wrong.text with
             | Error _ -> () | Ok () -> fail "unrelated replay identity was admitted"));
         let before = Fs_compat.load_file capture in
         let changed = {continuation with tool_surface_sha256=String.make 64 'f'} in
         let refused = run ~continuation:changed ~on_runtime_ready:check_runtime_selection ~goal:model.text ~on_transmitted:(fun _ -> fail "changed contract transmitted") () in
         let module Refusal = Keeper_official_client_session_refusal in
         let refusal = match refused.Masc.Keeper_codex_runtime.outcome.result with
           | Error e ->
             (match Refusal.of_core_error e with
              | Some Refusal.Gate_continuation_unresumable -> e
              | Some _ | None -> fail (Agent_core.Error.to_string e))
           | Ok _ -> fail "changed native Gate contract was admitted" in
         check string "changed surface is rejected before process dispatch" before (Fs_compat.load_file capture);
         let finish = Gate.finish_run ~config ~keeper_name ~operation_id in
         (match finish ~model_answered:true ~goes_on:true admission (Ok ()) with
          | Error _, Gate.Left -> ()
          | _ -> fail "a run that sent nothing took the decision");
         let rejected_before_send = Error (Agent_core.Error.Internal "fixture output rejected before transmission") in
         check bool "untransmitted failure preserves original error" true
           (finish ~model_answered:false ~goes_on:true admission rejected_before_send
            = (rejected_before_send, Gate.Left));
         check bool "untransmitted failure preserves Gate obligation" true
           ((Registry.direct_gate_obligations ~base_path ~keeper_name ~operation_id
             |> require "untransmitted obligations") <> []);
         check bool "a request that the client refused leaves its decision to the next turn" true
           ((Gate.failed_run_end ~config ~keeper_name ~run_error:refusal (admission, Gate.Left)
             |> require "refused continuation end")
            = Gate.Goes_to_next_turn (Refusal.to_string Refusal.Gate_continuation_unresumable));
         let waiting = Masc.Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name
           |> require "wake before transmission" in
         List.iter (fun (selection : Keeper_event_queue_state.pending_selection) ->
           match selection.source.payload with
           | Keeper_event_queue.Hitl_resolved resolution when resolution.approval_id = approval_id ->
             check bool "untransmitted input wake remains actionable" true
               ((Masc.Keeper_heartbeat_stimulus_intake.reconcile_spent_selection ~config ~keeper_name selection
                 |> require "untransmitted wake reconciliation")
                = Masc.Keeper_heartbeat_stimulus_intake.Selection_actionable)
           | _ -> ()) waiting;
         (* A request without [message] holds its original only in User_text
            blocks; the resumed adapter receives those blocks and the prepared
            resolution blocks, the same arguments Keeper_agent_run passes. *)
         let original_blocks = [Agent_core.Types.Text "Finish the original research"] in
         (* The flat string carries the original and the resolution fragment, and
            each replay also appends its own artifact marker block so a
            structured input keeps the exact owner (#52601). The marker is not
            part of the flat rendering: the fragment itself names the sha256. *)
         let resolution_block_text block = Agent_core.Types.text_of_content [block] in
         let instruction_blocks, marker_blocks =
           List.partition
             (fun block -> not (Tool_output.is_marker (resolution_block_text block)))
             model.resolution_blocks in
         check string "string input is the original followed by the same resolution fragments"
           (String.concat "\n\n"
              (prepared_prompt :: List.map resolution_block_text instruction_blocks))
           model.text;
         check bool "each extra resolution block is one replay artifact marker" true
           (List.length marker_blocks = List.length model.replay_evidence);
         (match model.replay_evidence with
          | [ evidence ] ->
            check bool "structured resume appends the block the Agent Core path appends" true
              (model.resolution_blocks = Masc.Keeper_gate_replay.append_model_evidence_block evidence [])
          | [] | _ :: _ :: _ -> ());
         if native_blocks then (
           match Gate.observe_native_input ~blocks:(original_blocks @ [Agent_core.Types.Text model.text])
                   ~prepared:model ~config ~user_message:"Finish the original research" admission
                   ~transmitted:model.text with
           | Error _ -> ()
           | Ok () -> fail "structured input repeating the original was admitted");
         let goal_blocks = if native_blocks then Some (original_blocks @ model.resolution_blocks) else None in
         let check_approval label expected =
           if one_shot then (
             let delivery = Masc.Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id
               |> require label in
             check bool label true (delivery.progress = expected)) in
         let resumed = run ~continuation ~goal_blocks ~goal:model.text ~on_transmitted:(fun _ ->
           Gate.observe_native_input ?blocks:goal_blocks ~prepared:model ~config ~user_message:"Finish the original research" admission ~transmitted:model.text
             |> require "actual native input transmission";
           check_approval "transmission leaves the approval usable in the resumed turn" Unspent) () in
         if native_resume_refused then (
           (* The app-server refuses the resumed Gate input for size (#50398).
              Nothing can carry the continuation, so the operation ends with
              that refusal, not as a Gate that failed to persist. *)
           let failure = match resumed.Masc.Keeper_codex_runtime.outcome.result with
             | Error (Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
                 {reason=Agent_core.Retry.Request_body_refused_by_provider {status=413}; _}) as failure) -> failure
             | Error e -> fail ("resume refusal lost its typed size: " ^ Agent_core.Error.to_string e)
             | Ok _ -> fail "a resume refused for input size completed" in
           check bool "refused resume keeps its own error and leaves its decision" true
             (finish ~model_answered:false ~goes_on:true admission (Error failure) = (Error failure, Gate.Left));
           check bool "refused resume leaves its Gate obligation undischarged" true
             ((Registry.direct_gate_obligations ~base_path ~keeper_name ~operation_id
               |> require "refused obligations") <> []);
           (match Masc.Keeper_official_client_session_store.load ~base_path ~keeper_name
                  |> require "refused native session" with
            | Some {Masc.Keeper_official_client_session_store.phase=Masc.Keeper_official_client_session_store.Recovery_required
                {failure=Masc.Keeper_official_client_session_store.Protocol_failed; _}; _} -> ()
            | Some _ | None -> fail "refused resume did not leave a Protocol_failed session record");
           let run_failure = (Keeper_request_failure.of_core_error failure).cause in
           match Gate.failed_run_end ~config ~keeper_name ~run_error:failure (admission, Gate.Left)
                 |> require "end of a resume refused for its size" with
           | Gate.Ends_with (Keeper_request_failure.Core {category=Agent_core.Error.Api_category; _} as cause) ->
             check bool "operation ends with the refusal itself" true (cause = run_failure)
           | Gate.Ends_with _ | Gate.Goes_to_next_turn _ ->
             fail "a refused Gate continuation ended with another cause than its refusal"
           | Gate.Stays_open -> fail "a refused official-client Gate continuation was suspended again")
         else (
         (match resumed.Masc.Keeper_codex_runtime.outcome.result with Ok _ -> () | Error e -> fail (Agent_core.Error.to_string e));
         if one_shot then (
           check bool "a turn that stopped for newer work takes its unused approval along" true
             (finish ~model_answered:true ~goes_on:true admission (Ok ()) = (Ok (), Gate.Taken_along));
           check_approval "what goes on can still make the call" Unspent);
         if native_output_rejected then (
           let rejected = Error (Agent_core.Error.Internal "fixture output rejected after native settlement") in
           check bool "output error survives durable Gate input settlement" true
             (finish ~model_answered:true ~goes_on:true admission rejected = (rejected, Gate.Received)))
         else check bool "settled native replay evidence" true
           (finish ~model_answered:true ~goes_on:false admission (Ok ()) = (Ok (), Gate.Received));
         check_approval "the settled turn closes its unused approval without a host replay" (Spent None);
         check int "original deferred effect call is never rerun" 1 !executions;
         let requests = In_channel.with_open_bin capture In_channel.input_lines |> List.map Yojson.Safe.from_string in
         let request name = List.filter (fun row -> Yojson.Safe.Util.member "method" row = `String name) requests in
         let gate_result = List.find (fun row -> Yojson.Safe.Util.member "id" row = `String "gate-call") requests in
         check bool "exact durable Gate receipt reaches the native model" true
           (Yojson.Safe.Util.(gate_result |> member "result" |> member "contentItems")
            = `List [`Assoc ["type", `String "inputText"; "text", `String deferred.raw_output]]);
         check int "one original native thread" 1 (List.length (request "thread/start"));
         let resume = List.hd (request "thread/resume") in
         check string "original native thread resumed" continuation.session_id Yojson.Safe.Util.(resume |> member "params" |> member "threadId" |> to_string);
         let turn = List.hd (List.rev (request "turn/start")) in
         let inputs = Yojson.Safe.Util.(turn |> member "params" |> member "input" |> to_list) in
         let expected_input_text = match goal_blocks with
           | Some blocks -> String.concat "\n" (List.map (fun block -> Agent_core.Types.text_of_content [block]) blocks)
           | None -> model.text in
         check bool "decoded native request contains the complete prepared replay input" true
           (List.exists (fun row -> Yojson.Safe.Util.member "text" row = `String expected_input_text) inputs);
         let wire_text = List.filter_map (fun row -> Yojson.Safe.Util.(member "text" row |> to_string_option)) inputs
           |> String.concat "\n" in
         let rec occurrences ?(pos=0) needle = match String_util.find_substring ~pos wire_text needle with
           | None -> 0 | Some at -> 1 + occurrences ~pos:(at + String.length needle) needle in
         check int "native model receives the original input once" 1 (occurrences "Finish the original research");
         check bool "native model receives each resolution fragment once" true
           (let fragments =
              List.filter
                (fun block -> not (Tool_output.is_marker (Agent_core.Types.text_of_content [block])))
                model.resolution_blocks in
            fragments <> [] && List.for_all (fun block ->
              occurrences (Agent_core.Types.text_of_content [block]) = 1) fragments))
       | None ->
      let run_error = Agent_core.Error.Internal "fixture run failed" in
      let run_failure = (Keeper_request_failure.of_core_error run_error).cause in
      let finish = Gate.finish_run ~config ~keeper_name ~operation_id in
      let end_of_a_failed_run decided =
        Gate.failed_run_end ~config ~keeper_name ~run_error decided
        |> require "end of a failed run" in
      check bool "a run that failed before it had the decision leaves it" true
        (finish ~model_answered:false ~goes_on:true admission (Error run_error)
         = (Error run_error, Gate.Left));
      check bool "a run that left the decision ends the request" true
        (end_of_a_failed_run (admission, Gate.Left) = Gate.Ends_with run_failure);
      Gate.discharge ~config ~keeper_name ~operation_id ~user_message:"Finish the original research"
        ~checkpoint admission |> require "discharge only admitted evidence";
      Gate.discharge ~config ~keeper_name ~operation_id ~user_message:"Finish the original research"
        ~checkpoint admission |> require "same admitted evidence survives a same-operation runtime setup retry";
      if one_shot then (
        (* The provider refused the first request, so the model read nothing,
           and no other runtime is left. *)
        check bool "an unanswered run that cannot go on leaves its decision" true
          (finish ~model_answered:false ~goes_on:false admission (Error run_error)
           = (Error run_error, Gate.Left));
        List.iter (fun model_answered ->
          check bool "a run that goes on elsewhere takes its unused approval along" true
            (finish ~model_answered ~goes_on:true admission (Error run_error)
             = (Error run_error, Gate.Taken_along))) [ false; true ];
        check bool "its request does not end" true
          (end_of_a_failed_run (admission, Gate.Taken_along) = Gate.Stays_open);
        let delivery = Masc.Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id
          |> require "approval after those runs" in
        check bool "none of these runs closed the approval" true (delivery.progress = Unspent);
        check bool "none of these runs settled the continuation slot" false
          (Masc.Keeper_approval_queue.continuation_settled_chat_projection_present
             ~base_path ~keeper_name ~approval_id));
      (* The run is over, or a server stop cut it. The request alone says what
         the run that goes on still owes. *)
      let taken_along = Gate.reload ~config ~keeper_name ~operation_id
        |> require "the approval that goes along" in
      check bool "only a call that the Keeper makes itself is still owed" one_shot
        (Option.is_some taken_along);
      let admission = Option.value taken_along ~default:admission in
      if human_review then (
        let cycle_grant = Masc.Keeper_gate.cycle_grant_of_resolution (Gate.resolution admission)
          |> Option.get in
        match request_review ~cycle_grant () with
        | Masc.Keeper_gate.Allow _ -> ()
        | Masc.Keeper_gate.Deferred _ | Masc.Keeper_gate.Unavailable _ ->
          fail "the run that goes on lost the approval of its call");
      (* A used approval is settled however the run ends. An unused one is
         closed by a run that was answered and has nothing left to do. *)
      let used = human_review in
      let ended = if used then Error run_error else Ok () in
      check bool "the last run settles the approval and keeps its result" true
        (finish ~model_answered:(not used) ~goes_on:used admission ended = (ended, Gate.Received));
      check bool "a request that is past its approval may wait for the next one" true
        (end_of_a_failed_run (admission, Gate.Received) = Gate.Stays_open));
      if not native_resume_refused then (
      check bool "all Gate obligations accounted" true
        ((Registry.direct_gate_obligations ~base_path ~keeper_name ~operation_id |> require "obligations") = []);
      check bool "the approval's continuation slot is settled" true
        (Masc.Keeper_approval_queue.continuation_settled_chat_projection_present
           ~base_path ~keeper_name ~approval_id);
      let selections = Masc.Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name |> require "remaining approval wake" in
      let approval_selection = List.find_opt (fun (selection : Keeper_event_queue_state.pending_selection) ->
        match selection.source.payload with
        | Keeper_event_queue.Hitl_resolved resolution -> resolution.approval_id = approval_id
        | _ -> false) selections in
      (match approval_selection with
       | None -> fail "fixture lost its pending Gate wake before reconciliation"
       | Some selection ->
         match Masc.Keeper_heartbeat_stimulus_intake.reconcile_spent_selection ~config ~keeper_name selection
           |> require "retire completed direct continuation wake" with
         | Masc.Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
           Alcotest.fail "unexpected tool-result selection"
         | Masc.Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged -> ()
         | Masc.Keeper_heartbeat_stimulus_intake.Selection_actionable
         | Masc.Keeper_heartbeat_stimulus_intake.Absent_grant_retired _ -> fail "completed Gate requested another model turn");
      if one_shot then (
        (match Masc.Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id
           |> require "the approval after its turn" with
         | { progress = Spent None; _ } -> ()
         | _ -> fail "the turn left its approval open or invented a result");
        let next =
          if human_review then request_review ()
          else Masc.Keeper_gate.decide ~keeper_always_allow:false one_shot_request in
        match next with
        | Masc.Keeper_gate.Deferred {approval_id=next; reason=Human_requested; _} ->
          check bool "the next identical call asks again" true (next <> approval_id)
        | _ -> fail "the next call reused the approval of an ended turn");
      Masc.Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"same-operation-completed"
        |> require "same operation completion" |> ignore)))

let test_edit_manifest_through_model_projection () =
  List.iter (fun fail_manifest ->
    with_exec_fixture ~always_allow:true "edit-model-manifest"
      (fun ~config ~meta ~publication_recovery ~ctx_work ->
        let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
          ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
          ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work () in
        Fun.protect ~finally:bundle.cleanup @@ fun () ->
        let edit = List.find (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name "Edit") bundle.tools in
        let target = playground_file ~config ~meta "manifest-edit.txt" in
        Fs_compat.save_file target "before\n";
        let store = Tool_blob_store.create ~base_path:config.base_path in
        let root = Tool_blob_store.root_dir store in
        let saved_root = root ^ ".fixture-saved" in
        let blocked = ref false in
        let invoke () = Agent_core.Tool.execute
          ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
          edit (`Assoc ["file_path", `String target;
            "old_string", `String "before"; "new_string", `String "after"]) in
        let result = Fun.protect ~finally:(fun () ->
          if !blocked then (Unix.unlink root; Unix.rename saved_root root))
          (fun () ->
            if fail_manifest then
              Masc.Keeper_tool_filesystem_runtime.For_testing.with_before_result_manifest
                (fun () ->
                  check string "file applied before manifest failure" "after\n" (Fs_compat.load_file target);
                  Unix.rename root saved_root;
                  Fs_compat.save_file root "manifest storage blocked";
                  blocked := true)
                invoke
            else invoke ()) in
        check string "edit happened exactly once" "after\n" (Fs_compat.load_file target);
        let refs = match fail_manifest, result with
          | false, Ok output ->
            (match Tool_output.decode_from_agent_core output.Agent_core.Types.content with
             | Tool_output.Decoded reference ->
               check string "model receives durable manifest" Tool_output.artifact_manifest_mime reference.mime
             | _ -> fail "successful Edit omitted durable manifest");
            let payload = structured_tool_output_exn ~base_path:config.base_path output.content in
            Tool_output.normalized_artifact_refs_in_json payload
          | true, Error error ->
            let payload = Yojson.Safe.from_string error.Agent_core.Types.message in
            check string "known applied effect reaches model error" "proven_post_effect"
              Yojson.Safe.Util.(member "effect_disposition" payload |> to_string);
            check bool "failure injection reached the manifest store" true !blocked;
            (match bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool "terminal boundary retains applied effect" true
                 (failure.effect_disposition = Tool_result.Proven_post_effect)
             | _ -> fail "post-effect manifest failure lost terminal evidence");
            Tool_output.normalized_artifact_refs_in_json payload
          | false, Error error -> fail error.Agent_core.Types.message
          | true, Ok _ -> fail "manifest storage failure was disguised as success" in
        check int "both snapshot handles retained" 2 (List.length refs);
        let bytes = List.map (fetch_artifact_exn ~base_path:config.base_path) refs in
        check (slist string String.compare) "snapshots retain exact before and after"
          ["before\n"; "after\n"] bytes)) [false; true]

;;

let test_peer_artifact_materializes_exact_binary () =
  with_exec_fixture ~process:true "peer-artifact" (fun ~config ~meta ~publication_recovery ~ctx_work ->
    Masc_test_deps.write_sandbox_image_catalog ~base_path:config.Masc.Workspace.base_path
      [ "base", "alpine:peer-fixture" ];
    let sender_id = Keeper_id.Uid.generate () and peer_id = Keeper_id.Uid.generate () in
    let sender = { meta with sandbox_profile = Keeper_types_profile_sandbox.Docker;
      sandbox_image = Some "base"; keeper_id = Some sender_id } in
    let peer = { sender with name = "receiving-peer"; keeper_id = Some peer_id } in
    (* The materialize write lands in the peer's own playground bind, which the
       sandbox creates when the peer registers; this fixture builds the peer
       inline, so it owns creating that root the same way. *)
    Fs_compat.mkdir_p (Masc.Keeper_sandbox.host_root_abs_of_meta ~config peer);
    let recovery = { publication_recovery with Publication_availability.keeper_name = peer.name } in
    let bytes = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let chunk = "/masc-work/receiving-peer/image\000\255" in
    let limit = Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes in
    let bytes = bytes ^ String.concat "" (List.init (limit / String.length chunk + 1) (fun _ -> chunk)) in
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let source_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config sender in
    Fs_compat.mkdir_p source_root;
    let source = Filename.concat source_root "generated.png" in
    Fs_compat.save_file source bytes;
    let sender_croot = Masc.Keeper_sandbox.container_root sender.name in
    let sender_host_root = Unix.realpath source_root in
    let peer_croot = Masc.Keeper_sandbox.container_root peer.name in
    let peer_host_root = Unix.realpath (Masc.Keeper_sandbox.host_root_abs_of_meta ~config peer) in
    let docker = Filename.concat config.base_path "docker" in
    let script = Sandbox_read_fixture.confined_file ~image:"alpine:peer-fixture"
      ~mounts:[sender_croot, sender_host_root; peer_croot, peer_host_root] in
    Fs_compat.save_file docker script; Unix.chmod docker 0o755;
    let previous_path = Sys.getenv "PATH" in
    let previous_fake = Sys.getenv_opt "MASC_TEST_FAKE_DOCKER_PATH" in
    Unix.putenv "PATH" (config.base_path ^ ":" ^ previous_path);
    Unix.putenv "MASC_TEST_FAKE_DOCKER_PATH" docker;
    Fun.protect ~finally:(fun () ->
      Unix.putenv "PATH" previous_path;
      Unix.putenv "MASC_TEST_FAKE_DOCKER_PATH" (Option.value ~default:"" previous_fake)) (fun () ->
    let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta:sender ~publication_recovery ~ctx_snapshot:ctx_work () in
    Fun.protect ~finally:bundle.cleanup @@ fun () ->
    let transfer = List.find (fun (tool : Agent_core.Tool.t) ->
        String.equal tool.schema.name "keeper_artifact_transfer") bundle.tools in
    let export () = Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        transfer (`Assoc ["action", `String "export"; "path", `String "generated.png"]) in
    let exported = match export () with
      | Ok output -> output | Error error -> fail error.Agent_core.Types.message in
    (* The export names the file by sha256 alone, so the model reads the
       result inline instead of through a result manifest. *)
    (match Tool_output.decode_from_agent_core exported.content with
     | Tool_output.Not_marker -> ()
     | Tool_output.Decoded _ | Tool_output.Invalid_marker _ ->
       fail "a sha256-only export result was replaced by a marker");
    let exported_json = Yojson.Safe.Util.member "artifact"
        (structured_tool_output_exn ~base_path:config.base_path exported.content) in
    let validate_input name args =
      let schema = match Masc.Keeper_tool_descriptor.descriptors_for_internal name with
        | [descriptor] -> descriptor.input_schema
        | _ -> fail ("canonical descriptor is missing: " ^ name) in
      match Masc.Tool_input_validation.validate_args ~schema ~name ~args () with
      | Ok forwarded -> forwarded
      | Error result -> fail (Tool_result.message result) in
    let delegate_args artifact =
      `Assoc ["target", `String peer.name;
              "prompt", `String "Reuse this PNG"; "artifacts", `List [artifact]] in
    let delegate_input = validate_input "masc_keeper_delegate" (delegate_args exported_json) in
    let open Yojson.Safe.Util in
    List.iter (fun artifact ->
      match Masc.Keeper_invocation_contract.request_of_json (delegate_args artifact) with
      | Ok _ -> fail "malformed exported reference was accepted"
      | Error (Masc.Keeper_invocation_contract.Invalid_wire_value { field; _ }) ->
        check string "rejection identifies the artifact item" "artifacts[0]" field
      | Error error ->
        fail ("malformed reference was refused for another reason: "
              ^ Masc.Keeper_invocation_contract.request_error_to_string error))
      [ `Assoc ["artifact", exported_json];
        `String (String.uppercase_ascii (to_string exported_json)) ];
    let request = match Masc.Keeper_invocation_contract.request_of_json
        delegate_input with
      | Ok request -> request | Error _ -> fail "typed artifact delegation rejected" in
    let reference = match Masc.Keeper_invocation_contract.artifacts request with
      | [reference] -> reference | _ -> fail "delegation lost reference" in
    check string "model-visible export names the complete binary"
      (Agent_core_sha256.hex bytes) (reference :> string);
    let write args = Masc.Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
        ~turn_sandbox_factory:None ~config ~meta:peer ~publication_recovery:recovery ~args () in
    let invoke path = Masc.Keeper_peer_artifact.handle ~config ~meta:peer
        ~turn_sandbox_factory:None ~write ~args:(validate_input "keeper_artifact_transfer"
          (`Assoc ["action", `String "materialize"; "path", `String path;
                   "artifact", Masc.Keeper_peer_artifact_ref.to_json reference])) in
    let recipient_bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta:peer ~publication_recovery:recovery ~ctx_snapshot:ctx_work () in
    Fun.protect ~finally:recipient_bundle.cleanup @@ fun () ->
    let recipient_transfer = List.find (fun (tool : Agent_core.Tool.t) ->
        String.equal tool.schema.name "keeper_artifact_transfer") recipient_bundle.tools in
    let receive () = Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        recipient_transfer (`Assoc ["action", `String "materialize"; "path", `String "received.png";
          "artifact", exported_json]) in
    (match receive () with
     | Ok _ -> () | Error error -> fail error.Agent_core.Types.message);
    let path = Filename.concat (Masc.Keeper_sandbox.host_root_abs_of_meta ~config peer) "received.png" in
    check string "binary exact" bytes (Fs_compat.load_file path);
    let repeat = match receive () with
      | Ok output -> structured_tool_output_exn ~base_path:config.base_path output.content
      | Error error -> fail error.Agent_core.Types.message in
    check bool "repeat is verified through actual model bridge" true (repeat |> member "verified" |> to_bool);
    check bool "repeat does not invoke writer" false (repeat |> member "write_attempted" |> to_bool);
    check bool "repeat receipt keeps the delegated artifact" true (Yojson.Safe.equal (member "artifact" repeat) exported_json);
    check string "recipient still has exact bytes" bytes (Fs_compat.load_file path);
    check bool "escape refused" true ((invoke "../outside.png").disposition <> Tool_result.Completed ());
    let room name = match Masc.Keeper_host_exchange.prepare ~base_path:config.base_path ~keeper:name with
      | Ok room -> Masc.Keeper_host_exchange.host_directory room
      | Error why -> fail (Masc.Keeper_host_exchange.error_message why) in
    let inbound name = Filename.concat (Filename.concat (room name) "to-keeper") "track.bin" in
    let secret = "only the receiving keeper\000\255" in
    Fs_compat.save_file (inbound sender.name) "another keeper's file";
    Fs_compat.save_file (inbound peer.name) secret;
    let call args = match Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        recipient_transfer args with
      | Ok output -> structured_tool_output_exn ~base_path:config.base_path output.content
      | Error error -> fail error.Agent_core.Types.message in
    let listed = call (`Assoc ["action", `String "host_list"]) in
    check (list string) "only this Keeper's incoming files" ["track.bin"]
      (listed |> member "files" |> to_list |> List.map (fun entry -> entry |> member "name" |> to_string));
    ignore (call (`Assoc ["action", `String "from_host"; "name", `String "track.bin";
                         "path", `String "received-private.bin"]));
    let received = Filename.concat peer_host_root "received-private.bin" in
    check string "selected Keeper receives its own complete bytes" secret (Fs_compat.load_file received);
    let deliver () = call (`Assoc ["action", `String "to_host"; "name", `String "answer.bin";
                                  "path", `String "received-private.bin"]) in
    ignore (deliver ()); ignore (deliver ());
    let answer = Filename.concat (Filename.concat (room peer.name) "from-keeper") "answer.bin" in
    check string "host can reopen the exact answer" secret (Fs_compat.load_file answer);
    check bool "other Keeper's outgoing directory is independent" false
      (Sys.file_exists (Filename.concat (Filename.concat (room sender.name) "from-keeper") "answer.bin"));
    check bool "private file absent from peer blob store" true
      (Tool_blob_store.fetch store ~sha256:(Agent_core_sha256.hex secret) = Ok None);
    (* The same transfer tool reaches an operator-selected folder on the
       host. The Docker fixture above knows only the two sandbox trees. *)
    let shared = Filename.concat config.base_path "Shared" in
    Fs_compat.mkdir_p (Filename.concat shared "renders");
    let grant name uid access =
      Masc.Keeper_storage.{ keeper = Result.get_ok (Keeper_id.Keeper_name.of_string name); uid; access }
    in
    (match Masc.Keeper_storage.set ~base_path:config.base_path ~name:"studio" ~path:shared
             ~grants:[grant peer.name peer_id Read_write; grant sender.name sender_id Read] with
     | Ok () -> ()
     | Error reason -> fail (Masc.Keeper_storage.error_message reason));
    let storage = ["storage", `String "studio"; "directory", `String "renders"] in
    let listing = call (`Assoc ["action", `String "storage_list"]) in
    check bool "writer sees only alias and access" true
      (Yojson.Safe.equal (listing |> member "storages")
         (`List [`Assoc ["name", `String "studio"; "access", `String "read_write"]]));
    let sent = call (`Assoc (storage @ ["action", `String "to_storage";
                         "path", `String "received-private.bin"; "name", `String "take.bin"])) in
    let by_reader fields = Agent_core.Tool.execute
        ~invocation:(composition_invocation ~completion:Agent_core.Tool_contract.Continue_after_success)
        transfer (`Assoc (storage @ fields)) in
    let available = match by_reader ["action", `String "storage_files"] with
      | Ok output -> structured_tool_output_exn ~base_path:config.base_path output.content
      | Error error -> fail error.Agent_core.Types.message in
    check (list string) "reader browses the shared folder" ["take.bin"]
      (available |> member "files" |> to_list |> List.map (fun entry -> entry |> member "name" |> to_string));
    let fetch digest = by_reader ["action", `String "from_storage"; "path", `String "shared.bin";
                                   "name", `String "take.bin"; "sha256", digest] in
    let target = Filename.concat source_root "shared.bin" in
    check bool "mismatched digest refused" true (Result.is_error (fetch (`String (String.make 64 '0'))));
    check bool "invalid transfer never reached sandbox writer" false (Sys.file_exists target);
    (match fetch (member "sha256" sent) with
     | Ok _ -> ()
     | Error error -> fail error.Agent_core.Types.message);
    check string "reader received exact shared bytes" secret (Fs_compat.load_file target);
    check bool "reader cannot publish" true
      (Result.is_error (by_reader ["action", `String "to_storage"; "path", `String "shared.bin"]));
    check bool "no peer blob from shared folder" true
      (Tool_blob_store.fetch store ~sha256:(Agent_core_sha256.hex secret) = Ok None);
    let sha256 = (reference :> string) in
    let blob = Filename.concat (Filename.concat (Tool_blob_store.root_dir store) (String.sub sha256 0 2)) sha256 in
    Fs_compat.save_file blob "corrupted";
    check bool "corrupt reference refused" true ((invoke "corrupt.png").disposition <> Tool_result.Completed ())))


let test_peer_delegate_schema_reaches_model_wires () =
  with_exec_fixture "peer-delegate-schema" (fun ~config ~meta ~publication_recovery ~ctx_work ->
    let descriptor = match Masc.Keeper_tool_descriptor.descriptors_for_internal "masc_keeper_delegate" with
      | [descriptor] -> descriptor | _ -> fail "canonical delegate descriptor is missing" in
    let expected = descriptor.input_schema in
    let member = Yojson.Safe.Util.member in
    let properties = member "properties" expected in
    check string "artifact items are sha256 strings in the declared tool contract" "string"
      (properties |> member "artifacts" |> member "items" |> member "type" |> Yojson.Safe.Util.to_string);
    (* [target] is the receiving Keeper's name, a JSON string with no fields. *)
    let target_is_keeper_name schema =
      let target = schema |> member "properties" |> member "target" in
      member "type" target = `String "string" && member "properties" target = `Null in
    check bool "target is declared as the Keeper name string" true
      (target_is_keeper_name expected);
    let bundle = Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
        ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
        ~config ~meta ~publication_recovery ~ctx_snapshot:ctx_work () in
    Fun.protect ~finally:bundle.cleanup @@ fun () ->
    let bundled = List.find (fun (tool : Agent_core.Tool.t) ->
        String.equal tool.schema.name "masc_keeper_delegate") bundle.tools in
    let plain = Masc.Tool_bridge.agent_core_tool_of_masc
        ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Serial)
        ~name:"masc_keeper_delegate" ~description:descriptor.description ~input_schema:expected
        (fun input -> Tool_result.make_ok ~tool_name:"masc_keeper_delegate" ~start_time:(Tool_timing.start ()) ~data:input ()) |> Result.get_ok in
    let erased = Agent_core.Tool.create ~name:plain.schema.name
        ~description:plain.schema.description ~parameters:plain.schema.parameters
        (fun _ -> Ok { Agent_core.Types.content = "unused"; content_blocks = None; _meta = None }) in
    let fingerprint tool = Masc.Keeper_official_client_session_store.tool_surface_sha256
        ~native_posture:Runtime_native_tools.Native_read [tool] in
    check bool "client session identity detects lost nested artifact contract" true
      (fingerprint plain <> fingerprint erased);
    check string "same delegate contract has one client session identity"
      (fingerprint plain) (fingerprint bundled);
    List.iter (fun (label, tool) ->
      let check_schema boundary observed =
        check bool (label ^ " retains full delegate schema at " ^ boundary) true
          (Yojson.Safe.equal expected observed);
        check bool (label ^ " declares target as the Keeper name string at " ^ boundary) true
          (target_is_keeper_name observed) in
      check_schema "Agent Core tool" (member "input_schema" (Agent_core.Tool.schema_to_json tool));
      let provider = Llm_provider.Provider_config.make
          ~kind:Llm_provider.Provider_config.OpenAI_compat ~model_id:"delegate-schema-fixture"
          ~base_url:"https://fixture.invalid"
          ~model_capabilities_override:Llm_provider.Capabilities.openai_compat_chat_capabilities () in
      let request = Llm_provider.Backend_openai.build_request ~config:provider
          ~messages:[Llm_provider.Types.user_msg "Delegate the exported file"]
          ~tools:[Agent_core.Tool.schema_to_json tool] () |> Yojson.Safe.from_string in
      let api_tool = request |> member "tools" |> Yojson.Safe.Util.to_list |> List.hd in
      check_schema "OpenAI request" (api_tool |> member "function" |> member "parameters");
      let dynamic = Masc.Keeper_official_client_host.dynamic_tools ~continuation_channel:None ~result_scope:None
          ~arrived_stimuli:Masc.Keeper_official_client_host.Arrived_stimuli_disabled
          ~content_transport:Runtime_official_client_tool.Codex
          ~accepts_image_input:true
          ~tool_approval:None ~runtime_label:"schema-fixture" ~keeper_name:meta.name
          ~turn_count:1 ~tools:[tool] ~loading_plan:Masc.Keeper_official_client_host.All_on_demand ~hooks:Agent_core.Hooks.empty
          ~event_bus:None ~context_injector:None
          ~context:(Some (Agent_core.Context.create_sync ()))
          ~terminal_effect_state:bundle.terminal_effect_state
          ~terminal_error:(ref None) ~pre_tool_rejects:(ref []) ~raw_trace_run:None () in
      match dynamic with
      | Ok ([dynamic], _) -> check_schema "official-client dynamic definition" dynamic.input_schema
      | Ok _ -> fail "expected one official-client delegate definition"
      | Error error -> fail (Agent_core.Error.to_string error))
      ["actual Keeper bundle", bundled; "plain MASC bridge", plain])
let test_binary_write_reference_survives_replay () =
  with_exec_fixture "binary-write-reference" (fun ~config ~meta ~publication_recovery ~ctx_work:_ ->
    let bytes = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let reference = Tool_blob_store.put_durable store ~bytes ~mime:"image/png" in
    let target = playground_file ~config ~meta "received.png" in
    let input = `Assoc (["requested_target", `String target;
       "effect", `Assoc ["operation", `String "atomic_replace_entry"]]
       @ Masc.Keeper_write_content.fields (Masc.Keeper_write_content.Artifact reference)) in
    let encoded = Yojson.Safe.to_string input in
    check bool "binary never enters approval JSON" false (String_util.contains_substring encoded bytes);
    let persisted = Filename.concat config.base_path "approved-write.json" in
    (match Fs_compat.save_file_atomic persisted encoded with Ok () -> () | Error detail -> fail detail);
    let replay_args = match Masc.Keeper_tool_filesystem_runtime.replay_args_of_gate_input
        (Yojson.Safe.from_string (Fs_compat.load_file persisted)) with
      | Ok args -> args | Error detail -> fail detail in
    let invoke () = Masc.Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
        ~turn_sandbox_factory:None ~config ~meta ~publication_recovery ~args:replay_args () in
    (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual with
     | Ok _ -> () | Error detail -> fail detail);
    let approval_id = match Masc.Keeper_gate.decide ~keeper_always_allow:false
        {keeper_name=meta.name; operation=Masc.Keeper_gate.filesystem_write_gate_operation;
         input; call_summary=Some "binary artifact replay"; sandbox_profile=None;
         base_path=config.base_path; causal_context=None; task_id=None; continuation_channel=None} with
      | Masc.Keeper_gate.Deferred {approval_id; _} -> approval_id
      | Masc.Keeper_gate.Allow _ -> fail "binary approval unexpectedly allowed"
      | Masc.Keeper_gate.Unavailable reason -> fail (Masc.Keeper_gate.unavailable_reason_to_string reason) in
    check bool "deferred file absent" false (Sys.file_exists target);
    Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
    (match Masc.Keeper_approval_queue.install_persistence ~base_path:config.base_path with
     | Ok _ -> () | Error e -> fail (Masc.Keeper_approval_queue_result.install_error_to_string e));
    (match Masc.Keeper_approval_queue.resolve_with_policy ~base_path:config.base_path ~id:approval_id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Auto_judge () with
     | Ok _ -> () | Error e -> fail (Masc.Keeper_approval_queue.resolve_error_to_string e));
    let resolution : Keeper_event_queue.hitl_resolution = {approval_id;
      decision=Keeper_event_queue.Hitl_approved;
      channel=Keeper_continuation_channel.unrouted "binary replay test"} in
    let grant = match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
      | Some grant -> grant | None -> fail "missing approved grant" in
    (match Masc.Keeper_gate_replay.replay_approved_effect ~config ~meta ~publication_recovery
       ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
       ~release_post:no_answer_cable
       ~grant ~approval_id () with
     | Masc.Keeper_gate_replay.Applied _ -> ()
     | outcome -> fail (Masc.Keeper_gate_replay.outcome_to_string outcome));
    check string "recipient PNG bytes exact" bytes (Fs_compat.load_file target);
    let blob = Filename.concat (Filename.concat (Tool_blob_store.root_dir store)
       (String.sub reference.sha256 0 2)) reference.sha256 in
    Fs_compat.save_file blob "corrupt";
    check bool "replay fails on corrupt content" true ((invoke ()).disposition <> Tool_result.Completed ());
    check string "corrupt replay leaves recipient intact" bytes (Fs_compat.load_file target))
;;

(* F016: the content_artifact branch of [Keeper_write_content.of_args] matched
   the literal string "overwrite" while the no-content branch already asked
   [Keeper_tool_write_mode.of_args]. Two readers of one member disagreed: the
   typed parser lowercases before matching and reports an unknown or
   non-string mode through [rejection_message], the literal arm accepted only
   the exact spelling and answered every other input with one hand-written
   sentence. This proves the artifact branch now gives the parser's verdict:
   "Overwrite" decodes to Overwrite, an unknown spelling and a non-string
   member both carry the parser's rejection text (byte-identical to what the
   no-content branch says for the same input), and a real but wrong mode names
   itself. On origin/main the first check gets an Error and the rejection
   texts differ, so this test fails there. *)
let test_write_content_artifact_mode_uses_typed_parser () =
  let reference = match Tool_output.make_artifact_ref ~sha256:(String.make 64 'b')
      ~bytes:4 ~preview:"" ~mime:"image/png" with
    | Ok reference -> reference
    | Error error -> fail (Tool_output.make_error_to_string error) in
  let artifact_args mode = `Assoc (("mode", mode)
      :: Masc.Keeper_write_content.fields (Masc.Keeper_write_content.Artifact reference)) in
  let invalid_detail label = function
    | Error (Masc.Keeper_write_content.Invalid detail) -> detail
    | Error (Masc.Keeper_write_content.Unavailable detail) -> fail (label ^ ": unexpected Unavailable " ^ detail)
    | Ok (Masc.Keeper_write_content.Artifact _) -> fail (label ^ ": unexpectedly accepted the artifact")
    | Ok (Masc.Keeper_write_content.Text _) -> fail (label ^ ": unexpectedly decoded text")
    | Ok Masc.Keeper_write_content.Patch_input -> fail (label ^ ": unexpectedly decoded patch input") in
  (match Masc.Keeper_write_content.of_args (artifact_args (`String "Overwrite")) with
   | Ok (Masc.Keeper_write_content.Artifact decoded) ->
     check bool "case-folded overwrite keeps the same reference" true (decoded = reference)
   | other -> fail ("case-folded overwrite: " ^ invalid_detail "case-folded overwrite" other));
  List.iter (fun (label, mode) ->
      let artifact_verdict = invalid_detail label (Masc.Keeper_write_content.of_args (artifact_args mode)) in
      let no_content_verdict = invalid_detail label
          (Masc.Keeper_write_content.of_args (`Assoc ["mode", mode])) in
      check string (label ^ ": artifact branch repeats the typed parser rejection")
        no_content_verdict artifact_verdict;
      check string (label ^ ": rejection is the parser's own text")
        (Masc.Keeper_tool_write_mode.rejection_message
           (match mode with `String raw -> raw | other -> Yojson.Safe.to_string other))
        artifact_verdict)
    ["unknown spelling", `String "apend"; "non-string mode", `List [`String "overwrite"]];
  let append_verdict = invalid_detail "append"
      (Masc.Keeper_write_content.of_args (artifact_args (`String "append"))) in
  check bool "append with an artifact names the mode it saw" true
    (String_util.contains_substring append_verdict "\"append\"");
  check bool "append with an artifact is not the unknown-mode rejection" false
    (String.equal append_verdict (Masc.Keeper_tool_write_mode.rejection_message "append"))
;;

(* The fixture's sandbox removal is tried again after a failure, and one that
   keeps failing is the case's own, on its last answer. *)
let test_fixture_sandbox_removal_is_tried_again () =
  let attempts = ref 0 in
  let answer =
    Masc_test_deps.repeat_until_ok ~attempts:Masc_test_deps.teardown_attempts (fun () ->
      incr attempts;
      if !attempts < Masc_test_deps.teardown_attempts then Error "docker ps timed out" else Ok ())
  in
  check (result unit string) "a removal that succeeds on a later attempt is a pass" (Ok ()) answer;
  check int "every attempt up to the successful one was made" Masc_test_deps.teardown_attempts !attempts
;;

let test_fixture_sandbox_removal_keeps_its_last_failure () =
  let attempts = ref 0 in
  let answer =
    Masc_test_deps.repeat_until_ok ~attempts:Masc_test_deps.teardown_attempts (fun () ->
      incr attempts;
      Error (Printf.sprintf "docker ps timed out on attempt %d" !attempts))
  in
  check (result unit string) "a removal that keeps failing is its last failure"
    (Error (Printf.sprintf "docker ps timed out on attempt %d" Masc_test_deps.teardown_attempts))
    answer;
  check int "no attempt follows the last" Masc_test_deps.teardown_attempts !attempts
;;

let () =
  Masc_test_deps.init_unified_tool_registry ();
  run "Keeper_tool_dispatch_runtime" [
    ("peer_artifacts", [test_case "materializes exact binary through recipient write" `Quick test_peer_artifact_materializes_exact_binary]);
    ("peer_delegate_schema", [test_case "nested artifact and target schemas reach API and official clients" `Quick test_peer_delegate_schema_reaches_model_wires]);
    ("binary_write", [
      test_case "reference persists and replays exact bytes" `Quick test_binary_write_reference_survives_replay;
      test_case "artifact mode is judged by the typed write-mode parser" `Quick test_write_content_artifact_mode_uses_typed_parser]);
    ("direct_gate_resume", [
      test_case "retention IO repair recovers exact original history before replay" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true ~recover_retention:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "an Agent Core request makes its approved call itself" `Quick
        (test_direct_gate_current_history_resume ~one_shot:`Ordinary Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "an Agent Core request keeps its human review until its run ends" `Quick
        (test_direct_gate_current_history_resume ~one_shot:`Human_review Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "native one-shot approval delivers input and preserves exact grant" `Quick
        (test_direct_gate_current_history_resume ~native:true ~one_shot:`Ordinary Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "native Gate expires an unused human review only when the resumed turn settles" `Quick
        (test_direct_gate_current_history_resume ~native:true ~one_shot:`Human_review Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "native Gate input settles despite rejected output" `Quick
        (test_direct_gate_current_history_resume ~native:true ~native_output_rejected:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "official-client Gate resume refused for input size ends with that refusal" `Quick
        (test_direct_gate_current_history_resume ~native:true ~native_resume_refused:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "official-client structured Gate input sends the original once with its resolution" `Quick
        (test_direct_gate_current_history_resume ~native:true ~native_blocks:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "official-client Gate resumes original native session and exact replay" `Quick
        (test_direct_gate_current_history_resume ~native:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "a heartbeat cycle resolves an approved Gate before its turn" `Quick
        (test_direct_gate_current_history_resume ~through_cycle:true ~native:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "official-client Gate preserves authoritative denial" `Quick
        (test_direct_gate_current_history_resume ~native:true (Keeper_approval_queue_rules_types.Decision.Reject "declined by authority"));
      test_case "unavailable Gate authority retains original input and runtime suffix" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "unprepared Gate recovers original input after authority repair" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~recover_binding:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "unprepared Gate recovers frozen runtime suffix after authority repair" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~recover_binding:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "failed producer captured checkpoint survives unavailable source and original runtime suffix" `Quick
        (test_direct_gate_current_history_resume ~failed_producer:true ~source_unavailable:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "returned Agent Core checkpoint survives unavailable source store at Gate yield" `Quick
        (test_direct_gate_current_history_resume ~source_unavailable:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "returned native settlement survives unavailable source store at Gate yield" `Quick
        (test_direct_gate_current_history_resume ~source_unavailable:true ~native:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "unprepared native Gate rejects a later independent native session" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~advance_native:true ~native:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "unprepared native Gate recovers original runtime and session after authority repair" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~recover_binding:true ~native:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "unretained checkpoint keeps frozen runtime suffix without replay" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "new Gate and runtime failure retain both obligations" `Quick
        (test_direct_gate_current_history_resume ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "pending original bytes survive rolling checkpoint pruning during retention outage" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true ~recover_retention:true ~retention_rollover:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "checkpoint retention failure preserves nonterminal original input" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "approved Gate resumes same input with newer history and exact replay" `Quick
        (test_direct_gate_current_history_resume Keeper_approval_queue_rules_types.Decision.Approve);
      test_case "denied Gate resumes same input with authoritative denial" `Quick
        (test_direct_gate_current_history_resume (Keeper_approval_queue_rules_types.Decision.Reject "declined by authority"));
    ]);
    ("execute_keeper_tool_call_for_capability_surface_with_outcome", [
      test_case "public Read rejects unsupported range fields" `Quick
        test_public_read_rejects_unsupported_range_fields;
      test_case "keeper_tasks_list refuses an undeclared owner" `Quick
        test_tasks_list_refuses_an_undeclared_owner;
      test_case "Write refuses an undeclared mode" `Quick
        test_write_refuses_an_undeclared_mode;
      test_case "public Read rejects offset without dispatch enrichment" `Quick
        test_public_read_accepts_offset_without_enrichment;
      test_case "surface Read rejects duplicate dispatch fields" `Quick
        test_surface_read_rejects_duplicate_dispatch_fields;
      test_case "Discord local read survives inbox failure" `Quick
        test_discord_surface_read_remains_available_during_inbox_failure;
      test_case "Discord surface Read preserves REST failure causes" `Quick
        test_discord_surface_read_rest_failure_causes;
      test_case "Discord surface Read selects typed channel causes" `Quick
        test_discord_surface_read_channel_selection_causes;
      test_case "Slack thread Read refuses bad input before any I/O" `Quick
        test_slack_thread_read_refuses_bad_input_before_any_io;
      test_case "emoji Read goes to the surface it names" `Quick
        test_emoji_read_goes_to_the_surface_it_names;
      test_case "messages are read from the surface they name" `Quick
        test_messages_read_goes_to_the_surface_it_names;
      test_case "Slack thread Read maps REST errors to tool error codes" `Quick
        test_slack_thread_read_rest_errors_map_to_codes;
      test_case "Discord server lists join ids and names" `Quick
        test_discord_server_lists_join_ids_and_names;
      test_case "a live Discord read names its writers" `Quick
        test_discord_live_read_names_its_writers;
      test_case "missing file is failure" `Quick
        test_execute_with_outcome_missing_file_is_failure;
      test_case "initializing recovery isolates only publication writes" `Quick
        test_initializing_recovery_isolates_only_publication_writes;
      test_case "identical Keeper invocations join across production boundaries" `Quick
        test_identical_keeper_invocations_join_across_production_boundaries;
      test_case "native filesystem approval preserves producer boundary" `Quick
        test_native_filesystem_approval_preserves_producer_boundary;
      test_case "Edit manifest survives complete model projection" `Quick
        test_edit_manifest_through_model_projection;
      test_case "Manual Gate does not defer internal memory write" `Quick
        test_manual_gate_does_not_defer_internal_memory_write;
      test_case "initialization crash is redacted from tool output" `Quick
        test_publication_initialization_crash_is_redacted;
      test_case "reconciliation evidence is redacted from tool output" `Quick
        test_publication_reconciliation_evidence_is_redacted;
      test_case "registry evidence is redacted from tool output" `Quick
        test_publication_registry_evidence_is_redacted;
      test_case "publication Write rereads provider after initialization" `Quick
        test_publication_write_rereads_live_provider_after_initialization;
      test_case "publication Write cancellation releases exact lane" `Quick
        test_publication_write_cancellation_releases_exact_lane;
      test_case "committed publication preserves cleanup failure truth" `Quick
        test_real_publication_release_failure_preserves_effect_truth;
      test_case "directory publication preserves cleanup failure truth" `Quick
        test_real_directory_release_failure_preserves_effect_truth;
      test_case "workspace memory read dispatch preserves shared attribution" `Quick
        test_workspace_memory_read_dispatch;
      test_case "model-visible local tools dispatch to runtime handlers" `Quick
        test_model_visible_local_tools_dispatch_to_runtime_handlers;
      test_case "Grep resolves a relative path against cwd" `Quick
        test_grep_resolves_relative_path_against_cwd;
      test_case "constitution tools dispatch by name" `Quick
        test_constitution_tools_dispatch_by_name;
      test_case "constitution removal leaves a reasoned digest" `Quick
        test_constitution_remove_leaves_a_reasoned_digest;
      test_case "later Keeper reads removal history" `Quick
        test_constitution_history_is_visible_to_later_keeper;
      test_case "keeper_task_claim accepts explicit task_id" `Quick
        test_keeper_task_claim_accepts_specific_task_id;
      test_case "keeper_task_claim rejects unclaimable or malformed explicit task_id without auto-claim" `Quick
        test_keeper_task_claim_explicit_unclaimable_rejects_without_auto_claim;
      test_case "keeper_task_claim with omitted task_id auto-claims highest priority" `Quick
        test_keeper_task_claim_omitted_task_id_auto_claims_highest_priority;
      test_case "unknown tool returns exact error" `Quick
        test_unknown_tool_returns_exact_error;
      test_case "model-visible WebSearch reaches misc runtime" `Quick
        test_model_visible_web_search_dispatches_to_misc_runtime;
      test_case "model-visible WebFetch reaches misc runtime" `Quick
        test_model_visible_web_fetch_dispatches_to_misc_runtime;
      test_case "model-visible masc_ask records the question" `Quick
        test_model_visible_masc_ask_records_the_question;
      test_case "public WebFetch rejects localhost after Gate" `Quick
        test_public_masc_web_fetch_rejects_localhost_after_gate;
      test_case "Manual Gate defers web tools before network" `Quick
        test_manual_gate_defers_web_tools_before_network;
      test_case "approved WebSearch grant executes exact request" `Quick
        test_approved_web_search_grant_executes_exact_request;
      test_case "approved WebSearch replays without model resubmission" `Quick
        test_approved_web_search_replays_without_model_resubmission;
      test_case "fresh approval cohort spends each exact grant once" `Quick
        test_fresh_approval_cohort_replays_each_exact_grant;
      test_case "approved reviewed calls share a turn" `Quick
        test_reviewed_calls_share_a_turn;
      test_case "cohort repair preserves completed prefix and unstarted suffix" `Quick
        test_cohort_repair_retains_completed_prefix_and_unstarted_suffix;
      test_case "durable connector replay settles terminal turn" `Quick
        test_durable_connector_replay_settles_terminal_turn;
      test_case "blob failure repairs journal without second effect" `Quick
        test_blob_failure_repairs_journal_without_second_effect;
      test_case "journal failure retries only persistence" `Quick
        test_journal_failure_retries_only_persistence;
      test_case "unknown effect is durable and not replayed" `Quick
        test_unknown_effect_is_durable_and_not_replayed;
      test_case "consumed outcome gap settles indeterminate" `Quick
        test_consumed_without_outcome_is_terminal_indeterminate;
      test_case "interrupted review leaves the approval of a post" `Quick
        test_interrupted_review_leaves_the_approval_of_a_post;
      test_case "unsupported approval retains exact model-issued path" `Quick
        test_unsupported_approved_operation_retains_exact_model_issued_path;
      test_case "task FSM errors require explicit failure_class" `Quick
        test_tool_result_does_not_infer_task_fsm_rejections_from_message;
      test_case "Manual Gate defers tool_execute before process" `Quick
        test_manual_gate_defers_tool_execute_before_process;
      test_case "approved background Execute refused start settles failed" `Quick
        test_approved_background_execute_refused_start_settles_failed;
      test_case "approved background Execute starts on a worker" `Quick
        test_approved_background_execute_starts_on_a_worker;
      test_case "tool_execute raw cmd requires typed Shell IR" `Quick
        test_tool_execute_raw_cmd_requires_typed_shell_ir;
      test_case "tool_execute command form is admitted and runs" `Quick
        test_tool_execute_command_form_is_admitted_and_runs;
      test_case "tool_execute empty input names all three forms" `Quick
        test_tool_execute_empty_input_names_both_forms;
      test_case "name entry checks an internal model name" `Quick
        test_name_entry_checks_an_internal_model_name;
      test_case "name entry refuses names the model never sees" `Quick
        test_name_entry_refuses_names_the_model_never_sees;
      test_case "name entry checks a call once" `Quick
        test_name_entry_checks_a_call_once;
      test_case "bundle checks a call once" `Quick
        test_bundle_checks_a_call_once;
      test_case "Agent Core handler threads Eio context to keeper dispatch" `Quick
        test_agent_core_handler_threads_eio_context_to_keeper_dispatch;
      test_case "Agent Core handler broadcasts the keeper turn asked per call" `Quick
        test_agent_core_handler_broadcasts_the_keeper_turn_asked_per_call;
      test_case "registered dispatch does not require masc_ prefix" `Quick
        test_registered_tool_dispatch_without_masc_prefix;
      test_case "registered dispatch preserves workflow failure class" `Quick
        test_registered_dispatch_preserves_workflow_failure_class;
      test_case "success payload containing error data stays success" `Quick
        test_success_payload_with_error_data_stays_success;
      test_case "malformed JSON-looking success stays success" `Quick
        test_malformed_json_looking_success_stays_success;
      test_case "only typed producer failure is failure" `Quick
        test_only_typed_producer_failure_is_failure;
      test_case "SDK yield carries the exact checkpoint boundary" `Quick
        (test_cooperative_boundary_result ~with_sink:true ~fail_sink:false);
      test_case "in-memory SDK boundary does not imply a checkpoint sink" `Quick
        (test_cooperative_boundary_result ~with_sink:false ~fail_sink:false);
      test_case "failed checkpoint sink cannot publish a yielded boundary" `Quick
        (test_cooperative_boundary_result ~with_sink:true ~fail_sink:true);
      test_case "deferred WebSearch keeps the turn going" `Quick
        test_deferred_web_search_keeps_the_turn_going;
      test_case "a turn past the input limit rolls over at the tool boundary" `Quick
        test_a_turn_past_the_input_limit_rolls_over_at_the_tool_boundary;
      test_case "the rollover closes nothing it cannot count" `Quick
        test_the_rollover_closes_nothing_it_cannot_count;
      test_case "a deferred result at the same boundary stays a wait" `Quick
        test_a_deferred_result_at_the_same_boundary_stays_a_wait;
      test_case "a continuing turn rolls over again only when the size signal could not run" `Quick
        test_a_continuing_turn_rolls_over_again_only_when_the_size_signal_could_not_run;
      test_case "a boundary before any answer of its invocation closes nothing" `Quick
        test_a_boundary_before_any_answer_of_its_invocation_closes_nothing;
      test_case "mid-attempt failover uses the active binding input limit" `Quick
        test_mid_attempt_failover_uses_active_binding_input_limit;
      test_case "opens_turn_for_request handles equal boundary after rollover" `Quick
        test_opens_turn_for_request_handles_equal_boundary_after_rollover;
      test_case "invalid surface input stays correction-capable" `Quick
        test_invalid_surface_post_input_stays_correction_capable;
      test_case "memory calls in a mixed batch answer the model whatever they committed" `Quick
        test_memory_calls_in_a_mixed_batch_answer_the_model_whatever_they_committed;
      test_case "a failed memory call never ends the turn" `Quick
        test_a_failed_memory_call_never_ends_the_turn;
      test_case "surface append failure is not terminal completion" `Quick
        test_surface_post_append_failure_does_not_complete_terminal_effect;
      test_case "frozen surface rejects a registered-only tool" `Quick
        test_frozen_surface_direct_dispatch_rejects_registered_only_tool;
      test_case "frozen surface rejection names the inventory reason" `Quick
        test_frozen_surface_rejection_names_the_inventory_reason;
      test_case "frozen surface accepts its exact descriptor" `Quick
        test_frozen_surface_direct_dispatch_accepts_included_exact_descriptor;
      test_case "frozen surface rejects a same-id counterfeit descriptor" `Quick
        test_frozen_surface_rejects_same_id_counterfeit_descriptor;
      test_case "production frozen bundle executes public Read" `Quick
        test_frozen_surface_production_bundle_executes_public_read;
      test_case "frozen surface rejects a non-exposed descriptor alias" `Quick
        test_frozen_surface_name_dispatch_rejects_non_exposed_alias;
      test_case "direct Execute artifact manifest survives maintenance" `Quick
        test_direct_execute_artifact_manifest_survives_maintenance;
      test_case "direct Execute artifact failure closes official-client loop" `Quick
        test_direct_execute_post_effect_artifact_failure_closes_official_client_loop;
      test_case "direct pre-effect and read-only failures remain correction-capable" `Quick
        test_direct_pre_effect_and_readonly_failures_remain_correction_capable
]);
    ("exact_registered_dispatch", [
      test_case "raw Board runtime respects typed projection" `Quick
        test_board_runtime_rejects_unknown_route;
    ]);
    ("keeper_tools_list", [
      test_case "names the model visible tools" `Quick
        test_keeper_tools_list_names_the_model_visible_tools;
      test_case "lists and searches operator-only Tools" `Quick
        test_frozen_surface_lists_and_searches_operator_only_tool;
      test_case "Agent Core receives typed search failures" `Quick
        test_tools_search_error_reaches_agent_core_as_typed_payload;
      test_case "descriptor route miss is typed runtime failure" `Quick
        test_descriptor_route_miss_payload_is_typed_runtime_failure;
      test_case "Board reads run and everything else is refused" `Quick
        test_board_reads_surface_runs_reads_only;
      test_case "a long Board answer is cut inline" `Quick
        test_long_board_answer_is_cut_inline;
      test_case "masc_tools_enabled false fails closed from the surface and from meta" `Quick
        test_masc_tools_disabled_rejects_dispatch;
    ]);
    ("tool_observations_through_dispatch", [
      test_case "lane status keeps its per-profile observation" `Quick
        test_lane_status_observation_per_profile;
      test_case "tasks list pages through dispatch" `Quick
        test_tasks_list_pages_through_dispatch;
      test_case "metric observations through dispatch" `Quick
        test_metric_observation_through_dispatch;
    ]);
    ("agent_core_descriptor", [
      test_case "catalog flags do not infer Agent Core descriptors" `Quick
        test_catalog_metadata_does_not_infer_agent_core_descriptors;
      test_case "model-visible tools keep canonical Agent Core descriptors" `Quick
        test_model_visible_tools_keep_canonical_agent_core_descriptors;
      test_case "surface post description reaches the Agent Core bundle" `Quick
        test_surface_post_bundle_names_reader_and_repeat_cost;
    ]);
    ("fixture_cleanup", [
      test_case "#26648 cleanup unlinks symlinks without following them" `Quick
        test_cleanup_dir_unlinks_symlinks_without_following;
      test_case "a sandbox removal that failed is tried again" `Quick
        test_fixture_sandbox_removal_is_tried_again;
      test_case "a sandbox removal that keeps failing is the case's own" `Quick
        test_fixture_sandbox_removal_keeps_its_last_failure;
    ]);
  ]
