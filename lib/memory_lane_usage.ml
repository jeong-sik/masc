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
  | Pick_memories
  | Expand_question
  | Weigh_evidence
[@@deriving enumerate]

type transport = Http_model | Cli_model [@@deriving enumerate]

type outcome =
  | Accepted | Rejected | Not_admitted | Output_limit | Held | Failed | Unresolved
[@@deriving enumerate]

type measure = Reported | Unreported | Not_dispatched | Input | Output | Cache_read | Cache_creation
[@@deriving enumerate]

let labels operation =
  let standalone = Standalone_lane.to_id in
  let lane, name =
    match operation with
    | Read_range -> standalone Librarian_memory, "read_range"
    | Read_item_alone -> standalone Librarian_memory, "read_item_alone"
    | Make_room -> standalone Librarian_memory, "make_room"
    | Molt -> standalone Librarian_memory, "molt"
    | Plan_search -> standalone Workspace_memory_curator, "plan_search"
    | Classify -> standalone Workspace_memory_curator, "classify"
    | Pick_memories -> standalone Workspace_memory_reader, "pick_memories"
    | Expand_question -> "keeper_memory_search", "expand_question"
    | Weigh_evidence -> "keeper_memory_search", "weigh_evidence"
  in
  [ "lane", lane; "operation", name ]
;;

let transport_label transport =
  "transport", (match transport with Http_model -> "http" | Cli_model -> "cli")
;;

let outcome_label outcome =
  "outcome",
  (match outcome with
   | Accepted -> "accepted"
   | Rejected -> "rejected"
   | Not_admitted -> "not_admitted"
   | Output_limit -> "output_limit"
   | Held -> "held"
   | Failed -> "failed"
   | Unresolved -> "unresolved")
;;

let counter = function
  | Reported -> Keeper_metrics.MemoryModelVisits, ("coverage", "reported")
  | Unreported -> Keeper_metrics.MemoryModelVisits, ("coverage", "unreported")
  | Not_dispatched -> Keeper_metrics.MemoryModelVisits, ("coverage", "not_dispatched")
  | Input -> Keeper_metrics.MemoryModelTokens, ("field", "input")
  | Output -> Keeper_metrics.MemoryModelTokens, ("field", "output")
  | Cache_read -> Keeper_metrics.MemoryModelTokens, ("field", "cache_read")
  | Cache_creation -> Keeper_metrics.MemoryModelTokens, ("field", "cache_creation")
;;

type status_group = Too_many_requests | Other_status [@@deriving enumerate]

let status_label group =
  "status_group", (match group with Too_many_requests -> "429" | Other_status -> "other")
;;

type result_of_visit =
  { transport : transport
  ; outcome : outcome
  ; refusal : status_group option
  }

let describe ({ visit; receipt } : Slot.live) =
  let transport =
    match visit.binding with
    | Http _ | Http_unobserved -> Http_model
    | Official_client -> Cli_model
  in
  let outcome : outcome =
    match visit.outcome with
    | Slot.Accepted -> Accepted
    | Semantic_rejected -> Rejected
    | Admission_rejected _ -> Not_admitted
    | Execution_failed cause ->
      if Failure.api_observation_is_output_limit cause then Output_limit else Failed
    | Cli_failed cause ->
      (match Failure.cli_failure_kind cause with
       | Held_until_reset -> Held
       | Domain_rejected -> Rejected
       | Client_unavailable | Client_failed -> Failed)
    | Slot.Unresolved -> Unresolved
  in
  (* A quota response can lose its status during classification. Conversely
     an error in a successful body can receive a synthetic status. Both
     the operator's diagnosis and usage read the generation receipt. *)
  let refusal =
    match transport, receipt with
    | Http_model, Some (Slot.Http_status status)
      when visit.generation_dispatched && outcome = Failed
           && not (Llm_provider.Http_client.is_success_status status) ->
      Some (if status = Httpun.Status.to_code `Too_many_requests
            then Too_many_requests else Other_status)
    | (Http_model | Cli_model), (None | Some (Slot.Http_status _ | Slot.Client_total _)) -> None
  in
  { transport; outcome; refusal }
;;

let http_refusal live = (describe live).refusal

let record ~on_dispatch labels ({ visit; receipt } as live : Slot.live) =
  let { transport; outcome; refusal } = describe live in
  let add measure n =
    let name, detail = counter measure in
    let labels = labels @ [ transport_label transport; outcome_label outcome; detail ] in
    Otel_metric_store.inc_counter (Keeper_metrics.to_string name)
      ~labels ~delta:(float_of_int n) ()
  in
  let dispatched coverage =
    add coverage 1;
    on_dispatch ();
    match refusal with
    | Some group ->
      let labels = labels @ [ snd (counter coverage); status_label group ] in
      Otel_metric_store.inc_counter Keeper_metrics.(to_string MemoryModelHttpRefusals) ~labels ()
    | None -> ()
  in
  match visit.generation_dispatched, transport, visit.usage, receipt with
  | false, _, _, _ -> add Not_dispatched 1
  | true, Cli_model, _, Some (Slot.Client_total { input; output }) ->
    dispatched Reported;
    add Input input;
    add Output output
  | true, Cli_model, _, (None | Some (Slot.Http_status _))
  | true, Http_model, None, _ -> dispatched Unreported
  | true, Http_model, Some usage, _ ->
    dispatched Reported;
    add Input usage.input_tokens;
    add Output usage.output_tokens;
    add Cache_read usage.cache_read_input_tokens;
    add Cache_creation usage.cache_creation_input_tokens
;;

(* The wait observer runs on the requesting fiber, possibly before any
   slot visit. Concurrent walks may queue on the very same endpoint. *)
let scope : operation Eio.Fiber.key = Eio.Fiber.create_key ()

let current_labels () =
  Option.fold ~none:[] ~some:labels (Eio.Fiber.get scope)
;;

let observe ?(on_dispatch = fun () -> ()) operation walk =
  let capture = Capture.create () in
  Fun.protect
    ~finally:(fun () ->
      Option.iter (List.iter (record ~on_dispatch (labels operation))) (Capture.live_observations capture))
    (fun () -> Eio.Fiber.with_binding scope operation (fun () -> Capture.with_capture capture walk))
;;

(* Copy a named family under the store lock and check each dimension
   against the producer labels outside it. Skip the unlabelled startup
   zero and any unrelated series. *)
let samples =
  let operations = List.map labels all_of_operation in
  let transports = List.map transport_label all_of_transport in
  let outcomes = List.map outcome_label all_of_outcome in
  let measures = List.map counter all_of_measure in
  let status_groups = List.map status_label all_of_status_group in
  let sent = List.map (fun m -> snd (counter m)) [ Reported; Unreported ] in
  let known name = function
    | [ lane; operation; transport; outcome; detail ] ->
      List.mem [ lane; operation ] operations && List.mem transport transports
      && List.mem outcome outcomes && List.mem (name, detail) measures
    | [ lane; operation; coverage; status ] ->
      name = Keeper_metrics.MemoryModelHttpRefusals && List.mem [ lane; operation ] operations
      && List.mem coverage sent && List.mem status status_groups
    | _ -> false
  in
  fun name ->
    let sample (m : Otel_metric_store.metric) =
      if m.metric_type = Otel_metric_store.Counter && Float.is_finite m.value && m.value >= 0.
         && known name m.labels
      then
        let fields = List.map (fun (key, value) -> key, `String value) m.labels in
        Some (`Assoc (fields @ [ "count", `Float m.value ]))
      else None
    in
    Otel_metric_store.snapshot_named (Keeper_metrics.to_string name)
    |> List.sort (fun (a : Otel_metric_store.metric) (b : Otel_metric_store.metric) ->
      Stdlib.compare a.labels b.labels)
    |> List.filter_map sample
;;

let health_json () =
  `Assoc
    [ "visits", `List (samples Keeper_metrics.MemoryModelVisits)
    ; "tokens", `List (samples Keeper_metrics.MemoryModelTokens)
    ; "http_refusals", `List (samples Keeper_metrics.MemoryModelHttpRefusals)
    ]
;;
