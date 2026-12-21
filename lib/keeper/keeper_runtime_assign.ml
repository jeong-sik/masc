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
  | Runtime_unavailable of
      { previous : string option
      ; runtime_id : string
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

let takes ~keeper_name id =
  match Runtime.resolve_assignment_for_keeper ~keeper_name id with
  | `Lane (_ : Runtime_lane.t) -> true
  | `Unavailable _ | `Missing -> false
;;

(* Runtime ids and lane ids are both assignment targets; the resolver says
   which of them this Keeper may take, so a person's runtime never shows up
   for an operator Keeper. *)
let choices ~keeper_name =
  Runtime.get_runtime_ids () @ List.map Runtime_lane.id (Runtime.lanes ())
  |> List.sort_uniq String.compare
  |> List.filter (takes ~keeper_name)
;;

let previous_of = function
  | Runtime.Runtime_config_missing -> None
  | Runtime.Runtime_config_present { assignment = Runtime.Assignment_missing; _ } -> None
  | Runtime.Runtime_config_present { assignment = Runtime.Assignment_present id; _ } ->
    Some id
;;

let durability_warnings = function
  | Runtime.Assignment_unchanged (_ : Runtime.keeper_assignment_revision) -> []
  | Runtime.Assignment_committed { receipt; _ } ->
    (match receipt.Runtime.durability with
     | Runtime.Durable -> []
     | Runtime.Durability_unconfirmed { detail } -> [ Durability_unconfirmed detail ])
;;

let lock_warning = function
  | Runtime.Config_lock_release_unconfirmed detail -> Lock_release_unconfirmed detail
;;

let with_lock_warnings warnings = function
  | Committed committed ->
    Committed { committed with warnings = committed.warnings @ warnings }
  | Unchanged unchanged -> Unchanged { unchanged with warnings = unchanged.warnings @ warnings }
  | (Unknown_runtime _ | Runtime_unavailable _ | Not_read _ | Write_failed _) as outcome ->
    outcome
;;

(* The check runs inside the lock: every writer publishes while holding it, so
   what the resolver reads here is what the commit validates against. *)
let decide ~keeper_name ~runtime_id transaction =
  let previous = previous_of (Runtime.keeper_assignment_revision transaction) in
  match Runtime.resolve_assignment_for_keeper ~keeper_name runtime_id with
  | `Unavailable _ -> Runtime_unavailable { previous; runtime_id }
  | `Missing -> Unknown_runtime { previous; runtime_id; choices = choices ~keeper_name }
  | `Lane (_ : Runtime_lane.t) ->
    (match Runtime.commit_keeper_assignment transaction ~runtime_id:(Some runtime_id) with
     | Error reason -> Write_failed { previous; runtime_id; reason }
     | Ok (Runtime.Assignment_unchanged _ as write) ->
       Unchanged { runtime_id; warnings = durability_warnings write }
     | Ok (Runtime.Assignment_committed _ as write) ->
       Committed { previous; runtime_id; warnings = durability_warnings write })
;;

let assign ~runtime_config_path ~keeper_name ~runtime_id =
  match
    Runtime.with_keeper_assignment_transaction
      ~runtime_config_path
      ~keeper_name
      (decide ~keeper_name ~runtime_id)
  with
  | Error reason -> Not_read { runtime_id; reason }
  | Ok locked ->
    with_lock_warnings (List.map lock_warning locked.Runtime.warnings) locked.value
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
    Runtime.config_lock_warning_to_yojson (Runtime.Config_lock_release_unconfirmed detail)
;;

let outcome_label = function
  | Committed _ -> "committed"
  | Unchanged _ -> "unchanged"
  | Unknown_runtime _ -> "unknown_runtime"
  | Runtime_unavailable _ -> "runtime_unavailable"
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
  | Runtime_unavailable { previous; runtime_id } ->
    [ keeper; "previous", string_or_null previous; "runtime_id", `String runtime_id; error ]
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
    | Unknown_runtime _ | Runtime_unavailable _ | Not_read _ | Write_failed _ ->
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
  | Unknown_runtime _ | Runtime_unavailable _ ->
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
