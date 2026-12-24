(** What the model is sending on one chat stream, and for which response. *)

open Masc_tui_protocol

type t

val idle : t

val current_channel : t -> Wire_chat_stream.model_content_channel option
(** The channel receiving content now. *)

val response_owner : t -> Wire_chat_journal.response_owner option
(** The response that is running or was the last to stop. *)

val start_response : Wire_chat_journal.response_owner -> t

val note_content : t -> Wire_chat_stream.model_content_activity -> t option
(** [None] when the event belongs to an earlier response, or to a block that
    already ended or uses another channel. *)

val note_delta : t -> Wire_chat_stream.model_content_channel -> string -> t
(** Bytes that name no response. A known response keeps its owner. *)

val stop_response : t -> Wire_chat_journal.response_owner -> t

val end_unowned : t -> t
(** A tool start ends delta activity that names no response; a known response
    keeps its owner. *)

val retire : t -> t
(** The attempt ended: a running response counts as stopped. *)
