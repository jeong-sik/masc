let ( let* ) = Result.bind
let max_remaining_length = 268_435_455
let max_packet_length = 262_144
let max_length_bytes = 4
let digit_base = 128
let more_bit = 0x80
let digit_bits = 0x7F

let encode_remaining_length length =
  if length < 0 || length > max_remaining_length then None
  else begin
    let buffer = Buffer.create max_length_bytes in
    let rec go length =
      let rest = length / digit_base in
      Buffer.add_uint8 buffer (if rest > 0 then (length mod digit_base) lor more_bit else length mod digit_base);
      if rest > 0 then go rest in
    go length;
    Some (Buffer.contents buffer)
  end

type length_error = Packet_too_long | Malformed_length

(* A length read from a start inside the bytes or at their end, so it has
   no bad offset. *)
type length_read = Length of { value : int; next : int } | Length_short of int | Length_refused of length_error

let read_length raw start =
  let rec go index value multiplier =
    if index = max_length_bytes then Length_refused Malformed_length
    else if start + index >= String.length raw then Length_short (index + 1)
    else begin
      let byte = Char.code raw.[start + index] in
      let value = value + ((byte land digit_bits) * multiplier) in
      if value > max_packet_length then Length_refused Packet_too_long
      else if byte land more_bit = 0 then Length { value; next = start + index + 1 }
      else go (index + 1) value (multiplier * digit_base)
    end in
  go 0 0 1

let decode_remaining_length raw offset : (int, length_error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  match read_length raw offset with
  | Length { value; next } -> Read (value, next)
  | Length_short need -> Short need
  | Length_refused error -> Refused error

type reserved = Reserved_0 | Reserved_15
type client_packet = Connect | Subscribe | Unsubscribe | Pingreq | Disconnect
type reply = Connack | Puback | Pubrec | Pubrel | Pubcomp | Suback | Unsuback | Pingresp
type packet_type = Reserved of reserved | Client of client_packet | Publish | Reply of reply

let packet_type_code = function
  | Reserved Reserved_0 -> 0
  | Client Connect -> 1
  | Reply Connack -> 2
  | Publish -> 3
  | Reply Puback -> 4
  | Reply Pubrec -> 5
  | Reply Pubrel -> 6
  | Reply Pubcomp -> 7
  | Client Subscribe -> 8
  | Reply Suback -> 9
  | Client Unsubscribe -> 10
  | Reply Unsuback -> 11
  | Client Pingreq -> 12
  | Reply Pingresp -> 13
  | Client Disconnect -> 14
  | Reserved Reserved_15 -> 15

(* Indexed by the first byte's high four bits. *)
let packet_types =
  [| Reserved Reserved_0; Client Connect; Reply Connack; Publish; Reply Puback; Reply Pubrec; Reply Pubrel;
     Reply Pubcomp; Client Subscribe; Reply Suback; Client Unsubscribe; Reply Unsuback; Client Pingreq;
     Reply Pingresp; Client Disconnect; Reserved Reserved_15 |]

(* The first byte: the packet type in the high four bits, flags in the low. *)
let type_shift = 4
let flag_bits = 0x0F
let first_byte packet_type flags = String.make 1 (Char.chr ((packet_type_code packet_type lsl type_shift) lor flags))

type packet = { packet_type : packet_type; flags : int; body : string }

let read_packet raw offset : (packet, length_error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  if String.length raw - offset < 1 then Short 1
  else
    match read_length raw (offset + 1) with
    | Length_short need -> Short (1 + need)
    | Length_refused error -> Refused error
    | Length { value = length; next = start } ->
      if String.length raw < start + length then Short (start + length - offset)
      else begin
        let first = Char.code raw.[offset] in
        Read
          ( { packet_type = packet_types.(first lsr type_shift); flags = first land flag_bits; body = String.sub raw start length },
            start + length )
      end

(* Strings: a 2-byte length, then the bytes. *)
let max_string = Signal_mqtt_topic.max_string
let uint16_length = 2

let uint16 value =
  let bytes = Bytes.create uint16_length in
  Bytes.set_uint16_be bytes 0 value;
  Bytes.to_string bytes

(* The SUBSCRIBE is made with the subscription, so a subscription is one
   the broker can be sent. *)
type subscription = { filters : Signal_mqtt_topic.filter list; subscribe : string }

let subscribe_packet_id = 1
let subscribe_flags = 0x02

(* Each filter asks for QoS 0: a broker may grant less, never more (3.8.4). *)
let requested_qos = '\000'

let subscription first rest =
  let filters = first :: rest in
  let body =
    String.concat ""
      (uint16 subscribe_packet_id
      :: List.map (fun filter -> let text = Signal_mqtt_topic.text filter in uint16 (String.length text) ^ text ^ String.make 1 requested_qos) filters)
  in
  Option.map (fun length -> { filters; subscribe = first_byte (Client Subscribe) subscribe_flags ^ length ^ body })
    (encode_remaining_length (String.length body))

let encode_subscribe subscription = subscription.subscribe

type encode_error = Not_utf8 | String_too_long | Holds_nul | Body_too_long | Bad_topic

(* _mqtt_str *)
let encoded_string text =
  if not (String.is_valid_utf_8 text) then Error Not_utf8
  else if String.length text > max_string then Error String_too_long
  else Ok (uint16 (String.length text) ^ text)

(* A UTF-8 string holds no U+0000 (MQTT-1.5.3-2). *)
let mqtt_string text =
  let* encoded = encoded_string text in
  if String.contains text Signal_mqtt_topic.nul then Error Holds_nul else Ok encoded

let packet_of packet_type flags body =
  match encode_remaining_length (String.length body) with
  | None -> Error Body_too_long
  | Some length -> Ok (first_byte packet_type flags ^ length ^ body)

let random_id prefix size random = if String.length random = size then Some (prefix ^ Signal_text.hex random) else None
let subscriber_id_bytes = 5
let publisher_id_bytes = 4
let subscriber_client_id = random_id "masc-sig-" subscriber_id_bytes
let publisher_client_id = random_id "masc-pub-" publisher_id_bytes

type login = Anonymous | User of string | User_and_password of string * string

let protocol = "\000\004MQTT\004"
let clean_session = 0x02
let user_flag = 0x80
let password_flag = 0x40
let min_keepalive = 5
let max_keepalive = 0xFFFF

let encode_connect ~client_id ~keepalive login =
  let* id = mqtt_string client_id in
  let* flags, credentials =
    match login with
    | Anonymous -> Ok (clean_session, "")
    | User user ->
      let* user = mqtt_string user in
      Ok (clean_session lor user_flag, user)
    | User_and_password (user, password) ->
      let* user = mqtt_string user in
      let* password = encoded_string password in
      Ok (clean_session lor user_flag lor password_flag, user ^ password) in
  let keepalive = max min_keepalive (min max_keepalive keepalive) in
  packet_of (Client Connect) 0 (protocol ^ String.make 1 (Char.chr flags) ^ uint16 keepalive ^ id ^ credentials)

(* PUBLISH flags: DUP, then two QoS bits, then RETAIN. *)
let retain_flag = 0x01
let qos_shift = 1
let qos_bits = 0x03
let dup_flag = 0x08
let max_qos = 2

(* At QoS 0, the only QoS send_mqtt used: the flags are RETAIN alone and no
   packet id follows the topic. *)
let encode_publish ?(retain = false) ~topic payload =
  if not (Signal_mqtt_topic.is_name topic) then Error Bad_topic
  else
    let* name = mqtt_string topic in
    packet_of Publish (if retain then retain_flag else 0) (name ^ payload)

let zero_length = "\000"
let pingreq = first_byte (Client Pingreq) 0 ^ zero_length
let disconnect = first_byte (Client Disconnect) 0 ^ zero_length

type connack_error =
  | Not_connack
  | Connack_flags of int
  | Reserved_ack_flags of int
  | Connection_refused of int
  | Session_present

(* The type byte and the length byte, then the acknowledge flags and the
   return code. Only the low bit of the acknowledge flags, Session
   Present, has a meaning (3.2.2.1). CONNECT asked for a clean session,
   so it must be 0 (MQTT-3.2.2-1). *)
let connack_header = 2
let connack_remaining = 2
let connack_length = connack_header + connack_remaining
let reserved_ack_bits = 0xFE
let session_present_bit = 0x01

let read_connack raw offset : (unit, connack_error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  let available = String.length raw - offset in
  if available < connack_header then Short connack_header
  else begin
    let first = Char.code raw.[offset] in
    if first lsr type_shift <> packet_type_code (Reply Connack) || Char.code raw.[offset + 1] <> connack_remaining then
      Refused Not_connack
    else if first land flag_bits <> 0 then Refused (Connack_flags (first land flag_bits))
    else if available < connack_length then Short connack_length
    else begin
      let ack_flags = Char.code raw.[offset + connack_header] and code = Char.code raw.[offset + connack_header + 1] in
      if ack_flags land reserved_ack_bits <> 0 then Refused (Reserved_ack_flags ack_flags)
      else if code <> 0 then Refused (Connection_refused code)
      else if ack_flags land session_present_bit <> 0 then Refused Session_present
      else Read ((), offset + connack_length)
    end
  end

type suback_error = Suback_packet_id of int | Subscription_refused | Bad_return_code | Granted_above_request of int

let refused_code = '\x80'
let is_return_code code = Char.equal code refused_code || Char.code code <= max_qos

(* The packet id, then a return code for each filter. *)
let check_suback ~packet_id codes =
  if packet_id <> subscribe_packet_id then Error (Suback_packet_id packet_id)
  else if String.contains codes refused_code then Error Subscription_refused
  else if not (String.for_all is_return_code codes) then Error Bad_return_code
  else
    match Seq.find (fun code -> not (Char.equal code requested_qos)) (String.to_seq codes) with
    | Some granted -> Error (Granted_above_request (Char.code granted))
    | None -> Ok ()

type payload = Json of Yojson.Safe.t | Text of string | Binary of string
type publish = { topic : string; retain : bool; payload : payload; bytes : int }
type publish_error = Truncated_topic_length | Truncated_topic | Topic_not_utf8 | Bad_topic_name | Bad_qos | Dup_at_qos_0

type received = Publish_received of publish | Reply_received of reply

type receive_error =
  | Reserved_type of reserved
  | Client_type of client_packet
  | Bad_flags of reply * int
  | Bad_length of reply * int
  | Bad_publish of publish_error
  | Qos_above_granted of int
  | Bad_suback of suback_error

let read_payload raw =
  if not (String.is_valid_utf_8 raw) then Binary raw
  else begin
    let text = Signal_text.strip raw in
    match Signal_json.of_string text with Ok data -> Json data | Error _ -> Text text
  end

(* mqtt_decode_publish, up to the QoS: the subscription asked for QoS 0,
   so a publish above it ends the connection before its packet id is read. *)
let read_publish packet =
  let body = packet.body in
  let length = String.length body in
  if length < uint16_length then Error (Bad_publish Truncated_topic_length)
  else begin
    let topic_end = uint16_length + String.get_uint16_be body 0 in
    if topic_end > length then Error (Bad_publish Truncated_topic)
    else begin
      let topic = String.sub body uint16_length (topic_end - uint16_length) in
      let qos = (packet.flags lsr qos_shift) land qos_bits in
      if not (String.is_valid_utf_8 topic) then Error (Bad_publish Topic_not_utf8)
      else if not (Signal_mqtt_topic.is_name topic) then Error (Bad_publish Bad_topic_name)
      else if qos > max_qos then Error (Bad_publish Bad_qos)
      else if qos > 0 then Error (Qos_above_granted qos)
      else if packet.flags land dup_flag <> 0 then Error (Bad_publish Dup_at_qos_0)
      else
        Ok
          { topic;
            retain = packet.flags land retain_flag <> 0;
            payload = read_payload (String.sub body topic_end (length - topic_end));
            bytes = length - topic_end }
    end
  end

(* A publish here is at QoS 0 without DUP, so its packet id is absent. *)
let fields publish =
  [ ("topic", `String publish.topic);
    ("qos", `Int 0);
    ("retain", `Bool publish.retain);
    ("dup", `Bool false);
    ("bytes", `Int publish.bytes) ]
  @
  match publish.payload with
  | Json data -> [ ("format", `String "json"); ("data", data) ]
  | Text text -> [ ("format", `String "text"); ("text", `String text) ]
  | Binary raw -> [ ("format", `String "binary"); ("hex", `String (Signal_text.hex raw)) ]

(* The fixed header each packet a broker sends must carry. PUBREL's flags
   are 0010 and the others' 0000 (2.2.2); PUBLISH's are its DUP, QoS and
   RETAIN. PUBACK, PUBREC, PUBREL, PUBCOMP and UNSUBACK hold a packet id
   and CONNACK two bytes; SUBACK a packet id and a code a filter;
   PINGRESP nothing. *)
let pubrel_flags = 0x02
let ack_length = uint16_length
let pingresp_length = 0

let reply_flags = function
  | Pubrel -> pubrel_flags
  | Connack | Puback | Pubrec | Pubcomp | Suback | Unsuback | Pingresp -> 0

let reply_length subscription = function
  | Connack | Puback | Pubrec | Pubrel | Pubcomp | Unsuback -> ack_length
  | Suback -> uint16_length + List.length subscription.filters
  | Pingresp -> pingresp_length

let check_header subscription packet reply =
  let length = String.length packet.body in
  if packet.flags <> reply_flags reply then Error (Bad_flags (reply, packet.flags))
  else if length <> reply_length subscription reply then Error (Bad_length (reply, length))
  else Ok ()

let receive subscription packet =
  match packet.packet_type with
  | Reserved reserved -> Error (Reserved_type reserved)
  | Client client -> Error (Client_type client)
  | Publish -> Result.map (fun publish -> Publish_received publish) (read_publish packet)
  | Reply reply -> (
    let* () = check_header subscription packet reply in
    match reply with
    | Suback ->
      (* check_header held the body to a packet id and a code a filter. *)
      let body = packet.body in
      let codes = String.sub body uint16_length (String.length body - uint16_length) in
      Result.map_error (fun error -> Bad_suback error) (check_suback ~packet_id:(String.get_uint16_be body 0) codes)
      |> Result.map (fun () -> Reply_received Suback)
    | Connack | Puback | Pubrec | Pubrel | Pubcomp | Unsuback | Pingresp -> Ok (Reply_received reply))

let signal ~broker subscription publish =
  if List.exists (fun filter -> Signal_mqtt_topic.matches filter publish.topic) subscription.filters then
    Some (Signal_kind.Mqtt, ("broker", `String broker) :: fields publish)
  else None
