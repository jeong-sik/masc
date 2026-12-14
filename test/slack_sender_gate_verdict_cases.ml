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

let page_url = "https://masc.example/auth/slack/link"
let page = Some page_url

let decisions =
  [ Access.Linked_and_allowed alice
  ; Access.Links_not_in_force
  ; Access.Not_linked
  ; Access.Linked_not_allowed (Access.Keeper_refuses alice)
  ; Access.Zone_uncertain Authz_zone.Store_answers_nothing
  ; Access.No_access_environment
  ]
;;

let shape = function
  | Gate.Admitted -> "admitted"
  | Gate.Turned_away { notice; receipt } ->
    Slack_sender_gate_rig.receipt_label receipt
    ^
      (match notice with
      | Some (_ : string) -> " told"
      | None -> " silent")
;;

(* Only a writer on the turn path is told; the ambient lane and the Messages
   tab answer nobody. *)
let each_decision_gives_its_verdict_on_each_path () =
  let expected = function
    | Access.Linked_and_allowed (_ : Authz_types.User_id.t) | Access.Links_not_in_force ->
      "admitted", "admitted"
    | Access.Not_linked -> "sender_not_linked told", "sender_not_linked silent"
    | Access.Linked_not_allowed (_ : Access.refusal) ->
      "sender_not_allowed told", "sender_not_allowed silent"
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

let notice_of = function
  | Gate.Turned_away { notice = Some text; receipt = _ } -> text
  | Gate.Turned_away { notice = None; receipt = _ } | Gate.Admitted -> fail "nothing is told"
;;

let contains text part =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0
;;

let an_unlinked_writer_is_sent_to_the_page_of_their_workspace () =
  let base = "https://masc.example" in
  let url = Gate.link_page_url ~base_url:(Some base) in
  check (option string) "the writer's workspace"
    (Some (base ^ Slack_link_routes.page_path ^ "?team=T0TEAM1"))
    (url ~sender_team_id:(Some "T0TEAM1"));
  check (option string) "no workspace named" (Some (base ^ Slack_link_routes.page_path))
    (url ~sender_team_id:None);
  check (option string) "no public address" None
    (Gate.link_page_url ~base_url:None ~sender_team_id:(Some "T0TEAM1"));
  let told = notice_of (Gate.verdict ~path:Gate.Turn ~link_page:page Access.Not_linked) in
  check bool "the notice carries the page" true (contains told page_url);
  check bool "without a page the notice says so another way" false
    (String.equal told (notice_of (Gate.verdict ~path:Gate.Turn ~link_page:None Access.Not_linked)))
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
    | ( Access.Not_linked
      | Access.Linked_not_allowed (_ : Access.refusal)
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
  ; test_case "the presser of each decision" `Quick each_decision_makes_its_presser
  ]
;;
