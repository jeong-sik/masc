(* One-time link codes for Slack accounts that wrote to a Keeper app (RFC
   a-keeper-app-links-its-owners-slack-account, D3): what a live code shows,
   that a look leaves it live, that a redeem ends it, the ten minutes, and
   one live code per account. No network, no clock: every instant is given. *)

open Alcotest
module Codes = Slack_account.Link_codes

let team text =
  match Authz_types.Slack_team_id.of_string text with
  | Ok team -> team
  | Error _ -> fail ("not a team id: " ^ text)
;;

let user text =
  match Authz_types.Slack_user_id.of_string text with
  | Ok user -> user
  | Error _ -> fail ("not a user id: " ^ text)
;;

let at seconds =
  match Ptime.of_float_s (1_797_206_400. +. seconds) with
  | Some instant -> instant
  | None -> fail "the clock left the range of Ptime"
;;

let lifetime_s =
  match Ptime.Span.to_int_s Codes.lifetime with
  | Some seconds -> Float.of_int seconds
  | None -> fail "the lifetime is not a whole number of seconds"
;;

let issue ?(now = at 0.) ?(display_name = Some "Vin owner") store ~team_id ~user_id =
  Codes.issue
    store
    ~now
    ~keeper:"leader"
    ~display_name
    ~team_id:(team team_id)
    ~slack_user_id:(user user_id)
;;

let account_text account =
  Authz_types.Slack_team_id.to_string (Slack_account.team_id account)
  ^ "/"
  ^ Authz_types.Slack_user_id.to_string (Slack_account.slack_user_id account)
;;

let redeemed store ~now code = Option.map account_text (Codes.redeem store ~now code)
let live store ~now code = Option.is_some (Codes.peek store ~now code)

let a_look_shows_the_account_and_leaves_the_code_live () =
  let store = Codes.create () in
  let code = issue store ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  (match Codes.peek store ~now:(at 1.) code with
   | None -> fail "the code just issued is not live"
   | Some pending ->
     check string "keeper" "leader" pending.keeper;
     check string "account" "T0WORK1/U0OWNER" (account_text pending.account);
     check (option string) "display name" (Some "Vin owner") pending.display_name);
  check bool "a second look" true (live store ~now:(at 2.) code);
  check (option string) "the redeem after two looks" (Some "T0WORK1/U0OWNER")
    (redeemed store ~now:(at 3.) code)
;;

let a_code_is_used_once () =
  let store = Codes.create () in
  let code = issue store ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  check (option string) "first" (Some "T0WORK1/U0OWNER") (redeemed store ~now:(at 1.) code);
  check (option string) "second" None (redeemed store ~now:(at 2.) code);
  check bool "a look after" false (live store ~now:(at 3.) code)
;;

let a_code_lives_ten_minutes () =
  check (float 0.) "ten minutes" 600. lifetime_s;
  let store = Codes.create () in
  let code = issue store ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  check bool "a second before the end" true (live store ~now:(at (lifetime_s -. 1.)) code);
  check (option string) "at the end" None (redeemed store ~now:(at lifetime_s) code);
  check bool "and after it, a look" false (live store ~now:(at (lifetime_s -. 1.)) code)
;;

let a_clock_that_went_back_finds_no_live_code () =
  let store = Codes.create () in
  let code = issue store ~now:(at 100.) ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  check bool "before the issue" false (live store ~now:(at 99.) code);
  check (option string) "at the issue" (Some "T0WORK1/U0OWNER") (redeemed store ~now:(at 100.) code)
;;

let a_new_code_ends_the_one_before () =
  let store = Codes.create () in
  let earlier = issue store ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  let later = issue store ~now:(at 5.) ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  check bool "two codes" false (String.equal earlier later);
  check (option string) "the earlier" None (redeemed store ~now:(at 6.) earlier);
  check (option string) "the later" (Some "T0WORK1/U0OWNER") (redeemed store ~now:(at 7.) later)
;;

let other_accounts_keep_their_codes () =
  let store = Codes.create () in
  let owner = issue store ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  let same_user_elsewhere = issue store ~team_id:"T0OTHER" ~user_id:"U0OWNER" in
  let colleague = issue store ~team_id:"T0WORK1" ~user_id:"U0COLLEAGUE" in
  check (option string) "the owner" (Some "T0WORK1/U0OWNER") (redeemed store ~now:(at 1.) owner);
  check (option string) "the same user id in another workspace" (Some "T0OTHER/U0OWNER")
    (redeemed store ~now:(at 2.) same_user_elsewhere);
  check (option string) "a colleague" (Some "T0WORK1/U0COLLEAGUE")
    (redeemed store ~now:(at 3.) colleague)
;;

let an_unknown_text_is_no_code () =
  let store = Codes.create () in
  let code = issue store ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  check bool "empty" false (live store ~now:(at 1.) "");
  check bool "a prefix of a live code" false (live store ~now:(at 1.) (String.sub code 0 63));
  check bool "the live code upper-cased" false
    (live store ~now:(at 1.) (String.uppercase_ascii code));
  check bool "the live code still" true (live store ~now:(at 1.) code)
;;

let a_code_is_64_lowercase_hex () =
  let store = Codes.create () in
  let code = issue store ~team_id:"T0WORK1" ~user_id:"U0OWNER" in
  check int "length" 64 (String.length code);
  check bool "alphabet" true
    (String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) code)
;;

let () =
  run
    "slack_account_link_codes"
    [ ( "codes"
      , [ test_case "a look" `Quick a_look_shows_the_account_and_leaves_the_code_live
        ; test_case "used once" `Quick a_code_is_used_once
        ; test_case "ten minutes" `Quick a_code_lives_ten_minutes
        ; test_case "a clock that went back" `Quick a_clock_that_went_back_finds_no_live_code
        ; test_case "one per account" `Quick a_new_code_ends_the_one_before
        ; test_case "other accounts" `Quick other_accounts_keep_their_codes
        ; test_case "unknown text" `Quick an_unknown_text_is_no_code
        ; test_case "the shape" `Quick a_code_is_64_lowercase_hex
        ] )
    ]
;;
