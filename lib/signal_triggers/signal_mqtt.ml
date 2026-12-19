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

let decode_remaining_length raw offset : (int, length_error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  let rec go index value multiplier : (int, length_error) Signal_read.t =
    if index = max_length_bytes then Refused Malformed_length
    else if offset + index >= String.length raw then Short (index + 1)
    else begin
      let byte = Char.code raw.[offset + index] in
      let value = value + ((byte land digit_bits) * multiplier) in
      if value > max_packet_length then Refused Packet_too_long
      else if byte land more_bit = 0 then Read (value, offset + index + 1)
      else go (index + 1) value (multiplier * digit_base)
    end in
  go 0 0 1

type packet_type =
  | Reserved_0
  | Connect
  | Connack
  | Publish
  | Puback
  | Pubrec
  | Pubrel
  | Pubcomp
  | Subscribe
  | Suback
  | Unsubscribe
  | Unsuback
  | Pingreq
  | Pingresp
  | Disconnect
  | Reserved_15

let packet_type_code = function
  | Reserved_0 -> 0
  | Connect -> 1
  | Connack -> 2
  | Publish -> 3
  | Puback -> 4
  | Pubrec -> 5
  | Pubrel -> 6
  | Pubcomp -> 7
  | Subscribe -> 8
  | Suback -> 9
  | Unsubscribe -> 10
  | Unsuback -> 11
  | Pingreq -> 12
  | Pingresp -> 13
  | Disconnect -> 14
  | Reserved_15 -> 15

(* Indexed by the first byte's high four bits. *)
let packet_types =
  [| Reserved_0; Connect; Connack; Publish; Puback; Pubrec; Pubrel; Pubcomp; Subscribe; Suback; Unsubscribe; Unsuback;
     Pingreq; Pingresp; Disconnect; Reserved_15 |]

(* The first byte: the packet type in the high four bits, flags in the low. *)
let type_shift = 4
let flag_bits = 0x0F
let first_byte packet_type flags = String.make 1 (Char.chr ((packet_type_code packet_type lsl type_shift) lor flags))
let is_type expected packet_type = packet_type_code packet_type = packet_type_code expected

type packet = { packet_type : packet_type; flags : int; body : string }

let read_packet raw offset : (packet, length_error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  if String.length raw - offset < 1 then Short 1
  else
    match decode_remaining_length raw (offset + 1) with
    | Short need -> Short (1 + need)
    | Refused error -> Refused error
    | Bad_offset at -> Bad_offset at
    | Read (length, start) ->
      if String.length raw < start + length then Short (start + length - offset)
      else begin
        let first = Char.code raw.[offset] in
        Read
          ( { packet_type = packet_types.(first lsr type_shift); flags = first land flag_bits; body = String.sub raw start length },
            start + length )
      end

(* Strings: a 2-byte length, then the bytes. *)
let max_string = 0xFFFF
let uint16_length = 2

let uint16 value =
  let bytes = Bytes.create uint16_length in
  Bytes.set_uint16_be bytes 0 value;
  Bytes.to_string bytes

type level = Exact of string | Plus | Hash
type topic_filter = { text : string; levels : level list }
type filter_error = Empty_or_nul | Bad_hash | Bad_plus | Filter_not_utf8 | Filter_too_long

let level_separator = '/'

(* Level by level, [#] checked before [+], as validate_mqtt_topic_filter. *)
let levels_of text =
  let words = String.split_on_char level_separator text in
  let last = List.length words - 1 in
  let rec go index levels = function
    | [] -> Ok (List.rev levels)
    | word :: rest ->
      if String.contains word '#' then
        if String.equal word "#" && index = last then go (index + 1) (Hash :: levels) rest else Error Bad_hash
      else if String.contains word '+' then
        if String.equal word "+" then go (index + 1) (Plus :: levels) rest else Error Bad_plus
      else go (index + 1) (Exact word :: levels) rest in
  go 0 [] words

let topic_filter text =
  if String.length text = 0 || String.contains text '\000' then Error Empty_or_nul
  else
    let* levels = levels_of text in
    if not (String.is_valid_utf_8 text) then Error Filter_not_utf8
    else if String.length text > max_string then Error Filter_too_long
    else Ok { text; levels }

let filter_text filter = filter.text

let is_topic_name topic =
  String.length topic > 0 && not (String.contains topic '\000' || String.contains topic '+' || String.contains topic '#')

let starts_with_wildcard filter = match filter.levels with (Plus | Hash) :: _ -> true | Exact _ :: _ | [] -> false

let topic_matches filter topic =
  let rec go levels words =
    match (levels, words) with
    | Hash :: _, (_ :: _ | []) -> true
    | (Plus | Exact _) :: _, [] -> false
    | Plus :: levels, _ :: words -> go levels words
    | Exact level :: levels, word :: words -> String.equal level word && go levels words
    | [], rest -> List.is_empty rest in
  is_topic_name topic
  && (not (String.starts_with ~prefix:"$" topic && starts_with_wildcard filter))
  && go filter.levels (String.split_on_char level_separator topic)

(* The SUBSCRIBE is made with the subscription, so a subscription is one
   the broker can be sent. *)
type subscription = { filters : topic_filter list; subscribe : string }

let subscribe_packet_id = 1
let subscribe_flags = 0x02
let qos_0 = "\000"

let subscription first rest =
  let filters = first :: rest in
  let body =
    String.concat "" (uint16 subscribe_packet_id :: List.map (fun f -> uint16 (String.length f.text) ^ f.text ^ qos_0) filters) in
  Option.map (fun length -> { filters; subscribe = first_byte Subscribe subscribe_flags ^ length ^ body })
    (encode_remaining_length (String.length body))

let filters subscription = subscription.filters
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
  if String.contains text '\000' then Error Holds_nul else Ok encoded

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
  packet_of Connect 0 (protocol ^ String.make 1 (Char.chr flags) ^ uint16 keepalive ^ id ^ credentials)

type packet_id = int

let max_packet_id = 0xFFFF
let packet_id value = if value >= 1 && value <= max_packet_id then Some value else None

(* PUBLISH flags: DUP, then two QoS bits, then RETAIN. *)
let retain_flag = 0x01
let qos_shift = 1
let qos_bits = 0x03
let dup_flag = 0x08

let encode_publish ?(retain = false) ?packet_id ~topic payload =
  if not (is_topic_name topic) then Error Bad_topic
  else
    let* name = mqtt_string topic in
    let qos, id = match packet_id with None -> (0, "") | Some id -> (1, uint16 id) in
    packet_of Publish ((qos lsl qos_shift) lor if retain then retain_flag else 0) (name ^ id ^ payload)

let zero_length = "\000"
let pingreq = first_byte Pingreq 0 ^ zero_length
let disconnect = first_byte Disconnect 0 ^ zero_length

type connack_error = Not_connack | Connack_flags of int | Reserved_ack_flags of int | Connection_refused of int

(* The type byte and the length byte, then the acknowledge flags and the
   return code. Only the low bit of the acknowledge flags, Session
   Present, has a meaning (3.2.2.1). *)
let connack_header = 2
let connack_remaining = 2
let connack_length = connack_header + connack_remaining
let reserved_ack_bits = 0xFE

let read_connack raw offset : (unit, connack_error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  let available = String.length raw - offset in
  if available < connack_header then Short connack_header
  else begin
    let first = Char.code raw.[offset] in
    if not (is_type Connack packet_types.(first lsr type_shift)) || Char.code raw.[offset + 1] <> connack_remaining then
      Refused Not_connack
    else if first land flag_bits <> 0 then Refused (Connack_flags (first land flag_bits))
    else if available < connack_length then Short connack_length
    else begin
      let ack_flags = Char.code raw.[offset + connack_header] and code = Char.code raw.[offset + connack_header + 1] in
      if ack_flags land reserved_ack_bits <> 0 then Refused (Reserved_ack_flags ack_flags)
      else if code <> 0 then Refused (Connection_refused code)
      else Read ((), offset + connack_length)
    end
  end

type suback_error =
  | Not_suback of packet_type
  | Suback_flags of int
  | Suback_length of int
  | Suback_packet_id of int
  | Subscription_refused
  | Bad_return_code
  | Granted_above_request of int

let refused_code = '\x80'
let is_return_code = function '\000' | '\001' | '\002' | '\x80' -> true | _ -> false

(* Each filter asked for QoS 0: a broker may grant less, never more (3.8.4). *)
let requested_qos = '\000'

let check_suback subscription packet =
  let length = String.length packet.body in
  if not (is_type Suback packet.packet_type) then Error (Not_suback packet.packet_type)
  else if packet.flags <> 0 then Error (Suback_flags packet.flags)
  else if length <> uint16_length + List.length subscription.filters then Error (Suback_length length)
  else begin
    let id = String.get_uint16_be packet.body 0 and codes = String.sub packet.body uint16_length (length - uint16_length) in
    if id <> subscribe_packet_id then Error (Suback_packet_id id)
    else if String.contains codes refused_code then Error Subscription_refused
    else if not (String.for_all is_return_code codes) then Error Bad_return_code
    else
      match Seq.find (fun code -> not (Char.equal code requested_qos)) (String.to_seq codes) with
      | Some granted -> Error (Granted_above_request (Char.code granted))
      | None -> Ok ()
  end

type payload = Json of Yojson.Safe.t | Text of string | Binary of string
type delivery = At_most_once | At_least_once of packet_id | Exactly_once of packet_id

type publish = { topic : string; delivery : delivery; retain : bool; dup : bool; payload : payload; bytes : int }

type publish_error =
  | Not_publish of packet_type
  | Truncated_topic_length
  | Truncated_topic
  | Topic_not_utf8
  | Bad_topic_name
  | Bad_qos
  | Dup_at_qos_0
  | Truncated_packet_id
  | Zero_packet_id

let read_payload raw =
  if not (String.is_valid_utf_8 raw) then Binary raw
  else begin
    let text = Signal_text.strip raw in
    match Signal_json.of_string text with Ok data -> Json data | Error _ -> Text text
  end

let decode_publish packet =
  let body = packet.body in
  let length = String.length body in
  if not (is_type Publish packet.packet_type) then Error (Not_publish packet.packet_type)
  else if length < uint16_length then Error Truncated_topic_length
  else begin
    let topic_end = uint16_length + String.get_uint16_be body 0 in
    if topic_end > length then Error Truncated_topic
    else begin
      let topic = String.sub body uint16_length (topic_end - uint16_length) in
      let qos = (packet.flags lsr qos_shift) land qos_bits in
      let dup = packet.flags land dup_flag <> 0 in
      let* delivery, start =
        if not (String.is_valid_utf_8 topic) then Error Topic_not_utf8
        else if not (is_topic_name topic) then Error Bad_topic_name
        else if qos = 0 then if dup then Error Dup_at_qos_0 else Ok (At_most_once, topic_end)
        else if qos > 2 then Error Bad_qos
        else if topic_end + uint16_length > length then Error Truncated_packet_id
        else begin
          let id = String.get_uint16_be body topic_end in
          if id = 0 then Error Zero_packet_id
          else Ok ((if qos = 1 then At_least_once id else Exactly_once id), topic_end + uint16_length)
        end in
      Ok
        { topic;
          delivery;
          retain = packet.flags land retain_flag <> 0;
          dup;
          payload = read_payload (String.sub body start (length - start));
          bytes = length - start }
    end
  end

let fields publish =
  let qos, id =
    match publish.delivery with
    | At_most_once -> (0, [])
    | At_least_once id -> (1, [ ("packet_id", `Int id) ])
    | Exactly_once id -> (2, [ ("packet_id", `Int id) ]) in
  [ ("topic", `String publish.topic);
    ("qos", `Int qos);
    ("retain", `Bool publish.retain);
    ("dup", `Bool publish.dup);
    ("bytes", `Int publish.bytes) ]
  @ id
  @
  match publish.payload with
  | Json data -> [ ("format", `String "json"); ("data", data) ]
  | Text text -> [ ("format", `String "text"); ("text", `String text) ]
  | Binary raw -> [ ("format", `String "binary"); ("hex", `String (Signal_text.hex raw)) ]

type received = Publish_received of publish | Suback_received | Pingresp_received | Ignored of packet_type

type receive_error =
  | Reserved_type of packet_type
  | Client_type of packet_type
  | Bad_publish of publish_error
  | Qos_above_granted of int
  | Bad_suback of suback_error

let receive subscription packet =
  match packet.packet_type with
  | Reserved_0 | Reserved_15 -> Error (Reserved_type packet.packet_type)
  | Connect | Subscribe | Unsubscribe | Pingreq | Disconnect -> Error (Client_type packet.packet_type)
  | Publish -> (
    match decode_publish packet with
    | Error error -> Error (Bad_publish error)
    | Ok ({ delivery = At_most_once; _ } as publish) -> Ok (Publish_received publish)
    | Ok { delivery = At_least_once _; _ } -> Error (Qos_above_granted 1)
    | Ok { delivery = Exactly_once _; _ } -> Error (Qos_above_granted 2))
  | Suback -> ( match check_suback subscription packet with Ok () -> Ok Suback_received | Error error -> Error (Bad_suback error))
  | Pingresp -> Ok Pingresp_received
  | Connack | Puback | Pubrec | Pubrel | Pubcomp | Unsuback -> Ok (Ignored packet.packet_type)

let signal ~broker subscription publish =
  if List.exists (fun filter -> topic_matches filter publish.topic) subscription.filters then
    Some (Signal_kind.Mqtt, ("broker", `String broker) :: fields publish)
  else None
