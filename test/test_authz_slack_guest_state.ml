(* The Slack guests that the Slack guest records add up to: who may grant and
   revoke on a Person Keeper and on an Operator Keeper, one live grant per
   guest and Keeper, a grant id named once for good, which grant lets a
   Slack person in, and the grants of a Keeper that is gone. No files, clock,
   or network. *)

open Authz_types
open Authz_records
module E = Authz_slack_guest_event
module S = Authz_slack_guest_state

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture id rejected"
;;

let grant_of text = get (Slack_guest_grant_id.of_string text)
let first = grant_of "guest-1"
let second = grant_of "guest-2"
let third = grant_of "guest-3"
let user text = get (User_id.of_string text)
let keeper text = get (Engine_name.of_string text)

(* Alice is an Admin, Bob a member who owns the Person Keeper [bobs], Dave a
   disabled member who owns [daves]. [luna] is an Operator Keeper. *)
let alice_id = user "alice"
let bob_id = user "bob"
let dave_id = user "dave"
let alice = Author.Authenticated (Principal.Human alice_id)
let bob = Author.Authenticated (Principal.Human bob_id)
let dave = Author.Authenticated (Principal.Human dave_id)
let luna = keeper "luna"
let bobs = keeper "bobs-keeper"
let daves = keeper "daves-keeper"
let nowhere = keeper "nowhere"
let is_active id = not (User_id.equal id dave_id)
let is_admin id = User_id.equal id alice_id

let keeper_of name =
  if Engine_name.equal name luna
  then Some S.Operator_keeper
  else if Engine_name.equal name bobs
  then Some (S.Person_keeper bob_id)
  else if Engine_name.equal name daves
  then Some (S.Person_keeper dave_id)
  else None
;;

let team = get (Slack_team_id.of_string "T0TEAM1")
let other_team = get (Slack_team_id.of_string "T0TEAM2")
let guest_user = get (Slack_user_id.of_string "U0GUEST1")
let other_user = get (Slack_user_id.of_string "U0OTHER1")
let general = get (Slack_channel_id.of_string "C0GENERAL")
let random = get (Slack_channel_id.of_string "C0RANDOM")
let person ?(team_id = team) ?(slack_user_id = guest_user) () = E.Person { team_id; slack_user_id }
let channel ?(team_id = team) ?(channel_id = general) () = E.Channel { team_id; channel_id }

let granted ?(grant_id = first) ?(engine_name = bobs) ?(subject = person ()) () =
  E.Granted { grant_id; engine_name; subject }
;;

let revoked ?(grant_id = first) () = E.Revoked { grant_id }

let refusal_name : S.refusal -> string = function
  | S.Grant_id_used id -> "id used " ^ Slack_guest_grant_id.to_string id
  | S.Unknown_keeper name -> "unknown Keeper " ^ Engine_name.to_string name
  | S.Not_keeper_owner { author; engine_name } ->
    Printf.sprintf "%s does not own %s" (User_id.to_string author) (Engine_name.to_string engine_name)
  | S.Not_admin { author; engine_name } ->
    Printf.sprintf "%s is no Admin for %s" (User_id.to_string author) (Engine_name.to_string engine_name)
  | S.User_not_active id -> "not active " ^ User_id.to_string id
  | S.Not_a_human principal -> "not a human " ^ Principal.to_string principal
  | S.Not_a_guest_author author -> "not a guest author: " ^ Author.label author
  | S.Already_granted id -> "granted by " ^ Slack_guest_grant_id.to_string id
  | S.Not_granted id -> "not granted " ^ Slack_guest_grant_id.to_string id
;;

let apply_ok ?(author = bob) t event =
  match S.apply t ~author ~is_active ~is_admin ~keeper_of event with
  | Ok t -> t
  | Error refusal -> Alcotest.failf "refused: %s" (refusal_name refusal)
;;

let check_refused label ?(author = bob) t event expected =
  match S.apply t ~author ~is_active ~is_admin ~keeper_of event with
  | Ok _ -> Alcotest.failf "%s: the event was taken" label
  | Error refusal -> Alcotest.(check string) label expected (refusal_name refusal)
;;

let subject_name = function
  | E.Person { team_id; slack_user_id } ->
    Printf.sprintf "person %s/%s" (Slack_team_id.to_string team_id) (Slack_user_id.to_string slack_user_id)
  | E.Channel { team_id; channel_id } ->
    Printf.sprintf "channel %s/%s" (Slack_team_id.to_string team_id) (Slack_channel_id.to_string channel_id)
;;

let grants_name t engine_name =
  String.concat
    ","
    (List.map
       (fun (grant_id, (grant : S.grant)) ->
         Printf.sprintf "%s=%s" (Slack_guest_grant_id.to_string grant_id) (subject_name grant.S.subject))
       (S.grants_of_keeper t engine_name))
;;

let admitted ?(engine_name = bobs) ?(team_id = team) ?(slack_user_id = guest_user) ?channel t =
  match S.admits t ~engine_name ~team_id ~slack_user_id ~channel with
  | None -> "none"
  | Some grant_id -> Slack_guest_grant_id.to_string grant_id
;;

let in_channel ?(channel_team_id = team) channel_id = { S.channel_team_id; channel_id }

(* ---- who may grant ---- *)

(* The owner of a Person Keeper grants a person and a channel; the Keeper
   reads back both, in the order of their ids, and another Keeper none. *)
let the_owner_grants_on_their_person_keeper () =
  let t = apply_ok S.empty (granted ()) in
  let t = apply_ok t (granted ~grant_id:second ~subject:(channel ()) ()) in
  Alcotest.(check string)
    "the grants of the Keeper"
    "guest-1=person T0TEAM1/U0GUEST1,guest-2=channel T0TEAM1/C0GENERAL"
    (grants_name t bobs);
  Alcotest.(check string) "another Keeper has none" "" (grants_name t luna);
  Alcotest.(check bool) "the id is used" true (S.mem t first);
  Alcotest.(check bool) "the grant is found" true (Option.is_some (S.find t second))
;;

let an_admin_grants_on_an_operator_keeper () =
  let t = apply_ok ~author:alice S.empty (granted ~engine_name:luna ()) in
  Alcotest.(check string) "the grant" "guest-1=person T0TEAM1/U0GUEST1" (grants_name t luna)
;;

let nobody_else_grants () =
  check_refused
    "an Admin on the Person Keeper of another person"
    ~author:alice
    S.empty
    (granted ())
    "alice does not own bobs-keeper";
  check_refused
    "a member on an Operator Keeper"
    S.empty
    (granted ~engine_name:luna ())
    "bob is no Admin for luna";
  check_refused "a Keeper nobody made" S.empty (granted ~engine_name:nowhere ()) "unknown Keeper nowhere";
  check_refused
    "a disabled owner"
    ~author:dave
    S.empty
    (granted ~engine_name:daves ())
    "not active dave";
  check_refused
    "a service"
    ~author:(Author.Authenticated (Principal.Service (get (Service_id.of_string "svc-1"))))
    S.empty
    (granted ())
    "not a human service:svc-1";
  List.iter
    (fun author ->
      check_refused
        (Author.label author)
        ~author
        S.empty
        (granted ~engine_name:luna ())
        ("not a guest author: " ^ Author.label author))
    [ Author.Local_operator; Author.System_cron; Author.System_maintenance ]
;;

(* ---- one live grant per guest ---- *)

let a_guest_is_granted_once_per_keeper () =
  let t = apply_ok S.empty (granted ()) in
  check_refused "the same person again" t (granted ~grant_id:second ()) "granted by guest-1";
  let t = apply_ok t (granted ~grant_id:second ~subject:(channel ()) ()) in
  check_refused
    "the same channel again"
    t
    (granted ~grant_id:third ~subject:(channel ()) ())
    "granted by guest-2";
  check_refused "a used id" t (granted ~grant_id:first ~subject:(person ~slack_user_id:other_user ()) ()) "id used guest-1";
  let t =
    apply_ok
      ~author:alice
      t
      (granted ~grant_id:third ~engine_name:luna ())
  in
  Alcotest.(check string) "the same person on another Keeper" "guest-3=person T0TEAM1/U0GUEST1" (grants_name t luna);
  let t =
    apply_ok t (granted ~grant_id:(grant_of "guest-4") ~subject:(person ~team_id:other_team ()) ())
  in
  Alcotest.(check string)
    "the same Slack user id in another workspace"
    "guest-1=person T0TEAM1/U0GUEST1,guest-2=channel T0TEAM1/C0GENERAL,guest-4=person T0TEAM2/U0GUEST1"
    (grants_name t bobs)
;;

(* ---- the revocation ---- *)

let a_revoked_guest_is_granted_again_with_a_new_id () =
  let t = apply_ok S.empty (granted ()) in
  check_refused "by an Admin on another person's Keeper" ~author:alice t (revoked ()) "alice does not own bobs-keeper";
  let t = apply_ok t (revoked ()) in
  Alcotest.(check string) "no grant left" "" (grants_name t bobs);
  Alcotest.(check bool) "the id stays used" true (S.mem t first);
  Alcotest.(check bool) "a revoked grant is not found" true (Option.is_none (S.find t first));
  check_refused "revoked again" t (revoked ()) "not granted guest-1";
  check_refused "a grant never made" t (revoked ~grant_id:third ()) "not granted guest-3";
  check_refused "the old id" t (granted ()) "id used guest-1";
  let t = apply_ok t (granted ~grant_id:second ()) in
  Alcotest.(check string) "granted again" "guest-2=person T0TEAM1/U0GUEST1" (grants_name t bobs)
;;

let an_admin_revokes_on_an_operator_keeper () =
  let t = apply_ok ~author:alice S.empty (granted ~engine_name:luna ()) in
  check_refused "a member" t (revoked ()) "bob is no Admin for luna";
  let t = apply_ok ~author:alice t (revoked ()) in
  Alcotest.(check string) "revoked" "" (grants_name t luna)
;;

(* ---- which grant lets a person in ---- *)

let a_person_grant_comes_before_a_channel_grant () =
  let t = apply_ok S.empty (granted ~subject:(channel ()) ()) in
  Alcotest.(check string) "in the channel" "guest-1" (admitted ~channel:(in_channel general) t);
  Alcotest.(check string) "in another channel" "none" (admitted ~channel:(in_channel random) t);
  Alcotest.(check string) "in no channel" "none" (admitted t);
  Alcotest.(check string)
    "a Slack Connect member writing in the channel"
    "guest-1"
    (admitted ~team_id:other_team ~slack_user_id:other_user ~channel:(in_channel general) t);
  Alcotest.(check string)
    "a channel of that id in another workspace"
    "none"
    (admitted ~channel:(in_channel ~channel_team_id:other_team general) t);
  Alcotest.(check string)
    "the channel on another Keeper"
    "none"
    (admitted ~engine_name:luna ~channel:(in_channel general) t);
  let t = apply_ok t (granted ~grant_id:second ()) in
  Alcotest.(check string) "the person's own grant first" "guest-2" (admitted ~channel:(in_channel general) t);
  Alcotest.(check string) "the person in no channel" "guest-2" (admitted t);
  let t = apply_ok t (revoked ~grant_id:second ()) in
  Alcotest.(check string) "a revoked person grant" "guest-1" (admitted ~channel:(in_channel general) t);
  let t = apply_ok t (revoked ()) in
  Alcotest.(check string) "a revoked channel grant" "none" (admitted ~channel:(in_channel general) t)
;;

(* ---- a Keeper that is gone ---- *)

let the_grants_of_a_forgotten_keeper_end () =
  let t = apply_ok S.empty (granted ()) in
  let t = apply_ok ~author:alice t (granted ~grant_id:second ~engine_name:luna ()) in
  let t = S.forget_keeper t bobs in
  Alcotest.(check string) "none of the Keeper" "" (grants_name t bobs);
  Alcotest.(check string) "the person is not let in" "none" (admitted t);
  Alcotest.(check string) "another Keeper keeps its grant" "guest-2=person T0TEAM1/U0GUEST1" (grants_name t luna);
  Alcotest.(check bool) "the id stays used" true (S.mem t first)
;;

let texts_are_told_apart () =
  let texts =
    List.map
      S.refusal_to_string
      [ S.Grant_id_used first
      ; S.Unknown_keeper luna
      ; S.Not_keeper_owner { author = alice_id; engine_name = bobs }
      ; S.Not_admin { author = bob_id; engine_name = luna }
      ; S.User_not_active dave_id
      ; S.Not_a_human (Principal.Human bob_id)
      ; S.Not_a_guest_author Author.Local_operator
      ; S.Already_granted first
      ; S.Not_granted first
      ]
  in
  Alcotest.(check int)
    "each refusal has its own text"
    (List.length texts)
    (List.length (List.sort_uniq String.compare texts))
;;

let () =
  Alcotest.run
    "authz_slack_guest_state"
    [ ( "grant"
      , [ Alcotest.test_case "the owner of a Person Keeper" `Quick the_owner_grants_on_their_person_keeper
        ; Alcotest.test_case "an Admin on an Operator Keeper" `Quick an_admin_grants_on_an_operator_keeper
        ; Alcotest.test_case "nobody else" `Quick nobody_else_grants
        ; Alcotest.test_case "once per Keeper" `Quick a_guest_is_granted_once_per_keeper
        ] )
    ; ( "revoke"
      , [ Alcotest.test_case "and grant again" `Quick a_revoked_guest_is_granted_again_with_a_new_id
        ; Alcotest.test_case "an Admin on an Operator Keeper" `Quick an_admin_revokes_on_an_operator_keeper
        ] )
    ; ( "admits"
      , [ Alcotest.test_case "a person before a channel" `Quick a_person_grant_comes_before_a_channel_grant ] )
    ; ( "forget"
      , [ Alcotest.test_case "a Keeper that is gone" `Quick the_grants_of_a_forgotten_keeper_end
        ; Alcotest.test_case "texts" `Quick texts_are_told_apart
        ] )
    ]
;;
