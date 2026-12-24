open Runtime_claude_error.Shared_json
open Result.Syntax
module Input_attribution = Runtime_claude_input_attribution

(* Partial SDK frames precede the complete assistant block. Keep the current
   text block so its later complete envelope contributes only missing bytes.
   Complete blocks remain the source for terminal text and usage accounting. *)
type partial_phase = Streaming | Wire_stopped | Envelope_complete | Content_closed

type partial_block =
  { identity : Runtime_claude_stream_event.content_block
  ; message_id : string
  ; index : int
  ; channel : Runtime_claude_stream_event.content_channel
  ; buffer : Buffer.t
  ; mutable phase : partial_phase
  }

type partial_stream =
  { mutable message_id : string option
  ; mutable blocks : partial_block list
  ; completed_envelopes : ((string * int), (Runtime_claude_stream_event.content_channel * string)) Hashtbl.t
  }

let emit_content ~on_stream_event ~response_emitted ~message_id ~block channel text =
  if text <> "" then match channel with
  | Runtime_claude_stream_event.Text_content ->
      response_emitted := true;
      Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Text_delta {message_id; block; text})
  | Runtime_claude_stream_event.Thinking_content ->
      Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Thinking_delta {message_id; block; text})
;;

let close_partial ~on_stream_event block =
  if block.phase <> Content_closed then begin
    block.phase <- Content_closed;
    Buffer.clear block.buffer;
    Runtime_claude_stream_event.emit_stream_event on_stream_event
      (Runtime_claude_stream_event.Content_block_stopped {block=block.identity; channel=block.channel})
  end
;;

let partial_text_value stage channel fields =
  match channel with
  | Runtime_claude_stream_event.Text_content -> Runtime_claude_error.text_value stage fields
  | Runtime_claude_stream_event.Thinking_content ->
      let* value = required_member stage "thinking" fields in
      (match value with
       | `String text -> Ok text
       | _ -> Runtime_claude_error.protocol_error stage "thinking must be a string")
;;

let partial_block_index stage fields =
  let* index = Runtime_claude_error.optional_int stage "index" fields in
  match index with
  | Some index when index >= 0 -> Ok index
  | Some _ | None -> Runtime_claude_error.protocol_error stage "index must be a nonnegative integer"
;;

let partial_stream_event ~expected_session_id ~stream_started ~response_emitted
    ~on_stream_event (partial : partial_stream) fields =
  let stage = "partial stream event" in
  let* session_id = required_string stage "session_id" fields in
  if session_id <> expected_session_id then
    Runtime_claude_error.session_id_mismatch_error ~stage ~received:session_id ~expected:expected_session_id
  else
    let* event = required_member stage "event" fields in
    let* event = assoc_at stage event in
    let* event_type = required_string stage "type" event in
    match event_type with
    | "message_start" ->
        let* message = required_member stage "message" event in
        let* message = assoc_at stage message in
        let* id = required_string stage "id" message in
        let* model = required_string stage "model" message in
        partial.message_id <- Some id;
        if not !stream_started then begin
          stream_started := true;
          Runtime_claude_stream_event.emit_stream_event on_stream_event (Runtime_claude_stream_event.Turn_started {turn_id=id; model})
        end;
        Ok ()
    | "content_block_start" ->
        let* index = partial_block_index stage event in
        let* block = required_member stage "content_block" event in
        let* block = assoc_at stage block in
        let* kind = required_string stage "type" block in
        let start_text_block channel =
          let* text = partial_text_value stage channel block in
          let* message_id = match partial.message_id with
            | Some id -> Ok id
            | None -> Runtime_claude_error.protocol_error stage "content block has no message start" in
          if List.exists (fun (held : partial_block) -> held.message_id = message_id && held.index = index)
              partial.blocks then
            Runtime_claude_error.protocol_error stage "content block index already started"
          else begin
            let buffer = Buffer.create 256 in
            Buffer.add_string buffer text;
            let identity = Runtime_claude_stream_event.Partial_block {message_id; index} in
            partial.blocks <- partial.blocks @
              [{identity; message_id; index; channel; buffer; phase=Streaming}];
            emit_content ~on_stream_event ~response_emitted
              ~message_id:partial.message_id ~block:identity channel text;
            Ok ()
          end
        in
        (match kind with
         | "text" -> start_text_block Runtime_claude_stream_event.Text_content
         | "thinking" -> start_text_block Runtime_claude_stream_event.Thinking_content
         | "tool_use" | "redacted_thinking" -> Ok ()
         | other -> Runtime_claude_error.protocol_error stage ("unsupported content block type " ^ other))
    | "content_block_delta" ->
        let* index = partial_block_index stage event in
        let* delta = required_member stage "delta" event in
        let* delta = assoc_at stage delta in
        let* kind = required_string stage "type" delta in
        let append_text_delta channel =
          let* text = partial_text_value stage channel delta in
          let held = List.find_opt (fun (held : partial_block) ->
            Some held.message_id = partial.message_id && held.index = index
            && held.channel = channel) partial.blocks in
          (match held with
           | Some held when held.phase = Streaming ->
               Buffer.add_string held.buffer text;
               emit_content ~on_stream_event ~response_emitted
                 ~message_id:partial.message_id ~block:held.identity channel text;
               Ok ()
           | _ -> Runtime_claude_error.protocol_error stage "content delta has no matching open message/channel block")
        in
        (match kind with
         | "text_delta" -> append_text_delta Runtime_claude_stream_event.Text_content
         | "thinking_delta" -> append_text_delta Runtime_claude_stream_event.Thinking_content
         | "input_json_delta" | "signature_delta" | "citations_delta" -> Ok ()
         | other -> Runtime_claude_error.protocol_error stage ("unsupported content delta type " ^ other))
    | "content_block_stop" ->
        let* index = partial_block_index stage event in
        List.iter (fun (held : partial_block) ->
          if Some held.message_id = partial.message_id && held.index = index then begin
            (* Empty blocks have no complete assistant envelope. Nonempty
               blocks close only after reconciliation, including a late suffix. *)
            match held.phase with
            | Streaming when Buffer.length held.buffer = 0 -> close_partial ~on_stream_event held
            | Streaming -> held.phase <- Wire_stopped
            | Envelope_complete -> close_partial ~on_stream_event held
            | Wire_stopped | Content_closed -> ()
          end) partial.blocks;
        Ok ()
    | "message_delta" | "message_stop" | "ping" -> Ok ()
    | other -> Runtime_claude_error.protocol_error stage ("unsupported partial event type " ^ other)
;;

(* A partial frame stamped with a child's [parent_tool_use_id] carries that
   child's model output. The complete [Child_response] envelope publishes the
   same body once as [Child_content_observed]; the partial copy must not open,
   extend, or close root blocks, nor count as root response evidence. Frames
   without the field keep the root reading this parser has always given them. *)
let partial_stream_scope fields =
  match List.assoc_opt "parent_tool_use_id" fields with
  | None -> Ok Runtime_claude_frame.Root_response
  | Some _ -> Runtime_claude_frame.assistant_scope ~stage:"partial stream event" fields
;;

let child_partial_stream_event ~expected_session_id fields =
  let stage = "partial stream event" in
  let* session_id = required_string stage "session_id" fields in
  if session_id <> expected_session_id then
    Runtime_claude_error.session_id_mismatch_error ~stage ~received:session_id ~expected:expected_session_id
  else Ok ()
;;

let complete_partial_text (partial : partial_stream) ~on_stream_event ~response_emitted
    ~channel ~message_id ~uuid ~ordinal text =
  let envelope = uuid, ordinal in
  match Hashtbl.find_opt partial.completed_envelopes envelope with
  | Some previous when previous = (channel, text) -> Ok ()
  | Some _ -> Runtime_claude_error.protocol_error "assistant content" "replayed complete block changed"
  | None ->
      let held = List.find_opt (fun (held : partial_block) ->
        Some held.message_id = message_id && held.channel = channel
        && (match held.phase with Streaming | Wire_stopped -> true
             | Envelope_complete | Content_closed -> false)
        && (if text = "" then Buffer.length held.buffer = 0
            else Buffer.length held.buffer > 0)) partial.blocks in
      let* () = match held with
      | Some held ->
          let prefix = Buffer.contents held.buffer in
          if not (String.starts_with ~prefix text) then
            Runtime_claude_error.protocol_error "assistant content" "complete block conflicts with streamed content"
          else begin
            let remaining = String.sub text (String.length prefix)
                (String.length text - String.length prefix) in
            emit_content ~on_stream_event ~response_emitted ~message_id
              ~block:held.identity channel remaining;
            Buffer.add_string held.buffer remaining;
            (match held.phase with
             | Streaming -> held.phase <- Envelope_complete
             | Wire_stopped -> close_partial ~on_stream_event held
             | Envelope_complete | Content_closed -> ());
            Ok ()
          end
      | None ->
          let block = Runtime_claude_stream_event.Assistant_block {uuid; ordinal} in
          emit_content ~on_stream_event ~response_emitted ~message_id ~block channel text;
          if text <> "" then Runtime_claude_stream_event.emit_stream_event on_stream_event
            (Runtime_claude_stream_event.Content_block_stopped {block; channel});
          Ok () in
      Hashtbl.add partial.completed_envelopes envelope (channel, text);
      Ok ()
;;

type input_observer =
  { input_state : Input_attribution.t
  ; on_input_observation : (Input_attribution.observation -> unit) option
  }

let emit_input_observation observer observation =
  match observer.on_input_observation with
  | None -> ()
  | Some emit ->
      (try emit observation with
       | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn -> Log.Runtime_agent.warn "Claude Code input observation callback raised (error=%s)"
           (Printexc.to_string exn))
;;

let observe_input observer ~session_id ~frame fields =
  match observer.on_input_observation with
  | None -> ()
  | Some _ ->
      Option.iter (emit_input_observation observer)
        (Input_attribution.observe observer.input_state ~session_id ~frame fields)
;;

let input_frame_uuid fields =
  match List.assoc_opt "uuid" fields with Some (`String value) -> Some value | _ -> None
;;

let observe_partial_input observer ~session_id fields =
  match observer.on_input_observation with
  | None -> ()
  | Some _ ->
  let uuid = input_frame_uuid fields in
  let frame = match List.assoc_opt "event" fields with
    | Some (`Assoc event) ->
        (match List.assoc_opt "type" event with
         | Some (`String "message_start") ->
             (match List.assoc_opt "message" event with
              | Some (`Assoc message) ->
                  (match List.assoc_opt "id" message with
                   | Some (`String message_id) -> Some (Input_attribution.Partial_start {uuid;message_id})
                   | _ -> None)
              | _ -> None)
         | Some (`String "message_stop") -> Some (Input_attribution.Partial_stop {uuid})
         | Some (`String "ping") -> None
         | Some (`String _) -> Some (Input_attribution.Partial_fragment {uuid})
         | _ -> None)
    | _ -> None in
  (* Root ownership is explicit in the SDK envelope. The older content parser
     accepts unscoped partial starts; those cannot leave an old root cursor
     alive for the next unstamped fragment. No authored bytes are changed. *)
  match Runtime_claude_frame.assistant_scope ~stage:"input attribution scope" fields, frame with
  | Ok Runtime_claude_frame.Root_response, Some frame -> observe_input observer ~session_id ~frame fields
  | (Ok (Runtime_claude_frame.Child_response _) | Error _), Some (Input_attribution.Partial_start {message_id;_}) ->
      Input_attribution.unowned_response_start observer.input_state ~message_id
  | (Ok (Runtime_claude_frame.Child_response _) | Error _), Some (Partial_fragment _ | Partial_stop _ | Assistant _ | Result _)
  | (Ok Runtime_claude_frame.Root_response | Ok (Runtime_claude_frame.Child_response _) | Error _), None -> ()
;;
