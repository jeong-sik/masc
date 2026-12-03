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

(** A frame whose kind, or CUSTOM name, a newer server added. This build
    cannot read it and the app draws nothing for it, as the Swift and Kotlin
    clients' unrecognized case; its position still counts for the journal.
    Defined before [t] so that an unannotated [.position] is [t]'s. *)
type unrecognized_name =
  | Kind of string  (** A "type" this build does not know. *)
  | Custom_name of string  (** A CUSTOM "name" this build does not know. *)

type unrecognized = {
  position : position option;
  name : unrecognized_name;
}

type t = {
  position : position option;
      (** [None] for the opening RUN_STARTED and the frames the server
          writes to close the run. *)
  frame : Keeper_chat_wire_t.frame;
}

type read =
  | Frame of t
  | Unrecognized of unrecognized

val of_event : Sse.event -> (read, stream_error) result
(** The data must be UTF-8 and exactly one JSON value, as the Swift
    client's parser reads it: anything after the value, a second frame
    included, makes it [Bad_frame]. A kind outside
    [Keeper_chat_wire_open.frame] is [Unrecognized (Kind _)]. A frame whose
    custom name is outside [Keeper_chat_wire_open.custom_name] and that
    reads with a known one in its place is [Unrecognized (Custom_name _)];
    one that still does not read is [Bad_frame]. *)
