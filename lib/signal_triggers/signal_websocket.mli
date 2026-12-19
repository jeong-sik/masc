(** RFC 6455 WebSocket: [ws_accept_key], [ws_encode_frame] and
    [ws_decode_frame] of [detectors.py], and what the frame loop of
    [WebSocketTriggerListener] in [bridge.py] did with a client's frames:
    the replies it sent, the messages it put together and the [websocket]
    signal each made. The opening handshake, the socket, its deadlines and
    the rate limiter stay with the caller. *)

val accept_key : string -> string option
(** [ws_accept_key]: the [Sec-WebSocket-Accept] value for a
    [Sec-WebSocket-Key] value, the base64 of the SHA-1 of the key and the
    RFC 6455 GUID. The key is the text once whitespace is stripped from
    both ends ({!Signal_text.strip}); it must then be 22 base64 digits and
    [==], the form 16 bytes take. [None] otherwise: Python's three
    refusals (empty or not ASCII, not strict base64, not 16 bytes), which
    the listener all answered with [400].

    The listener read header values as ISO-8859-1; the caller passes
    {!Signal_text.of_latin1} of the header's bytes, so a [0x85] or [0xA0]
    at either end is whitespace, as it was in Python. *)

type opcode =
  | Continuation  (** [0x0] *)
  | Text  (** [0x1] *)
  | Binary  (** [0x2] *)
  | Close  (** [0x8] *)
  | Ping  (** [0x9] *)
  | Pong  (** [0xA] *)

type mask
(** A four-byte masking key. *)

val mask : string -> mask option
(** [None] unless exactly four bytes. Python drew the key with
    [os.urandom(4)] inside [ws_encode_frame]; the caller draws it now. *)

val encode : ?mask:mask -> opcode -> string -> string
(** [ws_encode_frame(payload, opcode=..., mask=...)]: one frame with FIN
    set. The length takes 7 bits below 126, 16 bits up to 65,535 and 64
    bits past that. With a mask the mask bit is set, the key follows the
    length and the payload is XORed with it. Nothing checks that a control
    frame is short: the listener replied with payloads the decoder had
    already held to 125 bytes. *)

val max_payload : int
(** 65,536: the most bytes one frame, and one message put together from
    fragments, may carry ([max_payload] of the listener). *)

(* Only {!decode} makes a frame, so a control frame's payload is never
   past 125 bytes and no payload is past {!max_payload}. *)
type frame = private { fin : bool; opcode : opcode; payload : string  (** Unmasked. *) }

type error =
  | Reserved_bits  (** RSV1, RSV2 or RSV3 is set. *)
  | Reserved_opcode of int  (** [0x3] to [0x7] or [0xB] to [0xF]. *)
  | Fragmented_control  (** A close, ping or pong without FIN. *)
  | Unmasked  (** A client's frame must be masked. *)
  | Control_too_long  (** A control frame past 125 bytes. *)
  | Too_long  (** Past {!max_payload}. *)

val decode : string -> int -> (frame, error) Signal_read.t
(** [ws_decode_frame(read_exact, require_masked=True,
    max_payload=65536)], as the listener called it, on the bytes from the
    offset. The checks run in Python's order: the first two bytes (RSV,
    opcode, a control frame's FIN, the mask bit), then the extended length,
    a control frame's 125 bytes, {!max_payload}, then the masking key and
    the payload. A 64-bit length is read unsigned. An extended length
    longer than it needs to be is accepted, as Python did. A frame never
    needs more than {!max_payload} and 14 bytes, so a caller that reads
    what {!Signal_read.Short} asks never holds more. *)

(** {1 A connection's frames} *)

val max_frames : int
(** 256: frames one connection may send ([max_frames_per_connection]). *)

type message =
  | Text_message of string  (** The bytes, not yet read as UTF-8. *)
  | Binary_message of string

type session
(** One connection's frames so far: how many, and a fragmented message
    not yet finished. A value; {!step} gives the next one. *)

val session : session
(** A connection before its first frame. *)

type step =
  | Reply_close  (** Reply with [encode Close ""] and end the connection. *)
  | Reply_pong of string
      (** A ping. Ask the rate limiter: refused, end the connection;
          allowed, reply with [encode Pong] of these bytes, the ping's
          payload. *)
  | Pong_seen  (** Ask the rate limiter: refused, end the connection. *)
  | Held  (** A fragment, kept until the message's last. *)
  | Message of message
      (** A whole message. Ask the rate limiter: allowed, it is a
          [websocket] signal ({!signal}); refused, it is dropped and the
          connection goes on. *)
  | Violation
      (** End the connection: a text or binary frame while a fragmented
          message is open, a continuation when none is, or a fragmented
          message past {!max_payload}. *)

val step : session -> frame -> session * step
(** The listener's handling of one decoded frame. Close, ping and pong
    are answered even in the middle of a fragmented message. *)

val finished : session -> bool
(** {!max_frames} frames handled: the listener ended the connection once
    it had acted on the last of them. *)

val signal : peer:string -> message -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [websocket] signal for a message from [peer], without
    [trigger_kind] and [observed_at]: [peer], then
    - for text, the bytes read as UTF-8 with U+FFFD for invalid runs
      ({!Signal_text.decode_replace}) and stripped of whitespace:
      [format: "json"] and [data] when {!Signal_json.of_string} reads
      them, else [format: "text"] and [text];
    - for binary, [format: "binary"], [hex] and [bytes].

    Differs from Python where {!Signal_json.of_string} does: text such as
    [1e400], or a [\u] escape that leaves a surrogate unpaired, is
    [text]. Python made [json] of it, and the delivery then failed. *)
