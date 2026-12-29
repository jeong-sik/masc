open Result.Syntax

type destination =
  { endpoint : string
  ; model : string
  ; api_key : string
  }

type destinations =
  | Servers of (destination * destination list)
  | Order of System_one_order.t

type destination_id =
  { destination_uri : string
  ; model : string
  }

type refusal =
  | Order_refusal of System_one_order.refusal
  | Transport_failure of string
  | Http_response_failure of
      { status : int
      ; destination_uri : string
      ; body : string
      ; detail : string
      }

type attempt =
  { destination_uri : string
  ; model : string
  ; refusal : refusal
  }

type failure =
  { first_attempt : attempt
  ; later_attempts : attempt list
  }

type evaluated =
  { response : System_one_types.eval_response
  ; destination : destination_id
  ; request_body_sha256 : string
  ; passed_over : attempt list
  }

let endpoint_for_observation endpoint =
  Uri.of_string endpoint
  |> fun uri -> Uri.with_userinfo uri None
  |> fun uri -> Uri.with_query uri []
  |> fun uri -> Uri.with_fragment uri None
  |> Uri.to_string
;;

let identify (destination : destination) : destination_id =
  { destination_uri = endpoint_for_observation destination.endpoint
  ; model = destination.model
  }
;;

let order_id (target : System_one_order.target) : destination_id =
  { destination_uri = target.destination_uri; model = target.model }
;;

let identify_all = function
  | Servers (first, rest) -> identify first, List.map identify rest
  | Order order ->
    let first, rest = System_one_order.targets order in
    order_id first, List.map order_id rest
;;

let destination_id_to_yojson ({ destination_uri; model } : destination_id) =
  `Assoc [ "destination_uri", `String destination_uri; "model", `String model ]
;;

let redact_credentials ~endpoint ~api_key detail =
  let displayed = endpoint_for_observation endpoint in
  let normalized = Uri.of_string endpoint |> Uri.to_string in
  detail
  |> String_util.replace_substring ~needle:endpoint ~by:displayed
  |> String_util.replace_substring ~needle:normalized ~by:displayed
  |> String_util.replace_substring ~needle:api_key ~by:"[REDACTED]"
;;

let redact_diagnostic ~endpoint ~api_key detail =
  redact_credentials ~endpoint ~api_key detail
  |> Observability_redact.redact_text
  |> String_util.sanitize_utf8
;;

let transport_failure ~endpoint ~api_key detail =
  Transport_failure (redact_diagnostic ~endpoint ~api_key detail)
;;

let refusal_to_string = function
  | Order_refusal reason -> System_one_order.refusal_detail reason
  | Transport_failure detail -> "system_one: transport failure: " ^ detail
  | Http_response_failure { status; destination_uri; detail; _ } ->
    Printf.sprintf "system_one: HTTP %d returned by %s: %s" status destination_uri detail
;;

let refusal_to_yojson = function
  | Order_refusal reason ->
    let kind = match reason with
      | Before_dispatch _ -> "order_not_dispatched"
      | Slot _ -> "order"
    in
    `Assoc [ "kind", `String kind; "detail", `String (System_one_order.refusal_detail reason) ]
  | Transport_failure detail ->
    `Assoc [ "kind", `String "transport"; "detail", `String detail ]
  | Http_response_failure { status; destination_uri; body; detail } ->
    let body =
      if String_util.is_valid_utf8 body then `String body
      else `Assoc
        [ "encoding", `String "base64"
        ; "content", `String (Base64.encode_string body)
        ; "total_bytes", `Int (String.length body)
        ]
    in
    `Assoc
      [ "kind", `String "http_response"
      ; "status", `Int status
      ; "destination_uri", `String destination_uri
      ; "body", body
      ; "detail", `String detail
      ]
;;

let attempts { first_attempt; later_attempts } = first_attempt :: later_attempts

let attempt_to_yojson { destination_uri; model; refusal } =
  `Assoc
    [ "destination_uri", `String destination_uri
    ; "model", `String model
    ; "refusal", refusal_to_yojson refusal
    ]
;;

let failure_to_string failure =
  match attempts failure with
  | [ only ] -> refusal_to_string only.refusal
  | asked ->
    (match failure.first_attempt.refusal with
     | Order_refusal _ -> "system_one: model order produced no decision: "
     | Http_response_failure _ | Transport_failure _ -> "system_one: every destination refused: ")
    ^ String.concat
        "; "
        (List.map
           (fun (attempt : attempt) ->
              Printf.sprintf
                "%s (%s): %s"
                attempt.destination_uri
                attempt.model
                (refusal_to_string attempt.refusal))
           asked)
;;

let refusal_summary ({ destination_uri; refusal; _ } : attempt) =
  match refusal with
  | Order_refusal reason ->
    Printf.sprintf "%s: %s" destination_uri (System_one_order.refusal_detail reason)
  | Transport_failure detail -> Printf.sprintf "%s did not answer: %s" destination_uri detail
  | Http_response_failure { status = 200; _ } ->
    Printf.sprintf "the answer of %s could not be read" destination_uri
  | Http_response_failure { status; _ } ->
    Printf.sprintf "%s answered HTTP %d" destination_uri status
;;

let failure_summary failure =
  String.concat "; " (List.map refusal_summary (attempts failure))
;;

let failure_to_yojson failure =
  let kind = match failure.first_attempt.refusal with
    | Order_refusal _ -> "order_failed"
    | Http_response_failure _ | Transport_failure _ -> "every_destination_refused"
  in
  `Assoc
    [ "kind", `String kind
    ; "attempts", `List (List.map attempt_to_yojson (attempts failure))
    ]
;;

(* One destination: post the body with its model id and decode what it
   returns. [Error] is that destination's refusal. *)
let ask ~clock ~state ~questions { endpoint; model; api_key } =
  let request_json = System_one_types.request_to_yojson ~model ~state ~questions in
  let body = Yojson.Safe.to_string request_json in
  let request_body_sha256 = Agent_core_sha256.hex body in
  let headers =
    [ "authorization", "Bearer " ^ api_key
    ; "content-type", "application/json"
    ; "accept", "application/json"
    ]
  in
  let* status, response_body =
    Masc_http_client.post_sync ~clock
      ~timeout_sec:Masc_http_client.default_request_timeout_sec
      ~url:endpoint ~headers ~body ()
    |> Result.map_error (transport_failure ~endpoint ~api_key)
  in
  let failed detail =
    Error
      (Http_response_failure
         { status
         ; destination_uri = endpoint_for_observation endpoint
         ; body = redact_credentials ~endpoint ~api_key response_body
         ; detail = redact_diagnostic ~endpoint ~api_key detail
         })
  in
  if not (String_util.is_valid_utf8 response_body) then
    failed "response body is not valid UTF-8"
  else if status = 200
  then
    let* parsed_json =
      match Yojson.Safe.from_string response_body with
      | json -> Ok json
      | exception Yojson.Json_error msg -> failed ("invalid response JSON: " ^ msg)
    in
    (match System_one_types.eval_response_of_yojson parsed_json with
     | Error detail -> failed detail
     | Ok response -> Ok (response, request_body_sha256))
  else
    failed response_body
;;

type refusal_class =
  | Runtime_unavailable
  | Runtime_busy
  | Payment_required
  | Credential_refused
  | Rate_limited
  | Server_error
  | Request_refused
  | Response_unusable
  | Transport

let refusal_class = function
  | Order_refusal (Before_dispatch _ | Slot (Silent Not_called)) -> None
  | Order_refusal (Slot (Refused _)) -> Some Request_refused
  | Order_refusal (Slot (Silent (Unusable _))) -> Some Response_unusable
  | Order_refusal (Slot (Silent Unavailable)) -> Some Runtime_unavailable
  | Order_refusal (Slot (Silent Busy)) -> Some Runtime_busy
  | Order_refusal (Slot (Silent (Overdue | Lost))) | Transport_failure _ -> Some Transport
  | Http_response_failure { status; _ } ->
    Some
      (if status = 402 then Payment_required
       else if status = 401 || status = 403 then Credential_refused
       else if status = 429 then Rate_limited
       else if status >= 500 && status <= 599 then Server_error
       else if status >= 400 && status <= 499 then Request_refused
       else Response_unusable)
;;

let refusal_class_to_string = function
  | Runtime_unavailable -> "runtime_unavailable"
  | Runtime_busy -> "runtime_busy"
  | Payment_required -> "payment_required"
  | Credential_refused -> "credential_refused"
  | Rate_limited -> "rate_limited"
  | Server_error -> "server_error"
  | Request_refused -> "request_refused"
  | Response_unusable -> "response_unusable"
  | Transport -> "transport"
;;

type destination_outcome =
  | Answered of { at : float }
  | Refusing of
      { since : float
      ; last_at : float
      ; last : refusal_class
      ; last_answer_at : float option
      }

module Destination_key = struct
  type t = destination_id

  let compare (a : t) (b : t) =
    match String.compare a.destination_uri b.destination_uri with
    | 0 -> String.compare a.model b.model
    | order -> order
  ;;
end

module Outcomes = Map.Make (Destination_key)

(* The latest outcome of every destination this process asked (RFC-0484
   §3.2). An immutable map behind an atomic: asks run on several fibers and
   domains, readers take a snapshot without waiting. No call is refused
   here; the Librarian gate reads it to decide whether a refused original
   retains a new attempt. *)
let outcomes : destination_outcome Outcomes.t Atomic.t = Atomic.make Outcomes.empty

let note_outcome key update =
  Atomic_util.update outcomes (fun current ->
    Outcomes.update key (fun previous -> Some (update previous)) current)
;;

let note_answer key ~at = note_outcome key (fun _ -> Answered { at })

let note_refusal key ~at refusal =
  match refusal_class refusal with
  | None -> ()
  | Some last ->
    note_outcome key (function
      | None -> Refusing { since = at; last_at = at; last; last_answer_at = None }
      | Some (Answered { at = answered_at }) ->
        Refusing { since = at; last_at = at; last; last_answer_at = Some answered_at }
      | Some (Refusing refusing) -> Refusing { refusing with last_at = at; last })
;;

let destination_outcomes () = Outcomes.bindings (Atomic.get outcomes)

(* Every refusal moves the walk on, whatever it says. The destinations share
   the state and the questions but not the body: each is asked for its own
   model id, and their limits differ, so one server calling a request wrong
   or too large says nothing about the next. A request that really is wrong
   costs one refused call per destination and ends with all of them on
   record. *)
let evaluate_servers
      ~clock
      ~destinations:(first, rest)
      ~state
      ~questions
      ()
  =
  (* [refused_so_far] is every destination asked before this one, in the
     order asked; [None] before the first is asked. *)
  let attempts_so_far = function
    | None -> []
    | Some refused -> attempts refused
  in
  let rec walk refused_so_far destination rest =
    match ask ~clock ~state ~questions destination with
    | Ok (response, request_body_sha256) ->
      note_answer (identify destination) ~at:(Time_compat.now ());
      Ok
        { response
        ; destination = identify destination
        ; request_body_sha256
        ; passed_over = attempts_so_far refused_so_far
        }
    | Error refusal ->
      let asked = identify destination in
      note_refusal asked ~at:(Time_compat.now ()) refusal;
      let attempt =
        { destination_uri = asked.destination_uri; model = asked.model; refusal }
      in
      let refused =
        match refused_so_far with
        | None -> { first_attempt = attempt; later_attempts = [] }
        | Some { first_attempt; later_attempts } ->
          { first_attempt; later_attempts = later_attempts @ [ attempt ] }
      in
      (match rest with
       | next :: rest -> walk (Some refused) next rest
       | [] -> Error refused)
  in
  walk None first rest
;;

let evaluate_order ~clock ~state ~questions order =
  let record ((target : System_one_order.target), reason) =
    let id = order_id target in
    let refusal = Order_refusal reason in
    note_refusal id ~at:(Time_compat.now ()) refusal;
    { destination_uri = id.destination_uri; model = id.model; refusal }
  in
  match System_one_order.ask ~clock ~state ~questions order with
  | Ok { target; response; request_body_sha256; passed } ->
    let passed_over = List.map record passed in
    let destination = order_id target in
    note_answer destination ~at:(Time_compat.now ());
    Ok { response; destination; request_body_sha256; passed_over }
  | Error (first, rest) ->
    let first_attempt = record first in
    Error { first_attempt; later_attempts = List.map record rest }
;;

let evaluate ~clock ~destinations ~state ~questions () =
  match destinations with
  | Servers destinations -> evaluate_servers ~clock ~destinations ~state ~questions ()
  | Order order -> evaluate_order ~clock ~state ~questions order
;;

module For_testing = struct
  let transport_failure = transport_failure
end

type failure_kind = Capacity_refused | Other_refusal

let failure_kind failure =
  let capacity (attempt : attempt) = match attempt.refusal with
    | Http_response_failure {status=400;body;_} ->
      (try match Yojson.Safe.from_string body with
       | `Assoc fields ->
         (match String_assoc.unique "detail" fields with
          | Some (`Assoc detail) -> String_assoc.unique "error_type" detail = Some (`String "max_tokens_exceeded")
          | _ -> false)
       | _ -> false
       with Yojson.Json_error _ -> false)
    | Order_refusal (Slot (Refused (Sized _))) -> true
    | Order_refusal (Before_dispatch _ | Slot (Refused Unsized | Silent _))
    | Transport_failure _ | Http_response_failure _ -> false in
  if List.for_all capacity (attempts failure) then Capacity_refused else Other_refusal
