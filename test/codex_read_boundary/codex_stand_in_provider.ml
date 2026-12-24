(* A model provider on loopback for the suites that run a real Codex. It
   speaks the part of the Responses API Codex needs for one turn: a POST to
   the responses path is one model request, answered with the output items the
   test chose for it. No model is called. *)

type output =
  | Custom_call of
      { call_id : string
      ; name : string
      ; input : string
      }
  | Function_call of
      { call_id : string
      ; name : string
      ; namespace : string option
      ; arguments : Yojson.Safe.t
      }
  | Message of string

type t =
  { port : int
  ; failures : string list ref (* newest first *)
  }

let api_root = "/v1"
let responses_path = api_root ^ "/responses"

(* The account a made-up ChatGPT login names. *)
let account_id = "made-up-account"

(* Codex asks the service of a ChatGPT login where the account's workspace is
   served, and reads no account without an answer. It takes an https origin
   only, so this one names a port where nothing listens. Model requests still
   go to [openai_base_url]. *)
let accounts_check_path = "/wham/accounts/check"

let accounts_check =
  `Assoc
    [ ( "accounts"
      , `List
          [ `Assoc
              [ "id", `String account_id
              ; "workspace_backend_origin", `String "https://127.0.0.1:9"
              ; "account_routing_override", `String "NO_CONSTRAINT"
              ]
          ] )
    ]
;;

let item_json ~index = function
  | Custom_call { call_id; name; input } ->
    `Assoc
      [ "type", `String "custom_tool_call"
      ; "call_id", `String call_id
      ; "name", `String name
      ; "input", `String input
      ]
  | Function_call { call_id; name; namespace; arguments } ->
    `Assoc
      ([ "type", `String "function_call"
       ; "call_id", `String call_id
       ; "name", `String name
       ; "arguments", `String (Yojson.Safe.to_string arguments)
       ]
       @
       match namespace with
       | None -> []
       | Some namespace -> [ "namespace", `String namespace ])
  | Message text ->
    `Assoc
      [ "type", `String "message"
      ; "role", `String "assistant"
      ; "id", `String (Printf.sprintf "msg_%d" index)
      ; "content", `List [ `Assoc [ "type", `String "output_text"; "text", `String text ] ]
      ]
;;

let event name fields =
  let data = `Assoc (("type", `String name) :: fields) in
  Printf.sprintf "event: %s\ndata: %s\n\n" name (Yojson.Safe.to_string data)
;;

let stream ~index outputs =
  let response_id = `String (Printf.sprintf "resp_%d" index) in
  let usage =
    `Assoc
      [ "input_tokens", `Int 0
      ; "input_tokens_details", `Null
      ; "output_tokens", `Int 0
      ; "output_tokens_details", `Null
      ; "total_tokens", `Int 0
      ]
  in
  String.concat
    ""
    ([ event "response.created" [ "response", `Assoc [ "id", response_id ] ] ]
     @ List.map (fun output -> event "response.output_item.done" [ "item", item_json ~index output ]) outputs
     @ [ event "response.completed" [ "response", `Assoc [ "id", response_id; "usage", usage ] ] ])
;;

(* [answer ~index body] chooses the output items of model request [index],
   counted from 0. It runs when the request arrives, so it sees what the
   earlier calls left behind. *)
let serve ~sw ~net ~answer =
  let model_requests = ref 0 in
  let failures = ref [] in
  let failed detail =
    failures := detail :: !failures;
    Cohttp_eio.Server.respond_string ~status:`Bad_request ~body:"" ()
  in
  let handler _conn request body =
    let raw = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let resource = Http.Request.resource request in
    match Http.Request.meth request with
    | `POST when String.equal resource responses_path ->
      let index = !model_requests in
      incr model_requests;
      (match Yojson.Safe.from_string raw with
       | exception (Yojson.Json_error _ | Yojson.End_of_input) ->
         failed (Printf.sprintf "model request %d was not JSON" index)
       | json ->
         Cohttp_eio.Server.respond_string
           ~headers:(Http.Header.of_list [ "content-type", "text/event-stream" ])
           ~status:`OK
           ~body:(stream ~index (answer ~index json))
           ())
    | `GET when String.equal resource responses_path ->
      (* Codex tries a WebSocket first. This status sends it to the POST at
         once; any other makes it try five times more. *)
      Cohttp_eio.Server.respond_string ~status:`Upgrade_required ~body:"" ()
    | `GET when String.ends_with ~suffix:accounts_check_path resource ->
      Cohttp_eio.Server.respond_string ~status:`OK ~body:(Yojson.Safe.to_string accounts_check) ()
    | `POST | `GET | `HEAD | `PUT | `DELETE | `CONNECT | `OPTIONS | `TRACE | `PATCH | `Other _ ->
      (* What else a ChatGPT login makes Codex ask its account's service. A
         turn needs none of it. *)
      Cohttp_eio.Server.respond_string ~status:`Not_found ~body:"" ()
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  match Eio.Net.listening_addr socket with
  | `Unix _ -> Error "the stand-in provider has no TCP address"
  | `Tcp (_, port) ->
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Cohttp_eio.Server.run
        socket
        (Cohttp_eio.Server.make ~callback:handler ())
        ~on_error:(fun exn -> failures := Printexc.to_string exn :: !failures));
    Ok { port; failures }
;;

let base_url t = Printf.sprintf "http://127.0.0.1:%d%s" t.port api_root

(* Oldest first. *)
let failures t = List.rev !(t.failures)
