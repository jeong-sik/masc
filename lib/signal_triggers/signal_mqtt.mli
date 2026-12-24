(** MQTT 3.1.1 as the signal-triggers bridge speaks it: the packets it sends,
    and what a broker's packets mean. Topic filters are {!Signal_mqtt_topic}.
    The connection, its keepalive timers, its reconnects and the rate limiter
    stay with the caller. *)

(** {1 Fixed header} *)

val encode_remaining_length : int -> string option
(** Seven bits a byte, low first, the top bit set while more follow. [None]
    below 0 or past 268,435,455, the most four length bytes hold. *)

type length_error =
  | Packet_too_long
      (** Past 262,144, the limit on one packet's remaining length, known as
          soon as the bytes read say so. *)
  | Malformed_length  (** A fourth length byte with its top bit set. *)

val decode_remaining_length : string -> int -> (int, length_error) Signal_read.t
(** The remaining length in the bytes from the offset. *)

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
(** One packet from the offset: the first byte, the remaining length, then that
    many body bytes. A packet never needs more than 262,144 and 5 bytes. *)

(** {1 Subscription} *)

type subscription
(** The filters one subscriber asks for, at least one, and the SUBSCRIBE
    that asks for them. *)

val subscription : Signal_mqtt_topic.filter -> Signal_mqtt_topic.filter list -> subscription option
(** [None] when the SUBSCRIBE would pass the longest remaining length. *)

val encode_subscribe : subscription -> string
(** Packet id 1, and each filter asks for QoS 0. *)

(** {1 Packets the client sends} *)

type encode_error =
  | Not_utf8  (** A string that is not UTF-8. *)
  | String_too_long  (** A string past 65,535 bytes. *)
  | Holds_nul  (** A string other than the password with U+0000 (MQTT-1.5.3-2). *)
  | Body_too_long  (** Past the longest remaining length. *)
  | Bad_topic  (** A publish topic that is empty or holds NUL, [+] or [#]. *)

val subscriber_client_id : string -> string option
(** [masc-sig-] and the hex of five random bytes. [None] unless exactly five
    bytes. *)

val publisher_client_id : string -> string option
(** [masc-pub-] and the hex of four random bytes. [None] unless exactly four
    bytes. *)

type login =
  | Anonymous
  | User of string
  | User_and_password of string * string
      (** A password without a user name has no form here: MQTT-3.1.2-22 forbids
          it. *)

val encode_connect : client_id:string -> keepalive:int -> login -> (string, encode_error) result
(** Protocol [MQTT] level 4, clean session, the keepalive clamped to 5 to 65,535
    seconds, then the client id, the user name and the password. Strings are
    checked in that order: UTF-8, then the length, then U+0000. The password is
    binary data in MQTT (3.1.3.5), so it may hold U+0000. *)

val encode_publish : ?retain:bool -> topic:string -> string -> (string, encode_error) result
(** At QoS 0: nothing here reads the PUBACK that QoS 1 would bring. The topic is
    checked before it is encoded. *)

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
(** The four bytes after CONNECT: the header checked once two bytes are there,
    then the reserved acknowledge flags, the return code and Session Present. *)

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
(** [topic], [qos] 0, [retain], [dup] false and [bytes], then [format] ([json],
    [text] or [binary]) and [data], [text] or [hex]. *)

type received =
  | Publish_received of publish  (** {!signal} says whether it makes a signal. *)
  | Reply_received of reply
      (** A reply with its type's header. A SUBACK was checked against the
          subscription. CONNACK, PUBACK, PUBREC, PUBREL, PUBCOMP and UNSUBACK
          answer packets the subscriber never sent; it ignores them. *)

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
(** What a packet after CONNACK means: the type is checked, then the header,
    then the body. A PUBLISH above QoS 0 is refused, so no PUBACK is ever sent.
    Its payload is read as {!Json} when it is UTF-8 and {!Signal_json.of_string}
    reads it once whitespace is stripped ({!Signal_text.strip}), {!Text} when it
    is UTF-8 otherwise, and {!Binary} when it is not. Every code of a SUBACK is
    looked at for [0x80] before any for the others. On an error the caller ends
    the connection. *)

val signal : broker:string -> subscription -> publish -> (Signal_kind.t * (string * Yojson.Safe.t) list) option
(** The [mqtt] signal for a publish, without [trigger_kind] and [observed_at]:
    [broker] as given, then {!fields}. [None] when no filter matches the topic.
    The rate limiter comes after. *)
