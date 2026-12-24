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

let latest_record_result ~(config : Workspace.config) ~(keeper_name : string) =
  let path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  match
    Keeper_memory_recall.read_tail_of_file
      path
      ~max_bytes:Keeper_row_facts.decision_window_bytes
      ~max_lines:Keeper_row_facts.decision_window_lines
  with
  | Error exn_class -> Error exn_class
  | Ok Keeper_memory_recall.No_file -> Ok Keeper_row_facts.empty
  | Ok (Keeper_memory_recall.Tail { lines; completion; from_file_start = _ }) ->
    let on_invalid ~last = function
      | Some detail ->
        (* Only an unterminated final line can be an in-flight append. *)
        let reason =
          if last && completion = Keeper_memory_recall.Partial_last_line
          then Read_drop_reason.Tail_partial_write
          else Read_drop_reason.Entry_load_error
        in
        report_decision_log_read_drop ~reason ~path ~detail
      | None ->
        report_decision_log_read_drop
          ~reason:Read_drop_reason.Invalid_payload ~path
          ~detail:"decision log row is not a JSON object"
    in
    Ok (Keeper_row_facts.observe_lines ~on_invalid lines)
;;

type decision_read = (Yojson.Safe.t option, Keeper_memory_recall_exn_class.t) result

let turn_of_record = Result.map (fun observed -> observed.Keeper_row_facts.turn)

let latest_decision_result ~config ~keeper_name : decision_read =
  turn_of_record (latest_record_result ~config ~keeper_name)
;;

let observe_record ~config ~keeper_name =
  let path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  match
    Keeper_row_facts.newest_decision ~path ~read:(fun () ->
      latest_record_result ~config ~keeper_name)
  with
  | Fact_cell.Held row | Fact_cell.Read_and_kept row | Fact_cell.Read_not_kept row -> Ok row
  | Fact_cell.Read_failed exn_class ->
    Keeper_memory_recall.record_memory_recall_read_error
      ~site:"keeper_runtime_trust_decisions" path exn_class;
    Error exn_class
;;

let observe_decision ~config ~keeper_name : decision_read =
  turn_of_record (observe_record ~config ~keeper_name)
;;

let latest_decision_json ~config ~keeper_name =
  observe_decision ~config ~keeper_name |> Result.value ~default:None
;;

let latest_activity ~config ~keeper_name =
  match observe_record ~config ~keeper_name with
  | Ok row -> row.activity
  | Error _ -> None
;;

type issue =
  | Invalid_receipt_disposition
  | Invalid_decision_terminal
  | Conflicting_effect_review
  | Store_unreadable of [ `Decision | `Receipt | `Both ]

let issue_to_wire = function
  | Invalid_receipt_disposition -> "invalid_receipt_disposition"
  | Invalid_decision_terminal -> "invalid_decision_terminal"
  | Conflicting_effect_review -> "conflicting_effect_review"
  | Store_unreadable `Decision -> "decision_store_unreadable"
  | Store_unreadable `Receipt -> "receipt_store_unreadable"
  | Store_unreadable `Both -> "turn_stores_unreadable"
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
  ; terminal_event : (observed_at_unix:float -> Yojson.Safe.t) option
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

(* A legacy row may omit a verdict. Invalid fields, including duplicates,
   describe that row. They do not imply a transient storage failure. *)
let from_decision ~receipt_review json =
  let key = "terminal_reason" in
  match Keeper_row_facts.unique_member key json with
  | Some `Null -> Ok None
  | Some value ->
    (match Terminal.of_json ?receipt_review value with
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
    (Keeper_row_facts.unique_string "terminal_reason_code" json)
;;

let decision_model json =
  match json_string_opt_member "selected_model" (json_member "telemetry" json) with
  | Some _ as value -> value
  | None -> json_string_opt_member "selected_model" json
;;

let terminal_event json stamp (reason : Terminal.t) ~observed_at_unix =
  let ts_unix, observation_only, summary =
    dated ~observed_at_unix ~summary:reason.summary stamp.at
  in
  timeline_event_json ?trace_id:stamp.trace ?keeper_turn_id:stamp.number
    ?task_id:(match json_string_opt_member "task_id" json with
      | Some _ as id -> id
      | None -> json_string_opt_member "current_task_id" json)
    ~goal_ids:(goal_ids_of_json json) ?next_human_action:reason.next_action ~observation_only
    ~ts_unix ~kind:"terminal_reason" ~title:"Terminal Reason"
    ~summary ~severity:(Terminal.severity_to_string reason.severity) ()
;;

let select ~trace_id ~(actions : Receipt.operator_actions) ~(decision : decision_read)
    ~(receipt : Receipt.latest_observation) =
  let store_issue =
    match decision, receipt.diagnosis with
    | Ok _, Ok _ -> None
    | Error _, Ok _ -> Some (Store_unreadable `Decision)
    | Ok _, Error _ -> Some (Store_unreadable `Receipt)
    | Error _, Error _ -> Some (Store_unreadable `Both)
  in
  let decision = Option.bind (Result.value ~default:None decision) (fun json ->
    if Keeper_row_facts.belongs_to_turn ~trace_id ~reference:actions.reference
         ~number_key:"turn_id" ~observed_at:decision_time json
    then Some (json, decision_stamp json)
    else None)
  in
  let receipt =
    if actions.receipt_current then
      Option.map (fun (row : Receipt.observed_row) -> row, receipt_stamp row.json) receipt.row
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
      (* The comparison above keeps both observations only for an
         explicit, equal trace and Keeper turn. No wall clock can join them. *)
      let receipt_review =
        match review, receipt with
        | Some reason, Some (row, _) ->
          Option.map (fun code -> reason, code)
            (Keeper_row_facts.unique_string "terminal_reason_code" row.json)
        | _ -> None
      in
      match from_decision ~receipt_review json with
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
  ; issue = (match store_issue with Some _ -> store_issue | None -> issue)
  ; terminal
  ; next_action
  ; terminal_event = Option.map (fun (json, stamp, reason) -> terminal_event json stamp reason) source
  }
;;

(* A broken or unreadable row cannot support an all-clear. Independent
   evidence that a person needs to act still stands. *)
let supported_disposition issue = function
  | Some (kind, _) when Option.is_some issue && not (Receipt.needs_operator_broadcast kind) -> None
  | decision -> decision
;;

let select_actions ~failure (turn : t) (actions : Receipt.operator_actions) =
  let decision_review =
    match turn.decision, turn.disposition with
    | Some row, None ->
      Option.map (fun reason -> row, reason) (Option.bind turn.terminal effect_review)
    | Some _, Some _ | None, _ -> None
  in
  (* Unverified history stays in [recorded]. It cannot verify the current
     turn, even when the last readable receipt would otherwise say pass. *)
  let receipt_selected =
    Option.is_some turn.receipt
    && (Option.is_none actions.recorded
        || Option.is_some (supported_disposition turn.issue actions.recorded))
  in
  Receipt.select_turn_actions actions ~failure ~receipt_selected ~decision_review
;;
