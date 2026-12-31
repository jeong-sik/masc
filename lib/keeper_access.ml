(* See the interface. *)

open Keeper_access_scope

type caller =
  | Caller of Auth_gate.authenticated
  | Person_keeper_turn of Authz_types.Engine_name.t
  | Operator_keeper_turn
  | Unresolved_turn
  | Slack_linked_person of Authz_types.User_id.t

type denial =
  | Denied_access
  | Denied_pat_lacks_operator_keeper
  | Denied_pat_lacks_own_keeper
  | Denied_pat_lacks_operator_and_own_keeper

let allowed_if permitted = if permitted then Ok () else Error Denied_access

(* Who asks, as the rules below read them: the fields of an
   [Auth_gate.authenticated] but the binding, which no rule reads. A session
   or a PAT carries them. A person a Slack link names asks with the role and
   narrowing their session would carry in the same state and no PAT (user
   decision 2026-12-14). *)
type asker =
  { principal : Authz_types.Principal.t
  ; pat_binding : Authz_types.Pat_binding.t
  ; role : Masc_domain.agent_role
  ; narrowing : Auth.permission_narrowing
  }

let asker_of_authenticated (caller : Auth_gate.authenticated) =
  { principal = caller.Auth_gate.principal
  ; pat_binding = caller.Auth_gate.pat_binding
  ; role = caller.Auth_gate.role
  ; narrowing = caller.Auth_gate.narrowing
  }
;;

let asker_of_person state person =
  let principal = Authz_types.Principal.Human person in
  { principal
  ; pat_binding = Authz_types.Pat_binding.Not_pat
  ; role = Auth_gate.role_of state principal
  ; narrowing = Auth.narrowing_of_principal state principal
  }
;;

let turn_tool_name = Keeper_tool_name.(to_string Keeper_delegate)

let admin_session_of (caller : asker) =
  match caller.role, caller.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat -> true
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)
  | (Masc_domain.Worker | Masc_domain.Player),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    false
;;

let caller_owns_person_keeper (caller : asker) owner =
  match caller.principal with
  | Authz_types.Principal.Human user_id -> Authz_types.User_id.equal user_id owner
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> false
;;

(* RFC keeper-events-reach-their-readers D6: the shared pool is every
   credential that holds [CanReadState]; a PAT also needs [Read_state] in its
   scope. Operator Keepers are in the pool when the published runtime.toml
   says [keeper_readers] operator_keepers = "everyone". With no published
   configuration they are not. *)
let holds_read_state (caller : asker) =
  match
    Auth_gate.permits
      ~role:caller.role
      ~narrowing:caller.narrowing
      ~pat_binding:caller.pat_binding
      Masc_domain.CanReadState
  with
  | Ok () -> true
  | Error (_ : Auth_gate.reason) -> false
;;

let operator_keepers_shared () =
  match Runtime.operator_keeper_readers () with
  | Some Runtime_keeper_readers.Everyone -> true
  | Some Runtime_keeper_readers.Admins | None -> false
;;

(* A Person Keeper is in the shared pool while its owner put it there and the
   owner acts (D6). *)
let shared_by_its_owner ~state ~owner ~keeper_id =
  match Authz_keeper_state.find state.Authz_state.keepers ~owner keeper_id with
  | Some { Authz_keeper_state.readers = Authz_keeper_event.Shared_pool; _ } -> Authz_state.acts state owner
  | Some { Authz_keeper_state.readers = Authz_keeper_event.Owner_only; _ } | None -> false
;;

let pat_of_allows_keeper_mutation (caller : asker) =
  match caller.pat_binding with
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
let pat_operates_operator_keepers (caller : asker) =
  match caller.role, caller.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    Authz_types.Effect_scope.names
      Authz_types.Effect.Manage_operator_keeper
      scope.Authz_types.Authorization_scope.allowed_effects
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat
  | (Masc_domain.Worker | Masc_domain.Player),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    false
;;

let operates (caller : asker) =
  admin_session_of caller || pat_operates_operator_keepers caller
;;

(* On an Operator Keeper every scope but [Private_read] changes the Keeper or
   reads its sandbox, so a PAT that operates also needs [Manage_own_keeper]
   there. The judgment asks it, not the route: a turn over chat/stream or an
   AG-UI run does not look at the method. Only the PAT of an Admin is told of
   an effect: it gives nobody else the Keeper. *)
let check_authenticated_operator ~(caller : asker) ~scope =
  let reads_the_pool () = operator_keepers_shared () && holds_read_state caller in
  match caller.role, caller.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat -> Ok ()
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t) ->
    (match scope, pat_operates_operator_keepers caller, pat_of_allows_keeper_mutation caller with
     | Private_read, true, (true | false)
     | (Private_mutate | Sandbox_or_stop | Operator_admin), true, true -> Ok ()
     | Private_read, false, (true | false) ->
       if reads_the_pool () then Ok () else Error Denied_pat_lacks_operator_keeper
     | (Private_mutate | Sandbox_or_stop | Operator_admin), false, true ->
       Error Denied_pat_lacks_operator_keeper
     | (Private_mutate | Sandbox_or_stop | Operator_admin), true, false ->
       Error Denied_pat_lacks_own_keeper
     | (Private_mutate | Sandbox_or_stop | Operator_admin), false, false ->
       Error Denied_pat_lacks_operator_and_own_keeper)
  | (Masc_domain.Worker | Masc_domain.Player),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    (match scope with
     | Private_read -> allowed_if (reads_the_pool ())
     | Private_mutate | Sandbox_or_stop | Operator_admin -> Error Denied_access)
;;

(* A Person Keeper refuses like a name nobody registered. *)
let check_authenticated ~state ~(caller : asker) ~scope ~keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator -> check_authenticated_operator ~caller ~scope
  | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
    allowed_if
      (match scope with
       | Private_read ->
         caller_owns_person_keeper caller owner
         || (shared_by_its_owner ~state ~owner ~keeper_id && holds_read_state caller)
       | Private_mutate -> caller_owns_person_keeper caller owner
       | Sandbox_or_stop -> admin_session_of caller || caller_owns_person_keeper caller owner
       | Operator_admin -> false)
  | None -> Error Denied_access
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
    let owner_reads_state () = holds_read_state (asker_of_person state owner) in
    Authz_state.acts state owner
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

let is_admin_session caller = admin_session_of (asker_of_authenticated caller)
let pat_allows_keeper_mutation caller = pat_of_allows_keeper_mutation (asker_of_authenticated caller)

let checked ~state ~caller ~scope ~keeper =
  match caller with
  | Caller authenticated ->
    check_authenticated ~state ~caller:(asker_of_authenticated authenticated) ~scope ~keeper
  | Person_keeper_turn turn_keeper ->
    allowed_if (check_person_turn ~state ~turn_keeper ~scope ~keeper)
  | Operator_keeper_turn -> allowed_if (check_operator_turn ~state ~scope ~keeper)
  | Unresolved_turn -> Error Denied_access
  | Slack_linked_person person ->
    (* A session of a person who does not act is refused before any route
       ([Authz_browser_session.authenticate]). *)
    if Authz_state.acts state person
    then check_authenticated ~state ~caller:(asker_of_person state person) ~scope ~keeper
    else Error Denied_access
;;

let check ~state ~caller ~scope ~keeper = Result.is_ok (checked ~state ~caller ~scope ~keeper)

let gate_decider ~state ~(caller : Auth_gate.authenticated) ~keeper =
  match caller.binding, caller.principal with
  | Auth_gate.Session _, Authz_types.Principal.Human user
    when Result.is_ok (Auth_gate.holds caller Masc_domain.CanAdmin)
         && check ~state ~caller:(Caller caller) ~scope:Private_mutate ~keeper ->
    Some user
  | ( ( Auth_gate.Session _ | Auth_gate.Pat _ | Auth_gate.Service_credential _
      | Auth_gate.Player_credential _ )
    , (Authz_types.Principal.Human _ | Authz_types.Principal.Service _) ) ->
    None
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
  | Caller authenticated ->
    check_authenticated_operator ~caller:(asker_of_authenticated authenticated) ~scope
  | Operator_keeper_turn -> Ok ()
  | Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Unresolved_turn
  | Slack_linked_person (_ : Authz_types.User_id.t) -> Error Denied_access
;;

let check_in_process ~caller ~scope ~keeper =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access -> false
  | Runtime_account_access.Test_operator_access ->
    Result.is_ok (check_test_operator ~caller ~scope)
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> false
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       check ~state ~caller ~scope ~keeper)
;;

(* The authorization state this process judges by, or [None] while no zone is
   published or its log cannot be trusted. *)
let published_state () =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access
  | Runtime_account_access.Test_operator_access -> None
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> None
     | Ok trusted -> Some (trusted :> Authz_zone.snapshot).Authz_zone.state)
;;

let operates_in_process ~caller =
  match caller with
  | Caller authenticated -> operates (asker_of_authenticated authenticated)
  | Person_keeper_turn (_ : Authz_types.Engine_name.t)
  | Operator_keeper_turn
  | Unresolved_turn -> false
  | Slack_linked_person person ->
    (match published_state () with
     | None -> false
     | Some state ->
       Authz_state.acts state person && operates (asker_of_person state person))
;;

let owned_keeper_names ~state (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.principal with
  | Authz_types.Principal.Human user_id ->
    Authz_keeper_state.owned_by state.Authz_state.keepers user_id
    |> List.map (fun (_keeper_id, (keeper : Authz_keeper_state.keeper)) ->
      Authz_types.Engine_name.to_string keeper.engine_name)
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> []
;;

let operator_keeper_names ~state =
  Authz_keeper_state.operator_engine_names state.Authz_state.keepers
  |> List.map Authz_types.Engine_name.to_string
;;

let visible_keeper_names ~state (caller : Auth_gate.authenticated) =
  let owned = owned_keeper_names ~state caller in
  if is_admin_session caller
  then List.sort_uniq String.compare (owned @ operator_keeper_names ~state)
  else owned
;;

let board_reader_owning (caller : Auth_gate.authenticated) owned_keeper_ids =
  Masc_board_handlers.Board_access.Workspace_member
    { actor_id = Auth_gate.actor_of_principal caller.Auth_gate.principal; owned_keeper_ids }
;;

let board_reader ~state caller =
  board_reader_owning caller (visible_keeper_names ~state caller)
;;

let board_reader_in_process caller =
  board_reader_owning
    caller
    (match published_state () with
     | None -> []
     | Some state -> visible_keeper_names ~state caller)
;;

let denial_to_string = function
  | Denied_access -> "caller is not authorized for this Keeper"
  | Denied_pat_lacks_operator_keeper ->
    Printf.sprintf
      "the scope of the PAT does not name %s, which an Operator Keeper needs"
      (Authz_types.Effect.to_string Authz_types.Effect.Manage_operator_keeper)
  | Denied_pat_lacks_own_keeper ->
    Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper
  | Denied_pat_lacks_operator_and_own_keeper ->
    Printf.sprintf
      "the scope of the PAT names neither %s nor %s, and an Operator Keeper needs both here"
      (Authz_types.Effect.to_string Authz_types.Effect.Manage_operator_keeper)
      (Authz_types.Effect.to_string Authz_types.Effect.Manage_own_keeper)
;;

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

let judged ~caller ~scope = function
  | Error (_ : denial) as refused -> refused
  | Ok () ->
    if caller_lacks_own_keeper_pat ~caller ~scope
    then Error Denied_pat_lacks_own_keeper
    else Ok ()
;;

let judge ~state ~caller ~scope ~keeper =
  judged ~caller ~scope (checked ~state ~caller ~scope ~keeper)
;;

type refusal =
  | Denied of denial
  | Unjudged of Authz_zone.uncertain

let refusal_to_string = function
  | Denied denial -> denial_to_string denial
  | Unjudged uncertain ->
    "the authorization log cannot be trusted now, so access to a Keeper cannot be judged \
     until the server restarts: "
    ^ Authz_zone.uncertain_to_string uncertain
;;

let refusal_without_judgment () =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access
  | Runtime_account_access.Test_operator_access -> Denied Denied_access
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> Unjudged uncertain
     | Ok (_ : Authz_zone.trusted) -> Denied Denied_access)
;;

let judge_named_keeper ~caller ~scope ~allow_unregistered_for_admin ~keeper =
  let answer = Result.map_error (fun denial -> Denied denial) in
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access -> Error (Denied Denied_access)
  | Runtime_account_access.Test_operator_access ->
    answer (judged ~caller ~scope (check_test_operator ~caller ~scope))
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> Error (Unjudged uncertain)
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       (match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
        | None when allow_unregistered_for_admin ->
          answer (judged ~caller ~scope (allowed_if (holds_admin ~caller)))
        | None | Some (Authz_keeper_state.Operator | Authz_keeper_state.Person _) ->
          answer (judge ~state ~caller ~scope ~keeper)))
;;

let caller_of_person id =
  match Authz_types.User_id.of_string id with
  | Ok person -> Slack_linked_person person
  | Error (_ : Authz_id.error) -> Unresolved_turn
;;

let turn_caller state keeper_name =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper_name with
  | Some Authz_keeper_state.Operator -> Operator_keeper_turn
  | Some (Authz_keeper_state.Person (owner, _)) when Authz_state.acts state owner ->
    (match Authz_types.Engine_name.of_string keeper_name with
     | Ok en -> Person_keeper_turn en
     | Error (_ : Authz_id.error) -> Unresolved_turn)
  | None | Some (Authz_keeper_state.Person _) -> Unresolved_turn
;;

let caller_of_keeper_turn keeper_name =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access -> Operator_keeper_turn
  | Runtime_account_access.No_keeper_access -> Unresolved_turn
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> Unresolved_turn
     | Ok trusted -> turn_caller (trusted :> Authz_zone.snapshot).Authz_zone.state keeper_name)
;;

let reads_in_turn_of turn_keeper =
  let caller = caller_of_keeper_turn turn_keeper in
  fun keeper -> check_in_process ~caller ~scope:Private_read ~keeper
;;

let private_reader ?(in_test = Operator_keeper_turn) resolve =
  let scope = Keeper_access_scope.Private_read in
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.No_keeper_access -> Error "Keeper access is unavailable"
  | Test_operator_access ->
    Ok (fun keeper -> check_in_process ~caller:in_test ~scope ~keeper)
  | Multi_account_zone zone ->
    match Authz_zone.read zone with
    | Error reason -> Error (refusal_to_string (Unjudged reason))
    | Ok trusted ->
      let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
      let caller = resolve state in
      match caller with
      | Unresolved_turn -> Error "Keeper access is unavailable"
      | Operator_keeper_turn | Person_keeper_turn _ | Caller _ | Slack_linked_person _ ->
        Ok (fun keeper -> check ~state ~caller ~scope ~keeper)
;;

let turn_reader name = private_reader (fun state -> turn_caller state name)
let operator_reader () = private_reader (fun _ -> Operator_keeper_turn)

let caller_reader authenticated =
  let caller = Caller authenticated in
  private_reader ~in_test:caller (fun _ -> caller)
;;

type definition_refusal =
  | Persons_keeper
  | Authorization_unread

let operator_edits_definition ~keeper =
  match Runtime_account_access.engine_keeper_admission keeper with
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Unregistered_keeper -> Ok ()
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _ -> Error Persons_keeper
  | Runtime_account_access.Authz_uncertain -> Error Authorization_unread
;;

let definition_refusal_to_string ~keeper = function
  | Persons_keeper ->
    Printf.sprintf "%s is a person's Keeper, and only its owner sets its definition" keeper
  | Authorization_unread ->
    Printf.sprintf
      "the authorization records cannot be read, so the owner of %s is not known"
      keeper
;;
