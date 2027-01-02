module Http = Masc_http_client
module Pool = Http.Pool
module Research = Radio_search.Research

open Result.Syntax

type reply = { status : int; headers : (string * string) list; body : string }
type send = seconds:float -> most:int -> Radio_search.Services.request -> (reply, string) result

(* The one that asks says who it is. *)
let station = "MASC-Radio/1.0 (+https://github.com/jeong-sik/masc)"

let request clock ~seconds ~most ({ url; headers; form } : Radio_search.Services.request) =
  let method_ = if Option.is_some form then `POST else `GET in
  Http.request ~clock ~timeout_sec:seconds ~max_body_bytes:most ~method_ ~url
    ~headers:(("User-Agent", station) :: headers) ?body:form ()

let send clock ~seconds ~most outgoing =
  match request clock ~seconds ~most outgoing with
  | Ok { status; headers; body } -> Ok { status; headers; body }
  | Error failure -> Error (Http.failure_to_string failure)

let header name reply =
  let name = String.lowercase_ascii name in
  List.find_map (fun (other, value) -> if String.lowercase_ascii other = name then Some value else None) reply.headers

let music ~seconds (send : send) request =
  let* reply = send ~seconds ~most:Radio_search.Services.max_reply_bytes request in
  Ok ({ status = reply.status; body = reply.body } : Radio_search.Services.reply)

let search = music ~seconds:6.

let research_seconds = 8.

let metadata send (request : Radio_search.Services.request) =
  match request.form, request.headers with
  | None, [] -> music ~seconds:research_seconds send request
  | Some _, _ | None, _ :: _ -> Error "Expected a public metadata request"

let picture clock ~most url =
  match request clock ~seconds:research_seconds ~most (Radio_search.Services.get url []) with
  | Ok { status; body; _ } -> Ok ({ status; body } : Radio_search.Services.reply)
  | Error (Http.Request_failed (Pool.Body_limit_exceeded { status; _ })) ->
    Error (Research.Too_large { status })
  | Error (Http.Pool_unavailable
          | Http.Request_failed (Pool.Connect_failed _ | Pool.Connect_held_back _ | Pool.Invalid_request _
                                 | Pool.Timed_out _ | Pool.Idle_timed_out _ | Pool.Exchange_failed _)) ->
    Error Research.No_reply
