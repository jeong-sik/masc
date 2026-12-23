open Keeper_runtime_trust_timeline
module Receipt = Keeper_execution_receipt
module Terminal = Keeper_turn_terminal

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

(* The newest turn in the tail of the Keeper's mixed decision record, read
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
         | Keeper_row_facts.Other_event -> None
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
;;

type issue =
  | Invalid_receipt_disposition
  | Invalid_decision_terminal
  | Conflicting_effect_review

let issue_to_wire = function
  | Invalid_receipt_disposition -> "invalid_receipt_disposition"
  | Invalid_decision_terminal -> "invalid_decision_terminal"
  | Conflicting_effect_review -> "conflicting_effect_review"
;;

let effect_review (terminal : Terminal.t) =
  match terminal.disposition with
  | Effect_review_required { reason; _ } -> Some reason
  | Success | Checkpoint | External_cancel | Input_required | Runtime_attempts_exhausted
  | Provider_error _ | Unknown _ -> None
;;

let next_action ~disposition ~(terminal : Terminal.t option) =
  match Option.bind disposition Receipt.effect_review_of_disposition with
  | Some _ -> Some Keeper_turn_disposition.effect_review_action
  | None -> Option.bind terminal (fun reason -> reason.next_action)
;;

type t =
  { decision : Yojson.Safe.t option
  ; receipt : Keeper_execution_receipt.observed_row option
  ; disposition :
      (Keeper_execution_receipt.operator_disposition_kind
       * Keeper_execution_receipt.operator_disposition_reason) option
  ; turn_id : int option
  ; selected_model : string option
  ; issue : issue option
  ; terminal : Keeper_turn_terminal.t option
  ; next_action : string option
  ; terminal_event : Yojson.Safe.t option
  }

type stamp =
  { trace : string option
  ; number : int option
  ; at : float option
  }

let decision_stamp json =
  { trace = Keeper_row_facts.trace_id json
  ; number = Keeper_row_facts.turn_number "turn_id" json
  ; at = decision_time json
  }
;;

let receipt_stamp json =
  { trace = Keeper_row_facts.trace_id json
  ; number = Keeper_row_facts.turn_number "turn_count" json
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

(* A legacy row may omit a verdict. An explicit but unreadable one is
   evidence of a failed read, including duplicate fields. *)
let from_decision json =
  let key = "terminal_reason" in
  match Keeper_row_facts.unique_member key json with
  | Some `Null -> Ok None
  | Some value ->
    (match Terminal.of_json value with
     | Some terminal -> Ok (Some terminal)
     | None -> Error Invalid_decision_terminal)
  | None ->
    match json with
    | `Assoc fields when List.mem_assoc key fields -> Error Invalid_decision_terminal
    | _ -> Ok None
;;

let receipt_issue (row : Receipt.observed_row) =
  match row.json with
  | `Assoc fields when List.mem_assoc "operator_disposition" fields
                       || List.mem_assoc "operator_disposition_reason" fields ->
    Some Invalid_receipt_disposition
  | _ -> None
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

let decision_model json =
  match json_string_opt_member "selected_model" (json_member "telemetry" json) with
  | Some _ as value -> value
  | None -> json_string_opt_member "selected_model" json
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

let select ~trace_id ~(actions : Receipt.operator_actions) ~decision ~receipt =
  let decision = Option.bind decision (fun json ->
    if Keeper_row_facts.belongs_to_turn ~trace_id ~reference:actions.reference
         ~number_key:"turn_id" ~observed_at:decision_time json
    then Some (json, decision_stamp json)
    else None)
  in
  let receipt =
    if actions.receipt_current then
      Option.map (fun (row : Receipt.observed_row) -> row, receipt_stamp row.json) receipt
    else None
  in
  let disposition = if actions.receipt_current then actions.recorded else None in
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
      Option.map (fun reason -> row.json, stamp, reason) (from_receipt ~review row.json))
  in
  let from_log, log_issue =
    match decision with
    | None -> None, None
    | Some (json, stamp) ->
      match from_decision json with
      | Error issue -> None, Some issue
      | Ok reason -> Option.map (fun reason -> json, stamp, reason) reason, None
  in
  let issue =
    match receipt, disposition with
    | Some (row, _), None ->
      (match receipt_issue row with Some _ as issue -> issue | None -> log_issue)
    | _ -> log_issue
  in
  (* A setup or retry verdict cannot explain an effect identified by
     this same turn. Keep the original row for inspection. A receipt
     identifying its own effect still supplies both cause and action. *)
  let disposition, issue =
    let logged_review = Option.bind from_log (fun (_, _, t) -> effect_review t) in
    match logged_review, disposition with
    | Some reason, Some _ when review <> Some reason ->
      (if Option.is_some review then disposition else None), Some Conflicting_effect_review
    | _ -> disposition, issue
  in
  let source =
    match review, from_log with
    | None, Some _ -> from_log
    | Some _, _ | None, None -> receipt_terminal ()
  in
  let terminal = Option.map (fun (_, _, reason) -> reason) source in
  let next_action = next_action ~disposition ~terminal in
  let turn_id =
    match decision, receipt with
    | Some (_, stamp), _ | None, Some (_, stamp) -> stamp.number
    | None, None -> None
  in
  let selected_model =
    match Option.bind decision (fun (json, _) -> decision_model json) with
    | Some _ as model -> model
    | None -> Option.bind receipt (fun (row, _) ->
        json_string_opt_member "selected_model" (json_member "runtime" row.json))
  in
  { decision = Option.map fst decision
  ; receipt = Option.map fst receipt
  ; disposition
  ; turn_id
  ; selected_model
  ; issue
  ; terminal
  ; next_action
  ; terminal_event = Option.bind source (fun (json, stamp, reason) -> terminal_event json stamp reason)
  }
;;

let select_actions ~failure (turn : t) actions =
  let decision_review =
    match turn.decision, turn.disposition with
    | Some row, None ->
      Option.map (fun reason -> row, reason) (Option.bind turn.terminal effect_review)
    | Some _, Some _ | None, _ -> None
  in
  Receipt.select_turn_actions actions ~failure ~receipt_selected:(Option.is_some turn.receipt) ~decision_review
;;
