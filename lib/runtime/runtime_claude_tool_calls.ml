open Runtime_claude_error.Shared_json
open Result.Syntax

(* Claude Code reads two keys from a tools/list entry's [_meta]
   (code.claude.com/docs/en/mcp):

   - ["anthropic/alwaysLoad"]: it keeps that one tool's definition in context
     instead of behind tool search, whatever [ENABLE_TOOL_SEARCH] says. It is
     written only for a tool whose declaration loads it upfront.
   - ["anthropic/maxResultSizeChars"]: the result size above which Claude Code
     writes the result to a file instead of passing it inline. It is written
     only for a tool whose result MASC bounds ([Bounded_bytes]), with that
     bound: UTF-8 characters never outnumber their bytes, so the byte
     ceiling is a safe character count. A tool declared [Unbounded] keeps
     the client's own threshold.

   A tool with neither is sent as it was before, with no [_meta]. *)
let dynamic_tool_meta (tool : Runtime_claude_turn.dynamic_tool) =
  let always_load =
    match tool.Runtime_claude_turn.loading with
    | Runtime_official_client_tool.Upfront -> [ "anthropic/alwaysLoad", `Bool true ]
    | Runtime_official_client_tool.On_demand -> []
  in
  let max_result_size =
    match tool.Runtime_claude_turn.result_bound with
    | Runtime_official_client_tool.Bounded_bytes bytes ->
      [ "anthropic/maxResultSizeChars", `Int bytes ]
    | Runtime_official_client_tool.Unbounded -> []
  in
  match always_load @ max_result_size with
  | [] -> None
  | meta -> Some (`Assoc meta)
;;

(* Claude Code sends the calls of a tool with [readOnlyHint] beside other
   read-only calls. For any other tool it sends the next call of the same
   message only after it has the answer to this one
   (code.claude.com/docs/en/mcp). Measured on 2.1.354 with three calls in one
   message, each answered after 3 s: without the hint the second request came
   after the first answer, and with it all three came within 10 ms.

   The hint says that the tool changes nothing, so it is written only for a
   tool whose producer declares that of every call. *)
let dynamic_tool_annotations (tool : Runtime_claude_turn.dynamic_tool) =
  match tool.Runtime_claude_turn.call_effect with
  | Agent_core.Tool.Always Read_only -> Some (`Assoc [ "readOnlyHint", `Bool true ])
  | Always Effect_possible | By_input _ -> None
;;

(* What a tools/list entry carries beside the name, description and schema. *)
let dynamic_tool_client_members tool =
  List.filter_map
    (fun (name, value) -> Option.map (fun value -> name, value) value)
    [ "annotations", dynamic_tool_annotations tool; "_meta", dynamic_tool_meta tool ]
;;

let dynamic_tool_spec (tool : Runtime_claude_turn.dynamic_tool) =
  `Assoc
    ([ "name", `String tool.Runtime_claude_turn.name
     ; "description", `String tool.Runtime_claude_turn.description
     ; "inputSchema", tool.Runtime_claude_turn.input_schema
     ]
     @ dynamic_tool_client_members tool)
;;

(* The name, description and schema sum is shared with Codex. Claude Code also
   gets members that only some tools have, so their bytes are added here: a
   surface size that leaves out part of what is sent cannot be checked against
   the request window (#27427). *)
let dynamic_tool_bytes tools =
  let client_member_bytes tool =
    List.fold_left
      (fun acc (_, value) -> acc + String.length (Yojson.Safe.to_string value))
      0
      (dynamic_tool_client_members tool)
  in
  List.fold_left
    (fun acc tool -> acc + client_member_bytes tool)
    (Runtime_official_client_tool.dynamic_tool_bytes tools)
    tools
;;

let find_dynamic_tool tools name =
  List.find_opt (fun (tool : Runtime_claude_turn.dynamic_tool) -> String.equal tool.Runtime_claude_turn.name name) tools
;;

type io =
  { send : Yojson.Safe.t -> unit
  ; send_context : on_write_start:(unit -> unit) -> Yojson.Safe.t -> (unit, Runtime_claude_error.error) result
        (* The same line write, admitted once more after the encoding. *)
  ; receive : unit -> (Yojson.Safe.t, Runtime_claude_error.error) result
  }

let send_control_success io ~request_id response =
  io.send
    (`Assoc
       [ "type", `String "control_response"
       ; ( "response"
         , `Assoc
             [ "subtype", `String "success"
             ; "request_id", `String request_id
             ; "response", response
             ] )
       ])
;;

let send_control_error io ~request_id detail =
  io.send
    (`Assoc
       [ "type", `String "control_response"
       ; ( "response"
         , `Assoc
             [ "subtype", `String "error"
             ; "request_id", `String request_id
             ; "error", `String detail
             ] )
       ])
;;

(* One MASC tool call, from the frame that asks for it until its answer is
   taken. *)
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

(* Tool calls need a turn to run in, so only an admitted turn has them. *)
type control_phase =
  | Before_turn_admission
  | Turn_admitted of turn_tools

let send_control_response
      io
      ~control_phase
      ~stage
      ~tool_effect_attempted
      response
  =
  try
    response ();
    Ok ()
  with
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Idle_timeout _ as exn -> raise exn
  | Eio.Time.Timeout as exn -> raise exn
  | exn ->
    let detail = Printexc.to_string exn in
    (match control_phase with
     | Before_turn_admission -> Runtime_claude_error.protocol_error stage detail
     | Turn_admitted _ ->
       Error
         (Runtime_claude_error.Turn_transport_interrupted
            { stage; tool_effect_attempted; detail }))
;;

let control_phase_label = function
  | Before_turn_admission -> "before_turn_admission"
  | Turn_admitted _ -> "turn_admitted"
;;

(* Claude Code reconnects its SDK MCP server on the first message of a turn and
   gives the initialize, notifications/initialized and tools/list round trips
   30 seconds. Past that it runs the turn without MASC tools and records
   TOOLS_LIST_FAILED only in its own transcript (#59455). One line per handshake
   step carries two wall-clock milliseconds: read_at_ms, once the request line
   has been read and parsed, and answered_at_ms, once the kernel holds the
   whole answer in the client's stdin, not once the client has read it. Laid next to the client transcript's
   enqueue and dequeue times, a late read_at_ms puts the wait before MASC
   reached the request, and a large handler_ms puts it inside the answer. Tool
   calls are not handshake steps. The handshake runs after the prompt, so
   [log_prompt_written] marks where that clock starts on MASC's side. *)
let handshake_step_label = function
  | Runtime_official_client_mcp.Initialize -> Some "initialize"
  | Runtime_official_client_mcp.Initialized_notification ->
    Some "notifications/initialized"
  | Runtime_official_client_mcp.Tools_list -> Some "tools/list"
  | Runtime_official_client_mcp.Tools_call
  | Runtime_official_client_mcp.Other_notification
  | Runtime_official_client_mcp.Unsupported_request -> None
;;

let log_handshake_step
      ~session_id
      ~control_phase
      ~request
      ~read_at_ms
      ~answered_at_ms
  =
  match handshake_step_label request with
  | None -> ()
  | Some step ->
    Log.Runtime_agent.info
      "Claude Code SDK MCP handshake step: session_id=%s step=%s phase=%s \
       read_at_ms=%d answered_at_ms=%d handler_ms=%d"
      session_id
      step
      (control_phase_label control_phase)
      read_at_ms
      answered_at_ms
      (answered_at_ms - read_at_ms)
;;

(* written_at_ms: the prompt line has been written to the client's stdin.
   reading_from_ms: the turn's own callbacks have returned and MASC starts
   reading the client's frames. A gap between the two is MASC's own work, not
   time spent waiting for its turn on the scheduler. *)
let log_prompt_written ~session_id ~written_at_ms ~reading_from_ms =
  Log.Runtime_agent.info
    "Claude Code prompt written: session_id=%s written_at_ms=%d \
     reading_from_ms=%d callbacks_ms=%d"
    session_id
    written_at_ms
    reading_from_ms
    (reading_from_ms - written_at_ms)
;;

(* The control channel and the MCP payload have different reply rules and the
   two must not be conflated. An MCP notification carries no id and so produces
   no JSON-RPC response, but the client wraps *every* MCP message in a
   control_request that carries a [request_id] and blocks until that id is
   answered. Returning without sending anything therefore parks the client
   forever: it waits for the control_response, MASC waits for the next message,
   and the turn ends only when its owner cancels it.

   Measured against the real client (2.1.226): with the notification unanswered
   the turn stops after `notifications/initialized` and never reaches a result;
   answering it with an empty payload lets the same turn run tools/list -> init
   -> result in 5.2s. Every other variable held. *)
let send_mcp_answer io ~control_phase ~request_id (dispatch : Runtime_official_client_mcp.dispatch) =
  let control_payload =
    match dispatch.response with
    | Some mcp_response -> `Assoc [ "mcp_response", mcp_response ]
    | None -> `Assoc []
  in
  send_control_response
    io
    ~control_phase
    ~stage:"control success response"
    ~tool_effect_attempted:dispatch.tool_called
    (fun () -> send_control_success io ~request_id control_payload)
;;

(* Claude Code sends the read-only calls of one message without waiting for the
   first answer ([dynamic_tool_annotations]). Each call therefore runs in its
   own fiber while the frames are still read, in the order the tools declare. *)
let start_tool_call turn (tool : Runtime_claude_turn.dynamic_tool) call =
  Hashtbl.replace turn.unanswered call.control_request_id call;
  let { Runtime_official_client_mcp.name; call_id; arguments; withdrawal; _ } =
    call.call
  in
  Runtime_tool_overlap.admit turn.overlap (tool.Runtime_claude_turn.execution_mode arguments) (fun () ->
    let ask_host () =
      try
        Runtime_tool_withdrawal.during withdrawal (fun () ->
          tool.Runtime_claude_turn.call ~call_id arguments)
      with
      | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        Log.Runtime_agent.warn
          "Claude Code MCP tool handler raised (tool=%s error=%s)"
          name
          (Printexc.to_string exn);
        { Runtime_claude_turn.success = false
        ; content = "MASC tool handler raised"
        ; content_blocks = None; abort_turn = None; on_response_sent = None
        }
    in
    let is_withdrawn () = Runtime_tool_withdrawal.is_withdrawn withdrawal in
    (* Asked first: the host keeps the word that the call did not run for the
       next turn, also when this one is ending. *)
    if is_withdrawn ()
    then call, Withdrawn_before_start (ask_host ())
    else if Option.is_some turn.stop || not turn.client_listening
    then call, Not_started
    else (
      Runtime_claude_stream_event.emit_stream_event
        turn.on_stream_event
        (Runtime_claude_stream_event.Dynamic_tool_started { call_id; tool_name = name; arguments });
      (* The client can take the call back while its start is told. *)
      let withdrawn_meanwhile = is_withdrawn () in
      let result = ask_host () in
      (* Set here and not where the answer is taken: the calls that wait for
         this one start as soon as it returns. *)
      Option.iter
        (fun stop ->
           turn.stop
           <- Some
                (match turn.stop with
                 | None -> stop
                 | Some previous ->
                   Runtime_official_client_tool.prefer_host_stop ~previous stop))
        result.Runtime_claude_turn.abort_turn;
      Runtime_claude_stream_event.emit_stream_event turn.on_stream_event (Runtime_claude_stream_event.Dynamic_tool_finished { call_id });
      call, if withdrawn_meanwhile then Withdrawn_before_start result else Returned result))
;;

(* Only the fiber that reads the client's frames gets here, so one answer is
   written at a time. An answer nobody waits for is not marked as delivered:
   the host would then drop the copy that it keeps for the next turn. It is
   written only when the control request still waits for it. *)
let settle_tool_call io turn (call, finished) =
  Hashtbl.remove turn.unanswered call.control_request_id;
  Fun.protect ~finally:call.call.release @@ fun () ->
  let unheard = call.withdrawn || not turn.client_listening in
  let answer (result : Runtime_claude_turn.dynamic_tool_result) =
    call.call.answer
      (Some
         { Runtime_official_client_mcp.success = result.success
         ; content = result.content
         ; content_blocks = result.content_blocks
         })
  in
  let send dispatch =
    send_mcp_answer
      io
      ~control_phase:(Turn_admitted turn)
      ~request_id:call.control_request_id
      dispatch
  in
  match finished with
  | Not_started -> Ok ()
  | Withdrawn_before_start result ->
    (* A turn that is ending answers no call that did not start. *)
    if unheard || Option.is_some turn.stop
    then Ok ()
    else send { (answer result) with Runtime_official_client_mcp.tool_called = false }
  | Returned result ->
    turn.returned <- turn.returned + 1;
    if unheard
    then Ok ()
    else
      let* () = send (answer result) in
      if not (Runtime_tool_withdrawal.is_withdrawn call.call.withdrawal)
      then
        Runtime_official_client_tool.notify_response_sent
          (Runtime_official_client_tool.response_observer Mcp result);
      Ok ()
;;

let rec settle_tool_calls io turn =
  match Runtime_tool_overlap.next_answer turn.overlap with
  | None -> Ok ()
  | Some finished ->
    let* () = settle_tool_call io turn finished in
    settle_tool_calls io turn
;;

(* [Error Stopped_by_host] when a call asked the host to end the turn. Every
   call that started has finished by then. *)
let settle_turn_tools io turn ~assistant_usage =
  let* () = settle_tool_calls io turn in
  match turn.stop with
  | None -> Ok ()
  | Some stop ->
    Error (Runtime_claude_error.Stopped_by_host { stop; latest_request_input = assistant_usage.Runtime_claude_turn.newest_input })
;;

(* The next frame of the admitted turn. The answers of calls that finish
   meanwhile are written on the way, and a stop ends the turn. *)
let rec receive_turn_frame io turn ~assistant_usage =
  let* () =
    match turn.stop with
    | None -> Ok ()
    | Some _ -> settle_turn_tools io turn ~assistant_usage
  in
  match Runtime_tool_overlap.next turn.overlap with
  | Runtime_tool_overlap.Frame frame -> Ok frame
  | Reading_ended error -> Error error
  | Answer finished ->
    let* () = settle_tool_call io turn finished in
    receive_turn_frame io turn ~assistant_usage
;;

let with_turn_tools io ~assistant_usage ~on_stream_event run =
  Eio.Switch.run (fun sw ->
    let turn =
      { overlap = Runtime_tool_overlap.create ~sw ~read:io.receive
      ; unanswered = Hashtbl.create 8
      ; on_stream_event
      ; returned = 0
      ; stop = None
      ; client_listening = true
      }
    in
    (* If reading or writing the control channel fails, some replies never
       reach settle_tool_call. No reply can follow the end of this turn. *)
    Fun.protect
      ~finally:(fun () ->
        Hashtbl.iter (fun _ pending -> pending.call.release ()) turn.unanswered)
    @@ fun () ->
    let result =
      run { io with receive = (fun () -> receive_turn_frame io turn ~assistant_usage) } turn
    in
    (* The client can exit or break the protocol while calls run. Their effects
       are already under way, so they finish before the turn is given up. *)
    turn.client_listening <- false;
    let* () = settle_tool_calls io turn in
    result)
;;

let handle_control_request
      io
      ~session_id
      ~control_phase
      ~mcp_session
      ~tools
      fields
  =
  let read_at_ms = Time_compat.now_ms () in
  let stage = "control request" in
  let* request_id = required_string stage "request_id" fields in
  let* request = required_member stage "request" fields in
  let* request_fields = assoc_at stage request in
  let* subtype = required_string stage "subtype" request_fields in
  match subtype with
  | "mcp_message" ->
    let* server_name = required_string stage "server_name" request_fields in
    if server_name <> Runtime_claude_turn.mcp_server_name
    then
      let detail = Printf.sprintf "unknown SDK MCP server %S" server_name in
      let* () =
        send_control_response
          io
          ~control_phase
          ~stage:"control error response"
          ~tool_effect_attempted:false
          (fun () -> send_control_error io ~request_id detail)
      in
      Error (Runtime_claude_error.Unsupported_control_request subtype)
    else
      let* message = required_member stage "message" request_fields in
      let* received =
        Runtime_official_client_mcp.receive_message
          ~session:mcp_session
          ~server_name:Runtime_claude_turn.mcp_server_name
          ~tool_specs:(fun () -> List.map dynamic_tool_spec tools)
          message
        |> Result.map_error (fun { Runtime_official_client_mcp.stage; detail } ->
          Runtime_claude_error.Protocol_error { stage; detail })
      in
      (match received, control_phase with
       | Runtime_official_client_mcp.Answered dispatch, (Before_turn_admission | Turn_admitted _) ->
         let* () = send_mcp_answer io ~control_phase ~request_id dispatch in
         log_handshake_step
           ~session_id
           ~control_phase
           ~request:dispatch.request
           ~read_at_ms
           ~answered_at_ms:(Time_compat.now_ms ());
         Ok ()
       | Tool_call call, Before_turn_admission ->
         call.release ();
         Runtime_claude_error.protocol_error
           "MCP tools/call"
           "tool calls are not admitted before the owning turn is durable"
       | Tool_call call, Turn_admitted turn ->
         (match find_dynamic_tool tools call.name with
          | None ->
            Fun.protect ~finally:call.release @@ fun () ->
            Runtime_tool_withdrawal.during call.withdrawal (fun () ->
              send_mcp_answer io ~control_phase ~request_id (call.answer None))
          | Some tool ->
            start_tool_call
              turn
              tool
              { control_request_id = request_id; call; withdrawn = false };
            Ok ()))
  | unsupported ->
    let* () =
      send_control_response
        io
        ~control_phase
        ~stage:"control error response"
        ~tool_effect_attempted:false
        (fun () ->
          send_control_error
            io
            ~request_id
            (Printf.sprintf "MASC does not support control request %S" unsupported))
    in
    Error (Runtime_claude_error.Unsupported_control_request unsupported)
;;

(* Claude Code withdraws a control request it sent when the call behind it is
   aborted, for example an MCP tool call it stopped waiting for. Like the
   official SDK host, MASC writes nothing back for it. A withdrawn call that
   has not started does not start, and the host keeps the word that it did not
   for the next turn. One that is running finishes, because its
   effect may already be under way, and its answer is not written. What it still
   waits for before its effect ends ([Runtime_tool_withdrawal.wait]). *)
let observe_control_cancel_request ~control_phase fields =
  let* request_id =
    required_string "control cancel request" "request_id" fields
  in
  let unanswered =
    match control_phase with
    | Before_turn_admission -> None
    | Turn_admitted turn -> Hashtbl.find_opt turn.unanswered request_id
  in
  (match unanswered with
   | None ->
     Log.Runtime_agent.info
       "Claude Code withdrew control request %s after MASC answered it"
       request_id
   | Some call ->
     call.withdrawn <- true;
     Runtime_tool_withdrawal.withdraw call.call.withdrawal;
     Log.Runtime_agent.info
       "Claude Code withdrew control request %s before MASC answered it (tool=%s)"
       request_id
       call.call.name);
  Ok ()
;;
