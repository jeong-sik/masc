open Alcotest
open Masc

(* Fixture tick for create and modify: the runner's floor tick, below every
   interval these fixtures declare, so the runner-tick check never refuses one
   of them. *)
let runner_tick_sec = 1.0

(* A snapshot alone does not make a keeper readable. [read_effective_meta]
   merges the snapshot with the keeper's declared profile, and since #32078 a
   keeper with no declared sandbox_profile has no effective meta at all --
   [effective_meta_of_profile_defaults] returns an error rather than assuming
   one. The wake-target check reads through that path, so a registration
   without the TOML registers a keeper the scheduler cannot see. *)
let register_wake_target config keeper_name =
  let profile_path =
    Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path:config.Workspace.base_path
      keeper_name
  in
  Fs_compat.mkdir_p (Filename.dirname profile_path);
  Out_channel.with_open_text profile_path (fun channel ->
    Printf.fprintf
      channel
      "[keeper]\ninstructions = \"schedule wiring test target\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n");
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String ("trace-" ^ keeper_name)
        ])
  with
  | Error msg -> fail ("keeper meta parse failed: " ^ msg)
  | Ok meta ->
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error detail -> fail ("keeper meta write failed: " ^ detail))
;;

let with_config ?(strict_executor = false) f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let path = Filename.temp_dir "schedule_tool_wiring_test" "" in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree path);
  let config = Workspace.default_config path in
  ignore (Workspace.init config ~agent_name:(Some "schedule-test"));
  Workspace_metric_hooks.install ();
  Atomic.set Workspace_hooks.schedule_wake_target_registered_fn (fun config keeper_name ->
    match Keeper_meta_store.read_effective_meta config keeper_name with
    | Ok (Some _) -> Ok true
    | Ok None -> Ok false
    | Error detail -> Error detail);
  register_wake_target config "schedule-keeper";
  if strict_executor then
    Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
      (fun () ->
         let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
         Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool) (fun () -> f config))
  else f config
;;

let human id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Human_operator; display_name = None }
;;

let automated id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Automated_actor; display_name = None }
;;

let keeper_wake_payload message =
  `Assoc
    [ "kind", `String Schedule_supported_kinds.keeper_wake
    ; ( "body"
      , `Assoc
          [ "keeper_name", `String "schedule-keeper"
          ; "message", `String message
          ] )
    ]
;;

let schedule_definition action =
  match
    List.find_opt
      (fun (definition : Tool_schemas_schedule.definition) ->
         definition.action = action)
      Tool_schemas_schedule.definitions
  with
  | Some definition -> definition
  | None -> fail "schedule definition missing"
;;

let schedule_tool_name action =
  let schema : Masc_domain.tool_schema = (schedule_definition action).schema in
  schema.name
;;

let schedule_ctx
      ?continuation_channel
      ?(caller = Tool_schedule.Named_caller "scheduler-agent")
      ?(result_boundary = Tool_output.Sent_to_client)
      config
  : Tool_schedule.context
  =
  { config
  ; caller
  ; stamp_keeper_wake_result_delivery =
      (fun ~payload ->
         Schedule_payload_projection.set_keeper_wake_result_delivery
           ~payload
           ~channel:continuation_channel)
  ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
  ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
  ; result_boundary
  }
;;

let dispatch_exn
      ?continuation_channel
      ?caller
      ?(keeper_caller = Keeper_access.Operator_keeper_turn)
      config
      action
      args
  =
  let name = schedule_tool_name action in
  match
    Tool_schedule.dispatch
      ~keeper_caller
      (schedule_ctx ?continuation_channel ?caller config)
      ~name
      ~args
  with
  | Some result -> result
  | None -> fail ("schedule dispatch returned None: " ^ name)
;;

(* Creation reads the dispatch clock and refuses a due time behind it, so a
   schedule created through the tool is due in 2100 (2100-01-01T00:00:00Z).
   Tests that drive the runner create through the service, where [now] is an
   argument. *)
let future_due_at = 4_102_444_800.0

let create_args
      ?schedule_id
      ?recurrence_kind
      ?(allow_unregistered_keeper = false)
      ?(message = "scheduled keeper wake")
      ()
  =
  `Assoc
    ([ "due_at_unix", `Float future_due_at
     ; "keeper_name", `String "schedule-keeper"
     ; "message", `String message
     ]
     @ (if allow_unregistered_keeper
        then [ "allow_unregistered_keeper", `Bool true ]
        else [])
     @ (match recurrence_kind with
        | None -> []
        | Some value -> [ "recurrence_kind", `String value ])
     @
     match schedule_id with
     | None -> []
     | Some value -> [ "schedule_id", `String value ])
;;

(* The typed refusal a result carries, decoded through its owner so a test
   compares variants rather than the wire spelling. *)
let refusal_kind result =
  let open Yojson.Safe.Util in
  match Tool_result.data result |> member "error_kind" with
  | `String wire ->
    (match Schedule_contract_values.refusal_kind_of_string wire with
     | Ok kind -> Some kind
     | Error error -> fail (Schedule_contract_values.decode_error_to_string error))
  | _ -> None
;;

let check_refusal label expected result =
  check bool (label ^ ": refused") false (Tool_result.is_success result);
  match refusal_kind result with
  | Some kind when kind = expected -> ()
  | Some kind ->
    failf "%s: error_kind %s, expected %s" label
      (Schedule_contract_values.refusal_kind_to_string kind)
      (Schedule_contract_values.refusal_kind_to_string expected)
  | None ->
    failf "%s: no error_kind, expected %s (message: %s)" label
      (Schedule_contract_values.refusal_kind_to_string expected)
      (Tool_result.message result)
;;

let create_service_exn config ~schedule_id ~due_at ~payload ?recurrence ?expires_at () =
  match
    Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id ~requested_at:100.0
      ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent")
      ~due_at ~payload ~source:Schedule_domain.Operator_request ?recurrence ?expires_at ()
  with
  | Ok request -> request
  | Error err -> fail (Schedule_service.service_error_to_string err)
;;

let wake_args ?(extra = []) () =
  `Assoc
    ([ "keeper_name", `String "schedule-keeper"; "message", `String "wake" ] @ extra)
;;

let stored_schedule config schedule_id =
  match
    List.find_opt
      (fun (request : Schedule_domain.schedule_request) ->
         String.equal request.schedule_id schedule_id)
      (Schedule_store.read_state config).schedules
  with
  | Some request -> request
  | None -> failf "schedule %s is not stored" schedule_id
;;
