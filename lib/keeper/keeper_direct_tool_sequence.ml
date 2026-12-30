module D = Keeper_chat_delivery_identity
module Executions = Set.Make (String)

type position = {
  turn : Ids.Turn_ref.t;
  delivery : D.delivery_key;
  ordinal : int;
  surface : Surface_ref.t;
  conversation : string option;
  workspace : string option;
}

type t = {
  first : position;
  executions : Executions.t;
  runs : (string * int) list;
  content : string;
}

type step = Separate | First of t | Extended of t

let content sequence = sequence.content

let precedes a b =
  a.ordinal = b.ordinal - 1
  && Ids.Turn_ref.equal a.turn b.turn
  && D.delivery_key_equal a.delivery b.delivery
  && Surface_ref.equal a.surface b.surface
  && Option.equal String.equal a.conversation b.conversation
  && Option.equal String.equal a.workspace b.workspace

let render runs =
  let run (name, count) = `Assoc [ "tool", `String name; "count", `Int count ] in
  Yojson.Safe.to_string (`Assoc [ "sequence", `List (List.map run runs) ])

let insert ~max_bytes ~later ~name first execution =
  let start () = First { first; executions = Executions.singleton execution;
                         runs = [name, 1]; content = name } in
  match later with
  | Some next when precedes first next.first && not (Executions.mem execution next.executions) ->
      let runs = match next.runs with
        | (same, count) :: rest when String.equal same name -> (name, count + 1) :: rest
        | runs -> (name, 1) :: runs
      in
      let content = render runs in
      if String.length content > max_bytes then start ()
      else Extended { first; executions = Executions.add execution next.executions; runs; content }
  | None | Some _ -> start ()

let direct_delivery : D.delivery_key -> bool = function
  | Operation _ | Operation_native _ | Operation_checkpoint _ -> true
  | Workspace_message _ | Connector_message _ | Approval_lifecycle _
  | Autonomous_turn _ | Operator_reply _ -> false

let identify (row : Keeper_chat_store.chat_message) =
  let open Option.Syntax in
  let* provenance = row.delivery_provenance in
  let* recorded = row.execution_id in
  let* turn = row.turn_ref in
  let* surface = row.surface in
  let delivery = provenance.delivery_key in
  match provenance.transcript_slot with
  | Tool_call { execution_id; ordinal } ->
      if direct_delivery delivery && Ids.Execution_id.equal recorded execution_id then
        Some ({ turn; delivery; ordinal; surface; conversation = row.conversation_id;
                workspace = row.workspace_id }, Ids.Execution_id.to_string execution_id)
      else None
  | Accepted_user | Tool_delivery _ | Terminal_result | Settled_failure
  | Approval_request | Approval_resolution | Approval_replay | Approval_replay_correction
  | Approval_continuation | Autonomous_input_binding _ -> None

let prepend ~max_bytes ~later ~name (row : Keeper_chat_store.chat_message) =
  (* Compare the original name, never a clipped or normalized preview.
     An identical provider call id is not an execution identity. *)
  if row.role <> Keeper_chat_store.Role.Tool || row.tool_call_name <> Some name
     || String.equal name (Keeper_tool_name.to_string Keeper_delegate)
  then Separate
  else
    match identify row with
    | Some (first, execution) -> insert ~max_bytes ~later ~name first execution
    | None -> Separate
