module Log_turn = Keeper_turn_log_finished
module Operation = Keeper_chat_operation
module Key = Map.Make (struct
  type t = string * string
  let compare (a, id) (b, other) =
    match String.compare a b with 0 -> String.compare id other | n -> n
end)
module Names = Map.Make (String)
module Numbers = Set.Make (Int)

type relation = Dispatched | Received
type state = Queued | Running | Succeeded | Failed | Cancelled | Unknown
type execution = {
  turn_ref : Ids.Turn_ref.t;
  opened_at : float;
  closed_at : float;
}
type reply_address = {
  caller : string;
  delivery_key : Keeper_chat_delivery_identity.delivery_key;
}
type branch = {
  relation : relation;
  peer : string;
  operation_ref : string;
  state : state;
  created_at : float option;
  started_at : float option;
  settled_at : float option;
  execution : execution option;
  returns : execution list;
  reply_address : reply_address option;
}
type t = {
  source_keeper : string;
  source_turn : Ids.Turn_ref.t;
  branches : branch list;
  partial : bool;
}

let summary (turn : Log_turn.t) =
  { turn_ref = turn.turn_ref; opened_at = turn.opened_at; closed_at = turn.closed_at }

let readable reads_keeper name =
  Keeper_config.validate_name name && reads_keeper name

let launches ~reads_keeper rows =
  List.fold_left (fun ((keys, partial) as acc) row ->
      match Tool_result.recorded_call_outcome row with
        | Recorded_failed | Recorded_deferred -> acc
        | Recorded_malformed | Recorded_unsettled -> keys, true
        | Recorded_succeeded ->
            match Keeper_delegate_receipt.of_ledger row with
            | Some { admission = New; target; operation_id } when readable reads_keeper target ->
                Key.add (target, operation_id) () keys, partial
            | Some { admission = Existing; _ } -> acc
            | Some { admission = New; _ } | None -> keys, true)
    (Key.empty, false) rows

(* A returned answer can be consumed on a much later turn. Scan the log
   once for all launches. Closed is observed in append order, even when
   the clock moved. Do not attach an older use of the same operation. *)
let collected ~config ~keeper_name ~turn_ref ~reads_keeper ~ledger_from outgoing =
  let path = Log_turn.path ~config ~keeper_name in
  let visit (returns, incoming, partial, _) (turn : Log_turn.t) =
    let here = Ids.Turn_ref.equal turn.turn_ref turn_ref in
    let returns, incoming, partial =
      List.fold_left (fun ((returns, incoming, partial) as state) (s : Keeper_turn_log.stimulus) ->
          match s with
          | Delegate { operation; keeper } ->
              let key = keeper, operation in
              if not here && not (Key.mem key outgoing) then state
              else if not (readable reads_keeper keeper) then returns, incoming, true
              else if here then returns, Key.add key () incoming, partial
              else
                let add = function
                  | Some (first :: _) as previous when Ids.Turn_ref.equal first.turn_ref turn.turn_ref ->
                      previous
                  | previous -> Some (summary turn :: Option.value ~default:[] previous)
                in
                Key.update key add returns, incoming, partial
          | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
          | Schedule _ | Connector _ | Hitl _ | Ask _ | Completion_rejected _
          | Completion_approved _ | Task_cancelled _ | Workspace_message _ | Fork _
          | Check_run _ | Patchbay_event _ -> state)
        (returns, incoming, partial) turn.stimuli
    in
    let partial =
      partial || (here && (turn.closed_at < turn.opened_at
        || not (Option.exists (fun oldest -> oldest <= turn.opened_at) ledger_from)))
    in
    let result = returns, incoming, partial, here in
    if here || Keeper_connector_turns.passed_in_reverse ~selected:turn_ref turn.turn_ref
    then Private_jsonl_scan.Stop result else Private_jsonl_scan.Continue result
  in
  let (returns, incoming, partial, found), error =
    Log_turn.fold ~path ~keeper_name ~init:(Key.empty, Key.empty, false, false) ~f:visit
  in
  if found then Some (returns, incoming, partial || Option.is_some error)
  else None

(* The operation store is scoped by peer. A caller-supplied prefix never
   reaches it. Check the submitting Keeper before showing any lifecycle. *)
let own_operation ~base_path ~caller (peer, raw) =
  let open Option.Syntax in
  let* id = Operation.Operation_id.of_string raw |> Result.to_option in
  let* operation =
    match Keeper_owner_registry.exact_operation ~base_path ~keeper_name:peer id with
    | Ok operation -> operation
    | Error _ -> None
  in
  let* source = Keeper_chat_operation_payload.source_of_json operation.source |> Result.to_option in
  let* sender = source.sender_keeper in
  if String.equal (Keeper_identity.Keeper_id.to_string sender) caller
     && String.equal source.submitted_by caller
     && String.equal raw (Operation.Operation_id.to_string operation.operation_id)
  then Some operation else None
;;

let state_of (operation : Operation.t option) =
  match operation with
  | None -> Unknown, None, None, None
  | Some op ->
      match op.state with
      | Queued -> Queued, None, None, None
      | Running {started_at} -> Running, Some started_at, None, None
      | Succeeded {completed_at; outcome_ref} ->
          Succeeded, None, Some completed_at, Ids.Turn_ref.of_string outcome_ref
      | Failed {completed_at; failure} ->
          Failed, None, Some completed_at, Option.bind failure.outcome_ref Ids.Turn_ref.of_string
      | Cancelled {completed_at} -> Cancelled, None, Some completed_at, None
;;

let want_turn ref_ traces =
  let add numbers =
    Some (Numbers.add (Ids.Turn_ref.absolute_turn ref_)
      (Option.value ~default:Numbers.empty numbers))
  in
  Some (Names.update (Ids.Turn_ref.trace_id ref_) add (Option.value ~default:Names.empty traces))
;;

(* One reverse scan per peer. The operation's outcome_ref is the stopping
   condition. A timeline page and the age of a dispatch have no bearing on
   which turn executed it. Never retain the intervening turns. *)
let executions ~config keeper_name wanted =
  let path = Log_turn.path ~config ~keeper_name in
  let visit ((left, rows) as acc) (turn : Log_turn.t) =
    let trace = Ids.Turn_ref.trace_id turn.turn_ref in
    match Names.find_opt trace left with
    | None -> Private_jsonl_scan.Continue acc
    | Some numbers ->
      (* Beyond a gap only smaller numbers in this trace are still possible.
         Other traces, including ones with the same number, remain wanted. *)
      let earlier, found, _ = Numbers.split (Ids.Turn_ref.absolute_turn turn.turn_ref) numbers in
      let left = if Numbers.is_empty earlier then Names.remove trace left
        else Names.add trace earlier left in
      let rows = if found then Names.add (Ids.Turn_ref.to_string turn.turn_ref) (summary turn) rows
        else rows in
      let next = left, rows in
      if Names.is_empty left then Private_jsonl_scan.Stop next else Private_jsonl_scan.Continue next
  in
  let (_, turns), _problem =
    Log_turn.fold ~path ~keeper_name ~init:(wanted, Names.empty) ~f:visit
  in
  (* Any reference we could not reach, including after an unreadable row,
     is marked partial by the branch that needed it. *)
  turns

let read ~config ~reads_keeper ~keeper_name ~turn_ref =
  if not (readable reads_keeper keeper_name) then None
  else
    let open Option.Syntax in
    let* window = Keeper_connector_turns.tool_entries_for_turn ~config ~keeper_name ~turn_ref
        ~tool:(Keeper_tool_name.to_string Keeper_delegate) |> Result.to_option in
    let outgoing, incomplete = launches ~reads_keeper window.entries in
    let* returns, incoming, cut =
      collected ~config ~keeper_name ~turn_ref ~reads_keeper ~ledger_from:window.ledger_from outgoing in
    let branch relation (((peer, raw) as key), ()) =
      let operation = own_operation ~base_path:config.Workspace.base_path ~caller:keeper_name key in
      let state, started_at, settled_at, reference = state_of operation in
      let returns = match relation with
        | Dispatched -> Option.value ~default:[] (Key.find_opt key returns)
        | Received -> []
      in
      let reply_address =
        match relation, state with
        | Dispatched, Succeeded ->
            let* op = operation in
            let* delivery_key = Keeper_delegate_own_operation.reply_delivery_key op in
            Some { caller = keeper_name; delivery_key }
        | Received, _ | Dispatched, (Queued | Running | Failed | Cancelled | Unknown) -> None
      in
      { relation; peer; operation_ref = Agent_core_sha256.hex raw; state; reply_address;
        created_at = Option.map (fun (op : Operation.t) -> op.created_at) operation;
        started_at; settled_at; execution = None; returns }, reference
    in
    let requests =
      List.map (branch Dispatched) (Key.bindings outgoing)
      @ List.map (branch Received) (Key.bindings incoming)
    in
    let wanted = List.fold_left (fun peers (b, reference) ->
        match reference with
        | None -> peers
        | Some id -> Names.update b.peer (want_turn id) peers) Names.empty requests in
    let logs = Names.mapi (executions ~config) wanted in
    let resolve partial (b, reference) =
      let execution =
        let* id = reference in
        let* rows = Names.find_opt b.peer logs in
        Names.find_opt (Ids.Turn_ref.to_string id) rows
      in
      let missing = match b.state, execution with
        | Unknown, _ | Succeeded, None -> true
        | (Queued | Running | Failed | Cancelled), None -> Option.is_some reference
        | (Queued | Running | Succeeded | Failed | Cancelled), Some _ -> false
      in
      partial || missing, { b with execution }
    in
    let partial, branches = List.fold_left_map resolve (incomplete || cut) requests in
    Some { source_keeper = keeper_name; source_turn = turn_ref; branches; partial }

type handoff = { turns : execution list; pending : bool }

let unavailable ~keeper_name reason =
  Log.Keeper.debug ~keeper_name "approval follow-up unavailable: %s" reason;
  None

let unreadable ~keeper_name source =
  Log.Keeper.warn ~keeper_name "approval follow-up could not read %s" source;
  None

(* A caller can have other replies on the same turn. Only a unique
   pre-approval reply selects a request. No operation id comes from the
   browser, and the text of the reply never enters the join. *)
let waiting_request ~keeper_name messages =
  let open Keeper_chat_delivery_identity in
  let native (message : Keeper_chat_store.chat_message) =
    match message.delivery_provenance with
    | Some { transcript_slot = Terminal_result;
             delivery_key = Operation_native { operation_id; _ } } -> Some operation_id
    | Some { transcript_slot = Terminal_result;
             delivery_key = (Operation _ | Operation_checkpoint _ | Workspace_message _
               | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _ | Operator_reply _) }
    | Some { transcript_slot = (Accepted_user | Tool_call _ | Tool_delivery _ | Settled_failure
               | Approval_request | Approval_resolution | Approval_replay | Approval_replay_correction
               | Approval_continuation | Autonomous_input_binding _); _ }
    | None -> None
  in
  match List.filter_map native messages with
  | [id] ->
      (match Operation.Operation_id.of_string (Request_id.to_string id) with
       | Ok id -> Some id
       | Error _ -> unavailable ~keeper_name "invalid request identity")
  | [] -> unavailable ~keeper_name "no native reply"
  | _ :: _ :: _ -> unavailable ~keeper_name "ambiguous native replies"

(* Read in closing order up to this exact reply. Several decisions can
   arrive together. Keep each receiving turn once, including later retries
   that completed, and exclude interrupted attempts. *)
let receiving_turns ~config ~keeper_name ~turn_ref approval_ids =
  let path = Log_turn.path ~config ~keeper_name in
  let visit ((turns, pending, _) as state) (turn : Log_turn.t) =
    if Ids.Turn_ref.equal turn.turn_ref turn_ref then Private_jsonl_scan.Stop (turns, pending, true)
    else if turn.outcome <> Keeper_turn_log.Completed then Private_jsonl_scan.Continue state
    else
      let received approval = List.mem (Keeper_turn_log.Hitl { approval }) turn.stimuli in
      if List.exists received approval_ids then
        Private_jsonl_scan.Continue
          (summary turn :: turns, List.filter (fun id -> not (received id)) pending, false)
      else Private_jsonl_scan.Continue state
  in
  let (turns, pending, found), error =
    Log_turn.fold ~path ~keeper_name ~init:([], approval_ids, false) ~f:visit
  in
  match error with
  | Some _ -> unreadable ~keeper_name "the turn log"
  | None when not found -> unavailable ~keeper_name "original turn no longer present"
  | None -> Some { turns; pending = pending <> [] }

let approval_handoff ~config ~reads_keeper view =
  let keeper_name = view.source_keeper and turn_ref = view.source_turn in
  if not (readable reads_keeper keeper_name) then None
  else
    let open Option.Syntax in
    let base_path = config.Workspace.base_path in
    let* messages =
      match Keeper_chat_store.load_turn_replies_result ~base_dir:base_path ~keeper_name ~turn_ref with
      | Ok messages -> Some messages
      | Error _ -> unreadable ~keeper_name "the reply"
    in
    let* operation_id = waiting_request ~keeper_name messages in
    let path = Keeper_chat_operation_store.path_for_keeper
        ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path) ~keeper_name in
    let* request =
      match Keeper_chat_operation_inspection.inspect_request_approvals ~path ~operation_id with
      | Ok (Some request) -> Some request
      | Ok None -> unavailable ~keeper_name "no retained request"
      | Error _ -> unreadable ~keeper_name "the request"
    in
    match request.approval_ids with
    | [] -> Some { turns = []; pending = not (Operation.is_terminal request.request_state) }
    | _ :: _ as ids ->
        (* These ids are precisely the decisions the request still names.
           A delivery failure can leave them to another turn just as a
           successful handover does. An operator cancellation cannot. *)
        let module Decision = Keeper_scheduling_laws.Decision_line in
        let at_stage = Keeper_heartbeat_stimulus_intake.request_stage request.request_state in
        match Decision.whose (Some { at_stage; names = true }) with
        | A_turn -> receiving_turns ~config ~keeper_name ~turn_ref ids
        | Not_yet -> Some { turns = []; pending = true }
        | Nobody -> Some { turns = []; pending = false }

type reply = Text of string | Missing | Ambiguous | Unreadable

(* Resolve only an address issued by [read] for this caller. A peer's
   turn can include other messages, even other terminal replies. *)
let reply ~config ~reads_keeper view ~peer ~operation_ref ~execution_turn_ref =
  let open Option.Syntax in
  let* branch =
    List.find_opt (fun b ->
        b.relation = Dispatched && String.equal b.peer peer
        && String.equal b.operation_ref operation_ref) view.branches
  in
  let* { caller; delivery_key } = branch.reply_address in
  let* execution = branch.execution in
  if not (String.equal (Ids.Turn_ref.to_string execution.turn_ref) execution_turn_ref
          && readable reads_keeper caller && readable reads_keeper peer) then None
  else
    match Keeper_chat_store.load_turn_replies_result ~base_dir:config.Workspace.base_path
            ~keeper_name:peer ~turn_ref:execution.turn_ref with
    | Error _ -> Some Unreadable
    | Ok messages ->
      match Keeper_delegate_own_operation.terminal_replies ~delivery_key messages with
      | [reply] when String.trim reply.content <> "" -> Some (Text reply.content)
      | [] | [_] -> Some Missing
      | _ :: _ :: _ -> Some Ambiguous
;;
