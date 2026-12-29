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
  let* raw = Safe_ops.json_string_opt "output" row in
  let* output =
    match Yojson.Safe.from_string raw with
    | json -> Some json
    | exception Yojson.Json_error _ -> None
  in
  let* () =
    match Safe_ops.json_member_opt "truncated_to" row,
          Safe_ops.json_member_opt "existing" output,
          Safe_ops.json_string_opt "state" output,
          Safe_ops.json_member_opt "queued_count" output with
    | None, Some (`Bool false),
      Some state, Some (`Int n)
      when n >= 0 && Result.is_ok (Operation.State_name.of_label state) -> Some ()
    | _ -> None
  in
  let* id = Safe_ops.json_string_opt "operation_id" output in
  let* _ = Operation.Operation_id.of_string id |> Result.to_option in
  let* peer =
    match Safe_ops.json_member_opt "target_keeper" output with
    | Some (`String peer) ->
        let fields = Safe_ops.json_member_opt "input" row in
        (match Option.bind fields (Safe_ops.json_member_opt "target") with
         | None -> Some peer
         | Some (`String target) when String.equal target peer -> Some peer
         | Some _ -> None)
    | Some _ -> None
    | None ->
        let* input = Safe_ops.json_member_opt "input" row in
        let* target = Safe_ops.json_member_opt "target" input in
        let* target = Keeper_invocation_contract.target_of_json target |> Result.to_option in
        Some (Keeper_invocation_contract.target_name_of_target target)
  in
  Some (peer, id)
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
  let visit (left, returns, incoming, partial, _) (turn : Log_turn.t) =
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
    let result = left - 1, returns, incoming, partial, here in
    if here || left = 1 then Private_jsonl_scan.Stop result else Private_jsonl_scan.Continue result
  in
  let (_, returns, incoming, partial, found), error =
    Log_turn.fold ~path ~keeper_name ~init:(Log_turn.page_size, Key.empty, Key.empty, false, false) ~f:visit
  in
  if found then returns, incoming, partial || Option.is_some error
  else Key.empty, Key.empty, true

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

let recent ~config keeper_name =
  let path = Log_turn.path ~config ~keeper_name in
  let visit (left, rows) (turn : Log_turn.t) =
    let next = left - 1, Names.add (Ids.Turn_ref.to_string turn.turn_ref) (summary turn) rows in
    if left = 1 then Private_jsonl_scan.Stop next else Private_jsonl_scan.Continue next
  in
  let (_, turns), error =
    Log_turn.fold ~path ~keeper_name ~init:(Log_turn.page_size, Names.empty) ~f:visit
  in
  turns, Option.is_some error

let read ~config ~reads_keeper ~keeper_name ~turn_ref =
  if not (readable reads_keeper keeper_name) then None
  else
    match Keeper_connector_turns.read_calls_for_tool ~config ~keeper_name ~turn_ref
            ~tool:(Keeper_tool_name.to_string Keeper_delegate)
            ~limit:Keeper_tool_call_view.default_limit with
    | Error _ | Ok None -> None
    | Ok (Some page) ->
        let outgoing, incomplete = launches ~reads_keeper page.entries in
        let returns, incoming, cut =
          collected ~config ~keeper_name ~turn_ref ~reads_keeper outgoing in
        let partial = ref (incomplete || cut || page.truncated || page.clock_reversed) in
        let logs = Hashtbl.create 4 in
        let find peer turn =
          let rows =
            match Hashtbl.find_opt logs peer with
            | Some rows -> rows
            | None ->
                let rows, incomplete = recent ~config peer in
                if incomplete then partial := true;
                Hashtbl.add logs peer rows;
                rows
          in
          Names.find_opt (Ids.Turn_ref.to_string turn) rows
        in
        let branch relation (((peer, raw) as key), ()) =
          let operation = own_operation ~base_path:config.Workspace.base_path ~caller:keeper_name key in
          let state, started_at, settled_at, reference = state_of operation in
          let execution = Option.bind reference (find peer) in
          if state = Unknown || (state = Succeeded && Option.is_none reference)
             || (Option.is_some reference && Option.is_none execution)
          then partial := true;
          let returns = match relation with
            | Dispatched -> Option.value ~default:[] (Key.find_opt key returns)
            | Received -> []
          in
          { relation; peer; operation_ref = Agent_core_sha256.hex raw; state;
            created_at = Option.map (fun (op : Operation.t) -> op.created_at) operation;
            started_at; settled_at; execution; returns }
        in
        let branches =
          List.map (branch Dispatched) (Key.bindings outgoing)
          @ List.map (branch Received) (Key.bindings incoming)
        in
        Some { branches; partial = !partial }
