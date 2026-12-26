(* The Slack links that the Slack link records add up to: who may link and
   unlink, one live link per Slack account, a link id named once for good,
   and what a Slack account and a person read back. No files, clock, or
   network. *)

open Authz_types
open Authz_records
module E = Authz_slack_link_event
module S = Authz_slack_link_state

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture id rejected"
;;

let link_of text = get (Slack_link_id.of_string text)
let first = link_of "link-1"
let second = link_of "link-2"
let third = link_of "link-3"
let user text = get (User_id.of_string text)
let alice_id = user "alice"
let bob_id = user "bob"
let dave_id = user "dave"
let alice = Author.Authenticated (Principal.Human alice_id)
let bob = Author.Authenticated (Principal.Human bob_id)
let dave = Author.Authenticated (Principal.Human dave_id)
let team = get (Slack_team_id.of_string "T0TEAM1")
let other_team = get (Slack_team_id.of_string "T0TEAM2")
let slack_alice = get (Slack_user_id.of_string "U0ALICE1")
let slack_bob = get (Slack_user_id.of_string "U0BOB1")

(* Dave is disabled in these checks; everybody else is active. *)
let is_active id = not (User_id.equal id dave_id)

let linked ?(link_id = first) ?(user_id = alice_id) ?(team_id = team) ?(slack_user_id = slack_alice) () =
  E.Linked { link_id; user_id; team_id; slack_user_id }
;;

let unlinked ?(link_id = first) () = E.Unlinked { link_id }

let refusal_name : S.refusal -> string = function
  | S.Owner_registration_refused -> "owner refused"
  | S.Link_id_used id -> "id used " ^ Slack_link_id.to_string id
  | S.Account_already_linked id -> "account linked by " ^ Slack_link_id.to_string id
  | S.Linked_for_another { author; user_id } ->
    Printf.sprintf "%s links for %s" (User_id.to_string author) (User_id.to_string user_id)
  | S.User_not_active id -> "not active " ^ User_id.to_string id
  | S.Not_a_human principal -> "not a human " ^ Principal.to_string principal
  | S.Not_a_link_author author -> "not a link author: " ^ Author.label author
  | S.Not_linked id -> "not linked " ^ Slack_link_id.to_string id
  | S.Not_the_owner id -> "not the owner of " ^ Slack_link_id.to_string id
;;

let apply_ok ?(author = alice) t event =
  match S.apply t ~record_hash:Authz_record.Hash.genesis ~author ~is_active event with
  | Ok t -> t
  | Error refusal -> Alcotest.failf "refused: %s" (refusal_name refusal)
;;

let check_refused label ?(author = alice) t event expected =
  match S.apply t ~record_hash:Authz_record.Hash.genesis ~author ~is_active event with
  | Ok _ -> Alcotest.failf "%s: the event was taken" label
  | Error refusal -> Alcotest.(check string) label expected (refusal_name refusal)
;;

let account_name t ~team_id ~slack_user_id =
  match S.link_of_account t ~team_id ~slack_user_id with
  | None -> "none"
  | Some (link_id, owner) ->
    Printf.sprintf "%s of %s" (Slack_link_id.to_string link_id) (User_id.to_string owner)
;;

let links_name t user_id =
  String.concat
    ","
    (List.map
       (fun (link_id, (link : S.link)) ->
         Printf.sprintf
           "%s=%s/%s"
           (Slack_link_id.to_string link_id)
           (Slack_team_id.to_string link.S.team_id)
           (Slack_user_id.to_string link.S.slack_user_id))
       (S.links_of t user_id))
;;

let find_name t link_id =
  match S.find t link_id with
  | None -> "none"
  | Some link -> "owned by " ^ User_id.to_string link.S.owner
;;

(* A person links a Slack account in each of two workspaces. Each account
   reads back its own link, and the person reads back both. *)
let a_person_links_their_slack_accounts () =
  let t = apply_ok S.empty (linked ()) in
  Alcotest.(check string) "the link" "owned by alice" (find_name t first);
  Alcotest.(check string)
    "the Slack account"
    "link-1 of alice"
    (account_name t ~team_id:team ~slack_user_id:slack_alice);
  Alcotest.(check string)
    "the same Slack user id in another workspace"
    "none"
    (account_name t ~team_id:other_team ~slack_user_id:slack_alice);
  let t = apply_ok t (linked ~link_id:second ~team_id:other_team ()) in
  Alcotest.(check string)
    "the second Slack account"
    "link-2 of alice"
    (account_name t ~team_id:other_team ~slack_user_id:slack_alice);
  Alcotest.(check string)
    "the links of the person, in id order"
    "link-1=T0TEAM1/U0ALICE1,link-2=T0TEAM2/U0ALICE1"
    (links_name t alice_id);
  Alcotest.(check string) "another person has none" "" (links_name t bob_id);
  let t = apply_ok ~author:bob t (linked ~link_id:third ~user_id:bob_id ~slack_user_id:slack_bob ()) in
  Alcotest.(check string)
    "another person in the same workspace"
    "link-3 of bob"
    (account_name t ~team_id:team ~slack_user_id:slack_bob)
;;

(* One live link per Slack account, whoever asks for the second. The refusal
   names the live link and not its owner. *)
let a_slack_account_has_one_live_link () =
  let t = apply_ok S.empty (linked ()) in
  check_refused
    "by another person"
    ~author:bob
    t
    (linked ~link_id:second ~user_id:bob_id ())
    "account linked by link-1";
  check_refused "by the owner again" t (linked ~link_id:second ()) "account linked by link-1"
;;

(* A link id names one link for good, live or unlinked. *)
let a_link_id_is_never_reused () =
  let t = apply_ok S.empty (linked ()) in
  check_refused
    "a live id"
    t
    (linked ~team_id:other_team ())
    "id used link-1";
  let t = apply_ok t (unlinked ()) in
  Alcotest.(check bool) "an unlinked id is still named" true (S.mem t first);
  check_refused "an unlinked id" t (linked ()) "id used link-1"
;;

let a_link_is_refused_for_its_author () =
  check_refused
    "for another person"
    S.empty
    (linked ~user_id:bob_id ())
    "alice links for bob";
  check_refused
    "a disabled person"
    ~author:dave
    S.empty
    (linked ~user_id:dave_id ())
    "not active dave";
  let service = Principal.Service (get (Service_id.of_string "keeper-1")) in
  List.iter
    (fun (label, author, expected) ->
      check_refused (label ^ " links") ~author S.empty (linked ()) expected;
      check_refused
        (label ^ " unlinks")
        ~author
        (apply_ok S.empty (linked ()))
        (unlinked ())
        expected)
    [ "a service", Author.Authenticated service, "not a human service:keeper-1"
    ; "the local operator", Author.Local_operator, "not a link author: the local operator"
    ; "the system cron", Author.System_cron, "not a link author: the system cron"
    ; "the system maintenance", Author.System_maintenance, "not a link author: the system maintenance"
    ]
;;

(* An unlink by its owner ends the link: the Slack account acts as nobody, and
   it may be linked again, by anybody, with a new id. *)
let an_unlink_frees_the_slack_account () =
  let t = apply_ok (apply_ok S.empty (linked ())) (unlinked ()) in
  Alcotest.(check string) "the link" "none" (find_name t first);
  Alcotest.(check string) "the Slack account" "none" (account_name t ~team_id:team ~slack_user_id:slack_alice);
  Alcotest.(check string) "the links of the person" "" (links_name t alice_id);
  let t = apply_ok ~author:bob t (linked ~link_id:second ~user_id:bob_id ()) in
  Alcotest.(check string)
    "linked again"
    "link-2 of bob"
    (account_name t ~team_id:team ~slack_user_id:slack_alice)
;;

(* A deleted principal writes no unlink, so its deletion ends its links:
   the Slack account is free for the person who joins in its place, and the
   id stays used. *)
let a_deleted_owner_frees_the_slack_account () =
  let t =
    apply_ok (apply_ok S.empty (linked ())) (linked ~link_id:second ~team_id:other_team ())
  in
  let t = S.forget_owner t alice_id in
  Alcotest.(check string) "the Slack account" "none" (account_name t ~team_id:team ~slack_user_id:slack_alice);
  Alcotest.(check string) "the links of the person" "" (links_name t alice_id);
  Alcotest.(check bool) "the id stays used" true (S.mem t first);
  let t = apply_ok ~author:bob t (linked ~link_id:third ~user_id:bob_id ()) in
  Alcotest.(check string)
    "linked by the person who joins in its place"
    "link-3 of bob"
    (account_name t ~team_id:team ~slack_user_id:slack_alice)
;;

let an_unlink_is_refused () =
  let t = apply_ok S.empty (linked ()) in
  check_refused "by another person" ~author:bob t (unlinked ()) "not the owner of link-1";
  check_refused "of an unknown link" t (unlinked ~link_id:third ()) "not linked link-3";
  let t = apply_ok t (unlinked ()) in
  check_refused "twice" t (unlinked ()) "not linked link-1";
  check_refused "twice, by another person" ~author:bob t (unlinked ()) "not linked link-1"
;;

let first_manager_owns_this_keeper () =
  let luna = get (Engine_name.of_string "luna") and sol = get (Engine_name.of_string "sol") in
  let register ?(allowed = true) ?(record_hash = Authz_record.Hash.genesis)
      t author user_id link_id slack_user_id engine_name =
    S.apply t ~record_hash ~author ~is_active ~manager:(fun _ _ -> allowed)
      (E.Registered
         { engine_name; app_id = get (Slack_app_id.of_string "A1"); user_id; link_id
         ; team_id = team; slack_user_id })
  in
  let refused label result =
    Alcotest.(check bool) label true (result = Error S.Owner_registration_refused)
  in
  refused "not a manager" (register ~allowed:false S.empty alice alice_id first slack_alice luna);
  let first_receipt = String.make 64 'a' in
  let record_hash = Option.get (Authz_record.Hash.of_hex first_receipt) in
  let state = get (register ~record_hash S.empty alice alice_id first slack_alice luna) in
  refused "second manager" (register state bob bob_id second slack_bob luna);
  refused "another Slack identity" (register state alice alice_id second slack_bob luna);
  let state = get (register state bob bob_id second slack_bob sol) in
  let state = apply_ok state (unlinked ()) in
  refused "unlink never transfers ownership" (register state bob bob_id second slack_bob luna);
  let state = get (register state alice alice_id third slack_alice luna) in
  let issued keeper =
    Option.map (fun (link : S.link) -> User_id.to_string link.owner)
      (S.owner_at_registration state keeper ~reference:first_receipt)
  in
  Alcotest.(check (option string)) "a relink preserves the original issuer"
    (Some (User_id.to_string alice_id)) (issued luna);
  Alcotest.(check (option string)) "another Keeper never issued that reference" None (issued sol);
  Alcotest.(check bool) "the superseded registration is no longer active" false
    (Option.exists (fun ((binding : S.binding), _) ->
       Authz_record.Hash.equal binding.owner_link record_hash) (S.registration state luna));
  let owner engine =
    Option.map (fun ((b : S.binding), _) -> Slack_link_id.to_string b.link_id) (S.registration state engine)
  in
  Alcotest.(check (option string)) "reauthenticated" (Some "link-3") (owner luna);
  Alcotest.(check (option string)) "independent" (Some "link-2") (owner sol)
;;

let () =
  Alcotest.run
    "authz_slack_link_state"
    [ ( "link"
      , [ Alcotest.test_case "first manager by Keeper" `Quick first_manager_owns_this_keeper
        ; Alcotest.test_case "a person links their accounts" `Quick a_person_links_their_slack_accounts
        ; Alcotest.test_case "one live link per account" `Quick a_slack_account_has_one_live_link
        ; Alcotest.test_case "an id is never reused" `Quick a_link_id_is_never_reused
        ; Alcotest.test_case "refused for its author" `Quick a_link_is_refused_for_its_author
        ] )
    ; ( "unlink"
      , [ Alcotest.test_case "frees the account" `Quick an_unlink_frees_the_slack_account
        ; Alcotest.test_case "a deleted owner frees the account" `Quick a_deleted_owner_frees_the_slack_account
        ; Alcotest.test_case "refused" `Quick an_unlink_is_refused
        ] )
    ]
;;
