(* See the interface. *)

open Authz_types
open Authz_records
module D = Authz_decision
module Ks = Authz_keeper_state
module Rs = Authz_runtime_state
module Ps = Authz_principal_state

open Result.Syntax
let requested = Effect_request.make Effect.Invoke_model [ Effect.Use_tool ]

type refusal =
  | Not_bootstrapped
  | Keeper_not_made of Keeper_id.t
  | No_authorized_runtime of Keeper_id.t
  | Denied of D.deny_reason

let refusal_to_string = function
  | Not_bootstrapped -> "the authorization log was never bootstrapped"
  | Keeper_not_made id -> Printf.sprintf "no record made the Keeper %s" (Keeper_id.to_string id)
  | No_authorized_runtime id ->
    Printf.sprintf "the owner gave the Keeper %s no Runtime" (Keeper_id.to_string id)
  | Denied reason -> "denied: " ^ D.deny_reason_to_string reason
;;

type turn =
  { keeper_id : Keeper_id.t
  ; owner : User_id.t
  ; runtime_id : Runtime_id.t
  ; runtime_owner : User_id.t
  ; provider_account_id : Provider_account_id.t
  ; channel : Channel.t
  ; allowance : D.allowance
  }

let found_or_absent = function
  | Some value -> D.Found value
  | None -> D.Absent
;;

let principal_status (state : Authz_state.t) = function
  | Principal.Human user_id ->
    Ps.find state.principals user_id
    |> Option.map (fun (principal : Ps.principal) ->
      match principal.Ps.status with
      | Ps.Active -> Principal_status.Active
      | Ps.Disabled -> Principal_status.Disabled)
    |> found_or_absent
  | Principal.Service (_ : Service_id.t) -> D.Absent
;;

let membership (state : Authz_state.t) principal workspace_id =
  match principal with
  | Principal.Human user_id ->
    (match Ps.find_membership state.principals user_id with
     | Some membership when Workspace_id.equal membership.Ps.workspace_id workspace_id ->
       D.Found Membership_status.Active
     | Some (_ : Ps.membership) | None -> D.Absent)
  | Principal.Service (_ : Service_id.t) -> D.Absent
;;

let runtime_row (state : Authz_state.t) runtime_id =
  Rs.find state.runtimes runtime_id
  |> Option.map (fun (runtime : Rs.runtime) ->
    { Runtime_row.id = runtime_id
    ; owner = Principal.Human runtime.Rs.owner
    ; provider_account = runtime.Rs.provider_account_id
    ; status = Resource_status.Active
    })
  |> found_or_absent
;;

let provider_account (state : Authz_state.t) account_id =
  found_or_absent (Authz_state.provider_account_status state account_id)
;;

(* The Self grant when [principal] owns [runtime_id], or the principal's latest
   delegated grant (preferring [Active], otherwise the latest closed record so
   [Authz_decision] reports [Grant_revoked] / [Grant_purged]). *)
let grant_of (state : Authz_state.t) principal runtime_id =
  match principal, Rs.find state.runtimes runtime_id with
  | Principal.Human user_id, Some runtime ->
    if User_id.equal user_id runtime.Rs.owner
    then
      D.Found
        { Runtime_grant.id = runtime.Rs.self_grant
        ; runtime_id
        ; grantee = principal
        ; allowed_effects = runtime.Rs.self_effects
        ; status = Grant_status.Active
        ; kind = Runtime_grant.Self
        }
    else
      found_or_absent
        (Authz_runtime_grant_state.find_for state.runtime_grants ~grantee:principal ~runtime_id)
  | Principal.Human (_ : User_id.t), None | Principal.Service (_ : Service_id.t), (None | Some _)
    -> D.Absent
;;

(* The permission set of [principal], with its scope, while their stored role is Member
   (RFC a-person-is-narrowed-inside-their-role 2.2 and 2.3). An Admin holding a
   dormant set, a Player, a service, and an unattached Member are unnarrowed. *)
let initiator_permission_set (state : Authz_state.t) = function
  | Principal.Service (_ : Service_id.t) -> D.Found None
  | Principal.Human user_id ->
    if Ps.has_admin_assignment state.principals user_id
       || Ps.has_player_assignment state.principals user_id
    then D.Found None
    else (
      match Authz_permission_set_state.held_by state.permission_sets user_id with
      | None -> D.Found None
      | Some permission_set_id ->
        (match Authz_permission_set_state.find state.permission_sets permission_set_id with
         | Some { Authz_permission_set_state.definition; created_at_ms = _; revised_at_ms = _ } ->
           D.Found
             (Some
                ( permission_set_id
                , Authz_permission_set_event.authorization_scope definition.scope ))
         | None -> D.Unreadable))
;;

let facts (state : Authz_state.t) ~(keeper : Ks.keeper) ~now =
  let owner = Principal.Human keeper.Ks.owner in
  { D.now
  ; principal = principal_status state
  ; auth_binding =
      (fun principal ->
        if Principal.equal principal owner then D.Found Auth_binding_status.Active else D.Absent)
  ; membership = membership state
  ; delegate_policy =
      (fun ~initiator ~executor ->
        if Principal.equal initiator owner && Principal.equal executor owner
        then
          D.Found
            { Delegate_policy.id = keeper.Ks.policy_id
            ; initiator
            ; executor
            ; scope = keeper.Ks.turn_scope
            }
        else D.Absent)
  ; runtime = runtime_row state
  ; provider_account = provider_account state
  ; grant = grant_of state
  ; initiator_permission_set = initiator_permission_set state
  ; revocation = (fun subject -> D.Found (Authz_state.revocation state subject))
  ; dependencies = (fun (_ : D.Chain.t) -> D.Found Dependency_state.Cleared)
  }
;;

(* One decision on one snapshot: the facts and the gate read the same state,
   so no record separates what they read. *)
let decide
      (trusted : Authz_zone.trusted)
      ~owner
      ~keeper_id
      ~channel
      ~stored_scope
      ~pat
      ~now
  =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let* workspace_id =
    match state.mode with
    | Authz_mode_state.Multi_account workspace_id -> Ok workspace_id
    | Authz_mode_state.Not_bootstrapped -> Error Not_bootstrapped
    | Authz_mode_state.Off (_ : Workspace_id.t) -> Error (Denied D.Authorization_uncertain)
  in
  let* keeper =
    Option.to_result ~none:(Keeper_not_made keeper_id) (Ks.find state.keepers ~owner keeper_id)
  in
  let* runtime_id =
    Option.to_result ~none:(No_authorized_runtime keeper_id) keeper.Ks.runtime
  in
  let owner = Principal.Human keeper.Ks.owner in
  let request =
    { D.context =
        { Execution_context.initiator = owner
        ; executor = owner
        ; channel
        ; stored_scope
        ; pat_scope = pat
        }
    ; workspace_id
    ; runtime_id
    ; requested
    }
  in
  match D.allowed (facts state ~keeper ~now) request with
  | D.Deny reason -> Error (Denied reason)
  | D.Allow allowance ->
    (match Rs.find state.runtimes runtime_id with
     | Some runtime ->
       Ok
         { keeper_id
         ; owner = keeper.Ks.owner
         ; runtime_id
         ; runtime_owner = runtime.Rs.owner
         ; provider_account_id = runtime.Rs.provider_account_id
         ; channel
         ; allowance
         }
     | None ->
       (* [allowed] found the Runtime in this same state. *)
       Error (Denied D.Authorization_uncertain))
;;
