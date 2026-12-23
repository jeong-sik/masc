
open Server_utils
open Server_auth
open Server_routes_http_common

module Http = Http_server_eio
module Mcp_eio = Mcp_server_eio
module Server_activity_http = Server_activity_http
module Common = Server_routes_http_common
module Runtime = Server_routes_http_runtime

(* Runtime prompt assets intentionally stay outside [Prompt_registry]: they
   have no frontmatter contract, so the prompt editor cannot override them.
   The autonomous wake prompt takes its override from
   runtime.toml instead.  The prompt sync
   owns the runtime directory, so enumerate the binary's [*.txt] inventory
   and then read the runtime projection.  A missing file stays visible rather
   than being silently omitted; that is the useful signal after a failed sync.
*)
let validate_write_workspace ~config args =
  match Workspace.validate_expected_workspace ~config args with
  | Ok args -> Ok args
  | Error error -> Error (Workspace.expected_workspace_error_message error)

(* A Goal transition from the terminal names the workspace the operator saw.
   A board write may omit it; a Goal transition may not, so a server swapped
   on the same port after the terminal read the Goal refuses the transition
   instead of applying it to another workspace's Goal. *)
let validate_goal_workspace ~config = function
  | `Assoc fields as args when List.mem_assoc "expected_workspace" fields ->
      validate_write_workspace ~config args
  | _ -> Error "expected_workspace precondition is required"

let runtime_prompt_assets_json ~prompts_dir ~embedded_files =
  let prefix = "prompts/" in
  let prefix_length = String.length prefix in
  embedded_files
  |> List.filter_map (fun embedded_path ->
    if String.starts_with ~prefix embedded_path
       && Filename.check_suffix embedded_path ".txt"
    then
      let relative =
        String.sub embedded_path prefix_length
          (String.length embedded_path - prefix_length)
      in
      let file_path = Filename.concat prompts_dir relative in
      let value = Fs_compat.load_file_opt file_path in
      let char_count =
        match value with
        | Some text -> String.length text
        | None -> 0
      in
      Some
        (`Assoc
           [ ("path", `String relative)
           ; ("file_path", `String file_path)
           ; ("value", `String (Option.value ~default:"" value))
           ; ("file_exists", `Bool (Option.is_some value))
           ; ("char_count", `Int char_count)
           ])
    else None)
  |> List.sort (fun left right ->
    let path = function
      | `Assoc fields ->
        (match List.assoc_opt "path" fields with Some (`String value) -> value | _ -> "")
      | _ -> ""
    in
    String.compare (path left) (path right))
;;

let prompt_catalog_json () =
  let runtime_assets =
    runtime_prompt_assets_json
      ~prompts_dir:(Config_dir_resolver.prompts_dir ())
      ~embedded_files:Embedded_config.file_list
  in
  match Prompt_registry.prompts_json () with
  | `Assoc fields -> `Assoc (("runtime_assets", `List runtime_assets) :: fields)
  | json -> json
;;

let activity_result_json ~ok ~message =
  `Assoc [ ("ok", `Bool ok); ("message", `String message) ]
;;

let activity_result_json_with_data ~ok ~message ~data =
  `Assoc
    [ ("ok", `Bool ok)
    ; ("message", `String message)
    ; ("data", data)
    ]
;;

let activity_result_json_with_tool_result result =
  `Assoc
    [ "ok", `Bool (Tool_result.is_success result)
    ; "message", `String (Tool_result.message result)
    ; "result", Tool_result.to_json result
    ]
;;

type schedule_write_tool =
  | Schedule_create
  | Schedule_update
  | Schedule_lane_act_create
  | Schedule_lane_act_update

type schedule_write_schema_error =
  | Schedule_schema_not_registered of schedule_write_tool

let schedule_write_tool_name = function
  | Schedule_create -> "masc_schedule_create"
  | Schedule_update -> "masc_schedule_update"
  | Schedule_lane_act_create -> "masc_schedule_lane_act_create"
  | Schedule_lane_act_update -> "masc_schedule_lane_act_update"
;;

let schedule_write_handler = function
  | Schedule_create ->
    fun ?keeper_caller ~tool_name ~start_time ctx args ->
      Tool_schedule.handle_create ?keeper_caller ~tool_name ~start_time ctx args
  | Schedule_update ->
    fun ?keeper_caller ~tool_name ~start_time ctx args ->
      Tool_schedule.handle_update ?keeper_caller ~tool_name ~start_time ctx args
  | Schedule_lane_act_create ->
    fun ?keeper_caller ~tool_name ~start_time ctx args ->
      Tool_schedule.handle_lane_act_create ?keeper_caller ~tool_name ~start_time ctx args
  | Schedule_lane_act_update ->
    fun ?keeper_caller ~tool_name ~start_time ctx args ->
      Tool_schedule.handle_lane_act_update ?keeper_caller ~tool_name ~start_time ctx args
;;

let schedule_failure_status result =
  match Tool_result.failure_class result with
  | Some Tool_result.Policy_rejection -> `Forbidden
  | Some
      ( Tool_result.Workflow_rejection
      | Tool_result.Runtime_failure
      | Tool_result.Dependency_unavailable
      | Tool_result.Operator_cancelled )
  | None -> `Bad_request
;;

(* A create answers 201 and a replacement 200. *)
let schedule_write_success_status = function
  | Schedule_create | Schedule_lane_act_create -> `Created
  | Schedule_update | Schedule_lane_act_update -> `OK
;;

let schedule_write_schema_error_message = function
  | Schedule_schema_not_registered tool ->
    "schedule_schema_not_registered:" ^ schedule_write_tool_name tool
;;

let schedule_write_schema tool =
  let tool_name = schedule_write_tool_name tool in
  match Tool_schemas_schedule.find_definition tool_name with
  | Some definition -> Ok definition.Tool_schemas_schedule.schema.input_schema
  | None -> Error (Schedule_schema_not_registered tool)
;;

(* Who a schedule route is acting for. [with_tool_actor_auth] admits a
   request and names it; only an admitted Admin is the operator. *)
let schedule_caller ~agent_name : Tool_schedule.caller =
  match Server_auth.request_credential_standing () with
  | Server_auth.Operator_credential -> Tool_schedule.Operator_caller agent_name
  | Server_auth.Agent_credential -> Tool_schedule.Named_caller agent_name
  (* The schedule tools need CanReadState or CanBroadcast, which a Player
     does not hold, so [with_tool_actor_auth] refuses it before
     this runs. Were one admitted, it is a named caller who is not the
     operator. *)
  | Server_auth.Player_credential -> Tool_schedule.Named_caller agent_name
  | Server_auth.No_credential -> Tool_schedule.Unnamed_caller
;;

let http_keeper_caller () =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; _ } -> Keeper_access.Caller caller
  | None ->
    (match
       Runtime_account_access.keeper_access_environment (),
       Server_auth.request_credential_standing ()
     with
     | Runtime_account_access.Test_operator_access, Server_auth.Operator_credential ->
       Keeper_access.Operator_keeper_turn
     | ( ( Runtime_account_access.Test_operator_access
         | Runtime_account_access.Multi_account_zone _
         | Runtime_account_access.No_keeper_access )
       , ( Server_auth.Operator_credential
         | Server_auth.Agent_credential
         | Server_auth.Player_credential
         | Server_auth.No_credential ) ) ->
       Keeper_access.Unresolved_turn)
;;

let handle_schedule_write_request
      ~tool:schedule_tool
      ~state
      ~agent_name
      ?caller
      ?keeper_caller
      ~request
      reqd
      body_str
  =
  try
    let ( let* ) r f =
      match r with
      | Ok value -> f value
      | Error (Bad_request_detail message) ->
        respond_json_value_with_cors ~status:`Bad_request request reqd
          (activity_result_json ~ok:false ~message)
    in
    let* raw_args =
      try Ok (Yojson.Safe.from_string body_str) with
      | Yojson.Json_error message ->
        Error (Bad_request_detail ("Invalid JSON: " ^ message))
    in
    let tool_name = schedule_write_tool_name schedule_tool in
    let* schema =
      schedule_write_schema schedule_tool
      |> Result.map_error (fun error ->
        Bad_request_detail (schedule_write_schema_error_message error))
    in
    let* args =
      Tool_input_validation.validate_args
        ~schema
        ~name:tool_name
        ~args:raw_args
        ()
      |> Result.map_error (fun error ->
        Bad_request_detail (Tool_result.message error))
    in
    let caller =
      match caller with
      | Some c -> c
      | None -> schedule_caller ~agent_name
    in
    let config = (Mcp_server.workspace_scope state).Mcp_server.config in
    let start_time = Tool_timing.start () in
    let effective_caller =
      match keeper_caller with
      | Some c -> c
      | None -> http_keeper_caller ()
    in
    let* () =
      match schedule_tool with
      | Schedule_update ->
        if Tool_schedule.has_duplicate_field "keeper_name" raw_args
        then Error (Bad_request_detail "duplicate argument \"keeper_name\"")
        else if Tool_schedule.has_duplicate_field "allow_unregistered_keeper" raw_args
        then Error (Bad_request_detail "duplicate argument \"allow_unregistered_keeper\"")
        else Ok ()
      | Schedule_lane_act_create | Schedule_lane_act_update ->
        if Tool_schedule.has_duplicate_field "installation_id" raw_args
        then Error (Bad_request_detail "duplicate argument \"installation_id\"")
        else Ok ()
      | Schedule_create -> Ok ()
    in
    let keeper_refusal =
      match schedule_tool with
      | Schedule_create ->
        (match
           Keeper_tool_access.judge_tool_call
             ~config ~caller:effective_caller ~tool_name ~start_time ~args:raw_args
         with
         | Keeper_tool_access.Refused refusal -> Some refusal
         | Keeper_tool_access.Judged_keeper (_ : Keeper_id.Keeper_name.t)
         | Keeper_tool_access.Judged_timeline (_ : Keeper_tool_access.timeline_target)
         | Keeper_tool_access.No_keeper_named -> None)
      | Schedule_update | Schedule_lane_act_create | Schedule_lane_act_update -> None
    in
    match keeper_refusal with
    | Some refusal ->
      let message = Tool_result.message refusal in
      let status = schedule_failure_status refusal in
      respond_json_value_with_cors ~status request reqd
        (activity_result_json_with_data ~ok:false ~message ~data:(Tool_result.data refusal))
    | None ->
    let context : Tool_schedule.context =
      { config
      ; caller
      ; stamp_keeper_wake_result_delivery =
          (fun ~payload ->
             Schedule_payload_projection.set_keeper_wake_result_delivery
               ~payload ~channel:None)
      ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
      ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
      ; result_boundary = Tool_output.Sent_to_client
      }
    in
    let result =
      schedule_write_handler
        schedule_tool
        ~keeper_caller:effective_caller
        ~tool_name
        ~start_time
        context
        args
    in
    let ok = Tool_result.is_success result in
    let message = Tool_result.message result in
    let status =
      if ok
      then schedule_write_success_status schedule_tool
      else schedule_failure_status result
    in
    respond_json_value_with_cors ~status request reqd
      (activity_result_json_with_data ~ok ~message ~data:(Tool_result.data result))
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Server.error "activity schedule mutation failed: %s" (Printexc.to_string exn);
    respond_json_value_with_cors ~status:`Internal_server_error request reqd
      (activity_result_json ~ok:false ~message:Http_error_body.internal_server_error)
;;

type keeper_cadence_wakeup_summary =
  { requested : int
  ; signaled : int
  ; deferred_missing : int
  ; deferred_replaced : int
  ; deferred_in_flight : int
  ; deferred_awake : int
  ; deferred_inactive : int
  ; deferred_lifecycle : int
  ; deferred_lifecycle_reserved : int
  }

let empty_keeper_cadence_wakeup_summary =
  { requested = 0
  ; signaled = 0
  ; deferred_missing = 0
  ; deferred_replaced = 0
  ; deferred_in_flight = 0
  ; deferred_awake = 0
  ; deferred_inactive = 0
  ; deferred_lifecycle = 0
  ; deferred_lifecycle_reserved = 0
  }
;;

let keeper_cadence_effect_mu = Eio.Mutex.create ()

(* Which side effect a mutated param owes. The keys come from
   [Runtime_params.key] so no literal is spelled twice. *)
type param_effect =
  | Keeper_cadence
  | No_effect

let effect_of_param_key param_key =
  let is p = String.equal param_key (Runtime_params.key p) in
  if is Runtime_settings.keeper_keepalive_interval_sec then Keeper_cadence
  else No_effect
;;

let is_keeper_cadence_param param_key =
  match effect_of_param_key param_key with
  | Keeper_cadence -> true
  | No_effect -> false
;;

let wake_keepers_after_runtime_param_change
      ~base_path
      ~param_key
      ~previous_interval_s
      ~new_interval_s
  =
  if
    not (is_keeper_cadence_param param_key)
  then None
  else
    let change, wake_required =
      if new_interval_s < previous_interval_s
      then "shortened", true
      else if new_interval_s > previous_interval_s
      then "lengthened", false
      else "unchanged", false
    in
    let entries =
      if wake_required then Keeper_registry.all ~base_path () else []
    in
    let summary =
      List.fold_left
        (fun summary (entry : Keeper_registry.registry_entry) ->
           let summary = { summary with requested = summary.requested + 1 } in
           match Keeper_registry.wakeup_cadence_sleeper_exact entry with
           | Keeper_registry.Cadence_sleeper_signaled ->
             { summary with signaled = summary.signaled + 1 }
           | Keeper_registry.Cadence_sleeper_missing ->
             { summary with deferred_missing = summary.deferred_missing + 1 }
           | Keeper_registry.Cadence_sleeper_replaced ->
             { summary with deferred_replaced = summary.deferred_replaced + 1 }
           | Keeper_registry.Cadence_sleeper_in_flight ->
             { summary with
               deferred_in_flight = summary.deferred_in_flight + 1
             }
           | Keeper_registry.Cadence_sleeper_awake ->
             { summary with deferred_awake = summary.deferred_awake + 1 }
           | Keeper_registry.Cadence_sleeper_inactive _ ->
             { summary with deferred_inactive = summary.deferred_inactive + 1 }
           | Keeper_registry.Cadence_sleeper_lifecycle_denied _ ->
             { summary with
               deferred_lifecycle = summary.deferred_lifecycle + 1
             }
           | Keeper_registry.Cadence_sleeper_lifecycle_reserved _ ->
             { summary with
               deferred_lifecycle_reserved =
                 summary.deferred_lifecycle_reserved + 1
             })
        empty_keeper_cadence_wakeup_summary
        entries
    in
    let deferred = summary.requested - summary.signaled in
    if deferred > 0
    then
      Log.Keeper.warn
        "keeper cadence shortened: signaled=%d requested=%d deferred_missing=%d \
         deferred_replaced=%d deferred_in_flight=%d deferred_awake=%d \
         deferred_inactive=%d \
         deferred_lifecycle=%d deferred_lifecycle_reserved=%d"
        summary.signaled
        summary.requested
        summary.deferred_missing
        summary.deferred_replaced
        summary.deferred_in_flight
        summary.deferred_awake
        summary.deferred_inactive
        summary.deferred_lifecycle
        summary.deferred_lifecycle_reserved;
    Some
      (`Assoc
         [ "change", `String change
         ; "previous_interval_s", `Int previous_interval_s
         ; "new_interval_s", `Int new_interval_s
         ; "wake_required", `Bool wake_required
         ; "requested", `Int summary.requested
         ; "signaled", `Int summary.signaled
         ; "deferred_missing", `Int summary.deferred_missing
         ; "deferred_replaced", `Int summary.deferred_replaced
         ; "deferred_in_flight", `Int summary.deferred_in_flight
         ; "deferred_awake", `Int summary.deferred_awake
         ; "deferred_inactive", `Int summary.deferred_inactive
         ; "deferred_lifecycle", `Int summary.deferred_lifecycle
         ; ( "deferred_lifecycle_reserved"
           , `Int summary.deferred_lifecycle_reserved )
         ; "fully_signaled", `Bool (deferred = 0)
         ])
;;

let runtime_param_effect_fields
      ~base_path
      ~param_key
      (change : Runtime_params.json_change)
  =
  match effect_of_param_key param_key with
  | No_effect -> []
  | Keeper_cadence ->
    (match change.old_value, change.new_value with
    | `Int previous_interval_s, `Int new_interval_s ->
      (match
         wake_keepers_after_runtime_param_change
           ~base_path
           ~param_key
           ~previous_interval_s
           ~new_interval_s
       with
       | None -> []
       | Some summary -> [ "keeper_cadence_wakeup", summary ])
    | old_value, new_value ->
      Log.Keeper.error
        "keeper cadence mutation returned non-integer snapshots old=%s new=%s"
        (Yojson.Safe.to_string old_value)
        (Yojson.Safe.to_string new_value);
      [])
;;

let mutate_runtime_param_with_effects ~base_path ~param_key mutate =
  let mutate_and_apply_effects () =
    match mutate () with
    | Error _ as error -> error
    | Ok change ->
      Ok
        ( change
        , runtime_param_effect_fields ~base_path ~param_key change )
  in
  if is_keeper_cadence_param param_key
  then
    Eio.Mutex.use_rw
      ~protect:true
      keeper_cadence_effect_mu
      mutate_and_apply_effects
  else mutate_and_apply_effects ()
;;

let respond_board_reaction_result request reqd = function
  | Ok json -> respond_json_value_with_cors request reqd json
  | Error error ->
    respond_json_value_with_cors
      ~status:(Server_board_reaction_http.error_status error :> Httpun.Status.t)
      request
      reqd
      (Server_board_reaction_http.error_json error)
;;

let activity_http_deps : Server_activity_http.deps = { query_param; int_query_param }

let activity_events_http_json ~state request =
  Server_activity_http.events_http_json ~deps:activity_http_deps ~state request

let json_upsert_string_field name value = function
  | `Assoc fields ->
      let fields = List.filter (fun (k, _) -> k <> name) fields in
      Ok (`Assoc ((name, `String value) :: fields))
  | _non_object ->
      Error (Printf.sprintf "json_upsert_string_field: expected JSON object, got non-object for field %S" name)

let json_reject_duplicate_meta = function
  | `Assoc fields as args ->
      (match List.filter (fun (key, _) -> String.equal key "meta") fields with
       | _ :: _ :: _ -> Error "duplicate meta fields are not accepted"
       | _ -> Ok args)
  | args -> Ok args

let json_ensure_meta_source source = function
  | `Assoc fields ->
      let meta_json =
        match List.assoc_opt "meta" fields with
        | Some (`Assoc meta_fields as existing_meta) -> (
            match List.assoc_opt "source" meta_fields with
            | Some (`String current) when String.trim current <> "" -> existing_meta
            | _ -> `Assoc (("source", `String source) :: List.filter (fun (k, _) -> k <> "source") meta_fields))
        | _ -> `Assoc [ ("source", `String source) ]
      in
      let fields = ("meta", meta_json) :: List.filter (fun (k, _) -> k <> "meta") fields in
      Ok (`Assoc fields)
  | _non_object ->
      Error "json_ensure_meta_source: expected JSON object"

(* The terminal's tool routes below answer a request the same way: [run] turns
   the JSON body into a status and a response body, and every failure (a body
   that is not JSON, a refusal from [run], an exception) is answered 400 with
   its message. *)
let respond_json_tool_request ~request reqd body_str run =
  let bad_request message =
    respond_json_value_with_cors ~status:`Bad_request request reqd
      (activity_result_json ~ok:false ~message)
  in
  try
    let args =
      try Ok (Yojson.Safe.from_string body_str)
      with Yojson.Json_error msg -> Error ("Invalid JSON: " ^ msg)
    in
    match Result.bind args run with
    | Ok (status, body) -> respond_json_value_with_cors ~status request reqd body
    | Error message -> bad_request message
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> bad_request (Printexc.to_string exn)

(* A tool's answer: [success_status] when it succeeded, 400 when it did not,
   with the tool's message either way. *)
let tool_result_answer ~success_status result =
  let ok = Tool_result.is_success result in
  let status = if ok then success_status else `Bad_request in
  Ok (status, activity_result_json ~ok ~message:(Tool_result.message result))

(* A Board write on behalf of the authorised caller: the caller replaces
   [actor_field] in the arguments, whatever the body says. *)
let board_actor_write ~reader ~state ~agent_name ~tool_name ~actor_field ~success_status
    args =
  let ( let* ) = Result.bind in
  let* args =
    validate_write_workspace ~config:(Mcp_server.workspace_config state) args
  in
  let* args = json_upsert_string_field actor_field (String.trim agent_name) args in
  Board_tool.handle_tool ~reader ~result_boundary:Tool_output.Sent_to_client tool_name args
  |> tool_result_answer ~success_status

(* The route admits only an authenticated caller and runs inside its context,
   and [agent_name] is its principal's name. The credential decides the
   caller a phase row names, as for an MCP call. *)
let goal_transition_write ~state ~agent_name args =
  let config = (Mcp_server.workspace_scope state).Mcp_server.config in
  Result.bind (validate_goal_workspace ~config args) (fun args ->
    let ctx = { Workspace_types.config; agent_name } in
    let start_time = Tool_timing.start () in
    let tool_name = "masc_goal_transition" in
    let caller =
      match Server_auth_context.current () with
      | Some { Server_auth_context.caller; _ } ->
        Mcp_server_eio_caller_identity.credential_caller ~config
          ~role:caller.Auth_gate.role ~principal:caller.Auth_gate.principal
          ~credential_owner:agent_name ~agent_name
      | None -> Error "the route admitted no authenticated caller"
    in
    (match caller with
     | Ok actor -> Workspace_goals.handle_goal_transition ~actor ~tool_name ~start_time ctx args
     | Error detail -> Workspace_goals.refuse_unresolved_actor ~tool_name ~start_time detail)
    |> tool_result_answer ~success_status:`OK)

let activity_events_http_cache_mu = Stdlib.Mutex.create ()
type cached_activity_events_http = {
  base_events : Yojson.Safe.t;
  etag : string;
  encoded : Http_response_payload.prepared;
}
let activity_events_http_cache : (int, cached_activity_events_http) Hashtbl.t = Hashtbl.create 8
let activity_events_http_cache_max = 16

let respond_activity_events ~state req reqd =
  let kinds =
    let split raw =
      raw |> String.split_on_char ',' |> List.map String.trim |> List.filter (fun v -> v <> "")
    in
    let a = match query_param req "kinds" with Some r -> split r | None -> [] in
    let b = match query_param req "kind" with Some r -> split r | None -> [] in
    a @ b
  in
  let after_seq = int_query_param req "after_seq" ~default:0 |> max 0 in
  let limit = int_query_param req "limit" ~default:200 |> Server_utils.clamp ~min_v:1 ~max_v:1000 in
  if kinds = [] && after_seq = 0 then begin
    let config = Mcp_server.workspace_config state in
    let base_events =
      match Public_activity_window.kept config with
      | Some cached -> cached
      | None ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Public_activity_window.read config)
    in
    let entry =
      match
        Stdlib.Mutex.protect activity_events_http_cache_mu (fun () ->
          match Hashtbl.find_opt activity_events_http_cache limit with
          | Some cached when cached.base_events == base_events -> Some cached
          | Some _ | None -> None)
      with
      | Some cached -> cached
      | None ->
        let sliced = Server_activity_http.slice_default_events_to_limit base_events ~limit in
        let raw = Yojson.Safe.to_string sliced in
        let etag = Http.Response.weak_etag_value raw in
        let encoded = Http_response_payload.prepare raw in
        let built = { base_events; etag; encoded } in
        Stdlib.Mutex.protect activity_events_http_cache_mu (fun () ->
          if Hashtbl.length activity_events_http_cache >= activity_events_http_cache_max then
            Hashtbl.clear activity_events_http_cache;
          Hashtbl.replace activity_events_http_cache limit built);
        built
    in
    let body, enc_headers =
      Http_response_payload.select_prepared
        ~accept_encoding:(Http_response_payload.accept_encoding_fields
          (Httpun.Headers.get_multi req.headers "accept-encoding"))
        entry.encoded
    in
    Http.Response.json_lazy ~compress:false ~request:req ~etag:entry.etag
      ~extra_headers:enc_headers (fun () -> body) reqd
  end else begin
    let json = activity_events_http_json ~state req in
    Http.Response.json_value ~compress:true ~request:req json reqd
  end

let board_karma_ledger_json ~reader req =
  let agent = query_param req "agent" in
  let limit = int_query_param req "limit" ~default:500 |> clamp ~min_v:1 ~max_v:5000 in
  let events = Board_dispatch.get_karma_ledger ~reader ?agent ~limit () in
  let totals =
    Board_dispatch.get_all_karma ~reader ()
    |> List.sort (fun (_, a) (_, b) -> Int.compare b a)
  in
  `Assoc
    [
      ("events", `List (List.map Board.karma_event_to_yojson events));
      ("count", `Int (List.length events));
      ("scoring_rule", `String "up=+1,down=0");
      ( "totals",
        `List
          (List.map
             (fun (agent_name, k) ->
               `Assoc [ ("agent", `String agent_name); ("karma", `Int k) ])
             totals) );
    ]

let add_routes router =
  router
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/activity/events" (fun state req reqd ->
         respond_activity_events ~state req reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/runtime/params" (fun _state _req reqd ->
         let params = Runtime_params.registry () in
         let meta_to_json = function
           | None -> `Null
           | Some (m : Runtime_params.param_meta) ->
               `Assoc ([
                 ("description", `String m.description);
                 ("value_type", `String m.value_type);
               ]
               @ (match m.min_value with Some v -> [("min_value", v)] | None -> [])
               @ (match m.max_value with Some v -> [("max_value", v)] | None -> [])
               (* Absent rather than empty when the value is not drawn from a
                  closed set, matching how the bounds above go missing. *)
               @ (match m.choices with
                  | [] -> []
                  | choices ->
                      [("choices", `List (List.map (fun c -> `String c) choices))]))
         in
         let items =
           List.map
             (fun (key, current, default, has_override, meta) ->
               `Assoc
                 [
                   ("key", `String key);
                   ("current", current);
                   ("default", default);
                   ("has_override", `Bool has_override);
                   ("meta", meta_to_json meta);
                 ])
             params
         in
         let surfaces = Runtime_settings.surfaces_json () in
         let json =
           `Assoc
             [
               ("parameters", `List items);
               ("surfaces", surfaces);
             ]
         in
         Http.Response.json_value json reqd
       )

  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/board/karma/ledger" (fun _state req reqd ->
         Server_auth.with_board_access (fun reader _board_reader_actor ->
         Http.Response.json_value (board_karma_ledger_json ~reader req) reqd))

  |> Server_route.post (Server_route.Token_permission Masc_domain.CanVote) "/api/v1/board/reactions" (fun state actor request reqd ->
         Server_auth.with_board_access (fun reader _board_reader_actor ->
            let actor = String.trim actor in
            Http.Request.read_body_async reqd (fun body ->
              let parsed =
                match Yojson.Safe.from_string body with
                | json -> Server_board_reaction_http.toggle_request_of_json json
                | exception Yojson.Json_error message ->
                  Error (Server_board_reaction_http.malformed_json message)
              in
              let result =
                Result.bind
                  parsed
                  (Server_board_reaction_http.toggle_json ~reader ~actor)
              in
              respond_board_reaction_result request reqd result)))

  (* The four Board post/comment/vote routes below consume the auth resolver's
     actor. An ordinary bearer credential resolves to its owner; an admitted
     token-less same-origin request keeps its supplied local attribution.
     These routes do not re-read the identity headers. *)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_board_vote" }) "/api/v1/tools/masc_board_vote" (fun state agent_name request reqd ->
         Server_auth.with_board_access (fun reader _board_reader_actor ->
         Http.Request.read_body_async reqd (fun body_str ->
           respond_json_tool_request ~request reqd body_str
             (board_actor_write ~reader ~state ~agent_name ~tool_name:"masc_board_vote"
                ~actor_field:"voter" ~success_status:`OK)
         )
       ))

  |> Server_route.post (Server_route.Tool_actor { tool_name = (Tool_name.Board_name.to_string Tool_name.Board_name.Board_post) }) "/api/v1/tools/masc_board_post" (fun state agent_name request reqd ->
         Server_auth.with_board_access (fun reader _board_reader_actor ->
         Http.Request.read_body_async reqd (fun body_str ->
           let tool_name = Tool_name.Board_name.to_string Tool_name.Board_name.Board_post in
           let start_time = Tool_timing.start () in
           (* A later response failure does not replace an observed Board
              result with an unsupported claim about its publication. *)
           let observed_result = ref None in
           let respond ~status result =
             observed_result := Some result;
             respond_json_value_with_cors ~status request reqd
               (activity_result_json_with_tool_result result)
           in
           try
             let ( let* ) r f =
               match r with
               | Ok v -> f v
               | Error msg ->
                   respond ~status:`Bad_request
                     (Tool_result.make_err ~tool_name ~start_time
                        ~class_:Tool_result.Workflow_rejection
                        ~effect_disposition:Tool_result.Proven_pre_effect msg)
             in
             let* args =
               try Ok (Yojson.Safe.from_string body_str)
               with Yojson.Json_error msg -> Error ("Invalid JSON: " ^ msg)
             in
             let* args = validate_write_workspace ~config:(Mcp_server.workspace_config state) args in
             let* args = json_reject_duplicate_meta args in
             let author = String.trim agent_name in
             let* args = json_upsert_string_field "author" author args in
             let* args = json_ensure_meta_source "dashboard_board_post" args in
             let result = Board_tool.handle_tool ~reader ~result_boundary:Tool_output.Sent_to_client
                 tool_name args in
             let ok = Tool_result.is_success result in
             let status = if ok then `Created else `Bad_request in
             respond ~status result
           with
           | (Eio.Cancel.Cancelled _ | Eio.Time.Timeout | Out_of_memory
             | Stack_overflow | Sys.Break) as exn ->
             Printexc.raise_with_backtrace exn (Printexc.get_raw_backtrace ())
           | exn ->
             let result =
               match !observed_result with
               | Some result -> result
               | None ->
                 Tool_result.make_err ~tool_name ~start_time
                   ~class_:(Tool_result.classify_from_exception exn)
                   ~effect_disposition:Tool_result.Effect_outcome_unknown
                   (Printexc.to_string exn)
             in
             let status =
               if Tool_result.is_success result then `Created else `Bad_request
             in
             respond_json_value_with_cors ~status request reqd
               (activity_result_json_with_tool_result result)
         )
       ))

  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_board_comment" }) "/api/v1/tools/masc_board_comment" (fun state agent_name request reqd ->
         Server_auth.with_board_access (fun reader _board_reader_actor ->
         Http.Request.read_body_async reqd (fun body_str ->
           respond_json_tool_request ~request reqd body_str
             (board_actor_write ~reader ~state ~agent_name ~tool_name:"masc_board_comment"
                ~actor_field:"author" ~success_status:`Created)
         )
       ))

  (* Comment vote — mirrors masc_board_vote. [voter] comes from the auth
     resolver: the ordinary bearer credential's owner, or the attribution
     supplied by an admitted token-less same-origin request. *)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_board_comment_vote" }) "/api/v1/tools/masc_board_comment_vote" (fun state agent_name request reqd ->
         Server_auth.with_board_access (fun reader _board_reader_actor ->
         Http.Request.read_body_async reqd (fun body_str ->
           respond_json_tool_request ~request reqd body_str
             (board_actor_write ~reader ~state ~agent_name
                ~tool_name:"masc_board_comment_vote" ~actor_field:"voter"
                ~success_status:`OK)
         )
       ))

  (* Goal lifecycle from the terminal (#29684). The workspace tool already owns
     the transition rules ([Goal_phase.decide_transition] inside
     [handle_goal_transition]); this route supplies the authorized actor
     as the tool context. An invalid phase transition remains the tool's
     rejection to make, not the route's. *)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_goal_transition" }) "/api/v1/tools/masc_goal_transition" (fun state agent_name request reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           respond_json_tool_request ~request reqd body_str
             (goal_transition_write ~state ~agent_name)
         )
       )
  (* Schedule create/modify from the terminal. Their schemas share the same
     editable definition; update additionally requires the stable id. Actor
     auth resolves the caller; the tool records that caller as the actor and
     refuses a form field that names someone else. *)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_schedule_create" }) "/api/v1/tools/masc_schedule_create" (fun state agent_name request reqd ->
            let caller = schedule_caller ~agent_name in
            let keeper_caller = http_keeper_caller () in
            Http.Request.read_body_async reqd
              (handle_schedule_write_request ~tool:Schedule_create ~state ~agent_name
                 ~caller ~keeper_caller ~request reqd))
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_schedule_update" }) "/api/v1/tools/masc_schedule_update" (fun state agent_name request reqd ->
            let caller = schedule_caller ~agent_name in
            let keeper_caller = http_keeper_caller () in
            Http.Request.read_body_async reqd
              (handle_schedule_write_request ~tool:Schedule_update ~state ~agent_name
                 ~caller ~keeper_caller ~request reqd))
  (* The Lane action pair. On the create route an operator credential makes
     the operator the schedule's creator; a Lane action scheduled through an
     MCP or Keeper call is recorded under that caller. A replacement keeps
     the stored requester and scheduler, whoever sends it. *)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_schedule_lane_act_create" }) "/api/v1/tools/masc_schedule_lane_act_create" (fun state agent_name request reqd ->
            let caller = schedule_caller ~agent_name in
            let keeper_caller = http_keeper_caller () in
            Http.Request.read_body_async reqd
              (handle_schedule_write_request ~tool:Schedule_lane_act_create ~state ~agent_name
                 ~caller ~keeper_caller ~request reqd))
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_schedule_lane_act_update" }) "/api/v1/tools/masc_schedule_lane_act_update" (fun state agent_name request reqd ->
            let caller = schedule_caller ~agent_name in
            let keeper_caller = http_keeper_caller () in
            Http.Request.read_body_async reqd
              (handle_schedule_write_request ~tool:Schedule_lane_act_update ~state ~agent_name
                 ~caller ~keeper_caller ~request reqd))
  (* Schedule cancel from the terminal (#29684). The workspace tool owns the
     argument contract ([Tool_schedule.handle_cancel]: schedule_id, reason)
     and the store transition. The HTTP trust boundary owns the canceller:
     [schedule_caller] decides from the credential whether the caller is the
     operator, who may cancel any schedule. *)
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_schedule_cancel" }) "/api/v1/tools/masc_schedule_cancel" (fun state agent_name request reqd ->
         let caller = schedule_caller ~agent_name in
         let keeper_caller = http_keeper_caller () in
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let ( let* ) r f =
               match r with
               | Ok v -> f v
               | Error (Bad_request_detail msg) ->
                   respond_json_value_with_cors ~status:`Bad_request request reqd
                     (activity_result_json ~ok:false ~message:msg)
             in
             let* args =
               try Ok (Yojson.Safe.from_string body_str)
               with Yojson.Json_error msg ->
                 Error (Bad_request_detail ("Invalid JSON: " ^ msg))
             in
             let config = (Mcp_server.workspace_scope state).Mcp_server.config in
             let context : Tool_schedule.context =
               { config
               ; caller
               ; stamp_keeper_wake_result_delivery =
                   (fun ~payload ->
                      Schedule_payload_projection.set_keeper_wake_result_delivery
                        ~payload ~channel:None)
               ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
               ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
               ; result_boundary = Tool_output.Sent_to_client
               }
             in
             let start_time = Tool_timing.start () in
             let result =
               Tool_schedule.handle_cancel
                 ~keeper_caller ~tool_name:"masc_schedule_cancel" ~start_time context args
             in
             let ok = Tool_result.is_success result in
             let msg = Tool_result.message result in
             let status = if ok then `OK else schedule_failure_status result in
             respond_json_value_with_cors ~status request reqd
               (activity_result_json_with_data ~ok ~message:msg
                  ~data:(Tool_result.data result))
           with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
             Log.Server.error "activity schedule cancel failed: %s" (Printexc.to_string exn);
             respond_json_value_with_cors ~status:`Internal_server_error request reqd
               (activity_result_json ~ok:false ~message:Http_error_body.internal_server_error)
         )
       )

  (* Prompt Registry API *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/prompts" (fun _state _req reqd ->
         let json = prompt_catalog_json () in
         Http.Response.json_value json reqd
       )

  (* Skill catalog API: projection only. Bootstrap and runtime-config apply
     publish the workspace snapshot; this read never scans the filesystem or
     recomputes a competing catalog. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/skills" (fun state _req reqd ->
         let config = Mcp_server.workspace_config state in
         let json =
           Skill_catalog_view.to_yojson
             (Skill_catalog_view.read ~base_path:config.Workspace.base_path)
         in
         Http.Response.json_value json reqd
       )

  |> Server_route.post (Server_route.Tool { tool_name = "masc_prompt_override" }) "/api/v1/prompts" (fun state request reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           match Server_prompt_override_request.decode body_str with
           | Error error ->
             respond_json_value_with_cors ~status:`Bad_request request reqd
               (`Assoc
                  [
                    ("ok", `Bool false);
                    ( "error"
                    , `String (Server_prompt_override_request.error_message error) );
                  ])
           | Ok override_request ->
             let key = Server_prompt_override_request.key override_request in
             let result = Server_prompt_override_mutation.apply
               ~base_path:(Mcp_server.workspace_config state).base_path override_request in
             (match result with
              | Ok applied ->
                respond_json_value_with_cors request reqd
                  (`Assoc
                     [
                       ("ok", `Bool true);
                       ("message", `String applied.message);
                       ("curator_refresh", Server_prompt_override_mutation.refresh_json applied.curator_refresh);
                       ("key", `String key);
                       ( "source",
                         `String
                           (Prompt_registry.prompt_source_to_string
                              (Prompt_registry.prompt_source key)) );
                       ("effective", `String (Prompt_registry.get_prompt key));
                     ])
              | Error (Server_prompt_override_mutation.Validation message) ->
                respond_json_value_with_cors ~status:`Bad_request request reqd
                  (`Assoc [ ("ok", `Bool false); ("error", `String message) ])
              | Error (Server_prompt_override_mutation.Persistence message) ->
                Log.Pages.error "prompt override persist failed: %s" message;
                respond_json_value_with_cors ~status:`Internal_server_error
                  request
                  reqd
                  (`Assoc
                     [
                       ("ok", `Bool false);
                       ("error", `String "prompt override persistence failed");
                     ]))
         )
       )

  (* Runtime Params: set / clear *)
  |> Server_route.post (Server_route.Tool { tool_name = "masc_set_param" }) "/api/v1/runtime/params/set" (fun state request reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           match Server_runtime_param_request.decode_set body_str with
           | Error error ->
             respond_json_value_with_cors ~status:`Bad_request request reqd
               (`Assoc
                  [ ("ok", `Bool false)
                  ; ( "error"
                    , `String
                        (Server_runtime_param_request.error_message error) )
                  ])
           | Ok runtime_param_request ->
             let base_path = (Mcp_server.workspace_config state).base_path in
             let actor =
               sanitized_dashboard_actor_for_request request
               |> Option.value ~default:"dashboard"
             in
             let param_key =
               Server_runtime_param_request.set_param_key runtime_param_request
             in
             let value =
               Server_runtime_param_request.set_value runtime_param_request
             in
             (match
                mutate_runtime_param_with_effects
                  ~base_path
                  ~param_key
                  (fun () ->
                    Runtime_params.set_by_key_with_change
                      param_key
                      value
                      ~actor)
              with
              | Error msg ->
                respond_json_value_with_cors ~status:`Bad_request request reqd
                  (`Assoc [ "ok", `Bool false; "error", `String msg ])
              | Ok (change, effect_fields) ->
                (* Who changed which runtime parameter: the account observer
                   stream has shown it to Admin sessions alone. *)
                Sse.broadcast ~about:Sse_about.Operators
                  (`Assoc
                     ([ "type", `String "runtime_param_changed"
                      ; "param_key", `String param_key
                      ; "old_value", change.old_value
                      ; "new_value", change.new_value
                      ; "actor", `String actor
                      ]
                      @ effect_fields));
                respond_json_value_with_cors request reqd
                  (`Assoc
                     ([ "ok", `Bool true
                      ; ( "message"
                        , `String
                            (Printf.sprintf
                               "Set %s = %s"
                               param_key
                               (Yojson.Safe.to_string change.new_value)) )
                      ]
                      @ effect_fields)))
         )
       )

  |> Server_route.post (Server_route.Tool { tool_name = "masc_set_param" }) "/api/v1/runtime/params/clear" (fun state request reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           match Server_runtime_param_request.decode_clear body_str with
           | Error error ->
             respond_json_value_with_cors ~status:`Bad_request request reqd
               (`Assoc
                  [ ("ok", `Bool false)
                  ; ( "error"
                    , `String
                        (Server_runtime_param_request.error_message error) )
                  ])
           | Ok runtime_param_request ->
             let param_key =
               Server_runtime_param_request.clear_param_key runtime_param_request
             in
             let base_path = (Mcp_server.workspace_config state).base_path in
             let actor =
               sanitized_dashboard_actor_for_request request
               |> Option.value ~default:"dashboard"
             in
             (match
                mutate_runtime_param_with_effects
                  ~base_path
                  ~param_key
                  (fun () ->
                    Runtime_params.clear_by_key_with_change param_key ~actor)
              with
              | Error msg ->
                respond_json_value_with_cors ~status:`Bad_request request reqd
                  (`Assoc [ "ok", `Bool false; "error", `String msg ])
              | Ok (change, effect_fields) ->
                (* Who changed which runtime parameter: the account observer
                   stream has shown it to Admin sessions alone. *)
                Sse.broadcast ~about:Sse_about.Operators
                  (`Assoc
                     ([ "type", `String "runtime_param_changed"
                      ; "param_key", `String param_key
                      ; "old_value", change.old_value
                      ; "new_value", change.new_value
                      ; "actor", `String actor
                      ]
                      @ effect_fields));
                respond_json_value_with_cors request reqd
                  (`Assoc
                     ([ "ok", `Bool true
                      ; ( "message"
                        , `String
                            (Printf.sprintf "Cleared %s to default" param_key) )
                      ]
                      @ effect_fields)))
         )
       )
