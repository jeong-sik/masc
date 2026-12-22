(** A channel may learn how many attachments are missing. Filenames, local
    paths, links, and provider errors stay out of the public notice. *)

type t

val empty : t
val files : t -> _ Connector_laws.upload_status -> count:int -> t
(** Add the files in a single request. Exclude a table delivered as text. *)

val unread : t -> t
(** One local file could not be read. *)

val notice : t -> string option
(** [None] when no files are missing. *)
