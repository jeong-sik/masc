open Test_authz_state_fixture

module K = Authz_record.Kind

module M = Authz_mode_event

module R = Authz_record
module S = Authz_state

module People = Authz_principal_state

module Pe = Authz_principal_event

let check_inactive label state record =
  match step state record with
  | Error (S.Author_inactive id) ->
    Alcotest.(check string) label "user-2" (Authz_types.User_id.to_string id)
  | other -> Alcotest.failf "%s: %s" label (step_label other)
;;

(* A disable and a deletion are intents on the principal, and an enable has
   none. A disabled or deleted principal writes nothing. *)
let test_a_principal_record () =
  let disabled =
    applied_change
      "a disable"
      (two_admins ())
      (principal_record ~by:user (Pe.Disabled { user_id = bob }))
      (Some "disable of principal:human:user-2")
  in
  check_inactive "bob writes while disabled" disabled (admin_record ~by:bob ~user_id:user);
  (match step disabled (admin_record ~by:user ~user_id:user) with
   | Error refusal ->
     Alcotest.(check string)
       "a disabled Admin does not count as the one that remains"
       "user-1 is the last Admin, so the assignment stays"
       (S.refusal_to_string refusal)
   | Ok _ -> Alcotest.fail "the last Admin that acts was revoked");
  let enabled =
    applied_change
      "an enable"
      disabled
      (principal_record ~by:user (Pe.Enabled { user_id = bob }))
      None
  in
  let deleted =
    applied_change
      "a deletion"
      enabled
      (principal_record ~by:user (Pe.Deleted { user_id = bob; identity = identity_of "222" }))
      (Some "delete of principal:human:user-2")
  in
  check_inactive "bob writes once deleted" deleted (admin_record ~by:bob ~user_id:user);
  Alcotest.(check bool) "the identity is free" true
    (Option.is_none (People.find_identity deleted.S.principals (identity_of "222")))
;;

let test_a_principal_record_by_mode () =
  let disable = principal_record ~by:user (Pe.Disabled { user_id = bob }) in
  (match step S.empty disable with
   | Error (S.Before_bootstrap K.Principal) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  match step (step_ok (two_admins ()) (mode_record M.Off workspace)) disable with
  | Error (S.Accounts_off K.Principal) -> ()
  | other -> Alcotest.failf "while the accounts are off: %s" (step_label other)
;;

module Se = Authz_session_event
module Sessions = Authz_session_state

let session_of text = id_of_string Authz_types.Session_id.of_string text

let first_session = session_of "session-1"

let second_session = session_of "session-2"

let session_record ?(closes = []) ~by event =
  match Se.to_body event with
  | Error _ -> Alcotest.fail "fixture session body refused"
  | Ok body ->
    R.closing (record_by ~author:(human by) K.Session body) ~closes:(List.map (fun held -> held.S.aborted) closes)
;;

let issued ?replaces ~by session_id =
  Se.Issued { session_id; user_id = by; secret_digest = Se.Secret_digest.of_secret "secret"; replaces }
;;

let session_status state session_id =
  match Sessions.find state.S.sessions session_id with
  | None -> "none"
  | Some { Sessions.status = Sessions.Open; user_id; _ } -> "open for " ^ Authz_types.User_id.to_string user_id
  | Some { Sessions.status = Sessions.Cut_off; _ } -> "cut off"
  | Some { Sessions.status = Sessions.Revoked; _ } -> "revoked"
  | Some { Sessions.status = Sessions.Replaced by; _ } -> "replaced by " ^ Authz_types.Session_id.to_string by
;;

(* A sign-in that ends nothing takes no intent. A sign-in that ends the session
   its browser held, and a sign-out, are Revoke intents on the session they
   end (design 8.1 and 8.2). *)
let test_sessions_and_their_intents () =
  let signed_in =
    applied_change "a sign-in" (two_admins ()) (session_record ~by:user (issued ~by:user first_session)) None
  in
  Alcotest.(check string) "the session" "open for user-1" (session_status signed_in first_session);
  let acts_at now_ms =
    match Sessions.find_active signed_in.S.sessions first_session ~now_ms with
    | Ok (_ : Sessions.session) -> "acts"
    | Error Sessions.Expired -> "expired"
    | Error (Sessions.Unknown | Sessions.Ended) -> "not open"
  in
  Alcotest.(check string) "the last moment of its 7 days" "acts" (acts_at (at_ms + Sessions.lifetime_ms - 1));
  Alcotest.(check string) "7 days after its record" "expired" (acts_at (at_ms + Sessions.lifetime_ms));
  let again =
    applied_change
      "the same browser signs in as bob"
      signed_in
      (session_record ~by:bob (issued ~by:bob ~replaces:first_session second_session))
      (Some "revoke of session:session-1")
  in
  Alcotest.(check string) "the old one" "replaced by session-2" (session_status again first_session);
  Alcotest.(check string) "the new one" "open for user-2" (session_status again second_session);
  let out =
    applied_change
      "a sign-out"
      again
      (session_record ~by:bob (Se.Revoked { session_id = second_session }))
      (Some "revoke of session:session-2")
  in
  Alcotest.(check string) "signed out" "revoked" (session_status out second_session)
;;

let test_a_session_record_that_is_refused () =
  let state = step_ok (two_admins ()) (session_record ~by:user (issued ~by:user first_session)) in
  List.iter
    (fun (label, record, expected) -> Alcotest.(check string) label (S.refusal_to_string expected) (step_word state record))
    [ ( "an unreadable body"
      , record_by ~author:(human user) K.Session (body_of_json (`Assoc []))
      , S.Session_unreadable Se.Wrong_members )
    ; ( "a person who never joined"
      , session_record ~by:carol (issued ~by:carol second_session)
      , S.Session (Sessions.User_not_active carol) )
    ; ( "the id again"
      , session_record ~by:bob (issued ~by:bob first_session)
      , S.Session (Sessions.Already_issued first_session) )
    ];
  let bob_is_a_member = step_ok state (admin_record ~by:user ~user_id:bob) in
  Alcotest.(check string)
    "a Member ends another's session"
    (S.refusal_to_string (S.Session (Sessions.Not_the_owner { session_id = first_session; author = bob })))
    (step_word bob_is_a_member (session_record ~by:bob (Se.Revoked { session_id = first_session })));
  let disabled = step_ok state (principal_record ~by:bob (Pe.Disabled { user_id = user })) in
  match step disabled (session_record ~by:user (Se.Revoked { session_id = first_session })) with
  | Error (S.Author_inactive id) ->
    Alcotest.(check string) "a disabled principal writes no session record" "user-1" (Authz_types.User_id.to_string id)
  | other -> Alcotest.failf "a disabled principal: %s" (step_label other)
;;

let test_a_session_record_by_mode () =
  let record = session_record ~by:user (issued ~by:user first_session) in
  (match step S.empty record with
   | Error (S.Before_bootstrap K.Session) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  match step (step_ok (two_admins ()) (mode_record M.Off workspace)) record with
  | Error (S.Accounts_off K.Session) -> ()
  | other -> Alcotest.failf "while the accounts are off: %s" (step_label other)
;;

(* A session whose revocation the store gave up stays blocked: no Admin cancels
   the block, and a sign-out by its owner or a new sign-in of its browser
   closes it. *)
let test_a_blocked_session () =
  let state = step_ok (two_admins ()) (session_record ~by:user (issued ~by:user first_session)) in
  let subject = Authz_records.Subject.Session first_session in
  let blocked = held subject in
  let state = S.hold_revocations state [ blocked ] in
  Alcotest.(check string) "blocked" "pending" (revocation_word state subject);
  Alcotest.(check string)
    "an Admin does not cancel it"
    (S.refusal_to_string (S.Cancel_owner_unknown subject))
    (cancel_word state (cancel_record blocked));
  let out = step_ok state (session_record ~closes:[ blocked ] ~by:user (Se.Revoked { session_id = first_session })) in
  Alcotest.(check string) "a sign-out closes it" "clear" (revocation_word out subject);
  Alcotest.(check string) "and ends the session" "revoked" (session_status out first_session);
  let again =
    step_ok state (session_record ~closes:[ blocked ] ~by:bob (issued ~by:bob ~replaces:first_session second_session))
  in
  Alcotest.(check string) "a new sign-in closes it" "clear" (revocation_word again subject);
  Alcotest.(check string) "and ends the session" "replaced by session-2" (session_status again first_session)
;;

(* A delegate policy is a subject a revocation can name (design 4.2-2), but
   nothing in this state owns one yet: an Admin cannot cancel its block, and the
   owner rule arrives with [Authz_delegate_policy_state] in D2. *)
let test_a_policy_subject_has_no_owner_behind_it () =
  let policy = id_of_string Authz_types.Policy_id.of_string "policy-1" in
  let subject = Authz_records.Subject.Policy policy in
  let blocked = held subject in
  let state = S.hold_revocations (two_admins ()) [ blocked ] in
  Alcotest.(check string) "blocked" "pending" (revocation_word state subject);
  Alcotest.(check string)
    "an Admin does not cancel it"
    (S.refusal_to_string (S.Cancel_owner_unknown subject))
    (cancel_word state (cancel_record blocked))
;;

module Sl = Authz_slack_link_event

let first_link = id_of_string Authz_types.Slack_link_id.of_string "link-1"

let slack_team = id_of_string Authz_types.Slack_team_id.of_string "T0TEAM1"

let slack_user = id_of_string Authz_types.Slack_user_id.of_string "U0ALICE1"

let slack_link_record ?(closes = []) ~by event =
  match Sl.to_body event with
  | Error _ -> Alcotest.fail "fixture Slack link body refused"
  | Ok body ->
    R.closing
      (record_by ~author:(human by) K.Slack_link body)
      ~closes:(List.map (fun held -> held.S.aborted) closes)
;;

let slack_linked =
  Sl.Linked { link_id = first_link; user_id = user; team_id = slack_team; slack_user_id = slack_user }
;;

let slack_unlinked = Sl.Unlinked { link_id = first_link }

(* The live link of the Slack account, as the fold leaves it. Whether the
   account acts as its owner is {!Authz_slack_link.owner}, on a trusted
   snapshot (test_authz_slack_link). *)
let slack_account state =
  match Authz_slack_link_state.link_of_account state.S.slack_links ~team_id:slack_team ~slack_user_id:slack_user with
  | None -> "nobody"
  | Some (link_id, owner) ->
    Printf.sprintf "%s of %s" (Authz_types.Slack_link_id.to_string link_id) (Authz_types.User_id.to_string owner)
;;

(* A link takes no intent. An unlink is a Revoke intent on the link (design
   8.2), so a log restored from before it does not bring the link back. A
   disable keeps the link. An unlink that was given up
   holds the link, no Admin cancels the block, and its owner closes it by
   unlinking again. *)
let test_slack_links_and_their_intents () =
  let linked = applied_change "a link" (two_admins ()) (slack_link_record ~by:user slack_linked) None in
  Alcotest.(check string) "the live link" "link-1 of user-1" (slack_account linked);
  Alcotest.(check int) "the links of the owner" 1 (List.length (S.slack_links_of linked user));
  let disabled = step_ok linked (principal_record ~by:bob (Pe.Disabled { user_id = user })) in
  Alcotest.(check string) "a disable keeps the link" "link-1 of user-1" (slack_account disabled);
  let unlinked =
    applied_change
      "an unlink"
      linked
      (slack_link_record ~by:user slack_unlinked)
      (Some "revoke of slack_link:link-1")
  in
  Alcotest.(check string) "after the unlink" "nobody" (slack_account unlinked);
  Alcotest.(check int) "no link of the owner" 0 (List.length (S.slack_links_of unlinked user));
  let subject = Authz_records.Subject.Slack_link first_link in
  let blocked = held subject in
  let state = S.hold_revocations linked [ blocked ] in
  Alcotest.(check string) "a blocked link" "pending" (revocation_word state subject);
  Alcotest.(check string)
    "an Admin does not cancel it"
    (S.refusal_to_string (S.Cancel_owner_unknown subject))
    (cancel_word state (cancel_record blocked));
  let out = step_ok state (slack_link_record ~closes:[ blocked ] ~by:user slack_unlinked) in
  Alcotest.(check string) "an unlink again closes it" "clear" (revocation_word out subject);
  Alcotest.(check string) "and ends the link" "nobody" (slack_account out)
;;

(* A deleted principal writes no unlink, so the deletion record ends its
   links: the Slack account is free for another person, and the id of the
   ended link stays used. *)
let test_a_deleted_owner_frees_the_slack_account () =
  let linked = step_ok (two_admins ()) (slack_link_record ~by:user slack_linked) in
  let deleted =
    step_ok linked (principal_record ~by:bob (Pe.Deleted { user_id = user; identity = alice_identity }))
  in
  Alcotest.(check int) "no link of the deleted person" 0 (List.length (S.slack_links_of deleted user));
  Alcotest.(check string) "the Slack account" "nobody" (slack_account deleted);
  let second_link = id_of_string Authz_types.Slack_link_id.of_string "link-2" in
  let relinked =
    step_ok
      deleted
      (slack_link_record
         ~by:bob
         (Sl.Linked { link_id = second_link; user_id = bob; team_id = slack_team; slack_user_id = slack_user }))
  in
  Alcotest.(check string) "linked by another person" "link-2 of user-2" (slack_account relinked);
  match
    step
      deleted
      (slack_link_record
         ~by:bob
         (Sl.Linked { link_id = first_link; user_id = bob; team_id = slack_team; slack_user_id = slack_user }))
  with
  | Error (S.Slack_link (Authz_slack_link_state.Link_id_used _)) -> ()
  | other -> Alcotest.failf "the id of the ended link: %s" (step_label other)
;;

let test_a_slack_link_record_by_mode () =
  let record = slack_link_record ~by:user slack_linked in
  (match step S.empty record with
   | Error (S.Before_bootstrap K.Slack_link) -> ()
   | other -> Alcotest.failf "before the bootstrap: %s" (step_label other));
  match step (step_ok (two_admins ()) (mode_record M.Off workspace)) record with
  | Error (S.Accounts_off K.Slack_link) -> ()
  | other -> Alcotest.failf "while the accounts are off: %s" (step_label other)
;;

module Pa = Authz_pat_event
module Pats = Authz_pat_state
module Sc = Authz_service_credential_event
module Scs = Authz_service_credential_state

let first_pat = id_of_string Authz_types.Pat_id.of_string "pat-1"

let second_pat = id_of_string Authz_types.Pat_id.of_string "pat-2"

let first_credential = id_of_string Authz_types.Service_credential_id.of_string "cred-1"

let digest_of of_hex =
  match of_hex (String.make 64 'a') with
  | Some digest -> digest
  | None -> Alcotest.fail "fixture digest refused"
;;

let pat_record ~author event =
  match Pa.to_body event with
  | Error _ -> Alcotest.fail "fixture PAT body refused"
  | Ok body -> record_by ~author K.Pat body
;;

let pat_issued ?expires_at_ms ~by pat_id =
  Pa.Issued
    { pat_id
    ; user_id = by
    ; secret_digest = digest_of Authz_credential_token.Pat.Digest.of_hex
    ; scope = Authz_types.Authorization_scope.all
    ; expires_at_ms
    ; name = None
    }
;;

let credential_record event =
  match Sc.to_body event with
  | Error _ -> Alcotest.fail "fixture Service credential body refused"
  | Ok body -> record_by ~author:Authz_records.Author.Local_operator K.Internal_service_credential body
;;

(* Plan C4-4: a Member does not revoke another's PAT, a PAT is not revoked
   twice, it expires at its expiry, and its revocation is a Revoke intent. *)
let test_pats_and_their_intents () =
  let issued =
    applied_change
      "a PAT"
      (two_admins ())
      (pat_record ~author:(human user) (pat_issued ~expires_at_ms:(at_ms + 1000) ~by:user first_pat))
      None
  in
  let acts_at state now_ms =
    match Pats.find_active state.S.pats first_pat ~now_ms with
    | Ok (_ : Pats.pat) -> "acts"
    | Error Pats.Expired -> "expired"
    | Error Pats.Ended -> "revoked"
    | Error Pats.Unknown -> "unknown"
  in
  Alcotest.(check string) "before its expiry" "acts" (acts_at issued (at_ms + 999));
  Alcotest.(check string) "at its expiry" "expired" (acts_at issued (at_ms + 1000));
  refused_as
    "another's PAT"
    (step_ok issued (admin_record ~by:user ~user_id:bob))
    (pat_record ~author:(human bob) (Pa.Revoked { pat_id = first_pat }))
    (S.Pat (Pats.Not_the_owner { pat_id = first_pat; author = bob }));
  refused_as
    "a PAT for another"
    issued
    (pat_record ~author:(human bob) (pat_issued ~by:user second_pat))
    (S.Pat (Pats.Issued_for_another { author = bob; user_id = user }));
  refused_as
    "a service"
    issued
    (pat_record
       ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Service keeper_service))
       (pat_issued ~by:user second_pat))
    (S.Pat (Pats.Not_a_human (Authz_types.Principal.Service keeper_service)));
  let revoked =
    applied_change
      "its revoke"
      issued
      (pat_record ~author:(human user) (Pa.Revoked { pat_id = first_pat }))
      (Some "revoke of pat:pat-1")
  in
  Alcotest.(check string) "revoked" "revoked" (acts_at revoked at_ms);
  refused_as
    "revoked twice"
    revoked
    (pat_record ~author:(human user) (Pa.Revoked { pat_id = first_pat }))
    (S.Pat (Pats.Already_revoked first_pat))
;;

(* An Admin ends the session and the PAT of another person. Each is the intent
   that the owner's own end is, so a log restored from before it disagrees with
   the store. *)
let test_an_admin_ends_what_another_acts_with () =
  let state = step_ok (two_admins ()) (session_record ~by:user (issued ~by:user first_session)) in
  let state = step_ok state (pat_record ~author:(human user) (pat_issued ~by:user first_pat)) in
  let state =
    applied_change
      "the session"
      state
      (session_record ~by:bob (Se.Revoked { session_id = first_session }))
      (Some "revoke of session:session-1")
  in
  Alcotest.(check string) "the session ended" "revoked" (session_status state first_session);
  let state =
    applied_change
      "the PAT"
      state
      (pat_record ~author:(human bob) (Pa.Revoked { pat_id = first_pat }))
      (Some "revoke of pat:pat-1")
  in
  Alcotest.(check bool)
    "the PAT ended"
    false
    (Result.is_ok (Pats.find_active state.S.pats first_pat ~now_ms:at_ms))
;;

(* A person who is stopped comes back without the session and the PAT they had:
   one of those can be the reason they were stopped. *)
let test_a_stop_ends_what_a_person_acts_with () =
  let state = step_ok (two_admins ()) (session_record ~by:user (issued ~by:user first_session)) in
  let state = step_ok state (session_record ~by:bob (issued ~by:bob second_session)) in
  let state = step_ok state (pat_record ~author:(human bob) (pat_issued ~by:bob first_pat)) in
  let check_bob label expected state =
    Alcotest.(check (pair bool bool))
      label
      expected
      ( Result.is_ok (Sessions.find_active state.S.sessions second_session ~now_ms:at_ms)
      , Result.is_ok (Pats.find_active state.S.pats first_pat ~now_ms:at_ms) );
    Alcotest.(check string)
      (label ^ ": the other person keeps theirs")
      "open for user-1"
      (session_status state first_session)
  in
  check_bob "before" (true, true) state;
  let enabled =
    step_ok
      (step_ok state (principal_record ~by:user (Pe.Disabled { user_id = bob })))
      (principal_record ~by:user (Pe.Enabled { user_id = bob }))
  in
  check_bob "disabled and enabled again" (false, false) enabled;
  check_bob
    "the Admin role ended for a security incident"
    (false, false)
    (step_ok state (admin_ended ~cause:Admin.Security_incident ~by:user ~user_id:bob));
  check_bob
    "the Admin role ended for another reason"
    (true, true)
    (step_ok state (admin_ended ~cause:Admin.Operational ~by:user ~user_id:bob));
  (* A server that did not cut them off let bob sign out and revoke the PAT
     after the enable. Its log is still read. *)
  let ended = step_ok enabled (session_record ~by:bob (Se.Revoked { session_id = second_session })) in
  let ended = step_ok ended (pat_record ~author:(human bob) (Pa.Revoked { pat_id = first_pat })) in
  check_bob "ended after the enable" (false, false) ended
;;

(* The local operator issues and revokes a Service credential; its revocation
   is a Revoke intent. *)
let test_service_credentials_and_their_intents () =
  let issued =
    applied_change
      "a credential"
      (two_admins ())
      (credential_record
         (Sc.Issued
            { credential_id = first_credential
            ; service_id = keeper_service
            ; secret_digest = digest_of Authz_credential_token.Service_credential.Digest.of_hex
            }))
      None
  in
  let acts state =
    match Scs.find_active state.S.service_credentials first_credential with
    | Ok (_ : Scs.credential) -> "acts"
    | Error Scs.Ended -> "revoked"
    | Error Scs.Unknown -> "unknown"
  in
  Alcotest.(check string) "issued" "acts" (acts issued);
  let revoked =
    applied_change
      "its revoke"
      issued
      (credential_record (Sc.Revoked { credential_id = first_credential }))
      (Some "revoke of service_credential:cred-1")
  in
  Alcotest.(check string) "revoked" "revoked" (acts revoked);
  refused_as
    "revoked twice"
    revoked
    (credential_record (Sc.Revoked { credential_id = first_credential }))
    (S.Service_credential (Scs.Already_revoked first_credential));
  match step S.empty (credential_record (Sc.Revoked { credential_id = first_credential })) with
  | Error (S.Before_bootstrap K.Internal_service_credential) -> ()
  | other -> Alcotest.failf "before the bootstrap: %s" (step_label other)
;;

module Pae = Authz_provider_account_event
module Pas = Authz_provider_account_state

(* Plan D1-1: a person links an account for themselves once, takes no intent,
   and links none for another, an Admin included. *)
let test_provider_accounts () =
  let state =
    applied_change "a link" (two_admins ()) (account_record ~author:(human user) (linked ~by:user)) None
  in
  Alcotest.(check (option string))
    "its owner"
    (Some (Authz_types.User_id.to_string user))
    (Option.map Authz_types.User_id.to_string (Pas.owner state.S.provider_accounts first_account));
  (match Pas.find state.S.provider_accounts first_account with
   | Some { Pas.owner; kind = Pas.Login { integration_id } } ->
     Alcotest.(check bool) "its login owner" true (Authz_types.User_id.equal owner user);
     Alcotest.(check bool)
       "its login integration"
       true
       (Authz_types.Integration_id.equal integration_id first_integration)
   | Some { Pas.owner = _; kind = Pas.Key _ } | None ->
     Alcotest.fail "the linked login account is not in the state with its integration");
  refused_as
    "linked twice"
    state
    (account_record ~author:(human user) (linked ~by:user))
    (S.Provider_account (Pas.Already_linked first_account));
  refused_as
    "an Admin links one for another"
    (two_admins ())
    (account_record ~author:(human bob) (linked ~by:user))
    (S.Provider_account (Pas.Linked_for_another { author = bob; user_id = user }));
  refused_as
    "a service"
    (two_admins ())
    (account_record
       ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Service keeper_service))
       (linked ~by:user))
    (S.Provider_account (Pas.Not_a_human (Authz_types.Principal.Service keeper_service)))
;;

(* RFC a-persons-api-key-is-their-own-provider-account 3.1 and 5: a key
   account is a record of its own, written under the conditions of a login
   account, and its body is read back member for member. *)
let test_key_accounts () =
  let state =
    applied_change
      "a key link"
      (two_admins ())
      (account_record ~author:(human user) (key_linked ~by:user))
      None
  in
  (match Pas.find state.S.provider_accounts key_account with
   | Some { Pas.owner; kind = Pas.Key { integration_id; generation } } ->
     Alcotest.(check bool) "its owner" true (Authz_types.User_id.equal owner user);
     Alcotest.(check bool)
       "its integration"
       true
       (Authz_types.Integration_id.equal integration_id first_integration);
     Alcotest.(check bool)
       "the first generation"
       true
       (Authz_types.Key_generation.equal generation Authz_types.Key_generation.first)
   | Some { Pas.owner = _; kind = Pas.Login _ } -> Alcotest.fail "the key account reads as a login account"
   | None -> Alcotest.fail "the key account is not in the state");
  (match Pas.find state.S.provider_accounts first_account with
   | None -> ()
   | Some (_ : Pas.account) -> Alcotest.fail "an account no record linked is in the state");
  (match Pae.to_body (key_linked ~by:user) with
   | Error _ -> Alcotest.fail "fixture key account body refused"
   | Ok body ->
     Alcotest.(check string)
       "the body on disk"
       {|{"event":"key_linked","provider_account_id":"claude-code-key-user","user_id":"user-1","integration_id":"claude_code"}|}
       (Authz_body.to_string body);
     (match Pae.of_body body with
      | Ok event -> Alcotest.(check bool) "read back" true (Pae.equal event (key_linked ~by:user))
      | Error error -> Alcotest.failf "its own body is refused: %s" (Pae.error_to_string error)));
  (* A login account carries integration_id on disk in strict member order. *)
  (match Pae.to_body (linked ~by:user) with
   | Error _ -> Alcotest.fail "fixture login account body refused"
   | Ok body ->
     Alcotest.(check string)
       "the body of a login account on disk"
       {|{"event":"linked","provider_account_id":"claude-code-user","user_id":"user-1","integration_id":"claude_code"}|}
       (Authz_body.to_string body);
     (match Pae.of_body body with
      | Ok event -> Alcotest.(check bool) "a login body is read back" true (Pae.equal event (linked ~by:user))
      | Error error -> Alcotest.failf "its own login body is refused: %s" (Pae.error_to_string error)));
  refused_as
    "a key linked twice"
    state
    (account_record ~author:(human user) (key_linked ~by:user))
    (S.Provider_account (Pas.Already_linked key_account));
  refused_as
    "a login on the id of a key account"
    state
    (account_record
       ~author:(human user)
       (Pae.Linked { provider_account_id = key_account; user_id = user; integration_id = first_integration }))
    (S.Provider_account (Pas.Already_linked key_account));
  refused_as
    "an Admin links a key for another"
    (two_admins ())
    (account_record ~author:(human bob) (key_linked ~by:user))
    (S.Provider_account (Pas.Linked_for_another { author = bob; user_id = user }));
  refused_as
    "a person who is not active"
    (two_admins ())
    (account_record ~author:(human carol) (key_linked ~by:carol))
    (S.Provider_account (Pas.User_not_active carol));
  let members_of members = record_by ~author:(human user) K.Provider_account (body_of_json (`Assoc members)) in
  let text value = `String value in
  refused_as
    "the members in another order"
    (two_admins ())
    (members_of
       [ "event", text "key_linked"
       ; "user_id", text "user-1"
       ; "provider_account_id", text "claude-code-key-user"
       ; "integration_id", text "claude_code"
       ])
    (S.Provider_account_unreadable Pae.Wrong_members);
  refused_as
    "a key account with no integration"
    (two_admins ())
    (members_of
       [ "event", text "key_linked"
       ; "provider_account_id", text "claude-code-key-user"
       ; "user_id", text "user-1"
       ])
    (S.Provider_account_unreadable Pae.Wrong_members);
  refused_as
    "a login account with no integration"
    (two_admins ())
    (members_of
       [ "event", text "linked"
       ; "provider_account_id", text "claude-code-user"
       ; "user_id", text "user-1"
       ])
    (S.Provider_account_unreadable Pae.Wrong_members);
  refused_as
    "a login account with members in another order"
    (two_admins ())
    (members_of
       [ "event", text "linked"
       ; "user_id", text "user-1"
       ; "provider_account_id", text "claude-code-user"
       ; "integration_id", text "claude_code"
       ])
    (S.Provider_account_unreadable Pae.Wrong_members);
  refused_as
    "a login account with an invalid integration"
    (two_admins ())
    (members_of
       [ "event", text "linked"
       ; "provider_account_id", text "claude-code-user"
       ; "user_id", text "user-1"
       ; "integration_id", text ""
       ])
    (S.Provider_account_unreadable (Pae.Invalid_integration_id Authz_id.Empty))
;;

module Re = Authz_runtime_event
module Rs = Authz_runtime_state

let second_runtime = id_of_string Authz_types.Runtime_id.of_string "claude-code-user.claude-opus-5-5"

(* Plan D1: a person makes a Runtime on an account they own, with its Self
   grant, once; an Admin makes none for another person, nor on the account of
   another person, and a grant id names one grant. *)
let test_runtimes () =
  let linked_state =
    applied_change "a link" (two_admins ()) (account_record ~author:(human user) (linked ~by:user)) None
  in
  refused_as
    "on an account no one linked"
    (two_admins ())
    (runtime_record ~author:(human user) (made ~by:user ()))
    (S.Runtime (Rs.Account_not_theirs { provider_account_id = first_account; user_id = user }));
  let state =
    applied_change "a Runtime" linked_state (runtime_record ~author:(human user) (made ~by:user ())) None
  in
  Alcotest.(check (list (pair string string)))
    "its owner owns it with its Self grant"
    [ Authz_types.Runtime_id.to_string first_runtime, Authz_types.Grant_id.to_string first_grant ]
    (List.map
       (fun (id, (runtime : Rs.runtime)) ->
         ( Authz_types.Runtime_id.to_string id
         , Authz_types.Grant_id.to_string runtime.Rs.self_grant ))
       (Rs.owned_by state.S.runtimes user));
  Alcotest.(check (list string))
    "its Self grant keeps the effects the record names"
    [ "invoke_model"; "use_tool" ]
    (List.concat_map
       (fun (_, (runtime : Rs.runtime)) ->
         List.map Authz_types.Effect.to_string (Authz_types.Effect.Set.elements runtime.Rs.self_effects))
       (Rs.owned_by state.S.runtimes user));
  List.iter
    (fun asked ->
      let state =
        applied_change
          "a Runtime that asks"
          linked_state
          (runtime_record ~author:(human user) (made ~asked ~by:user ()))
          None
      in
      Alcotest.(check (option bool))
        "it asks for what its record says"
        (Some true)
        (Option.map
           (fun (runtime : Rs.runtime) -> Re.equal_asked asked runtime.Rs.asked)
           (Rs.find state.S.runtimes first_runtime)))
    [ only_a_model
    ; { only_a_model with Re.effort = Some Llm_provider.Reasoning_effort.High }
    ; { only_a_model with Re.thinking = Some false }
    ];
  let written asked =
    record_by
      ~author:(human user)
      K.Runtime
      (body_of_json
         (`Assoc
             ([ "event", `String "made"
              ; "runtime_id", `String (Authz_types.Runtime_id.to_string first_runtime)
              ; "provider_account_id", `String (Authz_types.Provider_account_id.to_string first_account)
              ]
              @ asked
              @ [ "user_id", `String (Authz_types.User_id.to_string user)
                ; "grant_id", `String (Authz_types.Grant_id.to_string first_grant)
                ; "self_effects", `List [ `String "invoke_model" ]
                ])))
  in
  refused_as
    "a record that does not say what it asks for"
    linked_state
    (written [])
    (S.Runtime_unreadable Re.Wrong_members);
  refused_as
    "an effort nobody takes"
    linked_state
    (written [ "model", `String "claude-sonnet-5-5"; "effort", `String "very"; "thinking", `Null ])
    (S.Runtime_unreadable (Re.Unknown_effort "very"));
  Alcotest.(check int) "another person owns none" 0 (List.length (Rs.owned_by state.S.runtimes bob));
  refused_as
    "made twice"
    state
    (runtime_record ~author:(human user) (made ~grant_id:second_grant ~by:user ()))
    (S.Runtime (Rs.Already_made first_runtime));
  refused_as
    "a grant named twice"
    state
    (runtime_record ~author:(human user) (made ~runtime_id:second_runtime ~by:user ()))
    (S.Runtime (Rs.Grant_named_before first_grant));
  refused_as
    "an Admin makes one for another"
    linked_state
    (runtime_record ~author:(human bob) (made ~by:user ()))
    (S.Runtime (Rs.Made_for_another { author = bob; user_id = user }));
  refused_as
    "an Admin makes one on the account of another"
    linked_state
    (runtime_record ~author:(human bob) (made ~by:bob ()))
    (S.Runtime (Rs.Account_not_theirs { provider_account_id = first_account; user_id = bob }));
  refused_as
    "a service"
    linked_state
    (runtime_record
       ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Service keeper_service))
       (made ~by:user ()))
    (S.Runtime (Rs.Not_a_human (Authz_types.Principal.Service keeper_service)))
;;

module Pc = Authz_player_credential_event
module Pcs = Authz_player_credential_state

let first_player_credential =
  id_of_string Authz_types.Player_credential_id.of_string "play-1"
;;

let first_player_name = id_of_string Authz_types.Player_name.of_string "minsu"

let player_credential_record ~author event =
  match Pc.to_body event with
  | Error _ -> Alcotest.fail "fixture player credential body refused"
  | Ok body -> record_by ~author K.Player_credential body
;;

let test_player_credentials_and_their_intents () =
  let state = two_admins () in
  let issued_event =
    Pc.Issued
      { credential_id = first_player_credential
      ; player_name = first_player_name
      ; secret_digest = digest_of Authz_credential_token.Player_credential.Digest.of_hex
      ; expires_at_ms = at_ms + 60_000
      }
  in
  let issued =
    applied_change
      "Admin issues a Player credential"
      state
      (player_credential_record ~author:(human user) issued_event)
      None
  in
  let acts s ~now_ms =
    match Pcs.find_active s.S.player_credentials first_player_credential ~now_ms with
    | Ok (_ : Pcs.credential) -> "acts"
    | Error Pcs.Ended -> "revoked"
    | Error Pcs.Expired -> "expired"
    | Error Pcs.Unknown -> "unknown"
  in
  Alcotest.(check string) "active before expiry" "acts" (acts issued ~now_ms:at_ms);
  Alcotest.(check string) "expired at expiry" "expired" (acts issued ~now_ms:(at_ms + 60_000));
  let revoked =
    applied_change
      "Admin revokes the Player credential"
      issued
      (player_credential_record
         ~author:Authz_records.Author.Local_operator
         (Pc.Revoked { credential_id = first_player_credential }))
      (Some "revoke of player_credential:play-1")
  in
  Alcotest.(check string) "revoked" "revoked" (acts revoked ~now_ms:at_ms);
  refused_as
    "revoked twice"
    revoked
    (player_credential_record
       ~author:(human user)
       (Pc.Revoked { credential_id = first_player_credential }))
    (S.Player_credential (Pcs.Already_revoked first_player_credential));
  let bob_is_member =
    applied_change
      "revoke bob admin"
      state
      (admin_record ~by:user ~user_id:bob)
      (Some "revoke of principal:human:user-2")
  in
  refused_as
    "Member cannot issue a Player credential"
    bob_is_member
    (player_credential_record ~author:(human bob) issued_event)
    (S.Player_credential (Pcs.Author_is_not_an_admin (Authz_types.Principal.Human bob)))
;;

let suites =
  [ ( "principal records"
    , [ Alcotest.test_case "disable, enable, delete" `Quick test_a_principal_record
      ; Alcotest.test_case "by mode" `Quick test_a_principal_record_by_mode
      ] )
  ; ( "sessions"
    , [ Alcotest.test_case "and their intents" `Quick test_sessions_and_their_intents
      ; Alcotest.test_case "refused" `Quick test_a_session_record_that_is_refused
      ; Alcotest.test_case "by mode" `Quick test_a_session_record_by_mode
      ; Alcotest.test_case "blocked" `Quick test_a_blocked_session
      ; Alcotest.test_case "a policy has no owner behind it" `Quick
            test_a_policy_subject_has_no_owner_behind_it
      ] )
  ; ( "slack links"
    , [ Alcotest.test_case "and their intents" `Quick test_slack_links_and_their_intents
      ; Alcotest.test_case "a deleted owner" `Quick test_a_deleted_owner_frees_the_slack_account
      ; Alcotest.test_case "by mode" `Quick test_a_slack_link_record_by_mode
      ] )
  ; ( "credentials"
    , [ Alcotest.test_case "PATs and their intents" `Quick test_pats_and_their_intents
      ; Alcotest.test_case "ended by an Admin" `Quick test_an_admin_ends_what_another_acts_with
      ; Alcotest.test_case "ended by a stop" `Quick test_a_stop_ends_what_a_person_acts_with
      ; Alcotest.test_case
            "Service credentials and their intents"
            `Quick
            test_service_credentials_and_their_intents
      ; Alcotest.test_case
            "Player credentials and their intents"
            `Quick
            test_player_credentials_and_their_intents
      ] )
  ; ( "provider accounts"
    , [ Alcotest.test_case "linked by their owner" `Quick test_provider_accounts
      ; Alcotest.test_case "a key account is a record of its own" `Quick test_key_accounts
      ] )
  ; ( "runtimes"
    , [ Alcotest.test_case "made by their owner on their account" `Quick test_runtimes
      ] )
  ]
