(* lib/signal_triggers stream codecs (WebSocket, MQTT, SSE) against what the
   Python signal-triggers bridge decoded, sent and emitted
   (fixtures/signal_triggers/README.md names the commit). The tone detector
   is in Test_signal_triggers_tone. *)

module S = Signal_triggers

let fixture name = Yojson.Safe.from_file (Filename.concat "fixtures/signal_triggers" name)

let field name = function
  | `Assoc fields -> (
    match List.assoc_opt name fields with Some value -> value | None -> Alcotest.failf "no %s" name)
  | _ -> Alcotest.failf "%s of a non-object" name

let optional name = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | _ -> `Null

let text = function `String value -> value | _ -> Alcotest.fail "a string"
let text_opt = function `Null -> None | value -> Some (text value)
let int = function `Int value -> value | _ -> Alcotest.fail "an int"
let int_opt = function `Null -> None | value -> Some (int value)
let bool = function `Bool value -> value | _ -> Alcotest.fail "a bool"
let items = function `List values -> values | _ -> Alcotest.fail "a list"
let dumps value = match S.Json.to_string value with Ok text -> text | Error _ -> Alcotest.fail "unwritable"

let hex value =
  String.init (String.length value / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub value (2 * i) 2)))

let to_hex bytes =
  String.concat "" (List.init (String.length bytes) (fun i -> Printf.sprintf "%02x" (Char.code bytes.[i])))

let sha256 bytes = Digestif.SHA256.(to_hex (digest_string bytes))

(* [[item, count], ...]: equal items in a row, as the generator packed them. *)
let unpack runs =
  List.concat_map (fun run -> match items run with [ item; count ] -> List.init (int count) (fun _ -> item) | _ -> Alcotest.fail "a run") (items runs)

(* Bytes as the generator cut them: hex pieces and [byte, count] runs. *)
let segments value =
  String.concat ""
    (List.map (function `String piece -> hex piece | run -> (match items run with [ byte; count ] -> String.concat "" (List.init (int count) (fun _ -> hex (text byte))) | _ -> Alcotest.fail "a segment")) (items value))

(* A frame or packet: its hex, or its head, length and SHA-256 past 300 bytes. *)
let check_bytes what v got =
  match optional "frame" v with
  | `String frame -> Alcotest.(check string) what frame (to_hex got)
  | _ ->
    Alcotest.(check (triple string int string)) what
      (text (field "head" v), int (field "length" v), text (field "sha256" v))
      (to_hex (String.sub got 0 (min 14 (String.length got))), String.length got, sha256 got)

(* A signal as the fixture has it: kind and fields' JSON, or the JSON's
   SHA-256 and length when it is long. *)
let check_fields what want (kind, fields) =
  let json = dumps (`Assoc fields) in
  Alcotest.(check string) (what ^ " kind") (text (field "kind" want)) (S.Kind.to_string kind);
  match optional "fields" want with
  | `String fields -> Alcotest.(check string) what fields json
  | _ ->
    Alcotest.(check (pair string int)) what
      (text (field "fields_sha256" want), int (field "length" want))
      (sha256 json, String.length json)

(* Signals are a plain list, or packed in runs where they repeat. *)
let unpack_or_list value =
  match items value with
  | [] -> []
  | `List _ :: _ -> unpack value
  | _ :: _ -> items value

let check_signals what want got =
  let want = unpack_or_list want in
  Alcotest.(check int) (what ^ " signals") (List.length want) (List.length got);
  List.iteri (fun i (w, g) -> check_fields (Printf.sprintf "%s signal %d" what i) w g) (List.combine want got)

(* ---------------------------------------------------------------- WebSocket *)

let opcode_name = function
  | S.Websocket.Continuation -> "continuation"
  | Text -> "text"
  | Binary -> "binary"
  | Close -> "close"
  | Ping -> "ping"
  | Pong -> "pong"

let opcode_of_name name = List.find (fun op -> String.equal (opcode_name op) name) S.Websocket.[ Continuation; Text; Binary; Close; Ping; Pong ]

let ws_reason = function
  | S.Websocket.Reserved_bits -> "reserved_bits"
  | Reserved_opcode _ -> "reserved_opcode"
  | Fragmented_control -> "fragmented_control"
  | Unmasked -> "unmasked"
  | Control_too_long -> "control_too_long"
  | Too_long -> "too_long"

(* The generator's payload_bytes and client_frame: masked with 11 22 33 44. *)
let payload_bytes size = String.init size (fun i -> Char.chr ((i * 13 + 5) land 0xFF))

let client_frame ?(form = "auto") ~opcode ~fin payload =
  let size = String.length payload in
  let form = if String.equal form "auto" then if size < 126 then "7" else if size <= 0xFFFF then "16" else "64" else form in
  let head = Buffer.create 14 in
  Buffer.add_char head (Char.chr ((if fin then 0x80 else 0) lor opcode));
  (match form with
   | "7" -> Buffer.add_char head (Char.chr (0x80 lor size))
   | "16" ->
     Buffer.add_char head (Char.chr (0x80 lor 126));
     Buffer.add_uint16_be head size
   | _ ->
     Buffer.add_char head (Char.chr (0x80 lor 127));
     Buffer.add_int64_be head (Int64.of_int size));
  let key = "\x11\x22\x33\x44" in
  Buffer.add_string head key;
  Buffer.add_string head (String.mapi (fun i c -> Char.chr (Char.code c lxor Char.code key.[i land 3])) payload);
  Buffer.contents head

let recipe_frame v =
  match items v with
  | [ op; fin; size ] -> client_frame ~opcode:(int op) ~fin:(bool fin) (payload_bytes (int size))
  | [ op; fin; size; form ] -> client_frame ~form:(text form) ~opcode:(int op) ~fin:(bool fin) (payload_bytes (int size))
  | _ -> Alcotest.fail "a recipe"

let test_ws_accept () =
  List.iter (fun v ->
    let input = text (field "text" v) in
    Alcotest.(check (option string)) (Printf.sprintf "%S" input) (text_opt (field "accept" v)) (S.Websocket.accept_key input))
    (items (field "accept" (fixture "websocket.json")))

let close_problem_name = function
  | S.Websocket.Close_body_of_one_byte -> "close_body_of_one_byte"
  | Close_code_not_allowed _ -> "close_code_not_allowed"
  | Close_reason_not_utf8 -> "close_reason_not_utf8"

let encode_refusal = function
  | S.Websocket.Lone_continuation -> "lone_continuation"
  | Control_payload_too_long -> "control_payload_too_long"
  | Text_payload_not_utf8 -> "text_payload_not_utf8"
  | Close_payload problem -> close_problem_name problem

let test_ws_encode () =
  List.iter (fun v ->
    let size = int (field "size" v) and opcode = opcode_of_name (text (field "opcode" v)) in
    let payload =
      match optional "payload" v with
      | `String raw -> hex raw
      | _ -> String.init size (fun i -> Char.chr ((i * 7 + size) land 0xFF)) in
    let mask = Option.map (fun m -> Option.get (S.Websocket.mask (hex m))) (text_opt (field "mask" v)) in
    let what = Printf.sprintf "%s %d" (opcode_name opcode) size in
    match S.Websocket.encode ?mask opcode payload with
    | Ok frame ->
      Alcotest.(check (option string)) (what ^ " refused") (text_opt (optional "refused" v)) None;
      check_bytes what v frame
    | Error e -> Alcotest.(check (option string)) what (text_opt (optional "refused" v)) (Some (encode_refusal e)))
    (items (field "encode" (fixture "websocket.json")))

let decode_input v =
  match optional "hex" v with
  | `String raw -> hex raw
  | _ -> String.sub (recipe_frame (field "recipe" v)) 0 (int (field "cut" v))

let test_ws_decode () =
  List.iter (fun v ->
    let raw = decode_input v and want = field "result" v in
    let what = to_hex (String.sub raw 0 (min 16 (String.length raw))) in
    match S.Websocket.decode raw 0 with
    | S.Read.Bad_offset _ -> Alcotest.failf "%s: offset 0" what
    | Short n -> Alcotest.(check (option int)) (what ^ " short") (int_opt (optional "short" want)) (Some n)
    | Refused e ->
      Alcotest.(check (option string)) (what ^ " reason") (text_opt (optional "reason" want)) (Some (ws_reason e));
      (match e with
       | Reserved_opcode op -> Alcotest.(check int) (what ^ " opcode") (int (field "opcode" want)) op
       | Reserved_bits | Fragmented_control | Unmasked | Control_too_long | Too_long -> ())
    | Read (frame, next) ->
      let payload = if String.length frame.payload > 300 then sha256 frame.payload else to_hex frame.payload in
      Alcotest.(check (list string)) what
        [ string_of_bool (bool (field "fin" want)); text (field "opcode" want); text (field "payload" want); string_of_int (int (field "next" want)) ]
        [ string_of_bool frame.fin; opcode_name frame.opcode; payload; string_of_int next ])
    (items (field "decode" (fixture "websocket.json")))

let violation_name = function
  | S.Websocket.Data_inside_message -> "data_inside_message"
  | Continuation_without_message -> "continuation_without_message"
  | Message_too_long -> "message_too_long"
  | Text_not_utf8 -> "text_not_utf8"
  | Bad_close problem -> close_problem_name problem

(* The listener's frame loop on one connection's bytes, with a rate limiter
   that answers from a list and then allows. *)
let ws_listen stream answers =
  let answers = ref answers and calls = ref 0 in
  let allow () =
    incr calls;
    match !answers with
    | [] -> true
    | answer :: rest ->
      answers := rest;
      answer in
  let rec go session offset replies signals =
    if S.Websocket.finished session || offset >= String.length stream then (replies, signals, None)
    else
      match S.Websocket.decode stream offset with
      | S.Read.Short _ | Bad_offset _ -> (replies, signals, None)
      | Refused e -> (S.Websocket.refusal_close e :: replies, signals, Some (`Refused e))
      | Read (frame, next) -> (
        let session, step = S.Websocket.step session frame in
        match step with
        | S.Websocket.Reply_close frame -> (frame :: replies, signals, None)
        | Reply_pong frame -> if allow () then go session next (frame :: replies) signals else (replies, signals, None)
        | Pong_seen -> if allow () then go session next replies signals else (replies, signals, None)
        | Held -> go session next replies signals
        | Message message ->
          go session next replies (if allow () then S.Websocket.signal ~peer:"127.0.0.1:50000" message :: signals else signals)
        | Violation { cause; close } -> (close :: replies, signals, Some (`Violation cause))) in
  let replies, signals, ending = go S.Websocket.session 0 [] [] in
  (List.rev replies, List.rev signals, !calls, ending)

let test_ws_runs () =
  List.iter (fun v ->
    let name = text (field "name" v) in
    let stream = String.concat "" (List.map (function `String raw -> hex raw | recipe -> recipe_frame recipe) (items (field "frames" v))) in
    let replies, signals, calls, ending = ws_listen stream (List.map bool (items (field "limiter" v))) in
    Alcotest.(check (list string)) (name ^ " replies") (List.map text (unpack (field "replies" v))) (List.map to_hex replies);
    Alcotest.(check int) (name ^ " limiter") (int (field "limiter_calls" v)) calls;
    Alcotest.(check (option string)) (name ^ " violation") (text_opt (field "violation" v))
      (match ending with Some (`Violation cause) -> Some (violation_name cause) | Some (`Refused _) | None -> None);
    Alcotest.(check (option string)) (name ^ " refused") (text_opt (field "refused" v))
      (match ending with Some (`Refused e) -> Some (ws_reason e) | Some (`Violation _) | None -> None);
    check_signals name (field "signals" v) signals)
    (let cases = fixture "websocket.json" in
     items (field "runs" cases) @ items (field "run_differ" cases))

(* The close code a peer may not send travels with the violation. *)
let test_ws_close_codes () =
  List.iter (fun (code, want) ->
    let body = Printf.sprintf "%c%c" (Char.chr (code lsr 8)) (Char.chr (code land 0xFF)) in
    match S.Websocket.decode (client_frame ~opcode:0x8 ~fin:true body) 0 with
    | S.Read.Read (frame, _) ->
      let got = match snd (S.Websocket.step S.Websocket.session frame) with
        | Reply_close _ -> None
        | Violation { cause = Bad_close (Close_code_not_allowed code); close } ->
          Alcotest.(check string) (Printf.sprintf "%d close" code) "880203ea" (to_hex close);
          Some code
        | Reply_pong _ | Pong_seen | Held | Message _ | Violation _ -> Some (-1) in
      Alcotest.(check (option int)) (string_of_int code) want got
    | Short _ | Refused _ | Bad_offset _ -> Alcotest.failf "close %d" code)
    [ (999, Some 999); (1000, None); (1003, None); (1004, Some 1004); (1006, Some 1006); (1007, None); (1014, None);
      (1015, Some 1015); (2999, Some 2999); (3000, None); (4999, None); (5000, Some 5000); (65535, Some 65535) ];
  (* The encoder refuses the close bodies a peer would fail on. *)
  List.iter (fun (body, want) ->
    let got = match S.Websocket.encode S.Websocket.Close body with Ok frame -> to_hex frame | Error e -> encode_refusal e in
    Alcotest.(check string) (to_hex body) want got)
    [ ("", "8800"); ("\x03\xe8ok", "880403e86f6b"); ("\x03", "close_body_of_one_byte"); ("\x03\xed", "close_code_not_allowed");
      ("\x03\xe8\xff", "close_reason_not_utf8") ]

(* ---------------------------------------------------------------- MQTT *)

let length_reason = function S.Mqtt.Packet_too_long -> "packet_too_long" | Malformed_length -> "malformed_length"

let filter_reason = function
  | S.Mqtt_topic.Empty_or_nul -> "empty_or_nul"
  | Bad_hash -> "bad_hash"
  | Bad_plus -> "bad_plus"
  | Filter_not_utf8 -> "filter_not_utf8"
  | Filter_too_long -> "filter_too_long"

let encode_reason = function
  | S.Mqtt.Not_utf8 -> "not_utf8"
  | String_too_long -> "string_too_long"
  | Holds_nul -> "holds_nul"
  | Body_too_long -> "body_too_long"
  | Bad_topic -> "bad_topic"

let publish_reason = function
  | S.Mqtt.Truncated_topic_length -> "truncated_topic_length"
  | Truncated_topic -> "truncated_topic"
  | Topic_not_utf8 -> "topic_not_utf8"
  | Bad_topic_name -> "bad_topic_name"
  | Bad_qos -> "bad_qos"
  | Dup_at_qos_0 -> "dup_at_qos_0"

let suback_reason = function
  | S.Mqtt.Suback_packet_id _ -> "suback_packet_id"
  | Subscription_refused -> "subscription_refused"
  | Bad_return_code -> "bad_return_code"
  | Granted_above_request _ -> "granted_above_request"

let connack_reason = function
  | S.Mqtt.Not_connack -> "not_connack"
  | Connack_flags _ -> "connack_flags"
  | Reserved_ack_flags _ -> "reserved_ack_flags"
  | Connection_refused _ -> "connection_refused"
  | Session_present -> "session_present"

let reply_name = function
  | S.Mqtt.Connack -> "connack" | Puback -> "puback" | Pubrec -> "pubrec" | Pubrel -> "pubrel" | Pubcomp -> "pubcomp"
  | Suback -> "suback" | Unsuback -> "unsuback" | Pingresp -> "pingresp"

(* A header fault names the type, as Python's "Invalid MQTT SUBACK flags"
   did for the one type it checked. *)
let receive_reason = function
  | S.Mqtt.Reserved_type _ -> "reserved_type"
  | Client_type _ -> "client_type"
  | Bad_flags (reply, _) -> reply_name reply ^ "_flags"
  | Bad_length (reply, _) -> reply_name reply ^ "_length"
  | Bad_publish e -> publish_reason e
  | Qos_above_granted _ -> "qos_above_granted"
  | Bad_suback e -> suback_reason e

let filter_exn value = match S.Mqtt_topic.filter value with Ok filter -> filter | Error _ -> Alcotest.failf "filter %S" value

let subscription_of = function
  | first :: rest -> Option.get (S.Mqtt.subscription (filter_exn first) (List.map filter_exn rest))
  | [] -> Alcotest.fail "no topics"

(* The SUBSCRIBE for these filters, or the first refusal: a filter's, or the
   packet's length. *)
let subscribe_of topics =
  let rec filters parsed = function
    | [] -> Ok (List.rev parsed)
    | topic :: rest -> (
      match S.Mqtt_topic.filter topic with Ok filter -> filters (filter :: parsed) rest | Error e -> Error (filter_reason e)) in
  match filters [] topics with
  | Error reason -> Error reason
  | Ok (first :: rest) -> (
    match S.Mqtt.subscription first rest with Some sub -> Ok (S.Mqtt.encode_subscribe sub) | None -> Error "body_too_long")
  | Ok [] -> Alcotest.fail "no topics"

let packet_exn raw = match S.Mqtt.read_packet raw 0 with S.Read.Read (packet, _) -> packet | Short _ | Refused _ | Bad_offset _ -> Alcotest.fail "a packet"

let check_encoded what v = function
  | Ok bytes ->
    Alcotest.(check (option string)) (what ^ " reason") (text_opt (optional "reason" v)) None;
    check_bytes what v bytes
  | Error e -> Alcotest.(check (option string)) what (text_opt (optional "reason" v)) (Some (encode_reason e))

let test_mqtt_lengths () =
  let cases = fixture "mqtt.json" in
  List.iter (fun v ->
    let value = int (field "value" v) in
    Alcotest.(check (option string)) (string_of_int value) (text_opt (field "hex" v)) (Option.map to_hex (S.Mqtt.encode_remaining_length value)))
    (items (field "remaining_length_encode" cases));
  List.iter (fun v ->
    let raw = text (field "hex" v) and want = field "result" v in
    let got =
      match S.Mqtt.decode_remaining_length (hex raw) 0 with
      | S.Read.Read (value, next) -> `Assoc [ ("value", `Int value); ("next", `Int next) ]
      | Short n -> `Assoc [ ("short", `Int n) ]
      | Refused e -> `Assoc [ ("reason", `String (length_reason e)) ]
      | Bad_offset n -> `Assoc [ ("bad_offset", `Int n) ] in
    Alcotest.(check string) raw (Yojson.Safe.to_string want) (Yojson.Safe.to_string got))
    (items (field "remaining_length_decode" cases))

let packet_type_code = function
  | S.Mqtt.Reserved Reserved_0 -> 0 | Client Connect -> 1 | Reply Connack -> 2 | Publish -> 3 | Reply Puback -> 4
  | Reply Pubrec -> 5 | Reply Pubrel -> 6 | Reply Pubcomp -> 7 | Client Subscribe -> 8 | Reply Suback -> 9
  | Client Unsubscribe -> 10 | Reply Unsuback -> 11 | Client Pingreq -> 12 | Reply Pingresp -> 13
  | Client Disconnect -> 14 | Reserved Reserved_15 -> 15

(* A decoder's answer as JSON, the offset it returns counted from where it
   started. *)
let read_json ~value ~reason offset = function
  | S.Read.Read (v, next) -> `Assoc (value v @ [ ("next", `Int (next - offset)) ])
  | Short n -> `Assoc [ ("short", `Int n) ]
  | Refused e -> `Assoc [ ("reason", `String (reason e)) ]
  | Bad_offset n -> `Assoc [ ("bad_offset", `Int n) ]

let packet_read raw offset =
  read_json offset (S.Mqtt.read_packet raw offset) ~reason:length_reason ~value:(fun (packet : S.Mqtt.packet) ->
    [ ("type", `Int (packet_type_code packet.packet_type)); ("flags", `Int packet.flags); ("body", `String (to_hex packet.body)) ])

let test_mqtt_packets () =
  List.iter (fun v ->
    let raw = text (field "hex" v) in
    Alcotest.(check string) raw (Yojson.Safe.to_string (field "result" v)) (Yojson.Safe.to_string (packet_read (hex raw) 0)))
    (items (field "packets" (fixture "mqtt.json")))

(* Bytes before the offset change nothing but the offset a decoder returns. *)
let test_offsets () =
  let before = "\x30\x02\xff" in
  let same what decode raw =
    Alcotest.(check string) (what ^ " " ^ to_hex raw)
      (Yojson.Safe.to_string (decode raw 0)) (Yojson.Safe.to_string (decode (before ^ raw) (String.length before))) in
  let ws raw offset =
    read_json offset (S.Websocket.decode raw offset) ~reason:ws_reason ~value:(fun (frame : S.Websocket.frame) ->
      [ ("fin", `Bool frame.fin); ("opcode", `String (opcode_name frame.opcode)); ("payload", `String (to_hex frame.payload)) ]) in
  List.iter (fun v -> same "websocket" ws (decode_input v)) (items (field "decode" (fixture "websocket.json")));
  let cases = fixture "mqtt.json" in
  let length raw offset =
    read_json offset (S.Mqtt.decode_remaining_length raw offset) ~reason:length_reason ~value:(fun n -> [ ("value", `Int n) ]) in
  List.iter (fun v -> same "length" length (hex (text (field "hex" v)))) (items (field "remaining_length_decode" cases));
  List.iter (fun v -> same "packet" packet_read (hex (text (field "hex" v)))) (items (field "packets" cases));
  let connack raw offset =
    read_json offset (S.Mqtt.read_connack raw offset) ~value:(fun () -> [])
      ~reason:(function S.Mqtt.Connection_refused code -> Printf.sprintf "refused %d" code | e -> connack_reason e) in
  List.iter (same "connack" connack)
    [ ""; "\x20"; "\x20\x02"; "\x20\x02\x00"; "\x20\x02\x00\x00"; "\x20\x02\x01\x05"; "\x30\x02\x00\x00"; "\x20\x03\x00\x00";
      "\x20\x02\x00\x00\x99" ];
  (* An offset below 0 or past the end is the caller's mistake: no read,
     no exception. The end itself asks for more bytes. *)
  let raw = "\x20\x02\x00\x00" in
  List.iter (fun (what, decode) ->
    List.iter (fun offset ->
      Alcotest.(check string) (Printf.sprintf "%s at %d" what offset)
        (Yojson.Safe.to_string (`Assoc [ ("bad_offset", `Int offset) ])) (Yojson.Safe.to_string (decode raw offset)))
      [ -1; min_int; String.length raw + 1; max_int ];
    match decode raw (String.length raw) with
    | `Assoc [ ("short", _) ] -> ()
    | got -> Alcotest.failf "%s at the end: %s" what (Yojson.Safe.to_string got))
    [ ("websocket", ws); ("length", length); ("packet", packet_read); ("connack", connack) ]

let test_mqtt_topics () =
  let cases = fixture "mqtt.json" in
  List.iter (fun v ->
    let input = text (field "text" v) in
    let got = match S.Mqtt_topic.filter input with Ok f -> Some (S.Mqtt_topic.text f) | Error e -> Some (filter_reason e) in
    Alcotest.(check (option string)) (Printf.sprintf "%S" input) (Some (Option.value (text_opt (field "reason" v)) ~default:input)) got)
    (items (field "filters" cases));
  List.iter (fun v ->
    let filter = text (field "filter" v) and topic = text (field "topic" v) in
    Alcotest.(check bool) (Printf.sprintf "%S %S" filter topic) (bool (field "matches" v)) (S.Mqtt_topic.wanted [ filter_exn filter ] topic))
    (items (field "matches" cases));
  let long = String.make 65535 'x' in
  Alcotest.(check (list string)) "filter bytes"
    [ "filter_not_utf8"; "bad_hash"; long; "filter_too_long" ]
    (List.map (fun t -> match S.Mqtt_topic.filter t with Ok f -> S.Mqtt_topic.text f | Error e -> filter_reason e)
       [ "a/\xff"; "\xff#"; long; long ^ "x" ])

(* A string the generator kept as hex, or past 100 bytes as one byte
   repeated ([fill] bytes of [byte]), or as its first byte and a second one
   repeated to the length. *)
let filled ~hex_name ~fill_name ~byte v =
  match optional hex_name v with
  | `String raw -> Some (hex raw)
  | _ -> (
    match optional fill_name v with
    | `Null -> None
    | `Int count -> Some (String.make count byte)
    | fill -> (
      match items fill with
      | [ first; second; `Int count ] -> Some (hex (text first) ^ String.make (count - 1) (hex (text second)).[0])
      | _ -> Alcotest.fail "a fill"))

let test_mqtt_encode () =
  let cases = fixture "mqtt.json" in
  List.iter (fun v ->
    let client_id = Option.get (filled ~hex_name:"client_id" ~fill_name:"client_id_fill" ~byte:'x' v) in
    let login =
      match (filled ~hex_name:"user" ~fill_name:"user_fill" ~byte:'u' v, filled ~hex_name:"password" ~fill_name:"password_fill" ~byte:'p' v) with
      | None, None -> S.Mqtt.Anonymous
      | Some user, None -> User user
      | Some user, Some password -> User_and_password (user, password)
      | None, Some _ -> Alcotest.fail "a password without a user" in
    check_encoded "connect" v (S.Mqtt.encode_connect ~client_id ~keepalive:(int (field "keepalive" v)) login))
    (items (field "connect" cases));
  List.iter (fun v ->
    let topics =
      List.map2 (fun raw fill -> match (raw, fill) with `String raw, _ -> hex raw | _, `Int count -> String.make count 'x' | _ -> Alcotest.fail "a topic")
        (items (field "topics" v)) (items (field "fill" v)) in
    let what = String.concat " " (List.map (fun t -> to_hex (String.sub t 0 (min 8 (String.length t)))) topics) in
    match subscribe_of topics with
    | Ok bytes ->
      Alcotest.(check (option string)) (what ^ " reason") (text_opt (optional "reason" v)) None;
      check_bytes what v bytes
    | Error reason -> Alcotest.(check (option string)) what (text_opt (optional "reason" v)) (Some reason))
    (items (field "subscribe" cases));
  List.iter (fun v ->
    let topic = Option.get (filled ~hex_name:"topic" ~fill_name:"topic_fill" ~byte:'x' v) in
    let payload = Option.value ~default:"" (filled ~hex_name:"payload" ~fill_name:"payload_fill" ~byte:'p' v) in
    check_encoded "publish" v (S.Mqtt.encode_publish ~retain:(bool (field "retain" v)) ~topic payload))
    (items (field "publish" cases));
  let fixed = field "fixed" cases in
  Alcotest.(check (list string)) "fixed"
    (List.map (fun name -> text (field name fixed)) [ "pingreq"; "disconnect" ])
    (List.map to_hex [ S.Mqtt.pingreq; S.Mqtt.disconnect ]);
  Alcotest.(check (list (option string))) "client ids"
    [ Some "masc-sig-0123456789"; None; Some "masc-pub-deadbeef"; None ]
    [ S.Mqtt.subscriber_client_id "\x01\x23\x45\x67\x89"; S.Mqtt.subscriber_client_id "\x01\x23\x45\x67";
      S.Mqtt.publisher_client_id "\xde\xad\xbe\xef"; S.Mqtt.publisher_client_id "\xde\xad\xbe\xef\x00" ]

let publish_packet flags body =
  packet_exn (String.make 1 (Char.chr (0x30 lor flags)) ^ Option.get (S.Mqtt.encode_remaining_length (String.length body)) ^ body)

(* Python's mqtt_decode_publish rows, read here by receive. *)
let test_mqtt_publish_decode () =
  let subscription = subscription_of [ "#" ] in
  List.iter (fun v ->
    let flags = int (field "flags" v) and body = hex (text (field "body" v)) in
    let what = Printf.sprintf "%d %s" flags (text (field "body" v)) in
    match S.Mqtt.receive subscription (publish_packet flags body) with
    | Ok (S.Mqtt.Publish_received publish) ->
      Alcotest.(check (option string)) what (text_opt (optional "fields" v)) (Some (dumps (`Assoc (S.Mqtt.fields publish))))
    | Ok (Reply_received _) -> Alcotest.failf "%s: not a publish" what
    | Error e -> Alcotest.(check (option string)) what (text_opt (optional "reason" v)) (Some (receive_reason e)))
    (items (field "publish_decode" (fixture "mqtt.json")))

(* Each reply's header against its type's, with the numbers the errors
   carry. *)
let test_mqtt_headers () =
  let subscription = subscription_of [ "#" ] in
  let read = function
    | Ok (S.Mqtt.Publish_received _) -> "publish"
    | Ok (Reply_received reply) -> reply_name reply
    | Error (S.Mqtt.Bad_flags (reply, flags)) -> Printf.sprintf "%s flags %d" (reply_name reply) flags
    | Error (Bad_length (reply, length)) -> Printf.sprintf "%s length %d" (reply_name reply) length
    | Error (Bad_suback (Suback_packet_id id)) -> Printf.sprintf "suback packet id %d" id
    | Error (Bad_suback (Granted_above_request qos)) -> Printf.sprintf "granted %d" qos
    | Error (Reserved_type Reserved_0) -> "reserved 0"
    | Error (Reserved_type Reserved_15) -> "reserved 15"
    | Error e -> receive_reason e in
  List.iter (fun (raw, want) -> Alcotest.(check string) raw want (read (S.Mqtt.receive subscription (packet_exn (hex raw)))))
    [ ("20020000", "connack"); ("21020000", "connack flags 1"); ("2003000000", "connack length 3");
      ("40020005", "puback"); ("4f020005", "puback flags 15"); ("400100", "puback length 1");
      ("50020005", "pubrec"); ("52020005", "pubrec flags 2"); ("5003000500", "pubrec length 3");
      ("62020005", "pubrel"); ("60020005", "pubrel flags 0"); ("63020005", "pubrel flags 3");
      ("6200", "pubrel length 0"); ("70020005", "pubcomp"); ("74020005", "pubcomp flags 4");
      ("7003000500", "pubcomp length 3"); ("b0020001", "unsuback"); ("b8020001", "unsuback flags 8");
      ("b0040001ffff", "unsuback length 4"); ("d000", "pingresp"); ("d100", "pingresp flags 1");
      ("d003616263", "pingresp length 3"); ("9003000100", "suback"); ("9203000100", "suback flags 2");
      ("900400010000", "suback length 4"); ("90020001", "suback length 2"); ("9003000700", "suback packet id 7");
      ("9003000102", "granted 2"); ("0000", "reserved 0"); ("f000", "reserved 15"); ("c000", "client_type");
      ("30020000", "bad_topic_name") ]

(* run_mqtt_subscriber on one connection's bytes: what it sent, emitted and
   ended on. *)
let mqtt_subscribe ~broker ~topics ~login script =
  let subscription = subscription_of topics in
  let client_id = Option.get (S.Mqtt.subscriber_client_id "\x01\x23\x45\x67\x89") in
  let connect = Result.get_ok (S.Mqtt.encode_connect ~client_id ~keepalive:30 login) in
  let rec packets offset sent signals =
    match S.Mqtt.read_packet script offset with
    | S.Read.Short 1 when offset = String.length script -> (S.Mqtt.disconnect :: sent, signals, None)
    | Short _ -> (sent, signals, Some "short")
    | Refused e -> (sent, signals, Some (length_reason e))
    | Bad_offset _ -> Alcotest.fail "an offset inside the script"
    | Read (packet, next) -> (
      match S.Mqtt.receive subscription packet with
      | Error e -> (sent, signals, Some (receive_reason e))
      | Ok (S.Mqtt.Publish_received publish) ->
        let signals = match S.Mqtt.signal ~broker subscription publish with Some s -> s :: signals | None -> signals in
        packets next sent signals
      | Ok (Reply_received _) -> packets next sent signals) in
  let sent, signals, error =
    match S.Mqtt.read_connack script 0 with
    | S.Read.Short _ -> ([ connect ], [], Some "short")
    | Bad_offset _ -> Alcotest.fail "offset 0"
    | Refused e -> ([ connect ], [], Some (connack_reason e))
    | Read ((), next) -> packets next [ S.Mqtt.encode_subscribe subscription; connect ] [] in
  (List.rev sent, List.rev signals, error)

let test_mqtt_runs () =
  let cases = fixture "mqtt.json" in
  let broker = text (field "broker" cases) in
  List.iter (fun v ->
    let name = text (field "name" v) in
    let login =
      match (text_opt (field "user" v), text_opt (field "password" v)) with
      | None, None -> S.Mqtt.Anonymous
      | Some user, None -> User user
      | Some user, Some password -> User_and_password (user, password)
      | None, Some _ -> Alcotest.fail "a password without a user" in
    let sent, signals, error = mqtt_subscribe ~broker ~topics:(List.map text (items (field "topics" v))) ~login (hex (text (field "script" v))) in
    Alcotest.(check (list string)) (name ^ " sent") (List.map text (items (field "sent" v))) (List.map to_hex sent);
    Alcotest.(check (option string)) (name ^ " error") (text_opt (field "reason" v)) error;
    check_signals name (field "signals" v) signals)
    (items (field "runs" cases) @ items (field "run_differ" cases))

(* ---------------------------------------------------------------- SSE *)

let event_json = function
  | None -> `Null
  | Some event ->
    let json = dumps (`Assoc (S.Sse.event_fields event)) in
    if String.length json > 2000 then `Assoc [ ("fields_sha256", `String (sha256 json)); ("length", `Int (String.length json)) ]
    else `Assoc [ ("fields", `String json) ]

let id_json = function
  | None -> `Null
  | Some id when String.length id > 300 -> `Assoc [ ("sha256", `String (sha256 id)); ("length", `Int (String.length id)) ]
  | Some id -> `String id

let parser_state parser =
  [ ("last_event_id", id_json (S.Sse.last_event_id parser)); ("retry_ms", match S.Sse.retry_ms parser with Some ms -> `Int ms | None -> `Null) ]

let check_steps what want got =
  let want = List.map Yojson.Safe.to_string (unpack want) and got = List.map Yojson.Safe.to_string got in
  Alcotest.(check (list string)) what want got

(* Python returned no event where the port says why it dropped one. *)
let event_of = function Some (S.Sse.Event event) -> Some event | Some (Dropped _) | None -> None
let events_of outcomes = List.filter_map (fun outcome -> event_of (Some outcome)) outcomes

let line_steps lines =
  let _, steps =
    List.fold_left (fun (parser, steps) line ->
      let parser, outcome = S.Sse.feed_line parser line in
      (parser, `Assoc (("event", event_json (event_of outcome)) :: parser_state parser) :: steps))
      (S.Sse.parser, []) lines in
  List.rev steps

let chunk_steps chunks =
  let decoder = S.Sse.decoder S.Sse.parser in
  List.rev
    (List.fold_left (fun steps chunk ->
       let events = events_of (S.Sse.feed decoder chunk) in
       `Assoc (("events", `List (List.map (fun e -> event_json (Some e)) events)) :: parser_state (S.Sse.decoder_parser decoder)) :: steps)
       [] chunks)

let test_sse_lines () =
  let cases = fixture "sse.json" in
  Alcotest.(check (pair int int)) "limits" (int (field "max_line_bytes" cases), int (field "max_data_bytes" cases)) (S.Sse.max_line_bytes, S.Sse.max_data_bytes);
  List.iter (fun v ->
    check_steps (text (field "name" v)) (field "steps" v) (line_steps (List.map segments (unpack (field "lines" v)))))
    (items (field "lines" cases) @ items (field "line_differ" cases))

let test_sse_chunks () =
  let cases = fixture "sse.json" in
  List.iter (fun v ->
    check_steps (text (field "name" v)) (field "steps" v) (chunk_steps (List.map segments (unpack (field "chunks" v)))))
    (items (field "chunks" cases) @ items (field "chunk_differ" cases))

(* The same bytes in every split must give the same events. *)
let test_sse_splits () =
  let stream = "\xef\xbb\xbfid: 1\r\ndata: {\"a\": 1}\r\n\r\nevent: x\rdata: two\r\rdata: three\n\n: c\r\n" in
  let events chunks = List.concat_map (fun step -> match step with `Assoc (("events", `List e) :: _) -> e | _ -> []) (chunk_steps chunks) in
  let whole = events [ stream ] in
  Alcotest.(check int) "events" 3 (List.length whole);
  for cut = 0 to String.length stream do
    for cut2 = cut to String.length stream do
      let chunks = [ String.sub stream 0 cut; String.sub stream cut (cut2 - cut); String.sub stream cut2 (String.length stream - cut2) ] in
      Alcotest.(check (list string)) (Printf.sprintf "cut %d %d" cut cut2) (List.map Yojson.Safe.to_string whole) (List.map Yojson.Safe.to_string (events chunks))
    done
  done

let test_sse_subscriber () =
  List.iter (fun v ->
    let given = text_opt (field "filter" v) and url = text (field "url" v) in
    let filter = Option.bind given S.Sse.event_filter in
    let decoder = S.Sse.decoder S.Sse.parser in
    let events = List.concat_map (fun chunk -> events_of (S.Sse.feed decoder (hex (text chunk)))) (items (field "chunks" v)) in
    check_signals (Printf.sprintf "filter %s" (Option.value given ~default:"none")) (field "signals" v) (List.filter_map (S.Sse.signal ~url ~filter) events))
    (items (field "subscriber" (fixture "sse.json")))

let feed_lines parser lines =
  List.fold_left (fun (parser, found) line ->
    let parser, outcome = S.Sse.feed_line parser line in
    (parser, found @ Option.to_list outcome))
    (parser, []) lines

(* The subscriber's reconnect: a new decoder drops the event the cut
   connection was gathering, its id line too; the last dispatched id and
   the retry delay stay. *)
let test_sse_reconnect () =
  let first = S.Sse.decoder S.Sse.parser in
  let _ = S.Sse.feed first "id: 1\nretry: 1500\ndata: a\n\nid: 2\nevent: x\ndata: b\n" in
  Alcotest.(check (option string)) "id before its dispatch" (Some "1") (S.Sse.last_event_id (S.Sse.decoder_parser first));
  let second = S.Sse.decoder (S.Sse.decoder_parser first) in
  Alcotest.(check (option string)) "id after reconnect" (Some "1") (S.Sse.last_event_id (S.Sse.decoder_parser second));
  Alcotest.(check (option int)) "retry after reconnect" (Some 1500) (S.Sse.retry_ms (S.Sse.decoder_parser second));
  Alcotest.(check (list string)) "event after reconnect"
    [ {|{"event":"message","id":"1","format":"text","text":"c"}|} ]
    (List.map (fun e -> dumps (`Assoc (S.Sse.event_fields e))) (events_of (S.Sse.feed second "data: c\n\n")));
  Alcotest.(check (option string)) "id after the next dispatch" (Some "1") (S.Sse.last_event_id (S.Sse.decoder_parser second))

(* An empty id clears the Last-Event-ID a reconnect sends only once its
   event is dispatched: a connection cut inside that event keeps the id
   before. *)
let test_sse_empty_id () =
  let last decoder = S.Sse.last_event_id (S.Sse.decoder_parser decoder) in
  let cut = S.Sse.decoder S.Sse.parser in
  let _ = S.Sse.feed cut "id: 1\ndata: a\n\nid:\ndata: b\n" in
  let resumed = S.Sse.decoder (S.Sse.decoder_parser cut) in
  Alcotest.(check (option string)) "empty id in a cut event" (Some "1") (last resumed);
  let _ = S.Sse.feed resumed "id:\ndata: c\n\n" in
  Alcotest.(check (option string)) "empty id dispatched" None (last (S.Sse.decoder (S.Sse.decoder_parser resumed)))

let drop_name = function S.Sse.Data_too_long -> "data_too_long" | Line_too_long -> "line_too_long"
let drops outcomes = List.filter_map (function S.Sse.Dropped reason -> Some (drop_name reason) | Event _ -> None) outcomes

(* Python dropped these events without a word; the port says why. *)
let test_sse_drops () =
  let feed text = drops (S.Sse.feed (S.Sse.decoder S.Sse.parser) text) in
  let data size = "data: " ^ String.make size 'd' ^ "\n" in
  let line = String.make (S.Sse.max_line_bytes + 1) 'l' ^ "\n" in
  Alcotest.(check (list string)) "data" [ "data_too_long" ] (feed (data 200_000 ^ data 70_000 ^ "\n"));
  Alcotest.(check (list string)) "line" [ "line_too_long" ] (feed (data 1 ^ line ^ "\n" ^ data 1 ^ "\n"));
  Alcotest.(check (list string)) "comment line" [ "line_too_long" ] (feed (":" ^ line ^ "\n"));
  Alcotest.(check (list string)) "first reason" [ "data_too_long" ] (feed (data 200_000 ^ data 70_000 ^ line ^ "\n"));
  let _, found = feed_lines S.Sse.parser [ "data: " ^ String.make S.Sse.max_data_bytes 'd'; ""; "data: next"; "" ] in
  Alcotest.(check (list string)) "lines" [ "data_too_long" ] (drops found);
  Alcotest.(check int) "next event" 1 (List.length (events_of found))

let () =
  Alcotest.run "signal_triggers streams"
    ([ ( "websocket",
         [ Alcotest.test_case "accept" `Quick test_ws_accept; Alcotest.test_case "encode" `Quick test_ws_encode;
           Alcotest.test_case "decode" `Quick test_ws_decode; Alcotest.test_case "runs" `Quick test_ws_runs;
           Alcotest.test_case "close codes" `Quick test_ws_close_codes ] );
       ( "mqtt",
         [ Alcotest.test_case "lengths" `Quick test_mqtt_lengths; Alcotest.test_case "packets" `Quick test_mqtt_packets;
           Alcotest.test_case "offsets" `Quick test_offsets;
           Alcotest.test_case "encode" `Quick test_mqtt_encode; Alcotest.test_case "publish decode" `Quick test_mqtt_publish_decode;
           Alcotest.test_case "headers" `Quick test_mqtt_headers; Alcotest.test_case "runs" `Quick test_mqtt_runs ] );
       ("mqtt topic", [ Alcotest.test_case "filters and matches" `Quick test_mqtt_topics ]);
       ( "sse",
         [ Alcotest.test_case "lines" `Quick test_sse_lines; Alcotest.test_case "chunks" `Quick test_sse_chunks;
           Alcotest.test_case "splits" `Quick test_sse_splits; Alcotest.test_case "subscriber" `Quick test_sse_subscriber;
           Alcotest.test_case "reconnect" `Quick test_sse_reconnect; Alcotest.test_case "empty id" `Quick test_sse_empty_id;
           Alcotest.test_case "drops" `Quick test_sse_drops ] ) ]
    @ Test_signal_triggers_tone.tests)
