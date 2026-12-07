(** What the screen draws of a reply while its run goes, built from the
    frames as the TUI builds its live buffer (RFC-native-keeper-chat-clients
    D5): lib/masc_tui/store/fleet_store.ml for the buffer, cut_reply.ml for
    which bytes are kept. One text and one thinking string, not one per
    messageId; the response owner in metadata.masc decides which bytes
    count. A port of apps/apple/MascClient/Sources/LiveReply.swift.

    Not yet here, as in the Swift client, because their CUSTOM values have
    no type until stage 2 of the RFC: KEEPER_STREAM_MESSAGE_START and
    KEEPER_MODEL_CONTENT_ACTIVITY (the TUI's model_activity, which drops
    bytes of a response older than the one the model is on),
    KEEPER_REPLY_DETAILS, KEEPER_THINKING_SNAPSHOT, the tool result,
    approval and native tool events, and attachments. The run's end reloads
    the history page, whose rows carry the final reply. *)

type run_end =
  | Finished
  | Cancelled  (** The TUI shows no error for it (fleet_store.ml:2439-2451). *)
  | Failed of string  (** RUN_ERROR's message. *)

type tool_state =
  | Running
  | Awaiting_result  (** TOOL_CALL_END came; the result has not. *)
  | Unfinished
      (** The run or the attempt ended before a result: shown as unconfirmed. *)

type occurrence = {
  scope : int;  (** The provider stream scope. *)
  block : int;  (** The block in it. *)
}
(** A tool call's place in the run. The TUI keys its rows by this
    ([scope-<n>-block-<m>], wire_fleet.ml:3505). *)

type tool = {
  occurrence : occurrence;
  name : string;
  arguments : string;
  state : tool_state;
}

type t

val empty : t

val apply : t -> Keeper_chat_wire_t.frame -> t
(** Frames after the run's end change nothing. *)

val text : t -> string
val thinking : t -> string

val tools : t -> tool list
(** In the order their latest TOOL_CALL_START came. *)

val run_end : t -> run_end option

val unreadable : t -> string list
(** CUSTOM values that did not read as their type, and text frames in the
    older [textStreamScope] format, in arrival order: the decoder's
    messages. *)
