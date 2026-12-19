open Masc_desktop_chat

type credential =
  | Bearer of string
  | Session of {
      cookie : string;
      csrf : string;
    }

type server = {
  base_uri : Uri.t;
  credential : credential;
}

type exchange =
  | Read
  | Change

let same_credential a b =
  match (a, b) with
  | Bearer a, Bearer b -> String.equal a b
  | Session a, Session b -> String.equal a.cookie b.cookie && String.equal a.csrf b.csrf
  | Bearer _, Session _ | Session _, Bearer _ -> false

let same a b = Uri.equal a.base_uri b.base_uri && same_credential a.credential b.credential

(* lib/masc_tui/net/http_client.ml session_cookie_name and
   csrf_header_name. *)
let session_cookie_name = "__Host-masc_session"
let csrf_header_name = "x-masc-csrf-token"

(* HTTP/1.1 at most. piaf asks for HTTP/2 over TLS by default, and then
   writes the bare host to :authority beside the Host header below, which
   names the port; RFC 9113 §8.3.1 calls a request whose two disagree
   malformed. masc serves chat/stream and the reads over HTTP/1.1. No redirect
   is followed, and [Chat_transport] answers a 3xx as a refusal: a client that
   follows a redirect sends the bearer, the session cookie and the CSRF token
   to the address the response names. Both values are written here and do not
   depend on the library's defaults. *)
let client_config =
  { Piaf.Config.default with
    max_http_version = Piaf.Versions.HTTP.HTTP_1_1
  ; follow_redirects = false
  }

let is_unreserved byte =
  (byte >= 'A' && byte <= 'Z')
  || (byte >= 'a' && byte <= 'z')
  || (byte >= '0' && byte <= '9')
  || byte = '-' || byte = '.' || byte = '_' || byte = '~'

let encode text =
  let encoded = Buffer.create (String.length text) in
  String.iter
    (fun byte ->
      if is_unreserved byte then Buffer.add_char encoded byte
      else Buffer.add_string encoded (Printf.sprintf "%%%02X" (Char.code byte)))
    text;
  Buffer.contents encoded

(* Built as a string: Uri.with_path decodes the path and encodes it again
   by its own rules, which sent a ":" out bare. Uri.path gives the base
   path already encoded. *)
let base_path uri =
  let path = Uri.path uri in
  if String.ends_with ~suffix:"/" path then String.sub path 0 (String.length path - 1) else path

let target server ?(query = []) segments =
  let path = String.concat "/" (base_path server.base_uri :: List.map encode segments) in
  match query with
  | [] -> path
  | _ :: _ -> path ^ "?" ^ String.concat "&" (List.map (fun (name, value) -> encode name ^ "=" ^ encode value) query)

(* piaf 0.2.0 writes its own Host header with the bare host name, never
   the port. masc reads a portless Host as the scheme's default port and
   answers 400 when it serves another (seen from this app against a masc on
   port 65308, 2026-12-03; lib/masc_http_client/pool.ml ensure_host_header
   found the same). So the header carries the port when the address names
   one other than the scheme's default, as pool.ml does, and piaf keeps a
   Host it is given. The request is HTTP/1.1 (client_config), so the header
   never meets HTTP/2's :authority. The schemes are the two Settings
   takes. *)
let default_port uri =
  match Uri.scheme uri with
  | Some "http" -> Some 80
  | Some "https" -> Some 443
  | Some _ | None -> None

let bracketed host = if String.contains host ':' && not (String.starts_with ~prefix:"[" host) then "[" ^ host ^ "]" else host

(* The port the address names when it is not the scheme's own. *)
let own_port uri =
  match Uri.port uri with
  | Some port when Some port <> default_port uri -> Some port
  | Some _ | None -> None

let authority host uri =
  match own_port uri with
  | Some port -> Printf.sprintf "%s:%d" (bracketed host) port
  | None -> bracketed host

let host_header uri =
  match (Uri.host uri, own_port uri) with
  | Some host, Some _ -> [ ("host", authority host uri) ]
  | (Some _ | None), (Some _ | None) -> []

(* masc refuses a session cookie from another origin, and a change made
   with one and no origin (lib/auth/authz_browser_request.ml unsafe_needs).
   It compares the origin with the same authority as Host, so the port
   follows the Host rule. The app sends it on every session request. *)
let origin_header uri =
  match (Uri.scheme uri, Uri.host uri) with
  | Some scheme, Some host -> [ ("origin", scheme ^ "://" ^ authority host uri) ]
  | (Some _ | None), (Some _ | None) -> []

let credential_headers server exchange =
  match server.credential with
  | Bearer token -> [ ("authorization", "Bearer " ^ token) ]
  | Session { cookie; csrf } ->
    (("cookie", session_cookie_name ^ "=" ^ cookie) :: origin_header server.base_uri)
    @ (match exchange with
       | Read -> []
       | Change -> [ (csrf_header_name, csrf) ])

let headers server ~exchange ~accept =
  host_header server.base_uri @ credential_headers server exchange @ [ ("accept", accept) ]

let unreachable error = Error (Chat_operation.Unreachable (Piaf.Error.to_string error))

(* piaf keeps a fiber on the switch while a response body is left unread
   (a run ended mid-stream, or a 401 whose body nobody reads), and
   [Piaf.Client.shutdown] does not end it, so a normal return would wait
   on that fiber forever. Raising the answer out of the switch cancels
   every fiber on it and closes the socket; lib/masc_http_client/pool.ml
   closes a client's scope the same way (Client_scope_closed). An
   exception that a fiber raises while it is cancelled comes out with the
   answer as Eio.Exn.Multiple and is not caught here: a teardown that
   fails is a bug to see. *)
let with_connection (type answer) env base_uri ~timeout_s request (use : (_, Chat_operation.interruption) result -> answer)
    : answer =
  let exception Finished of answer in
  let clock = Eio.Stdenv.clock env in
  match
    Eio.Switch.run @@ fun sw ->
    let reached =
      Eio.Time.with_timeout clock timeout_s (fun () ->
          match Piaf.Client.create ~config:client_config ~sw env base_uri with
          | Error error -> Ok (unreachable error)
          | Ok client -> Ok (request client))
    in
    match reached with
    | Error `Timeout -> raise (Finished (use (Error Chat_operation.Went_quiet)))
    | Ok reached -> raise (Finished (use reached))
  with
  | answer -> answer
  | exception Finished answer -> answer

let get env server ~timeout_s target =
  with_connection env server.base_uri ~timeout_s
    (fun client ->
      match Piaf.Client.get client ~headers:(headers server ~exchange:Read ~accept:"application/json") target with
      | Error error -> unreachable error
      | Ok response -> (
        match Piaf.Body.to_string (Piaf.Response.body response) with
        | Error error -> unreachable error
        | Ok body -> Ok (Piaf.Status.to_code (Piaf.Response.status response), body)))
    Fun.id
