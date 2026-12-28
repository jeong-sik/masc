open Alcotest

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

module KES = Masc.Keeper_tool_shared_runtime

module Workspace = Masc.Workspace
module Publication_availability =
  Masc.Keeper_publication_recovery_availability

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
  try Fs_compat.remove_tree path with _ -> ()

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

(* Serve the sandbox reader from these Keepers' temporary playgrounds.
   All the way out to the chosen host folder the transfer uses real files. *)
let with_sandbox_file_reads ~base_path ~mounts run =
  let image = "alpine:peer-fixture" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path [ "base", image ];
  let docker = Filename.concat base_path "docker" in
  Fs_compat.save_file docker (Sandbox_read_fixture.confined_file ~image ~mounts);
  Unix.chmod docker 0o755;
  Masc_test_deps.with_process_env "MASC_TEST_FAKE_DOCKER_PATH" (Some docker)
  @@ fun () ->
  Masc_test_deps.with_process_env "PATH" (Some (base_path ^ ":" ^ Sys.getenv "PATH")) run
;;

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

let registered_dispatch_probe_tool = "test_keeper_registered_dispatch_probe"

let probe_input_schema =
  `Assoc [ ("type", `String "object"); ("properties", `Assoc []) ]

let register_probe tool_name handler =
  Tool_dispatch.publish
    ~schema:
      { Masc_domain.name = tool_name
      ; description = "test registered dispatch probe"
      ; input_schema = probe_input_schema
      }
    ~tag:Tool_dispatch.Mod_misc
    ~binding:(Registered handler)

let register_registered_dispatch_probe () =
  register_probe registered_dispatch_probe_tool (fun ~name ~args:_ ->
      tool_ok ~tool_name:name
        (Yojson.Safe.to_string
           (`Assoc
             [ ("ok", `Bool true)
             ; ("tool", `String name)
             ; ("route", `String "registered")
             ])))

let find_tool_by_name tools name =
  List.find_opt
    (fun (t : Agent_core.Tool.t) -> String.equal t.Agent_core.Tool.schema.Agent_core.Types.name name)
    tools
;;

let terminal_surface_post tools =
  match find_tool_by_name tools "keeper_surface_post" with
  | Some tool -> tool
  | None -> fail "keeper_surface_post missing from Keeper tool bundle"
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
