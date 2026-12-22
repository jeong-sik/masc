(* One-time link codes that a signed-in person takes and a Slack account
   sends to a Keeper app (RFC a-keeper-app-links-its-owners-slack-account,
   D2 and D3): the taker fixes the person and the sender the account, a code
   is used once, lives ten minutes, and is the only live code of its person.
   No network, no clock: every instant is given. *)

open Alcotest
module Codes = Slack_account.Link_codes

let id of_string kind text =
  match of_string text with
  | Ok value -> value
  | Error (_ : Authz_id.error) -> fail (Printf.sprintf "not a %s id: %s" kind text)
;;

let person = id Authz_types.User_id.of_string "person"
let alice = person "alice"
let bob = person "bob"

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

let issue ?(now = at 0.) store taker = Codes.issue store ~now ~person:taker

(* "alice T0WORK1/U0OWNER": who took the code, and which account sent it. *)
let redeemed ?(sender = "T0WORK1", "U0OWNER") store ~now code =
  let team_id, user_id = sender in
  Codes.redeem
    store
    ~now
    ~team_id:(id Authz_types.Slack_team_id.of_string "team" team_id)
    ~slack_user_id:(id Authz_types.Slack_user_id.of_string "user" user_id)
    code
  |> Option.map (fun { Codes.person; account } ->
    Printf.sprintf
      "%s %s/%s"
      (Authz_types.User_id.to_string person)
      (Authz_types.Slack_team_id.to_string (Slack_account.team_id account))
      (Authz_types.Slack_user_id.to_string (Slack_account.slack_user_id account)))
;;

let a_code_is_used_once () =
  let store = Codes.create () in
  let code = issue store alice in
  check (option string) "first" (Some "alice T0WORK1/U0OWNER") (redeemed store ~now:(at 1.) code);
  check (option string) "second" None (redeemed store ~now:(at 2.) code)
;;

let the_taker_fixes_the_person_and_the_sender_the_account () =
  let store = Codes.create () in
  let code = issue store alice in
  check
    (option string)
    "a colleague who sends alice's code is linked to alice, not alice to them"
    (Some "alice T0WORK1/U0COLLEAGUE")
    (redeemed ~sender:("T0WORK1", "U0COLLEAGUE") store ~now:(at 1.) code)
;;

let a_code_lives_ten_minutes () =
  check (float 0.) "ten minutes" 600. lifetime_s;
  let store = Codes.create () in
  let in_time = issue store alice in
  check (option string) "a second before the end" (Some "alice T0WORK1/U0OWNER")
    (redeemed store ~now:(at (lifetime_s -. 1.)) in_time);
  let late = issue store bob in
  check (option string) "at the end" None (redeemed store ~now:(at lifetime_s) late)
;;

let a_clock_that_went_back_finds_no_live_code () =
  let store = Codes.create () in
  let code = issue store ~now:(at 100.) alice in
  check (option string) "before the issue" None (redeemed store ~now:(at 99.) code);
  check (option string) "at the issue" (Some "alice T0WORK1/U0OWNER") (redeemed store ~now:(at 100.) code);
  let hidden = issue store ~now:(at 200.) bob in
  check (option string) "before its issue" None (redeemed store ~now:(at 199.) hidden);
  check (option string) "past its lifetime" None (redeemed store ~now:(at (200. +. lifetime_s)) hidden)
;;

let an_expired_code_is_swept_for_good () =
  let store = Codes.create () in
  let code = issue store alice in
  (* Bob's issue at the end of alice's lifetime sweeps her code. *)
  let (_ : string) = issue store ~now:(at lifetime_s) bob in
  check (option string) "a clock gone back does not bring it again" None (redeemed store ~now:(at 1.) code)
;;

let a_new_code_ends_the_one_before () =
  let store = Codes.create () in
  let earlier = issue store alice in
  let later = issue store ~now:(at 5.) alice in
  check bool "two codes" false (String.equal earlier later);
  check (option string) "the earlier" None (redeemed store ~now:(at 6.) earlier);
  check (option string) "the later" (Some "alice T0WORK1/U0OWNER") (redeemed store ~now:(at 7.) later)
;;

let other_people_keep_their_codes () =
  let store = Codes.create () in
  let of_alice = issue store alice in
  let of_bob = issue store bob in
  check (option string) "alice" (Some "alice T0WORK1/U0OWNER") (redeemed store ~now:(at 1.) of_alice);
  check (option string) "bob" (Some "bob T0WORK1/U0BOB")
    (redeemed ~sender:("T0WORK1", "U0BOB") store ~now:(at 2.) of_bob)
;;

let an_unknown_text_is_no_code () =
  let store = Codes.create () in
  let code = issue store alice in
  List.iter
    (fun (label, text) -> check (option string) label None (redeemed store ~now:(at 1.) text))
    [ "empty", ""
    ; "a prefix", String.sub code 0 31
    ; "upper-cased", String.uppercase_ascii code
    ; "with a space around", " " ^ code ^ " "
    ];
  check (option string) "the code still" (Some "alice T0WORK1/U0OWNER") (redeemed store ~now:(at 2.) code)
;;

module Owners = Slack_account.Owner_codes

let keeper = id Authz_types.Engine_name.of_string "keeper"

let app ?(workspace = "T0WORK1") app_id =
  { Oidc_login_transaction.Slack_link.app_id
  ; team_id = id Authz_types.Slack_team_id.of_string "team" workspace }
;;

let session_of manager =
  id Authz_types.Session_id.of_string "session" ("session-" ^ Authz_types.User_id.to_string manager)
;;

let owned ?(now = at 1.) ?(through = "A1") ?workspace store ~by code =
  Owners.redeem
    store
    ~now
    ~engine_name:(keeper by)
    ~app:(app ?workspace through)
    ~slack_user_id:(id Authz_types.Slack_user_id.of_string "user" "U0OWNER")
    code
  |> Option.map (fun { Owners.manager; session; app = received_by; account } ->
    check string "the app that received it" through received_by.app_id;
    check bool "the session that took it" true
      (Authz_types.Session_id.equal session (session_of manager));
    Printf.sprintf
      "%s %s"
      (Authz_types.User_id.to_string manager)
      (Authz_types.Slack_user_id.to_string (Slack_account.slack_user_id account)))
;;

let an_owner_code_is_read_by_its_keeper_alone () =
  let store = Owners.create () in
  let take ?(now = at 0.) ?(through = "A1") manager engine =
    Owners.issue store ~now ~manager ~session:(session_of manager) ~engine_name:(keeper engine)
      ~app:(app through)
  in
  let luna = take alice "luna" in
  let sol = take alice "sol" in
  check (option string) "another Keeper's app" None (owned store ~by:"sol" luna);
  check (option string) "still live for its own" (Some "alice U0OWNER") (owned store ~by:"luna" luna);
  check (option string) "once" None (owned store ~by:"luna" luna);
  check (option string) "one manager holds one per Keeper" (Some "alice U0OWNER") (owned store ~by:"sol" sol);
  let earlier = take alice "luna" in
  let of_bob = take bob "luna" in
  let later = take alice "luna" in
  check (option string) "a new code ends the one before" None (owned store ~by:"luna" earlier);
  check (option string) "the later" (Some "alice U0OWNER") (owned store ~by:"luna" later);
  check (option string) "another manager's stays" (Some "bob U0OWNER") (owned store ~by:"luna" of_bob);
  let of_the_old_app = take alice "luna" in
  check (option string) "the app was replaced" None (owned store ~through:"A2" ~by:"luna" of_the_old_app);
  check (option string) "the app is in another workspace" None
    (owned store ~workspace:"T0WORK2" ~by:"luna" of_the_old_app);
  let of_the_new_app = take ~through:"A2" alice "luna" in
  check (option string) "a new code ends the old app's too" None (owned store ~by:"luna" of_the_old_app);
  check (option string) "the new app reads its own" (Some "alice U0OWNER")
    (owned store ~through:"A2" ~by:"luna" of_the_new_app);
  let late = take alice "luna" in
  check (option string) "at the end of its ten minutes" None
    (owned store ~now:(at lifetime_s) ~by:"luna" late)
;;

let an_owner_code_that_others_could_read_is_ended () =
  let store = Owners.create () in
  let take manager engine =
    Owners.issue store ~now:(at 0.) ~manager ~session:(session_of manager) ~engine_name:(keeper engine)
      ~app:(app "A1")
  in
  let luna = take alice "luna" in
  let sol = take alice "sol" in
  let of_bob = take bob "luna" in
  Owners.withdraw store ~now:(at 1.) ("<@UBOT> " ^ luna ^ sol ^ " 확인해 주세요");
  check (option string) "the first in the text" None (owned store ~by:"luna" luna);
  check (option string) "the one right after it" None (owned store ~by:"sol" sol);
  check (option string) "one the text does not hold" (Some "bob U0OWNER") (owned store ~by:"luna" of_bob);
  check (option string) "a new one" (Some "alice U0OWNER") (owned store ~by:"luna" (take alice "luna"))
;;

let control_codes_are_distinct () =
  let links = Codes.create () and guests = Slack_guest_codes.create () in
  let owner_link = Authz_record.Hash.genesis in
  let engine_name = id Authz_types.Engine_name.of_string "keeper" "luna" in
  let link = issue links alice in
  let guest =
    match Slack_guest_codes.issue guests ~now:(at 0.) ~author:alice ~owner_link ~engine_name with
    | Ok issued -> issued.code
    | Error error -> fail (Authz_id.error_to_string error) in
  let owner =
    Owners.issue (Owners.create ()) ~now:(at 0.) ~manager:alice ~session:(session_of alice)
      ~engine_name ~app:(app "A1")
  in
  let embedded code = "<@UBOT> " ^ code ^ " 확인해 주세요" in
  List.iter
    (fun (prefix, code, contains, other) ->
       check bool "pasted code" true (contains (" " ^ code ^ "\n"));
       check bool "after an app mention" true (contains (embedded code));
       check bool "after an incomplete code" true (contains (prefix ^ "flow " ^ code));
       check bool "the other kind stays distinct" false (other code);
       check bool "reserved" true (Slack_control_code.is_control (embedded code));
       List.iter
         (fun text ->
            check bool "ordinary text" false (contains text);
            check bool "nothing reserved" false (Slack_control_code.is_control text))
         [ prefix ^ "flow"; prefix ^ String.make 31 'a'; prefix ^ String.make 32 'A'
         ; prefix ^ String.make 31 'a' ^ "g"; String.make 32 'a' ])
    [ "masc-link-", link, Codes.is_link_code, Slack_guest_codes.is_invitation
    ; "masc-owner-", owner, Owners.is_owner_code, Codes.is_link_code
    ; "masc-guest-", guest, Slack_guest_codes.is_invitation, Codes.is_link_code ];
  check (option string) "embedded link is not redeemed" None
    (redeemed links ~now:(at 1.) (embedded link));
  check (option string) "link stays live" (Some "alice T0WORK1/U0OWNER")
    (redeemed links ~now:(at 1.) link);
  let redeem text = Slack_guest_codes.redeem guests ~now:(at 1.) ~engine_name text in
  check bool "embedded guest code is not redeemed" true (Option.is_none (redeem (embedded guest)));
  check bool "guest code stays live" true (Option.is_some (redeem guest));
  check bool "spent link remains private" true (Codes.is_link_code (embedded link));
  check bool "spent invitation remains private" true (Slack_guest_codes.is_invitation (embedded guest))
;;

(* A code is redeemed only when a direct message holds nothing else. *)
let only_a_whole_code_is_read () =
  let module Control = Slack_control_code in
  let code = Control.draw Control.Link in
  let read = Control.whole Control.Link in
  List.iter
    (fun (label, text) -> check (option string) label (Some code) (read text))
    [ "alone", code
    ; "with blanks around", "  " ^ code ^ "\r\n"
    ; "set as inline code", "`" ^ code ^ "`"
    ; "set as a code block", "```\n" ^ code ^ "\n```"
    ; "in bold", "*" ^ code ^ "*"
    ; "in struck italics", "_~" ^ code ^ "~_"
    ];
  List.iter
    (fun (label, text) -> check (option string) label None (read text))
    [ "empty", ""
    ; "backticks alone", "```"
    ; "in a sentence", "코드: `" ^ code ^ "`"
    ; "two codes", code ^ " " ^ code
    ; "one digit short", String.sub code 0 (String.length code - 1)
    ; "one digit more", code ^ "a"
    ; "of the other kind", Control.draw Control.Guest
    ]
;;

module Guests = Slack_guest_codes

let engine = id Authz_types.Engine_name.of_string "keeper"
let owner_link digit = Option.get (Authz_record.Hash.of_hex (String.make 64 digit))
let invite store =
  match Guests.issue store ~now:(at 0.) ~owner_link:(owner_link 'a') ~author:alice
          ~engine_name:(engine "luna") with
  | Ok issued -> issued
  | Error error -> fail (Authz_id.error_to_string error)

let invitation_scope_and_time () =
  let store = Guests.create () in
  let first = invite store and other = invite store in
  let inspect ?(who = alice) ?(link = 'a') ?(keeper = "luna") seconds =
    Guests.pending store ~now:(at seconds) ~owner_link:(owner_link link) ~author:who
      ~engine_name:(engine keeper) in
  let close ?(who = alice) ?(link = 'a') ?(keeper = "luna") seconds id =
    Guests.withdraw store ~now:(at seconds) ~owner_link:(owner_link link)
      ~author:who ~engine_name:(engine keeper) id in
  let reference = first.invitation.id in
  let redeem keeper code = Guests.redeem store ~now:(at 1.) ~engine_name:(engine keeper) code in
  check int "two independent invitations" 2 (List.length (inspect 0.));
  check bool "public reference cannot be used in a DM" true
    (Option.is_none (redeem "luna" (Guests.Invitation_id.to_string reference)));
  check bool "a different app leaves the entry alone" true (Option.is_none (redeem "sol" first.code));
  check bool "no visibility for another issuer or registration" true
    (inspect ~who:bob 1. = [] && inspect ~link:'b' 1. = [] && inspect ~keeper:"sol" 1. = []);
  check bool "no withdrawal by another issuer or registration" true
    (not (close ~who:bob 1. reference || close ~link:'b' 1. reference
          || close ~keeper:"sol" 1. reference));
  check bool "clock rollback hides both" true (inspect (-1.) = []);
  check bool "rollback cannot redeem a code" true
    (Option.is_none (Guests.redeem store ~now:(at (-1.)) ~engine_name:(engine "luna") first.code));
  check bool "issuer may still close it" true (close (-1.) reference);
  check bool "withdrawal is final" true
    (not (close 1. reference) && Option.is_none (redeem "luna" first.code));
  check bool "only the other reference remains" true (inspect 1. = [other.invitation]);
  check bool "the other invitation can be used" true (Option.is_some (redeem "luna" other.code));
  check bool "no misleading success after a claim" false (close 1. other.invitation.id);
  let expiring = invite store in
  let lifetime = Ptime.Span.to_float_s Guests.lifetime in
  check int "present just before the boundary" 1 (List.length (inspect (lifetime -. 1.)));
  check bool "expired at boundary" true (inspect lifetime = []);
  check bool "swept entries stay gone across a clock rollback" true
    (Option.is_none (redeem "luna" expiring.code))

let withdrawal_and_redemption_are_exclusive () =
  let store = Guests.create () in
  let issued = invite store in
  let now = at 1. and engine_name = engine "luna" and owner_link = owner_link 'a' in
  let claim = Domain.spawn (fun () ->
    Guests.redeem store ~now ~engine_name issued.code |> Option.is_some) in
  let withdrawn = Guests.withdraw store ~now ~engine_name ~owner_link ~author:alice issued.invitation.id in
  let redeemed = Domain.join claim in
  check bool "exactly one operation owns the code" true (withdrawn <> redeemed);
  check bool "neither operation leaves a usable entry" true
    (Guests.pending store ~now ~engine_name ~owner_link ~author:alice = []
     && Option.is_none (Guests.redeem store ~now ~engine_name issued.code))

let two_redeems_at_once_use_it_once () =
  let store = Codes.create () in
  let code = issue store alice in
  let redeem () = redeemed store ~now:(at 1.) code in
  let other = Domain.spawn redeem in
  let here = redeem () in
  let there = Domain.join other in
  check int "one of the two" 1 (List.length (List.filter Option.is_some [ here; there ]))
;;

let () =
  run
    "slack_account_link_codes"
    [ ( "codes"
      , [ test_case "invitation references are owner and Keeper scoped" `Quick invitation_scope_and_time
        ; test_case "withdraw and redeem select one winner" `Quick withdrawal_and_redemption_are_exclusive
        ; test_case "used once" `Quick a_code_is_used_once
        ; test_case "the taker and the sender" `Quick the_taker_fixes_the_person_and_the_sender_the_account
        ; test_case "ten minutes" `Quick a_code_lives_ten_minutes
        ; test_case "a clock that went back" `Quick a_clock_that_went_back_finds_no_live_code
        ; test_case "an expired code is swept" `Quick an_expired_code_is_swept_for_good
        ; test_case "one per person" `Quick a_new_code_ends_the_one_before
        ; test_case "other people" `Quick other_people_keep_their_codes
        ; test_case "unknown text" `Quick an_unknown_text_is_no_code
        ; test_case "the shape" `Quick control_codes_are_distinct
        ; test_case "only a whole code is read" `Quick only_a_whole_code_is_read
        ; test_case "an owner code is read by its Keeper alone" `Quick an_owner_code_is_read_by_its_keeper_alone
        ; test_case "an owner code that others could read" `Quick an_owner_code_that_others_could_read_is_ended
        ; test_case "two redeems at once" `Quick two_redeems_at_once_use_it_once
        ] )
    ]
;;
