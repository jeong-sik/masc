(* Which Slack guest grant lets a Slack person talk to a Keeper
   (Authz_slack_guest.admits), against the writer zone on real files: each
   case bootstraps a fresh installation with an Admin, a member, the Operator
   Keeper [luna] and the member's Person Keeper. A held revocation, a
   disabled owner and an owner whose revocation is held let nobody in. No
   network. *)

open Authz_types
module F = Masc_test_rbac_fixture
module G = Authz_slack_guest
module E = Authz_slack_guest_event
module Pe = Authz_principal_event
module Z = Authz_zone

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture value rejected"
;;

let operator_keeper = "luna"
let person_keeper = "worker-keeper"
let luna = get (Engine_name.of_string operator_keeper)
let workers = get (Engine_name.of_string person_keeper)
let nowhere = get (Engine_name.of_string "nowhere")
let team = get (Slack_team_id.of_string "T0TEAM1")
let other_team = get (Slack_team_id.of_string "T0TEAM2")
let guest_user = get (Slack_user_id.of_string "U0GUEST1")
let other_user = get (Slack_user_id.of_string "U0OTHER1")
let general = get (Slack_channel_id.of_string "C0GENERAL")
let person = E.Person { team_id = team; slack_user_id = guest_user }
let channel = E.Channel { team_id = team; channel_id = general }
let grant_of text = get (Slack_guest_grant_id.of_string text)

let with_installation f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    F.create_person_keeper t ~owner:t.F.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
    ignore (F.register_slack_owner t ~app_id:"A1" ~keeper:operator_keeper ~owner:t.admin_user_id ~team:"T0TEAM1" ~user:"UADMIN");
    ignore (F.register_slack_owner t ~app_id:"A2" ~keeper:person_keeper ~owner:t.worker_user_id ~team:"T0TEAM1" ~user:"UWORKER");
    f t)
;;

let grant ?(keeper = workers) ?subject (t : F.t) ~author id =
  let subject =
    match subject with
    | Some subject -> subject
    | None ->
      let binding, _ = Option.get (Authz_state.slack_owner (Z.snapshot t.zone).state keeper) in
      E.By_code { owner_link = binding.owner_link; team_id = team; slack_user_id = guest_user }
  in
  match G.grant t.zone ~author ~engine_name:keeper ~subject ~draw:(fun () -> id) with
  | Ok grant_id -> grant_id
  | Error error -> Alcotest.failf "no grant was written: %s" (Authz_write.error_to_string error)
;;

let revoke (t : F.t) ~author grant_id =
  match G.revoke t.zone ~author grant_id with
  | Ok () -> ()
  | Error error -> Alcotest.failf "the revocation was refused: %s" (Authz_write.error_to_string error)
;;

let principal_draft (t : F.t) event =
  { Z.author = Authz_records.Author.Authenticated (Principal.Human t.admin_user_id)
  ; kind = Authz_record.Kind.Principal
  ; body = get (Pe.to_body event)
  }
;;

let admin_writes (t : F.t) event =
  match Z.commit t.zone (principal_draft t event) with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "the principal record was refused: %s" (Z.error_detail error)
;;

let skip_for_superuser () = if Unix.geteuid () = 0 then Alcotest.skip ()

(* [write] cannot append its record: the log is read-only while the zone
   writes it, so the store keeps an intent that no record follows. The next
   start reads the given-up intent and holds its block (design 8.3). *)
let blocked (t : F.t) write =
  Unix.chmod t.log_path 0o400;
  Fun.protect ~finally:(fun () -> Unix.chmod t.log_path 0o600) (fun () ->
    if write t then Alcotest.fail "the read-only log took the record");
  match Z.open_at_start ~changes:None ~now_ms:t.now_ms ~log_path:t.log_path ~store_path:t.store_path with
  | Ok zone -> { t with zone }
  | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
;;

let revoked_blocked t ~author grant_id =
  blocked t (fun t -> Result.is_ok (G.revoke t.F.zone ~author grant_id))
;;

(* The grant that lets the person in, or why nobody is. *)
let admitted ?(keeper = workers) ?(slack_user_id = guest_user) (t : F.t) =
  match Z.read t.zone with
  | Error (_ : Z.uncertain) -> Alcotest.fail "no trusted snapshot"
  | Ok trusted ->
    (match G.admits trusted ~engine_name:keeper ~team_id:team ~slack_user_id with
     | Ok grant_id -> Slack_guest_grant_id.to_string grant_id
     | Error refusal -> G.refusal_to_string refusal)
;;

let refused refusal = G.refusal_to_string refusal

(* ---- the checks ---- *)

let only_personal_codes_admit () =
  with_installation (fun t ->
    ignore (grant t ~author:t.worker_user_id ~subject:channel "guest-1");
    ignore (grant t ~author:t.worker_user_id ~subject:person "guest-2");
    let refused_here label result = Alcotest.(check string) label (refused G.Not_a_guest) result in
    refused_here "channel" (admitted t);
    refused_here "direct record" (admitted t);
    let invitation = grant t ~author:t.worker_user_id "guest-3" in
    Alcotest.(check string) "personal code" "guest-3" (admitted t);
    refused_here "another writer" (admitted ~slack_user_id:other_user t);
    refused_here "another Keeper" (admitted ~keeper:luna t);
    revoke t ~author:t.worker_user_id invitation;
    refused_here "no fallback on revocation" (admitted t))
;;

let visible ?(app = Some ("A2", "T0TEAM1")) t user =
  let trusted = get (Z.read t.F.zone) in
  G.current_keepers trusted ~principal:(Principal.Human user) ~installation:(fun _ -> app)
  |> List.map Engine_name.to_string
;;

let only_current_guest_paths_are_visible () =
  with_installation (fun t ->
    let check = Alcotest.(check (list string)) in
    ignore (grant t ~author:t.worker_user_id ~subject:person "old-person");
    ignore (grant t ~author:t.worker_user_id ~subject:channel "old-channel");
    check "legacy rows are hidden" [] (visible t t.worker_user_id);
    ignore (grant t ~author:t.worker_user_id "invited");
    check "current owner" [person_keeper] (visible t t.worker_user_id);
    check "another manager" [] (visible t t.admin_user_id);
    check "not connected" [] (visible ~app:None t t.worker_user_id);
    check "another app" [] (visible ~app:(Some ("A3", "T0TEAM1")) t t.worker_user_id);
    check "another team" [] (visible ~app:(Some ("A2", "T0TEAM2")) t t.worker_user_id);
    let register app_id =
      ignore (F.register_slack_owner t ~app_id ~keeper:person_keeper ~owner:t.worker_user_id
          ~team:"T0TEAM1" ~user:"UWORKER")
    in
    register "A3";
    register "A2";
    check "an older registration remains hidden" [] (visible t t.worker_user_id);
    ignore (grant t ~author:t.worker_user_id "current");
    check "a fresh code restores the path" [person_keeper] (visible t t.worker_user_id))
;;

let a_held_invitation_cannot_fall_back () =
  skip_for_superuser ();
  with_installation (fun t ->
    ignore (grant t ~author:t.worker_user_id ~subject:channel "guest-1");
    let invitation = grant t ~author:t.worker_user_id "guest-2" in
    let t = revoked_blocked t ~author:t.worker_user_id invitation in
    Alcotest.(check (list string)) "no active path during revocation" [] (visible t t.worker_user_id);
    Alcotest.(check string) "held personal grant"
      (refused (G.Person_grant_revocation_pending invitation)) (admitted t))
;;

(* A grant whose revocation is held lets nobody in, though it is live in the
   state. Revoking again ends it for good. *)
let a_held_grant_alone_lets_nobody_in () =
  skip_for_superuser ();
  with_installation (fun t ->
    let person_grant = grant t ~author:t.worker_user_id "guest-1" in
    let t = revoked_blocked t ~author:t.worker_user_id person_grant in
    Alcotest.(check string)
      "held"
      (refused (G.Person_grant_revocation_pending (grant_of "guest-1")))
      (admitted t);
    revoke t ~author:t.worker_user_id person_grant;
    Alcotest.(check string) "revoked again" (refused G.Not_a_guest) (admitted t))
;;

let owner_unlink_withdraws_invitations () =
  with_installation (fun t ->
    ignore (grant t ~author:t.worker_user_id "guest-1");
    let binding, _ = Option.get (Authz_state.slack_owner (Z.snapshot t.zone).state workers) in
    ignore (get (Authz_slack_link.unlink t.zone ~person:t.worker_user_id binding.link_id));
    Alcotest.(check string) "inactive link" (refused G.Not_a_guest) (admitted t);
    Alcotest.(check bool) "cannot manage guests on a suspended link" true
      (Result.is_error (G.revoke t.zone ~author:t.worker_user_id (grant_of "guest-1")));
    let subject = E.By_code { owner_link = binding.owner_link; team_id = other_team; slack_user_id = other_user } in
    Alcotest.(check bool) "a code cannot outlive its issuer's link" true
      (Result.is_error (G.grant t.zone ~author:t.worker_user_id ~engine_name:workers ~subject
        ~draw:(fun () -> "guest-2"))))
;;

(* The owner of a Person Keeper answers for its guests: while disabled, they
   let nobody in, and once enabled again, the grant works again. *)
let a_disabled_owner_lets_nobody_in () =
  with_installation (fun t ->
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.worker_user_id "guest-1" in
    admin_writes t (Pe.Disabled { user_id = t.worker_user_id });
    Alcotest.(check string) "disabled" (refused (G.Owner_inactive t.worker_user_id)) (admitted t);
    admin_writes t (Pe.Enabled { user_id = t.worker_user_id });
    Alcotest.(check string) "enabled again" "guest-1" (admitted t))
;;

(* A disable of the owner whose record cannot be appended: the owner is still
   active in the state, and their revocation is held. *)
let an_owner_whose_revocation_is_held_lets_nobody_in () =
  skip_for_superuser ();
  with_installation (fun t ->
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.worker_user_id "guest-1" in
    let t =
      blocked t (fun t ->
        Result.is_ok (Z.commit t.F.zone (principal_draft t (Pe.Disabled { user_id = t.F.worker_user_id }))))
    in
    Alcotest.(check bool)
      "still active in the state"
      true
      (Authz_principal_state.is_active (Z.snapshot t.zone).state.principals t.worker_user_id);
    Alcotest.(check string) "held" (refused (G.Owner_revocation_pending t.worker_user_id)) (admitted t))
;;

(* An Operator Keeper has no owner to ask: its grant works whatever any
   member's state is. A Keeper nobody made has no guest. *)
let an_operator_keeper_grant_lets_the_person_in () =
  with_installation (fun t ->
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.admin_user_id ~keeper:luna "guest-1" in
    Alcotest.(check string) "the grant" "guest-1" (admitted ~keeper:luna t);
    admin_writes t (Pe.Disabled { user_id = t.worker_user_id });
    Alcotest.(check string) "a member disabled" "guest-1" (admitted ~keeper:luna t);
    Alcotest.(check string) "a Keeper nobody made" (refused G.Not_a_guest) (admitted ~keeper:nowhere t))
;;

let () =
  Alcotest.run
    "authz_slack_guest_admits"
    [ ( "admits"
      , [ Alcotest.test_case "only an invitation admits" `Quick only_personal_codes_admit
        ; Alcotest.test_case "current guest path projection" `Quick only_current_guest_paths_are_visible
        ; Alcotest.test_case "a held person grant" `Quick a_held_invitation_cannot_fall_back
        ; Alcotest.test_case "a held grant alone" `Quick a_held_grant_alone_lets_nobody_in
        ; Alcotest.test_case "owner link withdrawn" `Quick owner_unlink_withdraws_invitations
        ; Alcotest.test_case "a disabled owner" `Quick a_disabled_owner_lets_nobody_in
        ; Alcotest.test_case "an owner held" `Quick an_owner_whose_revocation_is_held_lets_nobody_in
        ; Alcotest.test_case "an Operator Keeper" `Quick an_operator_keeper_grant_lets_the_person_in
        ] )
    ]
;;
