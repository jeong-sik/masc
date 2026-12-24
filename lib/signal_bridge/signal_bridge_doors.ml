module Address = Signal_bridge_address
module Buf_read = Eio.Buf_read
module Call_payload = Signal_triggers.Call_payload
module Delivery = Signal_bridge_delivery
module Ports = Signal_bridge_ports
module Source = Signal_bridge_source
module Text = Signal_triggers.Text
module Websocket = Signal_triggers.Websocket
module Wire = Signal_bridge_wire

let ( let* ) = Result.bind

(* -- What the client asks for. -- *)

type head = { meth : string; target : string; fields : (string * string) list }

let longest_head = 8192

let read_head reader =
  let from = Buf_read.consumed_bytes reader in
  let line () =
    let line = Buf_read.line reader in
    if Buf_read.consumed_bytes reader - from > longest_head then Error "the head is too long" else Ok line in
  let rec fields seen =
    let* line = line () in
    if String.equal line "" then Ok (List.rev seen)
    else match String.index_opt line ':' with
      | Some colon when colon > 0 && not (String.contains (String.sub line 0 colon) ' ') ->
        let name = String.lowercase_ascii (String.sub line 0 colon) in
        fields ((name, String.trim (String.sub line (colon + 1) (String.length line - colon - 1))) :: seen)
      | Some _ | None -> Error "a line of the head has no name" in
  let* first = line () in
  match String.split_on_char ' ' first with
  | [ meth; target; ("HTTP/1.1" | "HTTP/1.0") ] ->
    let* fields = fields [] in
    Ok { meth; target; fields }
  | _ -> Error "this is not a request over HTTP/1"

let given head name =
  List.filter_map (fun (key, value) -> if String.equal key name then Some value else None) head.fields

type refusal = Other_method | Web_page | Unknown_caller

let bearer value = match String.index_opt value ' ' with
  | Some space when String.equal (String.lowercase_ascii (String.sub value 0 space)) "bearer" ->
    String.trim (String.sub value space (String.length value - space))
  | Some _ | None -> ""

(* A caller may say the token in either field. What it says twice must be right
   twice. *)
let knows token head =
  let said = List.map bearer (given head "authorization") @ given head "x-signal-token" in
  match said with
  | [] -> false
  | _ :: _ -> List.for_all (Eqaf.equal token) said

let refusal (door : Source.door) ~meth head =
  let from_elsewhere = List.exists (fun site -> String.equal (String.lowercase_ascii site) "cross-site")
      (given head "sec-fetch-site") in
  if not (String.equal head.meth meth) then Some Other_method
  else if from_elsewhere || not (List.is_empty (given head "origin")) then Some Web_page
  else match door with
    | Anyone_on_this_computer -> None
    | With_token { token; reach = _ } -> if knows token head then None else Some Unknown_caller

(* -- What it is told. -- *)

type answer = { status : int; more : (string * string) list; said : (string * Yojson.Safe.t) list }

let refused ?(more = []) status why = { status; more; said = [ "ok", `Bool false; "error", `String why ] }

let refusal_answer ~meth = function
  | Other_method -> refused 405 ("use " ^ meth) ~more:[ "Allow", meth ]
  | Web_page -> refused 403 "a web page may not call this"
  | Unknown_caller -> refused 401 "the token is missing or wrong" ~more:[ "WWW-Authenticate", "Bearer" ]

let write_head flow status fields =
  Eio.Flow.copy_string
    (Printf.sprintf "HTTP/1.1 %d %s\r\n%s\r\n" status (Http.Status.reason_phrase_of_code status)
       (String.concat "" (List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") fields))) flow

let answer flow { status; more; said } =
  let body = Yojson.Safe.to_string (`Assoc said) in
  write_head flow status
    (more @ [ "Content-Type", "application/json"; "Content-Length", string_of_int (String.length body);
              "Connection", "close" ]);
  Eio.Flow.copy_string body flow

(* -- The doors. -- *)

let most_clients = 32
let patience = 5.
let longest_body = 262_144

let serve t (door : Source.door) address ~meth enter =
  let clock = Eio.Stdenv.clock (Delivery.env t) in
  let reach = match door with
    | With_token { token = _; reach } -> reach
    | Anyone_on_this_computer -> Address.This_computer in
  let client flow from =
    let reader = Buf_read.of_flow ~max_size:(longest_head + longest_body) flow in
    match Eio.Time.with_timeout clock patience (fun () -> Ok (read_head reader)) with
    | Error `Timeout -> ()
    | exception (End_of_file | Buf_read.Buffer_limit_exceeded) -> ()
    | Ok (Error why) -> answer flow (refused 400 why)
    | Ok (Ok head) ->
      (match refusal door ~meth head with
       | Some why -> answer flow (refusal_answer ~meth why)
       | None -> enter clock flow reader ~peer:(Ports.peer from) head) in
  Eio.Switch.run (fun sw -> Ports.clients t ~sw (Ports.room most_clients) (Ports.listen t ~sw reach address) client)

(* -- A call. -- *)

let body_length head =
  if not (List.is_empty (given head "transfer-encoding")) then Error (refused 411 "send a Content-Length")
  else match given head "content-length" with
    | [] -> Ok 0
    | [ length ] ->
      (match Text.ascii_number length with
       | `Number length when length <= longest_body -> Ok length
       | `Number _ | `Too_long -> Error (refused 413 "the body is too long")
       | `Not_digits -> Error (refused 400 "the Content-Length is not a number"))
    | _ :: _ :: _ -> Error (refused 400 "there are two Content-Lengths")

let read_body clock reader length =
  match Eio.Time.with_timeout clock patience (fun () -> Ok (Buf_read.take length reader)) with
  | Ok body -> Ok body
  | Error `Timeout -> Error (refused 408 "the body did not come in time")
  | exception End_of_file -> Error (refused 400 "the body ended too early")

let cut_at mark text = match String.index_opt text mark with
  | None -> text, ""
  | Some at -> String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1)

let called t clock reader head =
  let* length = body_length head in
  let* body = read_body clock reader length in
  if not (Delivery.admit t) then Error (refused 429 "there are too many calls")
  else
    let path, query = cut_at '?' (fst (cut_at '#' head.target)) in
    let content_type = String.concat "," (given head "content-type") in
    let signal = Call_payload.signal ~path (Call_payload.decode ~content_type ~query body) in
    Result.map_error (fun _ -> refused 502 "masc did not take the signal") (Delivery.send t signal)

let call_poke t door address =
  serve t door address ~meth:"POST" (fun clock flow reader ~peer:_ head ->
      answer flow (match called t clock reader head with
          | Ok () -> { status = 202; more = []; said = [ "ok", `Bool true; "triggered", `Bool true ] }
          | Error refused -> refused))

(* -- A WebSocket. -- *)

let accepted head =
  let words = List.concat_map (fun value -> List.map (fun word -> String.lowercase_ascii (String.trim word))
                                  (String.split_on_char ',' value)) (given head "connection") in
  match List.map String.lowercase_ascii (given head "upgrade"), given head "sec-websocket-version",
        given head "sec-websocket-key" with
  | [ "websocket" ], [ "13" ], [ key ] when List.mem "upgrade" words -> Websocket.accept_key (Text.of_latin1 key)
  | _, _, _ -> None

let idle = 60.

let rec frames t clock flow reader ~peer session =
  if not (Websocket.finished session) then
    match Eio.Time.with_timeout clock idle (fun () -> Ok (Buf_read.ensure reader 1)) with
    | Error `Timeout -> ()
    | Ok () ->
      let write bytes = Eio.Time.with_timeout_exn clock patience (fun () -> Eio.Flow.copy_string bytes flow) in
      (match Eio.Time.with_timeout_exn clock patience (fun () -> Wire.next reader Websocket.decode) with
       | Error why -> write (Websocket.refusal_close why)
       | Ok frame ->
         let session, step = Websocket.step session frame in
         let go_on () = frames t clock flow reader ~peer session in
         (match step with
          | Websocket.Reply_close bytes -> write bytes
          | Websocket.Violation { cause = _; close } -> write close
          | Websocket.Reply_pong bytes -> if Delivery.admit t then begin write bytes; go_on () end
          | Websocket.Pong_seen -> if Delivery.admit t then go_on ()
          | Websocket.Held -> go_on ()
          | Websocket.Message message ->
            if Delivery.admit t then Delivery.tell t (Websocket.signal ~peer message);
            go_on ()))

let websocket t door address =
  serve t door address ~meth:"GET" (fun clock flow reader ~peer head -> match accepted head with
      | None -> answer flow (refused 400 "this is not a WebSocket handshake")
      | Some accept ->
        write_head flow 101 [ "Upgrade", "websocket"; "Connection", "Upgrade"; "Sec-WebSocket-Accept", accept ];
        (match frames t clock flow reader ~peer Websocket.session with
         | () -> ()
         | exception End_of_file -> ()))
