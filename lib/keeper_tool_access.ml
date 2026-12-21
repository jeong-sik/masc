(* See the interface. *)

type timeline_target =
  | Timeline_keeper of Keeper_id.Keeper_name.t
  | Timeline_agent of string

type names_keeper_decision =
  | No_keeper_named
  | Judged_keeper of Keeper_id.Keeper_name.t
  | Judged_timeline of timeline_target
  | Refused of Tool_result.result

let policy_refusal ~tool_name ~start_time message =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~start_time
    message
;;

let validation_refusal ~tool_name ~start_time message =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~start_time
    message
;;

let runtime_refusal ~tool_name ~start_time message =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Runtime_failure
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~start_time
    message
;;

type field_lookup =
  | Absent
  | Present of Yojson.Safe.t
  | Duplicate

let lookup_unique_field key = function
  | `Assoc fields ->
    let rec scan found = function
      | [] -> found
      | (k, v) :: rest ->
        if String.equal k key
        then (
          match found with
          | Absent -> scan (Present v) rest
          | Present _ | Duplicate -> Duplicate)
        else scan found rest
    in
    scan Absent fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Absent
;;

let assoc_bool_true key args =
  match lookup_unique_field key args with
  | Present (`Bool true) -> true
  | Present (`Bool false)
  | Present (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
  | Absent
  | Duplicate -> false
;;

let with_judged_keeper_arg ~argument ~keeper_name args =
  let value = `String (Keeper_id.Keeper_name.to_string keeper_name) in
  match args with
  | `Assoc fields ->
    let rec replace acc found = function
      | [] -> `Assoc (List.rev acc)
      | (k, v) :: rest ->
        if String.equal k argument
        then
          if found
          then replace acc true rest
          else replace ((k, value) :: acc) true rest
        else replace ((k, v) :: acc) found rest
    in
    replace [] false fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> args
;;

let judge_timeline ~config ~caller ~tool_name ~start_time ~argument ~args =
  match lookup_unique_field argument args with
  | Duplicate ->
    Refused
      (validation_refusal
         ~tool_name
         ~start_time
         (Printf.sprintf "duplicate argument %S" argument))
  | Absent -> No_keeper_named
  | Present (`String raw) ->
    (match Keeper_id.Keeper_name.of_string raw with
     | Error (_ : string) ->
       (* Uncanonical names (whitespace, uppercase, path segments) are not
          Keeper names; pass through as an ordinary agent with no Keeper chat. *)
       Judged_timeline (Timeline_agent raw)
     | Ok keeper_name ->
       let k_str = Keeper_id.Keeper_name.to_string keeper_name in
       (match Keeper_meta_store.read_meta_presence config k_str with
        | Error detail ->
          Refused
            (runtime_refusal
               ~tool_name
               ~start_time
               (Printf.sprintf "keeper metadata read failed for %S: %s" k_str detail))
        | Ok Keeper_meta_store.Meta_absent -> Judged_timeline (Timeline_agent raw)
        | Ok (Keeper_meta_store.Meta_present _ | Keeper_meta_store.Meta_not_current _) ->
          if Keeper_access.check_in_process
               ~caller
               ~scope:Keeper_access_scope.Private_read
               ~keeper:k_str
          then Judged_timeline (Timeline_keeper keeper_name)
          else Refused (policy_refusal ~tool_name ~start_time "caller is not authorized for this Keeper")))
  | Present (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    No_keeper_named
;;

(* [masc_keeper_up] is not here: its argument parser refuses a name the
   authorization log does not register, so an admission here led to no write.
   A new operator Keeper is registered by the lifecycle [up] route or the
   dashboard's Keeper creation, which then write its definition. *)
let allow_unregistered_for_admin ~tool_name ~args =
  String.equal tool_name "masc_schedule_create"
  && assoc_bool_true "allow_unregistered_keeper" args
;;

let has_duplicate_unregistered_flag ~tool_name ~args =
  if String.equal tool_name "masc_schedule_create"
  then (
    match lookup_unique_field "allow_unregistered_keeper" args with
    | Duplicate -> true
    | Absent | Present _ -> false)
  else false
;;

let judge_tool_call ~config ~caller ~tool_name ~start_time ~args =
  match Tool_catalog.keeper_column tool_name with
  | None
  | Some
      ( Keeper_access_scope.No_keeper
      | Keeper_access_scope.Own_keepers
      | Keeper_access_scope.Resolves_keeper
      | Keeper_access_scope.Carries_keepers ) -> No_keeper_named
  | Some (Keeper_access_scope.Names_keeper { argument; scope }) ->
    if String.equal tool_name "masc_agent_timeline"
    then judge_timeline ~config ~caller ~tool_name ~start_time ~argument ~args
    else if has_duplicate_unregistered_flag ~tool_name ~args
    then
      Refused
        (validation_refusal
           ~tool_name
           ~start_time
           "duplicate argument \"allow_unregistered_keeper\"")
    else (
      match lookup_unique_field argument args with
      | Duplicate ->
        Refused
          (validation_refusal
             ~tool_name
             ~start_time
             (Printf.sprintf "duplicate argument %S" argument))
      | Absent | Present `Null -> No_keeper_named
      | Present (`String raw) ->
        (match Keeper_id.Keeper_name.of_string raw with
         | Error detail ->
           Refused
             (validation_refusal
                ~tool_name
                ~start_time
                (Printf.sprintf "invalid keeper name %S: %s" raw detail))
         | Ok keeper_name ->
           let k_str = Keeper_id.Keeper_name.to_string keeper_name in
           (match
              Keeper_access.judge_named_keeper
                ~caller
                ~scope
                ~allow_unregistered_for_admin:(allow_unregistered_for_admin ~tool_name ~args)
                ~keeper:k_str
            with
            | Keeper_access.Allowed -> Judged_keeper keeper_name
            | Keeper_access.Denied_access ->
              Refused
                (policy_refusal
                   ~tool_name
                   ~start_time
                   "caller is not authorized for this Keeper")
            | Keeper_access.Denied_pat_lacks_own_keeper ->
              Refused
                (policy_refusal
                   ~tool_name
                   ~start_time
                   (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper))))
      | Present (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
        Refused
          (validation_refusal
             ~tool_name
             ~start_time
             (Printf.sprintf "argument %S must be a keeper name string" argument)))
;;
