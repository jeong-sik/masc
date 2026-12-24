(** Server-Sent Events: the lines of a stream, the events they make, and the
    [sse] signal of an event. The HTTP request, redirects, chunked transfer,
    reconnecting and the rate limiter stay with the caller. *)

val max_line_bytes : int
(** 262,144: the longest line that is kept. *)

val max_data_bytes : int
(** 262,144: the most [data] bytes one event may gather, a byte for each
    line's newline counted. *)

type data = Json of Yojson.Safe.t | Text of string

(* Only the parser makes one. *)
type event = private {
  name : string;  (** The [event] field, [message] when none was given. *)
  id : string option;  (** The last event id once this event was dispatched. Never [Some ""]. *)
  data : data;  (** The [data] lines joined by newlines. *)
}

type drop_reason =
  | Data_too_long  (** The event's data passed {!max_data_bytes}. *)
  | Line_too_long  (** A line past {!max_line_bytes} fell in the event. *)

type dispatched =
  | Event of event
  | Dropped of drop_reason  (** The event ended at its blank line and was not made. *)

type parser
(** What the stream has set: the last event id, the retry delay, and the
    event being gathered, its [id] field included. A value; {!feed_line}
    gives the next one. *)

val parser : parser
(** A subscriber's parser before its first connection. *)

val last_event_id : parser -> string option
(** The id as of the last dispatched event, never [Some ""]. Sent as
    [Last-Event-ID] when the subscriber reconnects to the same origin. *)

val retry_ms : parser -> int option

val feed_line : parser -> string -> parser * dispatched option
(** One line's bytes, read as UTF-8 with U+FFFD for invalid runs
    ({!Signal_text.decode_replace}), any [\r] and [\n] at its end dropped.

    - A blank line dispatches the event. The last event id becomes the event's
      id: the one before when the event had no [id] line, none when its [id] was
      empty. It changes here and not on the [id] line, as WHATWG says: a
      connection that ends inside an event resumes before that event. With
      [data] gathered, the event, {!Json} when {!Signal_json.of_string} reads
      the joined data and {!Text} otherwise; {!Dropped} when the data was given
      up; nothing when there was no data. Either way a new event starts.
    - A line starting with [:] is a comment.
    - Otherwise the field is the text before the first [:] (the whole line when
      there is none) and the value what follows it, one leading space removed.
      [event] names the event ([message] when the value is empty). [data] adds a
      line, unless the event's data would pass {!max_data_bytes}: then the event
      is dropped at its blank line. [id] sets the event's id when the value is
      at most 4,096 bytes of printable ASCII ([0x20] to [0x7E]), and is ignored
      otherwise. An empty value clears the id: the last event id is none after
      the dispatch. [retry] sets the delay to the value's ASCII digits, however
      many, at most 300,000 ms. Other fields are ignored. *)

type decoder
(** One connection's line framing in front of a parser. It changes in
    place: one connection feeds it in order. *)

val decoder : parser -> decoder
(** A connection's decoder, before its first byte. It drops the event the
    parser was gathering, its [id] field included, and keeps the last
    event id and the retry delay: a reconnect starts with no half
    event. *)

val decoder_parser : decoder -> parser

val feed : decoder -> string -> dispatched list
(** The events the bytes end, in order.

    - A UTF-8 byte order mark at the start of the connection is dropped.
    - Lines end at LF, CR or CRLF, a CRLF split across two chunks included.
    - A line past {!max_line_bytes} is not fed to the parser, and the event it
      falls in is dropped. While such a line goes on, its bytes are not kept:
      the decoder never holds more than {!max_line_bytes} bytes of a line. *)

val event_fields : event -> (string * Yojson.Safe.t) list
(** [event], [id] ([null] when none), then [format: "json"] and [data], or
    [format: "text"] and [text]. *)

type event_filter = private string
(** An event name, not empty. *)

val event_filter : string -> event_filter option
(** Empty is no filter. *)

val signal : url:string -> filter:event_filter option -> event -> (Signal_kind.t * (string * Yojson.Safe.t) list) option
(** The [sse] signal for an event, without [trigger_kind] and [observed_at]:
    [url] then {!event_fields}. [None] when the filter names another event.
    [url] is the subscription URL without its user info, query and fragment; the
    caller takes them out. The rate limiter comes after. *)
