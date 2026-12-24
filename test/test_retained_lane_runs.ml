(* One list over the three registries that retain lane runs: what a page holds,
   what its total counts, and which registry a run id opens. *)

open Alcotest

module Lane_runs = Masc.Retained_lane_runs
module Status = Masc.Lane_run_status
module Exact = Masc.Exact_lane_run_registry
module Verification = Masc.Verification_run_registry
module Goal_verification = Masc.Goal_verification_run_registry

let verifier_lane_id = Standalone_lane.to_id Standalone_lane.Verifier

let exact_run ~run_id ~lane ~started_at ~status : Exact.run =
  { run_id
  ; lane
  ; actor = "keeper-test"
  ; started_at
  ; input = Exact.Exact_input (`Assoc [])
  ; status
  ; slot_observations = None
  ; input_availability = Exact.Available
  ; output_availability =
      (match status with
       | Exact.Running -> None
       | Exact.Completed _ | Exact.Completion_persistence_failed _ ->
         Some Exact.Available)
  }
;;

let verifier_tool : Verification.tool_observation =
  { tool_name = "masc_task_get"
  ; input = `Assoc [ "task_id", `String "task-9" ]
  ; disposition = Tool_result.Completed ()
  ; output_excerpt = "{\"status\":\"awaiting_verification\"}"
  ; output_truncated = false
  ; duration_ms = 12.
  ; finished_at = 111.
  }
;;

let task_verification_run ~verification_id ~started_at : Verification.run =
  { verification_id
  ; task_id = "task-9"
  ; producer = "keeper-test"
  ; authority_kind = Verification.System_llm_agent_kind
  ; authority_actor = verifier_lane_id
  ; started_at
  ; status =
      Verification.Completed
        { outcome = Verification.Rejected { reason = "missing proof" }
        ; evaluator_runtime = Some "verifier-primary"
        ; elapsed_s = 3.
        ; tools = [ verifier_tool ]
        }
  }
;;

let goal_verification_run ~run_id ~started_at : Goal_verification.run =
  { run_id
  ; goal_id = "goal-4"
  ; request_id = "proof-request-4"
  ; criterion = Goal_store.Criterion
      { revision = "criterion-4"; title = "Four verified services";
        measure = Goal_measure_fixture.done_when "4"; procedure = "verified services" }
  ; review_kind = Goal_verification.Proof
  ; authority_actor = verifier_lane_id
  ; started_at
  ; status =
      Goal_verification.Completed
        { outcome = Goal_verification.Committed
        ; evaluated_verdict = Some (Goal_verification.Approved { reason = "four verified" })
        ; evaluator_runtime = Some "verifier-secondary"
        ; elapsed_s = 2.
        ; tools = []
        }
  }
;;

let ids (page : Lane_runs.page) = List.map Lane_runs.id_of page.runs

(* The list reads rows; [row] is what each entry shows. *)
let first_row (page : Lane_runs.page) =
  match page.runs with
  | run :: _ -> Lane_runs.row run
  | [] -> fail "the page is empty"
;;

let test_verifier_runs_are_filtered_before_pagination () =
  let exact_runs =
    List.init 20 (fun index ->
      exact_run
        ~run_id:(Printf.sprintf "lib-%02d" index)
        ~lane:Exact.Librarian
        ~started_at:(200. +. Float.of_int index)
        ~status:Exact.Running)
  in
  let page ~before =
    Lane_runs.select_page ~limit:1 ~before ~lane:(Some verifier_lane_id) ~run_kind:None
      ~status:None ~exact_runs
      ~verification_runs:[ task_verification_run ~verification_id:"vrf-9" ~started_at:100. ]
      ~goal_verification_runs:[ goal_verification_run ~run_id:"goal-run-4" ~started_at:90. ]
  in
  let first = page ~before:None in
  check int "total counts only verifier runs" 2 first.total;
  check bool "one verifier row leaves another page" true first.has_more;
  let row = first_row first in
  check string "task review is newest" "vrf-9" row.run_id;
  check string "the verdict is the row's status" "rejected" (Status.label row.status);
  check (option string) "the row names the task it reviews" (Some "task-9") row.subject_id;
  let row = first_row (page ~before:(Some (100., "vrf-9"))) in
  check string "goal review is on the next verifier page" "goal-run-4" row.run_id;
  check string "goal review kind" "goal_verification" (Lane_runs.run_kind_label row.run_kind)
;;

let test_kind_filter_keeps_quiet_pages_and_mixed_readers () =
  let exact_runs =
    [ exact_run ~run_id:"native-a" ~lane:Exact.Librarian ~started_at:100. ~status:Exact.Running
    ; exact_run ~run_id:"native-b" ~lane:Exact.Board_attention ~started_at:100.
        ~status:Exact.Running
    ]
  in
  let verification_runs =
    List.init 4 (fun index ->
      task_verification_run ~verification_id:(Printf.sprintf "task-%d" index)
        ~started_at:(200. +. float_of_int index))
  in
  let goal_verification_runs =
    List.init 3 (fun index ->
      goal_verification_run ~run_id:(Printf.sprintf "goal-%d" index)
        ~started_at:(300. +. float_of_int index))
  in
  let page ?before ?lane run_kind =
    Lane_runs.select_page ~limit:1 ~before ~lane ~run_kind ~status:None ~exact_runs
      ~verification_runs ~goal_verification_runs
  in
  let exact = Some Lane_runs.Exact_output in
  let first = page exact in
  check (list string) "newer reviews do not hide the first native run" [ "native-b" ] (ids first);
  check int "the native total excludes both verifier registries" 2 first.total;
  check bool "the native tail remains pageable" true first.has_more;
  let second = page ~before:(100., "native-b") exact in
  check (list string) "the run id breaks a timestamp tie on the next page" [ "native-a" ]
    (ids second);
  check int "total stays the whole selected kind across pages" 2 second.total;
  check bool "the native page ends" false second.has_more;
  let librarian = page ~lane:(Exact.lane_id Exact.Librarian) exact in
  check int "kind and lane filters intersect before total" 1 librarian.total;
  check (list string) "the lane-filtered native run remains reachable" [ "native-a" ]
    (ids librarian);
  List.iter
    (fun (kind, total, newest) ->
       let label = Lane_runs.run_kind_label kind in
       let selected = page (Some kind) in
       check int (label ^ " has its own total") total selected.total;
       check (list string) (label ^ " selects its own newest record") [ newest ] (ids selected);
       check string (label ^ " rows keep their kind") label
         (Lane_runs.run_kind_label (first_row selected).run_kind))
    [ Lane_runs.Task_verification, 4, "task-3"; Lane_runs.Goal_verification, 3, "goal-2" ];
  let mixed = page None in
  check int "without a kind every run is listed" 9 mixed.total;
  check (list string) "and the newest of all three comes first" [ "goal-2" ] (ids mixed)
;;

(* Quotas RFC D13: the now tab reads only the runs still open, across all
   three registries. The filter runs before the cursor page, so an old open
   run is not lost behind newer finished ones. A completion that failed to
   persist has finished. *)
let test_running_filter_keeps_open_runs_before_pagination () =
  let finished_librarian =
    List.init 5 (fun index ->
      exact_run
        ~run_id:(Printf.sprintf "lib-done-%d" index)
        ~lane:Exact.Librarian
        ~started_at:(500. +. Float.of_int index)
        ~status:
          (Exact.Completed
             { origin = Exact.Producer
             ; outcome = Exact.Succeeded
             ; elapsed_s = Some 1.
             ; output = `Null
             ; selected_slot = Some "librarian-primary"
             ; usage = None
             }))
  in
  let unpersisted =
    exact_run ~run_id:"board-unpersisted" ~lane:Exact.Board_attention ~started_at:400.
      ~status:
        (Exact.Completion_persistence_failed
           { intended_outcome = Exact.Succeeded
           ; elapsed_s = Some 1.
           ; output = `Null
           ; selected_slot = None
           ; usage = None
           ; failure = { detail = "disk"; state = Exact.Not_persisted }
           })
  in
  let open_librarian =
    exact_run ~run_id:"lib-open" ~lane:Exact.Librarian ~started_at:100. ~status:Exact.Running
  in
  let finished_task = task_verification_run ~verification_id:"vrf-done" ~started_at:450. in
  let open_task =
    let base = task_verification_run ~verification_id:"vrf-open" ~started_at:300. in
    { base with status = Verification.Running }
  in
  let finished_goal = goal_verification_run ~run_id:"goal-done" ~started_at:460. in
  let open_goal =
    let base = goal_verification_run ~run_id:"goal-open" ~started_at:200. in
    { base with status = Goal_verification.Running }
  in
  let page ~limit ~before ~lane ~run_kind ~status =
    Lane_runs.select_page ~limit ~before ~lane ~run_kind ~status
      ~exact_runs:(open_librarian :: unpersisted :: finished_librarian)
      ~verification_runs:[ finished_task; open_task ]
      ~goal_verification_runs:[ finished_goal; open_goal ]
  in
  let running = Some Lane_runs.Running_only in
  let first = page ~limit:1 ~before:None ~lane:None ~run_kind:None ~status:running in
  check int "total counts the three open runs only" 3 first.total;
  check (list string) "the newest open run comes first" [ "vrf-open" ] (ids first);
  check bool "older open runs wait on later pages" true first.has_more;
  let rest =
    page ~limit:200 ~before:(Some (300., "vrf-open")) ~lane:None ~run_kind:None ~status:running
  in
  check (list string) "the old open Librarian run is not lost behind finished ones"
    [ "goal-open"; "lib-open" ] (ids rest);
  check bool "the last page ends" false rest.has_more;
  let librarian =
    page ~limit:200 ~before:None ~lane:(Some (Exact.lane_id Exact.Librarian)) ~run_kind:None
      ~status:running
  in
  check (list string) "the lane filter joins the status filter" [ "lib-open" ] (ids librarian);
  check int "the lane total counts open runs only" 1 librarian.total;
  let goal =
    page ~limit:200 ~before:None ~lane:None ~run_kind:(Some Lane_runs.Goal_verification)
      ~status:running
  in
  check (list string) "the kind filter joins the status filter" [ "goal-open" ] (ids goal);
  let unfiltered = page ~limit:1 ~before:None ~lane:None ~run_kind:None ~status:None in
  check int "without a status every retained run is listed" 11 unfiltered.total
;;

let test_a_run_id_two_registries_hold_opens_neither () =
  let exact_runs =
    [ exact_run ~run_id:"collision" ~lane:Exact.Librarian ~started_at:10. ~status:Exact.Running
    ; exact_run ~run_id:"alone" ~lane:Exact.Librarian ~started_at:11. ~status:Exact.Running
    ]
  in
  let lookup run_id =
    match
      Lane_runs.lookup_with ~run_id ~exact_runs ~verification_runs:[]
        ~goal_verification_runs:[ goal_verification_run ~run_id:"collision" ~started_at:9. ]
    with
    | Lane_runs.Lookup_found run -> "found " ^ Lane_runs.id_of run
    | Lane_runs.Lookup_not_found -> "not found"
    | Lane_runs.Lookup_ambiguous -> "ambiguous"
  in
  check string "no registry wins by precedence" "ambiguous" (lookup "collision");
  check string "an id one registry holds opens its run" "found alone" (lookup "alone");
  check string "an id nobody holds opens nothing" "not found" (lookup "missing")
;;

let test_verifier_payload_keeps_the_reason_and_the_tools () =
  let payload =
    Lane_runs.payload_of
      (Lane_runs.Task_verification_run
         (task_verification_run ~verification_id:"vrf-9" ~started_at:100.))
  in
  let open Yojson.Safe.Util in
  match payload.output_json with
  | None -> fail "a finished review has an output"
  | Some output ->
    check string "verdict reason" "missing proof" (output |> member "reason" |> to_string);
    check (list string) "the review's durable tool observations" [ "masc_task_get" ]
      (output |> member "tools" |> to_list
       |> List.map (fun tool -> tool |> member "tool_name" |> to_string))
;;

let () =
  run "retained lane runs"
    [ ( "page"
      , [ test_case "verifier runs are filtered before pagination" `Quick
            test_verifier_runs_are_filtered_before_pagination
        ; test_case "the kind filter keeps quiet pages and mixed readers" `Quick
            test_kind_filter_keeps_quiet_pages_and_mixed_readers
        ; test_case "the running filter keeps open runs before pagination" `Quick
            test_running_filter_keeps_open_runs_before_pagination
        ] )
    ; ( "detail"
      , [ test_case "a run id two registries hold opens neither" `Quick
            test_a_run_id_two_registries_hold_opens_neither
        ; test_case "a verifier payload keeps the reason and the tools" `Quick
            test_verifier_payload_keeps_the_reason_and_the_tools
        ] )
    ]
;;
