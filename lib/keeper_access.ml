(* See the interface. *)

open Keeper_access_scope

type caller =
  | Caller of Auth_gate.authenticated
  | Person_keeper_turn of Authz_types.Engine_name.t
  | Operator_keeper_turn
  | Unresolved_turn
  | Slack_linked_person of Authz_types.User_id.t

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
let check_authenticated_operator ~(caller : Auth_gate.authenticated) ~scope =
  let operates = is_admin_session caller || pat_operates_operator_keepers caller in
  match scope with
  | Private_read -> operates || (operator_keepers_shared () && holds_read_state caller)
  | Private_mutate | Sandbox_or_stop | Operator_admin ->
    operates && pat_allows_keeper_mutation caller
;;

let check_authenticated ~state ~(caller : Auth_gate.authenticated) ~scope ~keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator -> check_authenticated_operator ~caller ~scope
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

(* RFC keeper-events-reach-their-readers D7 (§6-7): an Operator Keeper's turn
   carries Admin-session authority — full access on Operator Keepers,
   [Sandbox_or_stop] and pooled [Private_read] on Person Keepers, never
   [Private_mutate] or [Operator_admin] on a Person Keeper, and [false] on an
   unregistered Keeper. *)
let check_operator_turn ~state ~scope ~keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator -> true
  | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
    (match scope with
     | Private_read -> shared_by_its_owner ~state ~owner ~keeper_id
     | Sandbox_or_stop -> true
     | Private_mutate | Operator_admin -> false)
  | None -> false
;;

(* A person a live Slack link names asks as their browser session would
   (user decision 2026-12-14). A session of a person who does not act is
   refused before any route ([Authz_browser_session.authenticate]); one of a
   person who acts carries the role and narrowing [Auth_gate.authenticated]
   reads in the same state, with no PAT. Below are the rules of
   [check_authenticated] for that caller: with no PAT, [is_admin_session] is
   the Admin role, [pat_operates_operator_keepers] is false, and
   [pat_allows_keeper_mutation] is true. *)
let check_linked_person ~state ~person ~scope ~keeper =
  let principal = Authz_types.Principal.Human person in
  let role = Auth_gate.role_of state principal in
  let admin =
    match role with
    | Masc_domain.Admin -> true
    | Masc_domain.Worker | Masc_domain.Player -> false
  in
  let reads_state () =
    match
      Auth.check_permission
        ~role
        ~narrowing:(Auth.narrowing_of_principal state principal)
        ~permission:Masc_domain.CanReadState
    with
    | Auth.Permission_allowed -> true
    | Auth.Permission_outside_role | Auth.Permission_outside_set _ -> false
  in
  person_acts state person
  &&
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator ->
    (match scope with
     | Private_read -> admin || (operator_keepers_shared () && reads_state ())
     | Private_mutate | Sandbox_or_stop | Operator_admin -> admin)
  | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
    let owns = Authz_types.User_id.equal person owner in
    (match scope with
     | Private_read -> owns || (shared_by_its_owner ~state ~owner ~keeper_id && reads_state ())
     | Private_mutate -> owns
     | Sandbox_or_stop -> admin || owns
     | Operator_admin -> false)
  | None -> false
;;

let check ~state ~caller ~scope ~keeper =
  match caller with
  | Caller authenticated -> check_authenticated ~state ~caller:authenticated ~scope ~keeper
  | Person_keeper_turn turn_keeper -> check_person_turn ~state ~turn_keeper ~scope ~keeper
  | Operator_keeper_turn -> check_operator_turn ~state ~scope ~keeper
  | Unresolved_turn -> false
  | Slack_linked_person person -> check_linked_person ~state ~person ~scope ~keeper
;;

let holds_admin ~caller =
  match caller with
  | Caller authenticated -> is_admin_session authenticated
  | Operator_keeper_turn -> true
  | Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Unresolved_turn
  | Slack_linked_person (_ : Authz_types.User_id.t) -> false
;;

let check_test_operator ~caller ~scope =
  match caller with
  | Caller authenticated -> check_authenticated_operator ~caller:authenticated ~scope
  | Operator_keeper_turn -> true
  | Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Unresolved_turn
  | Slack_linked_person (_ : Authz_types.User_id.t) -> false
;;

let check_in_process ~caller ~scope ~keeper =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access -> false
  | Runtime_account_access.Test_operator_access -> check_test_operator ~caller ~scope
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> false
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       check ~state ~caller ~scope ~keeper)
;;

type keeper_judgment =
  | Allowed
  | Denied_access
  | Denied_pat_lacks_own_keeper

let caller_lacks_own_keeper_pat ~caller ~scope =
  match caller, scope with
  | Caller authenticated, (Private_mutate | Sandbox_or_stop | Operator_admin) ->
    not (pat_allows_keeper_mutation authenticated)
  | Caller (_ : Auth_gate.authenticated), Private_read
  | ( ( Person_keeper_turn (_ : Authz_types.Engine_name.t)
      | Operator_keeper_turn
      | Unresolved_turn
      | Slack_linked_person (_ : Authz_types.User_id.t) )
    , (Private_read | Private_mutate | Sandbox_or_stop | Operator_admin) ) -> false
;;

let default_in_process_caller = function
  | Some caller -> caller
  | None ->
    (match Runtime_account_access.keeper_access_environment () with
     | Runtime_account_access.Test_operator_access -> Operator_keeper_turn
     | Runtime_account_access.Multi_account_zone _
     | Runtime_account_access.No_keeper_access -> Unresolved_turn)
;;

let judge_named_keeper ~caller ~scope ~allow_unregistered_for_admin ~keeper =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access -> Denied_access
  | Runtime_account_access.Test_operator_access ->
    if not (check_test_operator ~caller ~scope)
    then Denied_access
    else if caller_lacks_own_keeper_pat ~caller ~scope
    then Denied_pat_lacks_own_keeper
    else Allowed
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> Denied_access
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       (match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
        | None when allow_unregistered_for_admin ->
          if not (holds_admin ~caller)
          then Denied_access
          else if caller_lacks_own_keeper_pat ~caller ~scope
          then Denied_pat_lacks_own_keeper
          else Allowed
        | None | Some (Authz_keeper_state.Operator | Authz_keeper_state.Person _) ->
          if not (check ~state ~caller ~scope ~keeper)
          then Denied_access
          else if caller_lacks_own_keeper_pat ~caller ~scope
          then Denied_pat_lacks_own_keeper
          else Allowed))
;;

let fallback_user_id =
  match Authz_types.User_id.of_string "request-principal" with
  | Ok id -> id
  | Error (_ : Authz_id.error) -> assert false
;;

let fallback_session_id =
  match Authz_types.Session_id.of_string "request-principal-session" with
  | Ok id -> id
  | Error (_ : Authz_id.error) -> assert false
;;

let fallback_pat_id =
  match Authz_types.Pat_id.of_string "request-principal-pat" with
  | Ok id -> id
  | Error (_ : Authz_id.error) -> assert false
;;

let caller_of_request_principal (p : Auth.request_principal) =
  let user_id =
    match Authz_types.User_id.of_string p.Auth.agent_name with
    | Ok id -> id
    | Error (_ : Authz_id.error) -> fallback_user_id
  in
  let binding =
    match p.Auth.pat_binding with
    | Authz_types.Pat_binding.Not_pat ->
      let sid =
        match Authz_types.Session_id.of_string p.Auth.credential.Masc_domain.token with
        | Ok id -> id
        | Error (_ : Authz_id.error) -> fallback_session_id
      in
      Auth_gate.Session sid
    | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t) ->
      let pid =
        match Authz_types.Pat_id.of_string p.Auth.credential.Masc_domain.token with
        | Ok id -> id
        | Error (_ : Authz_id.error) -> fallback_pat_id
      in
      Auth_gate.Pat pid
  in
  Caller
    { Auth_gate.principal = Authz_types.Principal.Human user_id
    ; binding
    ; pat_binding = p.Auth.pat_binding
    ; role = p.Auth.role
    ; narrowing = p.Auth.narrowing
    }
;;

let caller_of_keeper_turn keeper_name =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access -> Operator_keeper_turn
  | Runtime_account_access.No_keeper_access -> Unresolved_turn
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> Unresolved_turn
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       (match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper_name with
        | Some Authz_keeper_state.Operator -> Operator_keeper_turn
        | Some (Authz_keeper_state.Person (owner, (_ : Authz_types.Keeper_id.t))) ->
          if person_acts state owner
          then (
            match Authz_types.Engine_name.of_string keeper_name with
            | Ok en -> Person_keeper_turn en
            | Error (_ : Authz_id.error) -> Unresolved_turn)
          else Unresolved_turn
        | None -> Unresolved_turn))
;;
