open Result.Syntax

type destination =
  { endpoint : string
  ; model : string
  ; api_key : string
  }

type route =
  | Servers of (destination * destination list)
  | Order of System_one_order.t

type destinations =
  { route : route
  ; is_current : unit -> bool
  }

type destination_id = System_one_order.target =
  { destination_uri : string
  ; model : string
  }

type refusal =
  | Not_dispatched of System_one_order.non_dispatch
  | Order_refusal of System_one_order.slot_refusal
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

let identify_all destinations =
  match destinations.route with
  | Servers (first, rest) -> identify first, List.map identify rest
  | Order order -> System_one_order.targets order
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
  | Not_dispatched reason -> "system_one: not dispatched: " ^ System_one_order.non_dispatch_detail reason
  | Order_refusal reason -> System_one_order.slot_detail reason
  | Transport_failure detail -> "system_one: transport failure: " ^ detail
  | Http_response_failure { status; destination_uri; detail; _ } ->
    Printf.sprintf "system_one: HTTP %d returned by %s: %s" status destination_uri detail
;;

let refusal_to_yojson = function
  | Not_dispatched reason ->
    `Assoc [ "kind", `String "not_dispatched"; "detail", `String (System_one_order.non_dispatch_detail reason) ]
  | Order_refusal reason ->
    `Assoc [ "kind", `String "order"; "detail", `String (System_one_order.slot_detail reason) ]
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

(* Busy alternatives passed over while waiting have received nothing.
   Never turn an earlier failure into a skip just because a later request
   was withdrawn. *)
let withdrawn_before_dispatch { first_attempt; later_attempts } =
  let rec check attempt rest =
    match attempt.refusal with
    | Not_dispatched Policy_changed -> List.is_empty rest
    | Not_dispatched (Account_held | Seats_full) | Order_refusal (Silent Not_called) ->
      (match rest with [] -> false | next :: tail -> check next tail)
    | Not_dispatched (Request_withdrawn | Local_failure _) | Transport_failure _ | Http_response_failure _
    | Order_refusal (Refused _ | Silent (Unavailable | Busy | Overdue | Lost | Unusable _)) -> false
  in
  check first_attempt later_attempts
;;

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
    "system_one: no decision: "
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
  | Not_dispatched _ | Order_refusal _ ->
    Printf.sprintf "%s: %s" destination_uri (refusal_to_string refusal)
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
  let last = List.fold_left (fun _ attempt -> attempt) failure.first_attempt failure.later_attempts in
  let kind =
    match last.refusal with
    | Not_dispatched (Policy_changed | Request_withdrawn | Local_failure _) -> "dispatch_stopped"
    | Not_dispatched (Account_held | Seats_full) | Order_refusal _ -> "order_failed"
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

type visit_outcome =
  | Skipped
  | Held
  | Occupied
  | Withdrawn
  | Local_error
  | Refusing_target of refusal_class

let visit_outcome = function
  | Not_dispatched (Policy_changed | Request_withdrawn) -> Withdrawn
  | Not_dispatched (Local_failure _) -> Local_error
  | Not_dispatched Account_held -> Held
  | Not_dispatched Seats_full -> Occupied
  | Order_refusal (Silent Not_called) -> Skipped
  | Order_refusal (Refused _) -> Refusing_target Request_refused
  | Order_refusal (Silent (Unusable _)) -> Refusing_target Response_unusable
  | Order_refusal (Silent Unavailable) -> Refusing_target Runtime_unavailable
  | Order_refusal (Silent Busy) -> Refusing_target Runtime_busy
  | Order_refusal (Silent (Overdue | Lost)) | Transport_failure _ -> Refusing_target Transport
  | Http_response_failure { status; _ } ->
    Refusing_target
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

(* Keep server bodies and transport diagnostics out of the Board log, even
   when a failed destination echoes the question in a successful fallback. *)
type visit = { target : destination_id; outcome : visit_outcome }

let visit (attempt : attempt) =
  { target = { destination_uri = attempt.destination_uri; model = attempt.model }
  ; outcome = visit_outcome attempt.refusal
  }
;;

let visit_to_yojson { target; outcome } =
  let reason = match outcome with
    | Skipped -> "not_called"
    | Held -> "account_held"
    | Occupied -> "seats_full"
    | Withdrawn -> "policy_changed"
    | Local_error -> "local_failure"
    | Refusing_target kind -> refusal_class_to_string kind
  in
  `Assoc [ "destination", destination_id_to_yojson target; "reason", `String reason ]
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
  match visit_outcome refusal with
  | Skipped | Held | Occupied | Withdrawn | Local_error -> ()
  | Refusing_target last ->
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
      ?withdrawal
      ~is_current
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
    let answer =
      match System_one_order.check_dispatch ?withdrawal ~is_current () with
      | Ok () -> ask ~clock ~state ~questions destination
      | Error reason -> Error (Not_dispatched reason)
    in
    match answer with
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
      (match refusal with
       | Not_dispatched _ -> Error refused
       | Order_refusal _ | Transport_failure _ | Http_response_failure _ ->
         match rest with
         | [] -> Error refused
         | next :: rest -> walk (Some refused) next rest)
  in
  walk None first rest
;;

let evaluate_order ?withdrawal ~is_current ~clock ~state ~questions order =
  let record ((id : destination_id), reason) =
    let refusal = match reason with
      | System_one_order.Before_dispatch reason -> Not_dispatched reason
      | System_one_order.Slot reason -> Order_refusal reason
    in
    note_refusal id ~at:(Time_compat.now ()) refusal;
    { destination_uri = id.destination_uri; model = id.model; refusal }
  in
  match System_one_order.ask ?withdrawal ~is_current ~clock ~state ~questions order with
  | Ok { target = destination; response; request_body_sha256; passed } ->
    let passed_over = List.map record passed in
    note_answer destination ~at:(Time_compat.now ());
    Ok { response; destination; request_body_sha256; passed_over }
  | Error (first, rest) ->
    let first_attempt = record first in
    Error { first_attempt; later_attempts = List.map record rest }
;;

let evaluate ?withdrawal ~clock ~destinations:{ route; is_current } ~state ~questions () =
  match route with
  | Servers destinations ->
    evaluate_servers ?withdrawal ~is_current ~clock ~destinations ~state ~questions ()
  | Order order -> evaluate_order ?withdrawal ~is_current ~clock ~state ~questions order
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
    | Order_refusal (Refused (Sized _)) -> true
    | Not_dispatched _ | Order_refusal (Refused Unsized | Silent _)
    | Transport_failure _ | Http_response_failure _ -> false in
  if List.for_all capacity (attempts failure) then Capacity_refused else Other_refusal
