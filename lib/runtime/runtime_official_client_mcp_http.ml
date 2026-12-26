type snapshot =
  { phase : Runtime_official_client_mcp.phase
  ; authenticated_requests : int
  ; rejected_requests : int
  ; tool_calls : int
  ; connection_failures : int
  ; last_connection_error : string option
  ; listener_failure : string option
  ; negotiated_protocol_version : string option
  ; retained_tool_reservations : int
  }

type mutable_state =
  { mutable authenticated_requests : int
  ; mutable rejected_requests : int
  ; mutable tool_calls : int
  ; mutable connection_failures : int
  ; mutable last_connection_error : string option
  ; mutable listener_failure : string option
  }

(* Only unresolved physical promises remain in the scheduler. A cancelled
   queued Serial settles itself, while its unresolved predecessors remain in
   the flat barrier. No historical reservation graph is retained or traversed. *)
type tool_reservation =
  { predecessors : unit Eio.Promise.t list
  ; finish : unit -> unit
  }

type tool_schedule =
  { serial_barrier : unit Eio.Promise.t list
  ; concurrent : unit Eio.Promise.t list
  }

type tool_admission =
  | Admission_open
  | Admission_draining
  | Admission_closed of Runtime_official_client_tool.host_stop

type turn_stop_state =
  { boundary : Runtime_official_client_tool.host_stop Eio.Promise.t
  ; signal : Runtime_official_client_tool.host_stop -> unit
  ; mutable stop : Runtime_official_client_tool.host_stop option
  }

let make_turn_stop () =
  let boundary, resolve_boundary = Eio.Promise.create () in
  let signalled = Atomic.make false in
  let signal stop =
    if Atomic.compare_and_set signalled false true
    then Eio.Promise.resolve resolve_boundary stop
  in
  { boundary; signal; stop = None }
;;

let unresolved promises = List.filter (fun promise -> Eio.Promise.peek promise=None) promises

type t =
  { endpoint : string
  ; server_name : string
  ; authorization : string
  ; tool_specs : unit -> Yojson.Safe.t list
  ; fresh_session_id : unit -> string
  ; sessions : (string, Runtime_official_client_mcp.session) Hashtbl.t
  ; mutable default_session : Runtime_official_client_mcp.session
  ; mutable highest_phase : Runtime_official_client_mcp.phase
  ; mutable last_negotiated_protocol_version : string option
  ; state : mutable_state
  ; state_mutex : Eio.Mutex.t
  ; dispatch_mutex : Eio.Mutex.t
  ; schedule_mutex : Stdlib.Mutex.t
  ; mutable tool_schedule : tool_schedule
  ; mutable pending_reservations : unit Eio.Promise.t list
  ; mutable admission : tool_admission
  ; mutable turn_stop : turn_stop_state
  }

type tool_response =
  { outcome : Runtime_official_client_mcp.tool_result
  ; delivery_observer : unit -> unit -> unit
  ; stop : Runtime_official_client_tool.host_stop option
  }

let max_body_bytes = 1024 * 1024

(* Checked against the byte string 0..255: identical output, lowercase, no
   separators. Cstruct is already a dependency here. *)
let hex_of_cstruct = Cstruct.to_hex_string

let fresh_capabilities secure_random =
  let entropy = Cstruct.create 48 in
  Eio.Flow.read_exact secure_random entropy;
  let path_id = Cstruct.sub entropy 0 16 |> hex_of_cstruct in
  let token = Cstruct.sub entropy 16 32 |> hex_of_cstruct in
  path_id, token
;;

let make_session_id_generator secure_random =
  let mutex = Eio.Mutex.create () in
  fun () ->
    Eio.Mutex.use_rw ~protect:true mutex (fun () ->
      let entropy = Cstruct.create 16 in
      Eio.Flow.read_exact secure_random entropy;
      hex_of_cstruct entropy)
;;

let phase_rank = function
  | Runtime_official_client_mcp.Awaiting_initialize -> 0
  | Runtime_official_client_mcp.Awaiting_initialized -> 1
  | Runtime_official_client_mcp.Ready -> 2
;;

let advance_bridge_phase t (snap : Runtime_official_client_mcp.session_snapshot) =
  if phase_rank snap.phase > phase_rank t.highest_phase
  then t.highest_phase <- snap.phase;
  match snap.negotiated_protocol_version with
  | Some _ as version -> t.last_negotiated_protocol_version <- version
  | None -> ()
;;

let snapshot t =
  Eio.Mutex.use_ro t.dispatch_mutex (fun () ->
    let phase = t.highest_phase in
    let negotiated_protocol_version = t.last_negotiated_protocol_version in
    let retained_tool_reservations =
      Stdlib.Mutex.protect t.schedule_mutex (fun () ->
        List.length t.pending_reservations)
    in
    Eio.Mutex.use_ro t.state_mutex (fun () ->
      { phase
      ; authenticated_requests = t.state.authenticated_requests
      ; rejected_requests = t.state.rejected_requests
      ; tool_calls = t.state.tool_calls
      ; connection_failures = t.state.connection_failures
      ; last_connection_error = t.state.last_connection_error
      ; listener_failure = t.state.listener_failure
      ; negotiated_protocol_version
      ; retained_tool_reservations
      }))
;;

let client_phase t =
  Eio.Mutex.use_ro t.dispatch_mutex (fun () -> t.highest_phase)
;;

type endpoint =
  { url : string
  ; headers : (string * string) list
  }

(* The one spelling of the header value: [endpoint] hands it to clients and
   [authorization_matches] compares requests against it. *)
let bearer_authorization t = "Bearer " ^ t.authorization

let endpoint t =
  { url = t.endpoint; headers = [ "Authorization", bearer_authorization t ] }
;;

let mcp_config_json ~server_name { url; headers } =
  `Assoc
    [ ( "mcpServers"
      , `Assoc
          [ ( server_name
            , `Assoc
                [ "url", `String url
                ; ( "headers"
                  , `Assoc (List.map (fun (name, value) -> name, `String value) headers) )
                ] )
          ] )
    ]
;;

let headers ?protocol_version ?session_id content_type =
  Cohttp.Header.of_list
    ([ "content-type", content_type; "cache-control", "no-store" ]
     @ Option.fold
         ~none:[]
         ~some:(fun version -> [ "mcp-protocol-version", version ])
         protocol_version
     @ Option.fold
         ~none:[]
         ~some:(fun sid -> [ "mcp-session-id", sid ])
         session_id)
;;

let respond ?protocol_version ?session_id ?(content_type = "text/plain") status body =
  Cohttp_eio.Server.respond_string
    ~headers:(headers ?protocol_version ?session_id content_type)
    ~status
    ~body
    ()
;;

(* A [tools/list] answer is every schema of the turn, and a client that opens
   a session per call lists the tools again after each one. *)
let respond_json ?protocol_version ?session_id status json =
  let body =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Yojson.Safe.to_string json)
  in
  respond ?protocol_version ?session_id ~content_type:"application/json" status body
;;

let protocol_error_response id code message =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", id
    ; "error", `Assoc [ "code", `Int code; "message", `String message ]
    ]
;;

type session_id_header =
  | No_session_id
  | Session_id of string
  | Invalid_session_id of string

let is_visible_ascii_session_id value =
  let len = String.length value in
  len > 0
  &&
  let rec loop idx =
    if idx >= len
    then true
    else (
      let c = value.[idx] in
      c >= '\x21' && c <= '\x7e' && loop (idx + 1))
  in
  loop 0
;;

let session_id_header request =
  match Cohttp.Header.get_multi (Cohttp.Request.headers request) "mcp-session-id" with
  | [] -> No_session_id
  | [ raw ] ->
    if is_visible_ascii_session_id raw
    then Session_id raw
    else Invalid_session_id "invalid Mcp-Session-Id header"
  | _ :: _ :: _ -> Invalid_session_id "duplicate Mcp-Session-Id header"
;;

let protocol_version_header (session : Runtime_official_client_mcp.session) request =
  let agreed =
    (Runtime_official_client_mcp.snapshot_session session).negotiated_protocol_version
  in
  match
    agreed, Cohttp.Header.get_multi (Cohttp.Request.headers request) "mcp-protocol-version"
  with
  | (None | Some _), _ :: _ :: _ -> Error "duplicate MCP-Protocol-Version header"
  | None, [] -> Ok ()
  (* Before [initialize] is answered no revision is agreed, so the header only
     has to name one this server speaks. *)
  | None, [ value ] ->
    if Mcp_transport_protocol.is_supported_protocol_version value
    then Ok ()
    else Error (Printf.sprintf "unsupported MCP-Protocol-Version %S" value)
  | Some _, [] -> Error "missing MCP-Protocol-Version header"
  | Some agreed, [ value ] when String.equal agreed value -> Ok ()
  | Some agreed, [ value ] ->
    Error
      (Printf.sprintf
         "MCP-Protocol-Version mismatch: expected %S, got %S"
         agreed
         value)
;;

type dispatch_error =
  | Protocol_error of Runtime_official_client_mcp.error
  | Protocol_header_error of string
  | Unknown_session_id
  | Tool_inventory_failed of exn
  | Tool_outcome_unknown of
      { id : Yojson.Safe.t
      ; name : string
      ; call_id : string
      ; cause : exn
      }

let prune_schedule_locked t =
  t.tool_schedule <-
    { serial_barrier=unresolved t.tool_schedule.serial_barrier
    ; concurrent=unresolved t.tool_schedule.concurrent };
  t.pending_reservations <- unresolved t.pending_reservations

let reserve_tool t execution_mode =
  Stdlib.Mutex.protect t.schedule_mutex (fun () ->
    prune_schedule_locked t;
    let settled, resolve = Eio.Promise.create () in
    let predecessors = match execution_mode with
      | Agent_core.Tool_contract.Concurrent -> t.tool_schedule.serial_barrier
      | Serial -> t.tool_schedule.serial_barrier @ t.tool_schedule.concurrent in
    let reservation = {predecessors;finish=(fun () ->
      Eio.Promise.resolve resolve ();
      (* Non-yielding leaf mutex: safe under cancellation without suspending. *)
      Stdlib.Mutex.protect t.schedule_mutex (fun () -> prune_schedule_locked t))} in
    t.pending_reservations <- settled :: t.pending_reservations;
    t.tool_schedule <- (match execution_mode with
      | Concurrent -> {t.tool_schedule with concurrent=settled :: t.tool_schedule.concurrent}
      | Serial -> {serial_barrier=settled :: predecessors;concurrent=[]});
    reservation)
;;

let close_admission t (turn_stop : turn_stop_state) stop =
  Eio.Cancel.protect (fun () ->
    Eio.Mutex.use_ro t.dispatch_mutex (fun () ->
      let next_turn_stop =
        match turn_stop.stop with
        | None -> stop
        | Some previous -> Runtime_official_client_tool.prefer_host_stop ~previous stop
      in
      turn_stop.stop <- Some next_turn_stop;
      if t.turn_stop == turn_stop
      then
        t.admission <-
          Admission_closed
            (match t.admission with
             | Admission_open | Admission_draining -> stop
             | Admission_closed previous ->
               Runtime_official_client_tool.prefer_host_stop ~previous stop)))
;;

(* A withdrawn call leaves the line, and the host answers it without starting it. *)
let run_reserved t turn_stop reservation ~on_stop ~on_withdrawn call =
  Fun.protect ~finally:reservation.finish (fun () ->
    (match
       Runtime_tool_withdrawal.wait (fun () ->
         List.iter Eio.Promise.await reservation.predecessors)
     with
     | None -> on_withdrawn ()
     | Some () -> ());
    let response = call () in
    Option.iter (fun response -> Option.iter (fun stop ->
      on_stop stop;
      close_admission t turn_stop stop) response.stop) response;
    response)
;;

let begin_turn t =
  let rec drain () =
    let pending =
      Eio.Mutex.use_rw ~protect:true t.dispatch_mutex (fun () ->
        let pending =
          Stdlib.Mutex.protect t.schedule_mutex (fun () ->
            prune_schedule_locked t;
            t.pending_reservations)
        in
        match pending with
        | [] ->
          t.admission <- Admission_open;
          t.turn_stop <- make_turn_stop ();
          []
        | _ :: _ ->
          t.admission <- Admission_draining;
          pending)
    in
    match pending with
    | [] -> ()
    | _ :: _ ->
      List.iter Eio.Promise.await pending;
      drain ()
  in
  drain ()
;;

let await_host_stop t =
  let turn_stop = Eio.Mutex.use_ro t.dispatch_mutex (fun () -> t.turn_stop) in
  let boundary_stop = Eio.Promise.await turn_stop.boundary in
  let pending =
    Eio.Mutex.use_ro t.dispatch_mutex (fun () ->
      Stdlib.Mutex.protect t.schedule_mutex (fun () -> t.pending_reservations))
  in
  List.iter Eio.Promise.await pending;
  Eio.Mutex.use_ro t.dispatch_mutex (fun () ->
    match turn_stop.stop, t.admission with
    | Some stop, _ -> stop
    | None, Admission_closed stop -> stop
    | None, (Admission_open | Admission_draining) -> boundary_stop)
;;

let await_calls t =
  List.iter Eio.Promise.await
    (Stdlib.Mutex.protect t.schedule_mutex (fun () -> t.pending_reservations))
;;

let message_request_id = function
  | `Assoc fields ->
    (match List.assoc_opt "id" fields with
     | Some ((`String _ | `Int _ | `Intlit _) as id) -> id
     | Some (`Null | `Bool _ | `Float _ | `Assoc _ | `List _) | None -> `Null)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> `Null
;;

let dispatch t ~client_left ~request ~tool_specs ~tool_execution_mode ~call_tool message =
  (* Core MCP validates its phase, call shape and argument object before
     guarded_call_tool. Resolve the per-session state and reserve the producer
     schedule while still owning this short protocol lock, then release it
     before waiting or executing. The tools/call continuation only encodes its
     result and mutates no session. *)
  let req_session_id =
    match session_id_header request with
    | No_session_id -> Ok None
    | Session_id sid -> Ok (Some sid)
    | Invalid_session_id detail -> Error detail
  in
  match req_session_id with
  | Error detail -> Error (Protocol_header_error detail)
  | Ok req_sid ->
    let is_initialize = Runtime_official_client_mcp.is_initialize_request message in
    let fresh_sid = if is_initialize then Some (t.fresh_session_id ()) else None in
    Eio.Mutex.lock t.dispatch_mutex;
    let response_boundary = ref (fun () -> ()) in
    let boundary_transferred = ref false in
    let locked = ref true in
    let release_protocol () =
      if !locked then begin locked := false; Eio.Mutex.unlock t.dispatch_mutex end in
    Fun.protect ~finally:(fun () ->
      release_protocol ();
      if not !boundary_transferred then !response_boundary ()) (fun () ->
      let target_session =
        match fresh_sid, req_sid with
        | Some _, (None | Some _) ->
          Ok (Runtime_official_client_mcp.create_session ())
        | None, None -> Ok t.default_session
        | None, Some sid ->
          (match Hashtbl.find_opt t.sessions sid with
           | Some session -> Ok session
           | None -> Error Unknown_session_id)
      in
      match target_session with
      | Error err -> Error err
      | Ok target_session ->
        (match protocol_version_header target_session request with
         | Error detail -> Error (Protocol_header_error detail)
         | Ok () ->
           let inventory_failure = ref None in
           let tool_failure = ref None in
           let after_response_sent = ref None in
           let guarded_tool_specs () =
             try tool_specs () with
             | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
             | Eio.Cancel.Cancelled _ as exn -> raise exn
             | exn ->
               Llm_provider.Reserved_exn.reraise_if_reserved exn;
               inventory_failure := Some exn;
               raise exn
           in
           let guarded_call_tool ~name ~call_id ~arguments =
             try
               match tool_execution_mode ~name ~arguments with
               | None -> None
               | Some execution_mode ->
                 (match t.admission with
                  | Admission_closed _ | Admission_draining ->
                    (* The refusal is a result too, and printing one waits for
                       the pool. *)
                    release_protocol ();
                    Some Runtime_official_client_mcp.turn_closed_result
                  | Admission_open ->
                    let turn_stop = t.turn_stop in
                    let reservation = reserve_tool t execution_mode in
                    release_protocol ();
                    match run_reserved t turn_stop reservation
                        ~on_stop:(fun stop -> response_boundary := (fun () -> turn_stop.signal stop))
                        ~on_withdrawn:(fun () ->
                          Log.Runtime_agent.info
                            "official client withdrew a tool call before it started (tool=%s call_id=%s)"
                            name
                            call_id)
                        (fun () -> call_tool ~name ~call_id ~arguments) with
                    | None -> None
                    | Some response ->
                      after_response_sent :=
                        Some (Runtime_tool_withdrawal.unless_withdrawn (response.delivery_observer ()));
                      Some response.outcome)
             with
             | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
             | Eio.Cancel.Cancelled _ as exn -> raise exn
             | exn ->
               Llm_provider.Reserved_exn.reraise_if_reserved exn;
               tool_failure := Some (name, call_id, exn);
               raise exn
           in
           try
             match
               Runtime_official_client_mcp.handle_message
                 ~session:target_session
                 ~server_name:t.server_name
                 ~tool_specs:guarded_tool_specs
                 ~call_tool:(fun ~name ~call_id ~arguments ->
                   Runtime_tool_withdrawal.withdrawn_when
                     (fun () ->
                        Eio.Promise.await client_left;
                        Log.Runtime_agent.info
                          "official client closed its connection during a tool call (tool=%s call_id=%s)"
                          name
                          call_id)
                     (fun () -> guarded_call_tool ~name ~call_id ~arguments))
                 message
             with
             | Error error -> Error (Protocol_error error)
             | Ok result ->
               let snap = Runtime_official_client_mcp.snapshot_session target_session in
               let issued_session_id =
                 if not !locked
                 then None
                 else (
                   match result.request with
                   | Runtime_official_client_mcp.Initialize ->
                     (match fresh_sid with
                      | Some sid ->
                        Hashtbl.replace t.sessions sid target_session;
                        (match req_sid with
                         | None -> t.default_session <- target_session
                         | Some _ -> ());
                        Some sid
                      | None -> None)
                   | Runtime_official_client_mcp.Initialized_notification
                   | Runtime_official_client_mcp.Tools_list
                   | Runtime_official_client_mcp.Tools_call
                   | Runtime_official_client_mcp.Other_notification
                   | Runtime_official_client_mcp.Unsupported_request -> None)
               in
               if !locked then advance_bridge_phase t snap;
               if result.tool_called
               then
                 Eio.Mutex.use_rw ~protect:true t.state_mutex (fun () ->
                   t.state.tool_calls <- t.state.tool_calls + 1);
               boundary_transferred := true;
               Ok
                 ( result
                 , snap.negotiated_protocol_version
                 , issued_session_id
                 , !after_response_sent
                 , !response_boundary )
           with
           | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
           | Eio.Cancel.Cancelled _ as exn -> raise exn
           | exn ->
             Llm_provider.Reserved_exn.reraise_if_reserved exn;
             (match !tool_failure, !inventory_failure with
              | Some (name, call_id, cause), _ ->
                Error
                  (Tool_outcome_unknown
                     { id = message_request_id message; name; call_id; cause })
              | None, Some cause -> Error (Tool_inventory_failed cause)
              | None, None -> Error (Tool_inventory_failed exn))))
;;

let update_state t f =
  Eio.Mutex.use_rw ~protect:true t.state_mutex (fun () -> f t.state)
;;

let reject t =
  update_state t (fun state -> state.rejected_requests <- state.rejected_requests + 1)
;;

let record_authenticated_request t =
  update_state t (fun state ->
    state.authenticated_requests <- state.authenticated_requests + 1)
;;

let record_connection_failure t exn =
  let detail = Printexc.to_string exn in
  update_state t (fun state ->
    state.connection_failures <- state.connection_failures + 1;
    state.last_connection_error <- Some detail);
  Log.Runtime_agent.warn "official-client MCP HTTP connection failed: %s" detail
;;

let record_listener_failure t exn =
  let detail = Printexc.to_string exn in
  update_state t (fun state -> state.listener_failure <- Some detail);
  Log.Runtime_agent.error "official-client MCP HTTP listener failed: %s" detail
;;

let authorization_matches t request =
  match Cohttp.Header.get_multi (Cohttp.Request.headers request) "authorization" with
  | [ value ] -> Eqaf.equal value (bearer_authorization t)
  | [] | _ :: _ :: _ -> false
;;

let origin_is_admitted request =
  match Cohttp.Header.get_multi (Cohttp.Request.headers request) "origin" with
  | [] -> true
  | _ :: _ -> false
;;

let accepts_streamable_mcp request =
  match Cohttp.Header.get_multi (Cohttp.Request.headers request) "accept" with
  | [] -> false
  | values ->
    Mcp_transport_protocol.Http_negotiation.accepts_streamable_mcp
      (Some (String.concat "," values))
;;

let content_type_is_json request =
  match Cohttp.Header.get_multi (Cohttp.Request.headers request) "content-type" with
  | [ value ] ->
    Mcp_transport_protocol.Http_negotiation.is_json_content_type (Some value)
  | [] | _ :: _ :: _ -> false
;;

let content_length request =
  match Cohttp.Header.get_multi (Cohttp.Request.headers request) "content-length" with
  | [] -> Ok None
  | [ value ] ->
    (match int_of_string_opt (String.trim value) with
     | Some length when length >= 0 -> Ok (Some length)
     | _ -> Error "invalid Content-Length")
  | _ :: _ :: _ -> Error "duplicate Content-Length"
;;

let handle_message t ~client_left ~request ~tool_specs ~tool_execution_mode ~call_tool body =
  match
    try Ok (Yojson.Safe.from_string body) with
    | Yojson.Json_error detail -> Error detail
    | Stack_overflow -> Error "JSON nesting exceeds parser limits"
    | Failure detail -> Error detail
  with
  | Error detail ->
    reject t;
    respond_json
      `Bad_request
      (protocol_error_response `Null (-32700) ("MCP message: " ^ detail))
  | Ok message ->
    (match
       dispatch t ~client_left ~request ~tool_specs ~tool_execution_mode ~call_tool message
     with
     | Error (Protocol_error { stage; detail }) ->
       reject t;
       respond_json
         `Bad_request
         (protocol_error_response `Null (-32600) (stage ^ ": " ^ detail))
     | Error (Protocol_header_error detail) ->
       reject t;
       respond `Bad_request detail
     | Error Unknown_session_id ->
       reject t;
       respond `Not_found "Unknown Mcp-Session-Id"
     | Error (Tool_inventory_failed exn) ->
       reject t;
       Log.Runtime_agent.error
         "official-client MCP tool inventory failed: %s"
         (Printexc.to_string exn);
       respond_json
         `Internal_server_error
         (protocol_error_response `Null (-32603) "MCP tool inventory unavailable")
     | Error (Tool_outcome_unknown { id; name; call_id; cause }) ->
       reject t;
       Log.Runtime_agent.error
         "official-client MCP tool outcome unknown (tool=%s call_id=%s error=%s)"
         name
         call_id
         (Printexc.to_string cause);
       respond_json
         `Internal_server_error
         (protocol_error_response
            id
            (-32603)
            (Tool_guidance.to_string Tool_guidance.Mcp_outcome_unknown))
     | Ok ({ response = None; _ }, _, _, _, boundary) ->
       boundary (); respond `Accepted ""
     | Ok ({ response = Some response; _ }, protocol_version, session_id, after_response_sent, boundary) ->
       (match
          respond_json ?protocol_version ?session_id `OK response
        with
        | response ->
          (* Looked at before the write. A client may close the connection as soon as
             it has read the answer, so a look after the write could take one that
             has the answer for one that left. *)
          let after_response_sent =
            if Eio.Promise.is_resolved client_left then None else after_response_sent
          in
          fun writer ->
          Fun.protect ~finally:boundary (fun () ->
            response writer;
            Option.iter (fun notify -> notify ()) after_response_sent)
        | exception exn -> boundary (); raise exn))
;;

(* [handle] gets a promise that ends if the client leaves while [handle] runs. *)
let watching_client ~client_gone handle =
  let client_left, leave = Eio.Promise.create () in
  Eio.Fiber.first
    (fun () ->
       client_gone ();
       Eio.Promise.resolve leave ();
       Eio.Fiber.await_cancel ())
    (fun () -> handle ~client_left)
;;

let handle_post t ~client_gone ~tool_specs ~tool_execution_mode ~call_tool request body =
  if not (accepts_streamable_mcp request)
  then (
    reject t;
    respond
      `Not_acceptable
      "Accept must include application/json and text/event-stream")
  else if not (content_type_is_json request)
  then (
    reject t;
    respond `Unsupported_media_type "Content-Type must be application/json")
  else
    match content_length request with
    | Error detail ->
      reject t;
      respond `Bad_request detail
    | Ok (Some length) when length > max_body_bytes ->
      reject t;
      respond `Request_entity_too_large "MCP request body exceeds 1048576 bytes"
    | Ok _ ->
      (match
         try
           Ok Eio.Buf_read.(of_flow ~max_size:max_body_bytes body |> take_all)
         with
         | Eio.Cancel.Cancelled _ as exn -> raise exn
         | Eio.Buf_read.Buffer_limit_exceeded -> Error `Too_large
         | exn -> Error (`Read_failed exn)
       with
       | Error `Too_large ->
         reject t;
         respond `Request_entity_too_large "MCP request body exceeds 1048576 bytes"
       | Error (`Read_failed exn) ->
         reject t;
         Log.Runtime_agent.warn
           "official-client MCP request body read failed: %s"
           (Printexc.to_string exn);
         respond `Bad_request "failed to read MCP request body"
       | Ok body ->
         (* The answer is written inside too. [Fiber.first] drops what it was to return
            when its caller is cancelled, and that would hold the turn's stop boundary. *)
         fun writer ->
         watching_client ~client_gone (fun ~client_left ->
           handle_message
             t
             ~client_left
             ~request
             ~tool_specs
             ~tool_execution_mode
             ~call_tool
             body
             writer))
;;

(* A client may end its session without naming the version. *)
let delete_protocol_version_ok session request =
  if Cohttp.Header.mem (Cohttp.Request.headers request) "mcp-protocol-version"
  then protocol_version_header session request
  else Ok ()
;;

let handle_delete t request =
  match session_id_header request with
  | No_session_id ->
    reject t;
    respond `Method_not_allowed "Mcp-Session-Id header is required for session deletion"
  | Invalid_session_id detail ->
    reject t;
    respond `Bad_request detail
  | Session_id sid ->
    let outcome =
      Eio.Mutex.use_rw ~protect:true t.dispatch_mutex (fun () ->
        match Hashtbl.find_opt t.sessions sid with
        | None -> Error (`Not_found, "Unknown Mcp-Session-Id")
        | Some session ->
          (match delete_protocol_version_ok session request with
           | Error detail -> Error (`Bad_request, detail)
           | Ok () ->
             Hashtbl.remove t.sessions sid;
             if t.default_session == session
             then t.default_session <- Runtime_official_client_mcp.create_session ();
             Ok ()))
    in
    (match outcome with
     | Error (status, detail) ->
       reject t;
       respond status detail
     | Ok () -> respond `No_content "")
;;

let request_handler
      t
      ~path
      ~tool_specs
      ~tool_execution_mode
      ~call_tool
      ~client_gone
      _client_addr
      request
      body
  =
  if not (String.equal (Uri.path (Cohttp.Request.uri request)) path)
  then respond `Not_found "Not found"
  else if not (origin_is_admitted request)
  then (
    reject t;
    respond `Forbidden "Origin is not admitted on the native-client endpoint")
  else if not (authorization_matches t request)
  then (
    reject t;
    Cohttp_eio.Server.respond_string
      ~headers:(Cohttp.Header.of_list [ "www-authenticate", "Bearer" ])
      ~status:`Unauthorized
      ~body:"Unauthorized"
      ())
  else (
    record_authenticated_request t;
    match Cohttp.Request.meth request with
    | `POST ->
      handle_post t ~client_gone ~tool_specs ~tool_execution_mode ~call_tool request body
    | `GET ->
      reject t;
      respond `Method_not_allowed "SSE is not enabled for this endpoint"
    | `DELETE -> handle_delete t request
    | _ ->
      reject t;
      respond `Method_not_allowed "Method not allowed")
;;

(* Returns once the client has left the connection. It is asked while a request is
   answered, when a client sends nothing more. One that sends its next request
   early still waits. One that closes only its sending half cannot be told from one
   that left.
   MCP 2025-11-25 tells a server not to take a broken connection for a cancellation,
   and lets it resume the event stream that broke. This bridge answers with one JSON
   body and resumes nothing, so no answer reaches a client that left. *)
let connection_closed input () =
  match Eio.Buf_read.at_end_of_input input with
  | true | (exception Eio.Io _) -> ()
  | false -> Eio.Fiber.await_cancel ()
;;

(* [Cohttp_eio.Server.run] serves a connection the same way, but does not show its
   input to the handler, and the handler needs it. A client that gives up on a call
   may say nothing and only close the connection. An answer written after that
   raises nothing, so it would pass for received. *)
let serve_connection handler flow client_addr =
  Eio.Switch.run
  @@ fun sw ->
  let input = Eio.Buf_read.of_flow ~max_size:max_int flow in
  let server =
    Cohttp_eio.Server.make ~callback:(handler ~client_gone:(connection_closed input)) ()
  in
  try
    Eio.Buf_write.with_flow flow (fun output ->
      Cohttp_eio.Server.callback server (sw, client_addr) input output)
  with
  | Eio.Io (Eio.Net.E (Eio.Net.Connection_reset _), _) -> ()
;;

let server_name (t : t) = t.server_name

let tool_names (t : t) =
  List.filter_map
    (function
      | `Assoc fields ->
        (match List.assoc_opt "name" fields with
         | Some (`String name) -> Some name
         | _ -> None)
      | _ -> None)
    (t.tool_specs ())
;;

let start ~sw ~net ~secure_random ~server_name ~tool_specs ~tool_execution_mode ~call_tool () =
  let path_id, authorization = fresh_capabilities secure_random in
  let path = "/mcp/" ^ path_id in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~reuse_addr:false
      ~backlog:8
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix _ -> assert false
  in
  let state =
    { authenticated_requests = 0
    ; rejected_requests = 0
    ; tool_calls = 0
    ; connection_failures = 0
    ; last_connection_error = None
    ; listener_failure = None
    }
  in
  let t =
    { endpoint = Printf.sprintf "http://127.0.0.1:%d%s" port path
    ; server_name
    ; authorization
    ; tool_specs
    ; fresh_session_id = make_session_id_generator secure_random
    ; sessions = Hashtbl.create 8
    ; default_session = Runtime_official_client_mcp.create_session ()
    ; highest_phase = Runtime_official_client_mcp.Awaiting_initialize
    ; last_negotiated_protocol_version = None
    ; state
    ; state_mutex = Eio.Mutex.create ()
    ; dispatch_mutex = Eio.Mutex.create ()
    ; schedule_mutex = Stdlib.Mutex.create ()
    ; tool_schedule = {serial_barrier=[];concurrent=[]}
    ; pending_reservations=[]
    ; admission=Admission_open
    ; turn_stop = make_turn_stop ()
    }
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    (try
       Eio.Net.run_server
         socket
         (serve_connection (request_handler t ~path ~tool_specs ~tool_execution_mode ~call_tool))
         ~on_error:(record_connection_failure t)
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> record_listener_failure t exn);
    `Stop_daemon);
  t
;;

module For_testing = struct
  type snapshot =
    { phase : Runtime_official_client_mcp.phase
    ; authenticated_requests : int
    ; rejected_requests : int
    ; tool_calls : int
    ; connection_failures : int
    ; last_connection_error : string option
    ; listener_failure : string option
    ; negotiated_protocol_version : string option
    ; retained_tool_reservations : int
    }

  let snapshot t =
    let current = snapshot t in
    { phase = current.phase
    ; authenticated_requests = current.authenticated_requests
    ; rejected_requests = current.rejected_requests
    ; tool_calls = current.tool_calls
    ; connection_failures = current.connection_failures
    ; last_connection_error = current.last_connection_error
    ; listener_failure = current.listener_failure
    ; negotiated_protocol_version = current.negotiated_protocol_version
    ; retained_tool_reservations = current.retained_tool_reservations
    }
  ;;
end
