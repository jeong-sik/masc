(** MQTT 3.1.1 as the signal-triggers bridge spoke it: the codec of
    [detectors.py] ([mqtt_encode_*], [mqtt_decode_remaining_length],
    [mqtt_decode_publish], [validate_mqtt_topic_filter],
    [mqtt_topic_matches]) and the packet decisions [run_mqtt_subscriber]
    and [send_mqtt] of [bridge.py] made. The connection, its keepalive
    timers, its reconnects and the rate limiter stay with the caller. *)

(** {1 Fixed header} *)

val max_remaining_length : int
(** 268,435,455: the most four length bytes hold. *)

val encode_remaining_length : int -> string option
(** [mqtt_encode_remaining_length]: seven bits a byte, low first, the top
    bit set while more follow. [None] below 0 or past
    {!max_remaining_length}. *)

val max_packet_length : int
(** 262,144: the subscriber's limit on one packet's remaining length (the
    default [max_length] of [mqtt_decode_remaining_length]). *)

type length_error =
  | Packet_too_long  (** Past {!max_packet_length}, known as soon as the bytes read say so. *)
  | Malformed_length  (** A fourth length byte with its top bit set. *)

val decode_remaining_length : string -> int -> (int, length_error) Signal_read.t
(** [mqtt_decode_remaining_length(read_exact)] as the subscriber called
    it, on the bytes from the offset. *)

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

val packet_type_code : packet_type -> int
(** The first byte's high four bits: 0 for {!Reserved_0} to 15 for
    {!Reserved_15}. *)

(* Only {!read_packet} makes a packet: flags are 0 to 15 and the body is
   at most {!max_packet_length} bytes. *)
type packet = private { packet_type : packet_type; flags : int  (** The first byte's low four bits. *); body : string }

val read_packet : string -> int -> (packet, length_error) Signal_read.t
(** One packet from the offset: the first byte, the remaining length, then
    that many body bytes, as the subscriber read them. A packet never
    needs more than {!max_packet_length} and 5 bytes.

    The subscriber took a stream that ended before the first byte as the
    broker closing: it sent {!disconnect} and reconnected. A stream that
    ended later, inside a packet, was an error: it reconnected without
    {!disconnect}. [Short 1] is the first case. *)

(** {1 Topics} *)

type topic_filter
(** A filter split into its levels: a name, [+] or a last [#]. *)

type filter_error =
  | Empty_or_nul  (** Empty, or holds a NUL. *)
  | Bad_hash  (** A [#] that is not a whole last level. *)
  | Bad_plus  (** A [+] that is not a whole level. *)
  | Filter_not_utf8
  | Filter_too_long  (** Past 65,535 bytes. *)

val topic_filter : string -> (topic_filter, filter_error) result
(** [validate_mqtt_topic_filter]: levels split at [/], each checked in
    order for [#] then [+]; then the text must be UTF-8 and at most
    65,535 bytes, which Python found only when it encoded SUBSCRIBE. *)

val filter_text : topic_filter -> string

val topic_matches : topic_filter -> string -> bool
(** [mqtt_topic_matches]: a topic name (not empty, without NUL, [+] or
    [#]) matches when each level equals the filter's, [+] standing for
    one level and [#] for the rest, the parent level included. A filter
    that starts with [#] or [+] matches no topic that starts with [$]. *)

type subscription
(** The filters one subscriber asks for, at least one, and the SUBSCRIBE
    that asks for them. *)

val subscription : topic_filter -> topic_filter list -> subscription option
(** [None] when the SUBSCRIBE would pass {!max_remaining_length}, where
    Python's encoder raised. *)

val filters : subscription -> topic_filter list

val subscribe_packet_id : int
(** 1: the packet id of the subscriber's one SUBSCRIBE. *)

val encode_subscribe : subscription -> string
(** [mqtt_encode_subscribe(1, topics, qos=0)], as the subscriber sent it:
    each filter asks for QoS 0. Python's [qos=1] had no caller. *)

(** {1 Packets the client sends} *)

type encode_error =
  | Not_utf8  (** A string that is not UTF-8. *)
  | String_too_long  (** A string past 65,535 bytes. *)
  | Holds_nul  (** A string other than the password with U+0000 (MQTT-1.5.3-2). *)
  | Body_too_long  (** Past {!max_remaining_length}. *)
  | Bad_topic  (** A publish topic that is empty or holds NUL, [+] or [#]. *)

val subscriber_client_id : string -> string option
(** [masc-sig-] and the hex of five random bytes: the ten random hex
    digits [uuid4().hex[:10]] gave [run_mqtt_subscriber]. [None] unless
    exactly five bytes. *)

val publisher_client_id : string -> string option
(** [masc-pub-] and the hex of four random bytes, as [send_mqtt] made it
    from [uuid4().hex[:8]]. [None] unless exactly four bytes. *)

type login =
  | Anonymous
  | User of string
  | User_and_password of string * string
      (** A password without a user name, which Python refused, has no
          form here. *)

val encode_connect : client_id:string -> keepalive:int -> login -> (string, encode_error) result
(** [mqtt_encode_connect]: protocol [MQTT] level 4, clean session, the
    keepalive clamped to 5 to 65,535 seconds, then the client id, the user
    name and the password. Strings are checked in that order: UTF-8, then
    the length, then U+0000. The password is binary data in MQTT
    (3.1.3.5), so it may hold U+0000.

    Differs from Python on purpose: a client id or user name with U+0000
    is refused. Python wrote the NUL, which a broker must refuse. *)

type packet_id = private int
(** 1 to 65,535. *)

val packet_id : int -> packet_id option

val encode_publish : ?retain:bool -> ?packet_id:packet_id -> topic:string -> string -> (string, encode_error) result
(** [mqtt_encode_publish]: QoS 1 with the packet id when one is given,
    QoS 0 without. The topic is checked before it is encoded. QoS 2,
    which Python refused, has no form here. *)

val pingreq : string
val disconnect : string

(** {1 Packets the broker sends} *)

type connack_error =
  | Not_connack  (** The first byte is not CONNACK's, or the length is not 2. *)
  | Connack_flags of int  (** The first byte's low four bits are not 0 (2.2.2). *)
  | Reserved_ack_flags of int  (** An acknowledge flag other than Session Present (3.2.2.1). *)
  | Connection_refused of int  (** The return code. *)

val read_connack : string -> int -> (unit, connack_error) Signal_read.t
(** The four bytes [run_mqtt_subscriber] and [send_mqtt] read after
    CONNECT: the header checked once two bytes are there, then the
    acknowledge flags and the return code.

    Differs from Python on purpose: Python did not look at the first
    byte's flags or the acknowledge flags. *)

type suback_error =
  | Not_suback of packet_type
  | Suback_flags of int
  | Suback_length of int  (** The body's length, not two bytes and one per filter. *)
  | Suback_packet_id of int  (** Not {!subscribe_packet_id}. *)
  | Subscription_refused  (** A return code [0x80]. *)
  | Bad_return_code  (** A return code other than 0, 1, 2 and [0x80]. *)
  | Granted_above_request of int  (** QoS 1 or 2 granted to a filter that asked for 0 (3.8.4). *)

val check_suback : subscription -> packet -> (unit, suback_error) result
(** The subscriber's checks of a SUBACK, in its order. Every code is
    looked at for [0x80] before any for the others.

    Differs from Python on purpose: a grant of QoS 1 or 2 is refused.
    Python took it. *)

type payload = Json of Yojson.Safe.t | Text of string  (** Stripped. *) | Binary of string

type delivery = At_most_once | At_least_once of packet_id | Exactly_once of packet_id

(* Only {!decode_publish} makes one. *)
type publish = private {
  topic : string;
  delivery : delivery;
  retain : bool;
  dup : bool;
  payload : payload;
  bytes : int;  (** The payload's length before it was read. *)
}

type publish_error =
  | Not_publish of packet_type
  | Truncated_topic_length
  | Truncated_topic
  | Topic_not_utf8
  | Bad_topic_name  (** Empty, or holds NUL, [+] or [#]. *)
  | Bad_qos  (** QoS bits [11]. *)
  | Dup_at_qos_0  (** The DUP flag on a QoS 0 publish (MQTT-3.3.1-2). *)
  | Truncated_packet_id
  | Zero_packet_id

val decode_publish : packet -> (publish, publish_error) result
(** [mqtt_decode_publish(flags, body)] on a PUBLISH packet's flags and
    body. The payload is read as {!Json} when it is UTF-8 and
    {!Signal_json.of_string} reads it once whitespace is stripped
    ({!Signal_text.strip}), {!Text} when it is UTF-8 otherwise, and
    {!Binary} when it is not.

    Differs from Python on purpose: [1e400] or a [\u] escape that leaves
    a surrogate unpaired is {!Text}, where Python made [json] of it and
    the delivery then failed; and DUP at QoS 0 is refused. *)

val fields : publish -> (string * Yojson.Safe.t) list
(** The dict [mqtt_decode_publish] returned: [topic], [qos], [retain],
    [dup], [bytes], [packet_id] when QoS is above 0, then [format]
    ([json], [text] or [binary]) and [data], [text] or [hex]. *)

type received =
  | Publish_received of publish  (** At QoS 0. {!signal} says whether it makes a signal. *)
  | Suback_received  (** Checked against the subscription. *)
  | Pingresp_received
  | Ignored of packet_type
      (** CONNACK, PUBACK, PUBREC, PUBREL, PUBCOMP or UNSUBACK: answers to
          packets the subscriber never sent, ignored as Python did. *)

type receive_error =
  | Reserved_type of packet_type  (** Type 0 or 15. *)
  | Client_type of packet_type  (** CONNECT, SUBSCRIBE, UNSUBSCRIBE, PINGREQ or DISCONNECT: a client sends them. *)
  | Bad_publish of publish_error
  | Qos_above_granted of int
      (** A QoS 1 or 2 publish: the subscription asked for QoS 0, so the
          broker may send only that (3.8.4). *)
  | Bad_suback of suback_error

val receive : subscription -> packet -> (received, receive_error) result
(** What the subscriber made of a packet after CONNACK. On an error it
    reconnects without {!disconnect}.

    Differs from Python on purpose: Python ignored the types
    {!Reserved_type} and {!Client_type} name, sent PUBACK for a QoS 1
    publish and nothing for QoS 2 (the broker would send it again), and
    made a signal of both. Here any publish above QoS 0 ends the
    connection, so no PUBACK is ever sent. *)

val signal : broker:string -> subscription -> publish -> (Signal_kind.t * (string * Yojson.Safe.t) list) option
(** The [mqtt] signal for a publish, without [trigger_kind] and
    [observed_at]: [broker] (the [--mqtt-broker] text, as given) then
    {!fields}. [None] when no filter matches the topic. The rate limiter
    comes after. *)
