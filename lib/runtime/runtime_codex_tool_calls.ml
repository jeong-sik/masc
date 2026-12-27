open Runtime_codex_error.Shared_json
open Result.Syntax
module Messages = Runtime_codex_tool_messages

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
   [Messages.read_request], and giving every tool its own word was measured to change
   nothing. It is not a grouping axis, and masc keeps no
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

let failed_result content : Runtime_codex_turn.dynamic_tool_result =
  { success = false
  ; content
  ; content_blocks = None
  ; abort_turn = None
  ; on_response_sent = None
  }
;;

type settled =
  { request : Messages.request
  ; answer : Messages.answer
  ; stop : Runtime_codex_turn.host_stop option  (* The turn ends with this call. *)
  }

(* A complete write to the client's stdin says nothing about its receipt, so an
   answer that was written waits for the server's own item. *)
type delivery =
  | Not_written
  | Written of Messages.receipt
  | Closed_by_server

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

(* {1 One turn} *)

type terminal =
  { message : Runtime_codex_wire.wire_message
  ; http_failure : (int * Mtime.t) option
  }

type t =
  { io : Runtime_codex_wire.io
  ; overlap :
      (Runtime_codex_wire.wire_message, Runtime_codex_error.error, settled)
        Runtime_tool_overlap.t
  ; turn : Runtime_codex_notification.turn
  ; tools : Runtime_codex_turn.dynamic_tool list
  ; tool_call_count : int ref
  ; tool_effect_attempted : bool ref
  ; emit : Runtime_codex_turn.stream_event -> unit
  ; on_undelivered_tool_result :
      Runtime_codex_turn.undelivered_tool_result -> (unit, string) result
  ; on_tool_response_confirmed : call_id:string -> unit
  ; on_terminal_http_failure : status:int -> received_at:Mtime.t -> unit
  ; calls : (string, delivery) Hashtbl.t
  ; mutable vendor_closed : bool  (* No answer can reach the turn any more. *)
  ; mutable vendor_terminal : terminal option
      (* Held back from the turn's reader until every admitted call is settled. *)
  ; mutable terminal_tool_completed : bool
  ; mutable stopped : Runtime_codex_error.error option
  }

let stop_with t error =
  t.stopped
  <- Some
       (match t.stopped with
        | None -> error
        | Some previous -> prefer_tool_error ~previous error)
;;

let close_delivery t =
  if not t.vendor_closed
  then (
    t.vendor_closed <- true;
    let pending_tool_calls = Runtime_tool_overlap.unanswered t.overlap in
    if pending_tool_calls > 0
    then t.emit (Runtime_codex_turn.Tool_delivery_closed { pending_tool_calls }))
;;

let call_tool ({ call_id; tool; arguments; _ } : Messages.request) =
  try tool.call ~call_id arguments with
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Runtime_agent.warn
      "Codex dynamic tool handler raised (tool=%s error=%s)"
      tool.name
      (Printexc.to_string exn);
    failed_result "dynamic tool handler raised"
;;

let settle_by_running t ({ call_id; tool; arguments; _ } as request : Messages.request) =
  let effect_ = Agent_core.Tool.effect_of tool.call_effect arguments in
  let not_run content =
    { request; answer = Messages.answer_of_result (failed_result content); stop = None }
  in
  match effect_ with
  | Agent_core.Tool.Effect_possible when t.vendor_closed ->
    not_run
      "The vendor turn ended before this call started. No execution was attempted. \
       Reassess the request in the next turn."
  | (Agent_core.Tool.Effect_possible | Agent_core.Tool.Read_only)
    when t.terminal_tool_completed ->
    (* A terminal tool already completed in this turn. The call is refused
       without another host effect, so the completed result stays the turn's
       terminal outcome. *)
    not_run (Tool_guidance.to_string Tool_guidance.Terminal_tool_completed)
  | Agent_core.Tool.Effect_possible | Agent_core.Tool.Read_only ->
    t.emit
      (Runtime_codex_turn.Dynamic_tool_started
         { call_id; tool_name = tool.name; arguments });
    (match effect_ with
     | Agent_core.Tool.Read_only -> ()
     | Agent_core.Tool.Effect_possible -> t.tool_effect_attempted := true);
    let result = call_tool request in
    (* Closed as soon as the call returns: preparing its answer waits for the
       pool, and a call that arrives meanwhile must find the turn over. *)
    if Option.is_some result.abort_turn then t.terminal_tool_completed <- true;
    incr t.tool_call_count;
    t.emit (Runtime_codex_turn.Dynamic_tool_finished { call_id });
    { request; answer = Messages.answer_of_result result; stop = result.abort_turn }
;;

let admit t ~id params =
  let* request = Messages.read_request t.turn ~tools:t.tools ~id params in
  if Hashtbl.mem t.calls request.call_id
  then Runtime_codex_error.protocol_error "item/tool/call" "duplicate dynamic tool call id"
  else (
    Hashtbl.add t.calls request.call_id Not_written;
    Runtime_tool_overlap.admit
      t.overlap
      (request.tool.execution_mode request.arguments)
      (fun () ->
         Eio.Fiber.yield ();
         settle_by_running t request);
    Ok ())
;;

(* The call itself never writes to the client: only the fiber that reads the
   turn does, and it knows by now whether the turn still exists. *)
let deliver t { request; answer; stop = _ } =
  let ({ call_id; tool; arguments; _ } : Messages.request) = request in
  let response = Messages.response_json request answer in
  let retain () =
    let { Runtime_codex_notification.thread_id; turn_id } = t.turn in
    t.on_undelivered_tool_result
      { thread_id; turn_id; call_id; tool_name = tool.name; arguments; response }
    |> Result.map_error (fun detail ->
      Runtime_codex_error.Protocol_error { stage = "undelivered tool result"; detail })
  in
  let write_failed error =
    close_delivery t;
    t.stopped <- Some error;
    retain ()
  in
  if t.vendor_closed
  then retain ()
  else (
    match
      t.io.send
        ?on_response_sent:answer.on_response_sent
        Runtime_codex_wire.Tool_response
        response
    with
    | () ->
      (match Hashtbl.find_opt t.calls call_id with
       | Some Not_written when answer.success ->
         let content = `List answer.content_items in
         Hashtbl.replace
           t.calls
           call_id
           (Written { tool_name = tool.name; arguments; content })
       | Some (Not_written | Written _ | Closed_by_server) | None -> ());
      Ok ()
    | exception exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | exception Idle_timeout seconds ->
      write_failed
        (Runtime_codex_error.Timeout
           (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:true))
    | exception exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      write_failed (Runtime_codex_error.Turn_input_write_failed (Printexc.to_string exn)))
;;

let settle t settled =
  (match deliver t settled with
   | Ok () -> ()
   | Error error -> t.stopped <- Some error);
  Option.iter
    (fun stop -> stop_with t (Runtime_codex_error.Stopped_by_host stop))
    settled.stop
;;

let confirm t params =
  Option.iter
    (fun (call_id, receipt) ->
       match Hashtbl.find_opt t.calls call_id with
       | None | Some Closed_by_server -> ()
       | Some ((Not_written | Written _) as delivery) ->
         Hashtbl.replace t.calls call_id Closed_by_server;
         (match delivery, receipt with
          | Written written, Some receipt when Messages.same_receipt written receipt ->
            t.on_tool_response_confirmed ~call_id
          | (Not_written | Written _ | Closed_by_server), (Some _ | None) -> ()))
    (Messages.closed_call t.turn params)
;;

let rec receive t =
  if Runtime_tool_overlap.unanswered t.overlap > 0
  then next t
  else (
    match t.stopped, t.vendor_terminal with
    | Some error, _ -> Error error
    | None, None -> next t
    | None, Some { message; http_failure } ->
      t.vendor_terminal <- None;
      Option.iter
        (fun (status, received_at) -> t.on_terminal_http_failure ~status ~received_at)
        http_failure;
      Ok message)

and next t =
  match Runtime_tool_overlap.next t.overlap with
  | Answer settled ->
    settle t settled;
    receive t
  | Frame (Runtime_codex_wire.Server_request { id; method_ = "item/tool/call"; params }) ->
    let* () = admit t ~id params in
    receive t
  | Frame (Runtime_codex_wire.Notification { method_; params } as message) ->
    (match method_ with
     | "turn/completed" ->
       let* ending = Messages.ending_of_completed t.turn params in
       pass_or_hold t message ending
     | "error" ->
       let* ending = Messages.ending_of_error t.turn params in
       pass_or_hold t message ending
     | "item/completed" ->
       confirm t params;
       Ok message
     | _ -> Ok message)
  | Frame
      (( Runtime_codex_wire.Server_request _
       | Runtime_codex_wire.Response _
       | Runtime_codex_wire.Response_error _ ) as message) -> Ok message
  | Reading_ended error when Runtime_tool_overlap.unanswered t.overlap = 0 -> Error error
  | Reading_ended error ->
    close_delivery t;
    if Option.is_none t.vendor_terminal then t.stopped <- Some error;
    receive t

and pass_or_hold t message = function
  | Messages.Goes_on -> Ok message
  | Messages.Ends { http_status } ->
    let http_failure =
      Option.map (fun status -> status, Mtime_clock.now ()) http_status
    in
    close_delivery t;
    t.vendor_terminal <- Some { message; http_failure };
    receive t
;;

(* Any protocol terminal can return from the turn's reader, a malformed frame or
   an unsupported request among them. The admitted calls are settled before their
   scope is released, so their results are retained on every such exit and not
   only after a successful turn/completed. *)
let drain t =
  let rec settle_all () =
    Option.iter
      (fun settled ->
         settle t settled;
         settle_all ())
      (Runtime_tool_overlap.next_answer t.overlap)
  in
  if Runtime_tool_overlap.unanswered t.overlap > 0
  then (
    close_delivery t;
    settle_all ())
;;

(* Keep the RPC reader alive while tools execute. Codex's functions.exec can
   yield a cell and issue another dynamic call before the first one returns.
   Running a handler in the reader serialized even Concurrent tools, and a
   turn/completed already written by Codex was read only after its cancelled
   tool calls had finished on the host. *)
let with_turn_dispatch
      (io : Runtime_codex_wire.io)
      ~tools
      ~tool_call_count
      ~tool_effect_attempted
      ~on_stream_event
      ~on_undelivered_tool_result
      ~on_tool_response_confirmed
      ~on_terminal_http_failure
      ~turn
      run
  =
  Eio.Switch.run (fun sw ->
    let t =
      { io
      ; overlap = Runtime_tool_overlap.create ~sw ~read:io.receive
      ; turn
      ; tools
      ; tool_call_count
      ; tool_effect_attempted
      ; emit = Runtime_codex_turn.emit_stream_event on_stream_event
      ; on_undelivered_tool_result
      ; on_tool_response_confirmed
      ; on_terminal_http_failure
      ; calls = Hashtbl.create 8
      ; vendor_closed = false
      ; vendor_terminal = None
      ; terminal_tool_completed = false
      ; stopped = None
      }
    in
    let result = run { io with receive = (fun () -> receive t) } in
    (* The reader's own error comes before the calls still to be drained, and a
       call that already failed may come before that error. *)
    Result.iter_error (stop_with t) result;
    drain t;
    match t.stopped with
    | Some error -> Error error
    | None -> result)
;;
