open Runtime_codex_error.Shared_json
open Result.Syntax

(* Every Keeper tool is declared once, deferred unless its declaration
   loads it upfront ([tool.loading]; the server's own default for an absent
   [deferLoading] is false -- openai/codex codex-rs/protocol/src/dynamic_tools.rs).

   The app-server takes two encodings of [dynamicTools] and refuses a mix
   ("dynamic tools must use either canonical or legacy format consistently").
   The legacy one is tagged ["type": "function"] and cannot defer, so the
   canonical one -- no type tag -- is written here.

   Deferring means the app-server holds the schema until the model reaches
   for that tool, instead of every schema riding in the model's context from
   the first token of every turn. Measured 2026-09-16 by driving this
   protocol with 203 probe tools of about 2.7 KB each, reading one request's
   input count (the [total] in thread/tokenUsage/updated sums a turn's
   requests, so reading that inflates every figure by the request count):
   120,205 tokens undeferred against 24,829 deferred, and a tool the model
   calls brings its own schema and nothing else -- +625 for one, +1,680 for
   three.

   The server will not defer a tool whose [namespace] is missing or empty
   ("deferred dynamic tool must include a namespace", "dynamic tool namespace
   must not be empty"), so the word below is written to satisfy that and for
   no other reason. Nothing reads it: dispatch is the tool table in
   [handle_dynamic_tool_call], and giving every tool its own word was
   measured to change nothing. It is not a grouping axis, and masc keeps no
   concept behind it. *)
let dynamic_tool_spec ~isolated (tool : Runtime_codex_turn.dynamic_tool) =
  `Assoc
    ([ "name", `String tool.Runtime_codex_turn.name
     ; "description", `String tool.Runtime_codex_turn.description
     ; "inputSchema", tool.Runtime_codex_turn.input_schema
     ]
     @
     (* An isolated thread takes tools without a namespace only, so none of
        them can be deferred: every schema goes with the first request. *)
     if isolated
     then []
     else
       [ "namespace", `String "masc"
       ; ( "deferLoading"
         , `Bool
             (match tool.Runtime_codex_turn.loading with
              | Runtime_official_client_tool.On_demand -> true
              | Runtime_official_client_tool.Upfront -> false) )
       ])
;;

let find_dynamic_tool tools name =
  List.find_opt (fun (tool : Runtime_codex_turn.dynamic_tool) -> String.equal tool.Runtime_codex_turn.name name) tools
;;

let send_dynamic_tool_response io ~id (result : Runtime_codex_turn.dynamic_tool_result) =
  let success, content_items =
    match Runtime_official_client_tool.codex_content_items
      ~content:result.Runtime_codex_turn.content ~content_blocks:result.Runtime_codex_turn.content_blocks with
    | Ok items -> result.Runtime_codex_turn.success, items
    | Error detail -> false,
        [ `Assoc [ "type", `String "inputText"; "text", `String detail ]
        ; `Assoc [ "type", `String "inputText"; "text",
            `String (Llm_provider.Utf8_sanitize.sanitize result.Runtime_codex_turn.content) ] ]
  in
  io.Runtime_codex_wire.send
    ?on_response_sent:(Runtime_official_client_tool.response_observer Codex result)
    (Runtime_codex_wire.Context Runtime_codex_wire.Dynamic_tool_response)
    (`Assoc
       [ "id", id
       ; "result", `Assoc
           [ "success", `Bool success; "contentItems", `List content_items ]
       ])
;;

let handle_dynamic_tool_call io ~tools ~terminal_tools_closed ~thread_id ~turn_id ~tool_call_count ~tool_effect_attempted
    ~on_stream_event ~id params =
  let stage = "item/tool/call" in
  let* fields = assoc_at stage params in
  let* request_thread_id = required_string stage "threadId" fields in
  let* request_turn_id = required_string stage "turnId" fields in
  let* call_id = required_string stage "callId" fields in
  let* tool_name = required_string stage "tool" fields in
  let* arguments = required_member stage "arguments" fields in
  (* The call's [namespace] field is read by nothing here. What decides
     whether this host answers is the tool table below: a name it does not
     hold is refused, and a name it holds is one it declared itself. The
     namespace could only ever repeat that answer, because this host declares
     one namespace and every call names it back. *)
  if request_thread_id <> thread_id || request_turn_id <> turn_id
  then Runtime_codex_error.protocol_error stage "tool call identity does not match the active turn"
  else if !terminal_tools_closed then (
    (* A terminal tool already completed in this turn. Refuse the call
       without admitting another host effect, so the completed result stays
       the turn's terminal outcome. *)
    send_dynamic_tool_response io ~id
      { Runtime_codex_turn.success = false; content = Tool_guidance.to_string Tool_guidance.Terminal_tool_completed;
        content_blocks = None; abort_turn = None; on_response_sent = None };
    Ok ())
  else
    match find_dynamic_tool tools tool_name with
    | None -> Runtime_codex_error.protocol_error stage (Printf.sprintf "unknown dynamic tool %S" tool_name)
    | Some tool ->
      Runtime_codex_turn.emit_stream_event
        on_stream_event
        (Runtime_codex_turn.Dynamic_tool_started { call_id; tool_name; arguments });
      (match Agent_core.Tool.effect_of tool.Runtime_codex_turn.call_effect arguments with
       | Agent_core.Tool.Read_only -> ()
       | Agent_core.Tool.Effect_possible -> tool_effect_attempted := true);
      let result =
        try tool.Runtime_codex_turn.call ~call_id arguments with
        | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
          Log.Runtime_agent.warn
            "Codex dynamic tool handler raised (tool=%s error=%s)"
            tool_name
            (Printexc.to_string exn);
          { Runtime_codex_turn.success = false
          ; content = "dynamic tool handler raised"
          ; content_blocks = None; abort_turn = None; on_response_sent = None
          }
      in
      (* Closed as soon as the call returns: preparing its answer waits for the
         pool, and a call that arrives meanwhile must find the turn over. *)
      if Option.is_some result.Runtime_codex_turn.abort_turn then terminal_tools_closed := true;
      incr tool_call_count;
      Runtime_codex_turn.emit_stream_event on_stream_event (Runtime_codex_turn.Dynamic_tool_finished { call_id });
      send_dynamic_tool_response io ~id result;
      (match result.Runtime_codex_turn.abort_turn with
       | None -> Ok ()
       | Some stop -> Error (Runtime_codex_error.Stopped_by_host stop))
;;

type settled_tool_call =
  { call_id : string
  ; tool_name : string
  ; arguments : Yojson.Safe.t
  ; response : (Runtime_codex_wire.outbound_frame * Yojson.Safe.t * (unit -> unit) option) option
  ; outcome : (unit, Runtime_codex_error.error) result
  }

let host_stop_of_error = function
  | Runtime_codex_error.Stopped_by_host stop -> Some stop
  | Runtime_codex_error.Account_read_failed _
  | Runtime_codex_error.Invalid_config _ | Runtime_codex_error.Spawn_refused _ | Runtime_codex_error.Reasoning_effort_admission_failed _
  | Runtime_codex_error.Thread_not_isolated
  | Runtime_codex_error.Turn_input_write_failed _ | Runtime_codex_error.Protocol_error _ | Runtime_codex_error.Rpc_error _
  | Runtime_codex_error.Subscription_required _ | Runtime_codex_error.Unsupported_server_request _
  | Runtime_codex_error.Context_window_exceeded _ | Runtime_codex_error.Turn_failed _ | Runtime_codex_error.Turn_interrupted
  | Runtime_codex_error.Runtime_shutting_down | Runtime_codex_error.Process_exited _ | Runtime_codex_error.Timeout _ -> None
;;

let prefer_tool_error ~previous next =
  match host_stop_of_error previous, host_stop_of_error next with
  | None, (None | Some _) -> previous
  | Some previous_stop, Some next_stop ->
    Runtime_codex_error.Stopped_by_host
      (Runtime_official_client_tool.prefer_host_stop ~previous:previous_stop next_stop)
  | Some (Runtime_codex_turn.Terminal_tool_boundary {outcome = Runtime_codex_turn.Terminal_failed _; _}), None -> previous
  | Some (Runtime_codex_turn.Terminal_tool_boundary {outcome = Runtime_codex_turn.Terminal_completed | Runtime_codex_turn.Durable_stimulus_deferred; _}), None -> next
;;

(* Keep the RPC reader alive while tools execute. Codex's functions.exec can
   yield a cell and issue another dynamic call before the first one returns.
   Running a handler in the reader serialized even Concurrent tools, and a
   turn/completed already written by Codex was read only after its cancelled
   tool calls had finished on the host. *)
let with_turn_dispatch io ~terminal_tools_closed
    ~tools ~tool_call_count ~tool_effect_attempted ~on_stream_event
    ~on_undelivered_tool_result ~on_tool_response_confirmed
    ~on_terminal_http_failure ~thread_id ~turn_id run =
    Eio.Switch.run (fun sw ->
      let overlap = Runtime_tool_overlap.create ~sw ~read:io.Runtime_codex_wire.receive in
      let pending () = Runtime_tool_overlap.unanswered overlap in
      let calls = Hashtbl.create 8 in
      let written_responses = Hashtbl.create 8 in
      let completed_calls = Hashtbl.create 8 in
      let vendor_terminal = ref None in
      let vendor_closed = ref false in
      let stopped = ref None in
      let close_delivery () =
        if not !vendor_closed then begin
          vendor_closed := true;
          if pending () > 0 then Runtime_codex_turn.emit_stream_event on_stream_event
            (Runtime_codex_turn.Tool_delivery_closed {pending_tool_calls = pending ()})
        end in
      let dispatch ~id params =
        let stage = "item/tool/call" in
        let* fields = assoc_at stage params in
        let* request_thread = required_string stage "threadId" fields in
        let* request_turn = required_string stage "turnId" fields in
        let* call_id = required_string stage "callId" fields in
        let* tool_name = required_string stage "tool" fields in
        let* arguments = required_member stage "arguments" fields in
        let* tool = match find_dynamic_tool tools tool_name with
          | Some tool -> Ok tool
          | None -> Runtime_codex_error.protocol_error stage (Printf.sprintf "unknown dynamic tool %S" tool_name) in
        if request_thread <> thread_id || request_turn <> turn_id then
          Runtime_codex_error.protocol_error stage "tool call identity does not match the active turn"
        else if Hashtbl.mem calls call_id then
          Runtime_codex_error.protocol_error stage "duplicate dynamic tool call id"
        else begin
          Hashtbl.add calls call_id ();
          Runtime_tool_overlap.admit overlap (tool.Runtime_codex_turn.execution_mode arguments) (fun () ->
            Eio.Fiber.yield ();
            let response = ref None in
            (* Only the consumer writes stdin. The
               worker retains the exact response until that consumer can
               decide whether the vendor turn still exists. *)
            let tool_io = { io with Runtime_codex_wire.send = (fun ?on_write_start:_ ?on_response_sent frame json -> response := Some (frame, json, on_response_sent)) } in
            let outcome =
              if !vendor_closed && Agent_core.Tool.effect_of tool.Runtime_codex_turn.call_effect arguments = Agent_core.Tool.Effect_possible then begin
                send_dynamic_tool_response tool_io ~id
                  {Runtime_codex_turn.success = false; content = "The vendor turn ended before this call started. No execution was attempted. Reassess the request in the next turn.";
                   content_blocks = None; abort_turn = None; on_response_sent = None};
                Ok ()
              end else
                handle_dynamic_tool_call tool_io ~tools ~terminal_tools_closed
                  ~thread_id ~turn_id ~tool_call_count ~tool_effect_attempted
                  ~on_stream_event ~id params in
            {call_id; tool_name; arguments; response = !response; outcome});
          Ok ()
        end
      in
      let settle {call_id; tool_name; arguments; response; outcome} =
        let delivery = match response with
         | None -> Ok ()
         | Some (frame, json, on_response_sent) ->
           let retain () =
             on_undelivered_tool_result
               {thread_id; turn_id; call_id; tool_name; arguments; Runtime_codex_turn.response = json}
             |> Result.map_error (fun detail -> Runtime_codex_error.Protocol_error
                  {stage = "undelivered tool result"; detail}) in
           if !vendor_closed then retain ()
           else
             (try
                io.Runtime_codex_wire.send ?on_response_sent frame json;
                (* A complete stdin write is not provider receipt. Track the
                   written success and wait for the matching server item. *)
                (match json with
                 | `Assoc fields ->
                   (match List.assoc_opt "result" fields with
                    | Some (`Assoc result) ->
                      (match List.assoc_opt "success" result, List.assoc_opt "contentItems" result with
                       | Some (`Bool true), Some (`List _ as content) ->
                         if not (Hashtbl.mem completed_calls call_id) then
                           Hashtbl.replace written_responses call_id (tool_name, arguments, content)
                       | _ -> ())
                    | _ -> ())
                 | _ -> ());
                Ok () with
              | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
              | Idle_timeout seconds ->
                close_delivery ();
                stopped :=
                  Some
                    (Runtime_codex_error.Timeout
                       (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:true));
                retain ()
              | exn ->
                Llm_provider.Reserved_exn.reraise_if_reserved exn;
                close_delivery ();
                stopped := Some (Runtime_codex_error.Turn_input_write_failed (Printexc.to_string exn));
                retain ()) in
        (match delivery with
         | Ok () -> ()
         | Error error -> stopped := Some error);
        (match outcome with
         | Error error ->
           stopped := Some (match !stopped with
             | None -> error
             | Some previous -> prefer_tool_error ~previous error)
         | Ok () -> ())
      in
      let save_terminal ~http_status terminal =
        let http_failure =
          Option.map (fun status -> status, Mtime_clock.now ()) http_status
        in
        close_delivery ();
        vendor_terminal := Some (terminal, http_failure)
      in
      let rec receive () =
        match !vendor_terminal, pending (), !stopped with
        | Some (terminal, http_failure), 0, _ ->
          vendor_terminal := None;
          (match !stopped with
           | Some error -> Error error
           | None ->
               Option.iter
                 (fun (status, received_at) -> on_terminal_http_failure ~status ~received_at)
                 http_failure;
               Ok terminal)
        | None, 0, Some error -> Error error
        | (Some _ | None), _, (Some _ | None) ->
          match Runtime_tool_overlap.next overlap with
          | Frame (Runtime_codex_wire.Server_request {id; method_ = "item/tool/call"; params}) ->
            let* () = dispatch ~id params in
            receive ()
          | Frame (Runtime_codex_wire.Notification {method_ = "turn/completed"; params} as terminal) ->
            (* Only the exact active terminal closes this dispatch scope. A
               foreign or malformed terminal remains the protocol reader's
               responsibility and cannot cancel this Keeper's tools. *)
            let* fields = assoc_at "turn/completed" params in
            let* terminal_thread = required_string "turn/completed" "threadId" fields in
            let* turn = required_member "turn/completed" "turn" fields in
            let* turn_fields = assoc_at "turn/completed.turn" turn in
            let* terminal_turn = required_string "turn/completed.turn" "id" turn_fields in
            if terminal_thread = thread_id && terminal_turn = turn_id then begin
              let http_status =
                match List.assoc_opt "status" turn_fields, List.assoc_opt "error" turn_fields with
                | Some (`String "failed"), Some (`Assoc error) ->
                    let message =
                      match List.assoc_opt "message" error with
                      | Some (`String message) -> String.trim message
                      | Some _ | None -> ""
                    in
                    Runtime_codex_turn_stream.terminal_http_status ~message error
                | _ -> None
              in
              save_terminal ~http_status terminal;
              receive ()
            end else Ok terminal
          | Frame (Runtime_codex_wire.Notification {method_ = "error"; params} as terminal) ->
            let* fields = assoc_at "error notification" params in
            let* will_retry = required_bool "error notification" "willRetry" fields in
            if will_retry then Ok terminal
            else begin
              let http_status =
                match List.assoc_opt "error" fields with
                | Some (`Assoc error)
                  when List.assoc_opt "threadId" fields = Some (`String thread_id)
                       && List.assoc_opt "turnId" fields = Some (`String turn_id) ->
                    (match List.assoc_opt "message" error with
                     | Some (`String message) -> Runtime_codex_turn_stream.terminal_http_status ~message error
                     | Some _ | None -> None)
                | Some _ | None -> None
              in
              save_terminal ~http_status terminal;
              receive ()
            end
          | Frame (Runtime_codex_wire.Notification {method_ = "item/completed"; params} as message) ->
            let field key fields =
              match List.filter (fun (name, _) -> String.equal name key) fields with
              | [(_, value)] -> Some value
              | [] | _ :: _ -> None in
            (match params with
             | `Assoc fields
               when field "threadId" fields = Some (`String thread_id)
                    && field "turnId" fields = Some (`String turn_id) ->
               (match field "item" fields with
                | Some (`Assoc item) when field "type" item = Some (`String "dynamicToolCall") ->
                  (match field "id" item with
                   | Some (`String call_id) when not (Hashtbl.mem completed_calls call_id) ->
                     Hashtbl.add completed_calls call_id ();
                     (match Hashtbl.find_opt written_responses call_id with
                      | Some (tool_name, arguments, content) ->
                        Hashtbl.remove written_responses call_id;
                        (match field "arguments" item, field "contentItems" item with
                         | Some returned_arguments, Some returned_content
                           when field "tool" item = Some (`String tool_name)
                                && field "status" item = Some (`String "completed")
                                && field "success" item = Some (`Bool true)
                                && Yojson.Safe.equal (Yojson.Safe.sort arguments) (Yojson.Safe.sort returned_arguments)
                                && Yojson.Safe.equal (Yojson.Safe.sort content) (Yojson.Safe.sort returned_content) ->
                           on_tool_response_confirmed ~call_id
                         | _ -> ())
                      | None -> ())
                   | _ -> ())
                | _ -> ())
             | _ -> ());
            Ok message
          | Reading_ended error ->
            if pending () > 0 then begin
              close_delivery ();
              if Option.is_none !vendor_terminal then stopped := Some error;
              receive ()
            end else Error error
          | Frame ((Runtime_codex_wire.Response _ | Runtime_codex_wire.Response_error _
              | Runtime_codex_wire.Notification _ | Runtime_codex_wire.Server_request _) as message) -> Ok message
          | Answer settled ->
            settle settled;
            receive ()
      in
      let result = run { io with Runtime_codex_wire.receive } in
      (* An outer protocol error precedes the remaining drain, but an
         already-settled failure may precede that protocol error too. *)
      (match result with
       | Ok _ -> ()
       | Error error ->
         stopped := Some (match !stopped with
           | None -> error
           | Some previous -> prefer_tool_error ~previous error));
      (* Any protocol terminal can return from the outer consumer, including
         a malformed frame or unsupported request. Settle admitted workers
         before releasing their turn scope, retaining results on every such
         exit rather than only on a successful turn/completed. *)
      if pending () > 0 then begin
        close_delivery ();
        let rec drain () =
          Option.iter
            (fun settled -> settle settled; drain ())
            (Runtime_tool_overlap.next_answer overlap) in
        drain ()
      end;
      match !stopped with Some error -> Error error | None -> result)
;;
