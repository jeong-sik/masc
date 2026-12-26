(** Answers the control requests Claude Code sends: MASC's tools over MCP, their calls, and the handshake. *)

val dynamic_tool_spec : Runtime_claude_turn.dynamic_tool -> Yojson.Safe.t
(** One [tools/list] entry as the MCP server answers Claude Code
    (code.claude.com/docs/en/mcp). Its [_meta] carries
    ["anthropic/alwaysLoad": true] for an {!Runtime_official_client_tool.Upfront}
    tool, which exempts it from Claude Code's tool search, and
    ["anthropic/maxResultSizeChars": n] for a
    {!Runtime_official_client_tool.Bounded_bytes} [n] tool. A tool with
    neither carries no [_meta]. Its [annotations] carry
    ["readOnlyHint": true] for a tool declared [Always Read_only], which lets
    Claude Code send its calls beside other read-only calls; other tools carry
    no [annotations]. *)

val dynamic_tool_bytes : Runtime_claude_turn.dynamic_tool list -> int
(** Bytes the tool declarations occupy in the request this process builds: each
    name, description and serialized input schema, plus the serialized
    [annotations] and [_meta] of a tool that carries them. Not provider tokens: it bounds the
    request, it does not price it. *)

type io =
  { send : Yojson.Safe.t -> unit
  ; send_context : on_write_start:(unit -> unit) -> Yojson.Safe.t -> (unit, Runtime_claude_error.error) result
        (* The same line write, admitted once more after the encoding. *)
  ; receive : unit -> (Yojson.Safe.t, Runtime_claude_error.error) result
  }

type tool_call =
  { control_request_id : string
  ; call : Runtime_official_client_mcp.tool_call
  ; mutable withdrawn : bool
  }

type finished_tool_call =
  | Not_started
  | Withdrawn_before_start of Runtime_claude_turn.dynamic_tool_result
    (* What the host answers for a call that it did not start. A client that
       cancelled the MCP request still waits for an answer to the control request
       that carried it. *)
  | Returned of Runtime_claude_turn.dynamic_tool_result

type turn_tools =
  { overlap : (Yojson.Safe.t, Runtime_claude_error.error, tool_call * finished_tool_call) Runtime_tool_overlap.t
  ; unanswered : (string, tool_call) Hashtbl.t
  ; on_stream_event : (Runtime_claude_stream_event.stream_event -> unit) option
  ; mutable returned : int
  ; mutable stop : Runtime_claude_turn.host_stop option
  ; mutable client_listening : bool
    (* [false] once the client's turn is over: no call starts and no answer is
       written after that. *)
  }

type control_phase =
  | Before_turn_admission
  | Turn_admitted of turn_tools

val log_prompt_written : session_id:string -> written_at_ms:int -> reading_from_ms:int -> unit

val settle_turn_tools :
  io -> turn_tools -> assistant_usage:Runtime_claude_turn.assistant_usage ->
  (unit, Runtime_claude_error.error) result

val with_turn_tools :
  io -> assistant_usage:Runtime_claude_turn.assistant_usage ->
  on_stream_event:(Runtime_claude_stream_event.stream_event -> unit) option ->
  (io -> turn_tools -> ('a, Runtime_claude_error.error) result) ->
  ('a, Runtime_claude_error.error) result

val handle_control_request :
  io -> session_id:string -> control_phase:control_phase ->
  mcp_session:Runtime_official_client_mcp.session ->
  tools:Runtime_claude_turn.dynamic_tool list -> (string * Yojson.Safe.t) list ->
  (unit, Runtime_claude_error.error) result

val observe_control_cancel_request :
  control_phase:control_phase -> (string * Yojson.Safe.t) list ->
  (unit, Runtime_claude_error.error) result
