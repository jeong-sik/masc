open Result.Syntax

type visibility = Shared | Operator_only | Keeper_only of string

let visibility_to_json = function
  | Shared -> `Assoc ["kind", `String "shared"]
  | Operator_only -> `Assoc ["kind", `String "operator"]
  | Keeper_only keeper -> `Assoc ["kind", `String "keeper"; "keeper", `String keeper]
let visibility_of_fields fields =
  let* () = if List.length (List.filter (fun (key, _) -> String.equal key "visibility") fields) = 1
    then Ok () else Error "missing or duplicate retained read visibility" in
  let* value = match List.assoc_opt "visibility" fields with
    | Some value -> Lane_addon_json.object_ value | None -> Error "missing retained read visibility" in
  match List.sort (fun (a, _) (b, _) -> String.compare a b) value with
  | ["kind", `String "shared"] -> Ok Shared
  | ["kind", `String "operator"] -> Ok Operator_only
  | ["keeper", `String keeper; "kind", `String "keeper"] when String.trim keeper <> "" -> Ok (Keeper_only keeper)
  | _ -> Error "invalid retained read visibility"

(* Record grants read what not everyone may read, and a worker may put what it
   reads into its rows, its state and its questions. So an installation that
   holds them is the operator's alone. Only the key is asked for, not what it
   holds: a record written under an older grammar of grants stays as private. *)
let narrow_by_records ~binding visibility = match binding with
  | `Assoc fields -> Ok (if List.mem_assoc "records" fields then Operator_only else visibility)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error "a binding must be an object"

(* Who may read what a saved record kept. A record can say "shared" and hold
   record grants, so the binding it carries narrows the visibility it states. *)
let effective_visibility fields =
  let* visibility = visibility_of_fields fields in
  match List.assoc_opt "binding" fields with
  | Some binding -> narrow_by_records ~binding visibility
  | None -> Error "missing retained binding"
let can_read access = function
  | Shared -> true
  | Operator_only -> (match access with Lane_addon_sources.Operator_configuration -> true
      | Keeper _ | Unauthenticated -> false)
  | Keeper_only owner -> (match access with
      | Lane_addon_sources.Operator_configuration -> true
      | Keeper keeper -> String.equal owner keeper | Unauthenticated -> false)
let require_read access visibility =
  if can_read access visibility then Ok () else Error "Lane instance is unavailable to this caller"
let refused refusal =
  let detail = Keeper_access.refusal_to_string refusal in
  match refusal with
  | Keeper_access.Denied (_ : Keeper_access.denial) -> Lane_addon_operation.Policy_rejected detail
  | Keeper_access.Unjudged (_ : Authz_zone.uncertain) -> Lane_addon_operation.Authorization_unread detail
let denied denial = refused (Keeper_access.Denied denial)
let judge_keeper_visibility ~caller ~scope ~keeper =
  match Keeper_id.Keeper_name.of_string keeper with
  | Error _ -> Error (denied Keeper_access.Denied_access)
  | Ok keeper_name ->
    Keeper_access.judge_named_keeper
      ~caller
      ~scope
      ~allow_unregistered_for_admin:false
      ~keeper:(Keeper_id.Keeper_name.to_string keeper_name)
    |> Result.map_error refused
let judge_operator_only_visibility ~access ~caller ~scope =
  match caller with
  (* An operator-owned Keeper retains its own Lane identity. Apply the
     Inspect/Slice boundary on replay and to downstream installations
     that inherit operator visibility. *)
  | Keeper_access.Operator_keeper_turn when can_read access Operator_only -> Ok ()
  | Keeper_access.Operator_keeper_turn
  | Keeper_access.Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Keeper_access.Unresolved_turn ->
    Error (refused (Keeper_access.refusal_without_judgment ()))
  | Keeper_access.Caller (_ : Auth_gate.authenticated)
  | Keeper_access.Slack_linked_person (_ : Authz_types.User_id.t) ->
    if not (Keeper_access.operates_in_process ~caller)
    then Error (refused (Keeper_access.refusal_without_judgment ()))
    else if Keeper_access.caller_lacks_own_keeper_pat ~caller ~scope
    then Error (denied Keeper_access.Denied_pat_lacks_own_keeper)
    else Ok ()
let require_visibility_for_caller ~access ~keeper_caller ~scope visibility =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access ->
      Lane_addon_operation.request_result (require_read access visibility)
  | Runtime_account_access.No_keeper_access ->
    Error (denied Keeper_access.Denied_access)
  | Runtime_account_access.Multi_account_zone _ ->
    (match visibility with
     | Shared -> Ok ()
     | Operator_only -> judge_operator_only_visibility ~access ~caller:keeper_caller ~scope
     | Keeper_only keeper -> judge_keeper_visibility ~caller:keeper_caller ~scope ~keeper)
type reader = { access : Lane_addon_sources.access; keeper_caller : Keeper_access.caller }
let reader_of_request (caller : Auth_gate.authenticated) =
  let access =
    if Keeper_access.is_admin_session caller then Lane_addon_sources.Operator_configuration
    else match caller.role with
      | Masc_domain.Admin | Masc_domain.Worker ->
        Lane_addon_sources.Keeper (Auth_gate.actor_of_principal caller.principal)
      | Masc_domain.Player -> Lane_addon_sources.Unauthenticated in
  { access; keeper_caller = Keeper_access.Caller caller }
let reads { access; keeper_caller } visibility =
  match access with
  | Lane_addon_sources.Operator_configuration -> true
  | Keeper _ | Unauthenticated ->
    (match keeper_caller with
     (* No Keeper bears a person's name, so comparing names would leave out
        the installations of the Keepers they own. *)
     | Keeper_access.Caller { Auth_gate.principal = Authz_types.Principal.Human _; _ }
     | Keeper_access.Slack_linked_person _ ->
       Result.is_ok
         (require_visibility_for_caller ~access ~keeper_caller
            ~scope:Keeper_access_scope.Private_read visibility)
     | Keeper_access.Caller { Auth_gate.principal = Authz_types.Principal.Service _; _ }
     | Keeper_access.Person_keeper_turn _
     | Keeper_access.Operator_keeper_turn
     | Keeper_access.Unresolved_turn -> can_read access visibility)
let visibility_covers consumer producer = match consumer, producer with
  | Operator_only, _ | _, Shared -> true
  | Keeper_only a, Keeper_only b -> String.equal a b
  | Shared, (Operator_only | Keeper_only _) | Keeper_only _, Operator_only -> false
let storage_input_allowed ~shared_storage = function
  | Keeper_only _ -> not shared_storage
  | Operator_only | Shared -> true
let storage_input_error = "shared storage conflicts with a Keeper-owned binding"
