type t =
  | Success
  | Unauthorized
  | Unavailable
  | Refused

let not_found = 404

let of_status status =
  if status >= 200 && status < 300 then Success
  else if status = 401 then Unauthorized
  else if status = 408 || status = 429 || (status >= 500 && status < 600) then Unavailable
  else
    (* Statuses are an open integer range; everything not named above
       refuses this request (400 body, 403 permission, 404 route...). *)
    Refused

let event_stream_type = "text/event-stream"

(* The media type without its parameters: "text/event-stream; charset=utf-8"
   is an event stream. Media types compare without case (RFC 9110 8.3.1). *)
let media_type content_type =
  match String.index_opt content_type ';' with
  | Some semicolon -> String.sub content_type 0 semicolon
  | None -> content_type

let is_event_stream = function
  | Some content_type ->
    String.equal
      (String.lowercase_ascii (String.trim (media_type content_type)))
      event_stream_type
  | None -> false

let stream_input ~status ~content_type : Chat_operation.input option =
  match of_status status with
  | Success -> if is_event_stream content_type then None else Some Refused
  | Unauthorized -> Some Unauthorized
  | Unavailable -> Some (Disconnected (Unavailable status))
  | Refused -> Some Refused

let error_schema = "masc.keeper_chat_operation.error.v1"
let unknown_operation_code = "unknown_operation"
let absent_operation_key = "absent_operation"

(* The value of a key that appears exactly once, as the server's [one]. *)
let one key fields =
  match List.filter (fun (name, _) -> String.equal name key) fields with
  | [ (_, value) ] -> Some value
  | [] | _ :: _ :: _ -> None

let is_string expected = function
  | Some (`String value) -> String.equal value expected
  | Some
      ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ )
  | None ->
    false

let nonblank key fields =
  match one key fields with
  | Some (`String value) -> String.trim value <> ""
  | Some
      ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ )
  | None ->
    false

let confirms_absence ~keeper ~request_id body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> false
  | `Assoc fields -> (
    is_string error_schema (one "schema" fields)
    && nonblank "message" fields && nonblank "incident_id" fields
    && is_string unknown_operation_code (one "error" fields)
    &&
    match one absent_operation_key fields with
    | Some (`Assoc scope) ->
      is_string keeper (one "keeper_name" scope) && is_string request_id (one "operation_id" scope)
    | Some
        ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ )
    | None ->
      false)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    false

let lookup ~keeper ~request_id ~status ~body : Chat_operation.lookup =
  match of_status status with
  | Success -> Known
  | Unauthorized -> Token_refused
  | Unavailable -> No_answer (Unavailable status)
  | Refused ->
    if status = not_found then
      if confirms_absence ~keeper ~request_id body then Unknown else No_answer (Unavailable status)
    else Lookup_refused
