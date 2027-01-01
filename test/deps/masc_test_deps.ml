(* Shared dependency re-export for MASC test suite.
   Also hosts tiny test helpers that need a single SSOT across files. *)

(** Attention admission reads the authoritative Board parent, even for a
    retained post/vote/reaction candidate. These fixtures write real parents;
    a readable fixture label is never treated as proof of a stored post. *)
module Board_attention_parent_fixture = struct
  type source =
    { config : Masc.Workspace.config
    ; recipient_lookup : Masc.Recipient_lookup.t
    ; parents : (string, string) Hashtbl.t
    ; mutex : Cross_context_mutex.t
    }

  let current : source option ref = ref None

  let reset () =
    Masc.Board_dispatch.reset_for_test ();
    Masc.Board.reset_global_for_test ()

  let install source =
    reset ();
    (* The refusal is spelled out: [Result.get_ok] reported every one of them
       as the same [Invalid_argument], which says nothing about the workspace. *)
    match Masc.Board_dispatch.init_jsonl ~base_path:source.config.base_path
            ~recipient_lookup:source.recipient_lookup () with
    | Ok () -> ()
    | Error (Masc.Board_dispatch.Workspace_mismatch
        { active_workspace_masc_dir; requested_workspace_masc_dir }) ->
      Printf.ksprintf failwith
        "Board_attention_parent_fixture: Board workspace mismatch: active=%s requested=%s"
        active_workspace_masc_dir requested_workspace_masc_dir
    | Error (Masc.Board_dispatch.Workspace_binding_refused rejection) ->
      Printf.ksprintf failwith
        "Board_attention_parent_fixture: Board workspace binding refused for %s: %s"
        source.config.base_path
        (Board_workspace_binding.rejection_to_string rejection)

  let with_source ?(recipient_lookup = Masc.Recipient_lookup.none_declared)
      ~base_path f =
    let run () =
      let source =
        { config = Masc.Workspace.default_config base_path; recipient_lookup
        ; parents = Hashtbl.create 8; mutex = Cross_context_mutex.create () }
      in
      let previous = !current in
      Fun.protect ~finally:(fun () ->
        reset ();
        current := previous;
        Option.iter install previous) (fun () ->
        ignore (Masc.Workspace.init source.config ~agent_name:None : string);
        install source;
        current := Some source;
        f ())
    in
    match Eio_guard.execution_context () with
    | Eio_guard.Eio_fiber -> run ()
    | Eio_guard.Non_eio -> Eio_main.run (fun _env -> run ())

  let post_id label =
    match !current with
    | None -> label (* Pure codec fixtures do not enter Board admission. *)
    | Some source ->
      Cross_context_mutex.with_lock source.mutex (fun () ->
        match Hashtbl.find_opt source.parents label with
        | Some post_id -> post_id
        | None ->
          match Masc.Board_dispatch.create_post ~author:"external-author"
              ~title:"Board update" ~content:"Persisted Board evidence"
              ~hearth:"hearth-1" ~visibility:Masc.Board.Public
              ~post_kind:Masc.Board.Human_post () with
          | Error error -> Alcotest.fail (Masc.Board.Post_publication_failure.to_string error)
          | Ok post ->
            let post_id = Masc.Board.Post_id.to_string post.id in
            Hashtbl.add source.parents label post_id;
            post_id)
end

(* A workspace tool called by an MCP client that holds a person's
   credential: a Goal row the call causes names [ctx.agent_name] as a
   person. *)
let dispatch_workspace_as_person (ctx : Masc.Tool_workspace.context) ~name ~args =
  Masc.Tool_workspace.dispatch_for_credential
    ~caller:(fun () -> Ok (Goal_event_row.Person ctx.agent_name))
    ctx ~name ~args

(** Pure fixture construction; publication and
    restoration use the ordinary complete-snapshot API in each scenario. *)
let admit_catalogs ~models =
  match Llm_provider.Catalog_snapshot.of_model_catalog models with
  | Ok snapshot -> snapshot
  | Error error -> failwith (Llm_provider.Catalog_snapshot.error_to_string error)

(** Synthetic declared accounts for execution-record fixtures, sealed as the
    runtime table holds them. Ordinary admission supplies the allowed base
    environment for mock scripts; these contexts are not vendor-login or
    real-account execution evidence. *)
let official_account ~client ~home =
  match Runtime_official_account.capture ~client ~declaration:(Some home) with
  | Ok selected -> Runtime_account_access.seal selected | Error detail -> failwith detail

let claude_account ?(home="/synthetic/claude-account") () =
  official_account ~client:Claude_code ~home

let codex_account ?(home="/synthetic/codex-account") () =
  official_account ~client:Codex ~home

(** The sealed [account] authorized for an operator call, by the single-user
    access the executable published when it started ([masc_test_host_access]). *)
let authorized_account account =
  match Runtime_account_access.authorize Runtime_account_access.Operator_call account with
  | Ok authorized -> authorized
  | Error refusal -> failwith (Runtime_account_access.refusal_to_string refusal)

(** A start of a host client for an operator call, by the single-user access
    the executable published when it started. *)
let host_account client =
  match Runtime_account_access.authorize_host_for Runtime_account_access.Operator_call client with
  | Ok host -> host
  | Error refusal -> failwith (Runtime_account_access.refusal_to_string refusal)

(** The config of a sealed API provider with the credential its operator
    declared, as a sender takes it ({!Runtime_account_access.authorize_api}),
    by the single-user access the executable published when it started. *)
let api_config sealed =
  match Runtime_account_access.authorize_api sealed with
  | Ok config -> config
  | Error refusal -> failwith (Runtime_account_access.refusal_to_string refusal)

(** Run [f] on a switch and end it by cancellation, as a server ends its own.
    A stream that [f] leaves open then ends with [f], and not when its next
    frame reaches no socket. *)
let with_server_switch f =
  let exception Stopped in
  try
    Eio.Switch.run (fun sw ->
      f sw;
      Eio.Switch.fail sw Stopped)
  with
  | Stopped -> ()
;;

(** Install the Eio clock + optional switch in every registry the lib
    code reads from.

    MASC stores clock state in two places: [Time_compat] (sleep/now) and
    [Eio_context] (lib/ code that needs the raw [float Eio.Time.clock_ty],
    such as the file locks and the provider reads). A harness that sets only
    the first leaves [Eio_context.get_clock_opt] at [None].

    Call this once per harness after [Eio_main.run @@ fun env ->]
    (and [Eio.Switch.run @@ fun sw ->] if the test publishes a switch). *)
let init_eio_clock ?sw env =
  let clock = Eio.Stdenv.clock env in
  Time_compat.set_clock clock;
  Eio_context.set_clock clock;
  Option.iter Eio_context.set_switch sw

(** Run [f] with [sw] installed as the server root switch, then put back the
    Eio context the caller had. A Keeper lane forks only on the server root
    switch ([Keeper_lane.fork_server_owned]); a fixture that starts lanes
    (keeper up, keeper create, supervisor launch) without one has them
    refused. *)
let with_server_root_switch ~sw f =
  let previous = Eio_context.snapshot_state () in
  Eio_context.set_switch sw;
  Fun.protect ~finally:(fun () -> Eio_context.restore_state previous) f

(* An empty value is not an absent one: timeout and config readers distinguish
   a missing variable from [Unix.putenv key ""], which they reject as
   malformed. OCaml 5.5 added [Unix.unsetenv], while the test suite continues
   to bind the shared [masc_test_unsetenv] C stub so existing test binaries and
   [with_process_env] share one variable-removal primitive. *)
external unsetenv : string -> unit = "masc_test_unsetenv"

(* Runs [f] with [key] set to [value] ([None]: absent) in the process
   environment -- the channel a shell declares a setting through. It outranks
   a boot override for a [Toml_and_env] setting and is not read for a
   [Toml_only] one. Puts back what the shell running the suite had exported.
   A case declares its value over an inherited one instead of skipping under
   it. *)
let with_process_env key value f =
  let inherited = Sys.getenv_opt key in
  let install = function
    | Some value -> Unix.putenv key value
    | None -> unsetenv key
  in
  install value;
  Fun.protect ~finally:(fun () -> install inherited) f
;;

(* Runs [f] with [value] ([None]: absent) as transport.http_base_url of the
   runtime file, where the loader puts it, then puts back the value the boot
   store held. A case that has not loaded runtime.toml still reads a variable
   of the slot's name, so the variable is absent while [f] runs. *)
let with_http_base_url value f =
  let name = Env_config_core.http_base_url_name in
  with_process_env name None @@ fun () ->
  let previous = Config_boot_overrides.get_typed_opt name in
  let install = function
    | Some typed -> Config_boot_overrides.set_typed name typed
    | None -> Config_boot_overrides.clear name
  in
  install (Option.map (fun url -> Config_boot_overrides.String url) value);
  Fun.protect ~finally:(fun () -> install previous) f
;;

(* Runs [f] with [root] as the workspace this process has adopted, then puts
   the previous choice back. The config resolver drops its cached answer on
   the way in and on the way out, so [f] and the code after it each read their
   own workspace. *)
let with_workspace root f =
  Adopted_workspace.with_adopted (Some root) (fun () ->
    Config_dir_resolver.reset ();
    Fun.protect ~finally:Config_dir_resolver.reset f)
;;

(* Creates a Task the test needs, and fails the test when it was not stored. *)
let add_task ?contract ?goal_id ?created_by config ~title ~priority ~description =
  match
    Masc.Workspace.add_task_with_result ?contract ?goal_id ?created_by config ~title
      ~priority ~description
  with
  | Ok created -> created
  | Error error ->
    Alcotest.failf "Task %S was not created: %s" title
      (Masc.Workspace.add_task_error_to_string error)
;;

(* The Goal–Task links of a workspace, and a registry to start a test from. *)
let goal_links config =
  match Workspace_goal_index.read_goal_task_links_r config with
  | Ok links -> links
  | Error detail -> Alcotest.failf "Goal links were not read: %s" detail
;;

let write_goal_links config links =
  match Workspace_goal_index.write_goal_task_links_result config links with
  | Ok () -> ()
  | Error detail -> Alcotest.failf "Goal links were not written: %s" detail
;;

let link_task_to_goal config ~goal_id ~task_id =
  let links = goal_links config in
  let task_ids = Option.value (List.assoc_opt goal_id links) ~default:[] in
  write_goal_links config
    ((goal_id, task_ids @ [ task_id ]) :: List.remove_assoc goal_id links)
;;

(* A Task [agent_name] claimed and holds, linked to each of [goal_ids]: what
   makes a Goal's detail this keeper's. Returns the Task's id. *)
let hold_task_for_goals config ~agent_name goal_ids =
  let task_id =
    (add_task config ~title:"linked work" ~priority:2
       ~description:"work the fixture Goals are linked to").task_id
  in
  (match Masc.Workspace.claim_task_r config ~agent_name ~task_id () with
   | Ok _ -> ()
   | Error error ->
     Alcotest.failf "Task %s was not claimed: %s" task_id
       (Masc_domain.masc_error_to_string error));
  List.iter (fun goal_id -> link_task_to_goal config ~goal_id ~task_id) goal_ids;
  task_id
;;

(* Standalone probes can also exercise code that reads the process workspace
   or filesystem. Run one such scope at a time per process. Use
   [Workspace.with_scratch_config] directly for independent parallel work. *)
let with_scratch_workspace ~fs f =
  let restore =
    match Fs_compat.get_fs_opt () with
    | None -> Fs_compat.clear_fs
    | Some previous -> fun () -> Fs_compat.set_fs previous
  in
  Fs_compat.set_fs fs;
  Fun.protect ~finally:restore (fun () ->
    Masc.Workspace.with_scratch_config ~fs (fun config ->
      with_workspace config.base_path (fun () -> f config)))
;;

(* Makes [root] the workspace this process has adopted and keeps it, the way a
   masc command does once at startup. A test executable that works in one
   workspace from start to end says so here; a test that must give the choice
   back afterwards uses [with_workspace]. *)
let adopt_workspace root =
  Adopted_workspace.adopt root;
  Config_dir_resolver.reset ()
;;

(** A serving HTTP/Lane fixture enters the same Eio availability boundary
    as main_eio. Keep the flag scoped: another test may model pre-bootstrap. *)
let with_server_eio_ready f =
  let was_ready = Eio_guard.is_ready () in
  Eio_guard.enable ();
  Fun.protect ~finally:(fun () -> if not was_ready then Eio_guard.disable ()) f

let with_server_state_ready f =
  let previous = Masc.Server_startup_state.snapshot () in
  Fun.protect ~finally:(fun () -> Masc.Server_startup_state.For_testing.restore previous) (fun () ->
    Masc.Server_startup_state.mark_state_ready ();
    f ())

(** All user configuration and cache discovery remains below the isolated
    workspace; child crash fixtures inherit these exact private paths. *)
let with_private_home ~root f =
  let home = Filename.concat root "fixture-home" in
  let paths = ["HOME",home;"XDG_CONFIG_HOME",Filename.concat home "config";
    "XDG_CACHE_HOME",Filename.concat home "cache";"XDG_DATA_HOME",Filename.concat home "data";
    "XDG_STATE_HOME",Filename.concat home "state";"XDG_RUNTIME_DIR",Filename.concat home "runtime"] in
  List.iter (fun (_,path) -> if not (Sys.file_exists path) then Unix.mkdir path 0o700) paths;
  let rec install = function [] -> f () | (key,path)::rest ->
    with_process_env key (Some path) (fun () -> install rest) in
  install paths

(* Runs [f] with the user's MASC config directory in a new temporary folder,
   named by [XDG_CONFIG_HOME], and removes the folder after. [f] receives the
   config directory. A Codex or Claude Code Keeper, and an ACP Keeper at native
   read or full, makes its working folder there ([Keeper_native_cwd.resolve]);
   under the operator's HOME the Fs_compat guard would stop the write. The
   folder lies outside every temporary base path. *)
let with_user_config_dir f =
  let folder = Filename.temp_dir "masc-test-xdg-config-" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree folder)
    (fun () ->
       with_process_env "XDG_CONFIG_HOME" (Some folder) (fun () ->
         match Env_config_core.masc_config_dir_opt () with
         | Some config_dir -> f config_dir
         | None -> failwith "XDG_CONFIG_HOME was set but no user config directory resolved"))
;;

(* Runs [f] with [values] ((name, value) pairs) as the runtime file's values,
   the way the loader leaves them: every file-owned registry name declared and
   the given values in the boot store, so the shell's own values for any of
   those names are not consulted. The store and the declaration are emptied
   before and after. *)
let with_file_owned_values values f =
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.declare_file_owned
    (Keeper_runtime_setting_registry.file_owned_env_names @ List.map fst values);
  List.iter (fun (name, value) -> Config_boot_overrides.set name value) values;
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests f
;;

(* Runs [f] with one more value in the boot store, as a save puts it there, and
   puts back what the store held. *)
let with_saved_value name value f =
  let previous = Config_boot_overrides.get_typed_opt name in
  Config_boot_overrides.set name value;
  Fun.protect f ~finally:(fun () ->
    match previous with
    | Some value -> Config_boot_overrides.set_typed name value
    | None -> Config_boot_overrides.clear name)
;;

(** Count only observations made by this scenario. The clock and the
    configured pacing interval are independent of this counter. *)
let first_text_previews connector =
  let open Masc.Otel_metric_store in
  let name = histogram_count_name metric_connector_first_text_preview in
  let read () = metric_value_or_zero name ~labels:[ "connector", connector ] () in
  let before = read () in
  fun () -> int_of_float (read () -. before)
;;

(** Runs [f] where the operator lets the judges read the Keeper's instructions and what the
    tools gave back. *)
let with_judges_told_more f =
  with_saved_value File_setting.judge_reads_instructions_and_results.store_name "true" f
;;

(* A pending turn shared by the CLI and patch judges. One extra call is too
   large even by itself. It displaces the first ordinary call only for a judge
   allowed to read more. All calls have the same operation name. *)
module Judge_turn = struct
  module Evidence = Masc.Keeper_gate_causal_context

  let initial = `Assoc [ "user_message", `String "tell the others" ]
  let returned = "the page of the day"
  let description = "Starts a show."

  let start () =
    Evidence.create ~turn_id:(Some 3) ~origin:Keeper_approval_origin.unavailable ~initial
  ;;

  (* A call to an attached service, the Skill reader or the tool listing. *)
  let record_additional turn input =
    let answer = Ok { Agent_core.Types.content = returned; content_blocks = None; _meta = None } in
    Evidence.record turn
      (Evidence.answered_call ~operation:"read" ~input:(`String input) answer
         (Tool_result.Completed ()))
  ;;

  (** What a judge is shown of each of the next three. *)
  let without_calls ~omitted =
    `Assoc
      [ "initial", initial
      ; "completed_tool_calls", `List []
      ; "completed_tool_calls_omitted", `Int omitted
      ]
  ;;

  (** The first call of a turn, saved while the judges may read results. *)
  let first_call ~base_path ~keeper_name = Evidence.for_judge ~base_path ~keeper_name (start ())

  (** A call that waits since before they might, behind one to an attached service. *)
  let saved_before () =
    let turn = start () in
    record_additional turn "a page";
    Evidence.snapshot turn
  ;;

  (** A call behind one that is too long to be listed. *)
  let behind_a_long_call ~base_path ~keeper_name =
    let turn = start () in
    record_additional turn (String.make Evidence.evidence_budget_bytes 'x');
    Evidence.for_judge ~base_path ~keeper_name turn
  ;;

  let media () =
    let turn = start () in
    let record input =
      Evidence.record turn
        (Evidence.completed_call ~operation:"read" ~input:(`String input) ~returned
           (Tool_result.Completed ()))
    in
    record "before setup";
    let capture_at_read = Evidence.for_media turn in
    record "before reading";
    capture_at_read (), (Evidence.snapshot turn).snapshot ()
  ;;

  let expected ~reads_results =
    let call input =
      `Assoc
        ([ "operation", `String "read"; "input", `String input; "disposition", `String "completed" ]
         @ if reads_results then [ "returned", `String returned ] else [])
    in
    let first = if reads_results then "additional page" else "original page" in
    `Assoc
      ([ "initial", initial
       ; "completed_tool_calls", `List [ call first; call "recent page" ]
       ; "completed_tool_calls_omitted", `Int (if reads_results then 2 else 0)
       ]
       @ if reads_results then [ "tool_description", `String description ] else [])
  ;;

  let capture ~base_path ~keeper_name =
    with_judges_told_more @@ fun () ->
    let turn = start () in
    let ordinary input =
      Evidence.record turn
        (Evidence.completed_call ~operation:"read" ~input:(`String input) ~returned
           (Tool_result.Completed ()))
    in
    ordinary "original page";
    record_additional turn (String.make Evidence.evidence_budget_bytes 'x');
    record_additional turn "additional page";
    ordinary "recent page";
    Alcotest.check (Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal)
      "the default budget only counts ordinary calls" (expected ~reads_results:false)
      ((Evidence.snapshot turn).snapshot ());
    let context = Evidence.for_judge ~base_path ~keeper_name ~tool_description:description turn in
    let saved = context.snapshot () in
    let open Yojson.Safe.Util in
    Alcotest.check Alcotest.(list string) "one copy of each retained input"
      [ "original page"; "additional page"; "recent page" ]
      (saved |> member "completed_tool_calls" |> to_list
       |> List.map (fun call -> call |> member "input" |> to_string));
    { context with snapshot = (fun () -> saved) }
  ;;
end

(** The setting [full_key] as the settings page reads it, from a new workspace
    whose runtime.toml is [runtime_toml]. *)
let settings_field ~runtime_toml full_key : Masc.Config_schema_projection.field_spec =
  let base_path = Filename.temp_dir "masc-test-settings-" "" in
  let path = Filename.concat base_path ".masc/config/runtime.toml" in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_text path (fun file -> Out_channel.output_string file runtime_toml);
  match Masc.Config_schema_projection.(read ~base_path ~target:Target_runtime ()) with
  | Error _ -> Alcotest.failf "the settings of a workspace were not read for %s" full_key
  | Ok schema ->
    (match
       List.concat_map
         (fun (category : Masc.Config_schema_projection.category_spec) -> category.fields)
         schema.categories
       |> List.find_opt (fun (field : Masc.Config_schema_projection.field_spec) ->
         String.equal field.full_key full_key)
     with
     | Some field -> field
     | None -> Alcotest.failf "the settings do not list %s" full_key)
;;

(** The [system_one] table of the runtime.toml this build carries, which a
    runtime.toml without the table reads. A test that needs a whole policy
    starts from it and changes what it is about. *)
let shipped_system_one () =
  match Runtime_toml.shipped_system_one () with
  | Ok policy -> policy
  | Error errors ->
    Alcotest.failf
      "this build's runtime.toml cannot supply [system_one]: %s"
      (String.concat
         "; "
         (List.map
            (fun (refusal : Runtime_toml.parse_error) -> refusal.path ^ ": " ^ refusal.message)
            errors))
;;

let direct_decision_servers servers : Masc.System_one_client.destinations =
  { route = Servers servers; is_current = (fun () -> true) }
;;

let decision_servers (policy : Runtime_schema.system_one) =
  match policy.default_route with
  | Some (Decision_servers servers) -> servers
  | None | Some (Model_order _) -> Alcotest.fail "expected a decision server fixture"
;;

(* Isolated tests can supply a policy without a model catalog. Only the
   source projection is changed, and the fixture restores it afterwards. *)
let publish_system_one_policy system_one =
  let state = Runtime.runtime_state () in
  let revision, source =
    match state.source with
    | Some source -> source
    | None ->
      let text = {|[providers.fixture]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
|} in
      let source = match Runtime_toml.parse_string text with
        | Ok source -> source
        | Error _ -> Alcotest.fail "the decision policy fixture did not parse"
      in
      Runtime_config_projection.config_source_revision_of_text text, source
  in
  Runtime.publish_loaded_state { state with source = Some (revision, { source with system_one }) }
;;

let with_system_one_policy (policy : Runtime_schema.system_one) f =
  let source = (Runtime.runtime_state ()).source in
  publish_system_one_policy policy;
  Fun.protect
    ~finally:(fun () -> Runtime.publish_loaded_state { (Runtime.runtime_state ()) with source })
    f
;;

let init_unified_tool_registry () =
  if not Tool_dispatch.Snapshot.(initialized (current ())) then
    (Masc.Unified_tool_registry.register_all ();
     Masc.Unified_tool_registry.enforce_visible_tag_coverage ())

(** The frozen Tool authority a Keeper turn hands dispatch, built for a test.
    With no [tool_deny] it holds every model-visible descriptor. It has no
    Skill sources. Built per call, so it reads the descriptors registered by
    then. *)
let keeper_capability_surface
      ?(tool_deny = [])
      ()
  =
  let snapshot =
    Skill_catalog_snapshot.config_unreadable
      ~detail:"test capability surface has no Skill sources"
  in
  Masc.Keeper_capability_surface.create
    ~tool_deny
    ~skill_names:None
    ~global_skill_catalog:Masc.Keeper_skill_catalog.empty
    ~skill_inventory:(Masc.Keeper_skill_inventory.of_snapshot snapshot)
;;

(** The file that the backend first writes a new version of [path] into. A
    directory of that name makes every write of [path] fail. *)
let write_stage path =
  Filename.concat (Filename.dirname path)
    (Backend_file_key.staging_leaf (Filename.basename path) ~slot:0)
;;

(** Test fixture parser for current-schema [keeper_meta] JSON. Focused fixtures
    may specify only the fields relevant to a test; every omitted persisted
    field is completed from one deterministic current-schema object before the
    production parser sees it. *)
let meta_of_json_fixture (json : Yojson.Safe.t) =
  let fixture_config_keys =
    [ "mention_targets"
    ; "board_interests"
    ; "always_allow"
    ; "activation_mode"
    ; "telemetry_feedback_enabled"
    ; "telemetry_feedback_window_hours"
    ]
  in
  let mem_key key keys = List.exists (String.equal key) keys in
  let sanitize_trace_fragment s =
    let buf = Buffer.create (String.length s) in
    String.iter
      (fun c ->
        match c with
        | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' ->
            Buffer.add_char buf c
        | _ -> Buffer.add_char buf '-')
      s;
    match String.trim (Buffer.contents buf) with
    | "" -> "fixture"
    | fragment -> fragment
  in
  let json', fixture_json =
    match json with
    | `Assoc fields ->
      let module Schema = Masc.Keeper_meta_json_current_schema in
      let name =
        match List.assoc_opt "name" fields with
        | Some (`String value) -> value
        | _ -> "fixture"
      in
      let trace_id =
        let candidate = "trace-" ^ sanitize_trace_fragment name in
        if String.length candidate <= 64 then candidate
        else String.sub candidate 0 64
      in
      let default_value = function
        | Schema.Schema -> `String "masc.keeper_meta.v2"
        | Schema.Name -> `String name
        | Schema.Instructions -> `String ""
        | Schema.Trace_id -> `String trace_id
        | Schema.Created_at | Schema.Updated_at ->
          `String "1970-01-01T00:00:00Z"
        | Schema.Total_turns
        | Schema.Total_input_tokens
        | Schema.Total_output_tokens
        | Schema.Total_tokens
        | Schema.Last_input_tokens
        | Schema.Last_output_tokens
        | Schema.Last_total_tokens
        | Schema.Last_latency_ms
        | Schema.Proactive_count_total
        | Schema.Proactive_visible_count_total
        | Schema.Last_turn_id -> `Int 0
        | Schema.Total_cost_usd
        | Schema.Last_turn_ts
        | Schema.Last_proactive_ts
        | Schema.Last_visible_proactive_ts -> `Float 0.
        | Schema.Last_proactive_outcome ->
          `String
            (Masc.Keeper_meta_contract.proactive_cycle_outcome_to_string
               Masc.Keeper_meta_contract.Proactive_never_started)
        | Schema.Last_proactive_reason
        | Schema.Last_proactive_preview -> `String ""
        | Schema.Message_scope_ack_id
        | Schema.Usage_cursor
        | Schema.Last_usage_resolution
        | Schema.Latched_reason
        | Schema.Current_task_id
        | Schema.Keeper_id -> `Null
        | Schema.Paused -> `Bool false
      in
      let field_values =
        List.map
          (fun field ->
             let key = Schema.field_name field in
             let value =
               match List.assoc_opt key fields with
               | Some value -> value
               | None -> default_value field
             in
             field, value)
          Schema.all_fields
      in
      let unknown_fields =
        List.filter
          (fun (key, _) ->
             (not (mem_key key Schema.current_field_names))
             && not (mem_key key fixture_config_keys))
          fields
      in
      let canonical_fields =
        match Schema.object_of_field_values field_values with
        | `Assoc canonical_fields -> canonical_fields
        | _ -> invalid_arg "current keeper fixture schema did not produce an object"
      in
      `Assoc (canonical_fields @ unknown_fields), json
    | other -> other, other
  in
  (* Production [meta_of_json] no longer reads TOML-only config keys from JSON
     (TOML is the SSOT; the runtime JSON carries only runtime state). Focused
     fixtures still set config inline for convenience, so this test helper
     re-applies those keys onto the parsed record. This keeps config injection a
     test-only concern and does not resurrect the production JSON read path. *)
  match Masc.Keeper_meta_json_parse.meta_of_json json' with
  | Error _ as e -> e
  | Ok meta ->
    let open Masc.Keeper_meta_contract in
    let bool_opt key = Safe_ops.json_bool_opt key fixture_json in
    let apply_bool_opt key current =
      match bool_opt key with Some _ as v -> v | None -> current
    in
    let apply_string_list key current =
      match Safe_ops.json_string_list key fixture_json with
      | [] -> current
      | xs -> xs
    in
    Ok
      { meta with
        mention_targets = apply_string_list "mention_targets" meta.mention_targets
      ; board_interests = apply_string_list "board_interests" meta.board_interests
      ; activation_mode =
          (match Safe_ops.json_string_opt "activation_mode" fixture_json with
           | None -> meta.activation_mode
           | Some raw ->
             match Masc.Keeper_activation_mode.of_string raw with
             | Some mode -> mode
             | None -> invalid_arg "invalid fixture activation_mode")
      ; always_allow = apply_bool_opt "always_allow" meta.always_allow
      ; telemetry_feedback_enabled =
          apply_bool_opt "telemetry_feedback_enabled" meta.telemetry_feedback_enabled
      ; telemetry_feedback_window_hours =
          (match
             Safe_ops.json_int_opt "telemetry_feedback_window_hours" fixture_json
           with
           | Some _ as v -> v
           | None -> meta.telemetry_feedback_window_hours)
      }

(** Current-schema [keeper_meta] JSON exactly as the production writer emits it.

    Schema-conformance tests use this instead of a hand-written object so the
    fixture cannot drift from the writer: the only caller-supplied value is the
    name, and every other key comes from [meta_to_json]. A fixture that stopped
    matching the schema would therefore be a writer change, not a stale literal. *)
let current_meta_json_fixture ~name () =
  match meta_of_json_fixture (`Assoc [ ("name", `String name) ]) with
  | Ok meta -> Masc.Keeper_meta_json.meta_to_json meta
  | Error detail ->
    failwith ("current_meta_json_fixture could not build current meta: " ^ detail)

(** The identity a fixture [Keeper_librarian.input] names as the Keeper whose
    memory it curates. Raises [Failure] on a blank name, which no fixture
    should pass. *)
let keeper_id_fixture name =
  match Masc.Keeper_identity.Keeper_id.of_string name with
  | Some id -> id
  | None -> failwith "keeper_id_fixture: the keeper name is blank"

(** Writes the start line of a session record that starts with its
    conversation, and no line that a clear or a new Keeper adds: every stored
    row is of the conversation. *)
let start_session_record place =
  let path = Masc.Keeper_session_record.path place in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary ] 0o600 path (fun channel ->
    Out_channel.output_string channel "{\"kind\":\"started\"}\n")

(** Ends the conversation of a session record as a clear that left no text of
    it does: the next one starts at [next_turn] and at the byte [chat_end] of
    the chat, and the record names nobody. Raises [Failure] otherwise. *)
let clear_session_record place ~next_turn ~chat_end =
  match
    Masc.Keeper_session_record.clear place ~next_turn ~chat_end ~everything_went:(fun () -> true)
  with
  | Ok [] -> ()
  | Ok (_ :: _) -> failwith "clear_session_record: the clear kept a writer"
  | Error (Masc.Keeper_session_record.Does_not_read { path }) ->
    failwith ("clear_session_record: does not read: " ^ path)
  | Error (Masc.Keeper_session_record.Line_not_written detail) ->
    failwith ("clear_session_record: " ^ detail)

(** The patchbay events waiting in [keeper_name]'s event queue: the event id,
    the urgency and the sentence of each row. A Keeper with no queue file has
    none. Raises [Failure] when the queue cannot be read. *)
let queued_patchbay_events ~base_path ~keeper_name =
  match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name with
  | Error detail ->
    failwith
      (Printf.sprintf
         "queued_patchbay_events: the event queue of %s: %s"
         keeper_name
         detail)
  | Ok queue ->
    Keeper_event_queue.to_list queue
    |> List.filter_map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Patchbay_event event ->
        Some (event.pe_event_id, stimulus.urgency, event.pe_sentence)
      | Keeper_event_queue.Board_signal _
      | Keeper_event_queue.Board_routing_pending _
      | Keeper_event_queue.Board_attention _
      | Keeper_event_queue.Bootstrap
      | Keeper_event_queue.Tool_result_ready _
      | Keeper_event_queue.Schedule_due _
      | Keeper_event_queue.Connector_attention _
      | Keeper_event_queue.Hitl_resolved _
      | Keeper_event_queue.Ask_answered _
      | Keeper_event_queue.Completion_authority_rejected _
      | Keeper_event_queue.Task_cancelled _
      | Keeper_event_queue.Workspace_message _
      | Keeper_event_queue.Delegate_completed _
      | Keeper_event_queue.Check_run_finished _ | Keeper_event_queue.Fork_completed _
      | Keeper_event_queue.Task_outcome _ -> None)

(** Walk up the directory tree from [Sys.getcwd()] until [dune-project] is
    found, then return that directory.
    Raises [Failure] with a descriptive message if the marker file
    cannot be found by the time the filesystem root is reached. *)
let find_project_root () =
  let marker = "dune-project" in
  let start_dir = Sys.getcwd () in
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root when Sys.file_exists (Filename.concat root marker) -> root
  | _ ->
  let rec walk dir =
    if Sys.file_exists (Filename.concat dir marker) then dir
    else
      let parent = Filename.dirname dir in
      if String.equal parent dir then
        failwith
          (Printf.sprintf
             "Could not find %s when walking upward from %s"
             marker start_dir)
      else
        walk parent
  in
  walk start_dir

let validate_source_relpath rel =
  let fail reason =
    failwith
      (Printf.sprintf
         "Masc_test_deps.source_path requires a clean repo-relative path: %S (%s)"
         rel
         reason)
  in
  if String.equal rel "" then fail "empty path";
  if not (Filename.is_relative rel) then fail "absolute path";
  if String.starts_with ~prefix:"./" rel then fail "leading ./";
  let parts = String.split_on_char '/' rel in
  List.iter
    (function
      | "" -> fail "empty path segment"
      | "." -> fail "current-directory path segment"
      | ".." -> fail "parent-directory path segment"
      | _ -> ())
    parts

let source_path rel =
  validate_source_relpath rel;
  Filename.concat (find_project_root ()) rel

(* The runtime.toml that ships has no model. This is it once somebody connected
   Claude Code. *)
let with_a_model shipped =
  let naming_the_default =
    String.split_on_char '\n' shipped
    |> List.concat_map (function
      | "[runtime]" as table -> [ table; {|default = "main"|} ]
      | line -> [ line ])
    |> String.concat "\n"
  in
  naming_the_default
  ^ {|
[providers.claude-code]
protocol = "claude-code"
command = "claude"
max-concurrent = 2

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]
|}

let read_file path =
  try
    let ic = open_in path in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        let n = in_channel_length ic in
        really_input_string ic n)
  (* Catch only [Sys_error] so OOM/Stack_overflow/Sys.Break and other fatal or
     async exceptions propagate instead of being folded into a [Failure]. *)
  with Sys_error msg ->
    failwith
      (Printf.sprintf
         "Masc_test_deps.read_file failed for %S: %s"
         path
         msg)

(* How many workspaces this process has made. *)
let test_workspaces_made = Atomic.make 0

(** Create an isolated temporary workspace for tests that need credentials.
    The directory and its [.masc/] subtree are removed by
    {!cleanup_test_workspace}.

    No two workspaces of a process have one name, also when the earlier one
    was removed. The process keeps facts beside files, under the file
    system's name of their directory ([Dated_jsonl.read_fact],
    [Keeper_row_facts.newest_decision]), and removing the directory does not
    empty them. Under a name used before, the earlier workspace's facts would
    be taken for the new workspace's. The pid and the clock alone do not give
    that: two tests of one executable start within the same millisecond. *)
let setup_test_workspace () =
  let unique_id =
    Printf.sprintf "masc-sse-test-%d-%d-%d"
      (Unix.getpid ())
      (int_of_float (Unix.gettimeofday () *. 1000.))
      (Atomic.fetch_and_add test_workspaces_made 1)
  in
  let tmp = Filename.concat (Filename.get_temp_dir_name ()) unique_id in
  Unix.mkdir tmp 0o755;
  let masc_dir = Filename.concat tmp Common.masc_dirname in
  Unix.mkdir masc_dir 0o755;
  tmp

let cleanup_test_workspace dir =
  (* [Unix.lstat], not [Sys.is_directory]: the latter follows symlinks, so a
     link to a directory would make [Sys.readdir] enumerate the *target* and
     this loop delete entries outside the workspace. [S_LNK] falls through to
     [Sys.remove], which unlinks the link itself. *)
  try Fs_compat.remove_tree dir with _ -> ()

(** Run a test callback with a fresh, inventoried publication-recovery registry.
    Existing startup state is rejected instead of duplicating the production
    reconciliation policy in a test helper; startup reconciliation has its own
    integration tests. [registry_root] is owned by the caller and must outlive
    [sw]. *)
let with_publication_recovery_registry ~sw ~fs ~registry_root f =
  let registry_root = Eio.Path.(fs / registry_root) in
  match
    Fs_compat.Publication_recovery.open_registry ~sw ~fs ~registry_root
  with
  | Error error ->
    failwith
      ("test publication recovery registry open failed: "
       ^ Fs_compat.Publication_recovery.registry_error_to_string error)
  | Ok publication_recovery_registry ->
    (match
       Fs_compat.Publication_recovery.discover_owners
         publication_recovery_registry
     with
     | Error error ->
       failwith
         ("test publication recovery discovery failed: "
          ^ Fs_compat.Publication_recovery.discovery_error_to_string
              error)
     | Ok [] -> f publication_recovery_registry
     | Ok rows ->
       failwith
         ("fresh test publication recovery registry contains owners: "
          ^ String.concat
              "; "
              (List.map
                 Fs_compat.Publication_recovery.owner_discovery_row_to_string
                 rows)))
;;

let publication_recovery_provider registry =
  Masc.Keeper_publication_recovery_availability.constant
    (Masc.Keeper_publication_recovery_availability.Available registry)
;;

let non_runtime_publication_recovery_provider =
  Masc.Keeper_publication_recovery_availability.non_runtime_provider
;;

(** The newest [limit] activity events that [keep] accepts, oldest first. A
    store that does not read, or holds a row that is not an event, fails the
    test. *)
let newest_activity config ~limit ~keep =
  match Activity_graph.newest config ~limit ~keep () with
  | Ok { events; unreadable_rows = 0 } -> events
  | Ok { events = _; unreadable_rows } ->
    Alcotest.failf "%d activity rows are not events" unreadable_rows
  | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)


let rng_initialized = Atomic.make false

let ensure_rng_initialized () =
  if Atomic.compare_and_set rng_initialized false true then
    Mirage_crypto_rng_unix.use_default ()


(** The caller [Auth_gate] admits for the person [agent_name] holding [role] (a
    Worker unless named), built the way the gate builds one. A test names the
    caller it means; no token is minted or read. [binding_id] is the session or
    PAT it came with. *)
let gate_caller ?(role = Masc_domain.Worker)
    ?(pat_binding = Authz_types.Pat_binding.Not_pat)
    ?(narrowing = Auth.Unnarrowed) ?binding_id agent_name
  : Masc.Auth_gate.authenticated =
  let id label = function
    | Ok id -> id
    | Error err -> failwith (label ^ ": " ^ Authz_id.error_to_string err)
  in
  let binding_id =
    Option.value binding_id ~default:("test-binding:" ^ agent_name)
  in
  { Masc.Auth_gate.principal =
      Authz_types.Principal.Human
        (id "user id" (Authz_types.User_id.of_string agent_name))
  ; binding =
      (match pat_binding with
       | Authz_types.Pat_binding.Not_pat ->
         Masc.Auth_gate.Session
           (id "session id" (Authz_types.Session_id.of_string binding_id))
       | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t) ->
         Masc.Auth_gate.Pat (id "PAT id" (Authz_types.Pat_id.of_string binding_id)))
  ; pat_binding
  ; role
  ; narrowing
  }

(** {!gate_caller} as the transport and the dispatcher take it. *)
let gate_principal ?role ?pat_binding ?narrowing ?binding_id agent_name =
  Masc.Request_principal.of_caller
    (gate_caller ?role ?pat_binding ?narrowing ?binding_id agent_name)

(** The caller the gate admits for an operator's browser session: an Admin,
    not a PAT, with no permission set narrowing it, so it holds [CanAdmin].
    A GraphQL request names its caller; a test that does not test who calls
    names this one. *)
let operator_caller () = gate_caller ~role:Masc_domain.Admin "test-operator"

(** {!operator_caller} for an MCP request. *)
let operator_principal = Masc.Request_principal.of_caller (operator_caller ())

(** The caller the gate admits for the credential of the service [name]. *)
let service_caller name : Masc.Auth_gate.authenticated =
  let id label = function
    | Ok id -> id
    | Error err -> failwith (label ^ ": " ^ Authz_id.error_to_string err)
  in
  { Masc.Auth_gate.principal =
      Authz_types.Principal.Service (id "service id" (Authz_types.Service_id.of_string name))
  ; binding =
      Masc.Auth_gate.Service_credential
        (id "service credential id"
           (Authz_types.Service_credential_id.of_string "test-service-credential"))
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Masc_domain.Worker
  ; narrowing = Auth.Unnarrowed
  }

(* Which sandbox a fixture's keeper runs in.

   Nothing used to answer this, so the profile came from the placeholder
   keeper_meta_json_parse.ml fills in -- the same file whose comment says
   reading that field as authority is a bug regardless of the value being a
   safe backend. Every suite that builds a meta from JSON inherited Docker
   without asking for it, and on a machine with no Docker daemon every case
   in those suites failed on the same container probe.

   Docker stays the default because that is what a CI runner has.
   MASC_TEST_SANDBOX names another; an unreadable value is a hard failure
   rather than a silent fallback, because falling back would put the run
   under a backend the operator did not pick and did not see. *)
let fixture_sandbox_profile () =
  match Sys.getenv_opt "MASC_TEST_SANDBOX" with
  | None -> Masc.Keeper_types_profile.Docker
  | Some raw ->
    (match
       Masc.Keeper_types_profile.sandbox_profile_of_string (String.trim raw)
     with
     | Some profile -> profile
     | None ->
       failwith
         (Printf.sprintf
            "MASC_TEST_SANDBOX=%S is not one of %s"
            raw
            (String.concat
               ", "
               Masc.Keeper_types_profile.valid_sandbox_profile_strings)))
;;

(* A keeper nothing declares is not configured (#36066, audit F386): the
   profile loader answers [Declaration_not_found], and every reader that
   loads the profile first -- the official-client posture resolve, the SSH
   endpoint resolve, effective meta, the dashboard projections -- refuses
   the keeper before any meta snapshot is read. A fixture that writes a meta
   or runs a turn under a base path declares the keeper at the one path
   [Config_dir_resolver] spells for it, the way [keeper up] does.

   The declaration's instructions are the keeper's profile text, which a
   turn does not read as its system prompt; the runtime fixtures pass that
   prompt explicitly, blank ones included, so the text here is fixed and
   non-blank. [keeper.name] is not written: the loader derives the name from
   the file name and refuses a key that disagrees with it.

   [sandbox_profile] is a required argument so each suite states what its
   path reads: [Keeper_meta_contract.effective_meta_result] refuses a
   declaration with no sandbox_profile, while the posture and endpoint
   resolves read only the fields they name and take [None]. Effective metadata
   also requires [sandbox_image] for Docker/Micro_vm. An existing declaration
   is overwritten. *)
let declare_fixture_keeper ?sandbox_image ~base_path ~sandbox_profile name =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  Fs_compat.mkdir_p (Filename.dirname path);
  let fields =
    ("instructions", Otoml.TomlString (name ^ " fixture instructions"))
    :: (match sandbox_profile with
        | None -> []
        | Some profile ->
          [ ( "sandbox_profile"
            , Otoml.TomlString
                (Masc.Keeper_types_profile.sandbox_profile_to_string profile) )
          ])
    @ (match sandbox_image with
       | None -> []
       | Some image -> ["sandbox_image", Otoml.TomlString image])
  in
  Out_channel.with_open_bin path (fun output ->
    output_string
      output
      (Otoml.Printer.to_string
         (Otoml.TomlTable [ "keeper", Otoml.TomlTable fields ])))
;;

(* The image the live sandbox suites look for in the host's Docker store and
   promote as [base] in each run's catalog; build it with
   [masc sandbox-image --tag masc-sandbox-test:ci]. *)
let live_sandbox_image_tag = "masc-sandbox-test:ci"


(* A Keeper's container starts from the build its [sandbox_image] name has in
   the host's image catalog, so a fixture that reaches a container start
   promotes one for its workspace, at the config root the runtime resolves
   for that base path. Names are the ones the binary ships ([base], [ocaml]);
   each [(name, reference)] is promoted in the selected store (Docker by
   default). Nothing asks the store whether it holds the reference. Any
   builds the workspace had are replaced. *)


let write_sandbox_image_catalog
    ?(store = Masc.Keeper_sandbox_image_catalog.Docker_daemon)
    ~base_path images =
  let module Catalog = Masc.Keeper_sandbox_image_catalog in
  let or_fail to_string = function
    | Ok value -> value
    | Error error -> failwith ("write_sandbox_image_catalog: " ^ to_string error)
  in
  let shipped =
    match Embedded_config.read Catalog.shipped_file_name with
    | Some text -> text
    | None -> failwith "write_sandbox_image_catalog: this binary ships no image catalog"
  in
  let resolution = Config_dir_resolver.resolve_for_base_path ~base_path in
  let config_root = resolution.Config_dir_resolver.config_root.Config_dir_resolver.path in
  Fs_compat.mkdir_p config_root;
  (try Sys.remove (Filename.concat config_root Catalog.file_name) with Sys_error _ -> ());
  let catalog, expected =
    Catalog.load_for_change ~config_root ~shipped |> or_fail Catalog.load_error_to_string
  in
  let catalog =
    List.fold_left
      (fun catalog (name, reference) ->
        Catalog.promote catalog ~name ~store ~reference
        |> or_fail Catalog.change_error_to_string)
      catalog images
  in
  Catalog.save ~config_root ~expected catalog |> or_fail Catalog.save_error_to_string
;;

(* The factory a fixture's guest command is dispatched through.

   Typed Shell IR guest dispatch refuses to run without one:

     {"error":"typed Shell IR guest dispatch requires a turn sandbox factory
       (no factory provided)"}

   Every profile a fixture can name is a guest profile, so a suite whose case
   must actually run its command wires the same factory the production turn
   bundle wires. The factory creates its runtime lazily: a case that never
   dispatches a guest command starts no container. What a case that did
   dispatch owes at the end is the removal {!with_fixture_sandbox} runs once
   the body has returned or raised. *)
let fixture_turn_sandbox_factory ~config ~meta =
  Some (Masc.Keeper_sandbox_factory.create ~config ~meta ())
;;

(* The persistent container a fixture's keeper started, removed. The factory
   never removes it: production removes it at keeper teardown, and
   [Keeper_sandbox_factory.cleanup] only drops the handle. Not an [at_exit]:
   that cleanup takes an Eio mutex and the docker call goes through
   Process_eio, and at process exit neither effect has a handler --
   test_keeper_tool_dispatch_runtime.exe ended in Effect.Unhandled that way
   on CI (run 34296943348). Call this inside the fixture's Eio context, after
   the body and before the keeper is unregistered. Only a run allowed the
   real daemon can have started a container.

   The wait for the daemon is the same [Cleanup_rm] budget production reads
   for this removal ([Keeper_turn_sandbox_runtime.teardown_keeper_sandbox_by_name]),
   so a lane that tunes it tunes both. The removal is tried
   [teardown_attempts] times, each under that budget: a full run starts and
   stops the containers of every sandboxed suite at once on four CPUs, and
   in full run 48100606123 (main 85c235d87e54) two cases of
   test_keeper_tool_dispatch_runtime, whose own assertions had passed,
   failed here on [docker ps] running past the budget, while the same cases
   passed in the next full run and in every targeted run. A daemon that
   answers late then costs attempts and not the case. A removal that keeps
   failing comes back as the last [Error] the runtime reported;
   {!with_fixture_sandbox} turns it into a case failure once the body's own
   outcome is known. *)
let teardown_attempts = 3

(* [work] is answered again until it answers [Ok], or until [attempts]
   answers are in; the last answer is returned and nothing waits between
   attempts. *)
let rec repeat_until_ok ~attempts work =
  match work () with
  | Ok _ as answer -> answer
  | Error _ as failure ->
    if attempts <= 1 then failure else repeat_until_ok ~attempts:(attempts - 1) work
;;

let teardown_fixture_sandbox
    ~(config : Masc.Workspace.config)
    ~(meta : Masc.Keeper_meta_contract.keeper_meta)
  : (unit, string) result
  =
  if Env_config_core.real_docker_allowed_under_test ()
  then
    repeat_until_ok ~attempts:teardown_attempts (fun () ->
      Masc.Keeper_sandbox_runtime.remove_persistent_containers
        ~keeper_name:meta.name
        ~base_path:config.base_path
        ~timeout_sec:
          (Env_config_sandbox.Shell_timeout.timeout_sec
             ~bucket:Env_config_sandbox.Shell_timeout.Cleanup_rm
             ())
        ())
  else Ok ()
;;

(* What one fixture case is worth once its body has run and its sandbox has
   been torn down. The body is run first and its outcome kept whatever the
   teardown does; a teardown failure then carries that outcome with it, so a
   case that failed twice reports both and a case whose body passed still
   fails. Written as a sum so a suite can assert the arbitration without a
   daemon. *)
type 'a fixture_case_verdict =
  | Case_passed of 'a
  | Case_raised of exn * Printexc.raw_backtrace
  | Teardown_failed of
      { keeper_name : string
      ; body_failure : string option
      ; detail : string
      }

let fixture_case_verdict
    ~keeper_name
    ~(body : ('a, exn * Printexc.raw_backtrace) result)
    ~(teardown : (unit, string) result)
  : 'a fixture_case_verdict
  =
  match body, teardown with
  | Ok value, Ok () -> Case_passed value
  | Error (exn, backtrace), Ok () -> Case_raised (exn, backtrace)
  | Ok _, Error detail -> Teardown_failed { keeper_name; body_failure = None; detail }
  | Error (exn, _), Error detail ->
    Teardown_failed
      { keeper_name; body_failure = Some (Printexc.to_string exn); detail }
;;

let fixture_case_failure_message ~keeper_name ~body_failure ~detail =
  match body_failure with
  | None -> Printf.sprintf "fixture sandbox teardown for %s: %s" keeper_name detail
  | Some body_failure ->
    Printf.sprintf
      "%s; and then fixture sandbox teardown for %s: %s"
      body_failure
      keeper_name
      detail
;;

(* Run one fixture case's body, then remove the sandbox its keeper may have
   started, and fail the case if that removal failed. Wrap the body with this
   inside whatever [Fun.protect] still owns the keeper registration and the
   temp dir: those run after, in the finally, whatever this decides. *)
let with_fixture_sandbox
    ~(config : Masc.Workspace.config)
    ~(meta : Masc.Keeper_meta_contract.keeper_meta)
    (body : unit -> 'a)
  : 'a
  =
  let body =
    match body () with
    | value -> Ok value
    | exception exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  let teardown = teardown_fixture_sandbox ~config ~meta in
  match fixture_case_verdict ~keeper_name:meta.name ~body ~teardown with
  | Case_passed value -> value
  | Case_raised (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace
  | Teardown_failed { keeper_name; body_failure; detail } ->
    Alcotest.fail (fixture_case_failure_message ~keeper_name ~body_failure ~detail)
;;

(* Actual native credential shapes, synthetic values only. [account] names
   one account: its email stays the same when access/refresh credentials, the
   OpenID timestamp and the CLI's file shape change. *)
let antigravity_account_email account = account ^ "@example.test"

let antigravity_token_fields ~revision account =
  ["access_token", `String (account ^ ":" ^ revision);
   "token_type", `String "Bearer"; "refresh_token", `String ("refresh:" ^ revision);
   "expiry", `String (if revision = "initial" then "2000-01-01T00:00:00Z" else "2000-01-02T00:00:00Z")]

(* agy 1.2.x: the sign-in OpenID [id_token]. *)
let antigravity_oauth_fixture ?(revision = "initial") account =
  let encode json = Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
      (Yojson.Safe.to_string json) in
  let id_token = encode (`Assoc ["alg", `String "RS256"; "typ", `String "JWT"])
    ^ "." ^ encode (`Assoc ["iss", `String "https://accounts.google.com";
        "sub", `String account; "email", `String (antigravity_account_email account);
        "aud", `String "synthetic-client";
        "iat", `Int (if revision = "initial" then 1 else 2)])
    ^ ".synthetic-signature" in
  Yojson.Safe.to_string (`Assoc ["auth_method", `String "synthetic-oauth";
    "token", `Assoc (antigravity_token_fields ~revision account);
    "id_token", `String id_token])
;;

(* agy 1.5.x: only the ID token's email, as [id_token_email]. *)
let antigravity_id_token_email_fixture ?(revision = "initial") account =
  Yojson.Safe.to_string (`Assoc ["auth_method", `String "synthetic-oauth";
    "id_token_email", `String (antigravity_account_email account);
    "token", `Assoc (antigravity_token_fields ~revision account @ ["expires_in", `Int 3599])])
;;

(* A [gemini]/[antigravity] keychain value as go-keyring's macOS [Set] stores
   [login]. *)
let antigravity_keychain_value login = "go-keyring-base64:" ^ Base64.encode_string login

(* The older go-keyring hex form, which its macOS [Get] still reads. *)
let antigravity_keychain_hex_value login =
  "go-keyring-encoded:"
  ^ String.concat ""
      (List.map (fun byte -> Printf.sprintf "%02x" (Char.code byte))
         (List.of_seq (String.to_seq login)))

(** Write [checkpoint] at [path] as the Keeper checkpoint store lays it out
    (RFC-0476 §3.2): its messages as one bundle under [session_dir]'s objects,
    closed unless [boundary] is [Turn_continues], then a head that names it.
    Answers the head bytes. For a fixture that places a canonical, archived or
    retained checkpoint by hand. *)
let write_checkpoint_head
      ?(boundary = Agent_core.Checkpoint_objects.Turn_closes)
      ~session_dir
      ~path
      (checkpoint : Agent_core.Checkpoint.t)
  =
  let module Objects = Agent_core.Checkpoint_objects in
  match Objects.plan_save (Objects.create_memo ()) boundary checkpoint with
  | Error error -> invalid_arg ("write_checkpoint_head: " ^ Agent_core.Error.to_string error)
  | Ok plan ->
    (* The store's writers need the session root to exist, as the session
       lock's location makes it. *)
    Fs_compat.mkdir_p session_dir;
    (match Masc.Keeper_checkpoint_object_store.write ~session_dir plan.objects with
     | Error error ->
       invalid_arg
         ("write_checkpoint_head: " ^ Masc.Keeper_checkpoint_object_store.write_error_to_string error)
     | Ok (_ : int) -> ());
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun channel -> output_string channel plan.head_bytes);
    plan.head_bytes

let turn_log_mark ~trace_id ~closed_messages : Masc.Keeper_turn_log.mark =
  { trace = trace_id
  ; closed_messages
  ; session = trace_id
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }

let append_turn_log_lines ~who ~keepers_dir ~keeper_name ~at_end lines =
  match
    Masc.Keeper_turn_log_store.append
      ~path:(Masc.Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name)
      ~at_end lines
  with
  | Ok (_ : Masc.Keeper_turn_log_store.appended) -> ()
  | Error error ->
    invalid_arg
      (who ^ ": "
       ^ Masc.Keeper_turn_log_recorder.not_recorded_to_string
           (Masc.Keeper_turn_log_recorder.Not_appended error))

let turn_log_started_line mark =
  Masc.Keeper_turn_log.Log_started { id = Masc.Keeper_turn_log.Log_id.fresh (); at = 1.0; mark }

(** A Keeper turn log whose one line starts it after [closed_messages] closed
    messages of [trace_id]: where a request with no seed starts
    ({!Masc.Keeper_turn_continuity.turn_starts}). For a fixture whose
    history holds completed turns that no turn of this process recorded. *)
let start_turn_log ~keepers_dir ~keeper_name ~trace_id ~closed_messages =
  append_turn_log_lines ~who:"start_turn_log" ~keepers_dir ~keeper_name ~at_end:0
    (turn_log_started_line (turn_log_mark ~trace_id ~closed_messages), [])

(** This turn's [Opened] after [closed_messages] closed messages of
    [trace_id], at the end of the Keeper's turn log: where this turn began
    ({!Masc.Keeper_turn_continuity.turn_starts}). A log with no line
    is started at the same mark first. *)
let open_turn_log ~keepers_dir ~keeper_name ~trace_id ~closed_messages =
  let mark = turn_log_mark ~trace_id ~closed_messages in
  let opened =
    Masc.Keeper_turn_log.Opened
      { at = 2.0
      ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:1
      ; runtime = "fixture"
      ; task = Masc.Keeper_turn_log.No_task
      ; stimuli = []
      ; baseline = mark
      }
  in
  let path = Masc.Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
  match Masc.Keeper_turn_log_store.read_tail path with
  | Ok Masc.Keeper_turn_log_store.Nothing_written ->
    append_turn_log_lines ~who:"open_turn_log" ~keepers_dir ~keeper_name ~at_end:0
      (turn_log_started_line mark, [ opened ])
  | Ok (Masc.Keeper_turn_log_store.Written { rows_end; _ }) ->
    append_turn_log_lines ~who:"open_turn_log" ~keepers_dir ~keeper_name ~at_end:rows_end (opened, [])
  | Error error ->
    invalid_arg
      ("open_turn_log: "
       ^ Masc.Keeper_turn_log_recorder.not_recorded_to_string
           (Masc.Keeper_turn_log_recorder.Tail_unread error))

(** [bytes], a checkpoint head, with the checkpoint field's [name] set to
    [value]: the same head for other content (RFC-0476 §3.2). *)
let checkpoint_head_bytes_with_field bytes name value =
  match Yojson.Safe.from_string bytes with
  | `Assoc fields ->
    Yojson.Safe.to_string
      (`Assoc
        (List.map
           (fun (key, field_value) ->
              match key, field_value with
              | "checkpoint", `Assoc checkpoint ->
                ( key
                , `Assoc
                    (List.map
                       (fun (field, current) ->
                          if String.equal field name then field, value else field, current)
                       checkpoint) )
              | _ -> key, field_value)
           fields))
  | _ -> invalid_arg "checkpoint_head_bytes_with_field: not a JSON object"

(** The head at [path] with its checkpoint field naming [version], as a build
    of that [checkpoint_version] would have written it. *)
let checkpoint_head_with_version path version =
  checkpoint_head_bytes_with_field
    (In_channel.with_open_bin path In_channel.input_all)
    "version" (`Int version)

(** [waitpid_nointr pid] is [Unix.waitpid [] pid] retried when a caught
    signal interrupts the wait. EINTR is the kernel asking us to wait again,
    not a failed wait; without the retry the same tree passes or fails by
    signal-delivery timing, and inside a [Fun.protect] ~finally the
    interruption surfaces as [Fun.Finally_raised] over the test outcome. *)
let waitpid_nointr = Safe_ops.waitpid_nointr

(** One test case run in a newly executed copy of the test executable.

    A test process that already ran Eio has system threads, and the log
    writer is a thread too. [Unix.fork] keeps only the forking thread and any
    lock another thread held at that moment; the OCaml manual says the child
    "might be in a corrupted state". [Unix.create_process] starts a new
    process image that holds none of that. The case travels as its name from
    the caller's closed sum, so the new process runs exactly one known body.

    The new process gets [TMPDIR] set to a directory the parent creates and
    removes after the wait, so a case killed by its own alarm or by the
    parent leaves no temporary files. *)
module Fresh_process = struct
  type 'case cases = {
    all : 'case list;
    name : 'case -> string;
    run : 'case -> unit;
  }

  let case_flag = "--fresh-process-case"

  (** Call first in the test executable's entry point. In a process started
      for one case, run that case and exit: 0 when it returns, 2 when it
      raises or the name is unknown. Otherwise return. *)
  let run_requested_case cases =
    match Array.to_list Sys.argv with
    | _ :: flag :: arguments when String.equal flag case_flag ->
      (match arguments with
       | [ argument ] ->
         (match List.find_opt (fun case -> String.equal (cases.name case) argument) cases.all with
          | Some case ->
            (match cases.run case with
             | () -> exit 0
             | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
             | exception exn -> prerr_endline (Printexc.to_string exn); exit 2)
          | None -> prerr_endline ("unknown fresh-process case: " ^ argument); exit 2)
       | [] | _ :: _ :: _ -> prerr_endline ("expected " ^ case_flag ^ " CASE"); exit 2)
    | _ -> ()

  let poll_interval_s = 0.02
  let reap_after_kill_s = 5.

  let rec waitpid_nohang pid =
    try Unix.waitpid [ Unix.WNOHANG ] pid with
    | Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_nohang pid

  (* Poll instead of blocking in [Unix.waitpid []]. Blocking waits here were
     the unbounded waits of these suites: a child that never exited held the
     run until the harness deadline (#8056 and #52859, about 5400 s each). *)
  let reap_within pid ~seconds =
    let started = Mtime_clock.counter () in
    let elapsed_s () = Mtime.Span.to_float_ns (Mtime_clock.count started) /. 1e9 in
    let rec loop () =
      match waitpid_nohang pid with
      | 0, _ ->
        if elapsed_s () >= seconds then None
        else (Unix.sleepf poll_interval_s; loop ())
      | _reaped_pid, status -> Some status
    in
    loop ()

  let environment_with_tmpdir dir =
    Unix.environment ()
    |> Array.to_list
    |> List.filter (fun binding -> not (String.starts_with ~prefix:"TMPDIR=" binding))
    |> List.cons ("TMPDIR=" ^ dir)
    |> Array.of_list

  let remove_scratch dir =
    try Fs_compat.remove_tree dir with
    | Sys_error reason | Unix.Unix_error (_, _, reason) ->
      prerr_endline ("could not remove fresh-process scratch " ^ dir ^ ": " ^ reason)

  (** [check cases case ~within_s ~contract] runs [case] in a new process and
      waits at most [within_s] seconds. A process still running then is
      killed and the case fails as stuck. A process ended by SIGALRM failed
      its own alarm. Any other nonzero ending fails with [contract]. *)
  let check cases case ~within_s ~contract =
    let name = cases.name case in
    let scratch = Filename.temp_dir "fresh-process-" "" in
    let executable = Sys.executable_name in
    let pid =
      Unix.create_process_env executable [| executable; case_flag; name |]
        (environment_with_tmpdir scratch) Unix.stdin Unix.stdout Unix.stderr
    in
    (* [reaped] is set before the kill so [finally] never waits on a process
       it has already given up on. *)
    let reaped = ref false in
    Fun.protect
      ~finally:(fun () ->
        if not !reaped then (
          reaped := true;
          (try Unix.kill pid Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
          ignore (reap_within pid ~seconds:reap_after_kill_s : Unix.process_status option));
        remove_scratch scratch)
      (fun () ->
        match reap_within pid ~seconds:within_s with
        | None -> Alcotest.failf "the %s case did not finish within %.0f s; it is stuck" name within_s
        | Some status ->
          reaped := true;
          (match status with
           | Unix.WEXITED 0 -> ()
           | Unix.WSIGNALED signal when Int.equal signal Sys.sigalrm ->
             Alcotest.failf "the %s case ended by its own alarm; its output above ends where it stopped"
               name
           | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail contract))
end

(** The ask of a Memory writer whose table declares no Librarian lane:
    such a writer never asks, so a call fails the case. *)
let never_asks (_ : Masc.Librarian_ask.input) : Masc.Librarian_read_result.t =
  failwith "a Memory writer asked, and the case declares no Librarian lane"
;;

(** The room ask of the same writer. A writer asks to make room only after it
    read an item alone, so a call fails the case. *)
let never_makes_room (_ : Masc.Librarian_ask.room_input) : Masc.Librarian_room_result.t =
  failwith "a Memory writer asked to make room, and the case declares no Librarian lane"
;;

(** Stores for a writer that never asks: its Memory directory stands for
    them. *)
let stores_of_place (place : Masc.Librarian_machine.place) : Masc.Librarian_unit_content.stores =
  { session_dir = (fun ~session:(_ : string) -> place.memory_dir)
  ; base_path = place.memory_dir
  ; keeper_name = place.keeper_id
  }
;;

(** A Keeper's Memory tools write through its Memory writer
    ({!Masc.Keeper_memory_writers}), so a test that calls one gives the
    Keeper a writer first.

    [ensure_memory_writer ~sw ~config name] starts the table of [config]'s
    workspace on [sw] when the workspace has none, puts [name] in the Keeper
    registry when it is not there, and starts its turn log when it has none.
    It runs in an Eio loop. A Keeper it registered leaves the registry when
    [sw] ends. *)
let ensure_memory_writer ~sw ~(config : Masc.Workspace.config) name =
  let base_path = config.base_path in
  if Option.is_none (Masc.Keeper_memory_writers.find ~base_path)
  then
    ignore
      (Masc.Keeper_memory_writers.start ~sw ~ask:never_asks ~ask_room:never_makes_room
         ~start_turn_log:(Masc.Keeper_turn_log_store_start.run config) ~config
       : Masc.Librarian_writers.t);
  if not (Masc.Keeper_registry.is_registered ~base_path name)
  then (
    match
      meta_of_json_fixture
        (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
    with
    | Error detail -> failwith ("memory writer fixture: " ^ detail)
    | Ok meta ->
      let (_ : Masc.Keeper_registry.registry_entry) =
        Masc.Keeper_registry.register_offline ~base_path name meta
      in
      Eio.Switch.on_release sw (fun () ->
        Masc.Keeper_registry.For_testing.unregister ~base_path name));
  let turn_log =
    Masc.Keeper_turn_log_store.path_for_keepers_dir
      ~keepers_dir:(Masc.Workspace.keepers_runtime_dir config)
      ~keeper_id:name
  in
  if not (Sys.file_exists turn_log)
  then (
    let mark : Masc.Keeper_turn_log.mark =
      { trace = "trace-" ^ name
      ; closed_messages = 0
      ; session = ""
      ; history_bytes = 0
      ; internal_bytes = 0
      ; chat_bytes = 0
      ; external_rows = 0
      }
    in
    match Masc.Keeper_turn_log.Log_id.of_string (String.make 32 'a') with
    | None -> failwith "memory writer fixture: the turn log id is not 32 hexadecimal characters"
    | Some id ->
      (match
         Masc.Keeper_turn_log_store.append
           ~path:turn_log
           ~at_end:0
           (Masc.Keeper_turn_log.Log_started { id; at = 0.0; mark }, [])
       with
       | Ok (_ : Masc.Keeper_turn_log_store.appended) -> ()
       | Error (_ : Masc.Keeper_turn_log_store.append_error) ->
         failwith "memory writer fixture: the turn log was not started"))
;;

(** A [Closed] line of a Keeper's turn log: the byte offset where it
    starts, where the line after it starts, and the closed messages it
    leaves. *)
type turn_log_closing =
  { line : int
  ; line_end : int
  ; closed_messages : int
  }

(** [write_closed_turn_log ~keepers_dir ~keeper_name ~trace_id closings]
    starts the Keeper's turn log before any message of [trace_id], then
    appends one completed turn that closes after each count of [closings],
    in order. It returns those turns' [Closed] lines in the same order. *)
let write_closed_turn_log ~keepers_dir ~keeper_name ~trace_id closings =
  let path =
    Masc.Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name
  in
  let mark closed_messages = turn_log_mark ~trace_id ~closed_messages in
  let append ~at_end line =
    match Masc.Keeper_turn_log_store.append ~path ~at_end (line, []) with
    | Ok appended -> appended
    | Error (_ : Masc.Keeper_turn_log_store.append_error) ->
      failwith "write_closed_turn_log: a line was not appended"
  in
  let rec close_turns ~at_end ~before ~turn = function
    | [] -> []
    | after :: rest ->
      let opened =
        append ~at_end
          (Masc.Keeper_turn_log.Opened
             { at = float_of_int turn
             ; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn
             ; runtime = "fixture"
             ; task = Masc.Keeper_turn_log.No_task
             ; stimuli = []
             ; baseline = mark before
             })
      in
      let closed =
        append ~at_end:opened.Masc.Keeper_turn_log_store.new_end
          (Masc.Keeper_turn_log.Closed
             { turn = opened.Masc.Keeper_turn_log_store.last_at
             ; at = float_of_int turn +. 0.5
             ; outcome = Masc.Keeper_turn_log.Completed
             ; after = mark after
             ; unattributed = []
             ; own = []
             })
      in
      { line = closed.Masc.Keeper_turn_log_store.last_at
      ; line_end = closed.Masc.Keeper_turn_log_store.new_end
      ; closed_messages = after
      }
      :: close_turns
           ~at_end:closed.Masc.Keeper_turn_log_store.new_end
           ~before:after
           ~turn:(turn + 1)
           rest
  in
  let started = append ~at_end:0 (turn_log_started_line (mark 0)) in
  close_turns ~at_end:started.Masc.Keeper_turn_log_store.new_end ~before:0 ~turn:1 closings
;;

(** [commit_memory_read ~config ~keeper_name ~trace_id ~working_state closing]
    commits one read to the Keeper's Memory store before its writer boots:
    the line a read the writer asked would leave, through the turn that
    [closing] closed, with [working_state] ([Keep] leaves the none a new
    store has). The store is booted first, which starts it when it has no
    commit log, and the question names the snapshot its tail names, as a
    question the writer made would. [memory] and [ops] can supply the
    shown references and answer when the read revises a fact. *)
let commit_memory_read
      ?(memory = [])
      ?(ops = [])
      ~(config : Masc.Workspace.config)
      ~keeper_name
      ~trace_id
      ~working_state
      (closing : turn_log_closing)
  =
  let store =
    match
      Masc.Librarian_store.boot
        ~memory_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
        ~turns_dir:(Masc.Workspace.keepers_runtime_dir config)
        ~keeper_id:keeper_name
        ~at:10.
    with
    | Ok store -> store
    | Error (_ : Masc.Librarian_store.stop) -> failwith "commit_memory_read: the store did not boot"
  in
  let id =
    match
      Masc.Librarian_question_id.of_halves ~front:(String.make 32 'c') ~back:(String.make 32 'd')
    with
    | Some id -> id
    | None -> failwith "commit_memory_read: the question id is not hexadecimal"
  in
  let question : Masc.Librarian_read_result.question =
    { Masc.Librarian_read_result.id
    ; shown = Masc.Librarian_plan.Range { memory; shared = []; units = [ "turn", closing.line ] }
    ; shown_memory = None
    ; personal_sources = []
    ; basis = Masc.Librarian_log.snapshot_after (Masc.Librarian_store.tail store)
    ; reach =
        { Masc.Librarian_read_result.line = closing.line
        ; within = Masc.Librarian_log.Whole
        ; covered = turn_log_mark ~trace_id ~closed_messages:closing.closed_messages
        ; turn_log_offset = closing.line_end
        ; conversation = Masc.Librarian_delivery_laws.Goes_on
        }
    ; trace = trace_id
    ; missing = []
    ; offered = { Masc.Librarian_width.units = 1; head_items = 1 }
    }
  in
  let plan =
    Masc.Librarian_plan.of_answer
      ~keeper:keeper_name
      ~shown:(Masc.Librarian_plan.Read question.Masc.Librarian_read_result.shown)
      ~facts:(Masc.Librarian_store.memory store).Masc.Keeper_memory_os_current_types.facts
      ~removed_since:[]
      ~at:11.
      ~trace_id
      { Masc.Librarian_answer.question = id; ops; working_state }
  in
  match Masc.Librarian_store.commit_read store ~at:11. ~question ~slot:"fixture.librarian" plan with
  | Masc.Librarian_store.Committed _ -> ()
  | Masc.Librarian_store.Recovery_required _
  | Masc.Librarian_store.Stopped _
  | Masc.Librarian_store.Not_a_snapshot _ -> failwith "commit_memory_read: the read was not committed"
;;

(** [booted_memory_writer_view ~sw ~config name] gives [name] its Memory
    writer ({!ensure_memory_writer}) and returns the writer's view once its
    boot has opened the store: a reading makes the writer, and a resume is
    answered only after the boot. *)
let booted_memory_writer_view ~sw ~(config : Masc.Workspace.config) name =
  ensure_memory_writer ~sw ~config name;
  let writers =
    match Masc.Keeper_memory_writers.find ~base_path:config.base_path with
    | Some writers -> writers
    | None -> failwith "booted_memory_writer_view: the workspace has no Memory writers"
  in
  (match Masc.Librarian_writers.view writers name with
   | Error `Booting | Ok (_ : Masc.Librarian_writer.view) -> ()
   | Error (`Stopped (_ : Masc.Librarian_store.stop) | `No_writer) ->
     failwith "booted_memory_writer_view: the Keeper has no writer");
  (match Masc.Librarian_writers.resume writers name with
   | Masc.Librarian_machine.Not_done Masc.Librarian_machine.Nothing_to_resume -> ()
   | Masc.Librarian_machine.Done
   | Masc.Librarian_machine.Not_done
       ( Masc.Librarian_machine.Not_stopped
       | Masc.Librarian_machine.Snapshot_mismatch
       | Masc.Librarian_machine.Snapshot_unreadable
       | Masc.Librarian_machine.Not_replaced
       | Masc.Librarian_machine.Turn_log_unread
       | Masc.Librarian_machine.Not_the_head _
       | Masc.Librarian_machine.Not_the_faulted_line
       | Masc.Librarian_machine.Turn_log_stopped_on_line
       | Masc.Librarian_machine.Content_unread
       | Masc.Librarian_machine.Act_unavailable _ ) ->
     failwith "booted_memory_writer_view: the writer did not open its store");
  match Masc.Librarian_writers.view writers name with
  | Ok view -> view
  | Error (`Booting | `Stopped (_ : Masc.Librarian_store.stop) | `No_writer) ->
    failwith "booted_memory_writer_view: the writer has no view after its boot"
;;

(** For a test file whose cases are plain [unit -> unit] functions outside
    any Eio loop: {!run} gives a case its loop, and {!writer} gives a Keeper
    its Memory writer on the running case's switch. *)
module Memory_tool_case = struct
  let switch : Eio.Switch.t option ref = ref None

  let run case () =
    Eio_main.run (fun (_ : Eio_unix.Stdenv.base) ->
      Eio.Switch.run (fun sw ->
        switch := Some sw;
        Fun.protect ~finally:(fun () -> switch := None) case))
  ;;

  let writer ~config name =
    match !switch with
    | Some sw -> ensure_memory_writer ~sw ~config name
    | None -> failwith "Memory_tool_case.writer: the case does not run in Memory_tool_case.run"
  ;;
end

(** The rows [Masc.Audit_log] appended, read back as JSON, and the events it
    published for them. *)
module Audit_rows = struct
  type row =
    { agent_id : string
    ; action : string
    ; details : Yojson.Safe.t
    ; outcome : Masc.Audit_log.outcome
    ; trace_id : string option
    }

  let store config =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at
         (Workspace_utils.dated_store_root config)
         Dated_jsonl.Store.Root.Audit)
  ;;

  (** The name the store has under [.masc]. *)
  let store_name = Dated_jsonl.Store.Root.(relative_path Audit)

  let row_of_json json =
    let open Yojson.Safe.Util in
    let outcome = json |> member "outcome" in
    { agent_id = json |> member "agent_id" |> to_string
    ; action = json |> member "action" |> to_string
    ; details = json |> member "details"
    ; outcome =
        (match outcome |> member "status" |> to_string with
         | "success" -> Masc.Audit_log.Success
         | "deferred" -> Masc.Audit_log.Deferred
         | "failure" ->
           Masc.Audit_log.Failure (outcome |> member "reason" |> to_string)
         | status -> failwith ("Audit_rows.row_of_json: unknown status " ^ status))
    ; trace_id = json |> member "trace_id" |> to_string_option
    }
  ;;

  (** Every row, oldest first. *)
  let read config = Dated_jsonl.read_recent (store config) 10_000 |> List.map row_of_json

  let has_action action row =
    String.equal row.action (Masc.Audit_log.action_to_string action)
  ;;

  (** [with_events f] runs [f drain] with a MASC event bus installed. [drain ()]
      returns the payloads of the audit events published since the last call.
      The bus slot has no unset, so it holds this bus afterwards. *)
  let with_events f =
    let bus = Agent_core.Event_bus.create () in
    Event_bus_slots.set_masc bus;
    let subscription =
      Masc.Runtime_event_bus.subscribe
        ~capacity:1024
        ~overflow:Agent_core.Event_bus.Drop_oldest
        ~purpose:"audit_rows_test"
        ~filter:(Agent_core.Event_bus.filter_topic "masc.audit_event")
        bus
    in
    let drain () =
      Masc.Runtime_event_bus.drain subscription
      |> List.filter_map (fun (event : Agent_core.Event_bus.event) ->
        match event.payload with
        | Agent_core.Event_bus.Custom (_, payload) -> Some payload
        | _ -> None)
    in
    Fun.protect
      ~finally:(fun () -> Masc.Runtime_event_bus.unsubscribe bus subscription)
      (fun () -> f drain)
  ;;
end

(** The shutdown work of one server boot, in the server's order: read the
    inventory, take the admission fences back, then recover each operation the
    restore gave back. The server recovers them in fibers; this does one after
    another and returns their results in that order. *)
let recover_shutdowns_at_boot ~config =
  match Masc.Keeper_shutdown_store.scan_inventory ~config with
  | Error error -> [ Error (Masc.Keeper_shutdown_store.error_to_string error) ]
  | Ok inventory ->
    (match Masc.Keeper_shutdown_runtime.restore_inventory_admission ~config inventory with
     | Error detail -> [ Error detail ]
     | Ok restored ->
       List.map
         (Masc.Keeper_shutdown_runtime.recover_operation_with_corrupt_owner_fence
            ~config
            ~corrupt_owner_fences:restored.corrupt_owner_fences)
         restored.operations)
;;

(** One target's vote, out of the read that answers many. *)
let current_vote store ~reader ~voter target =
  match Masc.Board.current_votes store ~reader ~voter ~targets:[ target ] with
  | [ vote ] -> vote
  | votes ->
    Printf.ksprintf failwith "one vote target got %d answers" (List.length votes)
;;

let current_vote_for_post ~reader ~voter ~post_id =
  current_vote (Masc.Board_dispatch.backend ()) ~reader ~voter
    (Masc.Board.Reaction_post, post_id)
;;

let current_vote_for_comment ~reader ~voter ~comment_id =
  current_vote (Masc.Board_dispatch.backend ()) ~reader ~voter
    (Masc.Board.Reaction_comment, comment_id)
;;
