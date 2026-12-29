module Log_turn = Keeper_turn_log_finished
module Operation = Keeper_chat_operation
module Key = Map.Make (struct
  type t = string * string
  let compare (a, id) (b, other) =
    match String.compare a b with 0 -> String.compare id other | n -> n
end)
module Names = Map.Make (String)

type relation = Dispatched | Received
type state = Queued | Running | Succeeded | Failed | Cancelled | Unknown
type execution = {
  turn_ref : Ids.Turn_ref.t;
  opened_at : float;
  closed_at : float;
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
}
type t = { branches : branch list; partial : bool }

let summary (turn : Log_turn.t) =
  { turn_ref = turn.turn_ref; opened_at = turn.opened_at; closed_at = turn.closed_at }

(* Read only complete typed acceptances for this built-in. Never parse
   agent prose, a prefix of a request, or a tool status lookup as a launch. *)
let dispatched row =
  let open Option.Syntax in
  match Safe_ops.json_member_opt "truncated_to" row with
  | Some _ -> None
  | None ->
    let* output = Safe_ops.json_string_opt "output" row in
    (* The ledger may replace a large request with a text preview. *)
    let input =
      match Safe_ops.json_member_opt "input" row with
      | Some (`String _) -> None
      | other -> other
    in
    let* receipt = Keeper_delegate_receipt.of_result ~input ~output in
    (match receipt.admission with
     | New -> Some (receipt.target, receipt.operation_id)
     | Existing -> None)
;;

let readable reads_keeper name =
  Keeper_config.validate_name name && reads_keeper name

let launches ~reads_keeper rows =
  List.fold_left (fun ((keys, partial) as acc) row ->
      match Tool_result.recorded_call_outcome row with
        | Recorded_failed | Recorded_deferred -> acc
        | Recorded_malformed | Recorded_unsettled -> keys, true
        | Recorded_succeeded ->
            match dispatched row with
            | Some ((peer, _) as key) when readable reads_keeper peer ->
                Key.add key () keys, partial
            | Some _ | None -> keys, true)
    (Key.empty, false) rows

(* A returned answer can be consumed on a much later turn. Scan the log
   once for all launches. Closed is observed in append order, even when
   the clock moved. Do not attach an older use of the same operation. *)
let collected ~config ~keeper_name ~turn_ref ~reads_keeper outgoing =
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
    let result = returns, incoming, partial || (here && turn.closed_at < turn.opened_at), here in
    if here then Private_jsonl_scan.Stop result else Private_jsonl_scan.Continue result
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

(* One reverse scan per peer. The operation's outcome_ref is the stopping
   condition. A timeline page and the age of a dispatch have no bearing on
   which turn executed it. Never retain the intervening turns. *)
let executions ~config keeper_name wanted =
  let path = Log_turn.path ~config ~keeper_name in
  let visit ((left, rows) as acc) (turn : Log_turn.t) =
    let id = Ids.Turn_ref.to_string turn.turn_ref in
    if not (Names.mem id left) then Private_jsonl_scan.Continue acc
    else
      let left = Names.remove id left in
      let next = left, Names.add id (summary turn) rows in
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
    let* calls = Keeper_connector_turns.tool_entries_for_turn ~config ~keeper_name ~turn_ref
        ~tool:(Keeper_tool_name.to_string Keeper_delegate) |> Result.to_option in
    let outgoing, incomplete = launches ~reads_keeper calls in
    let* returns, incoming, cut =
      collected ~config ~keeper_name ~turn_ref ~reads_keeper outgoing in
    let branch relation (((peer, raw) as key), ()) =
      let operation = own_operation ~base_path:config.Workspace.base_path ~caller:keeper_name key in
      let state, started_at, settled_at, reference = state_of operation in
      let returns = match relation with
        | Dispatched -> Option.value ~default:[] (Key.find_opt key returns)
        | Received -> []
      in
      { relation; peer; operation_ref = Agent_core_sha256.hex raw; state;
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
        | Some id ->
          Names.update b.peer (fun refs ->
            Some (Names.add (Ids.Turn_ref.to_string id) () (Option.value ~default:Names.empty refs)))
            peers) Names.empty requests in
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
    Some { branches; partial }
