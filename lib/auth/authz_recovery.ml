(* See authz_recovery.mli. *)

module C = Authz_external_store.Change
module H = Authz_high_water
module R = Authz_record
module S = Authz_external_store
module Hashes = Set.Make (R.Hash)
module Principal = Authz_types.Principal
module Subject = Authz_records.Subject

type store =
  { path : Authz_install_record.Store_path.t
  ; state : S.State.t
  ; entries : S.entry list
  }

type verdict =
  | Agrees
  | Disagrees of
      { lost : C.t list
      ; unanswered : int
      ; reasons : H.reason * H.reason list
      }

type t =
  { state : Authz_state.t
  ; head : R.head
  ; compared : (store * verdict) list
  ; kept : C.t list
  ; dropped : C.t list
  ; entries : S.entry list
  }

(* A reduction that was given up, by the digest of the record it would have
   been. *)
type block =
  { aborted : R.Hash.t
  ; change : C.t
  }

type reading =
  { stores : (store * H.Probe.t) list
  ; reached : Authz_state.t
  ; end_of_log : R.head
  ; records : Hashes.t
  ; answers : (R.t * C.t) list  (* The records that take an answer, the last first. *)
  ; ended : block list  (* The blocks that a record closed or lifted, the last first. *)
  }

let init stores =
  { stores = List.map (fun (store : store) -> store, H.Probe.create store.state) stores
  ; reached = Authz_state.empty
  ; end_of_log = R.genesis
  ; records = Hashes.empty
  ; answers = []
  ; ended = []
  }
;;

(* The intent of a block that starts at [head]. *)
let intent_at head { aborted; change } =
  { S.previous_record_hash = R.head_hash head
  ; intended_next_record_digest = aborted
  ; change
  }
;;

let hold state head blocks =
  Authz_state.hold_revocations
    state
    (List.filter_map (fun block -> Authz_state.held_of_intent (intent_at head block)) blocks)
;;

(* The blocks that a record ends, as the record tells them. A record closes only
   blocks of the change it makes itself, so that change is read off the record
   without its [closes]. An Admin assignment that is not in force is revoked
   only to close such a block, and the refusal without one names it. A cancel
   names whom the block was about and not which change it was. It lifts the block
   of any, so [Revoke] stands for it. No branch answers for a record that is
   refused: {!step} applies the record next and gives the refusal. *)
let ended_by reading (record : R.t) =
  let revoke subject = C.Authz { event = C.Revoke; subject } in
  match record.R.closes with
  | _ :: _ as closes ->
    let all_of change = List.map (fun aborted -> { aborted; change }) closes in
    (match Authz_state.apply reading.reached (R.closing record ~closes:[]) with
     | Ok { Authz_state.high_water = Some change; state = _ } -> all_of change
     | Error (Authz_state.Admin_assignment (Authz_principal_state.Not_an_admin user_id)) ->
       all_of (revoke (Subject.Principal (Principal.Human user_id)))
     | Ok { Authz_state.high_water = None; state = _ } -> []
     | Error
         (Before_bootstrap _
         | Mode_event_unreadable _
         | Mode _
         | Invite_unreadable _
         | Invite _
         | Admission_unreadable _
         | Admission _
         | Revocation_pending _
         | Admin_assignment_unreadable _
         | Admin_assignment (Revoker_is_not_an_admin _ | Last_admin _)
         | Admin_grant _
         | Principal_unreadable _
         | Principal_event _
         | Author_inactive _
         | Accounts_off _
         | Kind_not_read _
         | Admission_behind_log _
         | Closes_without_reduction
         | Closes_not_held _
         | Cancel_unreadable _
         | Canceller_is_not_an_admin _
         | Cancel_not_held _
         | Cancel_subject_differs _
         | Canceller_owns_the_subject _
         | Cancel_owner_unknown _
         | Registration_unreadable _
         | Registration _
         | Session_unreadable _
         | Session _
         | Pat_unreadable _
         | Pat _
         | Service_credential_unreadable _
         | Service_credential _
         | Player_credential_unreadable _
         | Player_credential _
         | Provider_account_unreadable _
         | Provider_account _
         | Runtime_unreadable _
         | Runtime _
         | Runtime_grant_unreadable _
         | Runtime_grant _
         | Permission_revocation_unreadable _
         | Permission_revocation _
         | Keeper_unreadable _
         | Keeper _
         | Purge_unreadable _
         | Purge _
         | Permission_set_unreadable _
         | Permission_set_attachment_unreadable _
         | Permission_set _
         | Slack_link_unreadable _
         | Slack_link _
         | Slack_guest_unreadable _
         | Slack_guest _) -> [])
  | [] ->
    List.filter_map
      (fun aborted ->
        match Authz_cancel_event.of_body record.R.body with
        | Ok { Authz_cancel_event.subject; aborted = _ } ->
          Some { aborted; change = revoke subject }
        | Error (_ : Authz_cancel_event.error) -> None)
      (Authz_state.closed_by record)
;;

let step reading (record : R.t) =
  let ended = ended_by reading record in
  match Authz_state.apply (hold reading.reached reading.end_of_log ended) record with
  | Error refusal -> Error refusal
  | Ok { Authz_state.state; high_water } ->
    Ok
      { stores =
          List.map (fun (store, probe) -> store, H.Probe.add probe record ~high_water) reading.stores
      ; reached = state
      ; end_of_log = R.head_after record
      ; records = Hashes.add record.R.hash reading.records
      ; answers =
          (match high_water with
           | Some change -> (record, change) :: reading.answers
           | None -> reading.answers)
      ; ended = List.rev_append ended reading.ended
      }
;;

(* ---- the stores beside the log ---- *)

let is_of_workspace (state : Authz_state.t) (store : store) =
  match Authz_mode_state.workspace state.mode, S.State.workspace_id store.state with
  | Some log, Some store -> Authz_types.Workspace_id.equal log store
  | (Some _ | None), (Some _ | None) -> false
;;

(* The intents that a store answered, in order. A [Committed] answers the intent
   before it. *)
let answered (store : store) =
  let step (pending, answered) = function
    | S.Intent_pending intent -> Some intent, answered
    | S.Committed { record_hash = _ } -> None, Option.to_list pending @ answered
    | S.Aborted_intent (_ : S.intent) -> None, answered
  in
  let (_ : S.intent option), answered = List.fold_left step (None, []) store.entries in
  List.rev answered
;;

(* A store with no answer names no workspace, so it is not compared, and the
   judgment is never [Nothing_answered] here. *)
let verdict reading store probe =
  match H.settle_on_entry probe with
  | Ok (H.Answered (_ : H.settlement)) -> Some Agrees
  | Ok H.Nothing_answered -> None
  | Error reasons ->
    let found, lost =
      List.partition
        (fun (intent : S.intent) -> Hashes.mem intent.intended_next_record_digest reading.records)
        (answered store)
    in
    Some
      (Disagrees
         { lost = List.map (fun (intent : S.intent) -> intent.change) lost
         ; unanswered = List.length reading.answers - List.length found
         ; reasons
         })
;;

(* The reductions of the stores that the log neither holds nor names, each
   once. It does not matter whether the store answered one, gave it up or left
   it open: the log does not have it, and somebody asked for it. *)
let only_in_stores reading stores =
  let seen =
    List.fold_left (fun seen { aborted; _ } -> Hashes.add aborted seen) reading.records reading.ended
  in
  let add (seen, blocks) = function
    | S.Intent_pending { change; intended_next_record_digest = aborted; previous_record_hash = _ }
      when C.is_reduction change && not (Hashes.mem aborted seen) ->
      Hashes.add aborted seen, { aborted; change } :: blocks
    | S.Intent_pending (_ : S.intent) | S.Committed _ | S.Aborted_intent (_ : S.intent) ->
      seen, blocks
  in
  let (_ : Hashes.t), blocks =
    List.fold_left
      (fun found (store : store) -> List.fold_left add found store.entries)
      (seen, [])
      stores
  in
  List.rev blocks
;;

(* Whether the log has what a change is about. No record of this build is about
   a service principal or a policy, so the log cannot say of those, and the
   block stays. A guest grant that ended counts as gone: its revocation is
   refused, so nobody could close a block on it, and {!Authz_state} drops such a
   block as well. *)
let knows (state : Authz_state.t) = function
  | Subject.Principal (Principal.Human user_id)
  | Subject.Keeper_conversation { owner = user_id; conversation_id = _ } ->
    Option.is_some (Authz_principal_state.find state.principals user_id)
  | Subject.Session id -> Option.is_some (Authz_session_state.find state.sessions id)
  | Subject.Pat id -> Option.is_some (Authz_pat_state.find state.pats id)
  | Subject.Service_credential id ->
    Option.is_some (Authz_service_credential_state.find state.service_credentials id)
  | Subject.Player_credential id ->
    Option.is_some (Authz_player_credential_state.find state.player_credentials id)
  | Subject.Invite id -> Option.is_some (Authz_invite_state.find state.invites id)
  | Subject.Registration id ->
    Option.is_some (Authz_registration_state.find state.registrations id)
  | Subject.Credential id ->
    Option.is_some (Authz_provider_account_state.find state.provider_accounts id)
  | Subject.Runtime id -> Option.is_some (Authz_runtime_state.find state.runtimes id)
  | Subject.Grant id -> Authz_runtime_grant_state.mem state.runtime_grants id
  | Subject.Permission_set id ->
    Option.is_some (Authz_permission_set_state.find state.permission_sets id)
  | Subject.Slack_link id -> Authz_slack_link_state.mem state.slack_links id
  | Subject.Slack_guest_grant id ->
    Option.is_some (Authz_slack_guest_state.find state.slack_guests id)
  | Subject.Principal (Principal.Service _) | Subject.Policy _ -> true
;;

let is_about_the_log state { change; aborted = _ } =
  match change with
  | C.Authz { subject; event = _ } -> knows state subject
  | C.Mode _ -> false
;;

(* ---- the new store ---- *)

let answer ((record : R.t), change) =
  [ S.Intent_pending
      { S.previous_record_hash = record.R.previous_hash
      ; intended_next_record_digest = record.R.hash
      ; change
      }
  ; S.Committed { record_hash = record.R.hash }
  ]
;;

(* Every block starts at the end of the log, also one that an older store
   started earlier. A record between the two places can be by the person that
   the block is about, and a start would refuse the whole log at that record. A
   block that the log ends is held right before the record that ends it,
   wherever it starts ({!Authz_zone.Replay.step}). *)
let given_up head block =
  let intent = intent_at head block in
  [ S.Intent_pending intent; S.Aborted_intent intent ]
;;

let finish reading =
  let head = reading.end_of_log in
  let compared =
    List.filter_map
      (fun (store, probe) ->
        if is_of_workspace reading.reached store
        then Option.map (fun verdict -> store, verdict) (verdict reading store probe)
        else None)
      reading.stores
  in
  let kept, dropped =
    List.partition
      (is_about_the_log reading.reached)
      (only_in_stores reading (List.map fst compared))
  in
  let changes = List.map (fun { change; aborted = _ } -> change) in
  { state = hold reading.reached head kept
  ; head
  ; compared
  ; kept = changes kept
  ; dropped = changes dropped
  ; entries =
      List.concat_map answer (List.rev reading.answers)
      @ List.concat_map (given_up head) (List.rev_append reading.ended kept)
  }
;;

(* The record that an open intent follows can be one that takes no answer, so no
   store knows what went with it. An open intent whose place is still in the log
   says nothing, as its own record may never have been written. *)
let saw_a_longer_log = function
  | H.Commit_not_in_log (_ : R.Hash.t) | H.Intent_unplaced (_ : S.intent) -> true
  | H.Digest_differs { intent = _; found = _ } | H.Answers_differ { asked = _; answered = _ } ->
    false
;;

let newest t =
  let shows_a_lost_end = function
    | (_ : store), Agrees -> false
    | (_ : store), Disagrees { lost = _; unanswered = _; reasons = first, rest } ->
      List.exists saw_a_longer_log (first :: rest)
  in
  let agreeing = function
    | store, Agrees -> Some store
    | (_ : store), Disagrees _ -> None
  in
  if List.exists shows_a_lost_end t.compared then None else List.find_map agreeing t.compared
;;
