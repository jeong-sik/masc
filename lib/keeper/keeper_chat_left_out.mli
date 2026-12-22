(** The files that a finished reply could not bring to its channel, told there
    in one message. The people in the channel see the text alone, and nothing
    else says that a file belongs to it. *)

type t

val empty : t

val files : t -> _ Connector_laws.upload_status -> string list -> t
(** The files of one request, by the names the channel would have shown. A
    shared file is not left out. *)

val unread : t -> t
(** One file that could not be read, so it has no name to give. *)

val notice : t -> string option
(** [None] when the channel has every file. *)
