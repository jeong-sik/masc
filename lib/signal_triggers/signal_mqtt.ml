let ( let* ) = Result.bind
let max_remaining_length = 268_435_455
let max_packet_length = 262_144
let max_length_bytes = 4
let digit_base = 128
let more_bit = 0x80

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
      let value = value + ((byte land 0x7F) * multiplier) in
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

(* Indexed by the first byte's high four bits. *)
let packet_types =
  [| Reserved_0; Connect; Connack; Publish; Puback; Pubrec; Pubrel; Pubcomp; Subscribe; Suback; Unsubscribe; Unsuback;
     Pingreq; Pingresp; Disconnect; Reserved_15 |]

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
          ( { packet_type = packet_types.(first lsr 4); flags = first land 0x0F; body = String.sub raw start length },
            start + length )
      end

type topic_filter = string
type filter_error = Empty_or_nul | Bad_hash | Bad_plus

let level_separator = '/'

(* The first wildcard misuse, level by level: [#] is checked before [+]. *)
let wildcard_error filter =
  let levels = String.split_on_char level_separator filter in
  let last = List.length levels - 1 in
  let rec go index = function
    | [] -> None
    | level :: rest ->
      if String.contains level '#' && ((not (String.equal level "#")) || index <> last) then Some Bad_hash
      else if String.contains level '+' && not (String.equal level "+") then Some Bad_plus
      else go (index + 1) rest in
  go 0 levels

let topic_filter text =
  if String.length text = 0 || String.contains text '\000' then Error Empty_or_nul
  else match wildcard_error text with Some error -> Error error | None -> Ok text

let is_topic_name topic =
  String.length topic > 0 && not (String.contains topic '\000' || String.contains topic '+' || String.contains topic '#')

let topic_matches filter topic =
  let rec go patterns levels =
    match (patterns, levels) with
    | "#" :: _, (_ :: _ | []) -> true
    | _ :: _, [] -> false
    | pattern :: patterns, level :: levels -> (String.equal pattern "+" || String.equal pattern level) && go patterns levels
    | [], rest -> List.is_empty rest in
  is_topic_name topic
  && (not (String.starts_with ~prefix:"$" topic && (Char.equal filter.[0] '#' || Char.equal filter.[0] '+')))
  && go (String.split_on_char level_separator filter) (String.split_on_char level_separator topic)

type subscription = topic_filter list

let subscription first rest = first :: rest
let filters subscription = subscription

type encode_error = Not_utf8 | String_too_long | Body_too_long | Bad_topic

let max_string = 0xFFFF

let uint16 value =
  let bytes = Bytes.create 2 in
  Bytes.set_uint16_be bytes 0 (value land 0xFFFF);
  Bytes.to_string bytes

(* _mqtt_str *)
let mqtt_string text =
  if not (String.is_valid_utf_8 text) then Error Not_utf8
  else if String.length text > max_string then Error String_too_long
  else Ok (uint16 (String.length text) ^ text)

let packet_of first body =
  match encode_remaining_length (String.length body) with
  | None -> Error Body_too_long
  | Some length -> Ok (String.make 1 (Char.chr first) ^ length ^ body)

let random_id prefix size random = if String.length random = size then Some (prefix ^ Signal_text.hex random) else None
let subscriber_client_id = random_id "masc-sig-" 5
let publisher_client_id = random_id "masc-pub-" 4

type login = Anonymous | User of string | User_and_password of string * string

(* The first byte's high four bits for the packets the client sends. *)
let connect_code = 1
let publish_code = 3
let puback_code = 4
let subscribe_code = 8
let pingreq_code = 12
let disconnect_code = 14
let first_byte code flags = (code lsl 4) lor flags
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
      let* password = mqtt_string password in
      Ok (clean_session lor user_flag lor password_flag, user ^ password) in
  let keepalive = max min_keepalive (min max_keepalive keepalive) in
  packet_of (first_byte connect_code 0) (protocol ^ String.make 1 (Char.chr flags) ^ uint16 keepalive ^ id ^ credentials)

let subscribe_packet_id = 1
let subscribe_flags = 0x02
let qos_0 = "\000"

let encode_subscribe subscription =
  let rec topics encoded = function
    | [] -> Ok (List.rev encoded)
    | filter :: rest ->
      let* topic = mqtt_string filter in
      topics ((topic ^ qos_0) :: encoded) rest in
  let* encoded = topics [] subscription in
  packet_of (first_byte subscribe_code subscribe_flags) (String.concat "" (uint16 subscribe_packet_id :: encoded))

type packet_id = int

let packet_id value = if value >= 1 && value <= 0xFFFF then Some value else None

let encode_publish ?(retain = false) ?packet_id ~topic payload =
  if not (is_topic_name topic) then Error Bad_topic
  else
    let* name = mqtt_string topic in
    let qos, id = match packet_id with None -> (0, "") | Some id -> (1, uint16 id) in
    packet_of (first_byte publish_code ((qos lsl 1) lor if retain then 1 else 0)) (name ^ id ^ payload)

let encode_puback id = String.make 1 (Char.chr (first_byte puback_code 0)) ^ "\002" ^ uint16 id
let pingreq = String.make 1 (Char.chr (first_byte pingreq_code 0)) ^ "\000"
let disconnect = String.make 1 (Char.chr (first_byte disconnect_code 0)) ^ "\000"

type connack_error = Not_connack | Connection_refused of int

let connack_code = 2
let connack_length = 4

let read_connack raw offset : (unit, connack_error) Signal_read.t =
  Signal_read.from raw offset @@ fun () ->
  let available = String.length raw - offset in
  if available < 2 then Short 2
  else if Char.code raw.[offset] lsr 4 <> connack_code || Char.code raw.[offset + 1] <> 2 then Refused Not_connack
  else if available < connack_length then Short connack_length
  else begin
    let code = Char.code raw.[offset + 3] in
    if code <> 0 then Refused (Connection_refused code) else Read ((), offset + connack_length)
  end

type suback_error =
  | Suback_flags of int
  | Suback_length of int
  | Suback_packet_id of int
  | Subscription_refused
  | Bad_return_code

let refused_code = '\x80'
let is_granted = function '\000' | '\001' | '\002' -> true | _ -> false

let check_suback subscription packet =
  let length = String.length packet.body in
  if packet.flags <> 0 then Error (Suback_flags packet.flags)
  else if length <> 2 + List.length subscription then Error (Suback_length length)
  else begin
    let id = String.get_uint16_be packet.body 0 and codes = String.sub packet.body 2 (length - 2) in
    if id <> subscribe_packet_id then Error (Suback_packet_id id)
    else if String.contains codes refused_code then Error Subscription_refused
    else if not (String.for_all is_granted codes) then Error Bad_return_code
    else Ok ()
  end

type payload = Json of Yojson.Safe.t | Text of string | Binary of string
type delivery = At_most_once | At_least_once of packet_id | Exactly_once of packet_id

type publish = { topic : string; delivery : delivery; retain : bool; dup : bool; payload : payload; bytes : int }

type publish_error =
  | Truncated_topic_length
  | Truncated_topic
  | Topic_not_utf8
  | Bad_topic_name
  | Bad_qos
  | Truncated_packet_id
  | Zero_packet_id

let retain_flag = 0x01
let dup_flag = 0x08

let read_payload raw =
  if not (String.is_valid_utf_8 raw) then Binary raw
  else begin
    let text = Signal_text.strip raw in
    match Signal_json.of_string text with Ok data -> Json data | Error _ -> Text text
  end

let decode_publish packet =
  let body = packet.body in
  let length = String.length body in
  if length < 2 then Error Truncated_topic_length
  else begin
    let topic_end = 2 + String.get_uint16_be body 0 in
    if topic_end > length then Error Truncated_topic
    else begin
      let topic = String.sub body 2 (topic_end - 2) in
      let qos = (packet.flags lsr 1) land 0x03 in
      let* delivery, start =
        if not (String.is_valid_utf_8 topic) then Error Topic_not_utf8
        else if not (is_topic_name topic) then Error Bad_topic_name
        else if qos = 0 then Ok (At_most_once, topic_end)
        else if qos > 2 then Error Bad_qos
        else if topic_end + 2 > length then Error Truncated_packet_id
        else begin
          let id = String.get_uint16_be body topic_end in
          if id = 0 then Error Zero_packet_id
          else Ok ((if qos = 1 then At_least_once id else Exactly_once id), topic_end + 2)
        end in
      Ok
        { topic;
          delivery;
          retain = packet.flags land retain_flag <> 0;
          dup = packet.flags land dup_flag <> 0;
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

let puback publish =
  match publish.delivery with At_least_once id -> Some (encode_puback id) | At_most_once | Exactly_once _ -> None

let signal ~broker subscription publish =
  if List.exists (fun filter -> topic_matches filter publish.topic) subscription then
    Some (Signal_kind.Mqtt, ("broker", `String broker) :: fields publish)
  else None
