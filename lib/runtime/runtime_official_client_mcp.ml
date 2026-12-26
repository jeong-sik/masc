type error =
  { stage : string
  ; detail : string
  }

type tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  }

let turn_closed_result =
  { success = false
  ; content =
      Yojson.Safe.to_string
        (`Assoc [ "execution", `String "not_started"; "reason", `String "turn_closed" ])
  ; content_blocks = None
  }
;;

type request =
  | Initialize
  | Initialized_notification
  | Tools_list
  | Tools_call
  | Other_notification
  | Unsupported_request

type dispatch =
  { request : request
  ; response : Yojson.Safe.t option
  ; tool_called : bool
  }

type tool_call =
  { name : string
  ; call_id : string
  ; arguments : Yojson.Safe.t
  ; withdrawal : Runtime_tool_withdrawal.t
  ; answer : tool_result option -> dispatch
  ; release : unit -> unit
  }

type received =
  | Answered of dispatch
  | Tool_call of tool_call

type phase =
  | Awaiting_initialize
  | Awaiting_initialized
  | Ready

type session_snapshot =
  { phase : phase
  ; negotiated_protocol_version : string option
  }

type session =
  { state : session_snapshot Atomic.t
  ; calls : (Mcp_transport_protocol.request_id * Runtime_tool_withdrawal.t) list Atomic.t
  }

type message =
  { method_name : string
  ; request_id : Mcp_transport_protocol.request_id option
  ; params : Yojson.Safe.t
  }

open Result.Syntax
module String_set = Set.Make (String)
let error stage detail = Error { stage; detail }

let create_session () =
  { state =
      Atomic.make
        { phase = Awaiting_initialize; negotiated_protocol_version = None }
  ; calls = Atomic.make []
  }
;;

let snapshot_session session = Atomic.get session.state

let phase_to_string = function
  | Awaiting_initialize -> "awaiting_initialize"
  | Awaiting_initialized -> "awaiting_initialized"
  | Ready -> "ready"
;;

let require_phase session ~stage expected =
  let actual = (Atomic.get session.state).phase in
  if actual = expected
  then Ok ()
  else
    error
      stage
      (Printf.sprintf
         "MCP session phase is %s; expected %s"
         (phase_to_string actual)
         (phase_to_string expected))
;;

let transition_state session ~stage ~expected ~next =
  if Atomic.compare_and_set session.state expected next
  then Ok ()
  else
    let actual = Atomic.get session.state in
    error
      stage
      (Printf.sprintf
         "MCP session phase changed to %s; expected %s"
         (phase_to_string actual.phase)
         (phase_to_string expected.phase))
;;

let rec validate_message_value ~stage ~path = function
  | `Assoc fields ->
    let rec loop seen = function
      | [] -> Ok ()
      | (name, value) :: rest ->
        if String_set.mem name seen
        then error stage (Printf.sprintf "duplicate object key %S at %s" name path)
        else (
          let* () =
            validate_message_value ~stage ~path:(path ^ "." ^ name) value
          in
          loop (String_set.add name seen) rest)
    in
    loop String_set.empty fields
  | `List values ->
    let rec loop index = function
      | [] -> Ok ()
      | value :: rest ->
        let* () =
          validate_message_value
            ~stage
            ~path:(Printf.sprintf "%s[%d]" path index)
            value
        in
        loop (index + 1) rest
    in
    loop 0 values
  | `Float value when not (Float.is_finite value) ->
    error stage (Printf.sprintf "non-finite number at %s" path)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> Ok ()
;;

let reject_unknown_fields ~stage ~allowed fields =
  match List.find_opt (fun (name, _) -> not (List.mem name allowed)) fields with
  | None -> Ok ()
  | Some (name, _) -> error stage (Printf.sprintf "unknown field %S" name)
;;

let assoc_at stage = function
  | `Assoc fields -> Ok fields
  | _ -> error stage "expected an object"
;;

let required_string stage name fields =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some _ -> error stage (Printf.sprintf "field %S must be a string" name)
  | None -> error stage (Printf.sprintf "missing field %S" name)
;;

(* A numeric JSON-RPC request id counts from 1 per session, so it is unique
   only within that session. Reusing it as the tool-call identity gives two
   executions in different sessions the same id, and every consumer that joins
   on it -- the dashboard's tool-call output store, the chat transcript row id
   -- then shows one execution's output under the other. Measured on this
   workspace's logs: 119 ids carried more than one (turn, planned_index), all
   of them one- or two-digit.

   A string id is the client naming its own call, so it is the identity and is
   passed through. A numeric one is replaced the way every provider backend
   replaces an id the wire did not supply. Which shapes are accepted at all is
   unchanged -- the response still correlates on the request id, a separate
   value (#25034). *)
let request_id stage = function
  | id ->
    (match Mcp_transport_protocol.request_id_of_yojson id with
     | Error request_id_error ->
       error
         stage
         (Mcp_transport_protocol.request_id_error_to_string request_id_error)
     | Ok request_id ->
       let json = Mcp_transport_protocol.request_id_to_yojson request_id in
       let* call_id =
         match json with
         | `String value when not (Llm_provider.Api_common.string_is_blank value) ->
           Ok value
         | `String _ | `Intlit _ -> Ok (Llm_provider.Api_common.fresh_tool_use_id ())
         | _ -> error stage "typed request id projected to an invalid JSON value"
       in
       Ok (request_id, json, call_id))
;;

let request_id_opt stage fields =
  match List.assoc_opt "id" fields with
  | None -> Ok None
  | Some id ->
    let* request_id, _json, _call_id = request_id stage id in
    Ok (Some request_id)
;;

let params_object stage fields =
  match List.assoc_opt "params" fields with
  | None -> Ok (`Assoc [])
  | Some (`Assoc _ as params) -> Ok params
  | Some _ -> error stage "field \"params\" must be an object"
;;

let protocol_version params =
  Mcp_transport_protocol.initialize_protocol_version (Some params)
  |> Result.map Mcp_transport_protocol.negotiate_initialize_version
  |> Result.map_error (fun detail -> { stage = "MCP initialize"; detail })
;;

let tool_result_json ~id (result : tool_result) =
  let content, is_error =
    Runtime_official_client_tool.mcp_tool_result_content ~success:result.success
      ~content:result.content ~content_blocks:result.content_blocks
  in
  Mcp_transport_protocol.make_response
    ~id
    (`Assoc
       ([ "content", `List content ]
        @ if is_error then [ "isError", `Bool true ] else []))
;;

(* The tool can return before its reply is written. A cancellation during
   that interval still tells the transport not to confirm delivery. *)
let rec update_calls session change =
  let calls = Atomic.get session.calls in
  if not (Atomic.compare_and_set session.calls calls (change calls))
  then update_calls session change
;;

(* MCP 2025-11-25, Cancellation: a client that stops waiting for a request names
   it here. A notification that names no request, or one that has been answered,
   is ignored. *)
let withdraw_call session params =
  let named =
    match params with
    | `Assoc fields ->
      Option.bind (List.assoc_opt "requestId" fields) (fun id ->
        Result.to_option (Mcp_transport_protocol.request_id_of_yojson id))
    | _ -> None
  in
  Option.iter
    (fun named ->
       List.iter
         (fun (request_id, call) ->
            if Mcp_transport_protocol.request_id_equal request_id named
            then Runtime_tool_withdrawal.withdraw call)
         (Atomic.get session.calls))
    named
;;

let tools_call session ~id ~params =
  let stage = "MCP tools/call" in
  let* request_id, id, call_id = request_id stage id in
  let* fields = assoc_at stage params in
  let* name = required_string stage "name" fields in
  let* arguments =
    match List.assoc_opt "arguments" fields with
    | None -> Ok (`Assoc [])
    | Some (`Assoc _ as arguments) -> Ok arguments
    | Some _ -> error stage "field \"arguments\" must be an object"
  in
  let answer = function
    | None ->
      { request = Tools_call
      ; response =
          Some
            (Mcp_transport_protocol.make_error
               ~id
               (-32602)
               (Printf.sprintf "unknown official-client tool %S" name))
      ; tool_called = false
      }
    | Some result ->
      { request = Tools_call
      ; response = Some (tool_result_json ~id result)
      ; tool_called = true
      }
  in
  let withdrawal = Runtime_tool_withdrawal.create () in
  let release () =
    update_calls session (List.filter (fun (_, call) -> call != withdrawal))
  in
  update_calls session (fun calls -> (request_id, withdrawal) :: calls);
  Ok (Tool_call { name; call_id; arguments; withdrawal; answer; release })
;;

(* TEL-OK: pure fail-closed protocol decoder; the runtime caller owns terminal
   error telemetry and control-response delivery. *)
let decode_message message =
  let stage = "MCP message" in
  let* () = validate_message_value ~stage ~path:"$" message in
  let* fields = assoc_at stage message in
  let* () =
    reject_unknown_fields
      ~stage
      ~allowed:[ "jsonrpc"; "id"; "method"; "params" ]
      fields
  in
  let* jsonrpc = required_string stage "jsonrpc" fields in
  if jsonrpc <> "2.0"
  then error stage (Printf.sprintf "unsupported jsonrpc %S" jsonrpc)
  else
    let* method_name = required_string stage "method" fields in
    let* params = params_object stage fields in
    let* request_id = request_id_opt stage fields in
    Ok { method_name; request_id; params }
;;

let receive_message ~session ~server_name ~tool_specs message_json =
  let* message = decode_message message_json in
  match message.method_name, message.request_id with
    | "initialize", Some request_id ->
      (* [initialize] opens a handshake from any phase. Claude Code checks its
         SDK MCP servers on the first message it reads and, for a server it
         holds as failed or pending, builds a new client and handshakes again
         over the same control channel (client 2.1.289, [Mp] / [sdk_mcp_update]).
         A fresh client is a fresh MCP session, so the old phase is dropped and
         the new handshake starts at [Awaiting_initialized]. Refusing it failed
         the whole turn before admission. *)
      let expected = Atomic.get session.state in
      let id = Mcp_transport_protocol.request_id_to_yojson request_id in
      let* protocol_version = protocol_version message.params in
      let initialize_response =
        (* [tools] carries no [listChanged]: this server answers and never
           originates. MCP 2025-11-25 server/tools says a server declaring
           [listChanged] SHOULD send [notifications/tools/list_changed], and
           there is no channel here to send one on — [handle_message] returns
           [response : Yojson.Safe.t option], the HTTP transport answers GET
           with 405 rather than opening an SSE stream
           ([runtime_official_client_mcp_http.ml] `GET branch), and the Claude
           Code transport only ever carries a control_response back. The list
           is fixed for the session besides: [tool_specs] closes over an
           immutable list bound when the turn starts. Declaring the capability
           would promise a notification nothing can deliver about a set that
           does not change; the lane's real pin is elsewhere. *)
        Mcp_transport_protocol.make_response
          ~id
          (`Assoc
             [ "protocolVersion", `String protocol_version
             ; "capabilities", `Assoc [ "tools", `Assoc [] ]
             ; ( "serverInfo"
               , `Assoc
                   [ "name", `String server_name
                   ; "version", `String Build_version.current
                   ] )
             ])
      in
      let* () =
        transition_state
          session
          ~stage:"MCP initialize"
          ~expected
          ~next:
            { phase = Awaiting_initialized
            ; negotiated_protocol_version = Some protocol_version
            }
      in
      Ok
        (Answered
           { request = Initialize
           ; response = Some initialize_response
           ; tool_called = false
           })
    | "tools/list", Some request_id ->
      let* () = require_phase session ~stage:"MCP tools/list" Ready in
      let id = Mcp_transport_protocol.request_id_to_yojson request_id in
      Ok
        (Answered
           { request = Tools_list
           ; response =
               Some
                 (Mcp_transport_protocol.make_response
                    ~id
                    (`Assoc [ "tools", `List (tool_specs ()) ]))
           ; tool_called = false
           })
    | "tools/call", Some request_id ->
      let* () = require_phase session ~stage:"MCP tools/call" Ready in
      tools_call
        session
        ~id:(Mcp_transport_protocol.request_id_to_yojson request_id)
        ~params:message.params
    | "notifications/initialized", None ->
      let expected = Atomic.get session.state in
      let* () =
        match expected.phase with
        | Awaiting_initialized -> Ok ()
        | Awaiting_initialize | Ready ->
          error
            "MCP notifications/initialized"
            (Printf.sprintf
               "MCP session phase is %s; expected %s"
               (phase_to_string expected.phase)
               (phase_to_string Awaiting_initialized))
      in
      let* () =
        transition_state
          session
          ~stage:"MCP notifications/initialized"
          ~expected
          ~next:{ expected with phase = Ready }
      in
      Ok
        (Answered
           { request = Initialized_notification
           ; response = None
           ; tool_called = false
           })
    | "notifications/cancelled", None ->
      withdraw_call session message.params;
      Ok
        (Answered
           { request = Other_notification; response = None; tool_called = false })
    (* A notification carries no id, so there is nothing to answer and JSON-RPC
       forbids answering it. Returning a transport error here ended the session
       instead: agy sends [notifications/roots/list_changed] immediately after
       [notifications/initialized], got HTTP 400, and dropped the connection 32ms
       into every antigravity turn, taking all advertised tools with it before
       the model's first message (masc#28431). MCP 2025-06-18, Base Protocol /
       Notifications: "The receiver MUST NOT send a response." Unrecognized
       notifications are ignored; unrecognized *requests* still answer -32601
       below, because those do carry an id and do expect a reply. *)
    | _, None ->
      Ok
        (Answered
           { request = Other_notification; response = None; tool_called = false })
    | _, Some request_id ->
      let id = Mcp_transport_protocol.request_id_to_yojson request_id in
      Ok
        (Answered
           { request = Unsupported_request
           ; response =
               Some
                 (Mcp_transport_protocol.make_error
                    ~id
                    (-32601)
                    (Printf.sprintf "MCP method %S is not supported" message.method_name))
           ; tool_called = false
           })
;;

let is_initialize_request message_json =
  match decode_message message_json with
  | Ok { method_name = "initialize"; request_id = Some _; _ } -> true
  | Ok _ | Error _ -> false
;;

let handle_message ?defer_release ~session ~server_name ~tool_specs ~call_tool message_json =
  let* received = receive_message ~session ~server_name ~tool_specs message_json in
  match received with
  | Answered dispatch -> Ok dispatch
  | Tool_call { name; call_id; arguments; withdrawal; answer; release } ->
    let run () =
      let outcome =
        Runtime_tool_withdrawal.during withdrawal (fun () ->
          call_tool ~name ~call_id ~arguments)
      in
      Ok (answer outcome)
    in
    (match defer_release with
     | None -> Fun.protect ~finally:release run
     | Some defer ->
       defer release;
       run ())
;;
