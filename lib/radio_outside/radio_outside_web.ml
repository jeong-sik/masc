open Result.Syntax

type reply = { status : int; headers : (string * string) list; body : string }
type send = seconds:float -> most:int -> Radio_search.Services.request -> (reply, string) result

(* The one that asks says who it is. *)
let station = "MASC-Radio/1.0 (+https://github.com/jeong-sik/masc)"

let send clock ~seconds ~most ({ url; headers; form } : Radio_search.Services.request) =
  let method_ = if Option.is_some form then `POST else `GET in
  match
    Masc_http_client.request ~clock ~timeout_sec:seconds ~max_body_bytes:most ~method_ ~url
      ~headers:(("User-Agent", station) :: headers) ?body:form ()
  with
  | Ok { status; headers; body } -> Ok { status; headers; body }
  | Error failure -> Error (Masc_http_client.failure_to_string failure)

let header name reply =
  let name = String.lowercase_ascii name in
  List.find_map (fun (other, value) -> if String.lowercase_ascii other = name then Some value else None) reply.headers

let music ~seconds (send : send) request =
  let* reply = send ~seconds ~most:Radio_search.Services.max_reply_bytes request in
  Ok ({ status = reply.status; body = reply.body } : Radio_search.Services.reply)

let search = music ~seconds:6.

let metadata send (request : Radio_search.Services.request) =
  match request.form, request.headers with
  | None, [] -> music ~seconds:8. send request
  | Some _, _ | None, _ :: _ -> Error "Expected a public metadata request"
