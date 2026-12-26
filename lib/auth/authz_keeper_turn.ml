(* See the interface. *)

open Authz_types
module D = Authz_decision
module Ks = Authz_keeper_state
module Rs = Authz_runtime_state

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
  match D.allowed (Authz_turn_facts.for_keeper state ~keeper ~now) request with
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
