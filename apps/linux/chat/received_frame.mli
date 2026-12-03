(** A frame of a Keeper chat response and its place in the operation's
    journal. A port of apps/apple/MascClient/Sources/ReceivedFrame.swift. *)

type position = {
  seq : int;  (** The journal event's seq. *)
  ordinal : int;  (** The frame's place among the frames that event became. *)
}
(** Where a frame sits in the operation's journal. A Keeper chat response
    writes it as the SSE id [<seq>:<ordinal>] (RFC-agui-1-0-conformance D2). *)

val compare_position : position -> position -> int
(** By seq, then ordinal. *)

val position_of_sse_id : string -> position option
(** The position an SSE id names, or [None] when the id is not two decimal
    numbers joined by one colon as the server writes them: digits only, no
    sign, no leading zero, within [int]. *)

(** Why an event of a Keeper chat response could not be read as a frame. *)
type stream_error =
  | Bad_position of string  (** The event's id is not a frame position. *)
  | Bad_frame of string
      (** The event's data is not a frame; the decoder's message. *)

type t = {
  position : position option;
      (** [None] for the opening RUN_STARTED and the frames the server
          writes to close the run. *)
  frame : Keeper_chat_wire_t.frame;
}

val of_event : Sse.event -> (t, stream_error) result
