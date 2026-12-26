(* See the interface. *)

module C = Authz_external_store.Change
module K = Authz_record.Kind
module R = Authz_record

type held =
  { aborted : R.Hash.t
  ; event : C.authz_event
  ; subject : Authz_records.Subject.t
  }

let held_of_intent (intent : Authz_external_store.intent) =
  match intent.Authz_external_store.change with
  | C.Authz { event; subject } when C.is_reduction intent.Authz_external_store.change ->
    Some { aborted = intent.Authz_external_store.intended_next_record_digest; event; subject }
  | C.Authz _ | C.Mode _ -> None
;;

type t =
  { mode : Authz_mode_state.t
  ; invites : Authz_invite_state.t
  ; principals : Authz_principal_state.t
  ; registrations : Authz_registration_state.t
  ; sessions : Authz_session_state.t
  ; pats : Authz_pat_state.t
  ; service_credentials : Authz_service_credential_state.t
  ; player_credentials : Authz_player_credential_state.t
  ; provider_accounts : Authz_provider_account_state.t
  ; runtimes : Authz_runtime_state.t
  ; runtime_grants : Authz_runtime_grant_state.t
  ; keepers : Authz_keeper_state.t
  ; purges : Authz_purge_state.t
  ; permission_sets : Authz_permission_set_state.t
  ; slack_links : Authz_slack_link_state.t
  ; slack_guests : Authz_slack_guest_state.t
  ; revocation_pending : held list
  ; latest_at_ms : int option
  }

let empty =
  { mode = Authz_mode_state.empty
  ; invites = Authz_invite_state.empty
  ; principals = Authz_principal_state.empty
  ; registrations = Authz_registration_state.empty
  ; sessions = Authz_session_state.empty
  ; pats = Authz_pat_state.empty
  ; service_credentials = Authz_service_credential_state.empty
  ; player_credentials = Authz_player_credential_state.empty
  ; provider_accounts = Authz_provider_account_state.empty
  ; runtimes = Authz_runtime_state.empty
  ; runtime_grants = Authz_runtime_grant_state.empty
  ; keepers = Authz_keeper_state.empty
  ; purges = Authz_purge_state.empty
  ; permission_sets = Authz_permission_set_state.empty
  ; slack_links = Authz_slack_link_state.empty
  ; slack_guests = Authz_slack_guest_state.empty
  ; revocation_pending = []
  ; latest_at_ms = None
  }

let is_held state subject =
  List.exists (fun held -> Authz_records.Subject.equal subject held.subject) state.revocation_pending
;;

let revocation state subject =
  if is_held state subject
  then Authz_records.Revocation_state.Pending
  else Authz_records.Revocation_state.Not_pending
;;

type standing =
  | Acting
  | Inactive
  | Held

let person_held state user_id =
  is_held state (Authz_records.Subject.Principal (Authz_types.Principal.Human user_id))
;;

let standing state user_id =
  if not (Authz_principal_state.is_active state.principals user_id)
  then Inactive
  else if person_held state user_id
  then Held
  else Acting
;;

let acts state user_id =
  match standing state user_id with
  | Acting -> true
  | Inactive | Held -> false
;;

let acts_as_admin state user_id =
  Authz_principal_state.is_admin state.principals user_id && not (person_held state user_id)
;;

let issuer_acts state (invitation : Authz_invite_state.invitation) =
  match invitation.status with
  | Authz_invite_state.Cut_off -> false
  | Authz_invite_state.Open
  | Authz_invite_state.Revoked
  | Authz_invite_state.Consumed (_ : Authz_types.User_id.t) ->
    (match invitation.issuer with
     | Authz_invite_state.Local_operator_issued -> true
     | Authz_invite_state.Admin_issued user_id -> acts_as_admin state user_id)
;;

let grant_id_used state grant_id =
  Authz_runtime_grant_state.mem state.runtime_grants grant_id
  || Authz_runtime_state.mem_grant state.runtimes grant_id
;;

let provider_account_status state provider_account_id =
  Option.map
    (fun ({ owner; kind = _ } : Authz_provider_account_state.account) ->
      match
        Authz_purge_state.find_account state.purges { Authz_purge_event.owner; provider_account_id }
      with
      | None -> Authz_records.Resource_status.Active
      | Some
          ( Authz_purge_state.Account_pending
          | Authz_purge_state.Account_purged
          | Authz_purge_state.Account_failed _ ) -> Authz_records.Resource_status.Purged)
    (Authz_provider_account_state.find state.provider_accounts provider_account_id)
;;

let is_change_held state event subject =
  let change = C.Authz { event; subject } in
  List.exists
    (fun held -> C.equal (C.Authz { event = held.event; subject = held.subject }) change)
    state.revocation_pending
;;

type account_removal =
  | Removal_not_begun
  | Removal_begun
  | Removal_stayed of Authz_purge_event.account_failed_stage
  | Removal_start_given_up

(* A purge is the one reduction of a credential that removes it, so a held
   [Purge] with no record of a purge is a removal whose start was given up. *)
let account_removal state ~owner provider_account_id =
  match Authz_purge_state.find_account state.purges { Authz_purge_event.owner; provider_account_id } with
  | Some (Authz_purge_state.Account_pending | Authz_purge_state.Account_purged) -> Removal_begun
  | Some (Authz_purge_state.Account_failed { failed_stage }) -> Removal_stayed failed_stage
  | None ->
    if is_change_held state C.Purge (Authz_records.Subject.Credential provider_account_id)
    then Removal_start_given_up
    else Removal_not_begun
;;

let key_replacement_given_up state provider_account_id =
  is_change_held state C.Credential_replace (Authz_records.Subject.Credential provider_account_id)
;;

let attachment_given_up state user_id =
  is_change_held
    state
    C.Policy_revoke
    (Authz_records.Subject.Principal (Authz_types.Principal.Human user_id))
;;

let ways_in state ~at_ms permission_set_id =
  { Authz_permission_set_state.invitations =
      Authz_invite_state.open_under state.invites permission_set_id ~at_ms
  ; registrations = Authz_registration_state.open_under state.registrations permission_set_id
  }
;;

let provider_account_removal state ~owner provider_account_id =
  match account_removal state ~owner provider_account_id with
  | Removal_not_begun -> Authz_provider_account_state.Not_begun
  | Removal_begun -> Authz_provider_account_state.Begun
  | Removal_stayed (_ : Authz_purge_event.account_failed_stage) | Removal_start_given_up ->
    Authz_provider_account_state.Stopped
;;

let key_to_replace state ~user_id provider_account_id =
  Authz_provider_account_state.key_to_replace
    state.provider_accounts
    ~is_active:(Authz_principal_state.is_active state.principals)
    ~removal:(provider_account_removal state)
    ~user_id
    provider_account_id
;;

let slack_manager state user engine =
  let open Authz_types in
  acts state user
  && match Authz_keeper_state.engine_owner state.keepers (Engine_name.to_string engine) with
     | None -> false
     | Some Authz_keeper_state.Operator -> Authz_principal_state.is_admin state.principals user
     | Some (Authz_keeper_state.Person (owner, _)) -> User_id.equal owner user
;;

let slack_owner state engine =
  match Authz_slack_link_state.registration state.slack_links engine with
  | Some (binding, account) as registered
    when Option.is_some (Authz_slack_link_state.find state.slack_links binding.link_id)
         && not (is_held state (Authz_records.Subject.Slack_link binding.link_id))
         && slack_manager state account.owner engine -> registered
  | Some _ | None -> None
;;

let slack_links_of state user_id = Authz_slack_link_state.links_of state.slack_links user_id

let slack_guests_of state engine_name =
  Authz_slack_guest_state.grants_of_keeper state.slack_guests engine_name
;;

let keepers_with_slack_guests state = Authz_slack_guest_state.keepers state.slack_guests

let hold_revocations state helds =
  let revocation_pending =
    List.fold_left
      (fun pending held ->
        if List.exists (fun other -> R.Hash.equal other.aborted held.aborted) pending
        then pending
        else held :: pending)
      state.revocation_pending
      helds
  in
  { state with revocation_pending }
;;

let closable state change =
  if C.is_reduction change
  then
    List.filter_map
      (fun held ->
        if C.equal (C.Authz { event = held.event; subject = held.subject }) change
        then Some held.aborted
        else None)
      state.revocation_pending
  else []
;;

type runtime_grant_refusal =
  | Not_the_runtime_owner of
      { runtime_id : Authz_types.Runtime_id.t
      ; author : Authz_types.User_id.t
      }
  | Cannot_grant_to_self of Authz_types.User_id.t
  | Grantee_not_active of Authz_types.User_id.t
  | Grantee_is_player of Authz_types.User_id.t
  | Empty_grant_effects
  | Effects_exceed_runtime of { runtime_id : Authz_types.Runtime_id.t }
  | Active_grant_exists of
      { grant_id : Authz_types.Grant_id.t
      ; runtime_id : Authz_types.Runtime_id.t
      ; grantee : Authz_types.User_id.t
      }
  | Grant_already_named of Authz_types.Grant_id.t
  | Grant_author_not_active of Authz_types.User_id.t
  | Grant_not_a_human of Authz_types.Principal.t
  | Not_a_grant_author of Authz_records.Author.t

let runtime_grant_refusal_to_string = function
  | Not_the_runtime_owner { runtime_id; author } ->
    Printf.sprintf
      "%s does not own Runtime %s"
      (Authz_types.User_id.to_string author)
      (Authz_types.Runtime_id.to_string runtime_id)
  | Cannot_grant_to_self user_id ->
    Printf.sprintf
      "%s already holds the Self grant on this Runtime"
      (Authz_types.User_id.to_string user_id)
  | Grantee_not_active user_id ->
    Printf.sprintf
      "the grantee %s is not an active principal"
      (Authz_types.User_id.to_string user_id)
  | Grantee_is_player user_id ->
    Printf.sprintf
      "the Player guest %s cannot receive a delegated Runtime grant"
      (Authz_types.User_id.to_string user_id)
  | Empty_grant_effects -> "a delegated Runtime grant must allow at least one effect"
  | Effects_exceed_runtime { runtime_id } ->
    Printf.sprintf
      "the delegated grant requests effects outside the Self grant of Runtime %s"
      (Authz_types.Runtime_id.to_string runtime_id)
  | Active_grant_exists { grant_id; runtime_id; grantee } ->
    Printf.sprintf
      "%s already holds an active grant %s on Runtime %s; revoke it before issuing another"
      (Authz_types.User_id.to_string grantee)
      (Authz_types.Grant_id.to_string grant_id)
      (Authz_types.Runtime_id.to_string runtime_id)
  | Grant_already_named id ->
    Printf.sprintf "the grant %s was named before" (Authz_types.Grant_id.to_string id)
  | Grant_author_not_active id ->
    Printf.sprintf
      "the principal %s is not active and writes no Runtime grant"
      (Authz_types.User_id.to_string id)
  | Grant_not_a_human principal ->
    Printf.sprintf
      "the principal %s is a service and writes no Runtime grant"
      (Authz_types.Principal.to_string principal)
  | Not_a_grant_author author -> Authz_records.Author.label author ^ " writes no Runtime grant"
;;

type permission_revocation_refusal =
  | Not_the_grant_owner of
      { grant_id : Authz_types.Grant_id.t
      ; author : Authz_types.User_id.t
      }
  | Grant_already_revoked of Authz_types.Grant_id.t
  | Unsupported_revocation_subject of Authz_records.Subject.t
  | Revocation_author_not_active of Authz_types.User_id.t
  | Revocation_not_a_human of Authz_types.Principal.t
  | Not_a_revocation_author of Authz_records.Author.t

let permission_revocation_refusal_to_string = function
  | Not_the_grant_owner { grant_id; author } ->
    Printf.sprintf
      "%s does not own the Runtime of grant %s"
      (Authz_types.User_id.to_string author)
      (Authz_types.Grant_id.to_string grant_id)
  | Grant_already_revoked id ->
    Printf.sprintf "the grant %s is already revoked" (Authz_types.Grant_id.to_string id)
  | Unsupported_revocation_subject subject ->
    Printf.sprintf
      "permission revocation does not read subject %s yet"
      (Authz_records.Subject.to_string subject)
  | Revocation_author_not_active id ->
    Printf.sprintf
      "the principal %s is not active and writes no permission revocation"
      (Authz_types.User_id.to_string id)
  | Revocation_not_a_human principal ->
    Printf.sprintf
      "the principal %s is a service and writes no permission revocation"
      (Authz_types.Principal.to_string principal)
  | Not_a_revocation_author author ->
    Authz_records.Author.label author ^ " writes no permission revocation"
;;

type refusal =
  | Before_bootstrap of K.t
  | Mode_event_unreadable of Authz_mode_event.error
  | Mode of Authz_mode_state.refusal
  | Invite_unreadable of Authz_invite_event.error
  | Invite of Authz_invite_state.refusal
  | Admission_unreadable of Authz_admission_event.error
  | Admission of Authz_principal_state.refusal
  | Revocation_pending of Authz_records.Subject.t
  | Admin_assignment_unreadable of Authz_admin_event.error
  | Admin_assignment of Authz_principal_state.revocation_refusal
  | Admin_grant of Authz_principal_state.grant_refusal
  | Principal_unreadable of Authz_principal_event.error
  | Principal_event of Authz_principal_state.principal_refusal
  | Author_inactive of Authz_types.User_id.t
  | Accounts_off of K.t
  | Kind_not_read of K.t
  | Admission_behind_log of
      { at_ms : int
      ; latest_at_ms : int
      }
  | Closes_without_reduction
  | Closes_not_held of R.Hash.t
  | Cancel_unreadable of Authz_cancel_event.error
  | Canceller_is_not_an_admin of Authz_records.Author.t
  | Cancel_not_held of R.Hash.t
  | Cancel_subject_differs of
      { aborted : R.Hash.t
      ; named : Authz_records.Subject.t
      ; held : Authz_records.Subject.t
      }
  | Canceller_owns_the_subject of Authz_records.Subject.t
  | Cancel_owner_unknown of Authz_records.Subject.t
  | Registration_unreadable of Authz_registration_event.error
  | Registration of Authz_registration_state.refusal
  | Session_unreadable of Authz_session_event.error
  | Session of Authz_session_state.refusal
  | Pat_unreadable of Authz_pat_event.error
  | Pat of Authz_pat_state.refusal
  | Service_credential_unreadable of Authz_service_credential_event.error
  | Service_credential of Authz_service_credential_state.refusal
  | Player_credential_unreadable of Authz_player_credential_event.error
  | Player_credential of Authz_player_credential_state.refusal
  | Provider_account_unreadable of Authz_provider_account_event.error
  | Provider_account of Authz_provider_account_state.refusal
  | Runtime_unreadable of Authz_runtime_event.error
  | Runtime of Authz_runtime_state.refusal
  | Runtime_grant_unreadable of Authz_runtime_grant_event.error
  | Runtime_grant of runtime_grant_refusal
  | Permission_revocation_unreadable of Authz_revocation_event.error
  | Permission_revocation of permission_revocation_refusal
  | Keeper_unreadable of Authz_keeper_event.error
  | Keeper of Authz_keeper_state.refusal
  | Purge_unreadable of Authz_purge_event.error
  | Purge of Authz_purge_state.refusal
  | Permission_set_unreadable of Authz_permission_set_event.error
  | Permission_set_attachment_unreadable of Authz_permission_set_attachment_event.error
  | Permission_set of Authz_permission_set_state.refusal
  | Slack_link_unreadable of Authz_slack_link_event.error
  | Slack_link of Authz_slack_link_state.refusal
  | Slack_guest_unreadable of Authz_slack_guest_event.error
  | Slack_guest of Authz_slack_guest_state.refusal

let refusal_to_string = function
  | Before_bootstrap kind ->
    Printf.sprintf "a %s record comes before the bootstrap of the log" (K.to_string kind)
  | Mode_event_unreadable error ->
    "the mode event cannot be read: " ^ Authz_mode_event.error_to_string error
  | Mode refusal -> Authz_mode_state.refusal_to_string refusal
  | Invite_unreadable error ->
    "the invite record cannot be read: " ^ Authz_invite_event.error_to_string error
  | Invite refusal -> Authz_invite_state.refusal_to_string refusal
  | Admission_unreadable error ->
    "the admission cannot be read: " ^ Authz_admission_event.error_to_string error
  | Admission refusal -> Authz_principal_state.refusal_to_string refusal
  | Revocation_pending subject ->
    Printf.sprintf
      "a revocation of %s was given up before it reached the log, so %s stays blocked"
      (Authz_records.Subject.to_string subject)
      (Authz_records.Subject.to_string subject)
  | Admin_assignment_unreadable error ->
    "the Admin assignment record cannot be read: " ^ Authz_admin_event.error_to_string error
  | Admin_assignment refusal -> Authz_principal_state.revocation_refusal_to_string refusal
  | Admin_grant refusal -> Authz_principal_state.grant_refusal_to_string refusal
  | Principal_unreadable error ->
    "the principal record cannot be read: " ^ Authz_principal_event.error_to_string error
  | Principal_event refusal -> Authz_principal_state.principal_refusal_to_string refusal
  | Author_inactive user_id ->
    Printf.sprintf
      "the principal %s is disabled or deleted, and writes nothing"
      (Authz_types.User_id.to_string user_id)
  | Accounts_off kind ->
    Printf.sprintf "the accounts are off, and no %s record is written while they are" (K.to_string kind)
  | Kind_not_read kind -> Printf.sprintf "no layer of this build reads %s records" (K.to_string kind)
  | Admission_behind_log { at_ms; latest_at_ms } ->
    Printf.sprintf
      "the admission is at %d ms, before a record of the log at %d ms: the clock went back"
      at_ms
      latest_at_ms
  | Closes_without_reduction -> "the record closes given-up reductions but reduces nothing"
  | Closes_not_held aborted ->
    Printf.sprintf
      "the record closes %s, which is not a given-up reduction of the change it makes"
      (R.Hash.to_hex aborted)
  | Cancel_unreadable error ->
    "the revocation cancel cannot be read: " ^ Authz_cancel_event.error_to_string error
  | Canceller_is_not_an_admin (_ : Authz_records.Author.t) ->
    "only an active Admin cancels a block, and the author of this cancel is not one"
  | Cancel_not_held aborted ->
    Printf.sprintf "no given-up reduction %s is blocked" (R.Hash.to_hex aborted)
  | Cancel_subject_differs { aborted; named; held } ->
    Printf.sprintf
      "the given-up reduction %s is of %s, and the cancel names %s"
      (R.Hash.to_hex aborted)
      (Authz_records.Subject.to_string held)
      (Authz_records.Subject.to_string named)
  | Canceller_owns_the_subject subject ->
    Printf.sprintf
      "the canceller issued the invitation or wrote the registration behind %s, so another \
       Admin cancels its block"
      (Authz_records.Subject.to_string subject)
  | Cancel_owner_unknown subject ->
    Printf.sprintf
      "no invitation or registration stands behind %s, so no Admin is known to be eligible \
       to cancel its block"
      (Authz_records.Subject.to_string subject)
  | Registration_unreadable error ->
    "the registration record cannot be read: " ^ Authz_registration_event.error_to_string error
  | Registration refusal -> Authz_registration_state.refusal_to_string refusal
  | Session_unreadable error ->
    "the session record cannot be read: " ^ Authz_session_event.error_to_string error
  | Session refusal -> Authz_session_state.refusal_to_string refusal
  | Pat_unreadable error -> "the PAT record cannot be read: " ^ Authz_pat_event.error_to_string error
  | Pat refusal -> Authz_pat_state.refusal_to_string refusal
  | Service_credential_unreadable error ->
    "the Service credential record cannot be read: "
    ^ Authz_service_credential_event.error_to_string error
  | Service_credential refusal -> Authz_service_credential_state.refusal_to_string refusal
  | Player_credential_unreadable error ->
    "the Player credential record cannot be read: "
    ^ Authz_player_credential_event.error_to_string error
  | Player_credential refusal -> Authz_player_credential_state.refusal_to_string refusal
  | Provider_account_unreadable error ->
    "the provider account record cannot be read: "
    ^ Authz_provider_account_event.error_to_string error
  | Provider_account refusal -> Authz_provider_account_state.refusal_to_string refusal
  | Runtime_unreadable error ->
    "the Runtime record cannot be read: " ^ Authz_runtime_event.error_to_string error
  | Runtime refusal -> Authz_runtime_state.refusal_to_string refusal
  | Runtime_grant_unreadable error ->
    "the Runtime grant record cannot be read: " ^ Authz_runtime_grant_event.error_to_string error
  | Runtime_grant refusal -> runtime_grant_refusal_to_string refusal
  | Permission_revocation_unreadable error ->
    "the permission revocation record cannot be read: "
    ^ Authz_revocation_event.error_to_string error
  | Permission_revocation refusal -> permission_revocation_refusal_to_string refusal
  | Keeper_unreadable error ->
    "the Keeper record cannot be read: " ^ Authz_keeper_event.error_to_string error
  | Keeper refusal -> Authz_keeper_state.refusal_to_string refusal
  | Purge_unreadable error ->
    "the purge record cannot be read: " ^ Authz_purge_event.error_to_string error
  | Purge refusal -> Authz_purge_state.refusal_to_string refusal
  | Permission_set_unreadable error ->
    "the permission set record cannot be read: " ^ Authz_permission_set_event.error_to_string error
  | Permission_set_attachment_unreadable error ->
    "the permission set attachment record cannot be read: "
    ^ Authz_permission_set_attachment_event.error_to_string error
  | Permission_set refusal -> Authz_permission_set_state.refusal_to_string refusal
  | Slack_link_unreadable error ->
    "the Slack link record cannot be read: " ^ Authz_slack_link_event.error_to_string error
  | Slack_link refusal -> Authz_slack_link_state.refusal_to_string refusal
  | Slack_guest_unreadable error ->
    "the Slack guest record cannot be read: " ^ Authz_slack_guest_event.error_to_string error
  | Slack_guest refusal -> Authz_slack_guest_state.refusal_to_string refusal
;;

type applied =
  { state : t
  ; high_water : Authz_external_store.Change.t option
  }

(* A mode event is an intent of the external store (design 8.2). *)
let mode_event state (record : R.t) =
  match Authz_mode_event.of_body record.R.body with
  | Error error -> Error (Mode_event_unreadable error)
  | Ok ({ Authz_mode_event.event; workspace_id } as mode_event) ->
    (match Authz_mode_state.apply state.mode mode_event with
     | Ok mode ->
       Ok
         { state = { state with mode }
         ; high_water = Some (Authz_external_store.Change.Mode { event; workspace_id })
         }
     | Error refusal -> Error (Mode refusal))
;;

(* A way in names only a permission set that exists: an admission through any
   other is refused, so nobody could join. It is asked once the layer of the
   record took it, so an author who may not write the record learns nothing of
   the sets. *)
let check_named_set state permission_set_id =
  match Authz_permission_set_state.find state.permission_sets permission_set_id with
  | Some (_ : Authz_permission_set_state.permission_set) -> Ok ()
  | None ->
    Error (Permission_set (Authz_permission_set_state.Unknown_permission_set permission_set_id))
;;

(* An invitation raises no scoped epoch (design 8.1), so the external store
   takes no intent for its issue. Its revocation closes what the token opens
   (design 5.1-4), so it is a [Revoke] intent: a log restored from before it
   then disagrees with the store, and the invitation does not come back open. *)
let invite state (record : R.t) =
  match Authz_invite_event.of_body record.R.body with
  | Error error -> Error (Invite_unreadable error)
  | Ok event ->
    (match
       Authz_invite_state.apply
         state.invites
         ~author:record.R.author
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         event
     with
     | Ok invites ->
       let state = { state with invites } in
       (match event with
        | Authz_invite_event.Issued _ -> Ok { state; high_water = None }
        | Authz_invite_event.Issued_narrowed { permission_set_id; _ } ->
          Result.map
            (fun () -> { state; high_water = None })
            (check_named_set state permission_set_id)
        | Authz_invite_event.Revoked { invite_id } ->
          Ok
            { state
            ; high_water =
                Some
                  (Authz_external_store.Change.Authz
                     { event = Authz_external_store.Change.Revoke
                     ; subject = Authz_records.Subject.Invite invite_id
                     })
            })
     | Error refusal -> Error (Invite refusal))
;;

(* A registration raises no scoped epoch, so the external store takes no intent
   for it: a log restored from before it loses the entry, which is the side that
   keeps the identity out. Its removal closes what the entry opens, so it is a
   [Revoke] intent, as the revocation of an invitation is (plan C2d): a log
   restored from before it then disagrees with the store, and the entry does not
   come back open. *)
let registration state (record : R.t) =
  match Authz_registration_event.of_body record.R.body with
  | Error error -> Error (Registration_unreadable error)
  | Ok event ->
    (match
       Authz_registration_state.apply
         state.registrations
         ~author:record.R.author
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         ~is_bound:(fun identity ->
           Option.is_some (Authz_principal_state.find_identity state.principals identity))
         event
     with
     | Ok registrations ->
       let state = { state with registrations } in
       (match event with
        | Authz_registration_event.Registered _ -> Ok { state; high_water = None }
        | Authz_registration_event.Registered_narrowed { permission_set_id; _ } ->
          Result.map
            (fun () -> { state; high_water = None })
            (check_named_set state permission_set_id)
        | Authz_registration_event.Removed { registration_id } ->
          Ok
            { state
            ; high_water =
                Some
                  (Authz_external_store.Change.Authz
                     { event = Authz_external_store.Change.Revoke
                     ; subject = Authz_records.Subject.Registration registration_id
                     })
            })
     | Error refusal -> Error (Registration refusal))
;;

(* The latest time of the log, when [record] comes before it. An admission is
   judged against the expiry of its invitation with its own time, so a time
   before a record already read would let a clock set back spend an invitation
   that the log shows had expired. *)
let latest_after state (record : R.t) =
  match state.latest_at_ms with
  | Some latest_at_ms when record.R.at_ms < latest_at_ms -> Some latest_at_ms
  | Some (_ : int) | None -> None
;;

(* The subject whose given-up revocation keeps an admission out: the invitation
   or the registration it spends (design 4.5). *)
let subject_of_through = function
  | Authz_admission_event.Invite invite_id -> Authz_records.Subject.Invite invite_id
  | Authz_admission_event.Registration registration_id ->
    Authz_records.Subject.Registration registration_id
;;

(* An admission spends a token or an allowlist entry that opens once (design
   5.1-3) and makes a principal; an Admin invitation also makes an Admin
   assignment, which raises the role epoch of that principal (design 8.1). A log
   restored from before the admission would open what it spent again, so every
   admission is a [Grant] on the principal it makes, and the restored log
   disagrees with the store. The permission set that the way in names is put on
   the person in the same step, so no state has the person without it. *)
let admission state ~workspace_id (record : R.t) =
  match Authz_admission_event.of_body record.R.body, latest_after state record with
  | Error error, (_ : int option) -> Error (Admission_unreadable error)
  | Ok (_ : Authz_admission_event.t), Some latest_at_ms ->
    Error (Admission_behind_log { at_ms = record.R.at_ms; latest_at_ms })
  | Ok event, None
    when is_held state (subject_of_through event.Authz_admission_event.through) ->
    Error (Revocation_pending (subject_of_through event.Authz_admission_event.through))
  | Ok event, None ->
    (match
       Authz_principal_state.admit
         state.principals
         ~invites:state.invites
         ~registrations:state.registrations
         ~workspace_id
         ~author:record.R.author
         ~at_ms:record.R.at_ms
         event
     with
     | Error refusal -> Error (Admission refusal)
     | Ok { Authz_principal_state.principals; invites; registrations; role = _; narrowed_to } ->
       let user_id = event.Authz_admission_event.user_id in
       let permission_sets =
         match narrowed_to with
         | None -> Ok state.permission_sets
         | Some permission_set_id ->
           Authz_permission_set_state.add_holder state.permission_sets user_id permission_set_id
       in
       (match permission_sets with
        | Error refusal -> Error (Permission_set refusal)
        | Ok permission_sets ->
          Ok
            { state = { state with principals; invites; registrations; permission_sets }
            ; high_water =
                Some
                  (Authz_external_store.Change.Authz
                     { event = Authz_external_store.Change.Grant
                     ; subject =
                         Authz_records.Subject.Principal (Authz_types.Principal.Human user_id)
                     })
            }))
;;

(* A person who is stopped comes back as themselves, and not with the cookies and
   the tokens they had: one of those can be the reason they were stopped. They
   sign in again and issue new tokens. The invitations they issued end with
   those, as whoever held a cookie of theirs could have issued one. No record is
   refused for this, so a log that ends such a session or PAT later, or lets a
   person join through such an invitation, reads as it did. *)
let cut_off state user_id =
  { state with
    sessions = Authz_session_state.cut_off state.sessions user_id
  ; pats = Authz_pat_state.cut_off state.pats user_id
  ; invites = Authz_invite_state.cut_off state.invites user_id
  }
;;

(* An Admin assignment raises the role epoch of its principal when it is made
   and lowers it when it ends (design 8.1). A grant is a [Grant] on that
   principal, as an admission through an Admin invitation is, so a log
   restored from before the grant disagrees with the store; the end is a
   [Revoke]. The invitations of the person end with the role, whatever the
   cause: only an Admin issues one. *)
let admin_assignment state (record : R.t) =
  match Authz_admin_event.of_body record.R.body with
  | Error error -> Error (Admin_assignment_unreadable error)
  | Ok (Authz_admin_event.Granted { user_id }) ->
    (match
       Authz_principal_state.grant_admin state.principals ~author:record.R.author ~held:(person_held state) ~user_id
     with
     | Error refusal -> Error (Admin_grant refusal)
     | Ok principals ->
       Ok
         { state = { state with principals }
         ; high_water =
             Some
               (Authz_external_store.Change.Authz
                  { event = Authz_external_store.Change.Grant
                  ; subject = Authz_records.Subject.Principal (Authz_types.Principal.Human user_id)
                  })
         })
  | Ok (Authz_admin_event.Revoked { user_id; cause }) ->
    let event = Authz_external_store.Change.Revoke in
    let subject = Authz_records.Subject.Principal (Authz_types.Principal.Human user_id) in
    (match
       Authz_principal_state.revoke_admin
         state.principals
         ~author:record.R.author
         ~held:(person_held state)
         ~given_up:(is_change_held state event subject)
         ~user_id
     with
     | Error refusal -> Error (Admin_assignment refusal)
     | Ok principals ->
       let state = { state with principals } in
       Ok
         { state =
             (match cause with
              | Authz_admin_event.Security_incident -> cut_off state user_id
              | Authz_admin_event.Operational ->
                { state with invites = Authz_invite_state.cut_off state.invites user_id })
         ; high_water = Some (Authz_external_store.Change.Authz { event; subject })
         })
;;

(* The grants of the Keepers a deleted person owned end with them, and so do
   the blocks of their given-up revocations (design 8.3): nobody could close
   those any more, as a revocation of an ended grant is refused and an Admin
   cancel finds no owner behind a grant. *)
let forget_guests_of state user_id =
  let keepers =
    List.map
      (fun ((_ : Authz_types.Keeper_id.t), (keeper : Authz_keeper_state.keeper)) ->
        keeper.Authz_keeper_state.engine_name)
      (Authz_keeper_state.owned_by state.keepers user_id)
  in
  let ended =
    List.concat_map
      (fun engine_name ->
        List.map fst (Authz_slack_guest_state.grants_of_keeper state.slack_guests engine_name))
      keepers
  in
  let ends (held : held) =
    List.exists
      (fun grant_id ->
        Authz_records.Subject.equal held.subject (Authz_records.Subject.Slack_guest_grant grant_id))
      ended
  in
  ( List.fold_left Authz_slack_guest_state.forget_keeper state.slack_guests keepers
  , List.filter (fun held -> not (ends held)) state.revocation_pending )
;;

(* A disable and a deletion end what the principal may do, so each is an intent
   on the principal (design 8.1, principal_epoch), and each ends the sessions,
   the PATs and the invitations it had ({!cut_off}). An enable lets the
   principal act again, raises no epoch, and has none: a log restored from
   before it leaves the principal disabled. *)
let principal_event state (record : R.t) =
  match Authz_principal_event.of_body record.R.body with
  | Error error -> Error (Principal_unreadable error)
  | Ok event ->
    (match
       Authz_principal_state.apply_event state.principals ~author:record.R.author ~held:(person_held state) event
     with
     | Error refusal -> Error (Principal_event refusal)
     | Ok principals ->
       let user_id = Authz_principal_event.user_id event in
       (* A deleted principal holds no permission set any more (RFC
          a-person-is-narrowed-inside-their-role 2.4), its Slack accounts
          act as nobody, free for the person who joins in its place, and
          its Keepers have no Slack guest any more: no detachment, unlink
          or revocation is written, and the same id never joins again. *)
       let permission_sets, slack_links, (slack_guests, revocation_pending) =
         match event with
         | Authz_principal_event.Deleted _ ->
           ( Authz_permission_set_state.forget_holder state.permission_sets user_id
           , Authz_slack_link_state.forget_owner state.slack_links user_id
           , forget_guests_of state user_id )
         | Authz_principal_event.Disabled _ | Authz_principal_event.Enabled _ ->
           state.permission_sets, state.slack_links, (state.slack_guests, state.revocation_pending)
       in
       let subject = Authz_records.Subject.Principal (Authz_types.Principal.Human user_id) in
       let change authz_event = Some (Authz_external_store.Change.Authz { event = authz_event; subject }) in
       let state =
         { state with principals; permission_sets; slack_links; slack_guests; revocation_pending }
       in
       let state, high_water =
         match event with
         | Authz_principal_event.Disabled _ ->
           cut_off state user_id, change Authz_external_store.Change.Disable
         | Authz_principal_event.Deleted _ ->
           cut_off state user_id, change Authz_external_store.Change.Delete
         | Authz_principal_event.Enabled _ -> state, None
       in
       Ok { state; high_water })
;;

(* Who let in what a subject is about: the local operator, which is not an
   Admin, or an Admin, who is then not eligible to cancel its block. *)
type owner =
  | Local_operator_owned
  | Admin_owned of Authz_types.User_id.t

let owner_of_issuer = function
  | Authz_invite_state.Local_operator_issued -> Local_operator_owned
  | Authz_invite_state.Admin_issued user_id -> Admin_owned user_id
;;

(* Who stands behind a subject (design 4.1): the issuer of the invitation that
   is the subject and the Admin who wrote the registration that is the subject,
   their owners, or the issuer of the invitation or the writer of the
   registration a human principal joined through, its original approver. An
   admission through an invitation also spends the open registration of the
   identity, so the invitation is read first: it is the way the person came
   in. The first stage has no manager, and the beneficiary is the subject or
   the person an open invitation or registration is for, who has not joined
   and writes nothing. Nobody stands behind any other subject yet.

   Nobody cancels the block of a session (plan C3): the session does not act
   while it is blocked, its owner closes the block by signing out again, and a
   new sign-in of the browser closes it by ending the session. Lifting it would
   only bring back a session that its owner meant to end. Nor the block of a
   Keeper conversation whose purge was given up (plan S1b-3c): it is not read
   while blocked, and its owner closes the block by asking for the purge
   again. Lifting it would only bring back what its owner meant to delete. Nor
   the block of a provider account whose purge was given up (RFC
   a-persons-api-key-is-their-own-provider-account 3.6), for the same reason:
   no turn spends the account while it is blocked, and its owner closes the
   block by asking for the purge again. The log has no start of that purge, so
   a start of the server finds none to end, and the key of the account stays
   on disk until its owner asks again. Nor the block of one whose key
   replacement was given up (the same RFC, 3.7): its owner closes it by
   asking for the replacement again, or removes the account. Nor the block of
   a Slack link whose unlink was given up (user decision 2026-12-14): the
   Slack account acts as nobody while it is blocked, and its owner closes the
   block by unlinking again. Lifting it would only bring back a link that its
   owner meant to end. Nor the block of a Slack guest grant whose revocation
   was given up (the same decision), for the same reason: the owner of its
   Keeper, or an Admin for an Operator Keeper, closes it by revoking
   again. Nor the block of a permission set whose revision was given up: the
   set keeps no permission while it is blocked, and an Admin closes it by
   revising the set again. *)
let owner_behind state = function
  | Authz_records.Subject.Invite invite_id ->
    Option.map
      (fun (invitation : Authz_invite_state.invitation) ->
        owner_of_issuer invitation.Authz_invite_state.issuer)
      (Authz_invite_state.find state.invites invite_id)
  | Authz_records.Subject.Registration registration_id ->
    Option.map
      (fun (registration : Authz_registration_state.registration) ->
        Admin_owned registration.Authz_registration_state.registrar)
      (Authz_registration_state.find state.registrations registration_id)
  | Authz_records.Subject.Principal (Authz_types.Principal.Human user_id) ->
    (match Authz_invite_state.find_consumed_by state.invites user_id with
     | Some ((_ : Authz_types.Invite_id.t), invitation) ->
       Some (owner_of_issuer invitation.Authz_invite_state.issuer)
     | None ->
       Option.map
         (fun ((_ : Authz_types.Registration_id.t), (registration : Authz_registration_state.registration)) ->
           Admin_owned registration.Authz_registration_state.registrar)
         (Authz_registration_state.find_consumed_by state.registrations user_id))
  | Authz_records.Subject.Principal (Authz_types.Principal.Service _)
  | Authz_records.Subject.Grant _
  | Authz_records.Subject.Session _
  | Authz_records.Subject.Pat _
  | Authz_records.Subject.Service_credential _
  | Authz_records.Subject.Player_credential _
  | Authz_records.Subject.Credential _
  | Authz_records.Subject.Runtime _
  | Authz_records.Subject.Keeper_conversation _
  | Authz_records.Subject.Slack_link _
  | Authz_records.Subject.Slack_guest_grant _ -> None
  | Authz_records.Subject.Policy _ | Authz_records.Subject.Permission_set _ -> None
;;

(* The Admin who granted a human principal its Admin assignment stands behind
   that principal as the approver of its join does: an Admin invitation makes
   its issuer both, and a grant makes its writer the second. *)
let granted_by state subject canceller =
  match subject with
  | Authz_records.Subject.Principal (Authz_types.Principal.Human user_id) ->
    (match Authz_principal_state.admin_granter state.principals user_id with
     | Some granter -> Authz_types.User_id.equal granter canceller
     | None -> false)
  | Authz_records.Subject.Principal (Authz_types.Principal.Service _)
  | Authz_records.Subject.Invite _
  | Authz_records.Subject.Registration _
  | Authz_records.Subject.Grant _
  | Authz_records.Subject.Session _
  | Authz_records.Subject.Pat _
  | Authz_records.Subject.Service_credential _
  | Authz_records.Subject.Player_credential _
  | Authz_records.Subject.Credential _
  | Authz_records.Subject.Runtime _
  | Authz_records.Subject.Keeper_conversation _
  | Authz_records.Subject.Slack_link _
  | Authz_records.Subject.Slack_guest_grant _
  | Authz_records.Subject.Policy _
  | Authz_records.Subject.Permission_set _ -> false
;;

(* An eligible Admin lifts one block (design 8.3). The canceller is never the
   subject: a principal whose reduction is held is an author that
   [author_refusal] refuses before this. A cancel raises no epoch, so the store
   takes no intent for it: a log cut back to before it brings the block back,
   which is the side that stops the subject. *)
let cancel state (record : R.t) =
  match Authz_cancel_event.of_body record.R.body with
  | Error error -> Error (Cancel_unreadable error)
  | Ok { Authz_cancel_event.aborted; subject } ->
    (match record.R.author with
     | Authz_records.Author.Authenticated (Authz_types.Principal.Human canceller)
       when Authz_principal_state.is_admin state.principals canceller ->
       (match List.find_opt (fun held -> R.Hash.equal held.aborted aborted) state.revocation_pending with
        | None -> Error (Cancel_not_held aborted)
        | Some held when not (Authz_records.Subject.equal held.subject subject) ->
          Error (Cancel_subject_differs { aborted; named = subject; held = held.subject })
        | Some (_ : held) ->
          (match owner_behind state subject with
           | None -> Error (Cancel_owner_unknown subject)
           | Some (Admin_owned owner) when Authz_types.User_id.equal owner canceller ->
             Error (Canceller_owns_the_subject subject)
           | Some (Admin_owned _ | Local_operator_owned) when granted_by state subject canceller ->
             Error (Canceller_owns_the_subject subject)
           | Some (Admin_owned _ | Local_operator_owned) ->
             Ok
               { state =
                   { state with
                     revocation_pending =
                       List.filter
                         (fun held -> not (R.Hash.equal held.aborted aborted))
                         state.revocation_pending
                   }
               ; high_water = None
               }))
     | Authz_records.Author.Authenticated (Authz_types.Principal.Human _ | Authz_types.Principal.Service _)
     | Authz_records.Author.Local_operator
     | Authz_records.Author.System_cron
     | Authz_records.Author.System_maintenance -> Error (Canceller_is_not_an_admin record.R.author))
;;

(* A sign-out, an Admin who ends the session of another, and a sign-in that ends
   the session its browser held, end a session, which raises
   auth_binding_epoch (design 8.1). So each is a [Revoke]
   intent on the session it ends: a log restored from before it disagrees with
   the store, and the session does not act again. A sign-in that ends nothing
   takes no intent: cut back, the session is gone and its browser signs in
   again. *)
let session state (record : R.t) =
  match Authz_session_event.of_body record.R.body with
  | Error error -> Error (Session_unreadable error)
  | Ok event ->
    (match
       Authz_session_state.apply
         state.sessions
         ~author:record.R.author
         ~at_ms:record.R.at_ms
         ~is_active:(Authz_principal_state.is_active state.principals)
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         event
     with
     | Error refusal -> Error (Session refusal)
     | Ok sessions ->
       let ended session_id =
         Some (C.Authz { event = C.Revoke; subject = Authz_records.Subject.Session session_id })
       in
       let high_water =
         match event with
         | Authz_session_event.Issued { replaces = Some replaced; _ } -> ended replaced
         | Authz_session_event.Issued { replaces = None; _ } -> None
         | Authz_session_event.Revoked { session_id } -> ended session_id
       in
       Ok { state = { state with sessions }; high_water })
;;

(* An unlink ends what the link lets in: the Slack account no longer acts as
   its owner. So it is a [Revoke] intent on the link (design 8.2), as a
   sign-out is on its session: a log restored from before the unlink
   disagrees with the store, and the link does not come back. A link takes
   no intent: cut back to before it, the link is gone, and the Slack account
   acts as nobody until its owner links it again. *)
let slack_link state (record : R.t) =
  match Authz_slack_link_event.of_body record.R.body with
  | Error error -> Error (Slack_link_unreadable error)
  | Ok (Authz_slack_link_event.Registered { link_id; _ })
    when is_held state (Authz_records.Subject.Slack_link link_id) ->
    Error (Revocation_pending (Authz_records.Subject.Slack_link link_id))
  | Ok ((Authz_slack_link_event.Linked _ | Registered _ | Unlinked _) as event) ->
    (match
       Authz_slack_link_state.apply ~manager:(slack_manager state) ~record_hash:record.R.hash
         state.slack_links
         ~author:record.R.author
         ~is_active:(Authz_principal_state.is_active state.principals)
         event
     with
     | Error refusal -> Error (Slack_link refusal)
     | Ok slack_links ->
       let high_water =
         match event with
         | Authz_slack_link_event.Linked _ -> None
         | Authz_slack_link_event.Registered { link_id; _ } ->
           (* Restoring the pre-registration log must not reopen a Keeper
              to a different first owner. *)
           Some (C.Authz { event = C.Grant; subject = Authz_records.Subject.Slack_link link_id })
         | Authz_slack_link_event.Unlinked { link_id } ->
           Some (C.Authz { event = C.Revoke; subject = Authz_records.Subject.Slack_link link_id })
       in
       Ok { state = { state with slack_links }; high_water })
;;

(* A Keeper as a Slack guest grant reads it: a Person Keeper and its owner,
   or a registered Operator Keeper. *)
let guest_keeper state engine_name =
  match
    Authz_keeper_state.engine_owner state.keepers (Authz_types.Engine_name.to_string engine_name)
  with
  | Some Authz_keeper_state.Operator -> Some Authz_slack_guest_state.Operator_keeper
  | Some (Authz_keeper_state.Person (owner, (_ : Authz_types.Keeper_id.t))) ->
    Some (Authz_slack_guest_state.Person_keeper owner)
  | None -> None
;;

(* A revocation ends what the grant lets in: the Slack person or channel no
   longer talks to the Keeper. So it is a [Revoke] intent on the grant
   (design 8.2), as an unlink is on its link: a log restored from before the
   revocation disagrees with the store, and the grant does not come back. A
   grant takes no intent: cut back to before it, the grant is gone, and the
   guest talks to the Keeper no more until it is granted again. *)
let slack_guest state (record : R.t) =
  match Authz_slack_guest_event.of_body record.R.body with
  | Error error -> Error (Slack_guest_unreadable error)
  | Ok event ->
    (* A redeemed code belongs to the exact owner link that issued it.
       After re-linking the same account, the owner may still remove stale
       grants, but may not redeem a code from the previous link. *)
    let by_owner engine_name required_link =
      match record.R.author, slack_owner state engine_name with
      | Authz_records.Author.Authenticated (Human author), Some (binding, account)
        when Option.fold ~none:true ~some:(Authz_record.Hash.equal binding.owner_link) required_link
             && Authz_types.User_id.equal author account.owner -> Ok ()
      | Authz_records.Author.Authenticated (Human author), (Some _ | None) ->
        Error (Slack_guest (Not_keeper_owner { author; engine_name }))
      | (Authenticated (Service _) | Local_operator | System_cron | System_maintenance), _ ->
        Error (Slack_guest (Not_a_guest_author record.R.author))
    in
    let invitation =
      match event with
      | Authz_slack_guest_event.Granted
          { engine_name; subject = By_code { owner_link; _ }; _ } ->
        by_owner engine_name (Some owner_link)
      | Revoked { grant_id } ->
        (match Authz_slack_guest_state.find state.slack_guests grant_id with
         | Some { engine_name; subject = By_code _ } ->
           (match guest_keeper state engine_name with
            (* The registered owner may be away, so every active Admin ends a
               guest of an Operator Keeper. [Authz_slack_guest_state.apply]
               asks for the role. *)
            | Some Authz_slack_guest_state.Operator_keeper -> Ok ()
            | Some (Authz_slack_guest_state.Person_keeper (_ : Authz_types.User_id.t)) | None ->
              by_owner engine_name None)
         | Some { subject = Person _ | Channel _; _ } | None -> Ok ())
      | Granted { subject = Person _ | Channel _; _ } -> Ok ()
    in
    (match invitation with
     | Error refusal -> Error refusal
     | Ok () ->
    (match
       Authz_slack_guest_state.apply
         state.slack_guests
         ~author:record.R.author
         ~at_ms:record.R.at_ms
         ~is_active:(Authz_principal_state.is_active state.principals)
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         ~keeper_of:(guest_keeper state)
         event
     with
     | Error refusal -> Error (Slack_guest refusal)
     | Ok slack_guests ->
       let high_water =
         match event with
         | Authz_slack_guest_event.Granted _ -> None
         | Authz_slack_guest_event.Revoked { grant_id } ->
           Some
             (C.Authz
                { event = C.Revoke; subject = Authz_records.Subject.Slack_guest_grant grant_id })
       in
       Ok { state = { state with slack_guests }; high_water }))
;;

(* The revocation of a PAT or a Service credential raises auth_binding_epoch
   (design 8.1), so it is a [Revoke] intent on the credential: a log restored
   from before it disagrees with the store, and the credential does not act
   again. An issue takes no intent: cut back, the credential is gone and its
   token reads as no credential. *)
let pat state (record : R.t) =
  match Authz_pat_event.of_body record.R.body with
  | Error error -> Error (Pat_unreadable error)
  | Ok event ->
    (match
       Authz_pat_state.apply
         state.pats
         ~author:record.R.author
         ~at_ms:record.R.at_ms
         ~is_active:(fun user_id ->
           Authz_principal_state.is_active state.principals user_id
           && not (Authz_principal_state.has_player_assignment state.principals user_id))
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         event
     with
     | Error refusal -> Error (Pat refusal)
     | Ok pats ->
       let high_water =
         match event with
         | Authz_pat_event.Issued _ -> None
         | Authz_pat_event.Revoked { pat_id } ->
           Some (C.Authz { event = C.Revoke; subject = Authz_records.Subject.Pat pat_id })
       in
       Ok { state = { state with pats }; high_water })
;;

let service_credential state (record : R.t) =
  match Authz_service_credential_event.of_body record.R.body with
  | Error error -> Error (Service_credential_unreadable error)
  | Ok event ->
    (match
       Authz_service_credential_state.apply
         state.service_credentials
         ~author:record.R.author
         ~at_ms:record.R.at_ms
         event
     with
     | Error refusal -> Error (Service_credential refusal)
     | Ok service_credentials ->
       let high_water =
         match event with
         | Authz_service_credential_event.Issued _ -> None
         | Authz_service_credential_event.Revoked { credential_id } ->
           Some
             (C.Authz
                { event = C.Revoke
                ; subject = Authz_records.Subject.Service_credential credential_id
                })
       in
       Ok { state = { state with service_credentials }; high_water })
;;

let player_credential state (record : R.t) =
  match Authz_player_credential_event.of_body record.R.body with
  | Error error -> Error (Player_credential_unreadable error)
  | Ok event ->
    (match
       Authz_player_credential_state.apply
         state.player_credentials
         ~author:record.R.author
         ~at_ms:record.R.at_ms
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         event
     with
     | Error refusal -> Error (Player_credential refusal)
     | Ok player_credentials ->
       let high_water =
         match event with
         | Authz_player_credential_event.Issued _ -> None
         | Authz_player_credential_event.Revoked { credential_id } ->
           Some
             (C.Authz
                { event = C.Revoke
                ; subject = Authz_records.Subject.Player_credential credential_id
                })
       in
       Ok { state = { state with player_credentials }; high_water })
;;

(* A link takes no intent: cut back to before it, the account has no owner,
   and no Runtime may spend it. A replacement of a key is a reduction of the
   credential (design 8.2): cut back to before it, the key before it would be
   the key of the account again. *)
let provider_account state (record : R.t) =
  match Authz_provider_account_event.of_body record.R.body with
  | Error error -> Error (Provider_account_unreadable error)
  | Ok event ->
    (match
       Authz_provider_account_state.apply
         state.provider_accounts
         ~author:record.R.author
         ~is_active:(Authz_principal_state.is_active state.principals)
         ~removal:(provider_account_removal state)
         event
     with
     | Error refusal -> Error (Provider_account refusal)
     | Ok provider_accounts ->
       let high_water =
         match event with
         | Authz_provider_account_event.Linked _ | Authz_provider_account_event.Key_linked _ -> None
         | Authz_provider_account_event.Key_replaced
             { provider_account_id; user_id = _; generation = _ } ->
           Some
             (C.Authz
                { event = C.Credential_replace
                ; subject = Authz_records.Subject.Credential provider_account_id
                })
       in
       Ok { state = { state with provider_accounts }; high_water })
;;

(* A Runtime takes no intent either: cut back to before it, the Runtime and its
   Self grant are not there, and no Keeper turn runs on it. *)
let runtime state (record : R.t) =
  match Authz_runtime_event.of_body record.R.body with
  | Error error -> Error (Runtime_unreadable error)
  | Ok (Authz_runtime_event.Made { grant_id; _ } as event) ->
    (match
       Authz_runtime_state.apply
         state.runtimes
         ~author:record.R.author
         ~is_active:(Authz_principal_state.is_active state.principals)
         ~account_owner:(Authz_provider_account_state.owner state.provider_accounts)
         event
     with
     | Error refusal -> Error (Runtime refusal)
     | Ok runtimes ->
       if Authz_runtime_grant_state.mem state.runtime_grants grant_id
       then Error (Runtime (Authz_runtime_state.Grant_named_before grant_id))
       else Ok { state = { state with runtimes }; high_water = None })
;;

(* Issuing a delegated grant takes no intent: a log restored from before it
   has no grant. Only the Runtime owner may grant, and only one live delegated
   grant may exist per (grantee, Runtime) pair (design 4.2-1, RFC
   a-person-is-narrowed-inside-their-role 3.1). *)
let runtime_grant state (record : R.t) =
  match Authz_runtime_grant_event.of_body record.R.body with
  | Error error -> Error (Runtime_grant_unreadable error)
  | Ok
      (Authz_runtime_grant_event.Delegated_granted
         { grant_id; runtime_id; grantee; allowed_effects; expires_at_ms }) ->
    (match record.R.author with
     | Authz_records.Author.Authenticated (Authz_types.Principal.Human author) ->
       if not (Authz_principal_state.is_active state.principals author)
       then Error (Runtime_grant (Grant_author_not_active author))
       else (
         match Authz_runtime_state.find state.runtimes runtime_id with
         | None -> Error (Runtime_grant (Not_the_runtime_owner { runtime_id; author }))
         | Some runtime
           when not (Authz_types.User_id.equal runtime.Authz_runtime_state.owner author) ->
           Error (Runtime_grant (Not_the_runtime_owner { runtime_id; author }))
         | Some runtime ->
           if Authz_types.User_id.equal grantee author
           then Error (Runtime_grant (Cannot_grant_to_self author))
           else if not (Authz_principal_state.is_active state.principals grantee)
           then Error (Runtime_grant (Grantee_not_active grantee))
           else if Authz_principal_state.has_player_assignment state.principals grantee
           then Error (Runtime_grant (Grantee_is_player grantee))
           else if Authz_types.Effect.Set.is_empty allowed_effects
           then Error (Runtime_grant Empty_grant_effects)
           else if
             not
               (Authz_types.Effect.Set.subset
                  allowed_effects
                  runtime.Authz_runtime_state.self_effects)
           then Error (Runtime_grant (Effects_exceed_runtime { runtime_id }))
           else (
             let grantee_principal = Authz_types.Principal.Human grantee in
             match
               Authz_runtime_grant_state.find_for
                 state.runtime_grants
                 ~grantee:grantee_principal
                 ~runtime_id
             with
             | Some
                 { Authz_records.Runtime_grant.id = existing_id
                 ; status = Authz_records.Grant_status.Active
                 ; _
                 } ->
               Error
                 (Runtime_grant
                    (Active_grant_exists { grant_id = existing_id; runtime_id; grantee }))
             | Some
                 { Authz_records.Runtime_grant.status =
                     Authz_records.Grant_status.Revoked | Authz_records.Grant_status.Purged
                 ; _
                 }
             | None ->
               if Authz_runtime_state.mem_grant state.runtimes grant_id
               then Error (Runtime_grant (Grant_already_named grant_id))
               else (
                 let expires_at =
                   Option.map (fun ms -> Float.of_int ms /. 1000.) expires_at_ms
                 in
                 let grant : Authz_records.Runtime_grant.t =
                   { id = grant_id
                   ; runtime_id
                   ; grantee = grantee_principal
                   ; allowed_effects
                   ; status = Authz_records.Grant_status.Active
                   ; kind = Authz_records.Runtime_grant.Delegated { expires_at }
                   }
                 in
                 match Authz_runtime_grant_state.add state.runtime_grants grant with
                 | Error (Authz_runtime_grant_state.Already_named id) ->
                   Error (Runtime_grant (Grant_already_named id))
                 | Ok runtime_grants ->
                   Ok { state = { state with runtime_grants }; high_water = None })))
     | Authz_records.Author.Authenticated (Authz_types.Principal.Service _ as principal) ->
       Error (Runtime_grant (Grant_not_a_human principal))
     | ( Authz_records.Author.Local_operator
       | Authz_records.Author.System_cron
       | Authz_records.Author.System_maintenance ) as author ->
       Error (Runtime_grant (Not_a_grant_author author)))
;;

(* Revoking a grant reduces authority, so it writes a [Revoke] intent on
   [Subject.Grant grant_id]: a log restored from before the revocation
   disagrees with the store, and an aborted intent keeps the grant blocked
   until retried (design 8.2-8.3, RFC a-person-is-narrowed-inside-their-role 3.1). *)
let permission_revocation state (record : R.t) =
  match Authz_revocation_event.of_body record.R.body with
  | Error error -> Error (Permission_revocation_unreadable error)
  | Ok { Authz_revocation_event.subject } ->
    (match record.R.author with
     | Authz_records.Author.Authenticated (Authz_types.Principal.Human author) ->
       if not (Authz_principal_state.is_active state.principals author)
       then Error (Permission_revocation (Revocation_author_not_active author))
       else (
         match subject with
         | Authz_records.Subject.Grant grant_id ->
           (match Authz_runtime_grant_state.find state.runtime_grants grant_id with
            | None ->
              Error (Permission_revocation (Not_the_grant_owner { grant_id; author }))
            | Some grant ->
              (match
                 Authz_runtime_state.owner
                   state.runtimes
                   grant.Authz_records.Runtime_grant.runtime_id
               with
               | Some owner when Authz_types.User_id.equal owner author ->
                 (match Authz_runtime_grant_state.revoke state.runtime_grants grant_id with
                  | Error (Authz_runtime_grant_state.Unknown_grant id) ->
                    Error (Permission_revocation (Not_the_grant_owner { grant_id = id; author }))
                  | Error (Authz_runtime_grant_state.Grant_not_active id) ->
                    Error (Permission_revocation (Grant_already_revoked id))
                  | Ok runtime_grants ->
                    Ok
                      { state = { state with runtime_grants }
                      ; high_water =
                          Some
                            (C.Authz
                               { event = C.Revoke
                               ; subject = Authz_records.Subject.Grant grant_id
                               })
                      })
               | Some (_ : Authz_types.User_id.t) | None ->
                 Error (Permission_revocation (Not_the_grant_owner { grant_id; author }))))
         | ( Authz_records.Subject.Credential _
           | Authz_records.Subject.Principal _
           | Authz_records.Subject.Runtime _
           | Authz_records.Subject.Session _
           | Authz_records.Subject.Pat _
           | Authz_records.Subject.Service_credential _
           | Authz_records.Subject.Player_credential _
           | Authz_records.Subject.Invite _
           | Authz_records.Subject.Registration _
           | Authz_records.Subject.Policy _
           | Authz_records.Subject.Permission_set _
           | Authz_records.Subject.Keeper_conversation _
           | Authz_records.Subject.Slack_link _
           | Authz_records.Subject.Slack_guest_grant _ ) as other ->
           Error (Permission_revocation (Unsupported_revocation_subject other)))
     | Authz_records.Author.Authenticated (Authz_types.Principal.Service _ as principal) ->
       Error (Permission_revocation (Revocation_not_a_human principal))
     | ( Authz_records.Author.Local_operator
       | Authz_records.Author.System_cron
       | Authz_records.Author.System_maintenance ) as author ->
       Error (Permission_revocation (Not_a_revocation_author author)))
;;

let has_active_delegated_grant state ~grantee runtime_id =
  match
    Authz_runtime_grant_state.find_for
      state.runtime_grants
      ~grantee:(Authz_types.Principal.Human grantee)
      ~runtime_id
  with
  | Some { Authz_records.Runtime_grant.status = Authz_records.Grant_status.Active; _ } -> true
  | Some
      { Authz_records.Runtime_grant.status =
          Authz_records.Grant_status.Revoked | Authz_records.Grant_status.Purged
      ; _
      }
  | None -> false
;;

(* A Keeper takes no intent either: cut back to before its record, the Keeper
   has no owner, or no Runtime its turns run on. A readers change takes none
   too: a log restored from before an owner took their Keeper out of the
   shared pool puts it back in, unless a record that takes an intent came
   after the backup and the boot reads the restored log as uncertain (RFC
   keeper-events-reach-their-readers D6). *)
let keeper state (record : R.t) =
  match Authz_keeper_event.of_body record.R.body with
  | Error error -> Error (Keeper_unreadable error)
  | Ok event when Authz_keeper_event.record_kind event <> record.R.kind ->
    Error (Keeper_unreadable Authz_keeper_event.Wrong_record_kind)
  | Ok event ->
    (match
       Authz_keeper_state.apply
         state.keepers
         ~author:record.R.author
         ~is_active:(Authz_principal_state.is_active state.principals)
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         ~runtime_owner:(Authz_runtime_state.owner state.runtimes)
         ~has_delegated_grant:(has_active_delegated_grant state)
         event
     with
     | Error refusal -> Error (Keeper refusal)
     | Ok keepers -> Ok { state = { state with keepers }; high_water = None })
;;

(* The start of a purge takes its target out of reads (design 8.5-1 and
   8.5-2), so it is a [Purge] intent on the target: a log restored from before
   it disagrees with the store, and the target does not read again. Its end
   takes no intent: cut back to before it, the purge is pending again, and the
   maintenance deletes once more. *)
let purge state (record : R.t) =
  match Authz_purge_event.of_body record.R.body with
  | Error error -> Error (Purge_unreadable error)
  | Ok event ->
    (match
       Authz_purge_state.apply
         state.purges
         ~author:record.R.author
         ~is_active:(Authz_principal_state.is_active state.principals)
         ~account_owner:(Authz_provider_account_state.owner state.provider_accounts)
         event
     with
     | Error refusal -> Error (Purge refusal)
     | Ok purges ->
       let high_water =
         match event with
         | Authz_purge_event.Purge_pending { target } ->
           Some (C.Authz { event = C.Purge; subject = Authz_purge_event.subject target })
         | Authz_purge_event.Purged _ | Authz_purge_event.Purge_failed _ -> None
       in
       Ok { state = { state with purges }; high_water })
;;

(* What the principal records say of a person who would hold a permission
   set. A deleted principal is not found. *)
let candidate state user_id : Authz_permission_set_state.candidate =
  let principals = state.principals in
  match Authz_principal_state.find principals user_id with
  | None -> Authz_permission_set_state.Absent
  | Some (_ : Authz_principal_state.principal) ->
    if Authz_principal_state.has_admin_assignment principals user_id
    then Authz_permission_set_state.Admin
    else if Authz_principal_state.has_player_assignment principals user_id
    then Authz_permission_set_state.Player
    else Authz_permission_set_state.Member
;;

(* A permission set narrows the people who hold it (RFC
   a-person-is-narrowed-inside-their-role 2.2), so a log that lost an attachment
   or a revision would give back what an Admin took away. Both are a
   [Policy_revoke] intent: an attachment on the person it narrows, a revision on
   the set. A revision has one whatever it allows, because an Admin who goes on
   with the set as it was closes the block of a given-up revision with one more
   revision. An attachment has one whatever the person held before it: another
   set, which it replaces, or this one, when it closes the block of a given-up
   attachment. A set that is made, deleted or detached has none: cut back to
   before it, nobody may do more. *)
let policy_revoked subject = Some (C.Authz { event = C.Policy_revoke; subject })

(* Nobody holds a deleted set or revises it, so nobody could close its blocks. *)
let forget_set_blocks state permission_set_id =
  let subject = Authz_records.Subject.Permission_set permission_set_id in
  { state with
    revocation_pending =
      List.filter
        (fun (held : held) -> not (Authz_records.Subject.equal held.subject subject))
        state.revocation_pending
  }
;;

let permission_set state (record : R.t) =
  match Authz_permission_set_event.of_body record.R.body with
  | Error error -> Error (Permission_set_unreadable error)
  | Ok event ->
    (match
       Authz_permission_set_state.apply_set
         state.permission_sets
         ~author:record.R.author
         ~at_ms:record.R.at_ms
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         ~ways_in:(ways_in state ~at_ms:record.R.at_ms)
         event
     with
     | Error refusal -> Error (Permission_set refusal)
     | Ok permission_sets ->
       let state = { state with permission_sets } in
       (match event with
        | Authz_permission_set_event.Created
            { permission_set_id = (_ : Authz_types.Permission_set_id.t)
            ; definition = (_ : Authz_permission_set_event.definition)
            } -> Ok { state; high_water = None }
        | Authz_permission_set_event.Revised
            { permission_set_id; definition = (_ : Authz_permission_set_event.definition) } ->
          Ok
            { state
            ; high_water = policy_revoked (Authz_records.Subject.Permission_set permission_set_id)
            }
        | Authz_permission_set_event.Deleted { permission_set_id } ->
          Ok { state = forget_set_blocks state permission_set_id; high_water = None }))
;;

let permission_set_attachment state (record : R.t) =
  match Authz_permission_set_attachment_event.of_body record.R.body with
  | Error error -> Error (Permission_set_attachment_unreadable error)
  | Ok event ->
    (match
       Authz_permission_set_state.apply_attachment
         state.permission_sets
         ~author:record.R.author
         ~is_admin:(Authz_principal_state.is_admin state.principals)
         ~candidate:(candidate state)
         event
     with
     | Error refusal -> Error (Permission_set refusal)
     | Ok permission_sets ->
       let high_water =
         match event with
         | Authz_permission_set_attachment_event.Attached
             { user_id; permission_set_id = (_ : Authz_types.Permission_set_id.t) } ->
           policy_revoked (Authz_records.Subject.Principal (Authz_types.Principal.Human user_id))
         | Authz_permission_set_attachment_event.Detached { user_id = (_ : Authz_types.User_id.t) } ->
           None
       in
       Ok { state = { state with permission_sets }; high_water })
;;

(* Every kind but a mode event is matched with the mode, so the branch of a
   kind says what a record of it means before the bootstrap, and a layer gets
   the workspace of the bootstrap only from a branch that has one. *)
let read state (record : R.t) =
  match record.R.kind, state.mode with
  | K.Mode_event, (Authz_mode_state.Not_bootstrapped | Multi_account _ | Off _) ->
    mode_event state record
  | K.Invite, Authz_mode_state.Multi_account _ -> invite state record
  | K.Invite, Authz_mode_state.Off _ -> Error (Accounts_off K.Invite)
  | K.Admission, Authz_mode_state.Multi_account workspace_id -> admission state ~workspace_id record
  | K.Admission, Authz_mode_state.Off _ -> Error (Accounts_off K.Admission)
  | K.Admin_assignment, Authz_mode_state.Multi_account _ -> admin_assignment state record
  | K.Admin_assignment, Authz_mode_state.Off _ -> Error (Accounts_off K.Admin_assignment)
  | K.Principal, Authz_mode_state.Multi_account _ -> principal_event state record
  | K.Principal, Authz_mode_state.Off _ -> Error (Accounts_off K.Principal)
  | K.Revocation_cancel, Authz_mode_state.Multi_account _ -> cancel state record
  | K.Revocation_cancel, Authz_mode_state.Off _ -> Error (Accounts_off K.Revocation_cancel)
  | K.Registration, Authz_mode_state.Multi_account _ -> registration state record
  | K.Registration, Authz_mode_state.Off _ -> Error (Accounts_off K.Registration)
  | K.Session, Authz_mode_state.Multi_account _ -> session state record
  | K.Session, Authz_mode_state.Off _ -> Error (Accounts_off K.Session)
  | K.Pat, Authz_mode_state.Multi_account _ -> pat state record
  | K.Pat, Authz_mode_state.Off _ -> Error (Accounts_off K.Pat)
  | K.Internal_service_credential, Authz_mode_state.Multi_account _ -> service_credential state record
  | K.Internal_service_credential, Authz_mode_state.Off _ ->
    Error (Accounts_off K.Internal_service_credential)
  | K.Player_credential, Authz_mode_state.Multi_account _ -> player_credential state record
  | K.Player_credential, Authz_mode_state.Off _ -> Error (Accounts_off K.Player_credential)
  | K.Provider_account, Authz_mode_state.Multi_account _ -> provider_account state record
  | K.Provider_account, Authz_mode_state.Off _ -> Error (Accounts_off K.Provider_account)
  | K.Runtime, Authz_mode_state.Multi_account _ -> runtime state record
  | K.Runtime, Authz_mode_state.Off _ -> Error (Accounts_off K.Runtime)
  | K.Runtime_grant, Authz_mode_state.Multi_account _ -> runtime_grant state record
  | K.Runtime_grant, Authz_mode_state.Off _ -> Error (Accounts_off K.Runtime_grant)
  | K.Permission_revocation, Authz_mode_state.Multi_account _ ->
    permission_revocation state record
  | K.Permission_revocation, Authz_mode_state.Off _ ->
    Error (Accounts_off K.Permission_revocation)
  | (K.Keeper | K.Operator_keeper), Authz_mode_state.Multi_account _ -> keeper state record
  | ((K.Keeper | K.Operator_keeper) as kind), Authz_mode_state.Off _ -> Error (Accounts_off kind)
  | K.Purge, Authz_mode_state.Multi_account _ -> purge state record
  | K.Purge, Authz_mode_state.Off _ -> Error (Accounts_off K.Purge)
  | K.Permission_set, Authz_mode_state.Multi_account _ -> permission_set state record
  | K.Permission_set_attachment, Authz_mode_state.Multi_account _ ->
    permission_set_attachment state record
  | ((K.Permission_set | K.Permission_set_attachment) as kind), Authz_mode_state.Off _ ->
    Error (Accounts_off kind)
  | K.Slack_link, Authz_mode_state.Multi_account _ -> slack_link state record
  | K.Slack_link, Authz_mode_state.Off _ -> Error (Accounts_off K.Slack_link)
  | K.Slack_guest, Authz_mode_state.Multi_account _ -> slack_guest state record
  | K.Slack_guest, Authz_mode_state.Off _ -> Error (Accounts_off K.Slack_guest)
  | ( ( K.Runtime_grant
      | K.Delegate_policy
      | K.Principal
      | K.Internal_service_credential
      | K.Player_credential
      | K.Permission_revocation
      | K.Trigger_evidence
      | K.Lease_terminal_evidence
      | K.Preauthorized_expiry
      | K.Local_recovery
      | K.Invite
      | K.Admission
      | K.Admin_assignment
      | K.Revocation_cancel
      | K.Registration
      | K.Session
      | K.Pat
      | K.Provider_account
      | K.Runtime
      | K.Keeper
      | K.Operator_keeper
      | K.Purge
      | K.Permission_set
      | K.Permission_set_attachment
      | K.Slack_link
      | K.Slack_guest ) as kind )
    , Authz_mode_state.Not_bootstrapped -> Error (Before_bootstrap kind)
  | ( ( K.Delegate_policy
      | K.Trigger_evidence
      | K.Lease_terminal_evidence
      | K.Preauthorized_expiry
      | K.Local_recovery ) as kind )
    , (Authz_mode_state.Multi_account _ | Off _) -> Error (Kind_not_read kind)
;;

(* A deleted principal, or one that is there and not active. A person who has
   not joined yet is neither, and writes their own admission. *)
let inactive principals user_id =
  Authz_principal_state.is_deleted principals user_id
  || (Option.is_some (Authz_principal_state.find principals user_id)
      && not (Authz_principal_state.is_active principals user_id))
;;

(* A principal whose revocation the store gave up writes nothing (design 8.3):
   an Admin whose assignment was being revoked neither invites nor revokes
   another Admin while the block stands. A disabled or deleted principal writes
   nothing either (design 4.1). *)
let author_refusal state (author : Authz_records.Author.t) =
  match author with
  | Authz_records.Author.Authenticated principal ->
    let subject = Authz_records.Subject.Principal principal in
    if is_held state subject
    then Some (Revocation_pending subject)
    else (
      match principal with
      | Authz_types.Principal.Human user_id when inactive state.principals user_id ->
        Some (Author_inactive user_id)
      | Authz_types.Principal.Human _ | Authz_types.Principal.Service _ -> None)
  | Authz_records.Author.Local_operator
  | Authz_records.Author.System_cron
  | Authz_records.Author.System_maintenance -> None
;;

(* Every record that is read moves the latest time, whatever its kind. *)
let later state (record : R.t) =
  match state.latest_at_ms with
  | Some latest_at_ms when latest_at_ms >= record.R.at_ms -> state
  | Some (_ : int) | None -> { state with latest_at_ms = Some record.R.at_ms }
;;

(* A record that makes a given-up reduction again closes its block (design
   8.3). The record names each block it closes, so a replay closes the same
   ones, and a log cut back to before it no longer closes them. *)
let close (applied : applied) (record : R.t) =
  match record.R.closes with
  | [] -> Ok applied.state
  | closes ->
    (match applied.high_water with
     | Some change when C.is_reduction change ->
       let held = closable applied.state change in
       (match List.find_opt (fun aborted -> not (List.exists (R.Hash.equal aborted) held)) closes with
        | Some aborted -> Error (Closes_not_held aborted)
        | None ->
          Ok
            { applied.state with
              revocation_pending =
                List.filter
                  (fun held -> not (List.exists (R.Hash.equal held.aborted) closes))
                  applied.state.revocation_pending
            })
     | Some (_ : C.t) | None -> Error Closes_without_reduction)
;;

let apply state (record : R.t) =
  match author_refusal state record.R.author with
  | Some refusal -> Error refusal
  | None ->
    let open Result.Syntax in
    let* applied = read state record in
    let* closed = close applied record in
    Ok { applied with state = later closed record }
;;

let closed_by (record : R.t) =
  match record.R.kind with
  | K.Revocation_cancel ->
    (match Authz_cancel_event.of_body record.R.body with
     | Ok { Authz_cancel_event.aborted; subject = _ } -> aborted :: record.R.closes
     | Error (_ : Authz_cancel_event.error) -> record.R.closes)
  | K.Runtime_grant
  | K.Delegate_policy
  | K.Principal
  | K.Internal_service_credential
  | K.Player_credential
  | K.Permission_revocation
  | K.Trigger_evidence
  | K.Lease_terminal_evidence
  | K.Preauthorized_expiry
  | K.Local_recovery
  | K.Mode_event
  | K.Invite
  | K.Admission
  | K.Admin_assignment
  | K.Registration
  | K.Session
  | K.Pat
  | K.Provider_account
  | K.Runtime
  | K.Keeper
  | K.Operator_keeper
  | K.Purge
  | K.Permission_set
  | K.Permission_set_attachment
  | K.Slack_link
  | K.Slack_guest -> record.R.closes
;;
