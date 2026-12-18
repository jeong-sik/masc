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
let in_general = { G.channel_team_id = team; channel_id = general }
let grant_of text = get (Slack_guest_grant_id.of_string text)

let with_installation f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    F.create_person_keeper t ~owner:t.F.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
    f t)
;;

let grant ?(keeper = workers) ?(subject = person) (t : F.t) ~author id =
  match G.grant t.zone ~author ~engine_name:keeper ~subject ~draw:(fun () -> id) with
  | Ok grant_id -> grant_id
  | Error error -> Alcotest.failf "no grant was written: %s" (G.error_to_string error)
;;

let revoke (t : F.t) ~author grant_id =
  match G.revoke t.zone ~author grant_id with
  | Ok () -> ()
  | Error error -> Alcotest.failf "the revocation was refused: %s" (G.error_to_string error)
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
let admitted ?(keeper = workers) ?(slack_user_id = guest_user) ?channel (t : F.t) =
  match Z.read t.zone with
  | Error (_ : Z.uncertain) -> Alcotest.fail "no trusted snapshot"
  | Ok trusted ->
    (match G.admits trusted ~engine_name:keeper ~team_id:team ~slack_user_id ~channel with
     | Ok grant_id -> Slack_guest_grant_id.to_string grant_id
     | Error refusal -> G.refusal_to_string refusal)
;;

let refused refusal = G.refusal_to_string refusal

(* ---- the checks ---- *)

(* The person's own grant comes before a grant of the channel they write in.
   A channel grant names the workspace of the channel, which a Slack Connect
   member does not share. *)
let a_person_grant_comes_before_a_channel_grant () =
  with_installation (fun t ->
    let channel_grant = grant t ~author:t.worker_user_id ~subject:channel "guest-1" in
    Alcotest.(check string)
      "a member of the channel"
      "guest-1"
      (admitted ~slack_user_id:other_user ~channel:in_general t);
    Alcotest.(check string) "outside the channel" (refused G.Not_a_guest) (admitted t);
    Alcotest.(check string)
      "a channel of that id in another workspace"
      (refused G.Not_a_guest)
      (admitted ~channel:{ in_general with G.channel_team_id = other_team } t);
    Alcotest.(check string)
      "the channel on another Keeper"
      (refused G.Not_a_guest)
      (admitted ~keeper:luna ~channel:in_general t);
    let person_grant = grant t ~author:t.worker_user_id "guest-2" in
    Alcotest.(check string) "the person's own grant" "guest-2" (admitted ~channel:in_general t);
    revoke t ~author:t.worker_user_id person_grant;
    Alcotest.(check string) "the channel once the person's is revoked" "guest-1" (admitted ~channel:in_general t);
    revoke t ~author:t.worker_user_id channel_grant;
    Alcotest.(check string) "nothing once both are revoked" (refused G.Not_a_guest) (admitted ~channel:in_general t))
;;

(* A held person grant is skipped, and the channel grant lets the person in. *)
let a_held_person_grant_falls_back_to_the_channel () =
  skip_for_superuser ();
  with_installation (fun t ->
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.worker_user_id ~subject:channel "guest-1" in
    let person_grant = grant t ~author:t.worker_user_id "guest-2" in
    let t = revoked_blocked t ~author:t.worker_user_id person_grant in
    Alcotest.(check string) "the channel grant" "guest-1" (admitted ~channel:in_general t))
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
      (admitted ~channel:in_general t);
    revoke t ~author:t.worker_user_id person_grant;
    Alcotest.(check string) "revoked again" (refused G.Not_a_guest) (admitted t))
;;

(* A held channel grant with no grant of the person's own is named as the
   channel's. It holds no other grant back: one that names the person can
   still be written, and lets them in. *)
let a_held_channel_grant_leaves_room_for_the_person_s_own () =
  skip_for_superuser ();
  with_installation (fun t ->
    let channel_grant = grant t ~author:t.worker_user_id ~subject:channel "guest-1" in
    let t = revoked_blocked t ~author:t.worker_user_id channel_grant in
    Alcotest.(check string)
      "held"
      (refused (G.Channel_grant_revocation_pending (grant_of "guest-1")))
      (admitted ~channel:in_general t);
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.worker_user_id "guest-2" in
    Alcotest.(check string) "the person's own" "guest-2" (admitted ~channel:in_general t))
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
      , [ Alcotest.test_case "a person before a channel" `Quick a_person_grant_comes_before_a_channel_grant
        ; Alcotest.test_case "a held person grant" `Quick a_held_person_grant_falls_back_to_the_channel
        ; Alcotest.test_case "a held grant alone" `Quick a_held_grant_alone_lets_nobody_in
        ; Alcotest.test_case "a held channel grant" `Quick a_held_channel_grant_leaves_room_for_the_person_s_own
        ; Alcotest.test_case "a disabled owner" `Quick a_disabled_owner_lets_nobody_in
        ; Alcotest.test_case "an owner held" `Quick an_owner_whose_revocation_is_held_lets_nobody_in
        ; Alcotest.test_case "an Operator Keeper" `Quick an_operator_keeper_grant_lets_the_person_in
        ] )
    ]
;;
