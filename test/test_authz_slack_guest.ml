(* Slack guest grants against the writer zone, on real files: each case
   bootstraps a fresh installation with an Admin, a member, the Operator
   Keeper [luna] and the member's Person Keeper, then grants, revokes and
   reads the guests of a Keeper. No network. *)

open Authz_types
open Authz_records
module F = Masc_test_rbac_fixture
module G = Authz_slack_guest
module Gs = Authz_slack_guest_state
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
let guest_user = get (Slack_user_id.of_string "U0GUEST1")
let general = get (Slack_channel_id.of_string "C0GENERAL")
let person = E.Person { team_id = team; slack_user_id = guest_user }
let channel = E.Channel { team_id = team; channel_id = general }

let with_installation f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    F.create_person_keeper t ~owner:t.F.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
    f t)
;;

(* Ids from a list, then fresh ones. *)
let drawing values =
  let left = ref values in
  let fresh = ref 0 in
  fun () ->
    match !left with
    | value :: rest ->
      left := rest;
      value
    | [] ->
      incr fresh;
      Printf.sprintf "%032x" !fresh
;;

let grant ?(draw = drawing [ "guest-1" ]) ?(subject = person) (t : F.t) ~author ~keeper =
  match G.grant t.zone ~author ~engine_name:keeper ~subject ~draw with
  | Ok grant_id -> grant_id
  | Error error -> Alcotest.failf "no grant was written: %s" (Authz_write.error_to_string error)
;;

let revoke (t : F.t) ~author grant_id =
  match G.revoke t.zone ~author grant_id with
  | Ok () -> ()
  | Error error -> Alcotest.failf "the revocation was refused: %s" (Authz_write.error_to_string error)
;;

(* The reason the state gave, or a failure for anything else. *)
let state_refusal = function
  | Ok (_ : unit) -> Alcotest.fail "the zone took the record"
  | Error (Authz_write.Commit_failed (Z.Refused refusal)) -> Authz_state.refusal_to_string refusal
  | Error error -> Alcotest.failf "another error: %s" (Authz_write.error_to_string error)
;;

let granted_refusal result = state_refusal (Result.map (fun (_ : Slack_guest_grant_id.t) -> ()) result)
let guest_refusal refusal = Authz_state.refusal_to_string (Authz_state.Slack_guest refusal)

let subject_name = function
  | E.By_code { team_id; slack_user_id; _ }
  | E.Person { team_id; slack_user_id } ->
    Printf.sprintf "person %s/%s" (Slack_team_id.to_string team_id) (Slack_user_id.to_string slack_user_id)
  | E.Channel { team_id; channel_id } ->
    Printf.sprintf "channel %s/%s" (Slack_team_id.to_string team_id) (Slack_channel_id.to_string channel_id)
;;

let uncertain_name : Z.uncertain -> string = function
  | Z.Log_is_stopped _ -> "log stopped"
  | Z.Store_is_stopped _ -> "store stopped"
  | Z.Files_disagree _ -> "files disagree"
  | Z.Store_answers_nothing -> "store holds no answer"
;;

(* The grants of a Keeper in a trusted snapshot of the zone as it stands. *)
let grants (t : F.t) keeper =
  match Z.read t.zone with
  | Error uncertain -> Alcotest.failf "no trusted snapshot: %s" (uncertain_name uncertain)
  | Ok trusted ->
    String.concat
      ","
      (List.map
         (fun (grant_id, (grant : Gs.grant)) ->
           Slack_guest_grant_id.to_string grant_id ^ "=" ^ subject_name grant.Gs.subject)
         (Authz_state.slack_guests_of (trusted :> Z.snapshot).Z.state keeper))
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let contains ~sub text =
  let n = String.length sub in
  let rec go i = i + n <= String.length text && (String.equal (String.sub text i n) sub || go (i + 1)) in
  go 0
;;

let revoke_intent grant_id =
  {|"event":"revoke","subject":{"type":"slack_guest_grant","id":"|}
  ^ Slack_guest_grant_id.to_string grant_id
  ^ {|"}|}
;;

let admin_commit (t : F.t) event =
  Z.commit
    t.zone
    { Z.author = Author.Authenticated (Principal.Human t.admin_user_id)
    ; kind = Authz_record.Kind.Principal
    ; body = get (Pe.to_body event)
    }
;;

let admin_writes (t : F.t) event =
  match admin_commit t event with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "the principal record was refused: %s" (Z.error_detail error)
;;

let skip_for_superuser () = if Unix.geteuid () = 0 then Alcotest.skip ()

(* A record that cannot be appended: the log is read-only while the zone
   writes it, so the store keeps the intent of a revocation or a disable that
   no record follows. *)
let blocked (t : F.t) write =
  Unix.chmod t.log_path 0o400;
  Fun.protect
    ~finally:(fun () -> Unix.chmod t.log_path 0o600)
    (fun () -> if Result.is_ok (write ()) then Alcotest.fail "the read-only log took the record")
;;

let revoke_blocked (t : F.t) ~author grant_id =
  blocked t (fun () -> G.revoke t.zone ~author grant_id)
;;

(* The next start reads the given-up intent and holds the block of the grant
   (design 8.3). *)
let reopen (t : F.t) =
  match Z.open_at_start ~changes:None ~now_ms:t.now_ms ~log_path:t.log_path ~store_path:t.store_path with
  | Ok zone -> { t with zone }
  | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
;;

let held (t : F.t) grant_id =
  match Authz_state.revocation (Z.snapshot t.zone).state (Subject.Slack_guest_grant grant_id) with
  | Revocation_state.Pending -> "held"
  | Revocation_state.Not_pending -> "clear"
;;

(* ---- the checks ---- *)

(* The owner of a Person Keeper grants a person and a channel. A grant
   writes no intent. *)
let the_owner_grants_on_their_person_keeper () =
  with_installation (fun t ->
    let first = grant t ~author:t.worker_user_id ~keeper:workers in
    Alcotest.(check string) "the id" "guest-1" (Slack_guest_grant_id.to_string first);
    let (_ : Slack_guest_grant_id.t) =
      grant t ~author:t.worker_user_id ~keeper:workers ~subject:channel ~draw:(drawing [ "guest-2" ])
    in
    Alcotest.(check string)
      "the grants of the Keeper"
      "guest-1=person T0TEAM1/U0GUEST1,guest-2=channel T0TEAM1/C0GENERAL"
      (grants t workers);
    Alcotest.(check string) "the Operator Keeper has none" "" (grants t luna);
    Alcotest.(check bool)
      "a grant writes no intent"
      false
      (contains ~sub:{|"type":"slack_guest_grant"|} (read_file t.store_path)))
;;

let an_admin_grants_on_an_operator_keeper () =
  with_installation (fun t ->
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.admin_user_id ~keeper:luna ~subject:channel in
    Alcotest.(check string) "the grant" "guest-1=channel T0TEAM1/C0GENERAL" (grants t luna))
;;

(* Everybody else is refused inside the zone, and neither file changes. *)
let nobody_else_grants () =
  with_installation (fun t ->
    let log = read_file t.log_path in
    let store = read_file t.store_path in
    let attempt ~author ~keeper =
      granted_refusal (G.grant t.zone ~author ~engine_name:keeper ~subject:person ~draw:(drawing [ "guest-1" ]))
    in
    Alcotest.(check string)
      "an Admin on the Person Keeper of another person"
      (guest_refusal (Gs.Not_keeper_owner { author = t.admin_user_id; engine_name = workers }))
      (attempt ~author:t.admin_user_id ~keeper:workers);
    Alcotest.(check string)
      "a member on an Operator Keeper"
      (guest_refusal (Gs.Not_admin { author = t.worker_user_id; engine_name = luna }))
      (attempt ~author:t.worker_user_id ~keeper:luna);
    Alcotest.(check string)
      "a Keeper nobody made"
      (guest_refusal (Gs.Unknown_keeper nowhere))
      (attempt ~author:t.admin_user_id ~keeper:nowhere);
    Alcotest.(check bool) "the log is as it was" true (String.equal log (read_file t.log_path));
    Alcotest.(check bool) "the store is as it was" true (String.equal store (read_file t.store_path)))
;;

let a_guest_is_granted_once () =
  with_installation (fun t ->
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.worker_user_id ~keeper:workers in
    Alcotest.(check string)
      "the same person again"
      (guest_refusal (Gs.Already_granted (get (Slack_guest_grant_id.of_string "guest-1"))))
      (granted_refusal
         (G.grant t.zone ~author:t.worker_user_id ~engine_name:workers ~subject:person ~draw:(drawing [ "guest-2" ]))))
;;

(* A revocation is a Revoke intent on the grant before its record (design
   8.2). The guest may then be granted again, under a new id. *)
let a_revocation_is_an_intent_and_the_guest_comes_back_with_a_new_id () =
  with_installation (fun t ->
    let first = grant t ~author:t.worker_user_id ~keeper:workers in
    Alcotest.(check string)
      "an Admin on another person's Keeper"
      (guest_refusal (Gs.Not_keeper_owner { author = t.admin_user_id; engine_name = workers }))
      (state_refusal (G.revoke t.zone ~author:t.admin_user_id first));
    revoke t ~author:t.worker_user_id first;
    Alcotest.(check string) "no grant left" "" (grants t workers);
    Alcotest.(check bool)
      "the revocation is an intent on the grant"
      true
      (contains ~sub:(revoke_intent first) (read_file t.store_path));
    Alcotest.(check string)
      "revoked again"
      (guest_refusal (Gs.Not_granted first))
      (state_refusal (G.revoke t.zone ~author:t.worker_user_id first));
    let again = grant t ~author:t.worker_user_id ~keeper:workers ~draw:(drawing [ "guest-1"; "guest-2" ]) in
    Alcotest.(check string) "the next id" "guest-2" (Slack_guest_grant_id.to_string again);
    Alcotest.(check string) "granted again" "guest-2=person T0TEAM1/U0GUEST1" (grants t workers))
;;

(* A deleted owner writes no revocation, so the deletion record ends the
   grants of the Keepers they own. A disabled owner keeps them and grants no
   more. *)
let a_deleted_owner_ends_the_grants () =
  with_installation (fun t ->
    let (_ : Slack_guest_grant_id.t) = grant t ~author:t.worker_user_id ~keeper:workers in
    let (_ : Slack_guest_grant_id.t) =
      grant t ~author:t.admin_user_id ~keeper:luna ~draw:(drawing [ "guest-2" ])
    in
    admin_writes t (Pe.Disabled { user_id = t.worker_user_id });
    Alcotest.(check string) "a disabled owner keeps the grant" "guest-1=person T0TEAM1/U0GUEST1" (grants t workers);
    Alcotest.(check string)
      "and grants no more"
      (Authz_state.refusal_to_string (Authz_state.Author_inactive t.worker_user_id))
      (granted_refusal
         (G.grant t.zone ~author:t.worker_user_id ~engine_name:workers ~subject:channel ~draw:(drawing [ "guest-3" ])));
    admin_writes
      t
      (Pe.Deleted
         { user_id = t.worker_user_id; identity = get (Authz_external_identity.google ~sub:"fixture-worker-sub") });
    Alcotest.(check string) "no grant of the deleted owner's Keeper" "" (grants t workers);
    Alcotest.(check string) "the Operator Keeper keeps its grant" "guest-2=person T0TEAM1/U0GUEST1" (grants t luna);
    Alcotest.(check string)
      "an Admin does not take the Keeper over"
      (guest_refusal (Gs.Not_keeper_owner { author = t.admin_user_id; engine_name = workers }))
      (granted_refusal
         (G.grant t.zone ~author:t.admin_user_id ~engine_name:workers ~subject:person ~draw:(drawing [ "guest-3" ]))))
;;

let granters (t : F.t) keeper =
  match Z.read t.zone with
  | Error uncertain -> Alcotest.failf "the zone is uncertain: %s" (uncertain_name uncertain)
  | Ok trusted -> List.map User_id.to_string (G.granters trusted ~engine_name:keeper)
;;

let only_a_live_registration_can_invite () =
  with_installation (fun t ->
    Alcotest.(check (list string)) "unregistered admin" [] (granters t luna);
    Alcotest.(check (list string)) "unregistered owner" [] (granters t workers);
    ignore (F.register_slack_owner t ~app_id:"A1" ~keeper:operator_keeper ~owner:t.admin_user_id ~team:"T0TEAM1" ~user:"UADMIN");
    ignore (F.register_slack_owner t ~app_id:"A2" ~keeper:person_keeper ~owner:t.worker_user_id ~team:"T0TEAM1" ~user:"UWORKER");
    Alcotest.(check (list string)) "the owner" [ User_id.to_string t.worker_user_id ] (granters t workers);
    Alcotest.(check (list string)) "the Admin" [ User_id.to_string t.admin_user_id ] (granters t luna);
    Alcotest.(check (list string)) "a Keeper nobody made" [] (granters t nowhere);
    admin_writes t (Pe.Disabled { user_id = t.worker_user_id });
    Alcotest.(check (list string)) "a disabled owner" [] (granters t workers))
;;

(* A guest code outlives the hold of the person who made it, so the granters
   leave them out as the zone does. *)
let a_held_person_is_no_granter () =
  skip_for_superuser ();
  with_installation (fun t ->
    ignore (F.register_slack_owner t ~app_id:"A2" ~keeper:person_keeper ~owner:t.worker_user_id ~team:"T0TEAM1" ~user:"UWORKER");
    Alcotest.(check (list string)) "before hold" [ User_id.to_string t.worker_user_id ] (granters t workers);
    blocked t (fun () -> admin_commit t (Pe.Disabled { user_id = t.worker_user_id }));
    let t = reopen t in
    Alcotest.(check (list string)) "a held owner" [] (granters t workers);
    match
      G.grant t.zone ~author:t.worker_user_id ~engine_name:workers ~subject:person
        ~draw:(drawing [ "guest-1" ])
    with
    | Ok (_ : Slack_guest_grant_id.t) -> Alcotest.fail "the zone took a held person's grant"
    | Error (_ : Authz_write.error) -> ())
;;

let a_taken_id_is_drawn_again () =
  with_installation (fun t ->
    let first = grant t ~author:t.worker_user_id ~keeper:workers in
    revoke t ~author:t.worker_user_id first;
    let again = grant t ~author:t.worker_user_id ~keeper:workers ~draw:(drawing [ "guest-1"; "guest-2" ]) in
    Alcotest.(check string) "the next id" "guest-2" (Slack_guest_grant_id.to_string again);
    Alcotest.(check string)
      "the last attempt goes to the zone"
      (guest_refusal (Gs.Grant_id_used first))
      (granted_refusal
         (G.grant
            t.zone
            ~author:t.worker_user_id
            ~engine_name:workers
            ~subject:channel
            ~draw:(drawing [ "guest-1"; "guest-1"; "guest-1" ])));
    match G.grant t.zone ~author:t.worker_user_id ~engine_name:workers ~subject:channel ~draw:(drawing [ "" ]) with
    | Error (Authz_write.Id_not_drawn Authz_id.Empty) -> ()
    | Ok _ | Error _ -> Alcotest.fail "an empty id was not refused")
;;

(* A blocked revocation leaves the grant live in the state and holds it.
   Revoking again closes the block. *)
let a_blocked_revocation_holds_the_grant () =
  skip_for_superuser ();
  with_installation (fun t ->
    let grant_id = grant t ~author:t.worker_user_id ~keeper:workers in
    revoke_blocked t ~author:t.worker_user_id grant_id;
    let t = reopen t in
    Alcotest.(check string) "live in the state" "guest-1=person T0TEAM1/U0GUEST1" (grants t workers);
    Alcotest.(check string) "held" "held" (held t grant_id);
    revoke t ~author:t.worker_user_id grant_id;
    Alcotest.(check string) "the block is closed" "clear" (held t grant_id);
    Alcotest.(check string) "revoked at last" "" (grants t workers))
;;

(* Once the owner is deleted, nobody could close the block of their grant:
   a revocation of the ended grant is refused, and no owner stands behind it
   for an Admin to cancel. So the deletion drops it, as it is written and as
   it is read again. The block of a grant on another Keeper stays. *)
let a_deleted_owner_drops_the_blocks_of_their_grants () =
  skip_for_superuser ();
  with_installation (fun t ->
    let worker_grant = grant t ~author:t.worker_user_id ~keeper:workers in
    let operator_grant = grant t ~author:t.admin_user_id ~keeper:luna ~draw:(drawing [ "guest-2" ]) in
    revoke_blocked t ~author:t.worker_user_id worker_grant;
    let t = reopen t in
    revoke_blocked t ~author:t.admin_user_id operator_grant;
    let t = reopen t in
    Alcotest.(check (list string))
      "both held"
      [ "held"; "held" ]
      [ held t worker_grant; held t operator_grant ];
    admin_writes
      t
      (Pe.Deleted
         { user_id = t.worker_user_id; identity = get (Authz_external_identity.google ~sub:"fixture-worker-sub") });
    Alcotest.(check (list string))
      "as the deletion is written"
      [ "clear"; "held" ]
      [ held t worker_grant; held t operator_grant ];
    let t = reopen t in
    Alcotest.(check (list string))
      "as the log is read again"
      [ "clear"; "held" ]
      [ held t worker_grant; held t operator_grant ];
    Alcotest.(check string) "no grant of the deleted owner's Keeper" "" (grants t workers);
    revoke t ~author:t.admin_user_id operator_grant;
    Alcotest.(check string) "the other block still closes" "clear" (held t operator_grant))
;;

let () =
  Alcotest.run
    "authz_slack_guest"
    [ ( "grants"
      , [ Alcotest.test_case "the owner of a Person Keeper" `Quick the_owner_grants_on_their_person_keeper
        ; Alcotest.test_case "an Admin on an Operator Keeper" `Quick an_admin_grants_on_an_operator_keeper
        ; Alcotest.test_case "nobody else" `Quick nobody_else_grants
        ; Alcotest.test_case "once" `Quick a_guest_is_granted_once
        ; Alcotest.test_case
            "a revocation"
            `Quick
            a_revocation_is_an_intent_and_the_guest_comes_back_with_a_new_id
        ; Alcotest.test_case "a deleted owner" `Quick a_deleted_owner_ends_the_grants
        ; Alcotest.test_case "who may grant" `Quick only_a_live_registration_can_invite
        ; Alcotest.test_case "a held person may not" `Quick a_held_person_is_no_granter
        ; Alcotest.test_case "a taken id" `Quick a_taken_id_is_drawn_again
        ; Alcotest.test_case "a blocked revocation" `Quick a_blocked_revocation_holds_the_grant
        ; Alcotest.test_case
            "a deleted owner's blocks"
            `Quick
            a_deleted_owner_drops_the_blocks_of_their_grants
        ] )
    ]
;;
