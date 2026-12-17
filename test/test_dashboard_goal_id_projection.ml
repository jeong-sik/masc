(** Registry goal_id projection onto the /execution wire.

    The task record carries no goal_id (the goal_task_links registry is SSOT).
    [Dashboard_execution.task_json] projects a canonical goal_id per task from
    the task→goals index so the Work board can nest jobs under goals. These
    tests pin that projection without booting Eio. *)

open Alcotest
open Masc_domain

module DE = Dashboard_execution
module WGI = Workspace_goal_index

let make_task ~id =
  { id
  ; title = "Task " ^ id
  ; description = ""
  ; task_status = Todo
  ; priority = 3
  ; files = []
  ; created_at = "2026-06-20T00:00:00Z"
  ; created_by = None
  ; predecessor_task_id = None
  ; contract = None
  ; handoff_context = None
  ; cycle_count = 0
  ; flaw_rejections = []
  ; execution_links = Masc_domain.no_execution_links
  }
;;

let index pairs =
  let h = Hashtbl.create 8 in
  List.iter (fun (k, v) -> Hashtbl.replace h k v) pairs;
  h
;;

let index_from_registry goal_task_links =
  WGI.build_task_goal_index ~goal_task_links ()
;;

(* Extract the projected goal_id field from a serialized task. *)
let goal_id_of json =
  let open Yojson.Safe.Util in
  match json |> member "goal_id" with
  | `Null -> None
  | `String s -> Some s
  | _ -> Some "<non-string>"
;;

let test_linked_task_projects_goal_id () =
  let idx = index_from_registry [ "goal-a", [ "task-1" ] ] in
  let j = DE.task_json ~goal_task_index:idx (make_task ~id:"task-1") in
  check (option string) "linked task carries its goal_id" (Some "goal-a") (goal_id_of j)
;;

let test_unlinked_task_projects_null () =
  let idx = index_from_registry [ "goal-a", [ "task-1" ] ] in
  let j = DE.task_json ~goal_task_index:idx (make_task ~id:"task-2") in
  check (option string) "task absent from index -> goal_id null" None (goal_id_of j)
;;

let test_empty_link_list_projects_null () =
  let idx = index [ "task-1", [] ] in
  let j = DE.task_json ~goal_task_index:idx (make_task ~id:"task-1") in
  check (option string) "empty link list -> goal_id null" None (goal_id_of j)
;;

let test_multi_goal_projects_first () =
  (* Legacy registry rows may link a task to >1 goal; the projection is
     deterministic (first registry match) and the board adopts a single-goal
     model. This must go through the production index builder so the test pins
     the persisted link-order semantics rather than a hand-built list. *)
  let idx =
    index_from_registry
      [ "goal-a", [ "task-1" ]; "goal-b", [ "task-1" ]; "goal-c", [ "task-1" ] ]
  in
  let j = DE.task_json ~goal_task_index:idx (make_task ~id:"task-1") in
  check
    (option string)
    "multi-goal task -> deterministic first registry goal"
    (Some "goal-a")
    (goal_id_of j)
;;

(* Several goals is ordinary data, not a defect: a goal is a north-star
   measure and a task may relate to none, one, or several. The board still
   nests under one heading, so the projection stays stable across refreshes;
   it just has nothing to report. *)
let test_multi_goal_projection_is_stable () =
  let idx = index_from_registry [ "goal-a", [ "task-9" ]; "goal-b", [ "task-9" ] ] in
  let task = make_task ~id:"task-9" in
  let first = DE.task_json ~goal_task_index:idx task in
  let second = DE.task_json ~goal_task_index:idx task in
  check (option string) "first projection" (Some "goal-a") (goal_id_of first);
  check (option string) "second projection" (Some "goal-a") (goal_id_of second)
;;

(* A row also says whether the Task's latest verdict is a rejection nobody
   has answered. The backlog holds that; the row only reads it. *)
let rejection ~task_id : pending_completion_rejection =
  { task_id
  ; verification_id = "verification-of-" ^ task_id
  ; producer = "producer"
  ; reason = "the row leaves the reason to the handoff"
  ; authority = Human_operator { operator_id = "operator" }
  ; committed_at = "2026-12-01T00:00:00Z"
  }
;;

let test_rows_carry_the_unanswered_rejection () =
  let idx = index [] in
  let tasks =
    [ make_task ~id:"task-plain"
    ; make_task ~id:"task-delivered"
    ; make_task ~id:"task-waiting"
    ]
  in
  let rows =
    DE.task_list_rows
      ~goal_task_index:idx
      ~unanswered_rejections:
        [ Workspace_query.Rejection_delivered (rejection ~task_id:"task-delivered")
        ; Workspace_query.Rejection_awaiting_delivery (rejection ~task_id:"task-waiting")
        ; Workspace_query.Rejection_delivered (rejection ~task_id:"task-not-in-the-list")
        ]
      tasks
  in
  let text name json = Yojson.Safe.Util.(json |> member name |> to_string) in
  check
    (list string)
    "one row per Task, in the order given"
    [ "task-plain"; "task-delivered"; "task-waiting" ]
    (List.map (text "id") rows);
  let without_rejection = function
    | `Assoc fields -> `Assoc (List.remove_assoc "unanswered_rejection" fields)
    | _ -> fail "object required"
  in
  List.iter2
    (fun plain row ->
       check
         string
         "a rejection changes no other field of its row"
         (Yojson.Safe.to_string (without_rejection plain))
         (Yojson.Safe.to_string (without_rejection row)))
    (DE.task_list_rows ~goal_task_index:idx ~unanswered_rejections:[] tasks)
    rows;
  (* [member] answers [`Null] for a missing key, so the field is looked up. *)
  let rejection_field = function
    | `Assoc fields ->
      (match List.assoc_opt "unanswered_rejection" fields with
       | Some value -> value
       | None -> fail "every row carries the field")
    | _ -> fail "object required"
  in
  match List.map rejection_field rows with
  | [ plain; delivered; waiting ] ->
    check bool "a Task nobody rejected carries null" true (plain = `Null);
    check string "delivered" "delivered" (text "delivery" delivered);
    check string "awaiting delivery" "awaiting_delivery" (text "delivery" waiting);
    check
      string
      "the verification"
      "verification-of-task-delivered"
      (text "verification_id" delivered);
    check string "when it was committed" "2026-12-01T00:00:00Z" (text "committed_at" delivered);
    let authority = Yojson.Safe.Util.member "authority" delivered in
    check string "authority kind" "human_operator" (text "kind" authority);
    check string "authority actor" "operator" (text "actor" authority);
    check bool "no reason on the row" true (Yojson.Safe.Util.member "reason" delivered = `Null)
  | _ -> fail "three rows expected"
;;

let () =
  run
    "dashboard_goal_id_projection"
    [ ( "RFC-0267 Phase 1"
      , [ test_case "linked task projects goal_id" `Quick test_linked_task_projects_goal_id
        ; test_case "unlinked task projects null" `Quick test_unlinked_task_projects_null
        ; test_case "empty link list projects null" `Quick test_empty_link_list_projects_null
        ; test_case
            "multi-goal projects deterministic first registry goal"
            `Quick
            test_multi_goal_projects_first
        ; test_case "multi-goal projection is stable" `Quick
            test_multi_goal_projection_is_stable
        ] )
    ; ( "task rows"
      , [ test_case
            "rows carry the unanswered rejection"
            `Quick
            test_rows_carry_the_unanswered_rejection
        ] )
    ]
;;
