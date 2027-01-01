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
    let* params = required_member stage "params" fields in
    Ok (Notification { method_; params })
  | Some _, Some _ | None, Some _ -> Runtime_codex_error.protocol_error stage "method must be a string"
  | None, None -> Runtime_codex_error.protocol_error stage "message has neither id nor method"
;;

module Reader = struct
  type sent = { thread_id : string; image_urls : string list }
  type t =
    { reader : Eio.Buf_read.t
    ; ordinary_limit : int
    ; sent : sent option
    }

  type line = Ordinary of string | Oversized of sent * string

  let of_flow ~max_size flow =
    { reader = Eio.Buf_read.of_flow ~max_size flow
    ; ordinary_limit = max_size
    ; sent = None
    }
  ;;

  let after_turn_start t ~thread_id ~image_urls =
    match image_urls with
    | [] -> t
    | _ :: _ ->
      let max_size =
        List.fold_left (fun size url ->
          size + min (Sys.max_string_length - size) (String.length url))
          t.ordinary_limit image_urls
      in
      (* The handshake may already have read part of the next line. *)
      let reader = Eio.Buf_read.of_flow ~max_size (Eio.Buf_read.as_flow t.reader) in
      { t with reader; sent = Some { thread_id; image_urls } }
  ;;

  let next { reader; ordinary_limit; sent } =
    let before = Eio.Buf_read.consumed_bytes reader in
    let text = Wire_line.line reader in
    let consumed = Eio.Buf_read.consumed_bytes reader - before in
    match sent with
    | Some input when consumed > ordinary_limit || String.length text >= ordinary_limit ->
      (* Count CRLF too. Even at EOF a full buffer needs room for a lookahead. *)
      Oversized (input, text)
    | None | Some _ -> Ordinary text
  ;;

  let rec same_images urls = function
    | [] -> List.is_empty urls
    | `Assoc fields :: rest ->
      (match List.assoc_opt "type" fields, urls with
       | Some (`String "text"), _ -> same_images urls rest
       | Some (`String "image"), url :: remaining ->
         (match List.assoc_opt "url" fields with
          | Some (`String echoed) when String.equal url echoed -> same_images remaining rest
          | _ -> false)
       | _ -> false)
    | _ :: _ -> false
  ;;

  (* The reader bounds the whole line. Prove that the only bytes we gave it
     beyond the ordinary bound are present in the user's image fields. *)
  let echoed { thread_id; image_urls } fields =
    match List.assoc_opt "threadId" fields, List.assoc_opt "item" fields with
    | Some (`String id), Some (`Assoc item) when String.equal id thread_id ->
      (match List.assoc_opt "type" item, List.assoc_opt "content" item with
       | Some (`String "userMessage"), Some (`List items) -> same_images image_urls items
       | _ -> false)
    | _ -> false
  ;;

  let decode = function
    | Ordinary text ->
      Runtime_official_client_json.decode_line ~name:__FUNCTION__ parse_wire_line text
    | Oversized (sent, text) ->
      let check line =
        match parse_wire_line line with
        | Ok (Notification { method_ = ("item/started" | "item/completed")
                           ; params = `Assoc fields } as message)
          when echoed sent fields -> Ok message
        | Error _ | Ok (Response _ | Response_error _ | Server_request _ | Notification _) ->
          Runtime_codex_error.protocol_error "stdout read"
            "line exceeds the limit without matching the submitted images"
      in
      Runtime_official_client_json.decode_line ~name:__FUNCTION__ check text
  ;;
end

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

(* Requests that carry model context. The wire method comes from the
   constructor, so a frame and its callback cannot name different methods. *)
type context_request = Start_thread | Resume_thread | Inject_items | Start_turn

let context_request_method = function
  | Start_thread -> Thread_start
  | Resume_thread -> Thread_resume
  | Inject_items -> Thread_inject_items
  | Start_turn -> Turn_start
;;

type outbound_frame =
  | Control
  | Tool_response

type io =
  { send : ?on_response_sent:(unit -> unit) -> outbound_frame -> Yojson.Safe.t -> unit
  ; send_context :
      ?on_write_start:(unit -> unit)
      -> context_request
      -> Yojson.Safe.t
      -> (unit, Runtime_codex_error.error) result
  ; receive : unit -> (wire_message, Runtime_codex_error.error) result
  ; turn_dispatched : thread_id:string -> image_urls:string list -> unit
  }

let send_control_request io ~id ~method_ ~params =
  io.send Control (`Assoc [ "id", `Int id; "method", `String method_; "params", params ])
;;

let send_context_request ?on_write_start io request ~id ~params =
  io.send_context
    ?on_write_start
    request
    (`Assoc
       [ "id", `Int id
       ; "method", `String (context_submission_method_label (context_request_method request))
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
