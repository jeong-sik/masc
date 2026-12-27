open Runtime_codex_error.Shared_json
open Result.Syntax

let parse_subscription result =
  let stage = "account/read" in
  let* fields = assoc_at stage result in
  match List.assoc_opt "requiresOpenaiAuth" fields with
  | Some (`Bool false) -> Ok Runtime_codex_config.Provider_managed
  | _ ->
    let* account = required_member stage "account" fields in
    match account with
    | `Null -> Error (Runtime_codex_error.Subscription_required "the official CLI has no active account")
    | `Assoc account_fields ->
      let* account_type = required_string stage "type" account_fields in
      (match account_type with
       | "apiKey" -> Ok Runtime_codex_config.Api_key
       | "amazonBedrock" -> Ok Runtime_codex_config.Amazon_bedrock
       | "chatgpt" ->
         let* plan_type = required_string stage "planType" account_fields in
         let* email = optional_string stage "email" account_fields in
         Ok (Runtime_codex_config.Chatgpt { plan_type; email })
       | _ -> Runtime_codex_error.protocol_error stage "unsupported account type reported by Codex")
    | _ -> Runtime_codex_error.protocol_error stage "account must be an object or null"
;;

(* thread/delete removes a persisted thread's rollout and its state rows; it
   needs no account, so no account/read is sent. An [Rpc_error] stays with its
   own id so one refusal does not stop the rest; transport or timeout failures
   stop the batch immediately instead of waiting out the remaining ids on a
   wedged child. *)
let thread_delete_protocol thread_ids io =
  let* _user_agent = Runtime_codex_wire.initialize_protocol io in
  let rec loop index acc = function
    | [] -> Ok (List.rev acc)
    | thread_id :: rest ->
      let id = 2 + index in
      let stage = "thread/delete" in
      Runtime_codex_wire.send_control_request io ~id ~method_:stage
        ~params:(`Assoc [ "threadId", `String thread_id ]);
      (match Runtime_codex_wire.await_response io ~id ~method_:stage with
       | Ok _ -> loop (index + 1) ((thread_id, Ok ()) :: acc) rest
       | Error (Runtime_codex_error.Rpc_error _ as error) ->
         loop (index + 1) ((thread_id, Error error) :: acc) rest
       | Error
           (( Runtime_codex_error.Invalid_config _
            | Runtime_codex_error.Spawn_refused _
            | Runtime_codex_error.Reasoning_effort_admission_failed _
            | Runtime_codex_error.Thread_not_isolated
            | Runtime_codex_error.Turn_input_write_failed _
            | Runtime_codex_error.Protocol_error _
            | Runtime_codex_error.Account_read_failed _
            | Runtime_codex_error.Subscription_required _
            | Runtime_codex_error.Unsupported_server_request _
            | Runtime_codex_error.Context_window_exceeded _
            | Runtime_codex_error.Turn_failed _
            | Runtime_codex_error.Stopped_by_host _
            | Runtime_codex_error.Turn_interrupted
            | Runtime_codex_error.Runtime_shutting_down
            | Runtime_codex_error.Process_exited _
            | Runtime_codex_error.Timeout _ ) as error) ->
         Error error)
  in
  loop 0 [] thread_ids
;;

let probe_protocol io =
  let* user_agent = Runtime_codex_wire.initialize_protocol io in
  Runtime_codex_wire.send_control_request
    io
    ~id:2
    ~method_:"account/read"
    ~params:(`Assoc [ "refreshToken", `Bool false ]);
  let* account = Runtime_codex_wire.await_response io ~id:2 ~method_:"account/read" in
  let* subscription = parse_subscription account in
  Ok { Runtime_codex_config.subscription; user_agent }
;;

type listed_model = {
  id : string; model : string; is_default : bool;
  supported_reasoning_efforts : string list;
  service_tiers : string list;
}

let read_model_pages io ~request_id =
  let stage = "model/list" in
  let parse_model json =
    let* fields = assoc_at stage json in
    let* id = required_string stage "id" fields in
    let* model = required_string stage "model" fields in
    let* supported_reasoning_efforts =
      match List.assoc_opt "supportedReasoningEfforts" fields with
      | Some (`List items) ->
        let* reversed = List.fold_left (fun acc item ->
          let* efforts = acc in
          let* fields = assoc_at stage item in
          let* effort = required_string stage "reasoningEffort" fields in
          if List.mem effort efforts then Runtime_codex_error.protocol_error stage "duplicate reasoning effort"
          else Ok (effort :: efforts)) (Ok []) items in
        Ok (List.rev reversed)
      | _ -> Runtime_codex_error.protocol_error stage "missing or invalid reasoning efforts"
    in
    (* Read for a step that says a speed, so a model without them refuses no
       turn. *)
    let service_tiers =
      match List.assoc_opt "serviceTiers" fields with
      | Some (`List tiers) ->
        List.filter_map
          (function
            | `Assoc tier ->
              (match List.assoc_opt "id" tier with
               | Some (`String id) -> Some id
               | Some _ | None -> None)
            | _ -> None)
          tiers
      | Some _ | None -> []
    in
    match List.assoc_opt "isDefault" fields with
    | Some (`Bool is_default) ->
      Ok {id; model; is_default; supported_reasoning_efforts; service_tiers}
    | _ -> Runtime_codex_error.protocol_error stage "invalid default marker"
  in
  let rec page request_id cursor seen rows =
    let params = ["includeHidden", `Bool true] @
      (match cursor with None -> [] | Some value -> ["cursor", `String value]) in
    Runtime_codex_wire.send_control_request io ~id:request_id ~method_:stage ~params:(`Assoc params);
    let* response = Runtime_codex_wire.await_response io ~id:request_id ~method_:stage in
    let* fields = assoc_at stage response in
    let* items = match List.assoc_opt "data" fields with
      | Some (`List items) -> Ok items | _ -> Runtime_codex_error.protocol_error stage "missing model data" in
    let* rows = List.fold_left (fun acc item ->
      let* rows = acc in let* row = parse_model item in
      if List.exists (fun existing -> existing.id = row.id || existing.model = row.model) rows
      then Runtime_codex_error.protocol_error stage "duplicate model identity" else Ok (row :: rows)) (Ok rows) items in
    match List.assoc_opt "nextCursor" fields with
    | None | Some `Null -> Ok (List.rev rows, request_id + 1)
    | Some (`String next) when next <> "" && not (List.mem next seen) ->
      page (request_id + 1) (Some next) (next :: seen) rows
    | _ -> Runtime_codex_error.protocol_error stage "invalid or repeated model cursor"
  in
  page request_id None [] []
;;

let resolve_reasoning_effort row effort =
  let accepted = List.filter_map (fun wire ->
    match Llm_provider.Reasoning_effort.of_string wire with
    | Some effort when String.equal wire (Llm_provider.Reasoning_effort.to_string effort) -> Some effort
    | Some _ | None -> None) row.supported_reasoning_efforts in
  match accepted with
  | [] -> Runtime_codex_error.protocol_error "model/list" "selected model advertises no known reasoning effort"
  | first :: rest ->
    let compare = Llm_provider.Reasoning_effort.compare in
    let below = List.filter (fun candidate -> compare candidate effort <= 0) accepted in
    let minimum a b = if compare a b <= 0 then a else b in
    let maximum a b = if compare a b >= 0 then a else b in
    Ok (match below with
      | [] -> List.fold_left minimum first rest
      | first :: rest -> List.fold_left maximum first rest)
;;

let service_tier : Runtime_speed.t -> string = function
  | Fast -> "priority"
  | Ultrafast -> "ultrafast"
;;

(* Codex drops a tier its list does not have without a word, so MASC asks only
   for one that is there. *)
let offered_speed row asked =
  List.find_opt
    (fun speed -> List.mem (service_tier speed) row.service_tiers)
    (Runtime_speed.not_above asked)
;;

type admitted =
  { effort : Llm_provider.Reasoning_effort.t option
  ; speed : Runtime_speed.t option
  }

let admit io ~model ~effort ~speed ~request_id =
  match effort, speed with
  | None, None -> Ok ({ effort = None; speed = None }, request_id)
  | Some _, (Some _ | None) | None, Some _ ->
    let* rows, next_request_id = read_model_pages io ~request_id in
    let row = List.find_opt (fun row -> String.equal row.model model) rows in
    let* effort =
      match effort, row with
      | None, (Some _ | None) -> Ok None
      | Some effort, Some row -> Result.map Option.some (resolve_reasoning_effort row effort)
      | Some _, None ->
        Runtime_codex_error.protocol_error "model/list" "selected model has no advertised reasoning metadata"
    in
    let speed = Option.bind row (fun row -> Option.bind speed (offered_speed row)) in
    Ok ({ effort; speed }, next_request_id)
;;

(* [account/rateLimits/read] after account admission: the account's usage
   windows without a thread or a turn, so an account the router no longer
   picks (because it is spent) can still say when it resets. Reset-credit
   details are a separate backend lookup this read has no use for. *)
let rate_limits_read_protocol io =
  let* _ = probe_protocol io in
  let stage = "account/rateLimits/read" in
  Runtime_codex_wire.send_control_request
    io
    ~id:3
    ~method_:stage
    ~params:(`Assoc [ "excludeResetCreditDetails", `Bool true ]);
  let* response = Runtime_codex_wire.await_response io ~id:3 ~method_:stage in
  match Runtime_provider_usage_window.decode_codex_rate_limits_read response with
  | Ok report -> Ok report
  | Error error ->
    Runtime_codex_error.protocol_error stage (Runtime_provider_usage_window.decode_error_to_string error)
;;

let subscription_probe_label = "subscription probe"

let probe_metadata ~label ~mgr ~clock ~cwd ~account config protocol =
  let result =
    let* () = Runtime_codex_process.validate_process_config config in
    let* _ = Runtime_codex_process.native_cwd cwd in
    try
      Runtime_codex_process.with_spawned_client
        ~mgr
        ~clock
        ~cwd
        ~account
        config
        protocol
    with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Idle_timeout seconds ->
      (* The probe never starts a turn. *)
      Error (Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:false))
    | Eio.Time.Timeout as exn -> raise exn
    (* A refusal before the child exists returns [Spawn_refused] from
       [with_spawned_client]; what reaches here came from a running client. *)
    | exn -> Error (Runtime_codex_error.Protocol_error { stage = "runtime boundary"; detail = Printexc.to_string exn })
  in
  (match result with
   | Ok _ -> Log.Runtime_agent.info "Codex app-server %s completed" label
   | Error error ->
     Log.Runtime_agent.warn
       "Codex app-server %s failed (kind=%s)"
       label
       (Runtime_codex_error.error_kind error));
  result
;;

let delete_threads_timeout_s = 30.0

let effective_delete_timeout_s ?timeout_s (config : Runtime_codex_config.config) =
  match timeout_s with
  | Some seconds ->
    if Float.is_finite seconds && seconds > 0.0
    then Ok seconds
    else
      Error
        (Runtime_codex_error.Invalid_config
           "delete_threads timeout_s must be positive and finite")
  | None ->
    if
      Float.is_finite config.Runtime_codex_config.admission_timeout_s
      && config.Runtime_codex_config.admission_timeout_s > 0.0
    then Ok (Float.min delete_threads_timeout_s config.Runtime_codex_config.admission_timeout_s)
    else
      Error
        (Runtime_codex_error.Invalid_config
           "admission_timeout_s must be positive and finite")
;;

let delete_threads ?timeout_s ~mgr ~clock ~cwd ~account config thread_ids =
  let* admission_timeout_s = effective_delete_timeout_s ?timeout_s config in
  match thread_ids with
  | [] -> Ok []
  | _ :: _ ->
    let delete_config = { config with Runtime_codex_config.admission_timeout_s } in
    probe_metadata ~label:"thread delete" ~mgr ~clock ~cwd ~account delete_config
      (thread_delete_protocol thread_ids)
;;

let probe_subscription ~mgr ~clock ~cwd ~account config =
  probe_metadata ~label:subscription_probe_label ~mgr ~clock ~cwd ~account config probe_protocol
;;

let read_rate_limits ~mgr ~clock ~cwd ~account config =
  probe_metadata ~label:subscription_probe_label ~mgr ~clock ~cwd ~account config rate_limits_read_protocol
;;
