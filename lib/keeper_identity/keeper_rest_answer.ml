(** See keeper_rest_answer.mli. *)

module Http = Masc_http_client
module Pool = Http.Pool

(* The statuses the design's table names one by one (RFC 9110 section 15).
   Every other status is read by its class. *)
let unauthorized = 401
let forbidden = 403
let too_many_requests = 429

(* The statuses of an answer: every 2xx. *)
let first_answer_status = 200
let last_answer_status = 299

(* The most a failure's body gives the model (design section 2.5), and the
   most digits a Retry-After may have and still be shown. *)
let failure_body_limit_bytes = 512
let retry_after_limit_bytes = 64

type refusal =
  | Redirect
      (** 3xx: the declared address is wrong, and no redirect is followed. *)
  | Unauthorized
      (** 401: the Keeper's key was refused. *)
  | Forbidden
      (** 403: the key's scope is short for this read, or the key was refused. *)
  | Client_error
      (** any other 4xx *)
  | Rate_limited
      (** 429 *)
  | Server_error
      (** 5xx *)
  | Other_status
      (** outside 2xx to 5xx *)

type verdict = Answer | Refused of refusal

type body =
  | Text of string
      (** text/* with HTML, JSON, XML, a body with no content type, and an
          empty body, which is empty text. *)
  | Bytes of { content_type : string; bytes : string }
      (** Any other body, as the service wrote its content type. *)

type way_failure =
  | Body_over_limit of { limit : int }
      (** The answer was over the limit and its body was not kept. *)
  | Timed_out of { after_seconds : float }
  | Unreachable of string
      (** The service could not be connected to, or the exchange failed. *)
  | Not_sent of string
      (** The client refused the request before sending it. *)
  | No_pool
      (** This process has no HTTP client pool. *)
  | Compressed
  | Not_json
      (** The service sent its body compressed. The client decodes a body
          only when it asked for compression, and this read does not ask, so
          the body arrived as it was sent and nothing of it was kept. *)

type failure =
  | Status of { status : int; refusal : refusal; retry_after : string option; body : string }
      (** The service answered with a status that is not an answer. The body
          is as it came: the caller redacts what it shows of it. *)
  | Way of way_failure
      (** No answer came back. *)

type outcome = Answered of body | Failed of failure

let refusal_of_status status =
  if status = unauthorized then Unauthorized
  else if status = forbidden then Forbidden
  else if status = too_many_requests then Rate_limited
  else
    match status / 100 with
    | 3 -> Redirect
    | 4 -> Client_error
    | 5 -> Server_error
    | _ -> Other_status

let verdict_of_status status =
  if status >= first_answer_status && status <= last_answer_status then Answer
  else Refused (refusal_of_status status)

let refusal_may_answer_later = function
  | Redirect | Unauthorized | Forbidden | Client_error | Other_status -> false
  | Rate_limited | Server_error -> true

let way_failure_may_answer_later = function
  | Body_over_limit _ | Not_sent _ | No_pool | Compressed | Not_json -> false
  | Timed_out _ | Unreachable _ -> true

let may_answer_later = function
  | Status { refusal; _ } -> refusal_may_answer_later refusal
  | Way way_failure -> way_failure_may_answer_later way_failure

let way_failure_of (failure : Http.failure) : way_failure =
  match failure with
  | Http.Pool_unavailable -> No_pool
  | Http.Request_failed (Pool.Body_limit_exceeded { limit; _ }) -> Body_over_limit { limit }
  | Http.Request_failed ((Pool.Timed_out { after_seconds } | Pool.Idle_timed_out { after_seconds })) ->
    Timed_out { after_seconds }
  | Http.Request_failed ((Pool.Connect_failed _ | Pool.Connect_held_back _) as error) ->
    Unreachable (Pool.request_error_to_string error)
  | Http.Request_failed (Pool.Exchange_failed _ as error) -> Unreachable (Pool.request_error_to_string error)
  | Http.Request_failed (Pool.Invalid_request _ as error) -> Not_sent (Pool.request_error_to_string error)

(* The value of one response header, whatever its case: a field name does not
   differ by case (RFC 9110 section 5.1). *)
let header headers name =
  let wanted = String.lowercase_ascii name in
  List.find_map
    (fun (field, value) -> if String.equal (String.lowercase_ascii field) wanted then Some value else None)
    headers

(* The type of a body without its parameters, lowercased. *)
let content_type_base declared =
  match String.split_on_char ';' declared with
  | base :: _ -> String.lowercase_ascii (String.trim base)
  | [] -> ""

(* Whether a type is one the model reads as text, as the repository's fetch
   classifier reads it (tool_misc_web_fetch.ml): every [text/*] with HTML,
   JSON and XML. Anything else is bytes. *)
let is_text_type base =
  String.starts_with ~prefix:"text/" base
  || String.equal base "application/json"
  || String.ends_with ~suffix:"+json" base
  || String.equal base "application/xml"
  || String.ends_with ~suffix:"+xml" base

(* What a body that is not text is named by when neither its type nor its
   subtype is a token, or when there is none. *)
let fallback_media_type = "application/octet-stream"

let is_token_char c =
  Char.Ascii.is_alphanum c || String.exists (Char.equal c) Keeper_rest_surface.token_punctuation

(* What names a body that is not text, and all of it that reaches the model
   and the store: the type and the subtype of its Content-Type, without the
   parameters, when both are tokens of RFC 9110. Anything else is
   {!fallback_media_type}. The parameters are dropped unread: a service may
   write anything in them, a key included. The case is the service's own: the
   caller redacts the name by exact match, and lowercasing it here would hide
   a key from that. *)
let media_type content_type =
  let essence =
    match String.split_on_char ';' content_type with
    | essence :: _ -> String.trim essence
    | [] -> ""
  in
  match String.index_opt essence '/' with
  | None -> fallback_media_type
  | Some slash ->
      let type_ = String.sub essence 0 slash in
      let subtype = String.sub essence (slash + 1) (String.length essence - slash - 1) in
      if
        String.length type_ >= 1
        && String.length subtype >= 1
        && String.for_all is_token_char type_
        && String.for_all is_token_char subtype
      then type_ ^ "/" ^ subtype
      else fallback_media_type

let body_of ~content_type bytes =
  if String.equal bytes "" then Text ""
  else
    (match content_type with
     | None -> Text bytes
     | Some declared ->
       let base = content_type_base declared in
       if String.equal base "" || is_text_type base then Text bytes
       else Bytes { content_type = media_type declared; bytes })

(* The Retry-After a 429 carries, and only as delay-seconds: one to
   {!retry_after_limit_bytes} ASCII digits and nothing else, which is how
   RFC 9110 defines it. A number cannot hold the key, so it needs no
   redaction and is shown whole. Anything else, an HTTP-date included, came
   from the service and may hold anything: it is not shown, and not cut,
   since a cut could leave part of the key. *)
let retry_after headers =
  match header headers "retry-after" with
  | None | Some "" -> None
  | Some value ->
      let length = String.length value in
      if length <= retry_after_limit_bytes && String.for_all (fun c -> Char.Ascii.is_digit c) value
      then Some value
      else None

(* The Retry-After a refusal carries: a rate limit is the one case that reads
   a response header, and no other status does. *)
let retry_after_of refusal headers =
  match refusal with
  | Rate_limited -> retry_after headers
  | Redirect | Unauthorized | Forbidden | Client_error | Server_error | Other_status -> None

(* Whether the service sent its body compressed. The client decodes a body
   only when the request asked for compression, and this read does not ask.
   A body with a content coding other than identity, in any Content-Encoding
   header, arrives as it was sent: bytes the redaction cannot see inside. *)
let compressed headers =
  let codings value =
    String.split_on_char ',' value
    |> List.filter_map (fun part ->
         let coding = String.lowercase_ascii (String.trim part) in
         if String.equal coding "" then None else Some coding)
  in
  List.exists
    (fun (field, value) ->
       String.equal (String.lowercase_ascii field) "content-encoding"
       && not (List.for_all (String.equal "identity") (codings value)))
    headers

(* Every object of an answer with the members of [fields] alone. A member
   that is left out goes with all it holds. *)
let rec with_fields ~fields : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc members ->
    `Assoc
      (List.filter_map
         (fun (name, value) ->
            if List.exists (String.equal name) fields then Some (name, with_fields ~fields value)
            else None)
         members)
  | `List items -> `List (List.map (with_fields ~fields) items)
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as value -> value

(* An answer as the read's declaration lets it through. *)
let kept ~fields body =
  match fields, body with
  | None, (Text _ | Bytes _) | Some _, Text "" -> Answered body
  | Some fields, Text text ->
    (match Yojson.Safe.from_string text with
     | json -> Answered (Text (Yojson.Safe.to_string (with_fields ~fields json)))
     | exception Yojson.Json_error _ -> Failed (Way Not_json))
  | Some _, Bytes _ -> Failed (Way Not_json)

let outcome_of ~fields (answer : (Http.response, Http.failure) result) : outcome =
  match answer with
  | Ok { Http.status; headers; body } ->
    let compressed = compressed headers in
    (match verdict_of_status status with
     | Answer ->
       if compressed then Failed (Way Compressed)
       else kept ~fields (body_of ~content_type:(header headers "content-type") body)
     | Refused refusal ->
       (* A status is told whatever its body is. A compressed one is not:
          nothing can be read out of it, and the key may be in it whole. *)
       Failed
         (Status
            { status
            ; refusal
            ; retry_after = retry_after_of refusal headers
            ; body = (if compressed then "" else body)
            }))
  | Error failure -> Failed (Way (way_failure_of failure))

let failure_body body = String_util.utf8_prefix ~max_bytes:failure_body_limit_bytes body

(* What the model is told of a failure, and whether the same read may answer
   later. [shown] is the start of the service's own body as the caller
   redacted and cut it; [None] when there is nothing to show. *)
let failure_text (failure : failure) ~shown =
  let said = match shown with None -> "" | Some text -> " The service said: " ^ text in
  let wait =
    match failure with
    | Status { retry_after = Some value; _ } -> " It asks to wait: Retry-After " ^ value ^ "."
    | Status { retry_after = None; _ } | Way _ -> ""
  in
  let later = may_answer_later failure in
  let text =
    match failure with
    | Status { status; refusal = Redirect; _ } ->
      Printf.sprintf
        "The service answered %d, a redirect. The declared address is wrong. A redirect is not followed, \
         so the key stays with the declared host."
        status
      ^ said
    | Status { status; refusal = Unauthorized; _ } ->
      Printf.sprintf
        "The service answered %d: this Keeper's key was refused. The operator puts the key in this \
         Keeper's secrets."
        status
      ^ said
    | Status { status; refusal = Forbidden; _ } ->
      Printf.sprintf
        "The service answered %d: the key's scope may be short for this read, or the key was refused."
        status
      ^ said
    | Status { status; refusal = Rate_limited; _ } ->
      Printf.sprintf "The service answered %d and asks to wait." status ^ wait ^ said
    | Status { status; refusal = (Client_error | Server_error | Other_status); _ } ->
      Printf.sprintf "The service answered %d." status ^ said
    | Way (Body_over_limit { limit }) ->
      Printf.sprintf
        "The service answered with more than %d bytes, the limit of one answer. Nothing of the body was \
         kept."
        limit
    | Way (Timed_out { after_seconds }) ->
      Printf.sprintf "The service did not answer within %.0f seconds." after_seconds
    | Way (Unreachable detail) -> "The service could not be reached: " ^ detail
    | Way (Not_sent detail) -> "The request was not sent: " ^ detail
    | Way No_pool -> "This process has no HTTP client pool, so the request was not sent."
    | Way Compressed ->
      "The service sent its body compressed, with a coding this client does not decode. Nothing of \
       the body was kept."
    | Way Not_json ->
      "The service's answer is not JSON, and this read keeps only the declared fields of a JSON \
       answer. Nothing of the body was kept."
  in
  text, later
