type 'a context = 'a Tool_operator.context


let operator_dirname = Masc_entry.(name Operator)

let operator_dir config =
  Filename.concat (Workspace.masc_dir config) operator_dirname

let pending_confirms_path config =
  Filename.concat (operator_dir config) "pending_confirms.json"

let trace_id prefix =
  let entropy =
    Printf.sprintf "%s|%d|%.6f|%d"
      prefix (Unix.getpid ()) (Unix.gettimeofday ()) (Random.bits ())
  in
  let digest = Agent_core_sha256.hex entropy in
  prefix ^ "_" ^ String.sub digest 0 16

let normalized_actor ~context_actor = function
  | Some raw ->
      let trimmed = String.trim raw in
      if trimmed <> "" then trimmed
      else
        let trimmed = String.trim context_actor in
        if trimmed = "" || String.equal trimmed "unknown" then "unknown" else trimmed
  | None ->
      let trimmed = String.trim context_actor in
      if trimmed = "" || String.equal trimmed "unknown" then "unknown" else trimmed

type pending_confirm = Workspace_hooks.operator_pending_confirm_request = {
  confirm_token : string;
  trace_id : string;
  actor : string;
  actor_source : Workspace_hooks.operator_actor_source;
  action_type : string;
  target_type : string;
  target_id : string option;
  payload : Yojson.Safe.t;
  delegated_tool : string;
  created_at : string;
  expires_at : string option;
}

type pending_confirm_scope = {
  actor_filter : string option;
  all_entries : pending_confirm list;
  visible_entries : pending_confirm list;
  hidden_entries : pending_confirm list;
}

exception Store_error of string

let () =
  Printexc.register_printer (function
    | Store_error _ -> Some "Operator_pending_confirm.Store_error"
    | _ -> None)

let raise_store_error reason = raise (Store_error reason)

type available_action = {
  action_type : string;
  tool_name : string;
  target_type : string;
  description : string;
  confirm_required : bool;
}

type target =
  { target_type : Operator_action_constants.target_type
  ; target_id : string option
  }

let target_gate_callback
    : (Workspace.config -> target -> (unit, string) result) option Atomic.t
  =
  Atomic.make None
;;

let register_target_gate gate = Atomic.set target_gate_callback (Some gate)

let target_of_entry (entry : pending_confirm) =
  match Operator_action_constants.target_type_of_string entry.target_type with
  | Some target_type -> Ok { target_type; target_id = entry.target_id }
  | None -> Error (Printf.sprintf "invalid pending-confirm target type: %S" entry.target_type)
;;

(* The tool name each catalog action is recorded under, and how the action
   describes itself. Each function is total over the catalog: a new action
   stops the build here instead of going without a row in
   [available_actions]. The name is a label. [keeper_recover] stops a live failing lane
   and starts only after the shutdown releases admission. *)
let delegated_tool_name = function
  | Operator_action_catalog.Broadcast -> "masc_broadcast"
  | Operator_action_catalog.Task_inject -> "masc_add_task"
  | Operator_action_catalog.Keeper_message ->
    Keeper_tool_name.(to_string Keeper_delegate)
  | Operator_action_catalog.Keeper_probe -> "masc_keeper_status"
  | Operator_action_catalog.Keeper_recover -> "masc_keeper_recover"
;;

let action_description = function
  | Operator_action_catalog.Broadcast -> "Namespace-wide operator broadcast."
  | Operator_action_catalog.Task_inject ->
    "Inject a backlog task into the namespace."
  | Operator_action_catalog.Keeper_message ->
    "Send a direct operator message to a keeper."
  | Operator_action_catalog.Keeper_probe -> "Immediate keeper diagnostic snapshot."
  | Operator_action_catalog.Keeper_recover ->
    "Recover a degraded Keeper. If shutdown is pending, confirm recovery again once it finishes."
;;

let available_action_of action : available_action =
  { action_type = Operator_action_catalog.to_string action
  ; tool_name = delegated_tool_name action
  ; target_type = Operator_action_catalog.target_type_string action
  ; description = action_description action
  ; confirm_required = Operator_action_catalog.requires_confirmation action
  }
;;

let available_actions : available_action list =
  List.map available_action_of Operator_action_catalog.all
;;

let validate_pending_confirm_identity
      ~action_type
      ~target_type
      ~target_id
      ~delegated_tool
  =
  match Operator_action_catalog.of_string action_type with
  | None ->
    Error (Printf.sprintf "unsupported pending-confirm action_type: %S" action_type)
  | Some action when not (String.equal (delegated_tool_name action) delegated_tool) ->
    Error
      (Printf.sprintf
         "pending-confirm delegated_tool mismatch for %s"
         action_type)
  | Some action
    when not
           (String.equal (Operator_action_catalog.target_type_string action) target_type)
    ->
    Error
      (Printf.sprintf
         "pending-confirm target_type mismatch for %s"
         action_type)
  | Some action ->
    (match Operator_action_catalog.target_type action, target_id with
     | Operator_action_constants.Workspace, None -> Ok ()
     | Operator_action_constants.Workspace, Some _ ->
       Error "workspace pending-confirm must not carry target_id"
     | Operator_action_constants.Keeper, Some keeper_name
       when String.trim keeper_name <> "" -> Ok ()
     | Operator_action_constants.Keeper, _ ->
       Error "keeper pending-confirm requires a non-empty target_id"
     | Operator_action_constants.Goal, Some goal_id
       when String.trim goal_id <> "" -> Ok ()
     | Operator_action_constants.Goal, _ ->
       Error "goal pending-confirm requires a non-empty target_id")

let pending_confirm_common_fields (entry : pending_confirm) =
  [
    ("trace_id", `String entry.trace_id);
    ("actor", `String entry.actor);
    ("action_type", `String entry.action_type);
    ("target_type", `String entry.target_type);
    ("target_id", Json_encode.string_opt entry.target_id);
    ("payload", entry.payload);
    ("delegated_tool", `String entry.delegated_tool);
    ("created_at", `String entry.created_at);
    ("expires_at", Json_encode.string_opt entry.expires_at);
  ]

let pending_confirm_to_yojson (entry : pending_confirm) =
  `Assoc
    (("confirm_token", `String entry.confirm_token)
     :: pending_confirm_common_fields entry)

let pending_confirm_store_to_yojson (entry : pending_confirm) =
  let source =
    match entry.actor_source with
    | Workspace_hooks.Other_actor -> []
    | Workspace_hooks.Browser_admin -> [ "actor_source", `String "browser_admin" ]
  in
  `Assoc
    (("confirm_token", `String entry.confirm_token)
     :: (source @ pending_confirm_common_fields entry))

let parse_timestamp ~surface ~field value =
  match Masc_domain.parse_iso8601_opt value with
  | Some timestamp when Float.is_finite timestamp -> Ok timestamp
  | _ -> Error (Printf.sprintf "%s.%s must be an RFC3339 timestamp" surface field)

let pending_confirm_of_yojson = function
  | `Assoc fields ->
    let open Result.Syntax in
    let surface = "pending_confirm" in
    let* () =
      Json_util.reject_unknown_fields
        ~surface
        ~allowed:
          [ "confirm_token"
          ; "trace_id"
          ; "actor"
          ; "actor_source"
          ; "action_type"
          ; "target_type"
          ; "target_id"
          ; "payload"
          ; "delegated_tool"
          ; "created_at"
          ; "expires_at"
          ]
        fields
    in
    let required_string field =
      Json_util.require_field_string ~surface field fields
    in
    let required_nullable_string field =
      match List.assoc_opt field fields with
      | Some `Null -> Ok None
      | Some (`String value) -> Ok (Some value)
      | Some _ ->
        Error (Printf.sprintf "%s.%s must be a string or null" surface field)
      | None -> Error (Printf.sprintf "%s.%s is required" surface field)
    in
    let* confirm_token = required_string "confirm_token" in
    let* trace_id = required_string "trace_id" in
    let* actor = required_string "actor" in
    let* actor_source =
      match List.assoc_opt "actor_source" fields with
      | None -> Ok Workspace_hooks.Other_actor
      | Some (`String "browser_admin") -> Ok Workspace_hooks.Browser_admin
      | Some _ -> Error "pending_confirm.actor_source must be browser_admin"
    in
    let* action_type = required_string "action_type" in
    let* target_type = required_string "target_type" in
    let* target_id = required_nullable_string "target_id" in
    let* payload =
      match List.assoc_opt "payload" fields with
      | Some (`Assoc _ as payload) -> Ok payload
      | Some _ -> Error "pending_confirm.payload must be an object"
      | None -> Error "pending_confirm.payload is required"
    in
    let* delegated_tool = required_string "delegated_tool" in
    let* created_at = required_string "created_at" in
    let* expires_at = required_nullable_string "expires_at" in
    let* created_at_timestamp =
      parse_timestamp ~surface ~field:"created_at" created_at
    in
    let* () =
      match expires_at with
      | None -> Ok ()
      | Some value ->
        let* expires_at_timestamp =
          parse_timestamp ~surface ~field:"expires_at" value
        in
        if Float.compare expires_at_timestamp created_at_timestamp > 0
        then Ok ()
        else Error "pending_confirm.expires_at must be later than created_at"
    in
    let* () =
      validate_pending_confirm_identity
        ~action_type
        ~target_type
        ~target_id
        ~delegated_tool
    in
    Ok
      { confirm_token
      ; trace_id
      ; actor
      ; actor_source
      ; action_type
      ; target_type
      ; target_id
      ; payload
      ; delegated_tool
      ; created_at
      ; expires_at
      }
  | _ -> Error "pending_confirm must be a JSON object"

let decode_pending_confirm_entries entries =
  let module Confirm_token_set = Set.Make (String) in
  let rec loop index seen acc = function
    | [] -> Ok (List.rev acc)
    | json :: rest ->
      (match pending_confirm_of_yojson json with
       | Ok entry when Confirm_token_set.mem entry.confirm_token seen ->
         Error
           (Printf.sprintf
              "pending_confirms[%d] duplicates confirm_token %S"
              index
              entry.confirm_token)
       | Ok entry ->
         loop
           (index + 1)
           (Confirm_token_set.add entry.confirm_token seen)
           (entry :: acc)
           rest
       | Error msg ->
         Error
           (Printf.sprintf
              "pending_confirms[%d] decode failed: %s"
              index
              msg))
  in
  loop 0 Confirm_token_set.empty [] entries

let raw_pending_confirms_result config : (pending_confirm list, string) result =
  match Workspace_utils.read_json_doc config (pending_confirms_path config) with
  | Error error ->
    Error
      (Printf.sprintf "pending confirms read failed: %s"
         (Workspace_utils.json_doc_error_to_string error))
  | Ok None -> Ok []
  | Ok (Some (`List entries)) -> decode_pending_confirm_entries entries
  | Ok (Some _) -> Error "pending confirms decode failed: expected JSON list"

let raw_pending_confirms config : pending_confirm list =
  match raw_pending_confirms_result config with
  | Ok entries -> entries
  | Error msg -> raise_store_error msg

let pending_confirms_to_yojson entries =
  `List (List.map pending_confirm_store_to_yojson entries)

let change_observer : (base_path:string -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ -> ())

let install_change_observer observer = Atomic.set change_observer observer

let replace_change_observer_if_current ~current ~replacement =
  Atomic.compare_and_set change_observer current replacement
;;

let notify_change_observer config =
  let base_path = config.Workspace.base_path in
  let report exn =
    Log.Misc.warn "pending confirm change observer failed for %s: %s"
      base_path (Printexc.to_string exn)
  in
  match (Atomic.get change_observer) ~base_path with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (match Fs_compat.execution_context () with
     | Eio_fiber -> Eio.Fiber.check ()
     | Non_eio -> ());
    report exn
  | exception exn -> report exn
;;

let write_pending_confirms_with ~on_attempt config (entries : pending_confirm list) =
  match
    decode_pending_confirm_entries
      (List.map pending_confirm_store_to_yojson entries)
  with
  | Error _ as error -> error
  | Ok validated_entries ->
    let path = pending_confirms_path config in
    let json = pending_confirms_to_yojson validated_entries in
    (match Workspace_utils.commit_under_held_lease config path (fun () ->
       on_attempt ();
       Workspace_utils.write_json_result config path json) with
     | Ok result -> result
     | Error refusal -> Error (Workspace_utils.lease_commit_refusal_to_string refusal))

(* A write can fail after reaching the store. Wake once after an attempted
   publication, including uncertain failures, and only after the store lock
   has been released. Validation failures do not attempt a publication. *)
let with_observed_write config f =
  let attempted = ref false in
  let write entries =
    write_pending_confirms_with ~on_attempt:(fun () -> attempted := true)
      config entries
  in
  let result =
    try Ok (f write) with exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  match result with
  | Ok value ->
    if !attempted then notify_change_observer config;
    value
  | Error (exn, backtrace) ->
    if !attempted then (
      match notify_change_observer config with
      | () -> ()
      | exception (Eio.Cancel.Cancelled _ as cancelled) ->
        (match exn with
         | Eio.Cancel.Cancelled _ -> ()
         | _ -> raise cancelled));
    Printexc.raise_with_backtrace exn backtrace
;;

(* All changes, including shutdown withdrawal and expiry cleanup, serialize
   against the same backend key. Notify readers only after releasing it. *)
let with_observed_store_lock config f =
  (* A filesystem lease is bound to the current Eio fiber. A raw domain
     cannot carry the lease into commit or wait on the Eio retry clock. *)
  match config.Workspace_utils.backend, Fs_compat.execution_context () with
  | Workspace_utils.FileSystem _, Non_eio ->
    Error "a pending confirmation file change requires an Eio fiber"
  | Workspace_utils.FileSystem _, Eio_fiber
  | Workspace_utils.Memory _, (Eio_fiber | Non_eio) ->
    with_observed_write config (fun write ->
      match Workspace_utils.with_file_lock_r config (pending_confirms_path config)
              (fun () -> f write) with
      | Ok result -> result
      | Error error -> Error (Masc_domain.masc_error_to_string error))
;;

let write_pending_confirms config entries =
  with_observed_store_lock config (fun write -> write entries)
;;

let pending_confirm_expired (entry : pending_confirm) =
  match entry.expires_at with
  | Some value ->
    (match parse_timestamp ~surface:"pending_confirm" ~field:"expires_at" value with
     | Ok expires_at_timestamp ->
       Float.compare (Time_compat.now ()) expires_at_timestamp >= 0
     | Error reason -> raise_store_error reason)
  | None -> false

let read_pending_confirms_result_unlocked ~write config =
  match raw_pending_confirms_result config with
  | Error _ as error -> error
  | Ok entries ->
  let active = List.filter (fun entry -> not (pending_confirm_expired entry)) entries in
  if List.length active <> List.length entries then
    match write active with
    | Ok () -> Ok active
    | Error msg ->
      Error
        (Printf.sprintf
           "failed to persist expired pending-confirm cleanup: %s"
           msg)
  else Ok active

let read_pending_confirms_result config =
  (* An ordinary read takes no write lease. Expiry must inspect the current
     document again after acquiring it, including entries staged meanwhile. *)
  match raw_pending_confirms_result config with
  | Ok entries when List.exists pending_confirm_expired entries ->
      with_observed_store_lock config (fun write ->
        read_pending_confirms_result_unlocked ~write config)
  | (Ok _ | Error _) as result -> result
;;

let read_pending_confirms config : pending_confirm list =
  match read_pending_confirms_result config with
  | Ok entries -> entries
  | Error msg -> raise_store_error msg

let upsert_pending_confirm config entry =
  with_observed_store_lock config (fun write ->
    let open Result.Syntax in
    let* target = target_of_entry entry in
    let* target_gate =
      match Atomic.get target_gate_callback with
      | Some target_gate -> Ok target_gate
      | None -> Error "pending-confirm target gate is not registered"
    in
    let* () = target_gate config target in
    let* entries = read_pending_confirms_result_unlocked ~write config in
    let remaining =
      entries
      |> List.filter (fun existing ->
             not (String.equal existing.confirm_token entry.confirm_token))
    in
    write (entry :: remaining))

let consume_pending_confirm config (expected : pending_confirm) =
  with_observed_store_lock config (fun write ->
    let open Result.Syntax in
    let* entries = read_pending_confirms_result_unlocked ~write config in
    let same_token (current : pending_confirm) =
      String.equal current.confirm_token expected.confirm_token in
    match List.find_opt same_token entries with
    | None -> Error "pending confirmation not found or expired"
    | Some current when current <> expected ->
        Error "pending confirmation changed since review"
    | Some _ -> write (List.filter (fun entry -> not (same_token entry)) entries))
;;

let remove_pending_confirm config confirm_token =
  with_observed_store_lock config (fun write ->
    match read_pending_confirms_result_unlocked ~write config with
    | Error _ as error -> error
    | Ok entries ->
      let remaining =
        entries
        |> List.filter (fun existing ->
               not (String.equal existing.confirm_token confirm_token))
      in
      write remaining)

let remove_pending_confirms_by_typed_target config target =
  with_observed_store_lock config (fun write ->
    match raw_pending_confirms_result config with
    | Error _ as error -> error
    | Ok all ->
      let target_type =
        Operator_action_constants.target_type_to_string target.target_type
      in
      let remaining =
        List.filter
          (fun (entry : pending_confirm) ->
             not
               (String.equal entry.target_type target_type
                && entry.target_id = target.target_id))
          all
      in
      let removed = List.length all - List.length remaining in
      if removed > 0
      then write remaining |> Result.map (fun () -> removed)
      else Ok 0)

let remove_pending_confirms_by_target config ~target_type ~target_id =
  match Operator_action_constants.target_type_of_string target_type with
  | None -> Error (Printf.sprintf "invalid pending-confirm target type: %S" target_type)
  | Some target_type ->
    remove_pending_confirms_by_typed_target config { target_type; target_id }

let pending_confirm_scope_of_entries ?actor entries =
  let actor_filter =
    String_util.option_trim actor
  in
  let all_entries =
    entries
    |> List.sort (fun (a : pending_confirm) (b : pending_confirm) ->
           let timestamp entry =
             match
               parse_timestamp
                 ~surface:"pending_confirm"
                 ~field:"created_at"
                 entry.created_at
             with
             | Ok value -> value
             | Error reason -> raise_store_error reason
           in
           Float.compare (timestamp b) (timestamp a))
  in
  let visible_entries =
    match actor_filter with
    | None -> all_entries
    | Some value ->
        List.filter (fun (entry : pending_confirm) -> String.equal value entry.actor) all_entries
  in
  let hidden_entries =
    match actor_filter with
    | None -> []
    | Some value ->
        List.filter (fun (entry : pending_confirm) -> not (String.equal value entry.actor)) all_entries
  in
  { actor_filter; all_entries; visible_entries; hidden_entries }

(* Whoever may see no staged action does not have the store opened for them: a
   store that does not read raises, and its error quotes the file. *)
let pending_confirm_scope ?actor ~caller config =
  let entries =
    if Keeper_access.holds_admin ~caller then
      List.filter
        (Server_keeper_waiting_inventory.confirm_shown_to ~caller)
        (read_pending_confirms config)
    else []
  in
  pending_confirm_scope_of_entries ?actor entries

let available_action_to_yojson (entry : available_action) =
  `Assoc
    [
      ("action_type", `String entry.action_type);
      ("tool_name", `String entry.tool_name);
      ("target_type", `String entry.target_type);
      ("description", `String entry.description);
      ("confirm_required", `Bool entry.confirm_required);
    ]

let available_actions_json =
  `List (List.map available_action_to_yojson available_actions)

let pending_confirm_summary_json_of_scope scope =
  let hidden_actors =
    scope.hidden_entries
    |> List.map (fun (entry : pending_confirm) -> entry.actor)
    |> List.sort_uniq String.compare
    |> List.map (fun value -> `String value)
  in
  let confirm_required_actions =
    available_actions
    |> List.filter (fun (entry : available_action) -> entry.confirm_required)
    |> List.map available_action_to_yojson
  in
  `Assoc
    [
      ("actor_filter", Json_encode.string_opt scope.actor_filter);
      ("filter_active", `Bool (Option.is_some scope.actor_filter));
      ("visible_count", `Int (List.length scope.visible_entries));
      ("total_count", `Int (List.length scope.all_entries));
      ("hidden_count", `Int (List.length scope.hidden_entries));
      ("hidden_actors", `List hidden_actors);
      ("confirm_required_actions", `List confirm_required_actions);
    ]
