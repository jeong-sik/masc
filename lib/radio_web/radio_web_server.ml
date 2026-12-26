module Door = Radio_web_door
module Json = Addon_records.Json
module Laws = Radio_web_laws
module Policy = Radio_web_policy
module Reply = Radio_web_reply

type asked = {
  path : string list;
  query : string -> string option;
  client : string;
  range : string option;
  connection : Eio.Switch.t;
}

type page =
  | Nothing
  | Shown of (asked -> Reply.t)
  | Followed of (asked -> Reply.t)
  | Changed of { allows : asked -> bool; take : asked -> (string * Yojson.Safe.t) list -> Reply.t }

let any_of pages path =
  let there page = match page path with
    | Nothing -> None
    | (Shown _ | Followed _ | Changed _) as page -> Some page in
  Option.value (List.find_map there pages) ~default:Nothing

type t = {
  door : Door.t;
  policy : Policy.t;
  behind_cloudflare : unit -> bool;
  page : string list -> page;
  warn : string -> unit;
}

(* The end of a connection, which is nobody's mistake. *)
exception Finished
exception Too_slow

let most_taken = 4096
let patience_to_read = 5.
let patience_to_write = 15.
let most_piece = 256 * 1024

(* A disk is read for so many listeners at once, and for none while it is
   sent. *)
let readers = 4

(* -- What is taken from a listener. -- *)

let taken clock body =
  let read () = Ok (Eio.Buf_read.take_all (Eio.Buf_read.of_flow ~max_size:(most_taken + 1) body)) in
  match Eio.Time.with_timeout clock patience_to_read read with
  | Error `Timeout -> Error (Reply.problem 408 "The request did not arrive in time")
  | exception Eio.Buf_read.Buffer_limit_exceeded -> Error (Reply.problem 413 "The request is too large")
  | exception Failure _ -> Error (Reply.problem 400 "The parts of the request are not as announced")
  | Ok text ->
    (match Json.of_string text with
     | Ok (`Assoc fields) -> Ok fields
     | Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) ->
       Error (Reply.problem 400 "The request is not a JSON object")
     | Error _ -> Error (Reply.problem 400 "The request is not JSON"))

let refusal = function
  | Laws.Another_host -> Reply.problem 403 "Host not permitted"
  | Laws.Packed -> Reply.problem 415 "Content-Encoding is not supported"
  | Laws.Not_json -> Reply.problem 400 "Expected application/json"
  | Laws.Another_site -> Reply.problem 403 "Origin not permitted"

let only_with methods = { (Reply.problem 405 "Not this way") with headers = [ "Allow", methods ] }

(* -- What is answered. -- *)

let asked t ~connection ~peer headers uri =
  let decoded = List.map Uri.pct_decode (String.split_on_char '/' (Uri.path uri)) in
  { path = (match decoded with "" :: path -> path | path -> path); query = Uri.get_query_param uri; connection;
    client = Door.client t.door ~behind_cloudflare:(t.behind_cloudflare ()) ~peer headers;
    range = Http_field.value "range" headers }

let page t clock (asked : asked) meth headers body =
  match t.page asked.path, meth with
  | Nothing, _ -> Reply.nothing_here
  | Shown show, (`GET | `HEAD) | Followed show, `GET -> show asked
  | Shown _, _ -> only_with "GET, HEAD"
  | Followed _, _ -> only_with "GET"
  | Changed { allows; take }, `POST ->
    (match Door.refuses_to_change t.door headers with
     | Some why -> refusal why
     | None ->
       if not (allows asked) then Reply.problem 429 "Too often"
       else (match taken clock body with Ok fields -> take asked fields | Error refused -> refused))
  | Changed _, _ -> only_with "POST"

let answer t clock ~connection ~peer meth headers target body =
  match Door.refuses t.door headers with
  | Some why -> refusal why
  | None -> page t clock (asked t ~connection ~peer headers (Uri.of_string target)) meth headers body

(* -- How it is sent. -- *)

(* A listener who takes nothing holds back only this connection. Ending its
   switch drops what is still to be written. *)
let push clock connection out text =
  Eio.Buf_write.string out text;
  match Eio.Time.with_timeout clock patience_to_write (fun () -> Eio.Buf_write.flush out; Ok ()) with
  | Ok () -> ()
  | Error `Timeout ->
    Eio.Switch.fail connection Too_slow;
    raise Too_slow

let read_piece disk (pieces : Reply.pieces) ~low ~high =
  Eio.Semaphore.acquire disk;
  let read = Fun.protect ~finally:(fun () -> Eio.Semaphore.release disk) (fun () -> pieces.read ~low ~high) in
  Option.bind read (fun bytes -> if String.length bytes = high - low + 1 then Some bytes else None)

let rec send_pieces push disk (pieces : Reply.pieces) ~low =
  if low <= pieces.high then
    let high = Laws.piece_end most_piece low pieces.high in
    match read_piece disk pieces ~low ~high with
    | None -> raise Finished
    | Some bytes -> push bytes; send_pieces push disk pieces ~low:(high + 1)

type ready = { reply : Reply.t; length : int option; send : (string -> unit) -> unit }

(* The first bytes are read before the listener is told that there are any. *)
let rec ready disk ~only_head (reply : Reply.t) =
  let sent send push = if only_head then push "" else send push in
  match reply.body with
  | Whole text -> { reply; length = Some (String.length text); send = sent (fun push -> push text) }
  | Stream write -> { reply; length = None; send = sent write }
  | Pieces ({ low; high; begins; read = _ } as pieces) ->
    let first = if only_head then low else Laws.piece_end most_piece low high in
    (match read_piece disk pieces ~low ~high:first with
     | Some bytes when only_head || begins () ->
       let send push = push bytes; send_pieces push disk pieces ~low:(first + 1) in
       { reply; length = Some (high - low + 1); send = sent send }
     | Some _ | None -> ready disk ~only_head Reply.nothing_here)

let own_headers (reply : Reply.t) general =
  let named (name, _) = Http_field.values name reply.headers <> [] in
  reply.headers @ List.filter (fun header -> not (named header)) general

(* A text that nobody read would be answered as the next request. *)
let announces_text headers =
  let given name = Http_field.values name headers in
  given "transfer-encoding" <> [] || List.exists (fun length -> String.trim length <> "0") (given "content-length")

let name_of = function
  | `Tcp (address, _) -> Format.asprintf "%a" Eio.Net.Ipaddr.pp address
  | `Unix _ -> "unknown"

(* Closing while the rest of a text still arrives can take the answer back from
   a listener who has not read it yet. *)
let patience_to_leave = 1.
let a_little = 4096

let linger clock body =
  let bytes = Cstruct.create a_little in
  let rec forget () = ignore (Eio.Flow.single_read body bytes : int); forget () in
  match Eio.Time.with_timeout clock patience_to_leave forget with
  | Ok () | Error `Timeout | exception (End_of_file | Failure _ | Eio.Io _) -> ()

let respond t clock disk ~connection ~peer ~next request body =
  let headers = Http.Header.to_list (Http.Request.headers request) in
  let meth = Http.Request.meth request and target = Http.Request.resource request in
  let only_head = meth = `HEAD and text = announces_text headers in
  let body = if text then body else Eio.Flow.string_source "" in
  let { reply; length; send } =
    match ready disk ~only_head (answer t clock ~connection ~peer:(name_of peer) meth headers target body) with
    | ready -> ready
    | exception ((Eio.Cancel.Cancelled _ | Eio.Io (Eio.Net.E _, _)) as gone) -> raise gone
    | exception raised ->
      (* Whatever is wrong with one answer, the station goes on. *)
      t.warn (Printf.sprintf "%s %s: %s" (Http.Method.to_string meth) target (Printexc.to_string raised));
      ready disk ~only_head Reply.trouble in
  let ends = text || Option.is_none length || not (Http.Request.is_keep_alive request) in
  let length = if reply.status = 204 then None else length in
  let headers =
    own_headers reply (Policy.headers t.policy)
    @ Option.fold length ~none:[] ~some:(fun length -> [ "Content-Length", string_of_int length ])
    @ if ends then [ "Connection", "close" ] else [] in
  let status = Http.Status.of_int reply.status and headers = Http.Header.of_list headers in
  let response = Http.Response.make ~status ~headers () in
  `Expert (response, fun _in out ->
    send (push clock connection out);
    if text then linger clock body;
    if ends then raise Finished else next ())

(* Cohttp calls the handler only after it has read the headers. Arm the
   deadline on accept and again after each keep-alive response, never during
   a body, a recording or the live event stream. *)
let awaiting_headers clock connection =
  let begun, start = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw:connection (fun () ->
    let received () = Eio.Promise.await begun; Ok () in
    match Eio.Time.with_timeout clock patience_to_read received with
    | Ok () -> `Stop_daemon
    | Error `Timeout -> if Eio.Promise.is_resolved begun then `Stop_daemon else raise Too_slow);
  start

let serve clock t ~max_connections ~max_header_bytes socket =
  if max_connections <= Radio_web_live.most then
    invalid_arg "The radio needs connections for ordinary pages even when every live seat is taken";
  let disk = Eio.Semaphore.make readers in
  let handle socket peer =
    Eio.Switch.run (fun connection ->
      (* Cohttp.Request.read consumes zero bytes on Partial. The request
         line and all fields must fit together before the callback runs. *)
      let input = Eio.Buf_read.of_flow ~max_size:max_header_bytes socket in
      let waiting = ref (awaiting_headers clock connection) in
      let next () = waiting := awaiting_headers clock connection in
      let callback _ request body =
        Eio.Promise.resolve !waiting ();
        respond t clock disk ~connection ~peer ~next request body in
      let server = Cohttp_eio.Server.make_response_action ~callback () in
      Eio.Buf_write.with_flow socket (fun output ->
        Cohttp_eio.Server.callback server (connection, peer) input output)) in
  Eio.Net.run_server ~max_connections socket handle
    ~on_error:(function
      | Finished | Too_slow | Eio.Buf_read.Buffer_limit_exceeded | Eio.Io (Eio.Net.E _, _) -> ()
      | problem -> t.warn (Printexc.to_string problem))
