(** MQTT 3.1.1 as the signal-triggers bridge spoke it: the codec of
    [detectors.py] ([mqtt_encode_*], [mqtt_decode_remaining_length],
    [mqtt_decode_publish]) and the packet decisions [run_mqtt_subscriber]
    and [send_mqtt] of [bridge.py] made. Topic filters are
    {!Signal_mqtt_topic}. The connection, its keepalive
    timers, its reconnects and the rate limiter stay with the caller. *)

(** {1 Fixed header} *)

val encode_remaining_length : int -> string option
(** [mqtt_encode_remaining_length]: seven bits a byte, low first, the top
    bit set while more follow. [None] below 0 or past 268,435,455, the
    most four length bytes hold. *)

type length_error =
  | Packet_too_long
      (** Past 262,144, the subscriber's limit on one packet's remaining
          length (the default [max_length] of
          [mqtt_decode_remaining_length]), known as soon as the bytes read
          say so. *)
  | Malformed_length  (** A fourth length byte with its top bit set. *)

val decode_remaining_length : string -> int -> (int, length_error) Signal_read.t
(** [mqtt_decode_remaining_length(read_exact)] as the subscriber called
    it, on the bytes from the offset. *)

type reserved = Reserved_0 | Reserved_15

(** Packets only a client sends. *)
type client_packet = Connect | Subscribe | Unsubscribe | Pingreq | Disconnect

(** Packets a broker sends, PUBLISH aside. *)
type reply = Connack | Puback | Pubrec | Pubrel | Pubcomp | Suback | Unsuback | Pingresp

type packet_type = Reserved of reserved | Client of client_packet | Publish | Reply of reply
(** The first byte's high four bits, 0 for {!Reserved_0} to 15 for
    {!Reserved_15}, grouped by who may send the packet. *)

(* Only {!read_packet} makes a packet: flags are 0 to 15 and the body is
   at most 262,144 bytes. *)
type packet = private { packet_type : packet_type; flags : int  (** The first byte's low four bits. *); body : string }

val read_packet : string -> int -> (packet, length_error) Signal_read.t
(** One packet from the offset: the first byte, the remaining length, then
    that many body bytes, as the subscriber read them. A packet never
    needs more than 262,144 and 5 bytes.

    The subscriber took a stream that ended before the first byte as the
    broker closing: it sent {!disconnect} and reconnected. A stream that
    ended later, inside a packet, was an error: it reconnected without
    {!disconnect}. [Short 1] is the first case. *)

(** {1 Subscription} *)

type subscription
(** The filters one subscriber asks for, at least one, and the SUBSCRIBE
    that asks for them. *)

val subscription : Signal_mqtt_topic.filter -> Signal_mqtt_topic.filter list -> subscription option
(** [None] when the SUBSCRIBE would pass the longest remaining length,
    where Python's encoder raised. *)

val encode_subscribe : subscription -> string
(** [mqtt_encode_subscribe(1, topics, qos=0)], as the subscriber sent it:
    packet id 1, and each filter asks for QoS 0. Python's [qos=1] had no
    caller. *)

(** {1 Packets the client sends} *)

type encode_error =
  | Not_utf8  (** A string that is not UTF-8. *)
  | String_too_long  (** A string past 65,535 bytes. *)
  | Holds_nul  (** A string other than the password with U+0000 (MQTT-1.5.3-2). *)
  | Body_too_long  (** Past the longest remaining length. *)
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

val encode_publish : ?retain:bool -> topic:string -> string -> (string, encode_error) result
(** [mqtt_encode_publish] at QoS 0, as [send_mqtt] called it. The topic is
    checked before it is encoded. Python's QoS 1 had no caller, and
    nothing here reads the PUBACK it would bring. *)

val pingreq : string
val disconnect : string

(** {1 Packets the broker sends} *)

type connack_error =
  | Not_connack  (** The first byte is not CONNACK's, or the length is not 2. *)
  | Connack_flags of int  (** The first byte's low four bits are not 0 (2.2.2). *)
  | Reserved_ack_flags of int  (** An acknowledge flag other than Session Present (3.2.2.1). *)
  | Connection_refused of int  (** The return code. *)
  | Session_present
      (** Session Present set: {!encode_connect} asks for a clean session,
          so the broker must send 0 (MQTT-3.2.2-1). *)

val read_connack : string -> int -> (unit, connack_error) Signal_read.t
(** The four bytes [run_mqtt_subscriber] and [send_mqtt] read after
    CONNECT: the header checked once two bytes are there, then the
    reserved acknowledge flags, the return code and Session Present.

    Differs from Python on purpose: Python did not look at the first
    byte's flags or the acknowledge flags. *)

type suback_error =
  | Suback_packet_id of int  (** Not 1, the SUBSCRIBE's. *)
  | Subscription_refused  (** A return code [0x80]. *)
  | Bad_return_code  (** A return code other than 0, 1, 2 and [0x80]. *)
  | Granted_above_request of int  (** QoS 1 or 2 granted to a filter that asked for 0 (3.8.4). *)

type payload = Json of Yojson.Safe.t | Text of string  (** Stripped. *) | Binary of string

(* Only {!receive} makes one, at QoS 0 without DUP. *)
type publish = private {
  topic : string;
  retain : bool;
  payload : payload;
  bytes : int;  (** The payload's length before it was read. *)
}

type publish_error =
  | Truncated_topic_length
  | Truncated_topic
  | Topic_not_utf8
  | Bad_topic_name  (** Empty, or holds NUL, [+] or [#]. *)
  | Bad_qos  (** QoS bits [11]. *)
  | Dup_at_qos_0  (** The DUP flag on a QoS 0 publish (MQTT-3.3.1-2). *)

val fields : publish -> (string * Yojson.Safe.t) list
(** The dict [mqtt_decode_publish] returned for a QoS 0 publish: [topic],
    [qos] 0, [retain], [dup] false and [bytes], then [format] ([json],
    [text] or [binary]) and [data], [text] or [hex]. *)

type received =
  | Publish_received of publish  (** {!signal} says whether it makes a signal. *)
  | Reply_received of reply
      (** A reply with its type's header. A SUBACK was checked against the
          subscription. CONNACK, PUBACK, PUBREC, PUBREL, PUBCOMP and
          UNSUBACK answer packets the subscriber never sent; it ignores
          them, as Python did. *)

type receive_error =
  | Reserved_type of reserved
  | Client_type of client_packet
  | Bad_flags of reply * int
      (** The first byte's low four bits, other than the type's: 0010 for
          PUBREL, 0000 for the others (MQTT-2.2.2-2). *)
  | Bad_length of reply * int
      (** The body's length, other than the type's: 2 for CONNACK, PUBACK,
          PUBREC, PUBREL, PUBCOMP and UNSUBACK, 0 for PINGRESP, 2 and one a
          filter for SUBACK. *)
  | Bad_publish of publish_error
  | Qos_above_granted of int
      (** A QoS 1 or 2 publish: the subscription asked for QoS 0, so the
          broker may send only that (3.8.4). Its packet id is not read. *)
  | Bad_suback of suback_error

val receive : subscription -> packet -> (received, receive_error) result
(** What the subscriber made of a packet after CONNACK: the type, then the
    header, then the body. A PUBLISH is [mqtt_decode_publish] up to the
    QoS, and its payload is read as {!Json} when it is UTF-8 and
    {!Signal_json.of_string} reads it once whitespace is stripped
    ({!Signal_text.strip}), {!Text} when it is UTF-8 otherwise, and
    {!Binary} when it is not. A SUBACK is checked in the subscriber's
    order; every code is looked at for [0x80] before any for the others.
    On an error the subscriber reconnects without {!disconnect}.

    Differs from Python on purpose:
    - Python ignored the types {!Reserved_type} and {!Client_type} name
      and the headers {!Bad_flags} and {!Bad_length} name.
    - Python sent PUBACK for a QoS 1 publish and nothing for QoS 2 (the
      broker would send it again), and made a signal of both. Here any
      publish above QoS 0 ends the connection, so no PUBACK is ever sent.
    - DUP at QoS 0 and a SUBACK that grants QoS 1 or 2 are refused.
    - [1e400] or a [\u] escape that leaves a surrogate unpaired is
      {!Text}, where Python made [json] of it and the delivery then
      failed. *)

val signal : broker:string -> subscription -> publish -> (Signal_kind.t * (string * Yojson.Safe.t) list) option
(** The [mqtt] signal for a publish, without [trigger_kind] and
    [observed_at]: [broker] (the [--mqtt-broker] text, as given) then
    {!fields}. [None] when no filter matches the topic. The rate limiter
    comes after. *)
