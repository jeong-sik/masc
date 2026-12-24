(* See the interface. *)

type warning =
  | Durability_unconfirmed of string
  | Lock_release_unconfirmed of string

type outcome =
  | Committed of
      { previous : string option
      ; runtime_id : string
      ; warnings : warning list
      }
  | Unchanged of
      { runtime_id : string
      ; warnings : warning list
      }
  | Unknown_runtime of
      { previous : string option
      ; runtime_id : string
      ; choices : string list
      }
  | Not_read of
      { runtime_id : string
      ; reason : string
      }
  | Write_failed of
      { previous : string option
      ; runtime_id : string
      ; reason : string
      }

(* The file's orders, as far as the resolver answers them for this Keeper: it
   answers none for a name no Keeper has. *)
let choices ~keeper_name transaction =
  Runtime_config_file.keeper_assignment_orders transaction
  |> List.filter (fun order ->
    match Runtime.resolve_assignment_for_keeper ~keeper_name order with
    | `Lane (_ : Runtime_lane.t) -> true
    | `Missing -> false)
  |> List.sort String.compare
;;

let previous_of = function
  | Runtime_config_projection.Runtime_config_missing -> None
  | Runtime_config_projection.Runtime_config_present { assignment = Runtime_config_projection.Assignment_missing; _ } -> None
  | Runtime_config_projection.Runtime_config_present { assignment = Runtime_config_projection.Assignment_present id; _ } ->
    Some id
;;

let durability_warnings = function
  | Runtime_config_projection.Assignment_unchanged (_ : Runtime_config_projection.keeper_assignment_revision) -> []
  | Runtime_config_projection.Assignment_committed { receipt; _ } ->
    (match receipt.Runtime_config_projection.durability with
     | Runtime_config_projection.Durable -> []
     | Runtime_config_projection.Durability_unconfirmed { detail } -> [ Durability_unconfirmed detail ])
;;

let lock_warning = function
  | Runtime_config_projection.Config_lock_release_unconfirmed detail -> Lock_release_unconfirmed detail
;;

let with_lock_warnings warnings = function
  | Committed committed ->
    Committed { committed with warnings = committed.warnings @ warnings }
  | Unchanged unchanged -> Unchanged { unchanged with warnings = unchanged.warnings @ warnings }
  | (Unknown_runtime _ | Not_read _ | Write_failed _) as outcome -> outcome
;;

(* The check runs inside the lock: every writer publishes while holding it, so
   what the resolver reads here is what the commit validates against. *)
let decide ~keeper_name ~runtime_id transaction =
  let previous = previous_of (Runtime_config_file.keeper_assignment_revision transaction) in
  let choices = choices ~keeper_name transaction in
  if not (List.mem runtime_id choices)
  then Unknown_runtime { previous; runtime_id; choices }
  else (
    match Runtime_keeper_assignment.commit_keeper_assignment transaction ~runtime_id:(Some runtime_id) with
    | Error reason -> Write_failed { previous; runtime_id; reason }
    | Ok (Runtime_config_projection.Assignment_unchanged _ as write) ->
      Unchanged { runtime_id; warnings = durability_warnings write }
    | Ok (Runtime_config_projection.Assignment_committed _ as write) ->
      Committed { previous; runtime_id; warnings = durability_warnings write })
;;

let assign ~runtime_config_path ~keeper_name ~runtime_id =
  match
    Runtime_config_file.with_keeper_assignment_transaction
      ~runtime_config_path
      ~keeper_name
      (decide ~keeper_name ~runtime_id)
  with
  | Error reason -> Not_read { runtime_id; reason }
  | Ok locked ->
    with_lock_warnings (List.map lock_warning locked.Runtime_config_projection.warnings) locked.value
;;

let string_or_null = function
  | Some value -> `String value
  | None -> `Null
;;

let warning_to_yojson = function
  | Durability_unconfirmed detail ->
    `Assoc
      [ "code", `String "runtime_config_parent_sync_unconfirmed"
      ; "detail", `String detail
      ]
  | Lock_release_unconfirmed detail ->
    Runtime_config_projection.config_lock_warning_to_yojson (Runtime_config_projection.Config_lock_release_unconfirmed detail)
;;

let outcome_label = function
  | Committed _ -> "committed"
  | Unchanged _ -> "unchanged"
  | Unknown_runtime _ -> "unknown_runtime"
  | Not_read _ -> "runtime_config_not_read"
  | Write_failed _ -> "write_failed"
;;

let outcome_fields ~keeper_name outcome =
  let keeper = "keeper", `String keeper_name in
  let error = "error", `String (outcome_label outcome) in
  let warnings_field warnings = "warnings", `List (List.map warning_to_yojson warnings) in
  match outcome with
  | Committed { previous; runtime_id; warnings } ->
    [ keeper
    ; "previous", string_or_null previous
    ; "runtime_id", `String runtime_id
    ; "applied", `Bool true
    ; warnings_field warnings
    ]
  | Unchanged { runtime_id; warnings } ->
    [ keeper
    ; "previous", `String runtime_id
    ; "runtime_id", `String runtime_id
    ; "applied", `Bool false
    ; warnings_field warnings
    ]
  | Unknown_runtime { previous; runtime_id; choices } ->
    [ keeper
    ; "previous", string_or_null previous
    ; "runtime_id", `String runtime_id
    ; error
    ; "choices", `List (List.map (fun id -> `String id) choices)
    ]
  | Not_read { runtime_id; reason } ->
    [ keeper; "runtime_id", `String runtime_id; error; "reason", `String reason ]
  | Write_failed { previous; runtime_id; reason } ->
    [ keeper
    ; "previous", string_or_null previous
    ; "runtime_id", `String runtime_id
    ; error
    ; "reason", `String reason
    ]
;;

(* The row records an answer that was already given; a failure to write it
   must not turn a committed assignment into an error the caller would retry. *)
let audit ~config ~agent_name ~keeper_name outcome =
  let audit_outcome =
    match outcome with
    | Committed _ | Unchanged _ -> Audit_log.Success
    | Unknown_runtime _ | Not_read _ | Write_failed _ ->
      Audit_log.Failure (outcome_label outcome)
  in
  try
    Audit_log.log_action
      config
      ~agent_id:agent_name
      ~action:Audit_log.RuntimeConfigWrite
      ~details:
        (`Assoc
            (("operation", `String "keeper_runtime_assign")
             :: ("outcome", `String (outcome_label outcome))
             :: outcome_fields ~keeper_name outcome))
      ~outcome:audit_outcome
      ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Keeper.warn
      "keeper_runtime_assign audit row for %s failed: %s"
      keeper_name
      (Printexc.to_string exn)
;;

let refuse ~effect_disposition ~class_ fields =
  Keeper_types_profile.tool_result_error_data ~effect_disposition ~class_ (`Assoc fields)
;;

let result_of ~keeper_name outcome =
  let fields = outcome_fields ~keeper_name outcome in
  match outcome with
  | Committed _ | Unchanged _ -> Keeper_types_profile.tool_result_ok_data (`Assoc fields)
  | Unknown_runtime _ ->
    refuse
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~class_:Tool_result.Policy_rejection
      fields
  | Not_read _ ->
    refuse
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~class_:Tool_result.Runtime_failure
      fields
  | Write_failed _ ->
    refuse
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      ~class_:Tool_result.Runtime_failure
      fields
;;

let handle ~judged_keeper ~(config : Workspace.config) ~agent_name args =
  let runtime_id =
    match Tool_args.get_string_opt args "runtime_id" with
    | None -> None
    | Some raw ->
      (match String.trim raw with
       | "" -> None
       | trimmed -> Some trimmed)
  in
  match judged_keeper, runtime_id with
  | None, _ ->
    refuse
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~class_:Tool_result.Policy_rejection
      [ "error", `String "name must name an operator Keeper" ]
  | Some _, None ->
    refuse
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~class_:Tool_result.Policy_rejection
      [ "error", `String "runtime_id is required" ]
  | Some keeper, Some runtime_id ->
    let keeper_name = Keeper_id.Keeper_name.to_string keeper in
    let outcome =
      assign
        ~runtime_config_path:
          (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:config.base_path)
        ~keeper_name
        ~runtime_id
    in
    audit ~config ~agent_name ~keeper_name outcome;
    result_of ~keeper_name outcome
;;
