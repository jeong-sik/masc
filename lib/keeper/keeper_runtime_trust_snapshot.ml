open Keeper_meta_contract
open Keeper_runtime_trust_timeline

module Trust_core = Keeper_runtime_trust_snapshot_core

(** Short-lived cache for [snapshot_json]. The result is expensive to compute
    (tail-reads decision log, tool-call log, receipts, approval audit, and
    pending approvals) and is requested repeatedly by dashboard renders. The
    cache key includes runtime generation and last-turn timestamp so normal
    keeper progress invalidates it automatically. *)
module Snapshot_cache = struct
  type key =
    { base_path : string
    ; keeper_name : string
    ; last_turn_ts : float
    ; approval_queue_revision : int
    }

  (* [Hashtbl.Make] rather than the polymorphic table: [last_turn_ts] is a
     float, and the generic hash of a float is not the tool for a cache whose
     whole job is to notice that a keeper moved. Naming each field here is
     also what states that all five take part in the key -- with the generic
     table the compiler could see no field being read at all. *)
  module Key = struct
    type t = key

    let equal left right =
      String.equal left.base_path right.base_path
      && String.equal left.keeper_name right.keeper_name
      && Float.equal left.last_turn_ts right.last_turn_ts
      && Int.equal left.approval_queue_revision right.approval_queue_revision
    ;;

    (* [Float.equal] treats -0. and 0. as equal and NaN as equal to itself;
       [Hashtbl.hash] normalises both the same way, so equal keys hash alike. *)
    let hash key =
      Hashtbl.hash
        ( key.base_path
        , key.keeper_name
        , key.last_turn_ts
        , key.approval_queue_revision )
    ;;
  end

  module Table = Hashtbl.Make (Key)

  type entry =
    { value : Yojson.Safe.t
    ; expires_at : float
    }

  let tbl : entry Table.t = Table.create 64
  let mu = Stdlib.Mutex.create ()
  let ttl_sec = 0.5
  let max_size = 256

  let clear_expired ~now =
    let expired =
      Table.fold (fun k e acc -> if e.expires_at <= now then k :: acc else acc) tbl []
    in
    List.iter (Table.remove tbl) expired

  let get ~now key =
    Stdlib.Mutex.protect mu (fun () ->
        match Table.find_opt tbl key with
        | Some entry when entry.expires_at > now -> Some entry.value
        | _ -> None)

  let set ~now key value =
    Stdlib.Mutex.protect mu (fun () ->
        clear_expired ~now;
        if Table.length tbl >= max_size
        then (
          (* Cap memory: drop expired entries, and if still full clear the
             whole table rather than keeping stale entries. *)
          clear_expired ~now;
          if Table.length tbl >= max_size then Table.clear tbl);
        Table.replace tbl key { value; expires_at = now +. ttl_sec })
end

module Completion_contract_result = Keeper_completion_contract_result_label

(* The two journals do not advance together. A previous decision is
   still useful history when a more recent receipt asks for a review.
   Both the summary and timeline select the source before decoding it. *)
module Turn = struct
  module Receipt = Keeper_execution_receipt
  module Terminal = Keeper_turn_terminal

  module Row = struct
    let unique_member key = function
      | `Assoc fields ->
        let rec search = function
          | [] -> None
          | (name, value) :: rest ->
            if not (String.equal name key) then search rest
            else if List.mem_assoc key rest then None
            else Some value
        in
        search fields
      | _ -> None
    ;;

    let turn_number key json =
      match unique_member key json with
      | Some (`Int n) when n >= 0 -> Some n
      | _ -> None
    ;;

    let trace_id json =
      match unique_member "trace_id" json with
      | Some (`String id) when String.trim id <> "" -> Some id
      | _ -> None
    ;;
  end

  let decision_time json =
    match json_float_opt_member "ts_unix" json with
    | Some ts when Float.is_finite ts && ts > 0. -> Some ts
    | Some _ | None -> None
  ;;

  let receipt_time json =
    match Option.bind (json_string_opt_member "ended_at" json) Masc_domain.parse_iso8601_opt with
    | Some ts when ts > 0. -> Some ts
    | Some _ | None -> None
  ;;

  type stamp =
    { trace : string option
    ; number : int option
    ; at : float option
    }

  let decision_stamp json =
    { trace = Row.trace_id json
    ; number = Row.turn_number "turn_id" json
    ; at = decision_time json
    }
  ;;

  let receipt_stamp json =
    { trace = Row.trace_id json
    ; number = Row.turn_number "turn_count" json
    ; at = receipt_time json
    }
  ;;

  type order = Same_turn | Decision | Receipt | Unordered

  let compare_rows decision receipt =
    let by_time () =
      match decision.at, receipt.at with
      (* The receipt writer records whole seconds. A decision's fractional
         part cannot place it after a receipt in the same second. *)
      | Some a, Some b when Float.equal (Float.floor a) (Float.floor b) -> Unordered
      | Some a, Some b when a > b -> Decision
      | Some a, Some b when b > a -> Receipt
      | _ -> Unordered
    in
    match decision.trace, receipt.trace with
    | Some a, Some b when String.equal a b ->
      (match decision.number, receipt.number with
       | Some x, Some y ->
         if x = y then Same_turn else if x > y then Decision else Receipt
       | _ -> by_time ())
    | _ -> by_time ()
  ;;

  let from_decision json =
    Terminal.of_json (json_member "terminal_reason" json)
  ;;

  let from_receipt ~review json =
    let source = "execution_receipt" in
    Option.map
      (fun code ->
         match review with
         | Some reason ->
           Terminal.of_disposition ~source
             (Keeper_turn_disposition.Effect_review_required { reason; code })
         | None -> Terminal.of_code ~source code)
      (json_string_opt_member "terminal_reason_code" json)
  ;;

  let terminal_event json stamp (reason : Terminal.t) =
    Option.map
      (fun ts_unix ->
        timeline_event_json ?trace_id:stamp.trace ?keeper_turn_id:stamp.number
          ?task_id:(match json_string_opt_member "task_id" json with
            | Some _ as id -> id
            | None -> json_string_opt_member "current_task_id" json)
          ~goal_ids:(goal_ids_of_json json) ?next_human_action:reason.next_action
          ~ts_unix ~kind:"terminal_reason" ~title:"Terminal Reason"
          ~summary:reason.summary ~severity:(Terminal.severity_to_string reason.severity) ())
      stamp.at
  ;;

  let belongs_to_trace ~trace_id = function
    | `Assoc fields as json ->
      (match Row.trace_id json with
       | Some id -> String.equal id trace_id
       | None -> not (List.mem_assoc "trace_id" fields))
    | _ -> false
  ;;

  let select ~trace_id ~decision ~receipt =
    let decision = Option.bind decision (fun json ->
      if belongs_to_trace ~trace_id json then Some (json, decision_stamp json) else None)
    in
    let receipt = Option.bind receipt (fun row ->
      if belongs_to_trace ~trace_id row then Some (row, receipt_stamp row) else None)
    in
    let disposition = Option.bind receipt (fun (row, _) ->
      Receipt.receipt_operator_disposition row)
    in
    let decision, receipt, disposition =
      match decision, receipt with
      | Some (_, a), Some (_, b) ->
        (match compare_rows a b with
         | Same_turn -> decision, receipt, disposition
         | Decision -> decision, None, None
         | Receipt -> None, receipt, disposition
         | Unordered ->
           (* Legacy rows with no comparable identity or times cannot be
              joined. A recorded operator verdict stands on its own. *)
           if Option.is_some disposition then None, receipt, disposition
           else decision, None, None)
      | _ -> decision, receipt, disposition
    in
    let review = Option.bind disposition Receipt.effect_review_of_disposition in
    let receipt_terminal () =
      Option.bind receipt (fun (row, stamp) ->
        Option.map (fun reason -> row, stamp, reason) (from_receipt ~review row))
    in
    let terminal =
      match review, decision with
      | None, Some (json, stamp) ->
        (match from_decision json with
         | Some reason -> Some (json, stamp, reason)
         | None -> receipt_terminal ())
      | Some _, _ | None, None -> receipt_terminal ()
    in
    Option.map fst receipt, terminal
  ;;
end

(* The provider-runtime class keeps its blocker label in the typed payload
   instead of collapsing to a single "provider_error" literal. A class with no
   disposition of its own keeps its label in [Unknown]: replacing it with
   "unknown_error" made every such blocker look alike on the alert and in the
   operator broadcast (#25797). [Unknown] carries no typed authority; what it
   carries is the label a reader needs to see. *)
let disposition_of_runtime_blocker_class
      (blocker_class : Keeper_status_bridge.runtime_blocker_class)
  =
  let label = Keeper_status_bridge.runtime_blocker_class_to_string blocker_class in
  match blocker_class with
  | Keeper_status_bridge.Blocked_by_runtime_exhaustion ->
    Keeper_turn_disposition.Provider_error
      (Keeper_turn_terminal_code.Provider_runtime_error label)
  | Keeper_status_bridge.Blocked_by_unresolved_fiber ->
    Keeper_turn_disposition.Provider_error Keeper_turn_terminal_code.Fiber_unresolved
  | Keeper_status_bridge.Blocked_by_heartbeat_failures
  | Keeper_status_bridge.Blocked_by_turn_failures
  | Keeper_status_bridge.Blocked_by_provider_runtime_error
  | Keeper_status_bridge.Blocked_by_effect_review
  | Keeper_status_bridge.Blocked_by_turn_configuration_error
  | Keeper_status_bridge.Blocked_by_exception
  | Keeper_status_bridge.Blocked_by_operator_interrupt
  | Keeper_status_bridge.Blocked_by_sandbox_lane ->
    Keeper_turn_disposition.Unknown { raw_error = label }

let terminal_reason_of_runtime_blocker
      (blocker : Keeper_status_bridge.runtime_blocker_surface)
  =
  let disposition =
    match blocker.diagnostic with
    | Some (Keeper_status_bridge_blocker.Effect_review { reason; code; _ }) ->
      Keeper_turn_disposition.Effect_review_required { reason; code }
    | Some (Keeper_status_bridge_blocker.Provider_signature _) | None ->
      disposition_of_runtime_blocker_class blocker.blocker_class
  in
  Keeper_turn_terminal.of_disposition ~source:"runtime_blocker"
    ~summary:(Lazy.force blocker.summary) disposition

let selected_turn ~meta ~latest_decision ~latest_receipt =
  Turn.select ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
    ~decision:latest_decision ~receipt:latest_receipt
;;

let runtime_evidence ~meta ~runtime_blocker ~latest_decision ~latest_receipt =
  match runtime_blocker with
  | Some blocker -> None, Some (terminal_reason_of_runtime_blocker blocker)
  | None ->
    let receipt, terminal = selected_turn ~meta ~latest_decision ~latest_receipt in
    receipt, Option.map (fun (_, _, reason) -> reason) terminal
;;

let terminal_reason_timeline_event ~meta ~latest_decision ~latest_receipt =
  let _, terminal = selected_turn ~meta ~latest_decision ~latest_receipt in
  Option.bind terminal (fun (json, stamp, reason) -> Turn.terminal_event json stamp reason)
;;

(* Detailed snapshots carry the ordered rows for their timeline. The fleet
   summary carries unit and retains only the fields used by [pending_first]. *)
type 'entries pending_approval_projection =
  { entries : 'entries
  ; first : Yojson.Safe.t option
  ; count : int option
  ; state : Yojson.Safe.t
  ; error : Keeper_approval_queue_result.storage_error option
  }

let pending_projection ~entries = function
  | Ok (count, first) ->
    { entries; first; count = Some count
    ; state = Keeper_approval_queue_result.approval_queue_ready_state_json; error = None }
  | Error error ->
    { entries; first = None; count = None
    ; state = Keeper_approval_queue_result.approval_queue_unavailable_state_json error
    ; error = Some error }
;;

let pending_approval_projection_with_reader ~read_pending ~base_path ~keeper_name =
  let rows = Keeper_runtime_trust_timeline.pending_approval_json_with_reader
      ~read_pending ~base_path ~keeper_name in
  pending_projection ~entries:(Result.to_option rows)
    (Result.map (fun rows -> List.length rows, List.nth_opt rows 0) rows)
;;

let fleet_pending_reader ~base_path =
  let module Names = Set_util.StringMap in
  let capture () =
    Keeper_approval_queue.list_pending_entries_for_workspace ~base_path
    |> Result.map (fun entries ->
      (* The queue returns sequence then id order. Keeping the first entry
         when requested_at ties matches the detail view's stable sort. *)
      let add by_keeper (entry : Keeper_approval_queue_rules_types.pending_approval) =
        Names.update entry.keeper_name (function
          | None -> Some (1, entry)
          | Some (count, first) ->
            let first = if Float.compare entry.requested_at first.requested_at > 0
              then entry else first in
            Some (count + 1, first)) by_keeper
      in
      List.fold_left add Names.empty entries
      |> Names.map (fun (count, (first : Keeper_approval_queue_rules_types.pending_approval)) ->
        let row = `Assoc ["id", `String first.id; "tool_name", `String first.tool_name;
                          "task_id", Json_util.string_opt_to_json first.task_id] in
        pending_projection ~entries:() (Ok (count, Some row))))
  in
  let captured = Eio.Lazy.from_fun ~cancel:`Restart capture in
  let empty = pending_projection ~entries:() (Ok (0, None)) in
  fun ~keeper_name -> match Eio.Lazy.force captured with
    | Ok by_keeper -> Option.value ~default:empty (Names.find_opt keeper_name by_keeper)
    | Error error -> pending_projection ~entries:() (Error error)
;;

let approval_queue_attention_of_projection
      ~base_path
      (projection : _ pending_approval_projection)
  =
  match projection.count, projection.error with
  | Some count, None -> Keeper_status_bridge.Approval_queue_ready count
  | _, Some error -> Keeper_status_bridge.Approval_queue_unavailable error
  | None, None ->
    Keeper_status_bridge.Approval_queue_unavailable
      { path = Keeper_gate_path.pending ~base_path
      ; reason = "approval queue projection has no current state"
      }

(* A receipt writes both fields from one typed pair
   ([Keeper_execution_receipt.to_json_with_operator_disposition]), so the pair
   is parsed via [Keeper_execution_receipt.receipt_operator_disposition]. *)
let receipt_operator_disposition =
  Keeper_execution_receipt.receipt_operator_disposition

let approval_queue_state_of_projection
    (projection : _ pending_approval_projection) =
  match projection.count, projection.error with
  | Some count, None -> Trust_core.Approval_queue_available count
  | _, Some _ | None, None -> Trust_core.Approval_queue_unavailable
;;

let trust_model_of_observations ~pending_approval_projection
    ~(runtime_blocker : Keeper_status_bridge.runtime_blocker_surface option)
    ~latest_receipt ~latest_next_action
    ~(attention : Keeper_attention_reason.t option) =
  Trust_core.decide
    { approval_queue =
        approval_queue_state_of_projection pending_approval_projection
    ; runtime_blocker_class =
        Option.map
          (fun (blocker : Keeper_status_bridge.runtime_blocker_surface) ->
             blocker.blocker_class)
          runtime_blocker
    ; receipt_operator_disposition =
        Option.bind latest_receipt receipt_operator_disposition
    ; status_attention = attention
    ; terminal_next_human_action = latest_next_action
    }
;;

let trust_model_json_fields (model : Trust_core.t) =
  let operator_disposition, operator_disposition_reason =
    match model.receipt_operator_disposition with
    | Some (kind, reason) ->
      ( `String (Keeper_execution_receipt.operator_disposition_kind_to_string kind),
        `String (Keeper_execution_receipt.operator_disposition_reason_to_string reason) )
    | None -> `Null, `Null
  in
  [ "disposition", `String (Keeper_trust_disposition.to_wire model.disposition)
  ; "disposition_reason", `String (Trust_core.disposition_reason_to_wire model.disposition_reason)
  ; "operator_disposition", operator_disposition
  ; "operator_disposition_reason", operator_disposition_reason
  ; "needs_attention", `Bool model.needs_attention
  ; ( "attention_reason"
    , Json_util.string_opt_to_json
        (Option.map Trust_core.attention_reason_to_wire model.attention_reason) )
  ; "next_human_action", Json_util.string_opt_to_json model.next_human_action
  ]
;;

let unread_keeper_json ~disposition ~disposition_reason ~attention_reason
    ~next_human_action =
  `Assoc
    (trust_model_json_fields
       { Trust_core.disposition
       ; disposition_reason
       ; receipt_operator_disposition = None
       ; needs_attention = true
       ; attention_reason = Some attention_reason
       ; next_human_action = Some next_human_action
       })
;;

let decision_log_persistence_surface = "keeper_runtime_trust_decision_log"

let report_decision_log_read_drop ~reason ~path ~detail =

  let reason_wire = Read_drop_reason.to_wire reason in
  Safe_ops.report_persistence_read_drop
    ~on_drop:(fun () ->
      Otel_metric_store.inc_counter Otel_metric_store.metric_persistence_read_drops
        ~labels:[("surface", decision_log_persistence_surface); ("reason", reason_wire)]
        ())
    ~surface:decision_log_persistence_surface
    ~reason
    ~path
    ~detail

(* The newest object row in the tail of the Keeper's decision record, read
   from the file. This is the read of the kept row
   ([Keeper_row_facts.newest_decision]): it fails rather than answer [None]
   for a file it could not read. *)
let latest_decision_result ~(config : Workspace.config) ~(keeper_name : string) :
    (Yojson.Safe.t option, Keeper_memory_recall_exn_class.t) result =
  let path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  match
    Keeper_memory_recall.read_tail_of_file
      path
      ~max_bytes:Keeper_row_facts.decision_window_bytes
      ~max_lines:Keeper_row_facts.decision_window_lines
  with
  | Error exn_class -> Error exn_class
  | Ok Keeper_memory_recall.No_file -> Ok None
  | Ok (Keeper_memory_recall.Tail { lines; completion; from_file_start = _ }) ->
    Ok
      (lines
       |> List.rev
       (* [List.rev] puts the newest row first, so index 0 is the file's last
          line. The decision log is append-only and this read is not
          synchronised with the writer, so that one line can be mid-write.
          When the reader reports the tail as unterminated, its parse failure
          is an in-flight append rather than corruption: [find_map] falls
          through to the previous complete row and the next read sees it
          whole. Position alone is not enough — a genuinely malformed last
          line is newline-terminated and must keep [entry_load_error]. *)
       |> List.mapi (fun index line -> index, line)
       |> List.find_map (fun (index, line) ->
         match Keeper_row_facts.decision_line line with
         | Keeper_row_facts.Decision_row json -> Some json
         | Keeper_row_facts.Not_json detail ->
           let reason =
             match index, completion with
             | 0, Keeper_memory_recall.Partial_last_line -> Read_drop_reason.Tail_partial_write
             | 0, Keeper_memory_recall.Complete
             | _, Keeper_memory_recall.Partial_last_line
             | _, Keeper_memory_recall.Complete -> Read_drop_reason.Entry_load_error
           in
           report_decision_log_read_drop ~reason ~path ~detail;
           None
         | Keeper_row_facts.Not_an_object ->
           report_decision_log_read_drop
             ~reason:Read_drop_reason.Invalid_payload
             ~path
             ~detail:"decision log row is not a JSON object";
           None))

(* In the process that writes the record the row comes from memory once it
   was read, and the record's writer moves it. A row passed over is reported
   when the file is read, so once for a kept row. *)
let latest_decision_json ~(config : Workspace.config) ~(keeper_name : string) :
    Yojson.Safe.t option =
  let path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  match
    Keeper_row_facts.newest_decision ~path ~read:(fun () ->
      latest_decision_result ~config ~keeper_name)
  with
  | Fact_cell.Held row | Fact_cell.Read_and_kept row | Fact_cell.Read_not_kept row -> row
  | Fact_cell.Read_failed exn_class ->
    Keeper_memory_recall.record_memory_recall_read_error
      ~site:"keeper_runtime_trust_decisions"
      path
      exn_class;
    None


let latest_turn_id ~(registry_entry : Keeper_registry.registry_entry option)
    ~(latest_decision : Yojson.Safe.t option)
    ~(latest_tool_call : Yojson.Safe.t option)
    ~(latest_receipt : Yojson.Safe.t option) =
  match Option.bind latest_decision (json_int_opt_member "turn_id") with
  | Some _ as turn_id -> turn_id
  | None ->
      (match Option.bind latest_tool_call (json_int_opt_member "keeper_turn_id") with
       | Some _ as turn_id -> turn_id
       | None ->
           (match Option.bind latest_receipt (json_int_opt_member "turn_count") with
            | Some _ as turn_id -> turn_id
            | None -> (
                match registry_entry with
                | Some { current_turn_observation = Some turn; _ } -> Some turn.turn_id
                | Some { last_completed_turn = Some turn; _ } -> Some turn.ct_turn_id
                | _ -> None)))

let latest_receipt_json ~(config : Workspace.config) ~(keeper_name : string) =
  Keeper_execution_receipt.latest_json config keeper_name

let selected_model_of_latest_decision latest_decision =
  Option.bind latest_decision (fun decision ->
      match
        decision |> json_member "telemetry"
        |> json_string_opt_member "selected_model"
      with
      | Some _ as value -> value
      | None -> json_string_opt_member "selected_model" decision)

let selected_model_of_latest_decision_or_receipt latest_decision latest_receipt
    =
  match selected_model_of_latest_decision latest_decision with
  | Some _ as value -> value
  | None ->
      Option.bind latest_receipt (fun receipt ->
          receipt |> json_member "runtime"
          |> json_string_opt_member "selected_model")

let pending_first_json = function
  | Some first ->
      let tool_name = json_string_opt_member "tool_name" first in
      let approval_id = json_string_opt_member "id" first in
      let task_id = json_string_opt_member "task_id" first in
      let blocker_class = None in
      `Assoc
        [
          ("id", Json_util.string_opt_to_json approval_id);
          ("tool_name", Json_util.string_opt_to_json tool_name);
          ("task_id", Json_util.string_opt_to_json task_id);
          ("blocker_class", Json_util.string_opt_to_json blocker_class);
        ]
  | None -> `Null

let approval_state_json ~pending_approval_projection
    ~latest_approval_audit =
  let latest_rule_match =
    Option.bind latest_approval_audit (fun json ->
        match json_member "rule_match" json with
        | `Assoc _ as rule_match -> Some rule_match
        | _ -> None)
  in
  let latest_event_kind =
    Option.bind latest_approval_audit (json_string_opt_member "event")
  in
  let decision_source =
    Option.bind latest_approval_audit (json_string_opt_member "decision_source")
  in
  let state =
    match pending_approval_projection.count with
    | None -> "unavailable"
    | Some pending_approval_count when pending_approval_count > 0 -> "pending"
    | Some _ -> (
        match latest_event_kind with
        | Some "resolved" -> "resolved"
        | Some "gate_allowed" -> "allowed"
        | Some _ -> "observed"
        | None -> "idle")
  in
  `Assoc
    [
      ("state", `String state);
      ( "queue_state",
        pending_approval_projection.state );
      ( "pending_count",
        match pending_approval_projection.count with
        | Some count -> `Int count
        | None -> `Null );
      ("decision_source", Json_util.string_opt_to_json decision_source);
      ("latest_event_kind", Json_util.string_opt_to_json latest_event_kind);
      ( "latest_event_at",
        match Option.bind latest_approval_audit (json_float_opt_member "ts") with
        | Some ts -> `String (Masc_domain.iso8601_of_unix_seconds ts)
        | None -> `Null );
      ( "rule_id",
        match latest_rule_match with
        | Some json -> json |> json_string_opt_member "rule_id" |> Json_util.string_opt_to_json
        | None -> `Null );
      ("pending_first", pending_first_json pending_approval_projection.first);
    ]

let approval_queue_unavailable_timeline_event ~observed_at_unix
    pending_approval_projection =
  match pending_approval_projection.error with
  | None -> None
  | Some (error : Keeper_approval_queue_result.storage_error) ->
      let ts_unix = observed_at_unix in
      Some
        (`Assoc
          [
            ("ts", `String (Masc_domain.iso8601_of_unix_seconds ts_unix));
            ("ts_unix", `Float ts_unix);
            ("kind", `String "approval_queue_unavailable");
            ( "title",
              `String
                Keeper_approval_queue_result.approval_queue_unavailable_title );
            ( "summary",
              `String
                (Printf.sprintf "%s: %s" error.path error.reason) );
            ( "severity",
              `String
                Keeper_approval_queue_result.approval_queue_unavailable_severity );
            ("task_id", `Null);
            ("goal_ids", `List []);
            ("next_human_action", `String "runtime reset required");
            ("observation_only", `Bool false);
          ])

let execution_summary_json ~(meta : Keeper_meta_contract.keeper_meta) ~latest_receipt =
  let sandbox_kind =
    match latest_receipt with
    | Some receipt ->
        receipt |> json_member "sandbox"
        |> json_string_opt_member "kind"
    | None -> Some (Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile)
  in
  let network_mode =
    match latest_receipt with
    | Some receipt ->
        receipt |> json_member "sandbox"
        |> json_string_opt_member "network_mode"
    | None -> Some (Keeper_types_profile_sandbox.network_mode_to_string meta.network_mode)
  in
  let sandbox_root =
    match latest_receipt with
    | Some receipt ->
        receipt |> json_member "sandbox"
        |> json_string_opt_member "sandbox_root"
    | None -> None
  in
  let completion_contract_result =
    Option.bind latest_receipt (json_string_opt_member "completion_contract_result")
  in
  let completion_contract_result_raw =
    match completion_contract_result with
    | Some value when value <> "" -> Some value
    | Some _ | None -> None
  in
  let typed_completion_contract_result =
    Option.bind completion_contract_result Completion_contract_result.of_string
  in
  let runtime_json =
    match latest_receipt with
    | Some receipt -> json_member "runtime" receipt
    | None -> `Null
  in
  let runtime_attempt_count =
    match runtime_json with
    | `Null -> None
    | json -> json_int_opt_member "attempt_count" json
  in
  let runtime_fallback_applied =
    match runtime_json with
    | `Null -> None
    | json -> json_bool_opt_member "fallback_applied" json
  in
  let runtime_outcome =
    match runtime_json with
    | `Null -> None
    | json -> json_string_opt_member "outcome" json
  in
  let runtime_selected_model =
    match runtime_json with
    | `Null -> None
    | json -> json_string_opt_member "selected_model" json
  in
  let completion_observation_summary =
    match typed_completion_contract_result with
    | Some result -> Completion_contract_result.to_string result
    | None ->
        (match completion_contract_result_raw with
         | Some raw -> "unknown_completion_contract_result:" ^ raw
         | None -> "not_observed")
  in
  `Assoc
    [
      ("completion_contract_result", Json_util.string_opt_to_json completion_contract_result);
      ( "runtime_lane_observation",
        match latest_receipt with
        | None -> `Null
        | Some receipt ->
            Keeper_execution_receipt.runtime_lane_observation_of_receipt_json receipt
            |> Keeper_execution_receipt.runtime_lane_observation_to_yojson );
      ( "provider_attempt_count",
        match runtime_attempt_count with
        | Some value -> `Int value
        | None -> `Null );
      ( "provider_fallback_applied",
        match runtime_fallback_applied with
        | Some value -> `Bool value
        | None -> `Null );
      ( "provider_selected_model",
        Json_util.string_opt_to_json runtime_selected_model );
      ( "runtime_outcome",
        Json_util.string_opt_to_json runtime_outcome );
      ( "sandbox_summary",
        match (sandbox_kind, network_mode) with
        | Some kind, Some mode -> `String (Printf.sprintf "%s / %s" kind mode)
        | Some kind, None -> `String kind
        | None, Some mode -> `String mode
        | None, None -> `Null );
      ("sandbox_root", Json_util.string_opt_to_json sandbox_root);
      ("completion_observation_summary", `String completion_observation_summary);
      ( "latest_receipt_at",
        Json_util.string_opt_to_json (Option.bind latest_receipt (json_string_opt_member "ended_at")) );
    ]

let blocker_surface =
  Option.map
    (fun (blocker : Keeper_status_bridge.runtime_blocker_observation) ->
       blocker.surface)

(* The registry recorded when the failure behind an active blocker happened,
   so the event carries that time and is ordered among the other events by
   it. A blocker whose time the registry does not hold is only observed now,
   so it stays an observation dated now. *)
let runtime_blocker_timeline_event ~observed_at_unix ~meta ~next_human_action
    (runtime_blocker : Keeper_status_bridge.runtime_blocker_observation option) =
  Option.bind runtime_blocker
    (fun (blocker : Keeper_status_bridge.runtime_blocker_observation) ->
       let ts_unix, observation_only =
         match blocker.failed_at_unix with
         | Some failed_at_unix -> failed_at_unix, false
         | None -> observed_at_unix, true
       in
       blocker_timeline_event ~ts_unix ~observed_at_unix
         ~runtime_blocker:(Some blocker.surface)
         ?task_id:(Keeper_runtime_contract.current_task_id_opt meta)
         ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
         ~next_human_action ~observation_only ())

(* The cause of the state the snapshot reports. An active runtime blocker is
   that cause, by the same rule [runtime_evidence] applies to the
   terminal reason; a success recorded before it does not explain an Alert.
   Without a blocker it is the newest event. *)
let latest_causal_event_of ~blocker_event timeline =
  match blocker_event with
  | Some event -> event
  | None -> latest_causal_from_timeline timeline

let latest_causal_event_summary ~observed_at_unix ~meta ~latest_decision
    ~latest_receipt ~latest_tool_call ~latest_approval_audit
    ~runtime_blocker ~next_human_action =
  let blocker_event =
    runtime_blocker_timeline_event ~observed_at_unix ~meta ~next_human_action
      runtime_blocker
  in
  [
    terminal_reason_timeline_event ~meta ~latest_decision ~latest_receipt;
    Option.bind latest_receipt receipt_timeline_event;
    Option.bind latest_tool_call tool_call_timeline_event;
    Option.bind latest_approval_audit approval_event_timeline_event;
  ]
  |> List.filter_map Fun.id
  |> sort_timeline_events
  |> fun events -> latest_causal_event_of ~blocker_event (`List events)

let approval_audit_rows_or_fail = function
  | Ok rows -> rows
  | Error error ->
    failwith
      ("approval audit unavailable: "
       ^ Keeper_approval.Audit.read_error_to_string error)
;;

type 'entries raw_observations =
  { latest_decision : Yojson.Safe.t option
  ; latest_tool_call : Yojson.Safe.t option
  ; latest_receipt : Yojson.Safe.t option
  ; latest_approval_audit : Yojson.Safe.t option
  ; pending_approval_projection : 'entries pending_approval_projection
  ; runtime_blocker : Keeper_status_bridge.runtime_blocker_observation option
  ; attention : Keeper_attention_reason.t option
  ; observed_at_unix : float
  }

type raw_snapshot =
  { observations : Yojson.Safe.t list option raw_observations
  ; registry_entry : Keeper_registry.registry_entry option
  ; runtime_contract : Yojson.Safe.t
  ; recent_tool_call_rows :
      (Yojson.Safe.t list, Keeper_tool_call_log.index_error) result
  ; recent_approval_audit_rows : Yojson.Safe.t list
  ; recent_transition_rows : Yojson.Safe.t list
  }

let collect_raw_observations ~read_pending ~read_approval_audit
    ~(config : Workspace.config) ~(meta : keeper_meta) =
  let latest_decision = latest_decision_json ~config ~keeper_name:meta.name in
  let latest_tool_call = latest_tool_call_json ~keeper_name:meta.name in
  let latest_receipt = latest_receipt_json ~config ~keeper_name:meta.name in
  let recent_approval_audit_rows =
    read_approval_audit meta.name
    |> approval_audit_rows_or_fail
  in
  let latest_approval_audit =
    match recent_approval_audit_rows with
    | json :: _ -> Some json
    | [] -> None
  in
  let pending_approval_projection = read_pending ~keeper_name:meta.name in
  let runtime_blocker = Keeper_status_bridge.runtime_blocker_observation_opt config meta in
  let attention =
    Keeper_status_bridge.attention_of_surface_reading
      ~disposition:(Option.bind latest_receipt receipt_operator_disposition)
      ~keepalive_running:(Keeper_status_bridge.runtime_keepalive_running config meta)
      ~meta
      (Keeper_status_bridge.effective_fault_surface
         config
         meta
         (blocker_surface runtime_blocker))
      (approval_queue_attention_of_projection
         ~base_path:config.base_path
         pending_approval_projection)
  in
  let observed_at_unix = Time_compat.now () in
  ( { latest_decision
    ; latest_tool_call
    ; latest_receipt
    ; latest_approval_audit
    ; pending_approval_projection
    ; runtime_blocker
    ; attention
    ; observed_at_unix
    }
  , recent_approval_audit_rows )
;;

let summary_json_of_raw ~(meta : keeper_meta) (raw : _ raw_observations) =
  let latest_receipt_for_runtime_state, latest_terminal_reason =
    runtime_evidence ~meta ~runtime_blocker:(blocker_surface raw.runtime_blocker)
      ~latest_decision:raw.latest_decision ~latest_receipt:raw.latest_receipt
  in
  let latest_terminal_reason_json =
    latest_terminal_reason
    |> Option.map Keeper_turn_terminal.to_json
    |> Option.value ~default:`Null
  in
  let latest_next_action =
    Option.bind latest_terminal_reason (fun reason -> reason.next_action)
  in
  let trust_model =
    trust_model_of_observations
      ~pending_approval_projection:raw.pending_approval_projection
      ~runtime_blocker:(blocker_surface raw.runtime_blocker)
      ~latest_receipt:latest_receipt_for_runtime_state
      ~latest_next_action ~attention:raw.attention
  in
  let execution_summary =
    execution_summary_json ~meta ~latest_receipt:raw.latest_receipt
  in
  let approval_state =
    approval_state_json
      ~pending_approval_projection:raw.pending_approval_projection
      ~latest_approval_audit:raw.latest_approval_audit
  in
  let latest_causal_event =
    match
      approval_queue_unavailable_timeline_event
        ~observed_at_unix:raw.observed_at_unix
        raw.pending_approval_projection
    with
    | Some event -> event
    | None ->
        latest_causal_event_summary ~observed_at_unix:raw.observed_at_unix
          ~meta ~latest_decision:raw.latest_decision
          ~latest_receipt:raw.latest_receipt
          ~latest_tool_call:raw.latest_tool_call
          ~latest_approval_audit:raw.latest_approval_audit
          ~runtime_blocker:raw.runtime_blocker
          ~next_human_action:trust_model.next_human_action
  in
  `Assoc
    (trust_model_json_fields trust_model
     @ [ ("approval_queue_state", raw.pending_approval_projection.state)
       ; ("approval", approval_state)
       ; ("execution", execution_summary)
       ; ("latest_terminal_reason", latest_terminal_reason_json)
       ; ("latest_next_action", Json_util.string_opt_to_json latest_next_action)
       ; ("latest_causal_event", latest_causal_event)
       ])

let effective_meta_for_trust
    ~(profile_snapshot : Keeper_types_profile.keeper_profile_snapshot option)
    ~(config : Workspace.config)
    (meta : keeper_meta)
  =
  match profile_snapshot with
  | Some snapshot ->
    (match Keeper_types_profile.snapshot_profile_defaults snapshot meta.name with
     | Ok defaults ->
       (match Keeper_meta_contract.effective_meta_of_profile_defaults defaults meta with
        | Ok effective -> effective
        | Error _ -> meta)
     | Error _ -> meta)
  | None ->
    (match Keeper_meta_contract.effective_meta_result ~base_path:config.base_path meta with
     | Ok effective -> effective
     | Error _ -> meta)
;;

let summary_observation_inner ~read_pending ~read_approval_audit ~profile_snapshot ~(config : Workspace.config) ~(meta : keeper_meta) =
  let meta = effective_meta_for_trust ~profile_snapshot ~config meta in
  let raw, _ = collect_raw_observations ~read_pending ~read_approval_audit ~config ~meta in
  let completeness = match raw.pending_approval_projection.error with
    | None -> Dashboard_projection_read.Complete
    | Some error -> Partial (Keeper_approval_queue_result.storage_error_to_string error) in
  {Dashboard_projection_read.json = summary_json_of_raw ~meta raw;
   next_deadline_unix = None; completeness}
;;

let read_approval_audit (config : Workspace.config) ~n keeper_name =
  Keeper_approval.Audit.read_recent ~base_path:config.base_path ~keeper_name ~n ()
;;

let summary_observation ~(config : Workspace.config) ~meta =
  let read_pending = pending_approval_projection_with_reader ~base_path:config.base_path
      ~read_pending:Keeper_approval_queue.list_pending_dashboard_json_for_workspace in
  summary_observation_inner ~read_pending ~read_approval_audit:(read_approval_audit config ~n:1)
    ~profile_snapshot:None ~config ~meta
;;

let fleet_readers ~read_policy ~profile_snapshot ~(config : Workspace.config) =
  let read_pending = fleet_pending_reader ~base_path:config.base_path in
  let read_audit = match read_policy with
    | Dashboard_projection_read.Current ->
      let audit = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        Keeper_approval.Audit.latest_rows_by_keeper ~base_path:config.base_path) in
      (fun name -> (Eio.Lazy.force audit) name)
    | Reuse -> read_approval_audit config ~n:1
  in
  let attention ~keeper_name =
    approval_queue_attention_of_projection ~base_path:config.base_path (read_pending ~keeper_name)
  in
  summary_observation_inner ~read_pending ~read_approval_audit:read_audit
    ~profile_snapshot:(Some profile_snapshot) ~config, attention
;;

let summary_json ~config ~meta = (summary_observation ~config ~meta).json
;;

let causal_timeline_json ~observed_at_unix ~recent_tool_call_rows
    ~recent_approval_audit_rows ~recent_transition_rows ~meta
    ~latest_decision ~latest_receipt ~latest_tool_call
    ~latest_approval_audit ~runtime_blocker ~next_human_action
    ~pending_approval_projection =
  let tool_events =
    List.filter_map tool_call_timeline_event recent_tool_call_rows
  in
  let approval_events =
    List.filter_map approval_event_timeline_event recent_approval_audit_rows
  in
  let transition_events =
    List.filter_map transition_timeline_event recent_transition_rows
  in
  let receipt_events =
    (match latest_receipt with
     | Some receipt -> [ receipt_timeline_event receipt ]
     | None -> [])
    |> List.filter_map Fun.id
  in
  let terminal_reason_events =
    [ terminal_reason_timeline_event ~meta ~latest_decision ~latest_receipt ]
    |> List.filter_map Fun.id
  in
  let blocker_events =
    runtime_blocker_timeline_event ~observed_at_unix ~meta ~next_human_action
      runtime_blocker
    |> Option.to_list
  in
  let latest_tool_call_event =
    match latest_tool_call with
    | Some json -> tool_call_timeline_event json
    | None -> None
  in
  let latest_approval_event =
    match latest_approval_audit with
    | Some json -> approval_event_timeline_event json
    | None -> None
  in
  let dedupe_key json =
    let kind = json_string_opt_member "kind" json |> Option.value ~default:"" in
    let ts = json_string_opt_member "ts" json |> Option.value ~default:"" in
    let title = json_string_opt_member "title" json |> Option.value ~default:"" in
    kind ^ "|" ^ ts ^ "|" ^ title
  in
  let dedupe acc item =
    let key = dedupe_key item in
    if List.exists (fun existing -> String.equal key (dedupe_key existing)) acc
    then acc
    else item :: acc
  in
  let live_pending_events =
    match pending_approval_projection.entries with
    | Some entries ->
        List.filter_map live_pending_approval_timeline_event entries
    | None -> []
  in
  let approval_queue_state_events =
    List.filter_map Fun.id
      [
        approval_queue_unavailable_timeline_event ~observed_at_unix
          pending_approval_projection;
      ]
  in
  tool_events @ approval_events @ transition_events @ terminal_reason_events
  @ receipt_events @ blocker_events @ live_pending_events
  @ approval_queue_state_events
  @ (List.filter_map Fun.id [ latest_tool_call_event; latest_approval_event ])
  |> List.fold_left dedupe []
  |> sort_timeline_events
  |> take 12
  |> fun items -> `List items

let collect_raw_snapshot_with_pending_reader
    ~(read_pending :
       base_path:string ->
       (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result)
    ~(config : Workspace.config) ~(meta : keeper_meta) =
  let registry_entry =
    Keeper_registry.get ~base_path:config.base_path meta.name
  in
  let runtime_contract =
    Keeper_runtime_contract.runtime_observability_contract_json meta
  in
  let recent_tool_call_rows =
    Keeper_tool_call_log.read_recent ~keeper_name:meta.name ~n:6 ()
  in
  let recent_transition_rows =
    match
      Keeper_transition_audit.recent_transitions_json
        ~keeper_name:meta.name ~limit:6
    with
    | `List items -> items
    | _ -> []
  in
  let observations, recent_approval_audit_rows =
    collect_raw_observations
      ~read_pending:(pending_approval_projection_with_reader ~read_pending ~base_path:config.base_path)
      ~read_approval_audit:(read_approval_audit config ~n:8) ~config ~meta
  in
  { observations
  ; registry_entry
  ; runtime_contract
  ; recent_tool_call_rows
  ; recent_approval_audit_rows
  ; recent_transition_rows
  }
;;

let snapshot_json_of_raw ~(meta : keeper_meta) (raw : raw_snapshot) =
  let observations = raw.observations in
  let latest_receipt_for_runtime_state, latest_terminal_reason =
    runtime_evidence ~meta ~runtime_blocker:(blocker_surface observations.runtime_blocker)
      ~latest_decision:observations.latest_decision ~latest_receipt:observations.latest_receipt
  in
  let latest_terminal_reason_json =
    latest_terminal_reason
    |> Option.map Keeper_turn_terminal.to_json
    |> Option.value ~default:`Null
  in
  let latest_next_action =
    Option.bind latest_terminal_reason (fun reason -> reason.next_action)
  in
  let selected_model =
    selected_model_of_latest_decision_or_receipt observations.latest_decision
      observations.latest_receipt
  in
  let runtime_phase =
    match raw.registry_entry with
    | Some entry -> `String (Keeper_state_machine.phase_to_string entry.phase)
    | None -> `Null
  in
  let trust_model =
    trust_model_of_observations
      ~pending_approval_projection:observations.pending_approval_projection
      ~runtime_blocker:(blocker_surface observations.runtime_blocker)
      ~latest_receipt:latest_receipt_for_runtime_state ~latest_next_action
      ~attention:observations.attention
  in
  let approval_state =
    approval_state_json
      ~pending_approval_projection:observations.pending_approval_projection
      ~latest_approval_audit:observations.latest_approval_audit
  in
  let execution_summary =
    execution_summary_json ~meta ~latest_receipt:observations.latest_receipt
  in
  (* An unreadable tool-call index leaves the timeline without tool events
     and says so in [recent_tool_calls_unavailable] below; before, the same
     failure was an empty row list and the timeline read as "no tool calls"
     (audit F397). *)
  let recent_tool_call_rows, recent_tool_calls_unavailable =
    match raw.recent_tool_call_rows with
    | Ok rows -> rows, `Null
    | Error (Keeper_tool_call_log.Index_unavailable detail) -> [], `String detail
  in
  let causal_timeline =
    causal_timeline_json
      ~observed_at_unix:observations.observed_at_unix
      ~recent_tool_call_rows
      ~recent_approval_audit_rows:raw.recent_approval_audit_rows
      ~recent_transition_rows:raw.recent_transition_rows ~meta
      ~latest_decision:observations.latest_decision
      ~latest_receipt:observations.latest_receipt
      ~latest_tool_call:observations.latest_tool_call
      ~latest_approval_audit:observations.latest_approval_audit
      ~runtime_blocker:observations.runtime_blocker
      ~next_human_action:trust_model.next_human_action
      ~pending_approval_projection:observations.pending_approval_projection
  in
  let latest_causal_event =
    latest_causal_event_of
      ~blocker_event:
        (runtime_blocker_timeline_event
           ~observed_at_unix:observations.observed_at_unix ~meta
           ~next_human_action:trust_model.next_human_action
           observations.runtime_blocker)
      causal_timeline
  in
  `Assoc
    ([ ("trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id))
     ; ( "turn_id"
       , match
           latest_turn_id ~registry_entry:raw.registry_entry
             ~latest_decision:observations.latest_decision
             ~latest_tool_call:observations.latest_tool_call
             ~latest_receipt:observations.latest_receipt
         with
         | Some turn_id -> `Int turn_id
         | None -> `Null )
     ; ("phase", runtime_phase)
     ; ( "current_task_id"
       , Json_util.string_opt_to_json
           (Keeper_runtime_contract.current_task_id_opt meta) )
     ; ("active_model", Json_util.string_opt_to_json selected_model)
     ; ("runtime_contract", raw.runtime_contract)
     ; ( "runtime_blockers"
       , `Assoc
           (Keeper_status_bridge.runtime_blocker_fields_json_of_surface
              (blocker_surface observations.runtime_blocker)) )
     ; ("recent_tool_calls_unavailable", recent_tool_calls_unavailable)
     ]
     @ trust_model_json_fields trust_model
     @ [ ("approval_queue_state", observations.pending_approval_projection.state)
       ; ("approval", approval_state)
       ; ("execution", execution_summary)
       ; ("latest_terminal_reason", latest_terminal_reason_json)
       ; ("latest_next_action", Json_util.string_opt_to_json latest_next_action)
       ; ( "pending_approval_count"
         , match observations.pending_approval_projection.count with
           | Some count -> `Int count
           | None -> `Null )
       ; ( "pending_approvals"
         , match observations.pending_approval_projection.entries with
           | Some entries -> `List entries
           | None -> `Null )
       ; ( "latest_decision"
         , Option.value ~default:`Null observations.latest_decision )
       ; ( "latest_tool_call"
         , Option.value ~default:`Null observations.latest_tool_call )
       ; ( "latest_receipt"
         , Option.value ~default:`Null observations.latest_receipt )
       ; ("latest_causal_event", latest_causal_event)
       ; ("causal_timeline", causal_timeline)
       ; ( "last_event_bus_correlation"
         , match raw.registry_entry with
           | Some entry ->
               Json_util.string_opt_to_json entry.last_event_bus_correlation
           | None -> `Null )
       ])
;;

let snapshot_json_inner_with_pending_reader
    ~(read_pending :
       base_path:string ->
       (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result)
    ~(config : Workspace.config) ~(meta : keeper_meta) =
  let meta = effective_meta_for_trust ~profile_snapshot:None ~config meta in
  collect_raw_snapshot_with_pending_reader ~read_pending ~config ~meta
  |> snapshot_json_of_raw ~meta
;;

let snapshot_json_inner ~(config : Workspace.config) ~(meta : keeper_meta) =
  snapshot_json_inner_with_pending_reader
    ~read_pending:
      Keeper_approval_queue.list_pending_dashboard_json_for_workspace
    ~config ~meta

let snapshot_json ~(config : Workspace.config) ~(meta : keeper_meta) =
  let cache_key =
    { Snapshot_cache.base_path = config.base_path
    ; keeper_name = meta.name
    ; last_turn_ts = meta.runtime.usage.last_turn_ts
    ; approval_queue_revision =
        Keeper_approval_queue.store_revision_for_workspace
          ~base_path:config.base_path
    }
  in
  let now = Time_compat.now () in
  match Snapshot_cache.get ~now cache_key with
  | Some value -> value
  | None ->
      let value = snapshot_json_inner ~config ~meta in
      Snapshot_cache.set ~now cache_key value;
      value

module For_testing = struct
  let snapshot_json_inner_with_pending_reader =
    snapshot_json_inner_with_pending_reader
end
