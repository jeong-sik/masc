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

(** What a close frame's body may not be. *)
type close_problem =
  | Close_body_of_one_byte  (** A close body holds a 2-byte code or nothing (RFC 6455 5.5.1). *)
  | Close_code_not_allowed of int
      (** A close code a peer may not send: below 1000, 1004 to 1006, 1015
          to 2999, or past 4999 (RFC 6455 7.4). 1012 to 1014, which IANA
          registered later, are allowed. *)
  | Close_reason_not_utf8  (** The text after a close code is not UTF-8. *)

type encode_error =
  | Lone_continuation
      (** A continuation with FIN set ends a message this encoder never
          started: it writes no frame without FIN. *)
  | Control_payload_too_long  (** A close, ping or pong past 125 bytes (RFC 6455 5.5). *)
  | Text_payload_not_utf8  (** A text frame, a whole message here, must be UTF-8 (RFC 6455 8.1). *)
  | Close_payload of close_problem

val encode : ?mask:mask -> opcode -> string -> (string, encode_error) result
(** [ws_encode_frame(payload, opcode=..., mask=...)]: one frame with FIN
    set. The length takes 7 bits below 126, 16 bits up to 65,535 and 64
    bits past that. With a mask the mask bit is set, the key follows the
    length and the payload is XORed with it.

    Differs from Python on purpose: Python wrote the frames
    {!encode_error} names, which a peer must refuse. No bridge path asked
    for them: the listener's replies come from {!step}, and the client
    sent UTF-8 text and an empty close. *)

(* Only {!decode} makes a frame, so a control frame's payload is never
   past 125 bytes and no payload is past 65,536 bytes. *)
type frame = private { fin : bool; opcode : opcode; payload : string  (** Unmasked. *) }

type error =
  | Reserved_bits  (** RSV1, RSV2 or RSV3 is set. *)
  | Reserved_opcode of int  (** [0x3] to [0x7] or [0xB] to [0xF]. *)
  | Fragmented_control  (** A close, ping or pong without FIN. *)
  | Unmasked  (** A client's frame must be masked. *)
  | Control_too_long  (** A control frame past 125 bytes. *)
  | Too_long
      (** Past 65,536 bytes, the most one frame, and one message put
          together from fragments, may carry ([max_payload] of the
          listener). *)

val decode : string -> int -> (frame, error) Signal_read.t
(** [ws_decode_frame(read_exact, require_masked=True,
    max_payload=65536)], as the listener called it, on the bytes from the
    offset. The checks run in Python's order: the first two bytes (RSV,
    opcode, a control frame's FIN, the mask bit), then the extended length,
    a control frame's 125 bytes, 65,536 bytes, then the masking key and
    the payload. A 64-bit length is read unsigned. An extended length
    longer than it needs to be is accepted, as Python did. A frame never
    needs more than 65,536 and 14 bytes, so a caller that reads what
    {!Signal_read.Short} asks never holds more. A refused frame ends the
    connection with {!refusal_close}. *)

(** {1 A connection's frames} *)

(* Only {!step} makes one, so a text message is always UTF-8. *)
type message = private
  | Text_message of string  (** UTF-8 bytes. *)
  | Binary_message of string

type session
(** One connection's frames so far: how many, and a fragmented message
    not yet finished. A value; {!step} gives the next one. *)

val session : session
(** A connection before its first frame. *)

type violation =
  | Data_inside_message  (** A text or binary frame while a fragmented message is open. *)
  | Continuation_without_message  (** A continuation when no fragmented message is open. *)
  | Message_too_long  (** A fragmented message past 65,536 bytes. *)
  | Text_not_utf8  (** A whole text message that is not UTF-8 (RFC 6455 8.1). *)
  | Bad_close of close_problem

type step =
  | Reply_close of string  (** Send this frame, an empty close, and end the connection. *)
  | Reply_pong of string
      (** A ping. Send this frame, a pong of the ping's payload. The frames of
          a connection are few ({!finished}), so pings need no limit of their
          own. *)
  | Pong_seen
  | Held  (** A fragment, kept until the message's last. *)
  | Message of message
      (** A whole message, a [websocket] signal ({!signal}). When it cannot be
          passed on, end the connection with {!try_again_later}. *)
  | Violation of { cause : violation; close : string }
      (** Send [close], a close frame, and end the connection (RFC 6455
          7.1.7). Its status is 1007 for text or a close reason that is not
          UTF-8, 1009 for {!Message_too_long}, and 1002 otherwise
          (7.4.1). *)

val step : session -> frame -> session * step
(** The listener's handling of one decoded frame. Close, ping and pong
    are answered even in the middle of a fragmented message.

    Differs from Python on purpose:
    - A text message that is not UTF-8 and a close frame with a one-byte
      body, a code a peer may not send or a reason that is not UTF-8 end
      the connection, as RFC 6455 requires. Python made a signal of the
      text with U+FFFD for each invalid run, and answered any close with
      an empty close.
    - Each {!Violation} sends a close frame with a status first. Python
      sent the empty close above for a bad close frame, and nothing for
      the others. *)

val finished : session -> bool
(** 256 frames handled ([max_frames_per_connection]): the listener ended
    the connection once it had acted on the last of them. *)

val try_again_later : string
(** The close frame with status 1013: the last message was not taken, and the
    client may connect and send it again. Python dropped it without a word. *)

val refusal_close : error -> string
(** The close frame to send before the connection ends on a frame
    {!decode} refused (RFC 6455 7.1.7): status 1009 for {!Too_long}, 1002
    for the others. Python ended the connection without one. *)

val signal : peer:string -> message -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [websocket] signal for a message from [peer], without
    [trigger_kind] and [observed_at]: [peer], then
    - for text, the text stripped of whitespace ({!Signal_text.strip}):
      [format: "json"] and [data] when {!Signal_json.of_string} reads
      it, else [format: "text"] and [text];
    - for binary, [format: "binary"], [hex] and [bytes].

    Differs from Python where {!Signal_json.of_string} does: text such as
    [1e400], or a [\u] escape that leaves a surrogate unpaired, is
    [text]. Python made [json] of it, and the delivery then failed. *)
