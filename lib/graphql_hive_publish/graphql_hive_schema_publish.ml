let max_answer_bytes = 256 * 1024

(* The log bound of Exec_policy.truncate_for_log (240 bytes) per message,
   and ten messages: a schema with many errors still logs one short line. *)
let max_logged_message_bytes = 240
let max_logged_messages = 10
let http_ok = 200
let http_too_many_requests = 429
let server_error_first = 500
let server_error_last = 599

type input =
  { target : Graphql_hive_settings.Target.t
  ; sdl : string
  ; commit : string
  ; author : string
  }

let mutation =
  {|mutation MascSchemaPublish($input: SchemaPublishInput!) {
  schemaPublish(input: $input) {
    __typename
    ... on SchemaPublishSuccess { initial valid linkToWebsite }
    ... on SchemaPublishError { valid linkToWebsite errors { edges { node { message } } } }
    ... on SchemaPublishMissingServiceError { message }
    ... on SchemaPublishMissingUrlError { message }
    ... on SchemaPublishRetry { reason }
    ... on GitHubSchemaPublishSuccess { message }
    ... on GitHubSchemaPublishError { message }
  }
}|}
;;

let request_body input =
  let input_json =
    `Assoc
      [ "target", `Assoc [ "byId", `String (Graphql_hive_settings.Target.to_string input.target) ]
      ; "author", `String input.author
      ; "commit", `String input.commit
      ; "schema", `Assoc [ "sdl", `String input.sdl ]
      ; "experimental_acceptBreakingChanges", `Bool true
      ; "supportsRetry", `Bool true
      ]
  in
  Yojson.Safe.to_string
    (`Assoc [ "query", `String mutation; "variables", `Assoc [ "input", input_json ] ])
;;

let request_headers ~token =
  [ "Authorization", "Bearer " ^ token
  ; "Content-Type", "application/json"
  ; "Accept", "application/graphql-response+json"
  ]
;;

type result =
  | Success of
      { initial : bool
      ; valid : bool
      ; link : string option
      }
  | Error_result of
      { valid : bool
      ; messages : string list
      ; link : string option
      }
  | Missing_service_error of string
  | Missing_url_error of string
  | Retry of string
  | Git_hub_success of string
  | Git_hub_error of string

type body =
  | Result of result
  | Graphql_errors of string list
  | Unknown_result of string
  | Unreadable

let field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

open Option.Syntax

let string_field name json =
  match field name json with
  | Some (`String s) -> Some s
  | Some _ | None -> None
;;

let bool_field name json =
  match field name json with
  | Some (`Bool b) -> Some b
  | Some _ | None -> None
;;

(* [linkToWebsite] is nullable: absent or null is no link, any other type
   is not the union's shape. *)
let link_field json =
  match field "linkToWebsite" json with
  | Some (`String s) -> Some (Some s)
  | Some `Null | None -> Some None
  | Some _ -> None
;;

let error_entry_message entry =
  match string_field "message" entry with
  | Some message -> message
  | None -> Yojson.Safe.to_string entry
;;

let graphql_error_messages json =
  match field "errors" json with
  | Some (`List entries) -> List.map error_entry_message entries
  | Some _ | None -> []
;;

let schema_error_messages json =
  let* errors = field "errors" json in
  match field "edges" errors with
  | Some (`List edges) ->
    List.fold_right
      (fun edge acc ->
         let* acc = acc in
         let* node = field "node" edge in
         let* message = string_field "message" node in
         Some (message :: acc))
      edges
      (Some [])
  | Some _ | None -> None
;;

let read_member typename payload =
  let message () = string_field "message" payload in
  match typename with
  | "SchemaPublishSuccess" ->
    let* initial = bool_field "initial" payload in
    let* valid = bool_field "valid" payload in
    let* link = link_field payload in
    Some (Result (Success { initial; valid; link }))
  | "SchemaPublishError" ->
    let* valid = bool_field "valid" payload in
    let* link = link_field payload in
    let* messages = schema_error_messages payload in
    Some (Result (Error_result { valid; messages; link }))
  | "SchemaPublishMissingServiceError" ->
    Option.map (fun m -> Result (Missing_service_error m)) (message ())
  | "SchemaPublishMissingUrlError" ->
    Option.map (fun m -> Result (Missing_url_error m)) (message ())
  | "SchemaPublishRetry" ->
    Option.map (fun r -> Result (Retry r)) (string_field "reason" payload)
  | "GitHubSchemaPublishSuccess" -> Option.map (fun m -> Result (Git_hub_success m)) (message ())
  | "GitHubSchemaPublishError" -> Option.map (fun m -> Result (Git_hub_error m)) (message ())
  | other -> Some (Unknown_result other)
;;

let read_body text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> Unreadable
  | json ->
    (match graphql_error_messages json with
     | _ :: _ as messages -> Graphql_errors messages
     | [] ->
       let read =
         let* data = field "data" json in
         let* payload = field "schemaPublish" data in
         let* typename = string_field "__typename" payload in
         read_member typename payload
       in
       Option.value read ~default:Unreadable)
;;

type retry_reason =
  | No_response of Masc_http_client.failure
  | Server_error of int
  | Rate_limited
  | Publish_busy of string

type 'rejected stop_reason =
  | Refused_status of
      { status : int
      ; messages : string list
      }
  | Errors_in_body of string list
  | Rejected of 'rejected
  | Unknown_typename of string
  | Unreadable_body
  | Answer_too_large of
      { status : int
      ; limit : int
      }
  | Not_sent of Masc_http_client.Pool.invalid_request

type step =
  | Published of
      { initial : bool
      ; valid : bool
      ; link : string option
      }
  | Retry_after of
      { seconds : float
      ; reason : retry_reason
      }
  | Stop of result stop_reason

type 'rejected unanswered =
  | Retry_later of
      { seconds : float
      ; reason : retry_reason
      }
  | Stopped_by of 'rejected stop_reason

(* Positive whole seconds only. [0] would resend at once, and an HTTP-date
   is not read; both fall back to the publish period, which RFC §3.2 names
   for a 429 that gives no time. *)
let retry_after_seconds headers =
  List.find_map
    (fun (name, value) ->
       if String.equal (String.lowercase_ascii name) "retry-after"
       then (
         match int_of_string_opt (String.trim value) with
         | Some seconds when seconds > 0 -> Some (float_of_int seconds)
         | Some _ | None -> None)
       else None)
    headers
;;

let messages_of_body text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> []
  | json -> graphql_error_messages json
;;

let step_of_result ~retry_seconds = function
  | Success { initial; valid; link } -> Published { initial; valid; link }
  | Retry reason -> Retry_after { seconds = retry_seconds; reason = Publish_busy reason }
  | (Error_result _ | Missing_service_error _ | Missing_url_error _ | Git_hub_success _
    | Git_hub_error _) as rejected -> Stop (Rejected rejected)
;;

(* The status decides first: 429 and 5xx retry whatever their body holds,
   a 200 is read, every other status stops. *)
type status_class =
  | Answered
  | Too_many_requests
  | Server_failed
  | Refused

let classify status =
  if status = http_ok
  then Answered
  else if status = http_too_many_requests
  then Too_many_requests
  else if status >= server_error_first && status <= server_error_last
  then Server_failed
  else Refused
;;

let answered ~retry_seconds = function
  | Error
      (Masc_http_client.Request_failed
         (Masc_http_client.Pool.Body_limit_exceeded { status; limit })) ->
    (match classify status with
     (* The pool keeps no headers past the limit, so a 429 waits a period. *)
     | Too_many_requests ->
       Error (Retry_later { seconds = retry_seconds; reason = Rate_limited })
     | Server_failed ->
       Error (Retry_later { seconds = retry_seconds; reason = Server_error status })
     | Answered | Refused -> Error (Stopped_by (Answer_too_large { status; limit })))
  | Error (Masc_http_client.Request_failed (Masc_http_client.Pool.Invalid_request invalid)) ->
    Error (Stopped_by (Not_sent invalid))
  | Error
      (( Masc_http_client.Pool_unavailable
       | Masc_http_client.Request_failed
           ( Masc_http_client.Pool.Connect_failed _ | Masc_http_client.Pool.Connect_held_back _
           | Masc_http_client.Pool.Timed_out _ | Masc_http_client.Pool.Idle_timed_out _
           | Masc_http_client.Pool.Exchange_failed _ ) ) as failure) ->
    Error (Retry_later { seconds = retry_seconds; reason = No_response failure })
  | Ok (response : Masc_http_client.response) ->
    (match classify response.status with
     | Answered -> Ok response.body
     | Too_many_requests ->
       let seconds =
         Option.value (retry_after_seconds response.headers) ~default:retry_seconds
       in
       Error (Retry_later { seconds; reason = Rate_limited })
     | Server_failed ->
       Error (Retry_later { seconds = retry_seconds; reason = Server_error response.status })
     | Refused ->
       Error
         (Stopped_by
            (Refused_status
               { status = response.status; messages = messages_of_body response.body })))
;;

let step ~retry_seconds answer =
  match answered ~retry_seconds answer with
  | Error (Retry_later { seconds; reason }) -> Retry_after { seconds; reason }
  | Error (Stopped_by reason) -> Stop reason
  | Ok body ->
    (match read_body body with
     | Result result -> step_of_result ~retry_seconds result
     | Graphql_errors messages -> Stop (Errors_in_body messages)
     | Unknown_result typename -> Stop (Unknown_typename typename)
     | Unreadable -> Stop Unreadable_body)
;;

(* Every text Hive wrote is cut to the same bound before it is logged. *)
let cut message =
  String_util.to_string
    (String_util.utf8_safe ~max_bytes:max_logged_message_bytes ~suffix:"..." message)
;;

let retry_reason_to_string = function
  | No_response failure -> "no response: " ^ cut (Masc_http_client.failure_to_string failure)
  | Server_error status -> Printf.sprintf "HTTP %d" status
  | Rate_limited -> "HTTP 429"
  | Publish_busy reason -> "registry busy: " ^ cut reason
;;

let join messages =
  let shown = List.filteri (fun i _ -> i < max_logged_messages) messages in
  let left_out = List.length messages - List.length shown in
  String.concat "; " (List.map cut shown)
  ^ if left_out > 0 then Printf.sprintf " (+%d more)" left_out else ""
;;

let result_to_string = function
  | Success { initial; valid; _ } ->
    Printf.sprintf "SchemaPublishSuccess (initial=%b, valid=%b)" initial valid
  | Error_result { valid; messages; _ } ->
    Printf.sprintf "SchemaPublishError (valid=%b): %s" valid (join messages)
  | Missing_service_error m -> "SchemaPublishMissingServiceError: " ^ cut m
  | Missing_url_error m -> "SchemaPublishMissingUrlError: " ^ cut m
  | Retry r -> "SchemaPublishRetry: " ^ cut r
  | Git_hub_success m -> "GitHubSchemaPublishSuccess: " ^ cut m
  | Git_hub_error m -> "GitHubSchemaPublishError: " ^ cut m
;;

let describe_stop rejected_to_string = function
  | Refused_status { status; messages = [] } -> Printf.sprintf "HTTP %d" status
  | Refused_status { status; messages } -> Printf.sprintf "HTTP %d: %s" status (join messages)
  | Errors_in_body messages -> "GraphQL errors: " ^ join messages
  | Rejected rejected -> rejected_to_string rejected
  | Unknown_typename typename -> "unknown result " ^ cut typename
  | Unreadable_body -> "unreadable 200 body"
  | Answer_too_large { status; limit } ->
    Printf.sprintf "HTTP %d answer over %d bytes" status limit
  | Not_sent (Masc_http_client.Pool.Negative_body_limit limit) ->
    Printf.sprintf "request not sent: negative body limit %d" limit
  | Not_sent Masc_http_client.Pool.No_resolved_addresses ->
    "request not sent: no resolved addresses"
  | Not_sent Masc_http_client.Pool.Not_an_http_address ->
    "request not sent: not an http address"
;;

let stop_reason_to_string reason = describe_stop result_to_string reason
