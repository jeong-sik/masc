(* The pure halves of the sender gate: what a decision gives on each path,
   whom a turned-away writer is told to ask for a guest code, and the
   presser a decision makes of a tool approval click. *)

open Alcotest
open Masc
module Gate = Server_slack_sender_gate
module Access = Slack_sender_access
module A = Slack_tool_approval

let alice =
  match Authz_types.User_id.of_string "alice" with
  | Ok id -> id
  | Error (_ : Authz_id.error) -> fail "alice is no user id"
;;

let guest_grant =
  match Authz_types.Slack_guest_grant_id.of_string "grant-1" with
  | Ok id -> id
  | Error (_ : Authz_id.error) -> fail "grant-1 is no grant id"
;;

let slack_user account =
  match Authz_types.Slack_user_id.of_string account with
  | Ok id -> id
  | Error (_ : Authz_id.error) -> fail (account ^ " is no Slack user id")
;;

let owner_account = slack_user "U0OWNER1"

(* Whom to ask, as {!Gate.asked} would give it. *)
let asked ?(by_direct_message = true) givers () = { Gate.givers; by_direct_message }

let guest_refusals =
  [ Authz_slack_guest.Not_a_guest
  ; Authz_slack_guest.Person_grant_revocation_pending guest_grant
  ; Authz_slack_guest.Owner_inactive alice
  ; Authz_slack_guest.Owner_revocation_pending alice
  ]
;;

let decisions =
  [ Access.Linked_and_allowed alice
  ; Access.Guest { grant = Invitation guest_grant; linked = false }
  ; Access.Guest { grant = Invitation guest_grant; linked = true }
  ; Access.Guest { grant = Channel_mention; linked = false }
  ; Access.Guest { grant = Channel_mention; linked = true }
  ; Access.Test_operator
  ; Access.Not_linked
  ; Access.Linked_not_allowed (Access.Keeper_refuses alice)
  ; Access.Zone_uncertain Authz_zone.Store_answers_nothing
  ; Access.Mention_path_unread Storage_unavailable
  ; Access.Mention_path_unread Wiring_rejected
  ; Access.No_access_environment
  ; Access.Wrong_installation
  ]
  @ List.concat_map
      (fun refusal ->
        [ Access.Guest_refused { linked = false; refusal }
        ; Access.Guest_refused { linked = true; refusal }
        ])
      guest_refusals
;;

let shape : type paths. paths Gate.verdict -> string = function
  | Gate.Admitted -> "admitted"
  | Gate.Guest_admitted (Invitation grant) -> "guest " ^ Authz_types.Slack_guest_grant_id.to_string grant
  | Gate.Guest_admitted Channel_mention -> "channel guest"
  | Gate.Turned_away { notice; receipt } ->
    Slack_sender_gate_rig.receipt_label receipt
    ^
      (match notice with
      | Some (_ : string) -> " told"
      | None -> " silent")
;;

(* Only a writer on the turn path is told; the ambient lane and the Messages
   tab answer nobody. A guest is admitted on the turn path only; elsewhere,
   and when refused, a guest is turned away as the link left them. *)
let each_decision_gives_its_verdict_on_each_path () =
  let expected = function
    | Access.Linked_and_allowed (_ : Authz_types.User_id.t) ->
      "admitted", "admitted"
    | Access.Test_operator -> "admitted", "admitted"
    | Access.Guest { grant = Invitation _; linked = false } -> "guest grant-1", "sender_not_linked silent"
    | Access.Guest { grant = Invitation _; linked = true } -> "guest grant-1", "sender_not_allowed silent"
    | Access.Guest { grant = Channel_mention; linked = false } -> "channel guest", "sender_not_linked silent"
    | Access.Guest { grant = Channel_mention; linked = true } -> "channel guest", "sender_not_allowed silent"
    | Access.Not_linked | Access.Guest_refused { linked = false; refusal = _ } ->
      "sender_not_linked told", "sender_not_linked silent"
    | Access.Linked_not_allowed (_ : Access.refusal) | Access.Guest_refused { linked = true; refusal = _ }
      -> "sender_not_allowed told", "sender_not_allowed silent"
    | Access.Zone_uncertain _ | Access.Mention_path_unread Storage_unavailable ->
      "retryable silent", "retryable silent"
    | Access.No_access_environment | Access.Mention_path_unread Wiring_rejected ->
      "sender_unjudged silent", "sender_unjudged silent"
    | Access.Wrong_installation -> "sender_not_allowed silent", "sender_not_allowed silent"
  in
  List.iter
    (fun decision ->
      let code = Access.decision_code decision in
      let turn, quiet = expected decision in
      let asked = asked (Access.Granters [ owner_account ]) in
      check string (code ^ " on a turn") turn (shape (Gate.verdict ~path:Gate.Turn ~asked decision));
      check string (code ^ " sat in on") quiet (shape (Gate.verdict ~path:Gate.Ambient ~asked decision));
      check string (code ^ " on the Messages tab") quiet
        (shape (Gate.verdict ~path:Gate.Home ~asked decision)))
    decisions
;;

let notice_of : type paths. paths Gate.verdict -> string = function
  | Gate.Turned_away { notice = Some text; receipt = _ } -> text
  | Gate.Turned_away { notice = None; receipt = _ } | Gate.Admitted | Gate.Guest_admitted _ ->
    fail "nothing is told"
;;

let contains text part =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0
;;

(* The notice names each person to ask by a mention, and the owner
   without a name when no one can be named, and asks for a guest code only
   when a direct message to the app reaches the Keeper. With no one who may
   grant, it asks nothing. No masc address is in it. *)
let a_writer_is_told_whom_to_ask () =
  let told ?by_direct_message givers =
    notice_of (Gate.verdict ~path:Gate.Turn ~asked:(asked ?by_direct_message givers) Access.Not_linked)
  in
  let other_account = slack_user "U0OWNER2" in
  let one = Access.Granters [ owner_account ] in
  let two = Access.Granters [ owner_account; other_account ] in
  let unnamed = Access.Granters [] in
  check string "the notice" (Gate.ask_notice (asked one ())) (told one);
  check bool "named by a mention" true (contains (told one) "<@U0OWNER1> 님에게 손님 코드를");
  check bool "each of two named" true (contains (told two) "<@U0OWNER1>, <@U0OWNER2> 님 중 한 분에게");
  check bool "no one to name" true (contains (told unnamed) "이 Keeper 주인에게 손님 코드를");
  check bool "no direct message reaches the Keeper" true
    (contains (told ~by_direct_message:false one) "<@U0OWNER1> 님에게 손님으로 허락해 달라고");
  check bool "no code without a direct message" false (contains (told ~by_direct_message:false one) "코드");
  check bool "no one may grant" false (contains (told Access.No_one_grants) "님");
  List.iter
    (fun givers -> check bool "no address" false (contains (told givers) "http"))
    [ unnamed; one; two; Access.No_one_grants ]
;;

(* Every writer a guest code would let in is told whom to ask: an account
   no link names, a linked person the Keeper refuses, and a writer in a
   channel whose held grant names only the channel. Why no grant lets them
   in is not told. A writer a code would not let in is told without one: a
   guest whose own grant is held, a guest of a Person Keeper whose owner is
   disabled or held, and a linked person the zone refuses outright, who is
   told the Keeper does not talk to them. *)
let a_writer_a_guest_code_would_let_in_is_told_whom_to_ask () =
  let givers = Access.Granters [ owner_account ] in
  let told decision = notice_of (Gate.verdict ~path:Gate.Turn ~asked:(asked givers) decision) in
  let ask = Gate.ask_notice (asked givers ()) in
  let not_allowed = told (Access.Linked_not_allowed (Access.Principal_inactive alice)) in
  check string "not linked" ask (told Access.Not_linked);
  check bool "refused outright" false (String.equal ask not_allowed);
  let code_helps = function
    | Authz_slack_guest.Not_a_guest -> true
    | Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t)
    | Authz_slack_guest.Owner_inactive (_ : Authz_types.User_id.t)
    | Authz_slack_guest.Owner_revocation_pending (_ : Authz_types.User_id.t) -> false
  in
  List.iter
    (fun refusal ->
      let label = Authz_slack_guest.refusal_to_string refusal in
      let unlinked = told (Access.Guest_refused { linked = false; refusal }) in
      let linked = told (Access.Guest_refused { linked = true; refusal }) in
      if code_helps refusal
      then (
        check string ("not linked: " ^ label) ask unlinked;
        check string ("linked: " ^ label) ask linked)
      else (
        check bool ("not linked, no code: " ^ label) false (contains unlinked "손님 코드");
        check string ("linked, no code: " ^ label) not_allowed linked))
    guest_refusals
;;

(* Whom to ask is looked up only for a notice that names them: not for an
   admitted writer, not off the turn path, and not for a writer a code
   would not let in. *)
let whom_to_ask_is_looked_up_only_for_a_notice () =
  let looked = ref 0 in
  let asked () =
    incr looked;
    { Gate.givers = Access.Granters []; by_direct_message = true }
  in
  let turn decision = ignore (Gate.verdict ~path:Gate.Turn ~asked decision : Gate.takes_guests Gate.verdict) in
  turn (Access.Linked_and_allowed alice);
  turn (Access.Linked_not_allowed (Access.Principal_inactive alice));
  turn (Access.Guest_refused { linked = false; refusal = Authz_slack_guest.Owner_inactive alice });
  ignore (Gate.verdict ~path:Gate.Ambient ~asked Access.Not_linked : Gate.takes_no_guests Gate.verdict);
  ignore (Gate.verdict ~path:Gate.Home ~asked Access.Not_linked : Gate.takes_no_guests Gate.verdict);
  check int "never off a notice that names them" 0 !looked;
  turn Access.Not_linked;
  check int "once for a notice" 1 !looked
;;

let presser_label = function
  | A.Linked_and_allowed -> "linked_and_allowed"
  | A.Not_allowed code -> "not_allowed " ^ code
;;

let each_decision_makes_its_presser () =
  let expected = function
    | Access.Linked_and_allowed (_ : Authz_types.User_id.t) -> "linked_and_allowed"
    | Access.Test_operator -> "linked_and_allowed"
    | ( Access.Guest { grant = _; linked = _ }
      | Access.Not_linked
      | Access.Linked_not_allowed (_ : Access.refusal)
      | Access.Guest_refused { linked = _; refusal = _ }
      | Access.Zone_uncertain (_ : Authz_zone.uncertain)
      | Access.Mention_path_unread _
      | Access.No_access_environment
      | Access.Wrong_installation ) as refused -> "not_allowed " ^ Access.decision_code refused
  in
  List.iter
    (fun decision ->
      check string (Access.decision_code decision) (expected decision)
        (presser_label (Gate.presser_of_decision decision)))
    decisions
;;

let cases =
  [ test_case "each decision on each path" `Quick each_decision_gives_its_verdict_on_each_path
  ; test_case "whom to ask" `Quick a_writer_is_told_whom_to_ask
  ; test_case "who is told whom to ask" `Quick a_writer_a_guest_code_would_let_in_is_told_whom_to_ask
  ; test_case "whom to ask only for a notice" `Quick whom_to_ask_is_looked_up_only_for_a_notice
  ; test_case "the presser of each decision" `Quick each_decision_makes_its_presser
  ]
;;
