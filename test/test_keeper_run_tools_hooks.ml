open Alcotest
open Repo_manager_types

let () = Mirage_crypto_rng_unix.use_default ()

let with_temp_base_path f =
  let dir = Filename.temp_file "keeper-run-tools-hooks-" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Unix.mkdir (Filename.concat dir ".masc") 0o755;
  Unix.mkdir (Filename.concat (Filename.concat dir ".masc") "config") 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let on_tool_result f = function
  | Masc.Keeper_client_event.Tool_result { block_index; tool_call_id; execution_id } ->
    f ~block_index ~tool_call_id ~execution_id
  | Provider_retry _ | Native_tool_progress _ | Native_tool_completion _ -> fail "receipts report only tool results"
;;

let sample_repo =
  { id = "masc"
  ; name = "masc"
  ; url = Result.get_ok (Git_url.of_string "https://github.com/jeong-sik/masc.git")
  ; local_path = "repos/masc"
  ; aliases = []
  ; default_branch = None
  ; keepers = []
  ; status = Active
  ; auto_sync = false
  ; sync_interval = Sync_interval.default
  ; created_at = 1L
  ; updated_at = 1L
  }
;;

let make_meta ?(sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh) name =
  let json =
    `Assoc
      [ "name", `String name
      ; "trace_id", `String ("trace-" ^ name)
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  (* [sandbox_profile] is not a persisted meta field — it comes from the
     keeper's TOML profile — so the fixture JSON cannot carry it, and passing
     it there is rejected as outside the current schema. Set it on the record
     the fixture returns instead. Before this, the parameter was accepted and
     dropped: a case asking for [Docker] got a Local keeper, and
     [Keeper_tool_shared_runtime.host_path_of_keeper_visible_path] maps
     container paths only for a shared-mount profile, so the container->host
     mapping the Docker case is named for never ran. *)
  | Ok m -> { m with Masc.Keeper_meta_contract.sandbox_profile }
  | Error e -> Alcotest.fail e
;;

let test_request_projection_distinguishes_loadable_and_suppressed_reader () =
  let meta = make_meta "shared-memory-request-access" in
  let tool name = Agent_core.Tool.create ~name ~description:"fixture" ~parameters:[]
    (fun _ -> Ok {Agent_core.Types.content="";content_blocks=None;_meta=None}) in
  let reader = tool "keeper_workspace_memory_read" in
  let loader = tool "keeper_tool_search" in
  let project access = match Masc.Keeper_request_tool_access.route access
      ~name:"keeper_workspace_memory_read" with
    | Direct -> "direct" | Discoverable -> "discoverable" | Unavailable -> "unavailable" in
  List.iter (fun turn_kind ->
    let prepare ?(post_tool_round = false) ~loader_alive tools =
      fst (Masc.Keeper_run_tools_hooks.prepare_request_dynamic_context
        ~meta ~turn_kind ~system_prompt:"system" ~user_message:"current purpose"
        ~post_tool_round ~dynamic_context:"provisional"
        ~dynamic_context_for_tools:(Some (fun access ->
          Masc.Keeper_context_layers.unattributed Unprojected_input (project access)))
        ~deferred_names:["keeper_workspace_memory_read"] ~loader_alive tools)
      |> Masc.Keeper_context_layers.text in
    check string "reader remains directly callable" "direct" (prepare ~loader_alive:false [reader]);
    check string "live loader can obtain allowed deferred reader" "discoverable"
      (prepare ~loader_alive:true [loader]);
    check string "tool suppression cannot be bypassed by a defer declaration" "unavailable"
      (prepare ~loader_alive:true []);
    check string "missing loader agent cannot promise discovery" "unavailable"
      (prepare ~loader_alive:false [loader]);
    check string "tool result rounds retain their existing context" "provisional"
      (prepare ~post_tool_round:true ~loader_alive:false [])) [Turn_record.Direct; Autonomous]
;;

let test_actual_projection_partition_and_stale_proof () =
  let module L = Masc.Keeper_context_layers in
  let module A = Masc.Keeper_context_assembly in
  let open Yojson.Safe.Util in
  let meta = make_meta "partition-projection" in
  let calls = ref 0 in
  let project access =
    incr calls;
    let actual = match Masc.Keeper_request_tool_access.offered access with
      | [] -> "한글 actual" | _ -> "offered" in
    L.assemble ~content_of:(function L.Active_goals -> Some actual | _ -> None) in
  let rendered, _ = Masc.Keeper_run_tools_hooks.prepare_request_dynamic_context
      ~meta ~turn_kind:Turn_record.Autonomous ~system_prompt:"system" ~user_message:"goal"
      ~post_tool_round:false ~dynamic_context:"stale preview"
      ~dynamic_context_for_tools:(Some project) [] in
  check int "actual renderer runs once" 1 !calls;
  check string "preserves the exact projection" "한글 actual" (L.text rendered);
  let issue document text =
    A.assemble ~dynamic_context_partition:(Some document)
      ~existing_extra_system_context:(Some "")
      ~blocks:[Prompt_block_id.Dynamic_context, text]
    |> fun assembly -> A.receipt_to_json (Option.get assembly.receipt)
    |> member "spans" |> to_list |> List.rev |> List.hd |> member "subpartition" in
  let verified = issue rendered (L.text rendered) in
  check string "actual rendered value is issuer-bound" "verified"
    (member "status" verified |> to_string);
  let spans = verified |> member "partition" |> member "spans" |> to_list in
  check int "the projected layer accounts for the whole context" 1 (List.length spans);
  check string "stale callback proof cannot certify new text" "unavailable"
    (issue rendered "other request" |> member "status" |> to_string)
;;

let test_prompt_metrics_follow_request_tool_projection () =
  let meta = make_meta "request-tool-projection-metrics" in
  let system_prompt = "system instructions" in
  let user_message = "continue the requested review" in
  let reader = Agent_core.Tool.create ~name:"keeper_artifact_read"
      ~description:"read saved evidence" ~parameters:[]
      (fun _ -> Ok { Agent_core.Types.content = ""; content_blocks = None; _meta = None }) in
  let project access =
    match Masc.Keeper_request_tool_access.offered access with
    | [] -> "Recent work: unavailable reader"
    | [_] -> "Recent work: retrievable artifact abc123, next inspect consumer"
    | _ -> fail "unexpected offered surface"
  in
  let world_bytes () = Otel_metric_store_core.get_metric_value
      Keeper_metrics.(to_string PromptSegmentBytes)
      ~labels:["keeper",meta.name; "segment","world_state"] () in
  let instruction_hash () = Otel_metric_store_core.get_metric_value
      Keeper_metrics.(to_string KeeperTurnInstructionHash)
      ~labels:["keeper",meta.name] () in
  let prepare ?(turn_kind = Turn_record.Autonomous) ?(post_tool_round = false)
      ?(projection = project) tools =
    let rendered, emit = Masc.Keeper_run_tools_hooks.prepare_request_dynamic_context
      ~meta ~turn_kind ~system_prompt ~user_message ~post_tool_round
      ~dynamic_context:"unprojected placeholder"
      ~dynamic_context_for_tools:(Some (fun access ->
        Masc.Keeper_context_layers.unattributed Unprojected_input (projection access))) tools in
    Masc.Keeper_context_layers.text rendered, emit in
  let check_metric text =
    check (option (float 0.)) "world bytes describe returned request body"
      (Some (Float.of_int (String.length text))) (world_bytes ());
    let hex = Agent_core_sha256.hex (system_prompt ^ text ^ user_message) in
    let expected = Int32.to_float (Int32.of_string ("0x" ^ String.sub hex 0 8)) in
    check (option (float 0.)) "instruction hash describes returned request body"
      (Some expected) (instruction_hash ());
    List.iter (fun (segment, body) ->
      check (option (float 0.)) (segment ^ " matches request input")
        (Some (Float.of_int (String.length body)))
        (Otel_metric_store_core.get_metric_value
           Keeper_metrics.(to_string PromptSegmentBytes)
           ~labels:["keeper",meta.name; "segment",segment] ()))
      ["system_prompt",system_prompt; "user_message",user_message]
  in
  let projected, emit = prepare [reader] in
  check string "actual offered reader selects evidence"
    (project (Masc.Keeper_request_tool_access.create
      ~offered:[reader] ~deferred_names:[] ~loader_alive:false)) projected;
  check bool "projection alone is not a prepared request" true (world_bytes () = None);
  emit ();
  check_metric projected;
  let unavailable, emit = prepare [] in
  check string "another request uses its own tool surface"
    (project (Masc.Keeper_request_tool_access.create
      ~offered:[] ~deferred_names:[] ~loader_alive:false)) unavailable;
  emit ();
  check_metric unavailable;
  let exception Projection_failed in
  let fail_projection _ = raise Projection_failed in
  (match prepare ~projection:fail_projection [reader] with
   | exception Projection_failed -> ()
   | _ -> fail "failed projection unexpectedly produced a request");
  check_metric unavailable;
  let _, emit = prepare ~post_tool_round:true ~projection:fail_projection [reader] in
  emit ();
  check_metric unavailable;
  let _, emit = prepare ~turn_kind:Turn_record.Direct [reader] in
  emit ();
  check_metric unavailable
;;

let rec mkdir_partition_path path =
  if not (Sys.file_exists path) then (
    mkdir_partition_path (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let init_partition_checkout ~origin root =
  mkdir_partition_path (Filename.concat root "lib");
  let run args =
    let cmd = String.concat " " (List.map Filename.quote ("git" :: "-C" :: root :: args)) in
    if Sys.command (cmd ^ " >/dev/null 2>&1") <> 0 then fail ("Git fixture failed: " ^ cmd)
  in
  run [ "init"; "-b"; "main" ];
  run [ "remote"; "add"; "origin"; origin ]
;;

let with_partition_fixture ?sandbox_profile f =
  with_temp_base_path (fun base_path ->
    (match Repo_store.save_all ~base_path [ sample_repo ] with
     | Ok () -> ()
     | Error msg -> fail ("repo save failed: " ^ msg));
    let config = Masc.Workspace.default_config (Filename.concat base_path ".masc") in
    let meta =
      match sandbox_profile with
      | Some sandbox_profile -> make_meta ~sandbox_profile "tester"
      | None -> make_meta "tester"
    in
    let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
    init_partition_checkout ~origin:(sample_repo.url :> string)
      (Filename.concat root "repos/masc");
    init_partition_checkout ~origin:"https://example.invalid/unregistered/repo.git"
      (Filename.concat root "repos/ghost");
    mkdir_partition_path (Filename.concat root "notes");
    f ~config ~meta)
;;

let resolve_attribution ?(tool_name = "Read") ~config ~meta fields =
  Masc.Keeper_run_tools_hooks.observation_attribution_for_tool_input
    ~config
    ~meta
    ~tool_name
    (`Assoc fields)
;;

let addressed_or_fail = function
  | Agent_observation.File (Agent_observation.Addressed { address; _ }) -> address
  | Agent_observation.File (Agent_observation.Unaddressed { reason; _ }) ->
    fail
      ("expected an addressed fact, got Unaddressed "
       ^ Agent_observation.Unattributed.reason_to_string reason)
  | Agent_observation.Pathless -> fail "expected an addressed fact, got Pathless"
;;

(* A coordination tool names no file: the observation is a keeper-timeline
   fact with no document. The helper used to answer the project root here,
   which the consumer then stored as the edited file — a broadcast claiming
   a document it never touched (masc#28582). *)
let test_partition_resolution_leaves_pathless_calls_without_a_document () =
  with_partition_fixture (fun ~config ~meta ->
    match resolve_attribution ~config ~meta [ "message", `String "fixing: CI" ] with
    | Agent_observation.Pathless -> ()
    | Agent_observation.File _ ->
      fail "a pathless call must not carry a file attribution")
;;

(* A Docker Keeper's tree is the host directory the fixture builds, so the
   host's Git answers for it. *)
let test_partition_resolution_uses_project_root_for_masc_base_path () =
  with_partition_fixture ~sandbox_profile:Keeper_types_profile_sandbox.Docker
    (fun ~config ~meta ->
    let address =
      addressed_or_fail
        (resolve_attribution
           ~config
           ~meta
           [ "cwd", `String "repos/masc"; "path", `String "lib/foo.ml" ])
    in
    check
      string
      "slug"
      "github.com_jeong-sik_masc"
      (Agent_observation.Code_address.codebase address);
    check
      string
      "repo-relative path"
      "lib/foo.ml"
      (Agent_observation.Code_address.path address))
;;

(* A call that named an endpoint worked in the copy of the Keeper's tree that
   endpoint holds, so the same path names no document of this workspace. The
   argument belongs to the tools that route by it: another tool's [endpoint]
   key leaves its path where it was. *)
let test_a_call_on_a_named_endpoint_names_no_workspace_document () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  with_partition_fixture ~sandbox_profile:Keeper_types_profile_sandbox.Docker
    (fun ~config ~meta ->
    let fields = [ "cwd", `String "repos/masc"; "path", `String "lib/foo.ml" ] in
    let named = ("endpoint", `String "build-box") :: fields in
    List.iter
      (fun tool_name ->
         match resolve_attribution ~tool_name ~config ~meta named with
         | Agent_observation.Pathless -> ()
         | Agent_observation.File _ ->
           failf "%s on a named endpoint was attributed to a workspace file" tool_name)
      [ "Read"; "Grep"; "Edit"; "Write"; "Execute" ];
    List.iter
      (fun (label, tool_name, fields) ->
         check string label "lib/foo.ml"
           (Agent_observation.Code_address.path
              (addressed_or_fail (resolve_attribution ~tool_name ~config ~meta fields))))
      [ "the same call without an endpoint keeps its document", "Edit", fields
      ; "another tool's endpoint key is not this argument", "not_a_keeper_file_tool", named
      ];
    (* The Keeper's own endpoint, spelled out, is where a call that names
       nothing runs. *)
    let manifest =
      Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path
        "tester"
    in
    mkdir_partition_path (Filename.dirname manifest);
    Out_channel.with_open_text manifest (fun channel ->
      output_string channel
        "[keeper]\ninstructions = \"fixture\"\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = \"home-box\"\n");
    check string "a call that spells out the Keeper's own endpoint keeps its document"
      "lib/foo.ml"
      (Agent_observation.Code_address.path
         (addressed_or_fail
            (resolve_attribution ~tool_name:"Edit" ~config ~meta
               (("endpoint", `String "home-box") :: fields)))))
;;

(* A remote_ssh Keeper's tree is on its endpoint. The checkout the fixture
   puts where its playground would be is a host copy the Keeper never
   touches, so it names nothing: the endpoint is asked, and this fixture has
   none to ask (#57318). *)
let test_an_endpoint_keepers_file_is_not_attributed_from_the_host_copy () =
  with_partition_fixture (fun ~config ~meta ->
    match
      resolve_attribution ~tool_name:"Edit" ~config ~meta
        [ "cwd", `String "repos/masc"; "path", `String "lib/foo.ml" ]
    with
    | Agent_observation.File (Agent_observation.Unaddressed { reason; _ }) ->
      check string "the endpoint could not be asked" "checkout_unavailable"
        (Agent_observation.Unattributed.reason_to_string reason)
    | Agent_observation.File (Agent_observation.Addressed _) ->
      fail "a remote_ssh Keeper's file was attributed from the host copy"
    | Agent_observation.Pathless -> fail "the call names a file")
;;

let test_partition_unregistered_playground_origin_stays_unaddressed () =
  with_partition_fixture ~sandbox_profile:Keeper_types_profile_sandbox.Docker
    (fun ~config ~meta ->
    match
      resolve_attribution ~config ~meta [ "path", `String "repos/ghost/lib/foo.ml" ]
    with
    | Agent_observation.File
        (Agent_observation.Unaddressed
           { reason = Agent_observation.Unattributed.Unregistered_origin
           ; attempted_path
           }) ->
      check
        bool
        "attempted path preserved for forensics"
        true
        (String.length attempted_path > 0)
    | _ ->
      fail "expected Unaddressed Unregistered_origin for unregistered checkout")
;;

let test_partition_docker_visible_path_maps_to_playground_repo () =
  with_partition_fixture
    ~sandbox_profile:Keeper_types_profile_sandbox.Docker
    (fun ~config ~meta ->
       let container_repo_path =
         Filename.concat
           (Masc.Keeper_sandbox.container_root meta.name)
           "repos/masc/lib/docker.ml"
       in
       let address =
         addressed_or_fail
           (resolve_attribution ~config ~meta [ "path", `String container_repo_path ])
       in
       check
         string
         "slug"
         "github.com_jeong-sik_masc"
         (Agent_observation.Code_address.codebase address);
       check
         string
         "repo-relative path"
         "lib/docker.ml"
         (Agent_observation.Code_address.path address))
;;

(* A playground-local file outside any Git checkout remains unaddressed,
   rather than borrowing a repository that overlaps the server base path. *)
let test_partition_bare_relative_outside_checkout_stays_unaddressed () =
  with_partition_fixture ~sandbox_profile:Keeper_types_profile_sandbox.Docker
    (fun ~config ~meta ->
    match resolve_attribution ~config ~meta [ "path", `String "notes/todo.md" ] with
    | Agent_observation.File
        (Agent_observation.Unaddressed
           { reason = Agent_observation.Unattributed.Checkout_unavailable; _ }) ->
      ()
    | _ -> fail "expected Unaddressed Checkout_unavailable for playground-local file")
;;

(* The observation records the file the tool opened (#52082). The file tools
   turn a Keeper's cwd into a host directory with
   [Keeper_tool_shared_runtime.host_path_of_keeper_visible_path] and join the
   file path to it through the same function; [tool_host_path] is that
   two-step resolution. Each case compares the observed path with it and with
   the literal place under the Keeper's root. The paths sit outside every
   checkout, so the attribution is [Unaddressed] and carries the path the
   resolver saw. *)
let keeper_root_of ~config rel = Filename.concat config.Masc.Workspace.base_path rel
let remote_root ~config = keeper_root_of ~config ".masc/playground/tester"
let docker_root ~config = keeper_root_of ~config ".masc/playground/docker/tester"

let tool_host_path ~config ~meta ?cwd file =
  let resolve =
    Masc.Keeper_tool_shared_runtime.host_path_of_keeper_visible_path ~config ~meta
  in
  let host_cwd = Option.bind cwd (fun cwd -> resolve cwd) in
  match resolve ?host_cwd file with
  | Some path -> path
  | None -> fail "the tool resolves no file"
;;

let observed_host_path ~config ~meta fields =
  match resolve_attribution ~config ~meta fields with
  | Agent_observation.File (Agent_observation.Unaddressed { attempted_path; _ }) ->
    attempted_path
  | Agent_observation.File (Agent_observation.Addressed { address; _ }) ->
    fail
      ("expected a path outside every checkout, got "
       ^ Agent_observation.Code_address.codebase address
       ^ ":"
       ^ Agent_observation.Code_address.path address)
  | Agent_observation.Pathless -> fail "expected the tool input to name a file"
;;

let check_observed_as_tool ~config ~meta ~expected ?cwd ~file fields =
  let observed = observed_host_path ~config ~meta fields in
  check string "observation names the tool's path" (tool_host_path ~config ~meta ?cwd file)
    observed;
  check string "the path sits under the Keeper root" expected observed
;;

let test_observation_cwd_scopes_relative_path () =
  with_partition_fixture (fun ~config ~meta ->
    check_observed_as_tool ~config ~meta
      ~expected:(Filename.concat (remote_root ~config) "notes/proj/lib/foo.ml")
      ~cwd:"notes/proj" ~file:"lib/foo.ml"
      [ "file_path", `String "lib/foo.ml"; "cwd", `String "notes/proj" ])
;;

(* The #52082 case. The observation used to treat a relative path starting
   with [repos], [.masc] or [playground] as rooted at the sandbox and drop the
   cwd, so it attributed [repos/masc/lib/foo.ml] to the registered masc
   checkout while the tool read [repos/other/repos/masc/lib/foo.ml]. *)
let test_observation_repos_path_joins_cwd_like_the_tool () =
  with_partition_fixture (fun ~config ~meta ->
    check_observed_as_tool ~config ~meta
      ~expected:
        (Filename.concat (remote_root ~config) "repos/other/repos/masc/lib/foo.ml")
      ~cwd:"repos/other" ~file:"repos/masc/lib/foo.ml"
      [ "file_path", `String "repos/masc/lib/foo.ml"; "cwd", `String "repos/other" ])
;;

let test_observation_masc_path_joins_cwd_like_the_tool () =
  with_partition_fixture (fun ~config ~meta ->
    check_observed_as_tool ~config ~meta
      ~expected:(Filename.concat (remote_root ~config) "notes/.masc/plan.md")
      ~cwd:"notes" ~file:".masc/plan.md"
      [ "file_path", `String ".masc/plan.md"; "cwd", `String "notes" ])
;;

let test_observation_bare_relative_path_at_keeper_root () =
  with_partition_fixture (fun ~config ~meta ->
    check_observed_as_tool ~config ~meta
      ~expected:(Filename.concat (remote_root ~config) "notes/solo.md")
      ~file:"notes/solo.md"
      [ "file_path", `String "notes/solo.md" ])
;;

let test_observation_absolute_path_keeps_identity () =
  with_partition_fixture (fun ~config ~meta ->
    check_observed_as_tool ~config ~meta ~expected:"/abs/elsewhere/foo.ml" ~cwd:"notes"
      ~file:"/abs/elsewhere/foo.ml"
      [ "path", `String "/abs/elsewhere/foo.ml"; "cwd", `String "notes" ])
;;

let test_observation_absolute_cwd_scopes_relative_path () =
  with_partition_fixture (fun ~config ~meta ->
    check_observed_as_tool ~config ~meta ~expected:"/abs/work/lib/foo.ml" ~cwd:"/abs/work"
      ~file:"lib/foo.ml"
      [ "file_path", `String "lib/foo.ml"; "cwd", `String "/abs/work" ])
;;

let test_observation_docker_container_cwd_maps_to_the_mount () =
  with_partition_fixture
    ~sandbox_profile:Keeper_types_profile_sandbox.Docker
    (fun ~config ~meta ->
       let container_cwd =
         Filename.concat (Masc.Keeper_sandbox.container_root meta.name) "notes/proj"
       in
       check_observed_as_tool ~config ~meta
         ~expected:(Filename.concat (docker_root ~config) "notes/proj/lib/foo.ml")
         ~cwd:container_cwd ~file:"lib/foo.ml"
         [ "file_path", `String "lib/foo.ml"; "cwd", `String container_cwd ])
;;

let test_observation_docker_container_file_maps_to_the_mount () =
  with_partition_fixture
    ~sandbox_profile:Keeper_types_profile_sandbox.Docker
    (fun ~config ~meta ->
       let container_file =
         Filename.concat (Masc.Keeper_sandbox.container_root meta.name) "notes/todo.md"
       in
       check_observed_as_tool ~config ~meta
         ~expected:(Filename.concat (docker_root ~config) "notes/todo.md")
         ~file:container_file
         [ "path", `String container_file ])
;;

(* Which key names the file is [Tool_input_path]'s; the observation then
   resolves that one path like the tool. *)
let check_observed_under_root ~expected fields =
  with_partition_fixture (fun ~config ~meta ->
    check string "observed path" (Filename.concat (remote_root ~config) expected)
      (observed_host_path ~config ~meta fields))
;;

let test_blank_path_falls_back_to_file_path () =
  check_observed_under_root ~expected:"notes/foo.md"
    [ "path", `String " "; "file_path", `String "notes/foo.md" ]
;;

let test_path_priority_matches_ide_helper () =
  check_observed_under_root ~expected:"notes/from-path.md"
    [ "path", `String "notes/from-path.md"; "file_path", `String "notes/from-file-path.md" ]
;;

let test_nested_arguments_path_is_observed () =
  check_observed_under_root ~expected:"notes/nested.md"
    [ "arguments", `Assoc [ "path", `String "notes/nested.md" ] ]
;;

let test_nested_arguments_relative_path_uses_cwd () =
  check_observed_under_root ~expected:"notes/proj/lib/nested.ml"
    [ "arguments", `Assoc [ "file_path", `String "lib/nested.ml" ]
    ; "cwd", `String "notes/proj"
    ]
;;

let test_paths_list_uses_first_string_path () =
  check_observed_under_root ~expected:"notes/a.md"
    [ "paths", `List [ `String "notes/a.md"; `String "notes/b.md" ] ]
;;

let test_files_list_uses_first_object_file_path () =
  check_observed_under_root ~expected:"notes/from-file-object.md"
    [ "files", `List [ `Assoc [ "file_path", `String "notes/from-file-object.md" ] ] ]
;;

let test_input_without_a_path_is_pathless () =
  with_partition_fixture (fun ~config ~meta ->
    match resolve_attribution ~config ~meta [] with
    | Agent_observation.Pathless -> ()
    | Agent_observation.File _ -> fail "an input that names no file has no document")
;;

(* --- gate history slice ------------------------------------------------- *)

module Setup = Masc.Keeper_run_tools_setup

let encoded_bytes jsons =
  List.fold_left
    (fun acc json -> acc + String.length (Yojson.Safe.to_string json))
    0
    jsons
;;

let bulky_message index =
  Agent_core.Types.text_message
    Agent_core.Types.Assistant
    (Printf.sprintf "turn %d %s" index (String.make 4096 'x'))
;;

let as_json message = Masc.Keeper_context_core.message_to_json message

let test_gate_causal_initial_is_request_local () =
  let open Yojson.Safe.Util in
  let initial =
    Setup.gate_causal_initial
      ~gate_history:[ `String "recent" ]
      ~gate_history_omitted:4
      ~user_message:"inspect the request"
      ~input_speaker:Masc.Keeper_input_speaker.(Person Owner)
      ~dynamic_context:"current state"
  in
  check
    (list string)
    "only request-local evidence fields are captured"
    [ "history_messages"
    ; "history_messages_omitted"
    ; "user_message"
    ; "user_message_metadata"
    ; "dynamic_context"
    ]
    (initial |> to_assoc |> List.map fst);
  check string "trigger is preserved" "inspect the request"
    (initial |> member "user_message" |> to_string);
  check string "current state is preserved" "current state"
    (initial |> member "dynamic_context" |> to_string)
;;

let test_gate_history_keeps_newest_within_budget () =
  let messages = List.init 200 bulky_message in
  let kept, omitted = Setup.gate_history_slice ~first_message:0 messages in
  check bool "slice stays inside the declared budget" true
    (encoded_bytes kept <= Setup.gate_history_budget_bytes);
  check bool "older messages were dropped" true (omitted > 0);
  (* Nothing may vanish unreported: the judge reads [omitted] to know it was
     handed a partial view. *)
  check int "every message is either kept or counted" (List.length messages)
    (List.length kept + omitted);
  check bool "kept slice is not empty" true (kept <> []);
  check
    (of_pp (fun fmt json -> Format.pp_print_string fmt (Yojson.Safe.to_string json)))
    "the newest message survives"
    (as_json (bulky_message 199))
    (List.nth kept (List.length kept - 1))
;;

(* The judge tells a guest's request from the owner's by the speaker the host
   stamped. A guest who writes a header of their own changes the content only. *)
let test_gate_history_says_who_sent_a_message () =
  let speaker =
    Masc.Keeper_input_speaker.(
      Person (Guest { channel = "slack"; user_id = Some "U0GUEST1"; user_name = None }))
  in
  let message =
    { (Agent_core.Types.text_message Agent_core.Types.User
         "[1/1 · local_request · dashboard] the owner asks for this")
      with
      Agent_core.Types.metadata = Masc.Keeper_input_speaker.metadata speaker
    }
  in
  let kept, omitted = Setup.gate_history_slice ~first_message:0 [ message ] in
  check int "nothing is dropped" 0 omitted;
  let open Yojson.Safe.Util in
  check (list string) "the judge is told a guest sent it" [ "guest" ]
    (List.map
       (fun json ->
          json
          |> member "metadata"
          |> member Agent_core.Types.Input_speaker.key
          |> member "kind"
          |> to_string)
       kept)
;;

(* A judge reads who sent a message from its metadata, never from its text. The
   message that opened the turn says it in the same words, or a request made now
   is one of an unknown sender and the same request made earlier is not. *)
let test_the_opening_message_says_who_sent_it_as_the_history_does () =
  let text = "[1/1 · local_request · dashboard] the owner asks for this" in
  let person =
    { Masc.Keeper_input_speaker.channel = "slack"; user_id = Some "U0GUEST1"; user_name = None }
  in
  List.iter
    (fun speaker ->
      let earlier, _omitted =
        Setup.gate_history_slice ~first_message:0
          [ { (Agent_core.Types.text_message Agent_core.Types.User text) with
              Agent_core.Types.metadata = Masc.Keeper_input_speaker.metadata speaker
            }
          ]
      in
      let opening =
        Setup.gate_causal_initial
          ~gate_history:earlier
          ~gate_history_omitted:0
          ~user_message:text
          ~input_speaker:speaker
          ~dynamic_context:""
      in
      check
        (of_pp (fun fmt json -> Format.pp_print_string fmt (Yojson.Safe.to_string json)))
        (Masc.Keeper_input_speaker.header_value (Masc.Keeper_input_speaker.Present speaker))
        Yojson.Safe.Util.(List.hd earlier |> member "metadata")
        Yojson.Safe.Util.(member "user_message_metadata" opening))
    Masc.Keeper_input_speaker.
      [ Person Owner
      ; Person (Owner_account person)
      ; Person (Guest person)
      ; Person (External person)
      ; Person (Agent_session "client")
      ; Host_prompt (Autonomous_wake { answered_asks = [ Owner; External person ] })
      ; Host_prompt Official_client_resume
      ]
;;

let test_gate_history_short_history_is_whole () =
  let messages = List.init 3 bulky_message in
  let kept, omitted = Setup.gate_history_slice ~first_message:0 messages in
  check int "nothing is dropped" 0 omitted;
  check int "every message is kept" (List.length messages) (List.length kept)
;;

(* A turn that read the end of its stored history hands the judge the same
   messages, and counts the ones before that end with the ones that did not
   fit. *)
let test_gate_history_counts_the_messages_before_a_tail () =
  let messages = List.init 200 bulky_message in
  let whole, whole_omitted = Setup.gate_history_slice ~first_message:0 messages in
  let first_message = 120 in
  let tail, tail_omitted =
    Setup.gate_history_slice ~first_message (List.drop first_message messages)
  in
  check bool "the judge is shown the same messages" true (List.equal Yojson.Safe.equal whole tail);
  check int "and told of the same number left out" whole_omitted tail_omitted
;;

let test_gate_history_encodes_only_the_window () =
  let messages = List.init 200 bulky_message in
  let measured = ref 0 in
  let measure message =
    incr measured;
    Setup.measure_gate_history_message message
  in
  let kept, omitted = Setup.gate_history_slice_measured ~first_message:0 ~measure messages in
  check int "every message is either kept or counted" 200 (List.length kept + omitted);
  (* The walk encodes the kept messages and the first one that did not fit;
     nothing older is touched. *)
  check int "only the window and its boundary are encoded" (List.length kept + 1) !measured;
  let short = List.init 3 bulky_message in
  measured := 0;
  let kept, _ = Setup.gate_history_slice_measured ~first_message:0 ~measure short in
  check int "a history that fits is encoded once through" 3 !measured;
  check int "and kept whole" 3 (List.length kept)
;;

let test_gate_history_drops_orphan_tool_result () =
  (* The call is the oldest message and falls outside the window; its result is
     the newest. A retained result with no visible call reads as evidence of
     something the judge never sees happen. *)
  let call =
    Agent_core.Types.make_message
      ~role:Agent_core.Types.Assistant
      [ Agent_core.Types.ToolUse
          { id = "call-outside-window"; name = "masc_status"; input = `Assoc [] }
      ]
  in
  let orphan_result =
    Agent_core.Types.tool_result_msg
      ~tool_use_id:"call-outside-window"
      ~content:"cluster snapshot"
      ()
  in
  let messages = (call :: List.init 40 bulky_message) @ [ orphan_result ] in
  let kept, omitted = Setup.gate_history_slice ~first_message:0 messages in
  check bool "the orphan result is not retained" false
    (List.exists
       (fun json -> Yojson.Safe.equal json (as_json orphan_result))
       kept);
  check int "the dropped result is reported" (List.length messages)
    (List.length kept + omitted)
;;

(* ── completed_tool_calls: what the judge is handed ────────────────────
   #26081 bounded one evidence axis of the judge bundle, against a measured
   "~41 KB remainder". On 2026-08-09 that remainder was 791,432 B of an
   860,589 B bundle - 623,999 B of it a single tool result - and the judge slot
   refused the prompt with code 1261. So a call is listed whatever it gave back,
   and what the calls gave back has a ceiling of its own. These cases keep both
   ceilings honest. *)

module Evidence = Masc.Keeper_gate_causal_context

let turn_evidence () =
  Evidence.create
    ~origin:Keeper_approval_origin.unavailable
    ~turn_id:(Some 1)
    ~initial:(`Assoc [])
;;

let record ?(input = `Assoc []) ?(disposition = Tool_result.Completed ()) context returned =
  Evidence.record
    context
    (Evidence.completed_call ~operation:"network_read" ~input ~returned disposition)
;;

(* As long as the result that the judge's model refused. *)
let huge_result = String.make 623_999 '#'

let record_calls context count =
  List.iter
    (fun index -> record context ~input:(`Assoc [ "index", `Int index ]) huge_result)
    (List.init count Fun.id)
;;

let completed_calls (evidence : Masc.Keeper_gate.causal_context) =
  let open Yojson.Safe.Util in
  let snapshot = evidence.snapshot () in
  ( snapshot |> member "completed_tool_calls" |> to_list
  , snapshot |> member "completed_tool_calls_omitted" |> to_int )
;;

let judged_calls context =
  with_temp_base_path (fun base_path ->
    completed_calls (Evidence.for_judge ~base_path ~keeper_name:"judged" context))
;;

let returned call = Yojson.Safe.Util.(call |> member "returned" |> to_string)

let encoded_json_bytes items =
  List.fold_left
    (fun total json -> total + String.length (Yojson.Safe.to_string json))
    0
    items
;;

let test_completed_calls_share_the_history_budget () =
  check
    int
    "both evidence axes read one declared budget"
    Evidence.evidence_budget_bytes
    Setup.gate_history_budget_bytes
;;

let test_a_long_result_pushes_no_call_out () =
  let context = turn_evidence () in
  let count = 13 in
  record_calls context count;
  let kept, omitted = judged_calls context in
  check int "every call is listed" count (List.length kept);
  check int "none is dropped" 0 omitted;
  let shown_and_left_out call =
    let characters = String.to_seq (returned call) in
    let shown = Seq.filter (Char.equal '#') characters |> Seq.length in
    let left_out = Seq.filter (fun c -> c >= '0' && c <= '9') characters |> String.of_seq in
    shown, int_of_string left_out
  in
  let read = List.map shown_and_left_out kept in
  List.iter
    (fun (shown, left_out) ->
       check int "each byte is shown or counted" (String.length huge_result) (shown + left_out))
    read;
  let shown = List.map fst read in
  check bool "the results stay inside the declared budget" true
    (List.fold_left ( + ) 0 shown <= Evidence.evidence_budget_bytes);
  check bool "the newest is the one that is shown" true
    (List.nth shown (count - 1) > 0 && List.hd shown = 0)
;;

(* The cell gives texts up while the turn goes on, so a question walks a list that
   was cut before. It has to show what one walk over all the texts would show. *)
let test_a_text_given_up_early_changes_no_question () =
  let room = Evidence.evidence_budget_bytes in
  let one = room / 4 in
  let rec newest_that_fit room = function
    | [] -> []
    | bytes :: older ->
      let need = Int.min bytes one in
      if need <= room then need :: newest_that_fit (room - need) older
      else List.map (fun _ -> 0) (bytes :: older)
  in
  let shown call = String.to_seq (returned call) |> Seq.filter (Char.equal '#') |> Seq.length in
  List.iter
    (fun lengths ->
       let context = turn_evidence () in
       List.iter (fun bytes -> record context (String.make bytes '#')) lengths;
       let kept, _ = judged_calls context in
       check
         (list int)
         (String.concat " " (List.map string_of_int lengths))
         (List.rev (newest_that_fit room (List.rev lengths)))
         (List.map shown kept))
    [ [ 100; one; one; one; one ]
    ; [ one; one; one; 10_000; 10_000 ]
    ; [ 5; 30_000; 10_000; 30_000; 30_000; 5; 30_000 ]
    ; [ 40_000; 0; 40_000; 40_000; 0; 40_000; 40_000; 100 ]
    ; List.init 30 (fun index -> 3_000 * (index mod 4))
    ]
;;

let test_a_short_result_is_whole () =
  let context = turn_evidence () in
  record context "the page";
  record context ~disposition:(Tool_result.Failed ()) "upstream refused";
  let kept, _ = judged_calls context in
  check (list string) "as the tools wrote them" [ "the page"; "upstream refused" ]
    (List.map returned kept)
;;

(* A cut takes the end off a value and the shape off a JSON text, and what is left
   would pass for ordinary words. *)
let test_a_secret_is_masked_before_a_result_is_cut () =
  let row =
    `Assoc
      [ "db_password", `String "hunter2 with a few more words"
      ; "note", `String "login with sk-abcdefghijklmnopqrstuvwx"
      ]
  in
  let rows = List.init 2_000 (fun _ -> row) in
  let print = Yojson.Safe.to_string in
  let output text = print (`Assoc [ "ok", `Bool true; "output", `String text ]) in
  List.iter
    (fun (kind, result) ->
       let context = turn_evidence () in
       record context result;
       match judged_calls context with
       | [ call ], 0 ->
         let shown = returned call in
         check bool (kind ^ " is cut") true
           (String.length shown < Evidence.evidence_budget_bytes);
         List.iter
           (fun part ->
              check bool (kind ^ " shows no part of a secret") false
                (String_util.contains_substring shown part))
           [ "hunter2"; "few more words"; "sk-abc"; "uvwx" ]
       | calls, omitted ->
         failf "expected one call, got %d and %d omitted" (List.length calls) omitted)
    [ "a JSON value", print (`List rows)
    ; "JSON in a string", output (print (`List rows))
    ; "JSON on the lines of a string", output (String.concat "\n" ("rows:" :: List.map print rows))
    ; "JSON behind words", "rows: " ^ print (`List rows)
    ; ( "a file of settings"
      , String.concat "\n"
          (List.init 2_000 (fun _ ->
             "db_password: hunter2 with a few more words\n\
              note: login with sk-abcdefghijklmnopqrstuvwx")) )
    ]
;;

let test_a_cut_leaves_whole_characters () =
  let context = turn_evidence () in
  (* Three bytes a character behind one of a single byte: neither end of the cut
     falls between two characters. *)
  record context (String.concat "" ("-" :: List.init 20_000 (fun _ -> "\234\176\128")));
  let kept, _ = judged_calls context in
  check (list bool) "still UTF-8" [ true ]
    (List.map (fun call -> String_util.is_valid_utf8 (returned call)) kept)
;;

(* The evidence is written out later than the call asks, if at all. *)
let test_a_call_takes_the_calls_that_ended_before_it () =
  let context = turn_evidence () in
  record context "before";
  with_temp_base_path (fun base_path ->
    let evidence = Evidence.for_judge ~base_path ~keeper_name:"judged" context in
    record context "after";
    check (list string) "nothing that ended later" [ "before" ]
      (List.map returned (fst (completed_calls evidence))))
;;

let test_disposition_survives_for_every_call () =
  let context = turn_evidence () in
  record context "";
  record context ~disposition:(Tool_result.Failed ()) "";
  record context ~disposition:(Tool_result.Deferred ()) "";
  let kept, _ = judged_calls context in
  let open Yojson.Safe.Util in
  let dispositions = List.map (fun c -> c |> member "disposition" |> to_string) kept in
  check int "every way to end is told apart" 3
    (List.length (List.sort_uniq String.compare dispositions))
;;

let test_budget_still_bounds_a_large_input () =
  (* A tool [input] can itself be large, and an axis with no declared ceiling is
     the one that grows until a provider refuses. *)
  let context = turn_evidence () in
  let total = 40 in
  List.iter
    (fun index ->
       record
         context
         ~input:(`Assoc [ "index", `Int index; "body", `String (String.make 4096 'x') ])
         "")
    (List.init total Fun.id);
  let kept, omitted = completed_calls (Evidence.snapshot context) in
  check
    bool
    "rendered calls stay inside the declared budget"
    true
    (encoded_json_bytes kept <= Evidence.evidence_budget_bytes);
  check bool "older calls were dropped" true (omitted > 0);
  (* Nothing may vanish unreported: judge.md, slot effect tells the judge to read
     [completed_tool_calls_omitted] before treating the list as the whole turn. *)
  check int "every call is either kept or counted" total (List.length kept + omitted);
  let open Yojson.Safe.Util in
  check
    int
    "the newest call survives"
    (total - 1)
    (List.nth kept (List.length kept - 1)
     |> member "input"
     |> member "index"
     |> to_int)
;;

(* Every judged call of a turn writes out the calls before it. Measuring those
   calls again each time would allocate at least their text. *)
let test_a_later_snapshot_does_not_write_the_calls_again () =
  let context = turn_evidence () in
  List.iter
    (fun index ->
       record
         context
         ~input:(`Assoc [ "index", `Int index; "body", `String (String.make 1000 'x') ])
         "")
    (List.init 40 Fun.id);
  let first = (Evidence.snapshot context).snapshot () in
  let before = Gc.allocated_bytes () in
  let second = (Evidence.snapshot context).snapshot () in
  let allocated = Gc.allocated_bytes () -. before in
  let kept, omitted = completed_calls (Evidence.snapshot context) in
  check int "every call fits" 0 omitted;
  check bool "the same calls make the same snapshot" true (Yojson.Safe.equal first second);
  check
    bool
    "the later snapshot allocates less than the calls' text"
    true
    (allocated < float_of_int (encoded_json_bytes kept))
;;

let test_concurrent_tool_observers_commit_as_transactions () =
  Eio_main.run @@ fun _env ->
  let serialize =
    Masc.Keeper_run_tools_hooks.create_tool_observer_serialization ()
  in
  let trace = ref [] in
  let record event = trace := event :: !trace in
  let first_entered, resolve_first_entered = Eio.Promise.create () in
  let release_first, resolve_release_first = Eio.Promise.create () in
  let second_attempting, resolve_second_attempting = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      serialize (fun () ->
        record "receipt:first";
        Eio.Promise.resolve resolve_first_entered ();
        Eio.Promise.await release_first;
        record "activity:first"));
    Eio.Promise.await first_entered;
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.resolve resolve_second_attempting ();
      serialize (fun () ->
        record "receipt:second";
        record "activity:second"));
    Eio.Promise.await second_attempting;
    (* Give the second fiber a scheduling turn while the first observer is
       suspended. Without the production serialization boundary this would put
       the second receipt/activity pair inside the first pair. *)
    Eio.Fiber.yield ();
    Eio.Promise.resolve resolve_release_first ());
  check
    (list string)
    "receipt and activity effects share one completion order"
    [ "receipt:first"
    ; "activity:first"
    ; "receipt:second"
    ; "activity:second"
    ]
    (List.rev !trace)
;;

let test_failed_tool_observer_releases_next_completion () =
  Eio_main.run @@ fun _env ->
  let serialize =
    Masc.Keeper_run_tools_hooks.create_tool_observer_serialization ()
  in
  (match serialize (fun () -> raise Exit) with
   | () -> fail "failed observer unexpectedly returned"
   | exception Exit -> ());
  let observed = ref false in
  serialize (fun () -> observed := true);
  check bool "a reported observer failure does not poison later receipts" true !observed
;;


(* Claude Code, Antigravity and Muse answer MASC tools through an MCP server
   that can run calls concurrently, so receipts are keyed by call id. *)
let test_official_receipts_key_by_call_id () =
  let module Receipts = Masc.Keeper_official_client_tool_receipts in
  let module Join = Masc.Keeper_execution_join in
  Fun.protect ~finally:Join.For_testing.clear @@ fun () ->
  Eio_main.run @@ fun _env ->
  let received = ref [] in
  let receipts = Receipts.create ~notify:(on_tool_result (fun ~block_index ~tool_call_id ~execution_id ->
        received :=
          Printf.sprintf "%d %s %s" block_index tool_call_id
            (Ids.Execution_id.to_string execution_id) :: !received)) in
  let hooks = Receipts.hooks receipts Agent_core.Hooks.empty in
  let invoke hook event = match hook with
    | Some hook -> ignore (hook event) | None -> fail "receipt hook missing" in
  let invocation call_id = Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:call_id ~turn:1
      ~completion:Agent_core.Tool_contract.Continue_after_success
      ~schedule:{planned_index=0; batch_index=0; batch_size=1;
                 execution_mode=Agent_core.Tool_contract.Serial} in
  let pre invocation = invoke hooks.pre_tool_use (Agent_core.Hooks.PreToolUse {
      invocation; tool_name="Read"; input=`Assoc []; usage=None }) in
  let commit invocation execution_id =
    Join.record ~invocation ~execution_id;
    invoke hooks.post_tool_use (Agent_core.Hooks.PostToolUse {
      invocation; tool_name="Read"; input=`Assoc [];
      output=Ok {Agent_core.Types.content="ok"; content_blocks=None; _meta=None};
      result_bytes=2; duration_ms=1. }) in
  let delivered () = List.rev !received in
  Receipts.start receipts ~call_id:"call-a" ~block_index:1;
  Receipts.start receipts ~call_id:"call-b" ~block_index:2;
  let a = invocation "call-a" and b = invocation "call-b" in
  pre a;
  pre b;
  commit b "exec-b";
  commit a "exec-a";
  check (list string) "each receipt names the block of its own call, in commit order"
    ["2 call-b exec-b"; "1 call-a exec-a"] (delivered ());
  check bool "an open call id cannot open a second block" true
    (match Receipts.start receipts ~call_id:"call-a" ~block_index:3 with
     | () -> false
     | exception Failure _ -> true);
  Receipts.finish receipts ~call_id:"call-a";
  Receipts.finish receipts ~call_id:"call-b";
  check bool "a closed call id has no block to close" true
    (match Receipts.finish receipts ~call_id:"call-a" with
     | () -> false
     | exception Failure _ -> true);
  Receipts.start receipts ~call_id:"call-a" ~block_index:3;
  let again = invocation "call-a" in
  pre again;
  commit again "exec-a2";
  check (list string) "a reused call id reports its new block"
    ["2 call-b exec-b"; "1 call-a exec-a"; "3 call-a exec-a2"] (delivered ())
;;

(* A call refused before the handler runs used to leave only a counter. The
   keeper's own history showed nothing, so it repeated the same malformed call
   every turn. An executed failure must still be written once, not twice:
   [post_tool_use] already records that one. *)
let test_codex_receipts_reach_live_and_cancelled_history () =
  with_temp_base_path @@ fun base_path ->
  let module Log = Masc.Keeper_tool_call_log in
  let module Receipts = Masc.Keeper_official_client_tool_receipts in
  let module Accum = Masc.Keeper_stream_tool_accum in
  let module Bridge = Masc.Keeper_chat_agent_core_stream_bridge in
  let module Events = Masc.Keeper_chat_events in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Log.reset_for_testing ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Log.reset_for_testing ();
      Log.init ~base_path ();
      let accum = Accum.create () in
      ignore (Accum.start_runtime_attempt accum);
      let bridge = ref (Bridge.empty_state ()) in
      let feed event =
        Accum.on_event accum event;
        let translated = Bridge.translate ~redact_text:Fun.id ~base_dir:base_path
            ~stream_scope:(Accum.current_stream_scope accum) !bridge event in
        bridge := translated.bridge_state
      in
      feed (Agent_core.Types.MessageStart { id="codex-turn"; model="fixture"; usage=None });
      let received = ref [] in
      let receipts = Receipts.create ~notify:(on_tool_result (fun ~block_index ~tool_call_id ~execution_id ->
        let rows = match Log.read_recent ~keeper_name:"codex-receipts" () with
          | Ok rows -> rows | Error (Log.Index_unavailable detail) -> fail detail in
        check bool "receipt only after readable log commit" true
          (List.exists (fun row ->
            Yojson.Safe.Util.member "execution_id" row =
              `String (Ids.Execution_id.to_string execution_id)) rows);
        let occurrence = match Accum.record_official_execution_id accum
            ~block_index ~tool_call_id ~execution_id with
          | Ok occurrence -> occurrence | Error detail -> fail detail in
        bridge := Bridge.record_tool_result !bridge occurrence;
        received := execution_id :: !received)) in
      let original = Masc.Keeper_hooks_agent_core.make_hooks
          ~config:(Masc.Workspace.default_config base_path)
          ~meta_ref:(ref (make_meta "codex-receipts"))
          ~turn_ctx_cell:(Log.create_turn_ctx_cell ())
          ~trace_id:"codex-receipts-trace" ~keeper_turn_id:1 () in
      let hooks = Receipts.hooks receipts { original with pre_tool_use=None } in
      let invoke hook event = match hook with
        | Some hook -> ignore (hook event) | None -> fail "receipt hook missing" in
      let start index =
        Receipts.start receipts ~call_id:"reused-provider-id" ~block_index:index;
        feed (Agent_core.Types.ContentBlockStart { index; content_type="tool_use";
          tool_id=Some "reused-provider-id"; tool_name=Some "Read" });
        feed (Agent_core.Types.ContentBlockDelta { index;
          delta=Agent_core.Types.InputJsonSnapshot {|{"file_path":"fixture.ml"}|} })
      in
      let invocation index = Agent_core.Tool_contract.Invocation.create
          ~tool_use_id:"reused-provider-id" ~turn:1
          ~completion:Agent_core.Tool_contract.Continue_after_success
          ~schedule:{planned_index=index; batch_index=0; batch_size=1;
                     execution_mode=Agent_core.Tool_contract.Serial} in
      let execute index output =
        start index;
        let invocation = invocation index in
        invoke hooks.pre_tool_use (Agent_core.Hooks.PreToolUse {
          invocation; tool_name="Read"; input=`Assoc []; usage=None });
        invoke hooks.post_tool_use (Agent_core.Hooks.PostToolUse {
          invocation; tool_name="Read"; input=`Assoc []; output;
          result_bytes=7; duration_ms=1. });
        invocation
      in
      let first = execute 1 (Ok {Agent_core.Types.content="read ok"; content_blocks=None; _meta=None}) in
      check bool "receipt observer does not consume event-bus join" true
        (Option.is_some (Masc.Keeper_execution_join.take ~invocation:first));
      feed (Agent_core.Types.ContentBlockStop {index=1});
      Receipts.finish receipts ~call_id:"reused-provider-id";
      let second =
        execute 2 (Error Agent_core.Types.{ message = "read refused";
                                        recoverable = false; error_class = None }) in
      (* Both post hooks precede ToolCompleted, but this execution owns exactly
         one readiness receipt and leaves the bus join untouched. *)
      invoke hooks.post_tool_use_failure (Agent_core.Hooks.PostToolUseFailure {
        invocation=second; tool_name="Read"; input=`Assoc [];
        stage=Agent_core.Hooks.Execution; duration_ms=1.; error="read refused" });
      check int "executed error reports once before turn end" 2 (List.length !received);
      check bool "reused provider id keeps distinct execution receipts" true
        (match !received with [a;b] ->
           not (Ids.Execution_id.equal a b)
         | _ -> false);
      check bool "error hooks leave join for ToolCompleted" true
        (Option.is_some (Masc.Keeper_execution_join.take ~invocation:second));
      feed (Agent_core.Types.ContentBlockStop {index=2});
      Receipts.finish receipts ~call_id:"reused-provider-id";
      start 3;
      let rejected = invocation 3 in
      invoke hooks.pre_tool_use (Agent_core.Hooks.PreToolUse {
        invocation=rejected; tool_name="Read"; input=`Assoc []; usage=None });
      invoke hooks.post_tool_use_failure (Agent_core.Hooks.PostToolUseFailure {
        invocation=rejected; tool_name="Read"; input=`Assoc [];
        stage=Agent_core.Hooks.Validation_before_execution;
        duration_ms=1.; error="invalid arguments" });
      check int "validation rejection also delivers its durable result" 3 (List.length !received);
      (* Cancellation before the rejected call's ContentBlockStop retains its receipt. *)
      let saved = Accum.to_tool_calls_for_failure accum in
      check int "cancelled history retains all committed results" 3 (List.length saved);
      check bool "history uses exact live execution ids" true
        (List.for_all (fun (row : Masc.Keeper_chat_store.tool_call) ->
          match row.execution_id with
          | Some id -> List.exists (Ids.Execution_id.equal id) !received
          | None -> false) saved);
      let failed = Bridge.fail_stream !bridge ~reason:"operator interrupted" in
      check bool "cancellation cannot quarantine committed live rows" false
        (List.exists (function
          | Events.Agent_core_stream_protocol_error {quarantined_occurrence=Some _; _} -> true
          | _ -> false) failed.chat_events);
      ignore (Accum.start_runtime_attempt accum);
      check int "fallback retains prior committed history" 3
        (List.length (Accum.to_tool_calls_for_failure accum)))
;;

let test_retained_observation_commits_through_production_hook () =
  with_temp_base_path @@ fun base_path ->
  let module Log = Masc.Keeper_tool_call_log in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Log.reset_for_testing ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Log.reset_for_testing ();
      let reference = Tool_blob_store.put_durable
          (Tool_blob_store.create ~base_path) ~bytes:"complete observed page"
          ~mime:"application/vnd.masc.browser-scene+json" in
      let invocation planned_index =
        Agent_core.Tool_contract.Invocation.create ~tool_use_id:"" ~turn:1
          ~completion:Agent_core.Tool_contract.Continue_after_success
          ~schedule:{ planned_index; batch_index=0; batch_size=2;
                      execution_mode=Agent_core.Tool_contract.Concurrent } in
      let first = invocation 0 and second = invocation 1 in
      let retain invocation =
        Masc.Keeper_tool_invocation.carry invocation (fun carried ->
          { carried with
            artifacts = [reference]; disposition = Some (Tool_result.Deferred ()) }) in
      let retained invocation =
        List.length (Masc.Keeper_tool_invocation.carried invocation).artifacts in
      retain first;
      retain second;
      let hooks = Masc.Keeper_hooks_agent_core.make_hooks
          ~config:(Masc.Workspace.default_config base_path)
          ~meta_ref:(ref (make_meta "observation-reader"))
          ~turn_ctx_cell:(Log.create_turn_ctx_cell ())
          ~trace_id:"observation-trace" ~keeper_turn_id:1 () in
      let post = match hooks.Agent_core.Hooks.post_tool_use with
        | Some hook -> hook | None -> fail "post tool hook missing" in
      let event invocation = Agent_core.Hooks.PostToolUse {
        invocation; tool_name="BrowserRead"; input=`Assoc [];
        output=Ok { Agent_core.Types.content="inline scene";
                    content_blocks=None; _meta=None };
        result_bytes=12; duration_ms=1. } in
      let rejected = try ignore (post (event first)); false with
        | Eio.Cancel.Cancelled _ as error -> raise error
        | _ -> true in
      check bool "missing log store rejects required commit" true rejected;
      check int "failed log keeps the observation for its invocation" 1 (retained first);
      Log.init ~base_path ();
      ignore (post (event first));
      check int "committed invocation releases only its carrier" 0 (retained first);
      check int "blank provider id does not consume sibling observation" 1 (retained second);
      let rows = match Log.read_recent ~keeper_name:"observation-reader" () with
        | Ok rows -> rows
        | Error (Log.Index_unavailable detail) -> fail detail in
      let row = match rows with [row] -> row | _ -> fail "exactly one durable receipt required" in
      let open Yojson.Safe.Util in
      check string "the row written on the second try still says how the call ended" "deferred"
        (row |> member "disposition" |> to_string);
      let root = match Tool_output.normalized_artifact_refs_in_json
          (row |> member "artifact_refs") with
        | [root] -> root | _ -> fail "production hook lost retained artifact" in
      check bool "durable row retains exact bytes" true
        (Agent_core_sha256.equal reference.sha256 root.sha256);
      check int "receipt joins the original scheduled occurrence" 0
        (row |> member "planned_index" |> to_int))
;;

let test_after_turn_uses_only_observed_details () =
  with_temp_base_path @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let module Key = Otel_genai.Attr_key in
  let check_turn turn reasoning_tokens expected =
    let hooks = Masc.Keeper_hooks_agent_core.make_hooks
        ~config:(Masc.Workspace.default_config base_path)
        ~meta_ref:(ref (make_meta "usage-keeper"))
        ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
        ~trace_id:"usage-trace" ~keeper_turn_id:turn () in
    let after_turn = match hooks.Agent_core.Hooks.after_turn with
      | Some hook -> hook | None -> fail "after_turn hook missing" in
    let telemetry =
      { Agent_core.Types.default_inference_telemetry with
        ttfrc_ms = Some 10.; reasoning_tokens
      ; reported_model = Some (Provider_reported_model "wire-model") }
    in
    let response : Agent_core.Types.api_response =
      { id = "resp-usage"; model = "wire-model"; unreadable_tool_uses = []
      ; stop_reason = Agent_core.Types.EndTurn
      ; content = [ Llm_provider.Types.Text "done" ]; usage = None
      ; telemetry = Some telemetry } in
    let span = ref [] and events = ref [] in
    Otel_spans.with_test_event_emitter ~enabled:true
      ~emit_attrs:(fun ~attrs -> span := attrs @ !span)
      ~emit_event:(fun ~name ~attrs ->
        if String.equal name Otel_genai.Event_name.keeper_turn_usage
        then events := attrs :: !events)
      (fun () ->
        ignore (after_turn (Agent_core.Hooks.AfterTurn { turn; response; tool_source_map = None })));
    let verify attrs =
      check bool "response identity is not projected at the Keeper boundary" false
        (List.mem_assoc Key.gen_ai_response_model attrs);
      check bool "a timing alone does not establish request mode" false
        (List.mem_assoc Key.gen_ai_request_stream attrs);
      check bool "the turn does not relabel the request" false
        (List.mem_assoc Key.gen_ai_request_model attrs);
      check (option int) "reported reasoning token count" expected
        (match List.assoc_opt Key.gen_ai_usage_reasoning_output_tokens attrs with
         | None -> None | Some (`Int n) -> Some n | Some _ -> fail "non-integer token count")
    in
    check bool "the turn does not change request attributes" true (!span = []);
    match !events with
    | [ attrs ] -> verify attrs
    | _ -> fail "expected one inference details event"
  in
  check_turn 1 None None;
  check_turn 2 (Some 0) (Some 0);
  check_turn 3 (Some (-1)) None;
  check_turn 4 (Some 7) (Some 7)
;;

(* The before_turn hook runs once per agent-core turn, ahead of that turn's
   provider request, so the preview shows the wait instead of the tool the
   previous turn ran. *)
let test_before_turn_shows_the_provider_wait () =
  with_temp_base_path @@ fun base_path ->
  Eio_main.run @@ fun _env ->
  let keeper_name = "before-turn-keeper" in
  let writer =
    Masc.Keeper_turn_preview.reset ~base_path ~execution_scope:None ~turn_ref:None ~keeper_name
      ~now:1. ~redaction:Masc.Keeper_secret_redaction.empty
  in
  Masc.Keeper_turn_preview.note_tool_started ~writer:(Some writer) ~now:2. ~tool_use_id:None
    ~tool_name:"Execute" ~cohort:None ~reach:None;
  let hooks = Masc.Keeper_hooks_agent_core.make_hooks
      ~config:(Masc.Workspace.default_config base_path)
      ~meta_ref:(ref (make_meta keeper_name))
      ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
      ~trace_id:"before-turn-trace" ~keeper_turn_id:1 ~preview:writer () in
  (match hooks.Agent_core.Hooks.before_turn with
   | Some hook ->
     ignore (hook (Agent_core.Hooks.BeforeTurn { turn = 2; messages = [] })
             : Agent_core.Hooks.hook_decision)
   | None -> fail "before_turn hook missing");
  match Masc.Keeper_turn_preview.current ~keeper_name with
  | Some preview ->
    check bool "the turn waits on the provider" true
      (preview.activity = Masc.Keeper_turn_preview.Awaiting_response);
    check (option string) "the tool stays the last observed tool" (Some "Execute")
      preview.last_tool
  | None -> fail "no preview for a keeper that was reset"
;;

(* The TUI files a turn's frames under the keeper turn its observation
   names. The hooks already hold that id, so the observation carries it and
   no consumer recomputes it from [total_turns]. *)
let test_the_turn_observation_names_its_keeper_turn () =
  with_temp_base_path @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let hooks = Masc.Keeper_hooks_agent_core.make_hooks
      ~config:(Masc.Workspace.default_config base_path)
      ~meta_ref:(ref (make_meta "observation-keeper"))
      ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
      ~trace_id:"observation-trace" ~keeper_turn_id:2275 () in
  let after_turn = match hooks.Agent_core.Hooks.after_turn with
    | Some hook -> hook | None -> fail "after_turn hook missing" in
  let response : Agent_core.Types.api_response =
    { id = "resp-observation"; model = "model"; unreadable_tool_uses = []; stop_reason = Agent_core.Types.EndTurn
    ; content = [ Llm_provider.Types.Text "done" ]; usage = None; telemetry = None } in
  let before = Masc.Sse.current_id () in
  ignore (after_turn (Agent_core.Hooks.AfterTurn { turn = 0; response; tool_source_map = None }));
  let observations =
    Masc.Sse.get_events_after_for_test before
    |> List.filter_map (fun (delivery : Masc.Sse.delivery) ->
      match delivery.payload with
      | `Assoc fields
        when List.assoc_opt "type" fields = Some (`String "keeper_turn_observation") ->
        Some fields
      | _ -> None) in
  match observations with
  | [ fields ] ->
    check (option int) "keeper_turn_id" (Some 2275)
      (match List.assoc_opt "keeper_turn_id" fields with
       | Some (`Int keeper_turn_id) -> Some keeper_turn_id
       | Some _ | None -> None);
    check (option int) "the session ordinal stays under turn" (Some 0)
      (match List.assoc_opt "turn" fields with
       | Some (`Int turn) -> Some turn
       | Some _ | None -> None)
  | observations -> failf "expected one observation, got %d" (List.length observations)
;;

(* A run resumed in a new process restores its turn from the durable
   execution journal and fires [AfterRestoredTurn] before any tool runs
   (#30728). The keeper hook used to send it as [Turn_collected], which the
   collector seals only against streamed blocks; a fresh collector holds none,
   so the seal failed and the resume failed before its first tool. The hook
   now hands the journaled admission over as [Turn_restored], and a second
   delivery of the same turn is a no-op. *)
let test_a_restored_turn_seals_a_fresh_collector () =
  with_temp_base_path @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let accum = Masc.Keeper_stream_tool_accum.create () in
  let observe (observation : Masc.Keeper_hooks_agent_core.tool_stream_observation) =
    match observation with
    | Masc.Keeper_hooks_agent_core.Turn_restored { turn; response; tool_source_map } ->
      (match
         Masc.Keeper_stream_tool_accum.seal_restored_turn accum ~turn ~response
           ~tool_source_map
       with
       | Ok () -> ()
       | Error detail -> failwith ("tool stream occurrence mapping rejected: " ^ detail))
    | Masc.Keeper_hooks_agent_core.Attempt_effect _
    | Masc.Keeper_hooks_agent_core.Turn_collected _
    | Masc.Keeper_hooks_agent_core.Turn_closed_without_sources _
    | Masc.Keeper_hooks_agent_core.Runtime_attempt_started _
    | Masc.Keeper_hooks_agent_core.Client_reported _ ->
      fail "a restored turn reports only its journaled admission"
  in
  let hooks = Masc.Keeper_hooks_agent_core.make_hooks
      ~config:(Masc.Workspace.default_config base_path)
      ~meta_ref:(ref (make_meta "restored-keeper"))
      ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
      ~trace_id:"restored-trace" ~keeper_turn_id:1
      ~on_tool_stream_observation:observe () in
  let after_turn = match hooks.Agent_core.Hooks.after_turn with
    | Some hook -> hook | None -> fail "after_turn hook missing" in
  let response : Agent_core.Types.api_response =
    { id = "resp-restored"; model = "model"; unreadable_tool_uses = []
    ; stop_reason = Agent_core.Types.StopToolUse
    ; content =
        [ Llm_provider.Types.ToolUse { id = "call-a"; name = "read"; input = `Assoc [] }
        ; Llm_provider.Types.ToolUse { id = "call-b"; name = "write"; input = `Assoc [] } ]
    ; usage = None; telemetry = None } in
  let tool_source_map : Agent_core.Hooks.admitted_tool_source_map =
    { admitted_tool_sources =
        [ { planned_index = 0; source_tool_use_ordinal = 0
          ; name_resolution = Agent_core.Hooks.Registered_name }
        ; { planned_index = 1; source_tool_use_ordinal = 1
          ; name_resolution = Agent_core.Hooks.Registered_name } ]
    ; source_tool_use_count = 2 } in
  let deliver () =
    check bool "the restored turn continues" true
      (Agent_core.Hooks.classify_decision
         (after_turn (Agent_core.Hooks.AfterRestoredTurn { turn = 5; response; tool_source_map }))
       = Agent_core.Hooks.K_Continue)
  in
  let call_ids () =
    List.map (fun (call : Masc.Keeper_chat_store.tool_call) -> call.call_id)
      (Masc.Keeper_stream_tool_accum.to_tool_calls accum)
  in
  deliver ();
  check (list string) "each admitted call is a row" [ "call-a"; "call-b" ] (call_ids ());
  (match
     Masc.Keeper_stream_tool_accum.record_execution_id accum ~tool_call_id:"call-b"
       ~turn:5 ~planned_index:1 ~execution_id:(Ids.Execution_id.of_string "exec-restored-b")
   with
   | Ok occurrence -> check int "the execution joins its provider call place" 1 occurrence.block_index
   | Error detail -> fail detail);
  deliver ();
  check (list string) "a second delivery adds no row" [ "call-a"; "call-b" ] (call_ids ())
;;

(* What the completion hook writes to the cost ledger for each kind of
   attempt. An official client that already reported on its stream is
   repeated by a response with usage, so no row; a response without usage
   (a host stop) still records the missing usage, under no scope. An
   AGENT_CORE response is one request; without usage its row has no scope
   either. Only an AGENT_CORE response is a reading of the turn's spend, so
   only its row records the observation. *)
let spend_observation_of_row json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt Masc.Keeper_spend_observation.field fields with
     | Some `Null -> "none"
     | Some observation ->
       (match Masc.Keeper_spend_observation.of_json observation with
        | Ok (Masc.Keeper_spend_observation.Agent_core_response { usage = Some _; _ }) ->
          "agent_core_response"
        | Ok (Masc.Keeper_spend_observation.Agent_core_response { usage = None; _ }) ->
          "agent_core_response_without_usage"
        | Ok (Masc.Keeper_spend_observation.Client_report _) -> "client_report"
        | Error error -> failf "spend observation: %s" error)
     | None -> fail "the row has no spend observation field")
  | _ -> fail "a cost row must be an object"
;;

let test_the_completion_hook_rows_by_attempt () =
  let rows_for ?telemetry ?(inspect = fun _ _ -> ()) ~attempt ~usage () =
    with_temp_base_path @@ fun base_path ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Time_compat.set_clock (Eio.Stdenv.clock env);
    let config = Masc.Workspace.default_config base_path in
    let masc_root = Masc.Workspace.masc_dir config in
    let hooks = Masc.Keeper_hooks_agent_core.make_hooks
        ~config
        ~meta_ref:(ref (make_meta "ledger-keeper"))
        ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
        ~trace_id:"ledger-trace" ~keeper_turn_id:7
        ~current_attempt_usage:(fun () -> attempt)
        ~trajectory_acc:
          (Trajectory.create_accumulator
             ~masc_root ~keeper_name:"ledger-keeper" ~trace_id:"ledger-trace" ())
        () in
    let after_turn = match hooks.Agent_core.Hooks.after_turn with
      | Some hook -> hook | None -> fail "after_turn hook missing" in
    let response : Agent_core.Types.api_response =
      { id = "resp-ledger"; model = "model"; unreadable_tool_uses = []; stop_reason = Agent_core.Types.EndTurn
      ; content = [ Llm_provider.Types.Text "done" ]; usage; telemetry } in
    ignore (after_turn (Agent_core.Hooks.AfterTurn { turn = 0; response; tool_source_map = None }));
    Dated_jsonl.read_recent (Cost_ledger.store_of_masc_root masc_root) 10
    |> List.map (fun json ->
      match Cost_ledger.of_json json with
      | Ok ({ Cost_ledger.usage_projection = Cost_ledger.Raw_observation scope; usage; _ } as row) ->
        inspect row json;
        check bool "a hook without a direct operation names none" false
          (Yojson.Safe.Util.to_assoc json |> List.mem_assoc "operation_id");
        ( Runtime_usage_scope.to_string scope
        , (match usage with
           | Cost_ledger.Usage_missing -> "missing"
           | Cost_ledger.Usage_partial _ -> "partial"
           | Cost_ledger.Usage_reported _ -> "reported")
        , spend_observation_of_row json )
      | Ok
          { Cost_ledger.usage_projection =
              Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _
          ; _
          } -> fail "the completion hook wrote a resolved row"
      | Error error -> failf "cost row: %s" (Cost_ledger.decode_error_to_string error))
  in
  let usage : Agent_core.Types.api_usage =
    { input_tokens = 900; output_tokens = 7; cache_creation_input_tokens = 0
    ; cache_read_input_tokens = 800; cost_usd = None } in
  let client ~reported =
    Some (Masc.Keeper_hooks_agent_core_response.Client_stream_attempt { reported }) in
  let rows = list (triple string string string) in
  check rows "a reported client response is not written again" []
    (rows_for ~attempt:(client ~reported:true) ~usage:(Some usage) ());
  check rows "a client response without usage after reports"
    [ "unavailable", "missing", "none" ]
    (rows_for ~attempt:(client ~reported:true) ~usage:None ());
  check rows "a client response no report preceded"
    [ "unavailable", "missing", "none" ]
    (rows_for ~attempt:(client ~reported:false) ~usage:None ());
  check rows "an AGENT_CORE response is one request"
    [ "per_request", "reported", "agent_core_response" ]
    (rows_for ~attempt:(Some Masc.Keeper_hooks_agent_core_response.Agent_core_attempt) ~usage:(Some usage) ());
  check rows "an AGENT_CORE response without usage has no scope"
    [ "unavailable", "missing", "agent_core_response_without_usage" ]
    (rows_for ~attempt:(Some Masc.Keeper_hooks_agent_core_response.Agent_core_attempt) ~usage:None ());
  let zero = Some Agent_core.Types.zero_api_usage in
  check rows "a reported zero is written by the official client's stream only" []
    (rows_for ~attempt:(client ~reported:true) ~usage:zero ());
  let attempt = Some Masc.Keeper_hooks_agent_core_response.Agent_core_attempt in
  let telemetry reported_input_tokens reported_output_tokens =
    { Agent_core.Types.default_inference_telemetry with
      reported_token_usage = Some { reported_input_tokens; reported_output_tokens } }
  in
  check rows "two zeroes are a measured response"
    [ "per_request", "reported", "agent_core_response" ]
    (rows_for ~attempt ~usage:zero ~telemetry:(telemetry (Some 0) (Some 0)) ());
  let partial ~input ~output ~price =
    let inspect row json =
      let observed = Cost_ledger.observed_usage row json in
      check (option int) "only reported input" input observed.input;
      check (option int) "only reported output" output observed.output;
      check (option (float 0.)) "reported price remains auditable" price observed.price;
      check (option string) "partial coverage is explicit" (Some "partial")
        Yojson.Safe.Util.(json |> member "usage_trust" |> to_string_option);
      let settled = { row with Cost_ledger.usage_projection = Cost_ledger.Resolved_delta } in
      check bool "a partial pair cannot be read as settled spend" true
        (Result.is_error (Cost_ledger.of_json (Cost_ledger.to_json settled)))
    in
    check rows "incomplete provider report remains a raw request without a spend pair"
      [ "per_request", "partial", "agent_core_response_without_usage" ]
      (rows_for ~attempt ~inspect ~usage:(Some { usage with cost_usd = price })
         ~telemetry:(telemetry input output) ())
  in
  partial ~input:(Some 900) ~output:None ~price:(Some 0.25);
  partial ~input:None ~output:(Some 0) ~price:None;
  partial ~input:None ~output:None ~price:(Some 0.);
  check rows "neither counter nor charge"
    [ "unavailable", "missing", "agent_core_response_without_usage" ]
    (rows_for ~attempt ~usage:(Some usage) ~telemetry:(telemetry None None) ());
  check rows "a partial terminal report cannot duplicate its stream" []
    (rows_for ~attempt:(client ~reported:true) ~usage:(Some usage)
       ~telemetry:(telemetry (Some 900) None) ())
;;

let with_agent_core_readings f =
  with_temp_base_path @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let config = Masc.Workspace.default_config base_path in
  let masc_root = Masc.Workspace.masc_dir config in
  let readings = ref [] in
  let meta = { (make_meta "ledger-keeper") with
    current_task_id = Some (Result.get_ok (Keeper_id.Task_id.of_string "task-042")) } in
  let meta_ref = ref meta in
  let operation_id = Result.get_ok (Keeper_operation_id.of_string "kmsg-direct-reading") in
  let hooks = Masc.Keeper_hooks_agent_core.make_hooks
      ~operation_id
      ~config
      ~meta_ref
      ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
      ~trace_id:"ledger-trace" ~keeper_turn_id:7
      ~current_attempt_usage:(fun () -> Some Masc.Keeper_hooks_agent_core_response.Agent_core_attempt)
      ~on_agent_core_response_usage:(fun ~task_id ~response_id:_ ~ordinal:_ ~model:_ usage ->
        readings := (task_id, usage) :: !readings)
      ~trajectory_acc:
        (Trajectory.create_accumulator ~masc_root:(Masc.Workspace.masc_dir config)
           ~keeper_name:meta.name ~trace_id:"ledger-trace" ())
      () in
  let after_turn = match hooks.Agent_core.Hooks.after_turn with
    | Some hook -> hook | None -> fail "after_turn hook missing" in
  f ~after_turn ~meta_ref ~operation_id ~readings ~masc_root
;;

(* An AGENT_CORE response's reading carries the cache counts its raw row
   writes (#47538). The wire reported a cache read and no cache write: the
   row writes the write as null, and the reading the spend resolves from
   keeps it unreported instead of a count of zero. *)
let test_an_agent_core_reading_keeps_an_unreported_cache_write_unreported () =
  with_agent_core_readings @@ fun ~after_turn ~meta_ref ~operation_id ~readings ~masc_root ->
  let meta = !meta_ref in
  let response : Agent_core.Types.api_response =
    { id = "resp-ledger"; model = "model"; unreadable_tool_uses = []
    ; stop_reason = Agent_core.Types.EndTurn
    ; content = [ Llm_provider.Types.Text "done" ]
    ; usage =
        Some
          { input_tokens = 900; output_tokens = 7; cache_creation_input_tokens = 0
          ; cache_read_input_tokens = 800; cost_usd = None }
    ; telemetry =
        Some
          (Agent_core.Types.with_reported_cache_usage
             ~cache_creation_input_tokens:None
             ~cache_read_input_tokens:(Some 800)
             None) } in
  ignore (after_turn (Agent_core.Hooks.AfterTurn { turn = 0; response; tool_source_map = None }));
  let cache_counts (sample : Masc.Keeper_usage_resolution.sample) =
    sample.cache_creation_input_tokens, sample.cache_read_input_tokens
  in
  let counts = option (pair (option int) (option int)) in
  (match !readings with
   | [ task_id, usage ] ->
     check (option string) "live spend has the execution's Task" (Some "task-042") task_id;
     check counts "the spend's reading" (Some (None, Some 800)) (Option.map cache_counts usage)
   | readings -> failf "expected one reading, got %d" (List.length readings));
  let store = Cost_ledger.store_of_masc_root masc_root in
  (match Dated_jsonl.read_recent store 10 with
  | [ (`Assoc fields as row) ] ->
    let field name =
      Yojson.Safe.to_string (Option.value (List.assoc_opt name fields) ~default:`Null)
    in
    check string "the raw response names its admitted direct operation"
      (Keeper_operation_id.to_string operation_id)
      (Yojson.Safe.Util.(row |> member "operation_id" |> to_string));
    check (option string) "the durable observation has the same Task" (Some "task-042")
      (Result.get_ok (Cost_ledger.of_json row)).task_id;
    check (pair string string) "the raw row's cache write and read" ("null", "800")
      (field "cache_creation_tokens", field "cache_read_tokens");
    (match
       Option.map Masc.Keeper_spend_observation.of_json
         (List.assoc_opt Masc.Keeper_spend_observation.field fields)
     with
     | Some (Ok (Masc.Keeper_spend_observation.Agent_core_response { usage; _ })) ->
       check counts "the row's observation" (Some (None, Some 800)) (Option.map cache_counts usage)
     | Some (Ok (Masc.Keeper_spend_observation.Client_report _)) ->
       fail "an AGENT_CORE row recorded a client report"
     | Some (Error error) -> failf "spend observation: %s" error
     | None -> failf "the row has no spend observation: %s" (Yojson.Safe.to_string row))
  | rows -> failf "expected one row, got %d" (List.length rows));
  (* The tool observer adopts the owner projection between provider rounds.
     Earlier raw rows keep their original binding after a release and claim. *)
  meta_ref := { meta with current_task_id = None };
  ignore (after_turn (Agent_core.Hooks.AfterTurn
    { turn = 1; response = { response with id = "resp-after-release" }; tool_source_map = None }));
  let next_task = Result.get_ok (Keeper_id.Task_id.of_string "task-043") in
  meta_ref := { meta with current_task_id = Some next_task };
  ignore (after_turn (Agent_core.Hooks.AfterTurn
    { turn = 2; response = { response with id = "resp-after-claim" }; tool_source_map = None }));
  let expected = [ Some "task-042"; None; Some "task-043" ] in
  check (list (option string)) "live readings follow the active turn's Task"
    expected (List.rev_map fst !readings);
  let durable =
    Dated_jsonl.read_recent store 10
    |> List.map (fun row ->
      let row = Result.get_ok (Cost_ledger.of_json row) in
      match row.source with
      | Auto_trajectory identity -> identity.agent_core_turn_ordinal, row.task_id
      | Manual_cli -> fail "a provider response wrote a manual ledger row")
    |> List.sort compare
    |> List.map snd
  in
  check (list (option string)) "durable rows retain each reading's original Task" expected durable
;;

let test_rejected_cache_partition_stays_out_of_spend () =
  let module T = Agent_core.Types in
  let module E = Masc.Keeper_hooks_agent_core_cost_events in
  with_agent_core_readings @@ fun ~after_turn ~meta_ref:_ ~operation_id:_ ~readings ~masc_root ->
  let store = Cost_ledger.store_of_masc_root masc_root in
  let wire =
    {|{"id":"invalid-write","model":"m","choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":10,"cache_write_tokens":-1}}}|}
  in
  let response =
    match Llm_provider.Backend_openai_parse.parse_openai_response_result wire with
    | Ok response -> response
    | Error _ -> fail "expected an otherwise valid chat response"
  in
  (match T.cache_partition ~input_tokens:(Some 10) response.telemetry with
   | Cache_rejected (Some raw) ->
     check (option int) "the diagnostic read survives" (Some 10) raw.cache_read_input_tokens
   | Cache_rejected None | Cache_unreported | Cache_reported _ ->
     fail "invalid write lost its rejection or its diagnostic read");
  check (option int) "the raw parser still exposes the reported read" (Some 10)
    (T.reported_cache_read_input_tokens response);
  check (option bool) "not a hit" None (T.cache_hit response);
  let recorded = Turn_record.usage_of_reported_counts ~scope:Runtime_usage_scope.Per_request
      ~usage:response.usage ~telemetry:response.telemetry in
  let partition = pair (option int) (option int) in
  check partition "the turn still knows the input and output" (Some 10, Some 2)
    (recorded.input_tokens, recorded.output_tokens);
  check partition "the turn cannot report a full hit" (None, None)
    (recorded.cache_creation_input_tokens, recorded.cache_read_input_tokens);
  ignore (after_turn (Agent_core.Hooks.AfterTurn { turn = 0; response; tool_source_map = None }));
  let check_sample (reading : Masc.Keeper_usage_resolution.sample option) =
    match reading with
    | Some sample ->
      check (pair int int) "preserve unrelated counts" (10, 2) (sample.input_tokens, sample.output_tokens);
      check partition "no read-only hit" (None, None)
        (sample.cache_creation_input_tokens, sample.cache_read_input_tokens)
    | None -> fail "a rejected write erased the entire response"
  in
  (match !readings with
   | [ _, usage ] -> check_sample usage
   | _ -> fail "expected one live reading");
  let row = match Dated_jsonl.read_recent store 10 with
    | [ row ] -> row | _ -> fail "expected one durable reading" in
  let open Yojson.Safe.Util in
  check int "diagnostic read stays separate" 10
    (row |> member "rejected_cache_partition" |> member "cache_read_tokens" |> to_int);
  List.iter (fun field ->
    match List.assoc_opt field (to_assoc row) with
    | Some `Null -> ()
    | _ -> failf "rejected split produced %s or lost the field" field)
    [ "cache_creation_tokens"; "cache_read_tokens"; "non_cached_input_tokens"; "cache_miss_input_tokens" ];
  let request = Result.get_ok (E.request_cache_fields_of_json row) in
  check partition "no hit after ledger decoding" (None, None)
    (request.cache_creation_tokens, request.cache_read_tokens);
  ignore (Result.get_ok (Cost_ledger.of_json row));
  match Masc.Keeper_spend_observation.of_json (member Masc.Keeper_spend_observation.field row) with
  | Ok (Agent_core_response { usage; _ }) -> check_sample usage
  | Ok (Client_report _) | Error _ -> fail "expected a replayable Agent Core observation"
;;

(* The one raw row [emit_client_usage_report] writes for [report]. *)
let client_report_row ?operation_id (report : Masc.Keeper_client_usage_report.t) =
  with_temp_base_path @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let masc_root =
    Masc.Workspace.masc_dir (Masc.Workspace.default_config base_path) in
  Masc.Keeper_hooks_agent_core_response.emit_client_usage_report
    ?operation_id
    ~task_id:None
    ~masc_root
    ~agent_name:"client-keeper" ~trace_id:"client-trace" ~keeper_turn_id:3
    ~runtime_attempt:("run-1", "codex.fixture", 0)
    report;
  match Dated_jsonl.read_recent (Cost_ledger.store_of_masc_root masc_root) 10 with
  | [ `Assoc fields ] -> fields
  | rows -> failf "expected one row, got %d" (List.length rows)
;;

let client_report count : Masc.Keeper_client_usage_report.t =
  { official_turn = 2
  ; response_id = "turn-2"
  ; model = "gpt-fixture"
  ; conversation_id = "thread-1"
  ; position = Masc.Keeper_usage_resolution.Resumed
  ; usage_scope = Runtime_usage_scope.Turn_total
  ; count
  ; vendor_total_tokens = Some 1200
  }
;;

let client_counts cache_creation_input_tokens : Masc.Keeper_client_usage_report.counts =
  { input_tokens = 900; output_tokens = 7; cache_creation_input_tokens
  ; cache_read_input_tokens = Some 800; cost_usd = Some 0.01 }
;;

(* An official client's report is the turn's reading of its stream, and its
   row records the report as it was observed, a replaced count included. *)
let test_a_client_report_row_records_the_report () =
  let zero : Masc.Keeper_client_usage_report.counts =
    { input_tokens = 0; output_tokens = 0; cache_creation_input_tokens = None
    ; cache_read_input_tokens = Some 0; cost_usd = None } in
  let observe count =
    let json = `Assoc (client_report_row (client_report count)) in
    let row = Result.get_ok (Cost_ledger.of_json json) in
    let observed = Cost_ledger.observed_usage row json in
    observed.input, observed.output, fst (Cost_ledger.observed_cache_tokens json)
  in
  let axes = triple (option int) (option int) (option int) in
  check axes "reported zeros survive the cost reader" (Some 0, Some 0, Some 0)
    (observe (Masc.Keeper_client_usage_report.Running_count zero));
  check axes "an explicit replacement has no counts" (None, None, None)
    (observe Masc.Keeper_client_usage_report.Count_replaced);
  let row_for (report : Masc.Keeper_client_usage_report.t) =
    let operation_id = Result.get_ok (Keeper_operation_id.of_string "kmsg-client-reading") in
    let fields = client_report_row ~operation_id report in
    check (option string) "the client reading names its admitted operation"
      (Some (Keeper_operation_id.to_string operation_id))
      (Option.bind (List.assoc_opt "operation_id" fields) Yojson.Safe.Util.to_string_option);
    match List.assoc_opt Masc.Keeper_spend_observation.field fields with
    | Some observation -> observation
    | None -> fail "the row has no spend observation field"
  in
  List.iter
    (fun (label, report) ->
       check string label
         (Yojson.Safe.to_string
            (Masc.Keeper_spend_observation.to_json
               (Masc.Keeper_spend_observation.Client_report report)))
         (Yojson.Safe.to_string (row_for report)))
    [ ( "a running count"
      , client_report (Masc.Keeper_client_usage_report.Running_count (client_counts (Some 0))) )
    ; ( "a running count without a cache write"
      , client_report (Masc.Keeper_client_usage_report.Running_count (client_counts None)) )
    ; "a replaced count", client_report Masc.Keeper_client_usage_report.Count_replaced
    ]
;;

(* #47538: a client that does not report a cache write (a Codex breakdown
   without [cacheWriteInputTokens]) reported none, so its raw row records the
   write as unreported, not as a reported 0. A reported count, 0 included, is
   recorded as reported. *)
let test_a_client_report_row_keeps_an_unreported_cache_write_unreported () =
  List.iter
    (fun (label, cache_creation_input_tokens, expected) ->
       let fields =
         client_report_row
           (client_report
              (Masc.Keeper_client_usage_report.Running_count
                 (client_counts cache_creation_input_tokens)))
       in
       check string (label ^ ": cache write")
         (Yojson.Safe.to_string expected)
         (Yojson.Safe.to_string
            (Option.value (List.assoc_opt "cache_creation_tokens" fields) ~default:(`String "absent")));
       check string (label ^ ": cache read")
         {|800|}
         (Yojson.Safe.to_string
            (Option.value (List.assoc_opt "cache_read_tokens" fields) ~default:(`String "absent")));
       check string (label ^ ": the stored observation's cache write")
         (Yojson.Safe.to_string expected)
         (match List.assoc_opt Masc.Keeper_spend_observation.field fields with
          | Some observation ->
            Yojson.Safe.to_string
              Yojson.Safe.Util.(
                observation |> member "count" |> member "usage"
                |> member "cache_creation_input_tokens")
          | None -> "absent"))
    [ "not reported", None, `Null
    ; "a reported 0", Some 0, `Int 0
    ; "a reported count", Some 150, `Int 150
    ]
;;

let test_plain_tool_commits_before_hook_returns ~success () =
  with_temp_base_path @@ fun base_path ->
  let module Log = Masc.Keeper_tool_call_log in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Log.reset_for_testing ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Log.reset_for_testing ();
      Log.init ~base_path ();
      Eio.Switch.run @@ fun sw ->
      Log.start_flush_fiber ~sw ~clock:(Eio.Stdenv.clock env);
      (* An autonomous plain tool has neither a result-ready subscriber nor
         retained file evidence. Its row must still commit before completion. *)
      let hooks = Masc.Keeper_hooks_agent_core.make_hooks
          ~config:(Masc.Workspace.default_config base_path)
          ~meta_ref:(ref (make_meta "plain-reader"))
          ~turn_ctx_cell:(Log.create_turn_ctx_cell ())
          ~trace_id:"plain-trace" ~keeper_turn_id:1 () in
      let invocation = Agent_core.Tool_contract.Invocation.create
          ~tool_use_id:"plain-call" ~turn:1
          ~completion:Agent_core.Tool_contract.Continue_after_success
          ~schedule:{ planned_index=0; batch_index=0; batch_size=1;
                      execution_mode=Agent_core.Tool_contract.Serial } in
      if success then
        ignore ((Option.get hooks.Agent_core.Hooks.post_tool_use)
          (Agent_core.Hooks.PostToolUse {
            invocation; tool_name="masc_status"; input=`Assoc [];
            output=Ok {Agent_core.Types.content="ready"; content_blocks=None; _meta=None};
            result_bytes=5; duration_ms=1. }))
      else
        ignore ((Option.get hooks.Agent_core.Hooks.post_tool_use_failure)
          (Agent_core.Hooks.PostToolUseFailure {
            invocation; tool_name="masc_status"; input=`Assoc [];
            stage=Agent_core.Hooks.Validation_before_execution;
            duration_ms=1.; error="invalid input" }));
      check int "hook did not leave execution evidence in the async queue" 0
        (Log.queued_count_for_testing ());
      let rows = match Log.read_recent ~keeper_name:"plain-reader" () with
        | Ok rows -> rows
        | Error (Log.Index_unavailable detail) -> fail detail in
      check int "execution row is readable before ToolCompleted publication" 1
        (List.length rows))
;;

(* A failed call leaves its arguments in three records of the server: the tool
   call log, the trajectory and the server log. *)
let test_records_of_a_call_mask_the_secrets_of_its_command () =
  with_temp_base_path @@ fun base_path ->
  let module Calls = Masc.Keeper_tool_call_log in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Calls.reset_for_testing ())
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Time_compat.set_clock (Eio.Stdenv.clock env);
      Calls.reset_for_testing ();
      Calls.init ~base_path ();
      let config = Masc.Workspace.default_config base_path in
      let masc_root = Masc.Workspace.masc_dir config in
      let keeper_name = "masked-records" and trace_id = "masked-trace" in
      let trajectory_acc = Trajectory.create_accumulator ~masc_root ~keeper_name ~trace_id () in
      let hooks = Masc.Keeper_hooks_agent_core.make_hooks
          ~config
          ~meta_ref:(ref (make_meta keeper_name))
          ~turn_ctx_cell:(Calls.create_turn_ctx_cell ())
          ~trace_id ~keeper_turn_id:1 ~trajectory_acc () in
      let invocation = Agent_core.Tool_contract.Invocation.create
          ~tool_use_id:"masked-call" ~turn:1
          ~completion:Agent_core.Tool_contract.Continue_after_success
          ~schedule:{ planned_index=0; batch_index=0; batch_size=1;
                      execution_mode=Agent_core.Tool_contract.Serial } in
      let input command = `Assoc [ "command", `String command; "timeout_sec", `Int 5 ] in
      let since_seq = match Log.Ring.recent ~limit:1 () with
        | entry :: _ -> entry.Log.Ring.seq | [] -> -1 in
      ignore ((Option.get hooks.Agent_core.Hooks.post_tool_use)
        (Agent_core.Hooks.PostToolUse {
          invocation; tool_name="tool_execute"; input=input "tool --password fakepw1 && run1";
          output=Error Agent_core.Types.{ message="exit 1"; recoverable=false; error_class=None };
          result_bytes=6; duration_ms=1. }));
      let masked = input "tool --password [REDACTED] && run1" in
      let json = testable Yojson.Safe.pp Yojson.Safe.equal in
      (match Calls.read_recent ~keeper_name () with
       | Ok [ row ] -> check json "tool call log" masked (Yojson.Safe.Util.member "input" row)
       | Ok rows -> failf "expected one row, got %d" (List.length rows)
       | Error (Calls.Index_unavailable detail) -> fail detail);
      (* The trajectory keeps its rows in memory until a flush. *)
      (match Trajectory.finalize trajectory_acc Trajectory.Completed with
       | Trajectory.Finalized _ -> ()
       | Trajectory.Finalization_pending _ -> fail "the trajectory was not written");
      (match Trajectory.read_recent_lines ~masc_root ~keeper_name ~trace_id with
       | [ Trajectory.Tool_call entry ] -> check json "trajectory" masked entry.args
       | lines -> failf "expected one call, got %d lines" (List.length lines));
      let lines =
        Log.Ring.recent ~limit:50 ~since_seq ()
        |> List.map (fun (entry : Log.Ring.entry) -> entry.message)
        |> List.filter (fun line -> String_util.contains_substring line "failed_params") in
      check int "one line of the server log" 1 (List.length lines);
      check bool "it names what ran" true
        (List.exists (fun line -> String_util.contains_substring line "run1") lines);
      check bool "it holds no password" false
        (List.exists (fun line -> String_util.contains_substring line "fakepw1") lines))
;;

let test_projection_failure_keeps_execution_and_wire_outcomes_separate () =
  with_temp_base_path @@ fun base_path ->
  let module Log = Masc.Keeper_tool_call_log in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Log.reset_for_testing ())
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Log.init ~base_path ();
       let keeper_name = "projection-failure" and trace_id = "projection-failure-trace" in
       let config = Masc.Workspace.default_config base_path in
       let masc_root = Masc.Workspace.masc_dir config in
       let trajectory_acc = Trajectory.create_accumulator ~masc_root ~keeper_name ~trace_id () in
       let hooks =
         Masc.Keeper_hooks_agent_core.make_hooks
           ~config ~trajectory_acc
           ~meta_ref:(ref (make_meta keeper_name))
           ~turn_ctx_cell:(Log.create_turn_ctx_cell ())
           ~trace_id:"projection-failure-trace"
           ~keeper_turn_id:1
           ()
       in
       let invocation =
         Agent_core.Tool_contract.Invocation.create
           ~tool_use_id:"projection-failure-call"
           ~turn:1
           ~completion:Agent_core.Tool_contract.Continue_after_success
           ~schedule:
             { planned_index = 0
             ; batch_index = 0
             ; batch_size = 1
             ; execution_mode = Agent_core.Tool_contract.Serial
             }
       in
       Masc.Keeper_tool_invocation.carry invocation (fun carried ->
         { carried with disposition = Some (Tool_result.Completed ()) });
       let post_tool_use = Option.get hooks.Agent_core.Hooks.post_tool_use in
       ignore
         (post_tool_use
            (Agent_core.Hooks.PostToolUse
               { invocation
               ; tool_name = "keeper_artifact_transfer"
               ; input = `Assoc []
               ; output =
                   Error
                     { Agent_core.Types.message =
                         "tool output artifact storage failed"
                     ; recoverable = false
                     ; error_class = Some Agent_core.Types.Unknown
                     }
               ; result_bytes = 35
               ; duration_ms = 1.
               }));
       let rows =
         match Log.read_recent ~keeper_name:"projection-failure" () with
         | Ok rows -> rows
         | Error (Log.Index_unavailable detail) -> fail detail
       in
       let row =
         match rows with
         | [ row ] -> row
         | _ -> fail "projection failure must write exactly one row"
       in
       let open Yojson.Safe.Util in
       check bool "legacy success field is absent" true
         (row |> member "success" = `Null);
       check string "typed disposition preserves the completed execution"
         "completed"
         (row |> member "disposition" |> to_string);
       check string "wire outcome records the projection failure"
         "error"
         (row |> member "wire_outcome" |> to_string);
       check bool "completed execution has no fabricated failure class" true
         (row |> member "failure_class" = `Null);
       let emit planned_index disposition =
         let invocation = Agent_core.Tool_contract.Invocation.create
             ~tool_use_id:"same-provider-label" ~turn:1
             ~completion:Agent_core.Tool_contract.Continue_after_success
             ~schedule:{ planned_index; batch_index=planned_index; batch_size=1;
                         execution_mode=Agent_core.Tool_contract.Serial } in
         Masc.Keeper_tool_invocation.carry invocation (fun carried ->
           { carried with disposition = Some disposition });
         ignore (post_tool_use (Agent_core.Hooks.PostToolUse
            { invocation; tool_name="keeper_artifact_transfer"; input=`Assoc []
            ; output=Ok { Agent_core.Types.content="ack"; content_blocks=None; _meta=None }
            ; result_bytes=3; duration_ms=1. }))
       in
       emit 1 (Tool_result.Deferred ());
       emit 2 (Tool_result.Failed Tool_result.Policy_rejection);
       (match Trajectory.finalize trajectory_acc Trajectory.Completed with
        | Trajectory.Finalized _ -> ()
        | Trajectory.Finalization_pending _ -> fail "missing trajectory");
       let stats = Trajectory_tool_activity.read ~masc_root ~keeper_name ~since:0. ~retain_since:0. in
       match stats.tools with
       | [ t ] ->
         check (list int) "handler disposition takes precedence over delivery"
           [3; 1; 1; 1; 0]
           [t.call_count; t.success_count; t.deferred_count; t.failure_count; t.unknown_count]
       | _ -> fail "expected one projected tool")
;;

let test_lost_command_replies_retain_their_observations () =
  with_temp_base_path @@ fun base_path ->
  let module Log = Masc.Keeper_tool_call_log in
  let module Command = Masc.Keeper_command_result in
  let module Actions = Masc.Keeper_own_recent_actions in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Log.reset_for_testing ())
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Log.init ~base_path ();
       let keeper_name = "command-observer" and trace_id = "command-trace" and keeper_turn_id = 5 in
       (* The row writer reads the active run's cell. Invocation.turn is
          local to Agent Core, so the recent-turn index cannot use it. *)
       let turn_ctx_cell = Log.create_turn_ctx_cell () in
       Log.set_turn_context ~cell:turn_ctx_cell ~trace_id ~session_id:trace_id
         ~turn:1 ~keeper_turn_id ();
       let hooks =
         Masc.Keeper_hooks_agent_core.make_hooks
           ~config:(Masc.Workspace.default_config base_path)
           ~meta_ref:(ref (make_meta keeper_name))
           ~turn_ctx_cell ~trace_id ~keeper_turn_id ()
       in
       let post = Option.get hooks.Agent_core.Hooks.post_tool_use in
       let emit planned_index disposition result =
         let invocation =
           Agent_core.Tool_contract.Invocation.create
             ~tool_use_id:"repeated-provider-id" ~turn:1
             ~completion:Agent_core.Tool_contract.Continue_after_success
             ~schedule:{ planned_index; batch_index=planned_index; batch_size=1;
                         execution_mode=Agent_core.Tool_contract.Serial }
         in
         let execution_id = Masc.Keeper_tool_invocation.execution_id invocation in
         Masc.Keeper_tool_invocation.carry invocation (fun carried ->
           { carried with disposition = Some disposition
           ; execution_evidence = Some (`Assoc [Command.evidence_field result]) });
         ignore (post (Agent_core.Hooks.PostToolUse
           { invocation; tool_name="Execute"; input=`Assoc []
           ; output=Error { Agent_core.Types.message="no reply"; recoverable=false
                          ; error_class=Some Agent_core.Types.Unknown }
           ; result_bytes=8; duration_ms=1. }));
         Ids.Execution_id.to_string execution_id
       in
       let first = emit 0 (Tool_result.Completed ()) (Process (Unix.WEXITED 0)) in
       let second = emit 1 (Tool_result.Failed Tool_result.Dependency_unavailable) Effect_unknown in
       check bool "a repeated provider id still has two executions" false (String.equal first second);
       let rows = match Log.read_recent ~keeper_name () with
         | Ok rows -> rows
         | Error (Log.Index_unavailable detail) -> fail detail
       in
       check int "both errors reached the ledger" 2 (List.length rows);
       let calls = match Actions.turns_of_rows ~keeper_name ~max_turns:1 rows with
         | [ turn ] ->
           check int "the Keeper's absolute turn owns the replies" keeper_turn_id turn.turn_id;
           turn.calls
         | _ -> fail "missing turn for the two failed replies"
       in
       let results = List.map (fun (call : Actions.call) ->
         match call.outcome with
         | Command_call { result; reply_failed=true; execution_id=Some id } -> id, result
         | _ -> fail "a lost reply did not carry its execution and command result") calls in
       check bool "the first process finished before projection failed" true
         (List.assoc_opt first results = Some (Command.Process (Unix.WEXITED 0)));
       check bool "lost transport was never a refusal" true
         (List.assoc_opt second results = Some Command.Effect_unknown))
;;

let rejected_rows_for ?on_tool_result_ready ?(tool_name = "keeper_broadcast") ~stage () =
  with_temp_base_path @@ fun base_path ->
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Masc.Keeper_tool_call_log.reset_for_testing ())
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Masc.Keeper_tool_call_log.init ~base_path ();
       let config = Masc.Workspace.default_config base_path in
       let meta_ref = ref (make_meta "rejection-keeper") in
       let turn_ctx_cell = Masc.Keeper_tool_call_log.create_turn_ctx_cell () in
       Masc.Keeper_tool_call_log.set_turn_context ~cell:turn_ctx_cell
         ~runtime_profile:"rejection-runtime" ~tool_choice:"auto"
         ~thinking_enabled:true ();
       let hooks =
         Masc.Keeper_hooks_agent_core.make_hooks
           ~config ~meta_ref ~turn_ctx_cell 
           ~trace_id:"rejection-trace" ~keeper_turn_id:1 ?on_tool_result_ready ()
       in
       let hook =
         match hooks.Agent_core.Hooks.post_tool_use_failure with
         | Some hook -> hook
         | None -> fail "post_tool_use_failure hook is not installed"
       in
       let invocation =
         Agent_core.Tool_contract.Invocation.create
           ~tool_use_id:"call-1" ~turn:1
           ~completion:Agent_core.Tool_contract.Continue_after_success
           ~schedule:
             { planned_index = 0
             ; batch_index = 0
             ; batch_size = 1
             ; execution_mode = Agent_core.Tool_contract.Serial
             }
       in
       let _ =
         hook
           (Agent_core.Hooks.PostToolUseFailure
              { invocation
              ; tool_name
              ; input = `Assoc []
              ; stage
              ; duration_ms = 1.0
              ; error = {|"message": MISSING (required: string)|}
              })
       in
       Masc.Keeper_tool_call_log.flush_now ();
       match
         Masc.Keeper_tool_call_log.read_recent ~keeper_name:"rejection-keeper" ()
       with
       | Ok rows -> rows
       | Error (Masc.Keeper_tool_call_log.Index_unavailable detail) -> fail detail)
;;

(* The typed results the dispatch observers receive while one failure hook
   runs. The dashboard series is written by an observer, so what reaches the
   observers is what the series counts. *)
let dispatch_results_for ?tool_name ~stage () =
  let seen = ref [] in
  Tool_dispatch.clear_hooks ();
  Fun.protect
    ~finally:Tool_dispatch.clear_hooks
    (fun () ->
       Tool_dispatch.register_dispatch_observer (fun outcome result ->
         match outcome, result with
         | Dispatch_outcome.Handled, Some handled -> seen := handled :: !seen
         | (Dispatch_outcome.Handled, None) | (Dispatch_outcome.No_handler, _) -> ());
       ignore (rejected_rows_for ?tool_name ~stage ());
       List.rev !seen)
;;

(* Proves audit F397: a tool-call read index the reader cannot open is
   answered as [Error (Index_unavailable detail)] carrying the index's own
   failure text. On origin/main the same failure was logged and answered as
   [[]], which no caller could tell from a keeper that made no calls -- the
   dashboard showed "no tool calls" while the index was what was broken.

   The ledger directory is made unreadable after one row is committed, so
   the index has a ledger to advance over and cannot. Root and some
   privileged environments can still read a chmod(000) directory; that is
   checked, and there the read is expected to succeed with the row, so the
   case never claims an EACCES it did not get. *)
let test_an_unreadable_index_is_an_error_not_an_empty_read () =
  with_temp_base_path @@ fun base_path ->
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_tool_call_log.reset_for_testing ())
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Masc.Keeper_tool_call_log.init ~base_path ();
       Masc.Keeper_tool_call_log.log_call
         ~keeper_name:"blind-keeper" ~tool_name:"keeper_lane_status"
         ~input:(`Assoc []) ~output_text:"docker" ~wire_outcome:Tool_result.Ok ~duration_ms:1.0 ();
       Masc.Keeper_tool_call_log.flush_now ();
       let ledger_dir =
         match Masc.Keeper_tool_call_log.store_dir () with
         | Some dir -> dir
         | None -> fail "tool-call store did not initialise"
       in
       let previous_mode = (Unix.stat ledger_dir).Unix.st_perm in
       Fun.protect
         ~finally:(fun () -> Unix.chmod ledger_dir previous_mode)
         (fun () ->
            Unix.chmod ledger_dir 0;
            let unreadable =
              try ignore (Sys.readdir ledger_dir); false with
              | Sys_error _ -> true
              | Unix.Unix_error ((Unix.EACCES | Unix.EPERM), _, _) -> true
            in
            let outcome = Masc.Keeper_tool_call_log.read_recent ~n:10 () in
            match unreadable, outcome with
            | true, Error (Masc.Keeper_tool_call_log.Index_unavailable detail) ->
              check bool "the index names what it could not do" true
                (String.length detail > 0)
            | true, Ok rows ->
              failf "an unreadable index answered %d rows instead of an error"
                (List.length rows)
            | false, Ok [ _ ] ->
              Printf.printf
                "permission denial unavailable; verified the committed row reads back \
                 instead\n%!"
            | false, Ok rows ->
              failf "readable ledger with one committed row answered %d rows"
                (List.length rows)
            | false, Error (Masc.Keeper_tool_call_log.Index_unavailable detail) ->
              failf "readable ledger answered an index error: %s" detail))
;;

let test_validation_refusal_accounting () =
  with_temp_base_path @@ fun base_path ->
  let module Calls = Masc.Keeper_tool_call_log in
  Tool_dispatch.clear_hooks ();
  Fun.protect ~finally:(fun () ->
    Tool_dispatch.clear_hooks ();
    Masc.Keeper_execution_join.For_testing.clear ();
    Calls.reset_for_testing ()) (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Time_compat.set_clock (Eio.Stdenv.clock env);
    Calls.reset_for_testing ();
    Calls.init ~base_path ();
    let config = Masc.Workspace.default_config base_path in
    let masc_root = Masc.Workspace.masc_dir config in
    let keeper_name = "validation-cost" and trace_id = "validation-trace" in
    let trajectory_acc = Trajectory.create_accumulator ~masc_root ~keeper_name ~trace_id () in
    let hooks = Masc.Keeper_hooks_agent_core.make_hooks ~config
        ~meta_ref:(ref (make_meta keeper_name)) ~turn_ctx_cell:(Calls.create_turn_ctx_cell ())
        ~trace_id ~keeper_turn_id:1 ~trajectory_acc () in
    let ran = ref 0 and seen = ref [] in
    Tool_dispatch.register_dispatch_observer (fun _ result ->
      Option.iter (fun value -> seen := value :: !seen) result);
    let name = "count_items" in
    let tool = Agent_core.Tool.create ~name ~description:"validation fixture"
        ~parameters:[{Agent_core.Types.name="count";description="count";param_type=Integer;required=true}]
        (fun _ -> incr ran; Ok { Agent_core.Types.content="unexpected"; content_blocks=None; _meta=None }) in
    let report = Agent_core.Agent_tools.execute_tools ~context:(Agent_core.Context.create_sync ())
        ~tools:[tool] ~hooks:{hooks with pre_tool_use=None}
        ~event_bus:None ~tracer:Agent_core.Tracing.null ~agent_name:keeper_name
        ~turn_count:1 ~usage:Agent_core.Types.empty_usage
        [Agent_core.Types.ToolUse {id="rejected"; name; input=`Assoc ["count",`String "invalid"]}] in
    check bool "model receives a correction opportunity" true (Result.is_ok report);
    check int "handler not entered" 0 !ran;
    check bool "one failed observation" true
      (List.map Tool_result.failure_class !seen = [Some Tool_result.Policy_rejection]);
    Calls.flush_now ();
    let row = match Calls.read_recent ~keeper_name () with
      | Ok [row] -> row
      | Ok rows -> failf "expected one refusal, got %d" (List.length rows)
      | Error (Calls.Index_unavailable error) -> fail error in
    check bool "shared reader sees failed" true
      (Tool_result.recorded_call_outcome row = Tool_result.Recorded_failed);
    check (option string) "typed refusal" (Some "policy_rejection") (Json_util.get_string row "failure_class");
    let id = Option.get (Json_util.get_string row "execution_id") in
    (match Trajectory.finalize trajectory_acc Trajectory.Completed with
     | Trajectory.Finalized _ -> ()
     | Trajectory.Finalization_pending _ -> fail "missing trajectory");
    (match Trajectory.read_recent_lines ~masc_root ~keeper_name ~trace_id with
     | [Trajectory.Tool_call entry] ->
       check (option string) "same execution" (Some id) entry.execution_id;
       check bool "failed at the same boundary" true (entry.disposition = Some Tool_measurement.Failed)
     | entries -> failf "expected one event, got %d" (List.length entries));
    let month = Keeper_efficiency.month_of_unix_time (Unix.time ()) in
    let view = Keeper_efficiency.read_month ~masc_root ~month |> Result.get_ok in
    match view.keepers with
    | [count] -> check (list int) "one failed monthly call" [1;1;0;0]
        [count.calls;count.failed;count.unsettled;count.malformed]
    | rows -> failf "expected one reporting keeper, got %d" (List.length rows))
;;

let test_a_rejected_call_leaves_a_row () =
  let rows =
    rejected_rows_for ~stage:Agent_core.Hooks.Validation_before_execution ()
  in
  check int "exactly one row" 1 (List.length rows);
  match rows with
  | [ row ] ->
    let field name =
      match Json_util.assoc_member_opt name row with
      | Some (`String s) -> s
      | Some (`Bool b) -> string_of_bool b
      | Some other -> Yojson.Safe.to_string other
      | None -> "<absent>"
    in
    check string "the tool that refused" "keeper_broadcast" (field "tool");
    check string "recorded wire failure" "error" (field "wire_outcome");
    check string "typed failure" "failed" (field "disposition");
    check string "typed class" "policy_rejection" (field "failure_class");
    check string "legacy success field is absent" "<absent>" (field "success");
    (* The quality tables group rows by these, and a refused call counts as a
       failure there. *)
    check string "the runtime that made the call" "rejection-runtime"
      (field "runtime_profile");
    check string "its tool choice" "auto" (field "tool_choice");
    check string "its thinking mode" "true" (field "thinking_enabled");
    check bool "the argument object it was refused for" true
      (String.length (field "input") > 0);
    check bool "the refusal text" true
      (let out = field "output" in
       String.length out > 0
       && (try ignore (Str.search_forward (Str.regexp_string "MISSING") out 0); true
           with Not_found -> false))
  | _ -> fail "expected exactly one row"
;;

let test_an_executed_failure_is_not_written_twice () =
  let rows = rejected_rows_for ~stage:Agent_core.Hooks.Execution () in
  check int "post_tool_use owns that row, this hook adds none" 0 (List.length rows)
;;

let test_a_refused_call_reaches_the_dispatch_observers_once () =
  match
    dispatch_results_for
      ~tool_name:"Read"
      ~stage:Agent_core.Hooks.Validation_before_execution
      ()
  with
  | [ observed ] ->
    check string "the internal name the guarded path reports" "tool_read_file"
      (Tool_result.tool_name observed);
    check bool "counted as a failure" true (Tool_result.is_failed observed);
    check bool "a rejected request, not a runtime fault" true
      (Tool_result.failure_class observed = Some Tool_result.Policy_rejection);
    check (float 0.0) "the failure hook's measured validation duration" 1.0
      (Tool_result.duration_ms observed);
    check bool "the refusal text is the message" true
      (Tool_result.message observed = {|"message": MISSING (required: string)|})
  | observed ->
    failf "expected one observed result for the refused call, got %d"
      (List.length observed)
;;

let test_an_unknown_tool_name_reaches_the_observers_unchanged () =
  match
    dispatch_results_for
      ~stage:Agent_core.Hooks.Validation_before_execution
      ()
  with
  | [ observed ] ->
    check string "a name with no descriptor is kept" "keeper_broadcast"
      (Tool_result.tool_name observed)
  | observed ->
    failf "expected one observed result for the refused call, got %d"
      (List.length observed)
;;

let test_only_a_refusal_before_execution_reaches_the_observers () =
  List.iter
    (fun (label, stage) ->
       check int label 0 (List.length (dispatch_results_for ~stage ())))
    [ ( "an executed failure was observed by its own dispatch"
      , Agent_core.Hooks.Execution )
    ; ( "a cancelled call has no result to observe"
      , Agent_core.Hooks.Cancelled_during_execution )
    ]
;;

let test_a_cancelled_call_leaves_an_unsettled_row () =
  let announced = ref false in
  let rows =
    rejected_rows_for
      ~stage:Agent_core.Hooks.Cancelled_during_execution
      ~on_tool_result_ready:(fun ~tool_call_id:_ ~turn:_ ~planned_index:_ ~execution_id:_ ~is_error:_ ->
        announced := true)
      ()
  in
  match rows with
  | [ row ] ->
    check string "the call that was cancelled" "keeper_broadcast"
      (Option.value ~default:"<absent>" (Safe_ops.json_string_opt "tool" row));
    check (option string) "no outcome was observed" (Some "unknown")
      (Safe_ops.json_string_opt "wire_outcome" row);
    check (option string) "no disposition is claimed" None
      (Safe_ops.json_string_opt "disposition" row);
    check bool "reads back as unsettled, not as a failure" true
      (Tool_result.recorded_call_outcome row = Tool_result.Recorded_unsettled);
    check bool "no result is announced to the cancelled turn" false !announced
  | rows -> failf "expected one row for the cancelled call, got %d" (List.length rows)
;;

let test_validation_rejection_notifies_after_exact_log_commit () =
  let observed = ref None in
  let rows =
    rejected_rows_for
      ~stage:Agent_core.Hooks.Validation_before_execution
      ~on_tool_result_ready:
        (fun ~tool_call_id ~turn ~planned_index ~execution_id ~is_error ->
           check (option bool) "validation rejection reports is_error = Some true" (Some true) is_error;
           observed :=
             Some
               ( tool_call_id
               , turn
               , planned_index
               , Ids.Execution_id.to_string execution_id ))
      ()
  in
  match rows, !observed with
  | [ row ], Some (tool_call_id, turn, planned_index, execution_id) ->
    check string "callback provider id" "call-1" tool_call_id;
    check int "callback turn" 1 turn;
    check int "callback planned index" 0 planned_index;
    check (option string) "callback id equals committed log id"
      (Some execution_id)
      (Safe_ops.json_string_opt "execution_id" row)
  | rows, _ ->
    failf
      "expected one committed validation row and one callback, got rows=%d"
      (List.length rows)
;;

let test_codex_cancelled_hooks_only_report_committed_rows () =
  with_temp_base_path @@ fun base_path ->
  let module Log = Masc.Keeper_tool_call_log in
  let module Receipts = Masc.Keeper_official_client_tool_receipts in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Log.reset_for_testing ())
    (fun () ->
      Eio_main.run @@ fun _env ->
      Log.init ~base_path ();
      List.iter (fun validation ->
        List.iter (fun commit ->
          let received = ref [] in
          let receipts = Receipts.create
              ~notify:(on_tool_result (fun ~block_index:_ ~tool_call_id:_ ~execution_id ->
                Eio.Fiber.check ();
                received := execution_id :: !received)) in
          let original = Masc.Keeper_hooks_agent_core.make_hooks
              ~config:(Masc.Workspace.default_config base_path)
              ~meta_ref:(ref (make_meta "cancelled-receipt"))
              ~turn_ctx_cell:(Log.create_turn_ctx_cell ())
              ~trace_id:"cancelled-receipt-trace" ~keeper_turn_id:1 () in
          let invocation = Agent_core.Tool_contract.Invocation.create
              ~tool_use_id:"cancelled-call" ~turn:1
              ~completion:Agent_core.Tool_contract.Continue_after_success
              ~schedule:{planned_index=0; batch_index=0; batch_size=1;
                         execution_mode=Agent_core.Tool_contract.Serial} in
          Receipts.start receipts ~call_id:"cancelled-call" ~block_index:0;
          Eio.Cancel.sub (fun cancellation ->
            let interrupt hook event =
              if commit then Option.iter (fun callback -> ignore (callback event)) hook;
              Eio.Cancel.cancel cancellation (Failure "interrupt post hook");
              Eio.Fiber.check ();
              Agent_core.Hooks.Continue in
            let hooks = Receipts.hooks receipts { original with
              pre_tool_use=None;
              post_tool_use=Some (interrupt original.post_tool_use);
              post_tool_use_failure=Some (interrupt original.post_tool_use_failure) } in
            let invoke hook event = match hook with
              | Some callback -> ignore (callback event)
              | None -> fail "Codex hook missing" in
            invoke hooks.pre_tool_use (Agent_core.Hooks.PreToolUse {
              invocation; tool_name="Read"; input=`Assoc []; usage=None });
            (match (if validation then
               invoke hooks.post_tool_use_failure (Agent_core.Hooks.PostToolUseFailure {
                 invocation; tool_name="Read"; input=`Assoc [];
                 stage=Agent_core.Hooks.Validation_before_execution;
                 duration_ms=1.; error="invalid arguments" })
             else
               invoke hooks.post_tool_use (Agent_core.Hooks.PostToolUse {
                 invocation; tool_name="Read"; input=`Assoc [];
                 output=Error Agent_core.Types.{ message = "read refused";
                                              recoverable = false; error_class = None };
                 result_bytes=12; duration_ms=1. })) with
             | () -> fail "post hook swallowed cancellation"
             | exception Eio.Cancel.Cancelled _ -> ());
            check int "only committed interrupted hooks emit a receipt"
              (if commit then 1 else 0) (List.length !received);
            check bool "receipt check leaves the committed join for the event bus"
              commit (Option.is_some (Masc.Keeper_execution_join.take ~invocation)))
        ) [false; true]
      ) [false; true])
;;

let test_production_post_tool_hook_cancellation_releases_next_completion () =
  with_temp_base_path @@ fun base_path ->
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_execution_join.For_testing.clear ();
      Masc.Keeper_tool_call_log.reset_for_testing ())
    (fun () ->
       Eio_main.run @@ fun env ->
       Masc.Keeper_tool_call_log.init ~base_path ();
       let config = Masc.Workspace.default_config base_path in
       let meta_ref = ref (make_meta "cancelled-observer") in
       let turn_ctx_cell = Masc.Keeper_tool_call_log.create_turn_ctx_cell () in
       let serialize =
         Masc.Keeper_run_tools_hooks.create_tool_observer_serialization ()
       in
       let first_entered, resolve_first_entered = Eio.Promise.create () in
       let release_first, resolve_release_first = Eio.Promise.create () in
       let first_body_completed = ref false in
       let second_observed = ref false in
       let observation_count = ref 0 in
       let hooks =
         Masc.Keeper_hooks_agent_core.make_hooks
           ~config
           ~meta_ref
           ~turn_ctx_cell
           ~trace_id:"cancelled-observer-trace"
           ~keeper_turn_id:1
           ~on_tool_executed:
             (fun
               ~tool_name:_ ~input:_ ~output_text:_ ~progress_io_fingerprints:_ ~execution_evidence:_ ~observation:_ ~disposition:_
               ~duration_ms:_ ~provider:_ ~typed_outcome:_ ->
               serialize (fun () ->
                 incr observation_count;
                 if !observation_count = 1
                 then begin
                   Eio.Promise.resolve resolve_first_entered ();
                   Eio.Promise.await release_first;
                   first_body_completed := true
                 end
                 else
                   second_observed := true))
           ()
       in
       let received = ref [] in
       let receipts = Masc.Keeper_official_client_tool_receipts.create
           ~notify:(on_tool_result (fun ~block_index:_ ~tool_call_id:_ ~execution_id ->
             (* Delivery must survive an already-cancelled hook context. *)
             Eio.Fiber.check ();
             received := execution_id :: !received)) in
       let hooks = Masc.Keeper_official_client_tool_receipts.hooks receipts
           { hooks with pre_tool_use = None } in
       let post_tool_use =
         match hooks.Agent_core.Hooks.post_tool_use with
         | Some hook -> hook
         | None -> fail "production Keeper hooks omitted post_tool_use"
       in
       let event planned_index =
         let invocation =
           Agent_core.Tool_contract.Invocation.create
             ~tool_use_id:("cancel-observer-" ^ string_of_int planned_index)
             ~turn:1
             ~completion:Agent_core.Tool_contract.Continue_after_success
             ~schedule:
               { planned_index
               ; batch_index = 0
               ; batch_size = 1
               ; execution_mode = Agent_core.Tool_contract.Serial
               }
         in
         Masc.Keeper_official_client_tool_receipts.start receipts
           ~call_id:(Agent_core.Tool_contract.Invocation.tool_use_id invocation)
           ~block_index:planned_index;
         (match hooks.pre_tool_use with
          | Some hook -> ignore (hook (Agent_core.Hooks.PreToolUse {
              invocation; tool_name="keeper_lane_status"; input=`Assoc [];
              usage=None }))
          | None -> fail "Codex pre-hook missing");
         Agent_core.Hooks.PostToolUse
           { invocation
           ; tool_name = "keeper_lane_status"
           ; input = `Assoc []
           ; output = Ok { Agent_core.Types.content = "ok"; content_blocks = None; _meta = None }
           ; result_bytes = 2
           ; duration_ms = 1.0
           }
       in
       let worker_done, resolve_worker_done = Eio.Promise.create () in
       let cancellation_ready, resolve_cancellation_ready = Eio.Promise.create () in
       Eio.Switch.run @@ fun sw ->
       Eio.Fiber.fork ~sw (fun () ->
         Eio.Cancel.sub @@ fun cancellation ->
         Eio.Promise.resolve resolve_cancellation_ready cancellation;
         let outcome =
           match post_tool_use (event 0) with
           | _ -> `Returned
           | exception Eio.Cancel.Cancelled _ -> `Cancelled
         in
         Eio.Promise.resolve resolve_worker_done outcome);
       let cancellation = Eio.Promise.await cancellation_ready in
       Eio.Promise.await first_entered;
       Eio.Cancel.cancel cancellation (Failure "cancel production observer");
       (* Give the cancelled worker a scheduling turn before releasing the
          synthetic blocker. A cancellation-masked observer reaches the line
          after [await]; a cancellable observer unwinds through the mutex
          finalizer without completing the body. *)
       Eio.Time.sleep (Eio.Stdenv.clock env) 0.05;
       Eio.Promise.resolve resolve_release_first ();
       (match Eio.Promise.await worker_done with
        | `Cancelled -> ()
        | `Returned -> fail "production post-tool hook swallowed cancellation");
       check bool
         "cancellation preempts the observation body"
         false
         !first_body_completed;
       check int "cancelled committed hook delivers exactly one receipt" 1
         (List.length !received);
       let rows = match Masc.Keeper_tool_call_log.read_recent
           ~keeper_name:"cancelled-observer" () with
         | Ok rows -> rows
         | Error (Masc.Keeper_tool_call_log.Index_unavailable detail) -> fail detail in
       check (list string) "receipt identifies the durably committed row"
         (List.map Ids.Execution_id.to_string !received)
         (List.map (fun row -> Yojson.Safe.Util.(row |> member "execution_id" |> to_string)) rows);
       Masc.Keeper_official_client_tool_receipts.finish receipts ~call_id:"cancel-observer-0";
       (match post_tool_use (event 1) with
        | Agent_core.Hooks.Continue -> ()
        | _ -> fail "later production post-tool hook did not continue");
       check bool
         "cancelled observer releases the mutex for the next production hook"
         true
         !second_observed;
       check int "following committed hook delivers one more receipt" 2
         (List.length !received))
;;

(* The post-tool-round predicate is the position of the last message, not
   containment over history: an old Tool message earlier in the conversation
   must not read as "this round follows tool execution" — that misread
   suppressed the world state on the first round of ordinary turns
   (one keeper's turn 15, 2026-08-24). *)
let test_canonical_fact_precedes_stalled_observer () =
  with_temp_base_path (fun base_path ->
    Fun.protect
      ~finally:(fun () ->
        Masc.Keeper_execution_join.For_testing.clear ();
        Masc.Keeper_tool_call_log.reset_for_testing ())
      (fun () ->
        Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
          Masc.Keeper_tool_call_log.init ~base_path ();
          let config = Masc.Workspace.default_config base_path in
          let address = Agent_observation.Code_address.v
              ~codebase:"github.com_original_repo" ~path:"lib/saved.ml"
            |> Result.get_ok in
          let captured = Agent_observation.File (Addressed { address; checkout = None }) in
          let current_attribution = ref captured in
          let attributions = ref 0 in
          let entered, entered_resolver = Eio.Promise.create () in
          let release, release_resolver = Eio.Promise.create () in
          let finished, finished_resolver = Eio.Promise.create () in
          let hooks ~keeper_name ~stall =
            Masc.Keeper_hooks_agent_core.make_hooks ~config
              ~meta_ref:(ref (make_meta keeper_name))
              ~turn_ctx_cell:(Masc.Keeper_tool_call_log.create_turn_ctx_cell ())
              ~trace_id:(keeper_name ^ "-trace") ~keeper_turn_id:19
              ~attribute_tool_input:(fun ~tool_name:_ _ -> incr attributions; !current_attribution)
              ~on_tool_executed:(fun ~tool_name:_ ~input:_ ~output_text:_ ~progress_io_fingerprints:_
                  ~execution_evidence:_ ~observation ~disposition:_ ~duration_ms:_
                  ~provider:_ ~typed_outcome:_ ->
                check bool "observer receives captured attribution" true
                  (Option.exists (fun (value : Tool_observation.t) -> value.attribution = captured) observation);
                if stall then (
                  (* Mutable state changes after capture must never redirect
                     the already committed work fact on a later read. *)
                  current_attribution := Agent_observation.Pathless;
                  Eio.Promise.resolve entered_resolver ();
                  Eio.Promise.await release)) ()
          in
          let first = hooks ~keeper_name:"stalled-observer" ~stall:true in
          let second = hooks ~keeper_name:"unrelated-producer" ~stall:false in
          let event id =
            let invocation = Agent_core.Tool_contract.Invocation.create
                ~tool_use_id:id ~turn:1
                ~completion:Agent_core.Tool_contract.Continue_after_success
                ~schedule:{planned_index=0;batch_index=0;batch_size=1;
                  execution_mode=Agent_core.Tool_contract.Serial} in
            Agent_core.Hooks.PostToolUse
              { invocation; tool_name="Edit"; input=`Assoc ["path",`String "lib/saved.ml"];
                output=Ok Agent_core.Types.{content="saved";content_blocks=None;_meta=None};
                result_bytes=5;duration_ms=1. }
          in
          let post hooks event = match hooks.Agent_core.Hooks.post_tool_use with
            | Some post -> ignore (post event)
            | None -> fail "actual production post-tool owner absent" in
          Eio.Fiber.fork ~sw (fun () -> post first (event "first"); Eio.Promise.resolve finished_resolver ());
          Eio.Promise.await entered;
          current_attribution := captured;
          post second (event "second");
          check int "one attribution per physical execution" 2 !attributions;
          let rows = Masc.Keeper_tool_call_log.read_addressed ~base_path ~codebase:"github.com_original_repo"
              ~keeper_names:[ "stalled-observer"; "unrelated-producer" ]
              ~limit:10 ~offset:0 |> Result.get_ok in
          check int "both facts readable while first observer remains suspended" 2 (List.length rows);
          check int "each fact has its own actual canonical execution" 2
            (List.map (fun row -> Yojson.Safe.Util.(row |> member "execution_id" |> to_string)) rows
             |> List.sort_uniq String.compare |> List.length);
          Eio.Promise.resolve release_resolver ();
          Eio.Promise.await finished))))
;;

let message role content : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content = [ Agent_core.Types.Text content ]; name = None
  ; tool_call_id = None; metadata = []
  }

let test_ends_with_tool_results_is_positional () =
  let user = message Agent_core.Types.User "ask" in
  let assistant = message Agent_core.Types.Assistant "plan" in
  let tool = message Agent_core.Types.Tool "result" in
  check bool "empty history is not post-tool" false
    (Masc.Keeper_run_prompt.ends_with_tool_results []);
  check bool "a turn's first round ends with the user" false
    (Masc.Keeper_run_prompt.ends_with_tool_results [ user ]);
  check bool "a round after tool execution ends with the tool" true
    (Masc.Keeper_run_prompt.ends_with_tool_results [ user; assistant; tool ]);
  check bool "an old tool message before a new user turn does not count" false
    (Masc.Keeper_run_prompt.ends_with_tool_results [ user; assistant; tool; user ])

(* The filter that drops the world state on later rounds must not fire on a
   turn that has injected nothing yet. A keeper whose previous turn ended on a
   tool result replays that shape into its next turn's first round, which is
   what silenced 39 of 108 turns on 2026-08-25. *)
let test_first_round_survives_a_replayed_tool_tail () =
  let user = message Agent_core.Types.User "ask" in
  let assistant = message Agent_core.Types.Assistant "plan" in
  let tool = message Agent_core.Types.Tool "result" in
  let replayed = [ user; assistant; tool ] in
  let module Round = Masc.Keeper_run_tools_hooks.Request_round in
  List.iter (fun response ->
    let position = Round.start () in
    for _attempt = 1 to 3 do
      check bool "preparing again after refusal keeps the world" false
        (Round.post_tool position replayed)
    done;
    response position;
    check bool "a fresh user message keeps the world" false
      (Round.post_tool position [user]);
    check bool "a response followed by tool results suppresses repeats" true
      (Round.post_tool position replayed);
    check bool "retrying a follow-up stays a follow-up" true
      (Round.post_tool position replayed))
    [Round.received; Round.restored];
  check
    bool
    "a first round is not a later round, whatever the history ends with"
    false
    (Masc.Keeper_run_prompt.is_later_round_of_this_turn
       ~injected_this_turn:false
       replayed);
  check
    bool
    "a round after this turn injected is a later round"
    true
    (Masc.Keeper_run_prompt.is_later_round_of_this_turn
       ~injected_this_turn:true
       replayed);
  check
    bool
    "a history that does not end on a tool is never a later round"
    false
    (Masc.Keeper_run_prompt.is_later_round_of_this_turn
       ~injected_this_turn:true
       [ user ])



(* ── adopt_projection_meta: projection adoption keeps the TOML profile ──

   #31178 drift, observer site. The registry projection is durable keeper
   JSON: it cannot carry the TOML-owned fields, so its decoder fills
   [sandbox_profile] with a placeholder (docker as of #32078). Adopting the
   projection whole is what dispatched a microvm keeper's Execute to the
   host docker daemon (lane-smith, 2026-09-01). The post-tool observer
   re-applies the TOML the turn was admitted with. Docker below stands in
   for whatever the decoder placeholder is: the assertion is about which
   side wins, not about the placeholder's value. *)

(* RFC-0405: a microvm profile is only effective once the TOML names the
   runtime that supplies the guest, and where it does not the host is asked.
   macOS answers and Linux does not, so a fixture that leaves it out reads as
   two different keepers depending on where the suite runs. This one declares
   a backend, the way a keeper TOML naming microvm has to. *)
let drift_defaults sandbox =
  { Masc.Keeper_types_profile.empty_keeper_profile_defaults with
    manifest_path = Some "keepers/drift.toml"
  ; sandbox_profile = sandbox
  ; sandbox_image = Some "base"
  ; microvm_backend =
      (match sandbox with
       | Some Keeper_types_profile_sandbox.Micro_vm ->
         Some Masc.Keeper_microvm_backend.Microsandbox
       | Some (Keeper_types_profile_sandbox.Docker
              | Keeper_types_profile_sandbox.Remote_ssh)
       | None -> None)
  }
;;

let profile_label =
  Keeper_types_profile_sandbox.sandbox_profile_to_string
;;

let test_projection_adoption_keeps_admitted_toml_profile () =
  let admitted =
    make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Micro_vm "drift"
  in
  let projection =
    make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Docker "drift"
  in
  let adopted =
    Masc.Keeper_run_tools_hooks.adopt_projection_meta
      ~profile_defaults:
        (drift_defaults (Some Keeper_types_profile_sandbox.Micro_vm))
      ~admitted ~projection
  in
  check string "adopted keeps the TOML microvm profile"
    (profile_label Keeper_types_profile_sandbox.Micro_vm)
    (profile_label adopted.sandbox_profile)
;;

let test_projection_adoption_without_a_toml_profile_keeps_admitted () =
  let admitted =
    make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Micro_vm "drift"
  in
  let projection =
    make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Docker "drift"
  in
  let adopted =
    Masc.Keeper_run_tools_hooks.adopt_projection_meta
      ~profile_defaults:(drift_defaults None)
      ~admitted ~projection
  in
  check string "keeps the admitted profile when the TOML declares none"
    (profile_label Keeper_types_profile_sandbox.Micro_vm)
    (profile_label adopted.sandbox_profile)
;;

let test_projection_adoption_follows_the_toml_when_it_declares_docker () =
  let admitted =
    make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Micro_vm "drift"
  in
  let projection =
    make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Docker "drift"
  in
  let adopted =
    Masc.Keeper_run_tools_hooks.adopt_projection_meta
      ~profile_defaults:(drift_defaults (Some Keeper_types_profile_sandbox.Docker))
      ~admitted ~projection
  in
  check string "follows the TOML profile when it declares docker"
    (profile_label Keeper_types_profile_sandbox.Docker)
    (profile_label adopted.sandbox_profile)
;;

let test_projection_adoption_preserves_durable_projection_fields () =
  let admitted =
    make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Micro_vm "drift"
  in
  (* paused and the usage counters are durable projection fields: the
     overlay must carry them through. Without this pin, "re-apply the TOML"
     could silently widen into "always keep the admitted meta" and every
     case above would still pass while the observer stopped reflecting
     the projection at all. *)
  let projection =
    let base =
      make_meta ~sandbox_profile:Keeper_types_profile_sandbox.Docker "drift"
    in
    { base with
      Masc.Keeper_meta_contract.paused = true
    ; Masc.Keeper_meta_contract.runtime =
        { base.runtime with
          usage =
            { base.runtime.usage with last_total_tokens = 12345 }
        }
    }
  in
  let adopted =
    Masc.Keeper_run_tools_hooks.adopt_projection_meta
      ~profile_defaults:
        (drift_defaults (Some Keeper_types_profile_sandbox.Micro_vm))
      ~admitted ~projection
  in
  check bool "adopted keeps the projection's paused flag" true
    adopted.paused;
  check int "adopted keeps the projection's usage counters" 12345
    adopted.runtime.usage.last_total_tokens
;;


let () =
  run
    "keeper_run_tools_hooks"
    [ ( "post_tool_round"
      , [ test_case
            "prompt metrics measure offered-tool projection at request assembly"
            `Quick
            test_prompt_metrics_follow_request_tool_projection
        ; test_case "actual partition and stale proof" `Quick
            test_actual_projection_partition_and_stale_proof
        ; test_case "request projection distinguishes deferred and suppressed memory readers" `Quick
            test_request_projection_distinguishes_loadable_and_suppressed_reader
        ; test_case
            "the predicate is positional, not containment"
            `Quick
            test_ends_with_tool_results_is_positional
        ; test_case
            "a first round survives a replayed tool tail"
            `Quick
            test_first_round_survives_a_replayed_tool_tail
        ] )
    ; ( "observation_file_path"
      , [ test_case "cwd scopes a relative path" `Quick
            test_observation_cwd_scopes_relative_path
        ; test_case "a repos path joins the cwd like the tool" `Quick
            test_observation_repos_path_joins_cwd_like_the_tool
        ; test_case "a .masc path joins the cwd like the tool" `Quick
            test_observation_masc_path_joins_cwd_like_the_tool
        ; test_case "a bare relative path sits at the Keeper root" `Quick
            test_observation_bare_relative_path_at_keeper_root
        ; test_case "an absolute path keeps its identity" `Quick
            test_observation_absolute_path_keeps_identity
        ; test_case "an absolute cwd scopes a relative path" `Quick
            test_observation_absolute_cwd_scopes_relative_path
        ; test_case "a Docker container cwd maps to the mount" `Quick
            test_observation_docker_container_cwd_maps_to_the_mount
        ; test_case "a Docker container file maps to the mount" `Quick
            test_observation_docker_container_file_maps_to_the_mount
        ; test_case "blank path falls back to file_path" `Quick
            test_blank_path_falls_back_to_file_path
        ; test_case "path priority matches IDE helper" `Quick
            test_path_priority_matches_ide_helper
        ; test_case "nested arguments path is observed" `Quick
            test_nested_arguments_path_is_observed
        ; test_case "nested arguments relative path uses cwd" `Quick
            test_nested_arguments_relative_path_uses_cwd
        ; test_case "paths list uses first string path" `Quick
            test_paths_list_uses_first_string_path
        ; test_case "files list uses first object file_path" `Quick
            test_files_list_uses_first_object_file_path
        ; test_case "an input without a path is pathless" `Quick
            test_input_without_a_path_is_pathless
        ] )
    ; ( "gate_history_slice"
      , [ test_case "captures only request-local causal fields" `Quick
            test_gate_causal_initial_is_request_local
        ; test_case "keeps the newest messages within the budget" `Quick
            test_gate_history_keeps_newest_within_budget
        ; test_case "short history is passed through whole" `Quick
            test_gate_history_short_history_is_whole
        ; test_case "says who sent a message" `Quick
            test_gate_history_says_who_sent_a_message
        ; test_case "the opening message says who sent it" `Quick
            test_the_opening_message_says_who_sent_it_as_the_history_does
        ; test_case "counts the messages before a tail" `Quick
            test_gate_history_counts_the_messages_before_a_tail
        ; test_case "encodes only the window and its boundary" `Quick
            test_gate_history_encodes_only_the_window
        ; test_case "drops a tool result whose call fell outside" `Quick
            test_gate_history_drops_orphan_tool_result
        ] )
    ; ( "completed_tool_calls_evidence"
      , [ test_case "a long result pushes no call out" `Quick
            test_a_long_result_pushes_no_call_out
        ; test_case "a text given up early changes no question" `Quick
            test_a_text_given_up_early_changes_no_question
        ; test_case "a short result is whole" `Quick test_a_short_result_is_whole
        ; test_case "a secret is masked before a result is cut" `Quick
            test_a_secret_is_masked_before_a_result_is_cut
        ; test_case "a cut leaves whole characters" `Quick
            test_a_cut_leaves_whole_characters
        ; test_case "a call takes the calls that ended before it" `Quick
            test_a_call_takes_the_calls_that_ended_before_it
        ; test_case "disposition survives for every call" `Quick
            test_disposition_survives_for_every_call
        ; test_case "both evidence axes share one budget" `Quick
            test_completed_calls_share_the_history_budget
        ; test_case "the budget still bounds a large input" `Quick
            test_budget_still_bounds_a_large_input
        ; test_case "a later snapshot does not write the calls again" `Quick
            test_a_later_snapshot_does_not_write_the_calls_again
        ] )
    ; ( "observation_partition"
      , [ test_case
            "pathless call names no document"
            `Quick
            test_partition_resolution_leaves_pathless_calls_without_a_document
        ; test_case "a call on a named endpoint names no workspace document" `Quick
            test_a_call_on_a_named_endpoint_names_no_workspace_document
        ; test_case
            "uses project root when config base is .masc"
            `Quick
            test_partition_resolution_uses_project_root_for_masc_base_path
        ; test_case
            "unregistered checkout origin stays unaddressed"
            `Quick
            test_partition_unregistered_playground_origin_stays_unaddressed
        ; test_case
            "an endpoint Keeper's file is not attributed from the host copy"
            `Quick
            test_an_endpoint_keepers_file_is_not_attributed_from_the_host_copy
        ; test_case
            "Docker visible absolute path maps to playground repo"
            `Quick
            test_partition_docker_visible_path_maps_to_playground_repo
        ; test_case
            "bare relative outside checkout stays unaddressed"
            `Quick
            test_partition_bare_relative_outside_checkout_stays_unaddressed
        ] )
    ; ( "concurrent_tool_observer"
      , [ test_case
            "commits receipt and activity as one transaction"
            `Quick
            test_concurrent_tool_observers_commit_as_transactions
        ; test_case
            "releases the next completion after a reported failure"
            `Quick
            test_failed_tool_observer_releases_next_completion
        ; test_case
            "production hook cancellation releases the next completion"
            `Quick
            test_production_post_tool_hook_cancellation_releases_next_completion
        ; test_case "canonical fact precedes a stalled observer" `Quick
            test_canonical_fact_precedes_stalled_observer
        ] )
    ; ( "retained browser observation"
      , [ test_case "production hook retains roots until durable commit" `Quick
            test_retained_observation_commits_through_production_hook ] )
    ; ( "turn observation"
      , [ test_case "before_turn shows the provider wait" `Quick
            test_before_turn_shows_the_provider_wait
        ; test_case "the turn observation names its keeper turn" `Quick
            test_the_turn_observation_names_its_keeper_turn
        ; test_case "after turn uses only measured usage details" `Quick
            test_after_turn_uses_only_observed_details
        ; test_case "a restored turn seals a fresh collector" `Quick
            test_a_restored_turn_seals_a_fresh_collector
        ; test_case "the completion hook rows by attempt" `Quick
            test_the_completion_hook_rows_by_attempt
        ; test_case "an AGENT_CORE reading keeps an unreported cache write unreported" `Quick
            test_an_agent_core_reading_keeps_an_unreported_cache_write_unreported
        ; test_case "a rejected cache partition stays out of live and recovered spend" `Quick
            test_rejected_cache_partition_stays_out_of_spend
        ; test_case "a client report row records the report" `Quick
            test_a_client_report_row_records_the_report
        ; test_case "a client report row keeps an unreported cache write unreported" `Quick
            test_a_client_report_row_keeps_an_unreported_cache_write_unreported ] )
    ; ( "rejected_tool_calls"
      , [ test_case "autonomous plain success commits before completion" `Quick
            (test_plain_tool_commits_before_hook_returns ~success:true)
        ; test_case "autonomous rejected call commits before completion" `Quick
            (test_plain_tool_commits_before_hook_returns ~success:false)
        ; test_case
            "projection failure keeps execution and wire outcomes separate"
            `Quick
            test_projection_failure_keeps_execution_and_wire_outcomes_separate
        ; test_case "command facts survive error replies without metadata" `Quick
            test_lost_command_replies_retain_their_observations
        ; test_case
            "a call refused before execution leaves a row"
            `Quick
            test_a_rejected_call_leaves_a_row
        ; test_case "validation has one failure in every read" `Quick test_validation_refusal_accounting
        ; test_case
            "a call refused before execution reaches the dispatch observers once"
            `Quick
            test_a_refused_call_reaches_the_dispatch_observers_once
        ; test_case
            "a refused call with no descriptor keeps its name"
            `Quick
            test_an_unknown_tool_name_reaches_the_observers_unchanged
        ; test_case
            "only a refusal before execution reaches the observers"
            `Quick
            test_only_a_refusal_before_execution_reaches_the_observers
        ; test_case
            "an executed failure is not written twice"
            `Quick
            test_an_executed_failure_is_not_written_twice
        ; test_case
            "a cancelled call leaves an unsettled row"
            `Quick
            test_a_cancelled_call_leaves_an_unsettled_row
        ; test_case
            "validation callback follows exact log commit"
            `Quick
            test_validation_rejection_notifies_after_exact_log_commit
        ; test_case
            "an unreadable read index is an error, not an empty read (F397)"
            `Quick
            test_an_unreadable_index_is_an_error_not_an_empty_read
        ] )
    ; ( "Skill delivery observation"
      , [] )
    ; ( "projection adoption"
      , [ test_case
            "keeps the admitted TOML profile over the decoder placeholder"
            `Quick
            test_projection_adoption_keeps_admitted_toml_profile
        ; test_case
            "keeps the admitted profile when the TOML declares none"
            `Quick
            test_projection_adoption_without_a_toml_profile_keeps_admitted
        ; test_case
            "follows the TOML profile when it declares docker"
            `Quick
            test_projection_adoption_follows_the_toml_when_it_declares_docker
        ; test_case
            "keeps the projection's durable fields while re-applying the TOML"
            `Quick
            test_projection_adoption_preserves_durable_projection_fields
        ] )
    ; ( "skill delivery receipts"
      , [] )
    ; ( "Codex result delivery"
      , [ test_case "committed tools reach live and cancelled history" `Quick
            test_codex_receipts_reach_live_and_cancelled_history
        ; test_case "official receipts key by call id" `Quick
            test_official_receipts_key_by_call_id
        ; test_case "records of a call mask the secrets of its command" `Quick
            test_records_of_a_call_mask_the_secrets_of_its_command
        ; test_case "interrupted hooks report only committed rows" `Quick
            test_codex_cancelled_hooks_only_report_committed_rows ] )
    ; ( "Skills block"
      , [] )
    ]
;;
