(* See the interface. *)

open Keeper_access_scope

type caller =
  | Caller of Auth_gate.authenticated
  | Person_keeper_turn of Authz_types.Engine_name.t
  | Operator_keeper_turn
  | Unresolved_turn

let is_admin_session (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.role, caller.Auth_gate.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat -> true
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)
  | (Masc_domain.Worker | Masc_domain.Player),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    false
;;

let caller_owns_person_keeper (caller : Auth_gate.authenticated) owner =
  match caller.Auth_gate.principal with
  | Authz_types.Principal.Human user_id -> Authz_types.User_id.equal user_id owner
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> false
;;

(* RFC keeper-events-reach-their-readers D6: the shared pool is every
   credential that holds [CanReadState]; a PAT also needs [Read_state] in its
   scope. Operator Keepers are in the pool when the published runtime.toml
   says [keeper_readers] operator_keepers = "everyone". With no published
   configuration they are not. *)
let holds_read_state caller =
  match Auth_gate.holds caller Masc_domain.CanReadState with
  | Ok (_ : Auth_gate.allowed) -> true
  | Error (_ : Auth_gate.reason) -> false
;;

let operator_keepers_shared () =
  match Runtime.operator_keeper_readers () with
  | Some Runtime_keeper_readers.Everyone -> true
  | Some Runtime_keeper_readers.Admins | None -> false
;;

(* A person acts while active and not held by a revocation the store gave up:
   a held person uses neither their session nor their PAT. *)
let person_acts (state : Authz_state.t) user_id =
  Authz_principal_state.is_active state.Authz_state.principals user_id
  &&
  match
    Authz_state.revocation
      state
      (Authz_records.Subject.Principal (Authz_types.Principal.Human user_id))
  with
  | Authz_records.Revocation_state.Not_pending -> true
  | Authz_records.Revocation_state.Pending -> false
;;

(* A Person Keeper is in the shared pool while its owner put it there and the
   owner acts (D6). *)
let shared_by_its_owner ~state ~owner ~keeper_id =
  match Authz_keeper_state.find state.Authz_state.keepers ~owner keeper_id with
  | Some { Authz_keeper_state.readers = Authz_keeper_event.Shared_pool; _ } -> person_acts state owner
  | Some { Authz_keeper_state.readers = Authz_keeper_event.Owner_only; _ } | None -> false
;;

let pat_allows_keeper_mutation (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.pat_binding with
  | Authz_types.Pat_binding.Not_pat -> true
  | Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    Authz_types.Effect_scope.mem
      Authz_types.Effect.Manage_own_keeper
      scope.Authz_types.Authorization_scope.allowed_effects
;;

(* RFC keeper-events-reach-their-readers D7: a PAT reads Operator Keepers like
   an Admin session when its scope names [Manage_operator_keeper] and its owner
   is an Admin. The role comes from the snapshot that authenticated this
   request ([Auth_gate.role_of]), so demoting the owner takes effect on the
   next request. A scope of [All] does not name the effect. *)
let pat_operates_operator_keepers (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.role, caller.Auth_gate.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    Authz_types.Effect_scope.names
      Authz_types.Effect.Manage_operator_keeper
      scope.Authz_types.Authorization_scope.allowed_effects
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat
  | (Masc_domain.Worker | Masc_domain.Player),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    false
;;

(* On an Operator Keeper every scope but [Private_read] changes the Keeper or
   reads its sandbox, so such a PAT also needs [Manage_own_keeper] there. The
   judgment asks it, not the route: a turn over chat/stream or an AG-UI run
   does not look at the method. *)
let check_authenticated ~state ~(caller : Auth_gate.authenticated) ~scope ~keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator ->
    let operates = is_admin_session caller || pat_operates_operator_keepers caller in
    (match scope with
     | Private_read -> operates || (operator_keepers_shared () && holds_read_state caller)
     | Private_mutate | Sandbox_or_stop | Operator_admin ->
       operates && pat_allows_keeper_mutation caller)
  | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
    (match scope with
     | Private_read ->
       caller_owns_person_keeper caller owner
       || (shared_by_its_owner ~state ~owner ~keeper_id && holds_read_state caller)
     | Private_mutate -> caller_owns_person_keeper caller owner
     | Sandbox_or_stop -> is_admin_session caller || caller_owns_person_keeper caller owner
     | Operator_admin -> false)
  | None -> false
;;

(* RFC keeper-events-reach-their-readers D7: a Person Keeper's turn asks as its
   owner, a person, never as an Admin session or a PAT. The owner is read in
   the same [state], not from the copy the turn was admitted with. *)
let check_person_turn ~state ~turn_keeper ~scope ~keeper =
  match
    Authz_keeper_state.engine_owner
      state.Authz_state.keepers
      (Authz_types.Engine_name.to_string turn_keeper)
  with
  | Some Authz_keeper_state.Operator | None -> false
  | Some (Authz_keeper_state.Person (owner, (_ : Authz_types.Keeper_id.t))) ->
    let owner_reads_state () =
      let principal = Authz_types.Principal.Human owner in
      match
        Auth.check_permission
          ~role:(Auth_gate.role_of state principal)
          ~narrowing:(Auth.narrowing_of_principal state principal)
          ~permission:Masc_domain.CanReadState
      with
      | Auth.Permission_allowed -> true
      | Auth.Permission_outside_role | Auth.Permission_outside_set _ -> false
    in
    person_acts state owner
    &&
    (match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
     | None -> false
     | Some (Authz_keeper_state.Person (target_owner, keeper_id)) ->
       if Authz_types.User_id.equal target_owner owner
       then (
         match scope with
         | Private_read | Private_mutate | Sandbox_or_stop -> true
         | Operator_admin -> false)
       else (
         match scope with
         | Private_read ->
           owner_reads_state () && shared_by_its_owner ~state ~owner:target_owner ~keeper_id
         | Private_mutate | Sandbox_or_stop | Operator_admin -> false)
     | Some Authz_keeper_state.Operator ->
       (match scope with
        | Private_read -> owner_reads_state () && operator_keepers_shared ()
        | Private_mutate | Sandbox_or_stop | Operator_admin -> false))
;;

let check ~state ~caller ~scope ~keeper =
  match caller with
  | Caller authenticated -> check_authenticated ~state ~caller:authenticated ~scope ~keeper
  | Person_keeper_turn turn_keeper -> check_person_turn ~state ~turn_keeper ~scope ~keeper
  | Operator_keeper_turn -> true
  | Unresolved_turn -> false
;;
