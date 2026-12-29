module Capture = Exact_lane_slot_capture
module Slot = Exact_lane_slot_observation
module Failure = Keeper_exact_walk_failure

type operation =
  | Read_range
  | Read_item_alone
  | Make_room
  | Molt
  | Plan_search
  | Classify

let labels operation =
  let lane, name =
    match operation with
    | Read_range -> Standalone_lane.Librarian_memory, "read_range"
    | Read_item_alone -> Standalone_lane.Librarian_memory, "read_item_alone"
    | Make_room -> Standalone_lane.Librarian_memory, "make_room"
    | Molt -> Standalone_lane.Librarian_memory, "molt"
    | Plan_search -> Standalone_lane.Workspace_memory_curator, "plan_search"
    | Classify -> Standalone_lane.Workspace_memory_curator, "classify"
  in
  [ "lane", Standalone_lane.to_id lane; "operation", name ]
;;

let record labels (visit : Slot.t) =
  let transport =
    match visit.binding with
    | Http _ | Http_unobserved -> "http"
    | Official_client -> "cli"
  in
  let outcome =
    match visit.outcome with
    | Accepted -> "accepted"
    | Semantic_rejected -> "rejected"
    | Admission_rejected _ -> "not_admitted"
    | Execution_failed cause ->
      if Failure.api_observation_is_output_limit cause then "output_limit" else "failed"
    | Cli_failed cause ->
      (match Failure.cli_failure_kind cause with
       | Held_until_reset -> "held"
       | Domain_rejected -> "rejected"
       | Client_unavailable | Client_failed -> "failed")
    | Unresolved -> "unresolved"
  in
  let labels = labels @ [ "transport", transport; "outcome", outcome ] in
  let count coverage =
    Otel_metric_store.inc_counter Keeper_metrics.(to_string MemoryModelVisits)
      ~labels:(labels @ [ "coverage", coverage ]) ()
  in
  match visit.generation_dispatched, visit.usage with
  | false, _ -> count "not_dispatched"
  | true, None -> count "unreported"
  | true, Some usage ->
    count "reported";
    let add field count =
      Otel_metric_store.inc_counter Keeper_metrics.(to_string MemoryModelTokens)
        ~labels:(labels @ [ "field", field ]) ~delta:(float_of_int count) ()
    in
    add "input" usage.input_tokens;
    add "output" usage.output_tokens;
    add "cache_read" usage.cache_read_input_tokens;
    add "cache_creation" usage.cache_creation_input_tokens
;;

let observe operation walk =
  let capture = Capture.create () in
  Fun.protect
    ~finally:(fun () ->
      Option.iter (List.iter (record (labels operation))) (Capture.observations capture))
    (fun () -> Capture.with_capture capture walk)
;;
