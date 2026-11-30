(** See [lsp_jsonrpc.mli]. *)

type request_id =
  | Int_id of int
  | String_id of string

type server_request =
  | Configuration of { items : int }
  | Register_capability
  | Unregister_capability
  | Create_work_done_progress
  | Show_message_request
  | Unknown_method of string
  | Malformed_params of
      { method_ : string
      ; reason : string
      }

type incoming =
  | Response of
      { id : int
      ; outcome : (Yojson.Safe.t, string) result
      }
  | Server_request of
      { id : request_id
      ; request : server_request
      }
  | Notification of
      { method_ : string
      ; params : Yojson.Safe.t
      }

(* LSP 3.17 ErrorCodes, the two this client answers with. *)
type error_code =
  | Method_not_found
  | Invalid_params

let wire_code = function
  | Method_not_found -> -32601
  | Invalid_params -> -32602
;;

let request_id_to_json = function
  | Int_id n -> `Int n
  | String_id s -> `String s
;;

let configuration params =
  let method_ = "workspace/configuration" in
  match params with
  | `Assoc fields ->
    (match List.assoc_opt "items" fields with
     | Some (`List items) -> Configuration { items = List.length items }
     | Some _ | None -> Malformed_params { method_; reason = "params.items is not an array" })
  | _ -> Malformed_params { method_; reason = "params is not an object" }
;;

(* The wire names a method with a string; this is the one place it is read,
   into the variant every later step matches on. *)
let server_request ~method_ params =
  match method_ with
  | "workspace/configuration" -> configuration params
  | "client/registerCapability" -> Register_capability
  | "client/unregisterCapability" -> Unregister_capability
  | "window/workDoneProgress/create" -> Create_work_done_progress
  | "window/showMessageRequest" -> Show_message_request
  | _ -> Unknown_method method_
;;

let response_outcome ~id fields =
  match List.assoc_opt "result" fields with
  | Some result -> Ok result
  | None ->
    (match List.assoc_opt "error" fields with
     | Some (`Assoc err_fields) ->
       let msg =
         match List.assoc_opt "message" err_fields with
         | Some (`String s) -> s
         | _ -> "unknown LSP error"
       in
       (* ocamllsp answers an internal failure with the bare message
          "uncaught exception" and puts the exception itself under
          [data.exn] (e.g. a cmi magic-number mismatch from a build made
          by another compiler). Carry it, or the operator only sees the
          bare message. *)
       let detail =
         match List.assoc_opt "data" err_fields with
         | Some (`Assoc data) ->
           (match List.assoc_opt "exn" data with
            | Some (`String exn) -> " (" ^ exn ^ ")"
            | _ -> "")
         | _ -> ""
       in
       Error (Printf.sprintf "LSP error for request %d: %s%s" id msg detail)
     | Some _ -> Error (Printf.sprintf "LSP error for request %d" id)
     | None -> Error (Printf.sprintf "LSP response missing result/error for %d" id))
;;

let params_of fields = Option.value (List.assoc_opt "params" fields) ~default:`Null

let parse (json : Yojson.Safe.t) : (incoming, string) result =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "id" fields, List.assoc_opt "method" fields with
     | Some (`Int n), Some (`String method_) ->
       let request = server_request ~method_ (params_of fields) in
       Ok (Server_request { id = Int_id n; request })
     | Some (`String s), Some (`String method_) ->
       let request = server_request ~method_ (params_of fields) in
       Ok (Server_request { id = String_id s; request })
     | Some _, Some (`String method_) ->
       Error (Printf.sprintf "request %s has an id that is neither an integer nor a string" method_)
     | None, Some (`String method_) -> Ok (Notification { method_; params = params_of fields })
     | (Some _ | None), Some _ -> Error "method is not a string"
     | Some (`Int id), None -> Ok (Response { id; outcome = response_outcome ~id fields })
     | Some _, None -> Error "response id is not an integer, and this client sends no other"
     | None, None -> Error "message has neither id nor method")
  | _ -> Error "message is not an object"
;;

let response ~id request =
  let outcome =
    match request with
    | Configuration { items } -> Ok (`List (List.init items (fun _ -> `Null)))
    | Register_capability
    | Unregister_capability
    | Create_work_done_progress
    | Show_message_request -> Ok `Null
    | Unknown_method method_ ->
      Error (Method_not_found, Printf.sprintf "this client does not handle %s" method_)
    | Malformed_params { method_; reason } ->
      Error (Invalid_params, Printf.sprintf "%s: %s" method_ reason)
  in
  let body =
    match outcome with
    | Ok result -> [ "result", result ]
    | Error (code, message) ->
      [ "error", `Assoc [ "code", `Int (wire_code code); "message", `String message ] ]
  in
  `Assoc (("jsonrpc", `String "2.0") :: ("id", request_id_to_json id) :: body)
;;
