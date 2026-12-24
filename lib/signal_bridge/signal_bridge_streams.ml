module Address = Signal_bridge_address
module Buf_read = Eio.Buf_read
module Delivery = Signal_bridge_delivery
module Flow = Signal_flow_laws
module Mqtt = Signal_triggers.Mqtt
module Source = Signal_bridge_source
module Sse = Signal_triggers.Sse
module Trouble = Signal_bridge_trouble
module Web = Signal_bridge_web
module Wire = Signal_bridge_wire

let clock t = Eio.Stdenv.clock (Delivery.env t)

(* Milliseconds. *)
let first_wait = 1000
let longest_wait = 15_000

(* [asked] is the wait that the other side asked for. *)
let again t ~asked connection =
  let rec go next =
    let worked = ref false in
    let why = match Trouble.attempt (fun () -> connection ~worked) with
      | Ok () -> "the connection ended"
      | Error why -> why in
    let wait, next = Flow.retry first_wait longest_wait next !worked (asked ()) in
    Delivery.say t "%s; connecting again in %d ms" why wait;
    Eio.Time.sleep (clock t) (float_of_int wait /. 1000.);
    go next in
  go first_wait

let patience = 5.
let soon t act = Eio.Time.with_timeout_exn (clock t) patience act

(* -- MQTT. -- *)

let keepalive = 30
let ping_every = 18.

(* The broker answers each ping, so it is never silent for longer than this
   while the bridge reads. What waits behind a slow delivery is no silence. *)
let silence = ping_every +. patience
let longest_packet = 262_144 + 5

let connect_problem = function
  | Mqtt.Not_connack | Mqtt.Connack_flags _ | Mqtt.Reserved_ack_flags _ | Mqtt.Session_present ->
    "the broker answered CONNECT with something else"
  | Mqtt.Connection_refused code -> Printf.sprintf "the broker refused the connection (%d)" code

let packet_problem = function
  | Mqtt.Bad_suback Mqtt.Subscription_refused -> "the broker refused a topic"
  | Mqtt.Bad_suback (Mqtt.Suback_packet_id _ | Mqtt.Bad_return_code | Mqtt.Granted_above_request _)
  | Mqtt.Reserved_type _ | Mqtt.Client_type _ | Mqtt.Bad_flags _ | Mqtt.Bad_length _ | Mqtt.Bad_publish _
  | Mqtt.Qos_above_granted _ -> "the broker sent a packet that MQTT 3.1.1 does not allow here"

let length_problem = function
  | Mqtt.Packet_too_long -> "the broker sent a packet that is too long"
  | Mqtt.Malformed_length -> "the broker sent a packet without a length"

let encode_problem = function
  | Mqtt.Not_utf8 | Mqtt.String_too_long | Mqtt.Holds_nul | Mqtt.Body_too_long | Mqtt.Bad_topic ->
    "the CONNECT packet cannot be written"

let id_bytes = 5

let connect_packet login =
  match Mqtt.subscriber_client_id (Crypto_rng.generate id_bytes) with
  | None -> invalid_arg "Signal_bridge.Streams: a client id takes five bytes"
  | Some client_id ->
    Trouble.or_fail (Result.map_error encode_problem (Mqtt.encode_connect ~client_id ~keepalive login))

let or_say problem read = Trouble.or_fail (Result.map_error problem read)

let to_broker t ~sw (broker : Source.broker) ips =
  let net = Eio.Stdenv.net (Delivery.env t) in
  let plain = Address.first ips (fun ip -> Eio.Net.connect ~sw net (`Tcp (ip, broker.address.port))) in
  let plain = (plain :> Web.connection) in
  if broker.tls then Web.secured (Delivery.web t) ~host:broker.address.host plain else plain

let mqtt_connection t (broker : Source.broker) subscription ~worked =
  let net = Eio.Stdenv.net (Delivery.env t) in
  Eio.Switch.run (fun sw ->
      let ips = Trouble.or_fail (Address.stands_for ~net broker.address) in
      let flow = soon t (fun () -> to_broker t ~sw broker ips) in
      let reader = Buf_read.of_flow ~max_size:longest_packet flow in
      soon t (fun () ->
          Eio.Flow.copy_string (connect_packet broker.login) flow;
          or_say connect_problem (Wire.next reader Mqtt.read_connack);
          Eio.Flow.copy_string (Mqtt.encode_subscribe subscription) flow);
      let rec packets () =
        let within, why =
          if !worked then silence, "the broker does not answer a ping"
          else patience, "the broker does not answer SUBSCRIBE" in
        (match Eio.Time.with_timeout (clock t) within (fun () -> Ok (Buf_read.ensure reader 1)) with
         | Ok () -> ()
         | Error `Timeout -> failwith why);
        let packet = or_say length_problem (soon t (fun () -> Wire.next reader Mqtt.read_packet)) in
        (match or_say packet_problem (Mqtt.receive subscription packet) with
         | Mqtt.Publish_received publish ->
           (match Mqtt.signal ~broker:(Address.to_string broker.address) subscription publish with
            | Some signal -> Delivery.pass t signal
            | None -> ())
         | Mqtt.Reply_received Mqtt.Suback -> worked := true
         | Mqtt.Reply_received
             (Mqtt.Pingresp | Mqtt.Connack | Mqtt.Puback | Mqtt.Pubrec | Mqtt.Pubrel | Mqtt.Pubcomp
             | Mqtt.Unsuback) -> ());
        packets () in
      let rec pings () =
        Eio.Time.sleep (clock t) ping_every;
        soon t (fun () -> Eio.Flow.copy_string Mqtt.pingreq flow);
        pings () in
      Eio.Fiber.first packets pings)

let mqtt t broker subscription = again t ~asked:(fun () -> 0) (mqtt_connection t broker subscription)

(* -- Server-Sent Events. -- *)

let idle = 120.
let chunk = 4096
let event_stream = "text/event-stream"

let is_event_stream headers = match Http.Header.get headers "content-type" with
  | None -> false
  | Some kind ->
    String.equal event_stream (String.lowercase_ascii (String.trim (List.hd (String.split_on_char ';' kind))))

let sse_connection t url ~token parser ~worked =
  let own =
    List.filter_map (fun (name, value) -> Option.map (fun value -> name, value) value)
      [ "Authorization", Option.map (fun token -> "Bearer " ^ token) token;
        "Last-Event-ID", Sse.last_event_id !parser ] in
  let answered = ref false in
  let event = function
    | Sse.Dropped (Sse.Data_too_long | Sse.Line_too_long) -> Delivery.say t "an event was too long and is lost"
    | Sse.Event event ->
      worked := true;
      (match Sse.signal ~url:(Web.shown url) ~filter:None event with
       | Some signal -> Delivery.pass t signal
       | None -> ()) in
  let read (answer : Web.answer) =
    answered := true;
    if answer.status <> 200 then failwith (Printf.sprintf "the server answered %d" answer.status);
    if not (is_event_stream answer.headers) then failwith ("the server did not answer with " ^ event_stream);
    let decoder = Sse.decoder !parser in
    let space = Cstruct.create chunk in
    let rec next () =
      let length = Eio.Time.with_timeout_exn (clock t) idle (fun () -> Eio.Flow.single_read answer.body space) in
      let events = Sse.feed decoder (Cstruct.to_string space ~len:length) in
      parser := Sse.decoder_parser decoder;
      List.iter event events;
      next () in
    next () in
  Eio.Fiber.first
    (fun () -> Web.get (Delivery.web t) url ~headers:[ "Accept", event_stream; "Cache-Control", "no-cache" ] ~own read)
    (fun () ->
       Eio.Time.sleep (clock t) patience;
       if not !answered then failwith "the server does not answer";
       (* A stream that stays open worked, though it had nothing to tell. *)
       Eio.Time.sleep (clock t) patience;
       worked := true;
       Eio.Fiber.await_cancel ())

let sse t url ~token =
  let parser = ref Sse.parser in
  again t ~asked:(fun () -> Option.value (Sse.retry_ms !parser) ~default:0) (sse_connection t url ~token parser)
