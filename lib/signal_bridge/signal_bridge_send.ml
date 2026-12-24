module Address = Signal_bridge_address
module Buf_read = Eio.Buf_read
module Midi = Signal_triggers.Midi
module Mqtt = Signal_triggers.Mqtt
module Osc = Signal_triggers.Osc
module Trouble = Signal_bridge_trouble
module Web = Signal_bridge_web
module Websocket = Signal_triggers.Websocket
module Wire = Signal_bridge_wire

let ( let* ) = Result.bind

let usage = "masc-addon-worker signal-send udp HOST:PORT TEXT
       masc-addon-worker signal-send tcp HOST:PORT TEXT
       masc-addon-worker signal-send unix PATH TEXT
       masc-addon-worker signal-send websocket ws://HOST:PORT TEXT
       masc-addon-worker signal-send osc HOST:PORT /ADDRESS [ARGUMENT ...]
       masc-addon-worker signal-send midi HOST:PORT MESSAGE CHANNEL NUMBER [NUMBER]
       masc-addon-worker signal-send mqtt HOST:PORT TOPIC TEXT"

let patience = 5.
let within env act = Trouble.attempt (fun () -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) patience act)

let to_all env address act =
  let net = Eio.Stdenv.net env in
  let* address = Address.of_string address in
  let* ips = Address.stands_for ~net address in
  within env (fun () -> Eio.Switch.run (fun sw -> Address.first ips (fun ip -> act ~sw net (ip, address.Address.port))))

let datagram env address bytes =
  to_all env address (fun ~sw net to_ ->
      let kind = Eio.Net.Ipaddr.fold (fst to_) ~v4:(fun _ -> `UdpV4) ~v6:(fun _ -> `UdpV6) in
      Eio.Net.send (Eio.Net.datagram_socket ~sw net kind) ~dst:(`Udp to_) [ Cstruct.of_string bytes ])

let line env address text =
  to_all env address (fun ~sw net to_ ->
      Eio.Flow.copy_string (text ^ "\n") (Eio.Net.connect ~sw net (`Tcp to_)))

let line_to_socket env path text =
  within env (fun () -> Eio.Switch.run (fun sw ->
      Eio.Flow.copy_string (text ^ "\n") (Eio.Net.connect ~sw (Eio.Stdenv.net env) (`Unix path))))

(* -- OSC and MIDI. -- *)

let osc_argument text = match Int32.of_string_opt text, float_of_string_opt text with
  | Some number, _ -> Osc.Int number
  | None, Some number -> Osc.Float number
  | None, None -> Osc.String text

let osc env address path arguments =
  match Osc.encode path (List.map osc_argument arguments) with
  | Ok bytes -> datagram env address bytes
  | Error Osc.Address_not_slash -> Error "an OSC address starts with /"
  | Error (Osc.Not_a_string _ | Osc.Not_finite _ | Osc.Float32_overflow _ | Osc.Blob_too_long) ->
    Error "OSC has no way to write one of these arguments"

let whole text = Option.to_result (int_of_string_opt text) ~none:(Printf.sprintf "%S is not a whole number" text)

let midi env address message channel data1 data2 =
  let* command = Option.to_result (Midi.command_of_string message)
      ~none:(Printf.sprintf "%S is no MIDI message" message) in
  let* channel = whole channel in
  let* data1 = whole data1 in
  let* data2 = whole data2 in
  match Midi.encode command ~channel ~data1 ~data2 with
  | Ok bytes -> datagram env address bytes
  | Error channel -> Error (Printf.sprintf "a MIDI channel is from 1 to 16, not %d" channel)

(* -- MQTT. -- *)

let encoded = Result.map_error (function
    | Mqtt.Bad_topic -> "a topic to publish to holds no + or #"
    | Mqtt.Not_utf8 | Mqtt.String_too_long | Mqtt.Holds_nul | Mqtt.Body_too_long ->
      "MQTT has no way to write this topic or text")

let keepalive = 30
let id_bytes = 4

let mqtt env broker topic text =
  let* client_id = Option.to_result (Mqtt.publisher_client_id (Crypto_rng.generate id_bytes)) ~none:"no client id" in
  let* connect = encoded (Mqtt.encode_connect ~client_id ~keepalive Mqtt.Anonymous) in
  let* publish = encoded (Mqtt.encode_publish ~topic text) in
  to_all env broker (fun ~sw net to_ ->
      let flow = Eio.Net.connect ~sw net (`Tcp to_) in
      Eio.Flow.copy_string connect flow;
      match Wire.next (Buf_read.of_flow ~max_size:4096 flow) Mqtt.read_connack with
      | Ok () -> Eio.Flow.copy_string (publish ^ Mqtt.disconnect) flow
      | Error (Mqtt.Not_connack | Mqtt.Connack_flags _ | Mqtt.Reserved_ack_flags _ | Mqtt.Connection_refused _
              | Mqtt.Session_present) -> failwith "the broker refused the connection")

(* -- A WebSocket. -- *)

let key_bytes = 16
let mask_bytes = 4

let frame opcode text =
  Result.map_error (function
      | Websocket.Text_payload_not_utf8 -> "the text is not UTF-8"
      | Websocket.Lone_continuation | Websocket.Control_payload_too_long | Websocket.Close_payload _ ->
        "a WebSocket has no way to carry this")
    (Websocket.encode ?mask:(Websocket.mask (Crypto_rng.generate mask_bytes)) opcode text)

let websocket env ~token address text =
  let* rest = if String.starts_with ~prefix:"ws" address
    then Ok (String.sub address 2 (String.length address - 2))
    else Error "a WebSocket address starts with ws:// or wss://" in
  let* url = Web.url ("http" ^ rest) in
  let* message = frame Websocket.Text text in
  let* close = frame Websocket.Close "" in
  let key = Base64.encode_string (Crypto_rng.generate key_bytes) in
  let hello = String.concat "\r\n"
      ([ Printf.sprintf "GET %s HTTP/1.1" (Uri.path_and_query url.Web.uri);
         "Host: " ^ Address.to_string { Address.host = url.Web.host; port = url.Web.port };
         "Upgrade: websocket"; "Connection: Upgrade"; "Sec-WebSocket-Version: 13"; "Sec-WebSocket-Key: " ^ key ]
       @ Option.to_list (Option.map (fun token -> "Authorization: Bearer " ^ token) token) @ [ ""; "" ]) in
  within env (fun () -> Eio.Switch.run (fun sw ->
      let flow = Web.connect (Web.create env) ~sw url in
      let reader = Buf_read.of_flow ~max_size:65_536 flow in
      Eio.Flow.copy_string hello flow;
      let rec head seen = match Buf_read.line reader with
        | "" -> List.rev seen
        | line -> head (line :: seen) in
      let accepts line = match String.index_opt line ':', Websocket.accept_key key with
        | Some colon, Some accept ->
          String.equal (String.lowercase_ascii (String.sub line 0 colon)) "sec-websocket-accept"
          && String.equal (String.trim (String.sub line (colon + 1) (String.length line - colon - 1))) accept
        | (Some _ | None), _ -> false in
      match head [] with
      | first :: fields when String.starts_with ~prefix:"HTTP/1.1 101" first && List.exists accepts fields ->
        Eio.Flow.copy_string (message ^ close) flow;
        (* What the server says until it closes: the message has arrived then. *)
        if String.equal (Buf_read.take_all reader) Websocket.try_again_later then
          failwith "the server did not take the message and says to try again later"
      | first :: _ -> failwith ("the server answered " ^ first)
      | [] -> failwith "the server answered nothing"))

let run env ~token = function
  | [ "udp"; address; text ] -> datagram env address text
  | [ "tcp"; address; text ] -> line env address text
  | [ "unix"; path; text ] -> line_to_socket env path text
  | [ "websocket"; address; text ] -> websocket env ~token address text
  | "osc" :: address :: path :: arguments -> osc env address path arguments
  | [ "midi"; address; message; channel; data1 ] -> midi env address message channel data1 "0"
  | [ "midi"; address; message; channel; data1; data2 ] -> midi env address message channel data1 data2
  | [ "mqtt"; broker; topic; text ] -> mqtt env broker topic text
  | _ -> Error ("usage: " ^ usage)
