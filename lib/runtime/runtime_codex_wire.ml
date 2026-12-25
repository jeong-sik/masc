open Runtime_codex_error.Shared_json
open Result.Syntax

let client_version = Build_version.current

type wire_message =
  | Response of
      { id : int
      ; result : Yojson.Safe.t
      }
  | Response_error of
      { id : int
      ; code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
  | Notification of
      { method_ : string
      ; params : Yojson.Safe.t
      }
  | Server_request of
      { id : Yojson.Safe.t
      ; method_ : string
      ; params : Yojson.Safe.t
      }

let parse_rpc_error id fields =
  let stage = "JSON-RPC error" in
  let* error_json = required_member stage "error" fields in
  let* error_fields = assoc_at stage error_json in
  let* message = required_string stage "message" error_fields in
  let* code = Runtime_codex_error.required_int stage "code" error_fields in
  let data = List.assoc_opt "data" error_fields in
  Ok (Response_error { id; code = Some code; message; data })
;;

let parse_wire_line line =
  let stage = "JSON-RPC message" in
  let json_result =
    try Ok (Yojson.Safe.from_string line) with
    | Yojson.Json_error detail -> Runtime_codex_error.protocol_error stage ("invalid JSON: " ^ detail)
  in
  let* json = json_result in
  let* () = validate_unique_object_keys ~stage ~path:"$" json in
  let* fields = assoc_at stage json in
  match List.assoc_opt "id" fields, List.assoc_opt "method" fields with
  | Some id, Some (`String method_) ->
    let* params = required_member stage "params" fields in
    Ok (Server_request { id; method_; params })
  | Some (`Int id), None ->
    (match List.assoc_opt "error" fields with
     | Some _ -> parse_rpc_error id fields
     | None ->
       let* result = required_member stage "result" fields in
       Ok (Response { id; result }))
  | Some _, None -> Runtime_codex_error.protocol_error stage "response id must be an integer"
  | None, Some (`String method_) ->
    (* Malformed notifications are still errors for ordinary clients.
       A guarded turn also needs to know which method was malformed. *)
    let stage = if String.equal method_ "model/rerouted" then method_ else stage in
    let* params = required_member stage "params" fields in
    Ok (Notification { method_; params })
  | Some _, Some _ | None, Some _ -> Runtime_codex_error.protocol_error stage "method must be a string"
  | None, None -> Runtime_codex_error.protocol_error stage "message has neither id nor method"
;;

(* The context-bearing frames MASC writes to Codex stdin. The site that builds
   a frame names it here; nothing re-reads the serialized JSON to decide. A
   [Dynamic_tool_response] answers the app-server's [item/tool/call] with the
   tool's content items. *)
type context_submission_method =
  | Thread_start
  | Thread_resume
  | Thread_inject_items
  | Turn_start
  | Dynamic_tool_response

let context_submission_method_label = function
  | Thread_start -> "thread/start"
  | Thread_resume -> "thread/resume"
  | Thread_inject_items -> "thread/inject_items"
  | Turn_start -> "turn/start"
  | Dynamic_tool_response -> "item/tool/call"
;;

type outbound_frame =
  | Control
  | Context of context_submission_method

type io =
  { send :
      ?on_write_start:(unit -> unit)
      -> ?on_response_sent:(unit -> unit)
      -> outbound_frame
      -> Yojson.Safe.t
      -> unit
  ; receive : unit -> (wire_message, Runtime_codex_error.error) result
  ; set_receive_phase : Runtime_codex_config.receive_phase -> unit
  }

(* Requests that carry model context. The wire method comes from the
   constructor, so a frame and its callback cannot name different methods. *)
type context_request = Start_thread | Resume_thread | Inject_items | Start_turn

let context_request_method = function
  | Start_thread -> Thread_start
  | Resume_thread -> Thread_resume
  | Inject_items -> Thread_inject_items
  | Start_turn -> Turn_start
;;

let send_control_request io ~id ~method_ ~params =
  io.send Control (`Assoc [ "id", `Int id; "method", `String method_; "params", params ])
;;

let send_context_request ?on_write_start io request ~id ~params =
  let method_ = context_request_method request in
  io.send
    ?on_write_start
    (Context method_)
    (`Assoc
       [ "id", `Int id
       ; "method", `String (context_submission_method_label method_)
       ; "params", params
       ])
;;

let send_notification io method_ = io.send Control (`Assoc [ "method", `String method_ ])

let reject_server_request io id =
  io.send
    Control
    (`Assoc
       [ "id", id
       ; ( "error"
         , `Assoc
             [ "code", `Int (-32601)
             ; "message", `String "MASC does not support this app-server host request"
             ] )
       ])
;;

let rec await_response io ~id ~method_ =
  let* message = io.receive () in
  match message with
  | Response { id = response_id; result } when response_id = id -> Ok result
  | Response { id = response_id; _ } ->
    Runtime_codex_error.protocol_error method_
      (Printf.sprintf "received response id %d while waiting for %d" response_id id)
  | Response_error { id = response_id; code; message; data } when response_id = id ->
    Error (Runtime_codex_error.Rpc_error { method_; code; message; data })
  | Response_error { id = response_id; _ } ->
    Runtime_codex_error.protocol_error method_
      (Printf.sprintf "received error response id %d while waiting for %d" response_id id)
  | Notification _ -> await_response io ~id ~method_
  | Server_request { id; method_ = requested_method; _ } ->
    reject_server_request io id;
    Error (Runtime_codex_error.Unsupported_server_request requested_method)
;;

let parse_initialize result =
  let stage = "initialize" in
  let* fields = assoc_at stage result in
  optional_string stage "userAgent" fields
;;

let initialize_protocol io =
  send_control_request
    io
    ~id:1
    ~method_:"initialize"
    ~params:
      (`Assoc
         [ ( "clientInfo"
           , `Assoc
               [ "name", `String (Env_config_runtime.Official_clients.client_name ())
               ; "title", `String (Env_config_runtime.Official_clients.client_title ())
               ; "version", `String Build_version.current
               ] )
         ; "capabilities", `Assoc [ "experimentalApi", `Bool true ]
         ]);
  let* initialize = await_response io ~id:1 ~method_:"initialize" in
  let* user_agent = parse_initialize initialize in
  send_notification io "initialized";
  Ok user_agent
;;
