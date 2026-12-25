open Test_authz_state_fixture

module K = Authz_record.Kind

module M = Authz_mode_event
module Mode = Authz_mode_state
module R = Authz_record
module S = Authz_state

let other_workspace = id_of_string Authz_types.Workspace_id.of_string "workspace-2"

(* The kinds that no layer reads yet. *)
let other_kinds =
  List.filter
    (fun kind ->
      kind <> K.Mode_event
      && kind <> K.Invite
      && kind <> K.Admission
      && kind <> K.Admin_assignment
      && kind <> K.Principal
      && kind <> K.Revocation_cancel
      && kind <> K.Registration
      && kind <> K.Session
      && kind <> K.Pat
      && kind <> K.Provider_account
      && kind <> K.Runtime
      && kind <> K.Runtime_grant
      && kind <> K.Permission_revocation
      && kind <> K.Keeper
      && kind <> K.Operator_keeper
      && kind <> K.Player_credential
      && kind <> K.Purge
      && kind <> K.Permission_set
      && kind <> K.Permission_set_attachment
      && kind <> K.Slack_link
      && kind <> K.Slack_guest
      && kind <> K.Internal_service_credential)
    K.all

let switched_off () = step_ok (bootstrapped ()) (mode_record M.Off workspace)

(* ---- the mode events ---- *)

type expected =
  | Becomes of Mode.t
  | Out_of_order

let states = [ Mode.Not_bootstrapped; Mode.Multi_account workspace; Mode.Off workspace ]

(* Every pair of a state and an event, written out. *)
let pairs =
  [ Mode.Not_bootstrapped, M.Fresh_bootstrap, Becomes (Mode.Multi_account workspace)
  ; Mode.Not_bootstrapped, M.Off, Out_of_order
  ; Mode.Not_bootstrapped, M.Reactivate, Out_of_order
  ; Mode.Multi_account workspace, M.Fresh_bootstrap, Out_of_order
  ; Mode.Multi_account workspace, M.Off, Becomes (Mode.Off workspace)
  ; Mode.Multi_account workspace, M.Reactivate, Out_of_order
  ; Mode.Off workspace, M.Fresh_bootstrap, Out_of_order
  ; Mode.Off workspace, M.Off, Out_of_order
  ; Mode.Off workspace, M.Reactivate, Becomes (Mode.Multi_account workspace)
  ]
;;

let pair_name state event = Printf.sprintf "%s after %s" (M.event_label event) (Mode.to_string state)

let test_every_pair () =
  let sorted names = List.sort String.compare names in
  Alcotest.(check (list string))
    "each state with each event, once"
    (sorted (List.concat_map (fun state -> List.map (pair_name state) M.events) states))
    (sorted (List.map (fun (state, event, _) -> pair_name state event) pairs));
  List.iter
    (fun (state, event, expected) ->
      let name = pair_name state event in
      match Mode.apply state { M.event; workspace_id = workspace }, expected with
      | Ok next, Becomes expected -> Alcotest.check mode name expected next
      | Error (Mode.Out_of_order { state = refused_state; event = refused_event }), Out_of_order ->
        Alcotest.check mode (name ^ ": the state") state refused_state;
        Alcotest.(check string) (name ^ ": the event") (M.event_label event) (M.event_label refused_event)
      | Ok next, Out_of_order -> Alcotest.failf "%s: became %s" name (Mode.to_string next)
      | Error refusal, Becomes _ | Error (Mode.Workspace_differs _ as refusal), Out_of_order ->
        Alcotest.failf "%s: %s" name (Mode.refusal_to_string refusal))
    pairs
;;

let test_workspace_differs () =
  let check name state event =
    match Mode.apply state { M.event; workspace_id = other_workspace } with
    | Error (Mode.Workspace_differs { bootstrapped; named }) ->
      Alcotest.(check string) (name ^ ": bootstrapped") "workspace-1" (Authz_types.Workspace_id.to_string bootstrapped);
      Alcotest.(check string) (name ^ ": named") "workspace-2" (Authz_types.Workspace_id.to_string named)
    | Ok next -> Alcotest.failf "%s: became %s" name (Mode.to_string next)
    | Error refusal -> Alcotest.failf "%s: %s" name (Mode.refusal_to_string refusal)
  in
  check "off" (Mode.Multi_account workspace) M.Off;
  check "reactivate" (Mode.Off workspace) M.Reactivate;
  (* The order is judged before the workspace. *)
  match Mode.apply (Mode.Multi_account workspace) { M.event = M.Reactivate; workspace_id = other_workspace } with
  | Error (Mode.Out_of_order _) -> ()
  | Ok next -> Alcotest.failf "a reactivation while on: became %s" (Mode.to_string next)
  | Error refusal -> Alcotest.failf "a reactivation while on: %s" (Mode.refusal_to_string refusal)
;;

(* A log of mode events adds up event by event: on, off, on and off again. *)
let test_mode_events_in_turn () =
  let events = [ M.Fresh_bootstrap; M.Off; M.Reactivate; M.Off ] in
  let expected =
    [ Mode.Multi_account workspace; Mode.Off workspace; Mode.Multi_account workspace; Mode.Off workspace ]
  in
  ignore
    (List.fold_left2
       (fun state event expected ->
         let next = step_ok state (mode_record event workspace) in
         Alcotest.check mode (M.event_label event) expected next.S.mode;
         next)
       S.empty
       events
       expected
     : S.t)
;;

(* A mode event is an intent of the external store with the same event and
   workspace (design 8.2). *)
let test_mode_events_are_intents () =
  let change =
    Alcotest.testable
      (fun fmt c -> Format.pp_print_string fmt (Authz_external_store.Change.to_string c))
      Authz_external_store.Change.equal
  in
  ignore
    (List.fold_left
       (fun state event ->
         match S.apply state (mode_record event workspace) with
         | Error refusal -> Alcotest.failf "%s refused: %s" (M.event_label event) (S.refusal_to_string refusal)
         | Ok { S.state = next; high_water } ->
           Alcotest.check (Alcotest.option change)
             (M.event_label event)
             (Some (Authz_external_store.Change.Mode { event; workspace_id = workspace }))
             high_water;
           next)
       S.empty
       [ M.Fresh_bootstrap; M.Off; M.Reactivate ]
     : S.t)
;;

(* ---- records ---- *)

let test_bootstrap_record () =
  Alcotest.check mode "the workspace of the bootstrap" (Mode.Multi_account workspace) (bootstrapped ()).S.mode;
  Alcotest.check mode "empty" Mode.Not_bootstrapped S.empty.S.mode
;;

let test_mode_event_out_of_order () =
  match step S.empty (mode_record M.Off workspace) with
  | Error (S.Mode (Mode.Out_of_order _)) -> ()
  | other -> Alcotest.failf "expected an out-of-order refusal, got %s" (step_label other)
;;

let test_mode_event_unreadable () =
  let body = body_of_json (`Assoc [ "event", `String "fresh_bootstrap" ]) in
  match step S.empty (record K.Mode_event body) with
  | Error (S.Mode_event_unreadable _) -> ()
  | other -> Alcotest.failf "expected an unreadable mode event, got %s" (step_label other)
;;

let test_kinds_not_read () =
  Alcotest.(check bool) "there are other kinds" true (other_kinds <> []);
  let body = body_of_json (`Assoc [ "note", `String "x" ]) in
  let after = [ "on", bootstrapped (); "off", switched_off () ] in
  List.iter
    (fun kind ->
      let name = K.to_string kind in
      (match step S.empty (record kind body) with
       | Error (S.Before_bootstrap refused) when refused = kind -> ()
       | other -> Alcotest.failf "%s before the bootstrap: %s" name (step_label other));
      List.iter
        (fun (mode_name, state) ->
          match step state (record kind body) with
          | Error (S.Kind_not_read refused) when refused = kind -> ()
          | other -> Alcotest.failf "%s while %s: %s" name mode_name (step_label other))
        after)
    other_kinds
;;

module I = Authz_invite_event
module Invites = Authz_invite_state

(* Only the intent of a reduction is a block, so every block is one that a
   retry of its change can close. *)
let test_only_a_reduction_is_a_block () =
  let invite = Authz_records.Subject.Invite invite_id in
  let block change = Option.is_some (S.held_of_intent (intent_for ~aborted:(String.make 64 'a') change)) in
  List.iter
    (fun event ->
      Alcotest.(check bool)
        (Authz_external_store.Change.to_string (Authz_external_store.Change.Authz { event; subject = invite }))
        (match event with
         | Authz_external_store.Change.Grant -> false
         | Authz_external_store.Change.Revoke
         | Authz_external_store.Change.Disable
         | Authz_external_store.Change.Delete
         | Authz_external_store.Change.Block
         | Authz_external_store.Change.Purge
         | Authz_external_store.Change.Policy_revoke
         | Authz_external_store.Change.Credential_replace -> true)
        (block (Authz_external_store.Change.Authz { event; subject = invite })))
    Authz_external_store.Change.authz_events;
  Alcotest.(check bool)
    "a mode event"
    false
    (block (Authz_external_store.Change.Mode { event = M.Off; workspace_id = workspace }))
;;

let invite_record ?(author = Authz_records.Author.Local_operator) ?(role = I.Admin) () =
  let event =
    I.Issued
      { invite_id
      ; token_digest = I.Token_digest.of_token "token-1"
      ; expires_at_ms = at_ms + 1
      ; role
      }
  in
  match I.to_body event with
  | Error error -> Alcotest.failf "fixture invite refused: %s" (Authz_body.error_to_string error)
  | Ok body ->
    (match R.make ~head:R.genesis ~at_ms ~author ~kind:K.Invite ~body with
     | Ok record -> record
     | Error _ -> Alcotest.fail "fixture invite record refused")
;;

let test_an_invitation_after_the_bootstrap () =
  match S.apply (bootstrapped ()) (invite_record ()) with
  | Error refusal -> Alcotest.failf "the invitation was refused: %s" (S.refusal_to_string refusal)
  | Ok { S.state; high_water } ->
    Alcotest.(check bool) "no intent for the store" true (Option.is_none high_water);
    Alcotest.check mode "the mode stays" (Mode.Multi_account workspace) state.S.mode;
    (match Invites.find state.S.invites invite_id with
     | Some { Invites.status = Invites.Open; role = I.Admin; _ } -> ()
     | Some _ | None -> Alcotest.fail "the invitation is not open with the role Admin")
;;

let test_a_revocation_is_an_intent () =
  let revoked =
    match I.to_body (I.Revoked { invite_id }) with
    | Error error -> Alcotest.failf "fixture revocation refused: %s" (Authz_body.error_to_string error)
    | Ok body ->
      (match
         R.make ~head:R.genesis ~at_ms ~author:Authz_records.Author.Local_operator ~kind:K.Invite ~body
       with
       | Ok record -> record
       | Error _ -> Alcotest.fail "fixture revocation record refused")
  in
  match S.apply (step_ok (bootstrapped ()) (invite_record ())) revoked with
  | Error refusal -> Alcotest.failf "the revocation was refused: %s" (S.refusal_to_string refusal)
  | Ok { S.state; high_water } ->
    Alcotest.(check (option string))
      "a revocation of the invitation for the store"
      (Some "revoke of invite:invite-1")
      (Option.map Authz_external_store.Change.to_string high_water);
    (match Invites.find state.S.invites invite_id with
     | Some { Invites.status = Invites.Revoked; _ } -> ()
     | Some _ | None -> Alcotest.fail "the invitation is not revoked")
;;

let test_an_invitation_by_mode () =
  (match step S.empty (invite_record ()) with
   | Error (S.Before_bootstrap K.Invite) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  match step (switched_off ()) (invite_record ()) with
  | Error (S.Accounts_off K.Invite) -> ()
  | other -> Alcotest.failf "while the accounts are off: %s" (step_label other)
;;

let test_an_invitation_that_is_refused () =
  let refused label record expected =
    match step (bootstrapped ()) record with
    | Error refusal when expected refusal -> ()
    | other -> Alcotest.failf "%s: %s" label (step_label other)
  in
  refused
    "a member invited by the local operator"
    (invite_record ~role:I.Member ())
    (function
      | S.Invite Invites.Local_operator_invites_only_admins -> true
      | _ -> false);
  refused
    "an invitation by an authenticated principal"
    (invite_record ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human user)) ())
    (function
      | S.Invite (Invites.Author_is_not_an_admin _) -> true
      | _ -> false);
  let unreadable =
    match R.make ~head:R.genesis ~at_ms ~author:Authz_records.Author.Local_operator ~kind:K.Invite
            ~body:(body_of_json (`Assoc [ "note", `String "x" ])) with
    | Ok record -> record
    | Error _ -> Alcotest.fail "fixture record refused"
  in
  refused "a body that is not an invite record" unreadable (function
    | S.Invite_unreadable _ -> true
    | _ -> false)
;;

module Adm = Authz_admission_event
module People = Authz_principal_state
module X = Authz_external_identity

let test_an_admission_through_an_admin_invitation () =
  let change =
    Alcotest.testable
      (fun fmt c -> Format.pp_print_string fmt (Authz_external_store.Change.to_string c))
      Authz_external_store.Change.equal
  in
  match S.apply (invited ()) (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ()) with
  | Error refusal -> Alcotest.failf "the admission was refused: %s" (S.refusal_to_string refusal)
  | Ok { S.state; high_water } ->
    Alcotest.check (Alcotest.option change) "the role epoch of the new Admin"
      (Some
         (Authz_external_store.Change.Authz
            { event = Authz_external_store.Change.Grant
            ; subject = Authz_records.Subject.Principal (Authz_types.Principal.Human user)
            }))
      high_water;
    (match People.find state.S.principals user with
     | Some { People.status = People.Active; identity } ->
       Alcotest.(check bool) "the identity" true (X.equal identity alice_identity)
     | Some { People.status = People.Disabled; _ } -> Alcotest.fail "the principal is disabled"
     | None -> Alcotest.fail "no principal was made");
    Alcotest.(check bool) "an Admin" true (People.is_admin state.S.principals user);
    Alcotest.(check (option string)) "the identity finds the principal" (Some "user-1")
      (Option.map Authz_types.User_id.to_string (People.find_identity state.S.principals alice_identity));
    (match Invites.find state.S.invites invite_id with
     | Some { Invites.status = Invites.Consumed spent_by; _ } ->
       Alcotest.(check string) "spent by" "user-1" (Authz_types.User_id.to_string spent_by)
     | Some _ | None -> Alcotest.fail "the invitation is not spent")
;;

let test_an_admission_that_is_refused () =
  let admitted = step_ok (invited ()) (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ()) in
  let refused label state record expected =
    match step state record with
    | Error refusal -> Alcotest.(check string) label expected (S.refusal_to_string refusal)
    | Ok _ -> Alcotest.failf "%s: the admission was taken" label
  in
  refused "written by another person" (invited ())
    (admission_record ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human bob))
       ~user_id:user ~identity:alice_identity ~invite:invite_id ())
    "the principal human:user-2 wrote the admission of user-1, which only that person writes";
  refused "written by a service" (invited ())
    (admission_record
       ~author:(Authz_records.Author.Authenticated
                  (Authz_types.Principal.Service (id_of_string Authz_types.Service_id.of_string "keeper-1")))
       ~user_id:user ~identity:alice_identity ~invite:invite_id ())
    "the principal service:keeper-1 wrote the admission of user-1, which only that person writes";
  refused "an invitation never issued" (bootstrapped ())
    (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ())
    "no invitation invite-1 was issued";
  refused "an invitation at its expiry" (invited ())
    (admission_record ~at_ms:(at_ms + 1000) ~user_id:user ~identity:alice_identity ~invite:invite_id ())
    (Printf.sprintf "the invitation invite-1 expired at %d, and the admission is at %d" (at_ms + 1000)
       (at_ms + 1000));
  refused "an invitation spent before" admitted
    (admission_record ~user_id:bob ~identity:(identity_of "222") ~invite:invite_id ())
    "the invitation invite-1 was spent by an admission before";
  refused "a user id given before" admitted
    (admission_record ~user_id:user ~identity:(identity_of "222") ~invite:second_invite ())
    "the user id user-1 was given before";
  refused "an identity bound before" admitted
    (admission_record ~user_id:bob ~identity:alice_identity ~invite:second_invite ())
    "the identity google:111 is bound to user-1";
  (match
     step
       (S.hold_revocations (invited ()) [ held (Authz_records.Subject.Invite invite_id) ])
       (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ())
   with
   | Error (S.Revocation_pending subject) ->
     Alcotest.(check string) "a revocation given up" "invite:invite-1" (Authz_records.Subject.to_string subject)
   | other -> Alcotest.failf "an invitation whose revocation was given up: %s" (step_label other));
  (match step S.empty (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ()) with
   | Error (S.Before_bootstrap K.Admission) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  refused "an admission before a record already read"
    (step_ok (invited ()) (issue_record ~at_ms:(at_ms + 5) third_invite "token-3"))
    (admission_record ~at_ms:(at_ms + 4) ~user_id:user ~identity:alice_identity ~invite:invite_id ())
    (Printf.sprintf
       "the admission is at %d ms, before a record of the log at %d ms: the clock went back"
       (at_ms + 4)
       (at_ms + 5));
  match step (step_ok (invited ()) (mode_record M.Off workspace))
          (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ()) with
  | Error (S.Accounts_off K.Admission) -> ()
  | other -> Alcotest.failf "while the accounts are off: %s" (step_label other)
;;

(* Every record moves the latest time, whatever its kind, and only an
   admission is held to it: an [off] from a clock that went back is read. *)
let test_the_latest_time_of_the_log () =
  Alcotest.(check (option int)) "before the first record" None S.empty.S.latest_at_ms;
  let later = step_ok (invited ()) (issue_record ~at_ms:(at_ms + 5) third_invite "token-3") in
  Alcotest.(check (option int)) "after a later invitation" (Some (at_ms + 5)) later.S.latest_at_ms;
  let off = step_ok later (mode_record M.Off workspace) in
  Alcotest.(check (option int)) "an earlier off leaves it" (Some (at_ms + 5)) off.S.latest_at_ms;
  Alcotest.check mode "the off is read" (Mode.Off workspace) off.S.mode
;;

module Admin = Authz_admin_event

let test_an_admin_revokes_an_admin () =
  match S.apply (two_admins ()) (admin_record ~by:user ~user_id:bob) with
  | Error refusal -> Alcotest.failf "the revocation was refused: %s" (S.refusal_to_string refusal)
  | Ok { S.state; high_water } ->
    Alcotest.(check (option string))
      "the role epoch of bob for the store"
      (Some "revoke of principal:human:user-2")
      (Option.map Authz_external_store.Change.to_string high_water);
    Alcotest.(check bool) "bob is no longer an Admin" false (People.is_admin state.S.principals bob);
    (match step state (admin_record ~by:user ~user_id:user) with
     | Error refusal ->
       Alcotest.(check string)
         "the last Admin"
         "user-1 is the last Admin, so the assignment stays"
         (S.refusal_to_string refusal)
     | Ok _ -> Alcotest.fail "the last Admin was revoked")
;;

(* Each given-up reduction is its own block, so a record that closes one
   leaves another of the same subject (design 8.3); the same reduction read
   twice, at the entry and at the replay, is one block. *)
let test_a_block_is_one_per_given_up_reduction () =
  let invite = Authz_records.Subject.Invite invite_id in
  let first = held invite in
  let second = held ~aborted:(String.make 64 'b') invite in
  let state = S.hold_revocations (invited ()) [ first; first ] in
  Alcotest.(check int) "the same reduction twice" 1 (List.length state.S.revocation_pending);
  let state = S.hold_revocations state [ second ] in
  Alcotest.(check int) "another reduction of the subject" 2 (List.length state.S.revocation_pending);
  let answer subject =
    match S.revocation state subject with
    | Authz_records.Revocation_state.Pending -> "pending"
    | Authz_records.Revocation_state.Not_pending -> "clear"
  in
  Alcotest.(check string) "the held subject" "pending" (answer invite);
  Alcotest.(check string) "another subject" "clear"
    (answer (Authz_records.Subject.Invite (id_of_string Authz_types.Invite_id.of_string "invite-2")))
;;

(* The revocation of an invitation that closes the given blocks. *)
let revoke_record ~closes id =
  match I.to_body (I.Revoked { invite_id = id }) with
  | Error error -> Alcotest.failf "fixture revocation refused: %s" (Authz_body.error_to_string error)
  | Ok body ->
    (match R.make ~head:R.genesis ~at_ms ~author:Authz_records.Author.Local_operator ~kind:K.Invite ~body with
     | Ok record -> R.closing record ~closes:(List.map (fun held -> held.S.aborted) closes)
     | Error _ -> Alcotest.fail "fixture revocation record refused")
;;

let hex_list hashes = List.sort String.compare (List.map R.Hash.to_hex hashes)

let held_digests state = hex_list (List.map (fun held -> held.S.aborted) state.S.revocation_pending)

(* A record that makes a given-up reduction again closes the blocks it names
   (design 8.3). A block it does not name stays, of the same subject or of
   another, and so does its subject. *)
let test_a_retry_closes_the_blocks_it_names () =
  let invite = Authz_records.Subject.Invite invite_id in
  let first = held invite in
  let second = held ~aborted:(String.make 64 'b') invite in
  let other = held ~aborted:(String.make 64 'c') (Authz_records.Subject.Invite second_invite) in
  let state = S.hold_revocations (invited ()) [ first; second; other ] in
  let change event = Authz_external_store.Change.Authz { event; subject = invite } in
  Alcotest.(check (list string))
    "a revocation of invite-1 closes its two blocks"
    (hex_list [ first.S.aborted; second.S.aborted ])
    (hex_list (S.closable state (change Authz_external_store.Change.Revoke)));
  Alcotest.(check (list string))
    "a grant closes nothing"
    []
    (hex_list (S.closable state (change Authz_external_store.Change.Grant)));
  let one = step_ok state (revoke_record ~closes:[ first ] invite_id) in
  Alcotest.(check (list string))
    "closing one leaves the others"
    (hex_list [ second.S.aborted; other.S.aborted ])
    (held_digests one);
  Alcotest.(check string) "invite-1 after one" "pending" (revocation_word one invite);
  let both = step_ok state (revoke_record ~closes:[ first; second ] invite_id) in
  Alcotest.(check (list string)) "closing both" (hex_list [ other.S.aborted ]) (held_digests both);
  Alcotest.(check string) "invite-1 after both" "clear" (revocation_word both invite)
;;

(* A record closes only a block of the change it makes, and only a reduction
   closes one. *)
let test_closes_that_name_no_block_of_the_change_are_refused () =
  let invite = Authz_records.Subject.Invite invite_id in
  let first = held invite in
  let other = held ~aborted:(String.make 64 'c') (Authz_records.Subject.Invite second_invite) in
  let state = S.hold_revocations (invited ()) [ first; other ] in
  let refused label record expected =
    match step state record with
    | Error refusal -> Alcotest.(check string) label expected (S.refusal_to_string refusal)
    | Ok _ -> Alcotest.failf "%s: the record was read" label
  in
  let unknown = held ~aborted:(String.make 64 'd') invite in
  refused
    "a digest that no block has"
    (revoke_record ~closes:[ unknown ] invite_id)
    (S.refusal_to_string (S.Closes_not_held unknown.S.aborted));
  refused
    "the block of another subject"
    (revoke_record ~closes:[ other ] invite_id)
    (S.refusal_to_string (S.Closes_not_held other.S.aborted));
  refused
    "a record that reduces nothing"
    (R.closing (issue_record third_invite "token-3") ~closes:[ first.S.aborted ])
    (S.refusal_to_string S.Closes_without_reduction)
;;

(* The revocation of bob was given up, so bob writes nothing while the block
   stands, and alice is still an Admin. *)
let test_a_principal_whose_revocation_was_given_up_writes_nothing () =
  let held =
    S.hold_revocations
      (two_admins ())
      [ held (Authz_records.Subject.Principal (Authz_types.Principal.Human bob)) ]
  in
  match step held (admin_record ~by:bob ~user_id:user) with
  | Error (S.Revocation_pending subject) ->
    Alcotest.(check string) "the author" "principal:human:user-2" (Authz_records.Subject.to_string subject);
    Alcotest.(check bool) "user is still an Admin" true (People.is_admin held.S.principals user);
    (match step held (admin_record ~by:user ~user_id:user) with
     | Error refusal ->
       Alcotest.(check string)
         "bob does not count as the Admin that remains"
         "user-1 is the last Admin, so the assignment stays"
         (S.refusal_to_string refusal)
     | Ok _ -> Alcotest.fail "the last Admin who can write was revoked")
  | other -> Alcotest.failf "bob wrote while blocked: %s" (step_label other)
;;

let test_an_admin_invites_a_member () =
  let admitted = step_ok (invited ()) (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ()) in
  let member_invite =
    match
      I.to_body
        (I.Issued
           { invite_id = id_of_string Authz_types.Invite_id.of_string "invite-3"
           ; token_digest = I.Token_digest.of_token "token-3"
           ; expires_at_ms = at_ms + 1000
           ; role = I.Member
           })
    with
    | Error _ -> Alcotest.fail "fixture invite refused"
    | Ok body ->
      (match
         R.make
           ~head:R.genesis
           ~at_ms
           ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human user))
           ~kind:K.Invite
           ~body
       with
       | Ok record -> record
       | Error _ -> Alcotest.fail "fixture invite record refused")
  in
  (match step (invited ()) member_invite with
   | Error (S.Invite (Invites.Author_is_not_an_admin _)) -> ()
   | other -> Alcotest.failf "before user is an Admin: %s" (step_label other));
  let state = step_ok admitted member_invite in
  match Invites.find state.S.invites (id_of_string Authz_types.Invite_id.of_string "invite-3") with
  | Some { Invites.status = Invites.Open; role = I.Member; _ } -> ()
  | Some _ | None -> Alcotest.fail "the Member invitation is not open"
;;

let test_an_admin_assignment_by_mode () =
  (match step S.empty (admin_record ~by:user ~user_id:bob) with
   | Error (S.Before_bootstrap K.Admin_assignment) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  match step (step_ok (two_admins ()) (mode_record M.Off workspace)) (admin_record ~by:user ~user_id:bob) with
  | Error (S.Accounts_off K.Admin_assignment) -> ()
  | other -> Alcotest.failf "while the accounts are off: %s" (step_label other)
;;

module Pe = Authz_principal_event

module Cancel = Authz_cancel_event

let fourth_invite = id_of_string Authz_types.Invite_id.of_string "invite-4"

let issued_by ~by id token =
  match
    I.to_body
      (I.Issued
         { invite_id = id
         ; token_digest = I.Token_digest.of_token token
         ; expires_at_ms = at_ms + 1000
         ; role = I.Admin
         })
  with
  | Error _ -> Alcotest.fail "fixture invite refused"
  | Ok body -> record_by ~author:(human by) K.Invite body
;;

let principal_subject id = Authz_records.Subject.Principal (Authz_types.Principal.Human id)

(* user and bob are Admins through invitations of the local operator. user
   issues invite-3, which carol joins through, and invite-4, which is open. *)
let three_admins () =
  let state = step_ok (two_admins ()) (issued_by ~by:user third_invite "token-3") in
  let state =
    step_ok state (admission_record ~user_id:carol ~identity:(identity_of "333") ~invite:third_invite ())
  in
  step_ok state (issued_by ~by:user fourth_invite "token-4")
;;

(* An eligible Admin lifts one block (design 8.3), and the store takes no
   intent for it. The reduction stays undone: carol is still an Admin, and the
   invitation is still open. *)
let test_an_eligible_admin_lifts_a_block () =
  let carol_held = held (principal_subject carol) in
  let invite_held = held ~aborted:(String.make 64 'b') (Authz_records.Subject.Invite fourth_invite) in
  let state = S.hold_revocations (three_admins ()) [ carol_held; invite_held ] in
  Alcotest.(check string) "bob lifts the block of carol" "lifted" (cancel_word state (cancel_record carol_held));
  let lifted = step_ok state (cancel_record carol_held) in
  Alcotest.(check (list string)) "the other block stays" (hex_list [ invite_held.S.aborted ]) (held_digests lifted);
  Alcotest.(check string) "carol after it" "clear" (revocation_word lifted (principal_subject carol));
  Alcotest.(check bool) "carol is still an Admin" true (People.is_admin lifted.S.principals carol);
  let both = step_ok lifted (cancel_record invite_held) in
  Alcotest.(check (list string)) "both lifted" [] (held_digests both);
  match Invites.find both.S.invites fourth_invite with
  | Some { Invites.status = Invites.Open; _ } -> ()
  | Some _ | None -> Alcotest.fail "the invitation is not open after its block is lifted"
;;

(* Design 4.1 leaves out the owner of the subject and its original approver:
   the issuer of the invitation that is the subject, and of the one the
   principal joined through. The local operator is neither an Admin nor
   eligible, so an invitation it issued leaves no Admin out. *)
let test_the_issuer_behind_the_subject_does_not_cancel () =
  let carol_held = held (principal_subject carol) in
  let invite_held = held ~aborted:(String.make 64 'b') (Authz_records.Subject.Invite fourth_invite) in
  let bob_held = held ~aborted:(String.make 64 'c') (principal_subject bob) in
  let state = S.hold_revocations (three_admins ()) [ carol_held; invite_held ] in
  let refused subject = S.refusal_to_string (S.Canceller_owns_the_subject subject) in
  Alcotest.(check string)
    "user approved carol"
    (refused (principal_subject carol))
    (cancel_word state (cancel_record ~author:(human user) carol_held));
  Alcotest.(check string)
    "user owns invite-4"
    (refused (Authz_records.Subject.Invite fourth_invite))
    (cancel_word state (cancel_record ~author:(human user) invite_held));
  Alcotest.(check string)
    "carol, blocked herself, does not lift the block of invite-4"
    (S.refusal_to_string (S.Revocation_pending (principal_subject carol)))
    (cancel_word state (cancel_record ~author:(human carol) invite_held));
  Alcotest.(check string)
    "carol lifts it once she is not blocked"
    "lifted"
    (cancel_word
       (S.hold_revocations (three_admins ()) [ invite_held ])
       (cancel_record ~author:(human carol) invite_held));
  let bob_blocked = S.hold_revocations (three_admins ()) [ bob_held ] in
  Alcotest.(check string)
    "user lifts the block of bob, whom the local operator invited"
    "lifted"
    (cancel_word bob_blocked (cancel_record ~author:(human user) bob_held))
;;

let test_a_cancel_that_is_refused () =
  let carol_held = held (principal_subject carol) in
  let bob_held = held ~aborted:(String.make 64 'c') (principal_subject bob) in
  let grant =
    held
      ~aborted:(String.make 64 'e')
      (Authz_records.Subject.Grant (id_of_string Authz_types.Grant_id.of_string "grant-1"))
  in
  let state = S.hold_revocations (three_admins ()) [ carol_held; grant ] in
  let check label expected record = Alcotest.(check string) label expected (cancel_word state record) in
  let not_held = held ~aborted:(String.make 64 'd') (principal_subject carol) in
  check "a digest that no block has" (S.refusal_to_string (S.Cancel_not_held not_held.S.aborted))
    (cancel_record not_held);
  check
    "another subject than the block"
    (S.refusal_to_string
       (S.Cancel_subject_differs
          { aborted = carol_held.S.aborted; named = principal_subject bob; held = principal_subject carol }))
    (cancel_named ~aborted:carol_held.S.aborted (principal_subject bob));
  check
    "a block with no invitation behind it"
    (S.refusal_to_string (S.Cancel_owner_unknown grant.S.subject))
    (cancel_record grant);
  let not_admin author = S.refusal_to_string (S.Canceller_is_not_an_admin author) in
  let stranger = human (id_of_string Authz_types.User_id.of_string "user-9") in
  check "a principal that never joined" (not_admin stranger) (cancel_record ~author:stranger carol_held);
  let service =
    Authz_records.Author.Authenticated
      (Authz_types.Principal.Service (id_of_string Authz_types.Service_id.of_string "keeper-1"))
  in
  check "a service" (not_admin service) (cancel_record ~author:service carol_held);
  let bob_blocked = S.hold_revocations state [ bob_held ] in
  Alcotest.(check string)
    "a blocked Admin"
    (S.refusal_to_string (S.Revocation_pending (principal_subject bob)))
    (cancel_word bob_blocked (cancel_record carol_held));
  Alcotest.(check string)
    "a blocked Admin lifting their own block"
    (S.refusal_to_string (S.Revocation_pending (principal_subject bob)))
    (cancel_word bob_blocked (cancel_record bob_held));
  check
    "a cancel that also closes"
    (S.refusal_to_string S.Closes_without_reduction)
    (R.closing (cancel_record carol_held) ~closes:[ carol_held.S.aborted ]);
  let unreadable = record_by ~author:(human bob) K.Revocation_cancel (body_of_json (`Assoc [])) in
  check "an unreadable body" (S.refusal_to_string (S.Cancel_unreadable Cancel.Wrong_members)) unreadable;
  Alcotest.(check (list string))
    "nothing changed after the refusals"
    (hex_list [ carol_held.S.aborted; grant.S.aborted ])
    (held_digests state)
;;

let test_a_cancel_by_mode () =
  let carol_held = held (principal_subject carol) in
  (match step S.empty (cancel_record carol_held) with
   | Error (S.Before_bootstrap K.Revocation_cancel) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  let off = S.hold_revocations (step_ok (three_admins ()) (mode_record M.Off workspace)) [ carol_held ] in
  match step off (cancel_record carol_held) with
  | Error (S.Accounts_off K.Revocation_cancel) -> ()
  | other -> Alcotest.failf "with the accounts off: %s" (step_label other)
;;

(* What the replay holds before it reads a record: the closes of a retry, and
   the digest that a cancel names. *)
let test_what_a_record_names () =
  let carol_held = held (principal_subject carol) in
  let first = held (Authz_records.Subject.Invite invite_id) in
  Alcotest.(check (list string))
    "a cancel"
    (hex_list [ carol_held.S.aborted ])
    (hex_list (S.closed_by (cancel_record carol_held)));
  Alcotest.(check (list string))
    "a retry"
    (hex_list [ first.S.aborted ])
    (hex_list (S.closed_by (revoke_record ~closes:[ first ] invite_id)));
  Alcotest.(check (list string)) "an issue" [] (hex_list (S.closed_by (issue_record third_invite "token-3")));
  Alcotest.(check (list string))
    "an unreadable cancel"
    []
    (hex_list (S.closed_by (record_by ~author:(human bob) K.Revocation_cancel (body_of_json (`Assoc [])))))
;;

module Reg = Authz_registration_event
module Regs = Authz_registration_state

let first_registration = id_of_string Authz_types.Registration_id.of_string "registration-1"

let registration_subject = Authz_records.Subject.Registration first_registration

let dana_identity = identity_of "444"

let registration_record ~by event =
  match Reg.to_body event with
  | Error _ -> Alcotest.fail "fixture registration refused"
  | Ok body -> record_by ~author:(human by) K.Registration body
;;

let registered_by ~by identity =
  registration_record ~by (Reg.Registered { registration_id = first_registration; identity })
;;

let removed_by ~by = registration_record ~by (Reg.Removed { registration_id = first_registration })

let intent_word = function
  | Ok { S.high_water = None; state = (_ : S.t) } -> "no intent"
  | Ok { S.high_water = Some change; state = (_ : S.t) } -> Authz_external_store.Change.to_string change
  | Error refusal -> S.refusal_to_string refusal
;;

let open_word state identity =
  match Regs.find_open state.S.registrations identity with
  | None -> "none"
  | Some (id, { Regs.registrar; _ }) ->
    Authz_types.Registration_id.to_string id ^ " by " ^ Authz_types.User_id.to_string registrar
;;

(* A registration raises no epoch and has no intent. Its removal is a [Revoke]
   of the registration, so a log restored from before it disagrees with the
   store (plan C2d). Any Admin removes it. *)
let test_an_admin_registers_and_removes () =
  let state = three_admins () in
  Alcotest.(check string)
    "a registration"
    "no intent"
    (intent_word (S.apply state (registered_by ~by:user dana_identity)));
  let state = step_ok state (registered_by ~by:user dana_identity) in
  Alcotest.(check string) "open" "registration-1 by user-1" (open_word state dana_identity);
  Alcotest.(check string)
    "a removal by another Admin"
    "revoke of registration:registration-1"
    (intent_word (S.apply state (removed_by ~by:bob)));
  let state = step_ok state (removed_by ~by:bob) in
  Alcotest.(check string) "removed" "none" (open_word state dana_identity)
;;

(* The state says who is an Admin and which identities are bound. The identity
   of a deleted principal is free again, so an Admin registers it. *)
let test_a_registration_that_is_refused () =
  let state = three_admins () in
  let stranger = id_of_string Authz_types.User_id.of_string "user-9" in
  Alcotest.(check string)
    "a principal that never joined"
    (S.refusal_to_string
       (S.Registration (Regs.Author_is_not_an_admin (Authz_types.Principal.Human stranger))))
    (intent_word (S.apply state (registered_by ~by:stranger dana_identity)));
  Alcotest.(check string)
    "the identity of user"
    (S.refusal_to_string (S.Registration Regs.Identity_bound))
    (intent_word (S.apply state (registered_by ~by:bob alice_identity)));
  Alcotest.(check string)
    "a removal of nothing"
    (S.refusal_to_string (S.Registration (Regs.Not_registered first_registration)))
    (intent_word (S.apply state (removed_by ~by:bob)));
  Alcotest.(check string)
    "an unreadable body"
    "Registration_unreadable"
    (match S.apply state (record_by ~author:(human bob) K.Registration (body_of_json (`Assoc []))) with
     | Error (S.Registration_unreadable _) -> "Registration_unreadable"
     | other -> step_label (Result.map (fun { S.state; high_water = _ } -> state) other));
  let deleted =
    step_ok state (principal_record ~by:user (Pe.Deleted { user_id = bob; identity = identity_of "222" }))
  in
  Alcotest.(check string)
    "the identity of a deleted principal"
    "no intent"
    (intent_word (S.apply deleted (registered_by ~by:user (identity_of "222"))))
;;

let test_a_registration_by_mode () =
  (match step S.empty (registered_by ~by:user dana_identity) with
   | Error (S.Before_bootstrap K.Registration) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  match step (step_ok (three_admins ()) (mode_record M.Off workspace)) (registered_by ~by:user dana_identity) with
  | Error (S.Accounts_off K.Registration) -> ()
  | other -> Alcotest.failf "with the accounts off: %s" (step_label other)
;;

(* A removal whose intent the store gave up blocks the registration (design
   8.3). The Admin who wrote the registration owns it, so another Admin lifts
   the block, and the registration stays open. *)
let test_the_registrar_does_not_cancel_the_block_of_a_removal () =
  let state = step_ok (three_admins ()) (registered_by ~by:user dana_identity) in
  let removal_held = held registration_subject in
  let state = S.hold_revocations state [ removal_held ] in
  Alcotest.(check string) "blocked" "pending" (revocation_word state registration_subject);
  Alcotest.(check string)
    "user wrote it"
    (S.refusal_to_string (S.Canceller_owns_the_subject registration_subject))
    (cancel_word state (cancel_record ~author:(human user) removal_held));
  Alcotest.(check string)
    "bob lifts it"
    "lifted"
    (cancel_word state (cancel_record ~author:(human bob) removal_held));
  let lifted = step_ok state (cancel_record ~author:(human bob) removal_held) in
  Alcotest.(check string) "still open" "registration-1 by user-1" (open_word lifted dana_identity);
  Alcotest.(check string)
    "a block of a registration never written"
    (S.refusal_to_string (S.Cancel_owner_unknown registration_subject))
    (cancel_word
       (S.hold_revocations (three_admins ()) [ removal_held ])
       (cancel_record ~author:(human bob) removal_held))
;;

let erin = id_of_string Authz_types.User_id.of_string "user-5"

let registration_admission ~user_id identity =
  admission_through_record ~user_id ~identity (Adm.Registration first_registration)
;;

(* A registered identity joins as a Member through its entry, and the store
   takes a [Grant] on the principal, as for every admission. The Admin who wrote
   the entry is the original approver of the person (design 4.1), so that Admin
   does not lift a block of them. *)
let test_an_admission_through_a_registration () =
  let state = step_ok (three_admins ()) (registered_by ~by:user dana_identity) in
  Alcotest.(check string)
    "the admission"
    "grant of principal:human:user-5"
    (intent_word (S.apply state (registration_admission ~user_id:erin dana_identity)));
  let state = step_ok state (registration_admission ~user_id:erin dana_identity) in
  Alcotest.(check bool) "a Member" false (People.is_admin state.S.principals erin);
  Alcotest.(check string) "the entry is spent" "none" (open_word state dana_identity);
  Alcotest.(check string)
    "a second admission through it"
    (S.refusal_to_string
       (S.Admission (People.Registration (Regs.Registration_consumed first_registration))))
    (intent_word (S.apply state (registration_admission ~user_id:carol (identity_of "555"))));
  let erin_held = held ~aborted:(String.make 64 'f') (principal_subject erin) in
  let blocked = S.hold_revocations state [ erin_held ] in
  Alcotest.(check string)
    "user wrote the entry erin came through"
    (S.refusal_to_string (S.Canceller_owns_the_subject (principal_subject erin)))
    (cancel_word blocked (cancel_record ~author:(human user) erin_held));
  Alcotest.(check string)
    "bob lifts it"
    "lifted"
    (cancel_word blocked (cancel_record ~author:(human bob) erin_held))
;;

let grant_record ~by ~user_id =
  match Admin.to_body (Admin.Granted { user_id }) with
  | Error _ -> Alcotest.fail "fixture grant refused"
  | Ok body ->
    (match R.make ~head:R.genesis ~at_ms ~author:(human by) ~kind:K.Admin_assignment ~body with
     | Ok record -> record
     | Error _ -> Alcotest.fail "fixture grant record refused")
;;

(* bob makes erin, a Member through the entry user wrote, an Admin. The store
   takes a [Grant] on her, as for an admission through an Admin invitation
   (design 8.1). bob granted the role, so bob stands behind erin as user does,
   and neither lifts a block of her; carol does. *)
let test_a_grant_of_an_admin_assignment () =
  let state = step_ok (three_admins ()) (registered_by ~by:user dana_identity) in
  let state = step_ok state (registration_admission ~user_id:erin dana_identity) in
  Alcotest.(check string)
    "the grant"
    "grant of principal:human:user-5"
    (intent_word (S.apply state (grant_record ~by:bob ~user_id:erin)));
  let state = step_ok state (grant_record ~by:bob ~user_id:erin) in
  Alcotest.(check bool) "an Admin" true (People.is_admin state.S.principals erin);
  Alcotest.(check (option string))
    "the granter"
    (Some "user-2")
    (Option.map Authz_types.User_id.to_string (People.admin_granter state.S.principals erin));
  Alcotest.(check string)
    "a second grant"
    (S.refusal_to_string (S.Admin_grant (People.Already_an_admin erin)))
    (intent_word (S.apply state (grant_record ~by:bob ~user_id:erin)));
  let erin_held = held ~aborted:(String.make 64 'f') (principal_subject erin) in
  let blocked = S.hold_revocations state [ erin_held ] in
  let owns = S.refusal_to_string (S.Canceller_owns_the_subject (principal_subject erin)) in
  Alcotest.(check string)
    "bob granted erin her assignment"
    owns
    (cancel_word blocked (cancel_record ~author:(human bob) erin_held));
  Alcotest.(check string)
    "user wrote the entry erin came through"
    owns
    (cancel_word blocked (cancel_record ~author:(human user) erin_held));
  Alcotest.(check string)
    "carol lifts it"
    "lifted"
    (cancel_word blocked (cancel_record ~author:(human carol) erin_held));
  (* Once the assignment ends, the granter no longer stands behind erin. *)
  let revoked = step_ok state (admin_record ~by:carol ~user_id:erin) in
  Alcotest.(check (option string))
    "no granter after the revocation"
    None
    (Option.map Authz_types.User_id.to_string (People.admin_granter revoked.S.principals erin))
;;

(* A removal whose intent the store gave up holds the entry, so no admission
   spends it (design 8.3). *)
let test_a_held_removal_keeps_the_entry_out () =
  let state = step_ok (three_admins ()) (registered_by ~by:user dana_identity) in
  let blocked = S.hold_revocations state [ held registration_subject ] in
  Alcotest.(check string)
    "the admission"
    (S.refusal_to_string (S.Revocation_pending registration_subject))
    (intent_word (S.apply blocked (registration_admission ~user_id:erin dana_identity)))
;;

(* An invitation admission spends the open entry of the identity, so the
   person does not come back through it once deleted. *)
let test_an_invitation_admission_spends_the_entry () =
  let state = step_ok (three_admins ()) (registered_by ~by:user dana_identity) in
  let state =
    step_ok state (admission_record ~user_id:erin ~identity:dana_identity ~invite:fourth_invite ())
  in
  Alcotest.(check string) "the entry is spent" "none" (open_word state dana_identity);
  match Regs.find state.S.registrations first_registration with
  | Some { Regs.status = Regs.Consumed by; _ } ->
    Alcotest.(check string) "spent by" "user-5" (Authz_types.User_id.to_string by)
  | Some _ | None -> Alcotest.fail "the entry is not spent by the invitation admission"
;;

let suites =
  [ ( "mode events"
    , [ Alcotest.test_case "every pair" `Quick test_every_pair
      ; Alcotest.test_case "workspace differs" `Quick test_workspace_differs
      ; Alcotest.test_case "in turn" `Quick test_mode_events_in_turn
      ; Alcotest.test_case "intents of the store" `Quick test_mode_events_are_intents
      ] )
  ; ( "records"
    , [ Alcotest.test_case "bootstrap" `Quick test_bootstrap_record
      ; Alcotest.test_case "mode event out of order" `Quick test_mode_event_out_of_order
      ; Alcotest.test_case "mode event unreadable" `Quick test_mode_event_unreadable
      ; Alcotest.test_case "kinds no layer reads" `Quick test_kinds_not_read
      ] )
  ; ( "invitations"
    , [ Alcotest.test_case "after the bootstrap" `Quick test_an_invitation_after_the_bootstrap
      ; Alcotest.test_case "a revocation is an intent" `Quick test_a_revocation_is_an_intent
      ; Alcotest.test_case "by mode" `Quick test_an_invitation_by_mode
      ; Alcotest.test_case "refused" `Quick test_an_invitation_that_is_refused
      ] )
  ; ( "admissions"
    , [ Alcotest.test_case "through an Admin invitation" `Quick
            test_an_admission_through_an_admin_invitation
      ; Alcotest.test_case "refused" `Quick test_an_admission_that_is_refused
      ; Alcotest.test_case "the latest time of the log" `Quick test_the_latest_time_of_the_log
      ] )
  ; ( "admin assignments"
    , [ Alcotest.test_case "an Admin revokes an Admin" `Quick test_an_admin_revokes_an_admin
      ; Alcotest.test_case "a blocked principal writes nothing" `Quick
            test_a_principal_whose_revocation_was_given_up_writes_nothing
      ; Alcotest.test_case "one block per given-up reduction" `Quick
            test_a_block_is_one_per_given_up_reduction
      ; Alcotest.test_case "only a reduction is a block" `Quick test_only_a_reduction_is_a_block
      ; Alcotest.test_case "a retry closes the blocks it names" `Quick
            test_a_retry_closes_the_blocks_it_names
      ; Alcotest.test_case "closes that name no block of the change" `Quick
            test_closes_that_name_no_block_of_the_change_are_refused
      ; Alcotest.test_case "an Admin invites a Member" `Quick test_an_admin_invites_a_member
      ; Alcotest.test_case "by mode" `Quick test_an_admin_assignment_by_mode
      ] )
  ; ( "revocation cancels"
    , [ Alcotest.test_case "an eligible Admin" `Quick test_an_eligible_admin_lifts_a_block
      ; Alcotest.test_case "the issuer behind the subject" `Quick
            test_the_issuer_behind_the_subject_does_not_cancel
      ; Alcotest.test_case "refused" `Quick test_a_cancel_that_is_refused
      ; Alcotest.test_case "by mode" `Quick test_a_cancel_by_mode
      ; Alcotest.test_case "what a record names" `Quick test_what_a_record_names
      ] )
  ; ( "allowlist"
    , [ Alcotest.test_case "register and remove" `Quick test_an_admin_registers_and_removes
      ; Alcotest.test_case "refused" `Quick test_a_registration_that_is_refused
      ; Alcotest.test_case "by mode" `Quick test_a_registration_by_mode
      ; Alcotest.test_case "the registrar behind a block" `Quick
            test_the_registrar_does_not_cancel_the_block_of_a_removal
      ; Alcotest.test_case "an admission through an entry" `Quick
            test_an_admission_through_a_registration
      ; Alcotest.test_case "a grant of an Admin assignment" `Quick
            test_a_grant_of_an_admin_assignment
      ; Alcotest.test_case "a held removal" `Quick test_a_held_removal_keeps_the_entry_out
      ; Alcotest.test_case "an invitation spends the entry" `Quick
            test_an_invitation_admission_spends_the_entry
      ] )
  ]
