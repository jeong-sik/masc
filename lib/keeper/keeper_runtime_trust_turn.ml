open Keeper_runtime_trust_timeline
module Receipt = Keeper_execution_receipt
module Terminal = Keeper_turn_terminal

type t =
  { decision : Yojson.Safe.t option
  ; receipt : Keeper_execution_receipt.observed_row option
  ; disposition :
      (Keeper_execution_receipt.operator_disposition_kind
       * Keeper_execution_receipt.operator_disposition_reason) option
  ; turn_id : int option
  ; selected_model : string option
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

let belongs_to_trace ~trace_id = function
  | `Assoc fields as json ->
    (match Keeper_row_facts.trace_id json with
     | Some id -> String.equal id trace_id
     | None -> not (List.mem_assoc "trace_id" fields))
  | _ -> false
;;

let select ~trace_id ~decision ~receipt =
  let decision = Option.bind decision (fun json ->
    if belongs_to_trace ~trace_id json then Some (json, decision_stamp json) else None)
  in
  let receipt = Option.bind receipt (fun (row : Receipt.observed_row) ->
    if belongs_to_trace ~trace_id row.json then Some (row, receipt_stamp row.json) else None)
  in
  let disposition = Option.bind receipt (fun (row, _) ->
    Receipt.receipt_operator_disposition row.json)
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
      Option.map (fun reason -> row.json, stamp, reason) (from_receipt ~review row.json))
  in
  let source =
    match review, decision with
    | None, Some (json, stamp) ->
      (match from_decision json with
       | Some reason -> Some (json, stamp, reason)
       | None -> receipt_terminal ())
    | Some _, _ | None, None -> receipt_terminal ()
  in
  let terminal = Option.map (fun (_, _, reason) -> reason) source in
  let next_action =
    match review with
    | Some _ -> Some Keeper_turn_disposition.effect_review_action
    | None -> Option.bind terminal (fun reason -> reason.next_action)
  in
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
  ; terminal
  ; next_action
  ; terminal_event = Option.bind source (fun (json, stamp, reason) -> terminal_event json stamp reason)
  }
;;
