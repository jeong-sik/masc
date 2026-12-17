(* The pure halves of the sender gate: what a decision gives on each path,
   the link page a writer is sent to, and the presser a decision makes of a
   tool approval click. *)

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

let page_url = "https://masc.example/auth/slack/link"
let page = Some page_url

let guest_refusals =
  [ Authz_slack_guest.Not_a_guest
  ; Authz_slack_guest.Grant_revocation_pending guest_grant
  ; Authz_slack_guest.Owner_inactive alice
  ; Authz_slack_guest.Owner_revocation_pending alice
  ]
;;

let decisions =
  [ Access.Linked_and_allowed alice
  ; Access.Guest { grant = guest_grant; linked = false }
  ; Access.Guest { grant = guest_grant; linked = true }
  ; Access.Links_not_in_force
  ; Access.Not_linked
  ; Access.Linked_not_allowed (Access.Keeper_refuses alice)
  ; Access.Zone_uncertain Authz_zone.Store_answers_nothing
  ; Access.No_access_environment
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
  | Gate.Guest_admitted grant -> "guest " ^ Authz_types.Slack_guest_grant_id.to_string grant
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
    | Access.Linked_and_allowed (_ : Authz_types.User_id.t) | Access.Links_not_in_force ->
      "admitted", "admitted"
    | Access.Guest { grant = _; linked = false } -> "guest grant-1", "sender_not_linked silent"
    | Access.Guest { grant = _; linked = true } -> "guest grant-1", "sender_not_allowed silent"
    | Access.Not_linked | Access.Guest_refused { linked = false; refusal = _ } ->
      "sender_not_linked told", "sender_not_linked silent"
    | Access.Linked_not_allowed (_ : Access.refusal) | Access.Guest_refused { linked = true; refusal = _ }
      -> "sender_not_allowed told", "sender_not_allowed silent"
    | Access.Zone_uncertain (_ : Authz_zone.uncertain) -> "retryable silent", "retryable silent"
    | Access.No_access_environment -> "sender_unjudged silent", "sender_unjudged silent"
  in
  List.iter
    (fun decision ->
      let code = Access.decision_code decision in
      let turn, quiet = expected decision in
      check string (code ^ " on a turn") turn (shape (Gate.verdict ~path:Gate.Turn ~link_page:page decision));
      check string (code ^ " sat in on") quiet
        (shape (Gate.verdict ~path:Gate.Ambient ~link_page:page decision));
      check string (code ^ " on the Messages tab") quiet
        (shape (Gate.verdict ~path:Gate.Home ~link_page:page decision)))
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

let an_unlinked_writer_is_sent_to_the_page_of_their_workspace () =
  let base = "https://masc.example" in
  let url = Gate.link_page_url ~base_url:(Some base) ~code:None in
  check (option string) "the writer's workspace"
    (Some (base ^ Slack_link_routes.page_path ^ "?team=T0TEAM1"))
    (url ~sender_team_id:(Some "T0TEAM1"));
  check (option string) "no workspace named" (Some (base ^ Slack_link_routes.page_path))
    (url ~sender_team_id:None);
  check (option string) "no public address" None
    (Gate.link_page_url ~base_url:None ~sender_team_id:(Some "T0TEAM1") ~code:(Some "ab12"));
  check (option string) "a code after the workspace"
    (Some (base ^ Slack_link_routes.page_path ^ "?team=T0TEAM1&code=ab12"))
    (Gate.link_page_url ~base_url:(Some base) ~sender_team_id:(Some "T0TEAM1") ~code:(Some "ab12"));
  check (option string) "a code alone"
    (Some (base ^ Slack_link_routes.page_path ^ "?code=ab12"))
    (Gate.link_page_url ~base_url:(Some base) ~sender_team_id:None ~code:(Some "ab12"));
  let told = notice_of (Gate.verdict ~path:Gate.Turn ~link_page:page Access.Not_linked) in
  check bool "the notice carries the page" true (contains told page_url);
  check bool "without a page the notice says so another way" false
    (String.equal told (notice_of (Gate.verdict ~path:Gate.Turn ~link_page:None Access.Not_linked)))
;;

(* A refused guest is told what the link left them: an account no link
   names is sent to link, a linked person the Keeper refuses is told the
   Keeper does not talk to them. Why no grant lets them in is not told. *)
let a_refused_guest_is_told_as_the_link_left_them () =
  let told decision = notice_of (Gate.verdict ~path:Gate.Turn ~link_page:page decision) in
  List.iter
    (fun refusal ->
      let label = Authz_slack_guest.refusal_to_string refusal in
      check string ("not linked: " ^ label) (told Access.Not_linked)
        (told (Access.Guest_refused { linked = false; refusal }));
      check string ("linked: " ^ label)
        (told (Access.Linked_not_allowed (Access.Keeper_refuses alice)))
        (told (Access.Guest_refused { linked = true; refusal })))
    guest_refusals
;;

let presser_label = function
  | A.Links_not_in_force -> "links_not_in_force"
  | A.Linked_and_allowed -> "linked_and_allowed"
  | A.Not_allowed code -> "not_allowed " ^ code
;;

let each_decision_makes_its_presser () =
  let expected = function
    | Access.Linked_and_allowed (_ : Authz_types.User_id.t) -> "linked_and_allowed"
    | Access.Links_not_in_force -> "links_not_in_force"
    | ( Access.Guest { grant = _; linked = _ }
      | Access.Not_linked
      | Access.Linked_not_allowed (_ : Access.refusal)
      | Access.Guest_refused { linked = _; refusal = _ }
      | Access.Zone_uncertain (_ : Authz_zone.uncertain)
      | Access.No_access_environment ) as refused -> "not_allowed " ^ Access.decision_code refused
  in
  List.iter
    (fun decision ->
      check string (Access.decision_code decision) (expected decision)
        (presser_label (Gate.presser_of_decision decision)))
    decisions
;;

let cases =
  [ test_case "each decision on each path" `Quick each_decision_gives_its_verdict_on_each_path
  ; test_case "the link page" `Quick an_unlinked_writer_is_sent_to_the_page_of_their_workspace
  ; test_case "a refused guest's notice" `Quick a_refused_guest_is_told_as_the_link_left_them
  ; test_case "the presser of each decision" `Quick each_decision_makes_its_presser
  ]
;;
