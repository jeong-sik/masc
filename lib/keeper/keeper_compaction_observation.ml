(* The durable observation codec follows the SDK result type. Re-exporting
   its constructors makes a new SDK outcome a compile-time codec obligation. *)
module Outcome = struct
  type failure = Llm_provider.Types.tool_failure_provenance =
    { failure_kind : Llm_provider.Types.tool_failure_kind
    ; error_class : Llm_provider.Types.tool_error_class option
    }
  [@@deriving yojson]

  type t = Llm_provider.Types.tool_result_outcome =
    | Tool_succeeded
    | Tool_failed of failure
  [@@deriving yojson]
end

type t =
  | Tool_requested of { call_id : string; name : string }
  | Tool_result_recorded of
      { call_id : string
      ; name : string option
      ; outcome : Outcome.t
      }
  | Delegation_reference of { call_id : string; target : string; operation_id : string }
  | Assistant_said of string
[@@deriving yojson]

let of_messages messages =
  let module P = Llm_provider.Tool_result_projection in
  let of_block (role : Agent_core.Types.role) (block, name) =
    match block with
    | Llm_provider.Types.ToolUse { id; name; _ } when role = Assistant ->
      Some (Tool_requested { call_id = id; name })
    | ToolResult { tool_use_id; outcome; _ } when role = Tool ->
      Some (Tool_result_recorded { call_id = tool_use_id; name; outcome })
    | Text s when role = Assistant && String.trim s <> "" -> Some (Assistant_said s)
    | Text _ | ToolUse _ | ToolResult _ | ToolReference _ | Thinking _ | RedactedThinking _
    | ReasoningDetails _ | Image _ | Audio _ | Document _ -> None
  in
  match P.of_messages messages with
  | Ok resolved ->
    (* An assistant ToolUse batch owns only the Tool result batch that
       follows it, so a request is answered by a correlated result of the
       same batch. That result names the tool, so the request leaves no line.
       A delegate call can succeed while the work is still queued. Keep its
       lookup key, never the delegated prompt or a claim about current state. *)
    let batched =
      List.rev
        (snd
           (List.fold_left
              (fun (batch, acc) msg ->
                 let batch =
                   if (P.original_message msg).role = Assistant then batch + 1 else batch
                 in
                 batch, (batch, msg) :: acc)
              (0, [])
              (P.messages resolved)))
    in
    let answered = Hashtbl.create 16 in
    let delegates = Hashtbl.create 4 in
    List.iter
      (fun (batch, msg) ->
         List.iter
           (function
             | Llm_provider.Types.ToolResult { tool_use_id; _ }, Some _ ->
               Hashtbl.replace answered (batch, tool_use_id) ()
             | ToolUse { id; name; input }, _
               when Keeper_tool_name.of_string name = Some Keeper_tool_name.Keeper_delegate ->
               Hashtbl.add delegates (batch, id) input
             | (ToolUse _ | ToolResult _ | Text _ | ToolReference _ | Thinking _
               | RedactedThinking _ | ReasoningDetails _ | Image _ | Audio _ | Document _), _ ->
               ())
           (P.content msg))
      batched;
    let observed (batch, msg) =
      List.filter_map
        (function
          | Llm_provider.Types.ToolUse { id; _ }, _ when Hashtbl.mem answered (batch, id) ->
            None
          | ToolResult { tool_use_id; content; outcome = Tool_succeeded; _ }, Some _ ->
            let open Option.Syntax in
            let* input = Hashtbl.find_opt delegates (batch, tool_use_id) in
            let* receipt = Keeper_delegate_receipt.of_result ~input:(Some input) ~output:content in
            Some
              (Delegation_reference
                 { call_id = tool_use_id
                 ; target = receipt.target
                 ; operation_id = receipt.operation_id
                 })
          | ((ToolUse _ | Text _ | ToolReference _ | Thinking _ | RedactedThinking _
             | ReasoningDetails _ | Image _ | Audio _ | Document _), _
            | ToolResult { outcome = Tool_failed _; _ }, _
            | ToolResult { outcome = Tool_succeeded; _ }, None) as item ->
            of_block (P.original_message msg).role item)
        (P.content msg)
    in
    List.concat_map observed batched
  | Error _ ->
    (* Incomplete or ambiguous history can still prove which blocks arrived.
       The ID alone cannot attribute a result to a named handler. *)
    List.concat_map
      (fun (msg : Agent_core.Types.message) ->
         List.filter_map (fun block -> of_block msg.role (block, None)) msg.content)
      messages
;;

let redact f = function
  | Tool_requested { call_id; name } -> Tool_requested { call_id = f call_id; name = f name }
  | Tool_result_recorded { call_id; name; outcome } ->
    Tool_result_recorded { call_id = f call_id; name = Option.map f name; outcome }
  | Delegation_reference { call_id; target; operation_id } ->
    Delegation_reference { call_id = f call_id; target = f target; operation_id = f operation_id }
  | Assistant_said text -> Assistant_said (f text)
;;

let render observation =
  (* JSON strings keep embedded newlines or quotes inside their source row. *)
  let quote s = Yojson.Safe.to_string (`String s) in
  match observation with
  | Tool_requested { call_id; name } ->
    Printf.sprintf "tool requested %s (call %s)" (quote name) (quote call_id)
  | Delegation_reference { call_id; target; operation_id } ->
    Printf.sprintf
      "delegation receipt (call %s) target=%s operation_id=%s. Check %s before resubmitting."
      (quote call_id)
      (quote target)
      (quote operation_id)
      (Keeper_tool_name.to_string Keeper_tool_name.Keeper_delegate_status)
  | Tool_result_recorded { call_id; name; outcome } ->
    let source = Option.fold ~none:"unmatched ToolResult" ~some:quote name in
    let status =
      match outcome with
      | Tool_succeeded -> "reported success"
      | Tool_failed { failure_kind; error_class } ->
        let detail =
          match failure_kind with
          | Writer_exited_tool_error -> "writer exited before return, effect unknown"
          | (Validation_error | Recoverable_tool_error | Non_retryable_tool_error
            | Reported_tool_error | Unattributed_tool_error) as kind ->
            Llm_provider.Types.show_tool_failure_kind kind
        in
        let cls =
          Option.fold ~none:"" ~some:(fun c -> ", " ^ Llm_provider.Types.show_tool_error_class c)
            error_class
        in
        Printf.sprintf "recorded failure (%s%s)" detail cls
    in
    Printf.sprintf "tool result %s (call %s): %s" source (quote call_id) status
  | Assistant_said text -> "assistant said " ^ quote text
;;
