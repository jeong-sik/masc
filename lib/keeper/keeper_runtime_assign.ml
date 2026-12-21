(* See the interface. *)

type outcome =
  | Committed of
      { previous : string option
      ; runtime_id : string
      }
  | Unchanged of { runtime_id : string }
  | Unknown_runtime of
      { runtime_id : string
      ; choices : string list
      }
  | Runtime_unavailable of { runtime_id : string }
  | Write_failed of
      { runtime_id : string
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

let write ~runtime_config_path ~keeper_name ~runtime_id =
  match
    Runtime.with_keeper_assignment_transaction
      ~runtime_config_path
      ~keeper_name
      (fun transaction ->
         let previous = previous_of (Runtime.keeper_assignment_revision transaction) in
         match
           Runtime.commit_keeper_assignment transaction ~runtime_id:(Some runtime_id)
         with
         | Error reason -> Write_failed { runtime_id; reason }
         | Ok (Runtime.Assignment_unchanged (_ : Runtime.keeper_assignment_revision)) ->
           Unchanged { runtime_id }
         | Ok (Runtime.Assignment_committed _) -> Committed { previous; runtime_id })
  with
  | Error reason -> Write_failed { runtime_id; reason }
  | Ok locked -> locked.Runtime.value
;;

let assign ~runtime_config_path ~keeper_name ~runtime_id =
  match Runtime.resolve_assignment_for_keeper ~keeper_name runtime_id with
  | `Lane (_ : Runtime_lane.t) -> write ~runtime_config_path ~keeper_name ~runtime_id
  | `Unavailable _ -> Runtime_unavailable { runtime_id }
  | `Missing -> Unknown_runtime { runtime_id; choices = choices ~keeper_name }
;;

let string_or_null = function
  | Some value -> `String value
  | None -> `Null
;;

let outcome_label = function
  | Committed _ -> "committed"
  | Unchanged _ -> "unchanged"
  | Unknown_runtime _ -> "unknown_runtime"
  | Runtime_unavailable _ -> "runtime_unavailable"
  | Write_failed _ -> "write_failed"
;;

let outcome_fields ~keeper_name outcome =
  let keeper = "keeper", `String keeper_name in
  let error = "error", `String (outcome_label outcome) in
  match outcome with
  | Committed { previous; runtime_id } ->
    [ keeper
    ; "previous", string_or_null previous
    ; "runtime_id", `String runtime_id
    ; "applied", `Bool true
    ]
  | Unchanged { runtime_id } ->
    [ keeper
    ; "previous", `String runtime_id
    ; "runtime_id", `String runtime_id
    ; "applied", `Bool false
    ]
  | Unknown_runtime { runtime_id; choices } ->
    [ keeper
    ; "runtime_id", `String runtime_id
    ; error
    ; "choices", `List (List.map (fun id -> `String id) choices)
    ]
  | Runtime_unavailable { runtime_id } ->
    [ keeper; "runtime_id", `String runtime_id; error ]
  | Write_failed { runtime_id; reason } ->
    [ keeper; "runtime_id", `String runtime_id; error; "reason", `String reason ]
;;

let audit ~config ~agent_name ~keeper_name outcome =
  let audit_outcome =
    match outcome with
    | Committed _ | Unchanged _ -> Audit_log.Success
    | Unknown_runtime _ | Runtime_unavailable _ | Write_failed _ ->
      Audit_log.Failure (outcome_label outcome)
  in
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
