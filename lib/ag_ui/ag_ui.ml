(** AG-UI Protocol — Agent-User Interface Event Bridge

    Translates MASC internal events to AG-UI protocol format (CopilotKit standard).
    AG-UI sits at Layer 1 (Agent↔User) complementing MCP (Layer 2) and A2A (Layer 3).

    Event categories:
    - Lifecycle: RUN_STARTED, RUN_FINISHED, RUN_ERROR
    - Text: TEXT_MESSAGE_START, TEXT_MESSAGE_CONTENT, TEXT_MESSAGE_END
    - Tool: TOOL_CALL_START, TOOL_CALL_ARGS, TOOL_CALL_END
    - Custom: CUSTOM (MASC-specific events)

    The frame types and their JSON are generated from
    lib/keeper_chat_wire/keeper_chat_wire.atd, the definition native clients
    are generated from too.

    @see https://docs.ag-ui.com/concepts/events
    @since 2.60.0 *)

module Wire = Keeper_chat_wire.Keeper_chat_wire_t
module Wire_json = Keeper_chat_wire.Keeper_chat_wire_j

type response_identity = { response_generation : int; response_scope : int }

type text_response =
  | Server_text
  | Observed_response of response_identity

type role = Wire.role = Developer | System | Assistant | User

type custom_name = Wire.custom_name

type event = Wire.frame

type tool_stream_occurrence =
  { stream_scope : int
  ; provider_message_id : string option
  ; block_index : int
  }

type tool_call =
  { run_id : string
  ; turn : int
  ; occurrence : tool_stream_occurrence
  ; provider_tool_call_id : string option
  }

type message_author =
  | Provider_scope of int
  | Server_written

type text_message =
  { message_run_id : string
  ; message_turn : int
  ; author : message_author
  }

type reasoning =
  { reasoning_run_id : string
  ; reasoning_turn : int
  ; response : response_identity
  ; block_index : int
  }

(* Rounding, not truncation, so a whole-millisecond time read back as
   seconds ([ms /. 1000.]) gives the same frame again. *)
let timestamp_ms seconds = Float.to_int (Float.round (seconds *. 1000.))

(* masc's fields ride in metadata.masc (RFC-agui-1-0-conformance D2):
   AG-UI 1.0 gives threadId and runId to RUN_STARTED and RUN_FINISHED only. *)
let frame_metadata ~thread_id ?run_id () : Wire.frame_metadata = { masc = { thread_id; run_id } }

let tool_call_id (call : tool_call) =
  Printf.sprintf "keeper-tool-%s-%d-%d-%d" call.run_id call.turn
    call.occurrence.stream_scope call.occurrence.block_index

let text_message_id { message_run_id; message_turn; author } =
  match author with
  | Provider_scope scope ->
    Printf.sprintf "keeper-message-%s-%d-%d" message_run_id message_turn scope
  | Server_written -> Printf.sprintf "keeper-message-%s-%d-server" message_run_id message_turn

let reasoning_id { reasoning_run_id; reasoning_turn; response; block_index } =
  Printf.sprintf "keeper-reasoning-%s-%d-%d-%d" reasoning_run_id reasoning_turn
    response.response_scope block_index

let reasoning_metadata ~thread_id (r : reasoning) : Wire.reasoning_metadata =
  { masc =
      { thread_id
      ; run_id = Some r.reasoning_run_id
      ; reasoning_response =
          { content_generation = r.response.response_generation
          ; stream_scope = r.response.response_scope
          }
      ; thinking_block_index = r.block_index
      }
  }

let tool_metadata ~thread_id (call : tool_call) : Wire.tool_metadata =
  { masc =
      { thread_id
      ; run_id = Some call.run_id
      ; tool_stream_scope = call.occurrence.stream_scope
      ; provider_message_id = call.occurrence.provider_message_id
      ; provider_tool_call_id = call.provider_tool_call_id
      ; tool_call_block_index = call.occurrence.block_index
      }
  }

type run_outcome = Wire.run_outcome_kind = Run_succeeded | Run_cancelled

let protocol_version = "1.0"
let keeper_thread_id keeper_name = "keeper:" ^ keeper_name

let run_started ?(timestamp = Time_compat.now ()) ~thread_id ~run_id ~acceptance () : event =
  let timestamp = timestamp_ms timestamp in
  Run_started
    { timestamp; thread_id; run_id; protocol_version; metadata = Some { masc = acceptance } }

let events_run_started ?(timestamp = Time_compat.now ()) ~thread_id ~run_id () : event =
  let timestamp = timestamp_ms timestamp in
  Run_started { timestamp; thread_id; run_id; protocol_version; metadata = None }

let run_finished ?(timestamp = Time_compat.now ()) ~thread_id ~run_id ~outcome () : event =
  let timestamp = timestamp_ms timestamp in
  Run_finished { timestamp; thread_id; run_id; outcome = { kind = outcome } }

let run_error ?(timestamp = Time_compat.now ()) ~message ?code () : event =
  let timestamp = timestamp_ms timestamp in
  if String.equal (String.trim message) "" then
    invalid_arg "AG-UI RUN_ERROR requires a non-empty top-level message";
  Run_error { timestamp; message; code }

let with_run_id ~run_id (event : event) : event =
  match event with
  | Run_started started -> Run_started { started with run_id }
  | Run_finished finished -> Run_finished { finished with run_id }
  | Run_error _ | Text_message_start _ | Text_message_content _ | Text_message_end _
  | Reasoning_start _ | Reasoning_message_start _ | Reasoning_message_content _
  | Reasoning_message_end _ | Reasoning_end _ | Tool_call_start _ | Tool_call_args _
  | Tool_call_end _ | Messages_snapshot _ | Custom _ -> event

let text_message_start ?(timestamp = Time_compat.now ()) ~thread_id ?run_id ~message_id ~role ()
  : event =
  let timestamp = timestamp_ms timestamp in
  Text_message_start { timestamp; message_id; role; metadata = frame_metadata ~thread_id ?run_id () }

(* textResponse names the observed provider response; server text carries
   none. The wire names the two numbers content_generation and stream_scope;
   Ag_ui.response_identity calls them response_generation and
   response_scope. *)
let text_message_content ?(timestamp = Time_compat.now ()) ~thread_id ?run_id ~message_id
    ~text_response ~delta () : event =
  let timestamp = timestamp_ms timestamp in
  let response =
    match text_response with
    | Server_text -> None
    | Observed_response { response_generation; response_scope } ->
      Some { Wire.content_generation = response_generation; stream_scope = response_scope }
  in
  let metadata : Wire.text_content_metadata =
    { masc = { thread_id; run_id; text_response = response } }
  in
  Text_message_content { timestamp; message_id; delta; metadata }

let text_message_end ?(timestamp = Time_compat.now ()) ~thread_id ?run_id ~message_id () : event =
  let timestamp = timestamp_ms timestamp in
  Text_message_end { timestamp; message_id; metadata = frame_metadata ~thread_id ?run_id () }

let reasoning_boundary ~timestamp ~thread_id r : Wire.reasoning_boundary =
  { timestamp = timestamp_ms timestamp
  ; message_id = reasoning_id r
  ; metadata = reasoning_metadata ~thread_id r
  }

let reasoning_start ?(timestamp = Time_compat.now ()) ~thread_id r : event =
  Reasoning_start (reasoning_boundary ~timestamp ~thread_id r)

let reasoning_message_start ?(timestamp = Time_compat.now ()) ~thread_id r : event =
  Reasoning_message_start
    { timestamp = timestamp_ms timestamp
    ; message_id = reasoning_id r
    ; role = Reasoning
    ; metadata = reasoning_metadata ~thread_id r
    }

let reasoning_message_content ?(timestamp = Time_compat.now ()) ~thread_id ~delta r : event =
  Reasoning_message_content
    { timestamp = timestamp_ms timestamp
    ; message_id = reasoning_id r
    ; delta
    ; metadata = reasoning_metadata ~thread_id r
    }

let reasoning_message_end ?(timestamp = Time_compat.now ()) ~thread_id r : event =
  Reasoning_message_end (reasoning_boundary ~timestamp ~thread_id r)

let reasoning_end ?(timestamp = Time_compat.now ()) ~thread_id r : event =
  Reasoning_end (reasoning_boundary ~timestamp ~thread_id r)

let tool_call_start ?(timestamp = Time_compat.now ()) ~thread_id ~tool_call_name call : event =
  let timestamp = timestamp_ms timestamp in
  Tool_call_start
    { timestamp; tool_call_id = tool_call_id call; tool_call_name
    ; metadata = tool_metadata ~thread_id call }

let tool_call_args ?(timestamp = Time_compat.now ()) ~thread_id call ~delta : event =
  let timestamp = timestamp_ms timestamp in
  Tool_call_args
    { timestamp; tool_call_id = tool_call_id call; delta
    ; metadata = tool_metadata ~thread_id call }

let tool_call_end ?(timestamp = Time_compat.now ()) ~thread_id call : event =
  let timestamp = timestamp_ms timestamp in
  Tool_call_end
    { timestamp; tool_call_id = tool_call_id call; metadata = tool_metadata ~thread_id call }

let custom ?(timestamp = Time_compat.now ()) ~thread_id ?run_id ~name value : event =
  let timestamp = timestamp_ms timestamp in
  Custom { timestamp; name; value; metadata = frame_metadata ~thread_id ?run_id () }

type snapshot_message =
  | User_message of {
      id : string;
      content : string;
    }
  | Assistant_message of {
      id : string;
      content : string;
    }
  | Assistant_tool_call of {
      id : string;
      tool_call_id : string;
      name : string;
      arguments : string;
    }
  | System_message of {
      id : string;
      content : string;
    }

let snapshot_message_json = function
  | User_message { id; content } ->
    `Assoc [ "id", `String id; "role", `String "user"; "content", `String content ]
  | Assistant_message { id; content } ->
    `Assoc [ "id", `String id; "role", `String "assistant"; "content", `String content ]
  | Assistant_tool_call { id; tool_call_id; name; arguments } ->
    `Assoc
      [ "id", `String id
      ; "role", `String "assistant"
      ; ( "toolCalls"
        , `List
            [ `Assoc
                [ "id", `String tool_call_id
                ; "type", `String "function"
                ; "function", `Assoc [ "name", `String name; "arguments", `String arguments ]
                ]
            ] )
      ]
  | System_message { id; content } ->
    `Assoc [ "id", `String id; "role", `String "system"; "content", `String content ]

let messages_snapshot ?(timestamp = Time_compat.now ()) messages : event =
  let timestamp = timestamp_ms timestamp in
  Messages_snapshot { timestamp; messages = List.map snapshot_message_json messages }

let tool_call_args_replaced ?timestamp ~thread_id call ~snapshot : event =
  let ({ masc = occurrence } : Wire.tool_metadata) = tool_metadata ~thread_id call in
  let value : Wire.tool_call_args_replaced =
    { thread_id = occurrence.thread_id
    ; run_id = occurrence.run_id
    ; tool_stream_scope = occurrence.tool_stream_scope
    ; provider_message_id = occurrence.provider_message_id
    ; provider_tool_call_id = occurrence.provider_tool_call_id
    ; tool_call_block_index = occurrence.tool_call_block_index
    ; tool_call_id = tool_call_id call
    ; snapshot
    }
  in
  custom ?timestamp ~thread_id ~run_id:call.run_id ~name:Keeper_tool_call_args_replaced
    (Yojson.Safe.from_string (Wire_json.string_of_tool_call_args_replaced value))

let input_part_skipped ?timestamp ~thread_id ~run_id ~message_id (first, rest) : event =
  let value : Wire.input_part_skipped = { message_id; parts = first :: rest } in
  custom ?timestamp ~thread_id ~run_id ~name:Keeper_input_part_skipped
    (Yojson.Safe.from_string (Wire_json.string_of_input_part_skipped value))

let restore_failed ?timestamp ~thread_id ~run_id (value : Wire.restore_failed) : event =
  custom ?timestamp ~thread_id ~run_id ~name:Keeper_restore_failed
    (Yojson.Safe.from_string (Wire_json.string_of_restore_failed value))

let event_to_json (e : event) : Yojson.Safe.t =
  Yojson.Safe.from_string (Wire_json.string_of_frame e)

let event_of_json json : (event, string) result =
  match Wire_json.frame_of_string (Yojson.Safe.to_string json) with
  | event -> Ok event
  | exception (Yojson.Json_error detail | Atdgen_runtime.Oj_run.Error detail) -> Error detail

(* The generated writer's compact JSON has no raw newline, so it is one
   data line. *)
let event_to_sse ?id (e : event) : string =
  Sse_wire.format_event ?id (Wire_json.string_of_frame e)

let chat_event_to_sse ?position (e : event) : string =
  Sse_wire.format_chat_frame ?position (Wire_json.string_of_frame e)

(** Default thread ID for the single-namespace AG-UI bridge. *)
let default_thread_id = "default"

let of_custom ?timestamp ~name (value : Yojson.Safe.t) : event =
  custom ?timestamp ~thread_id:default_thread_id ~name value

