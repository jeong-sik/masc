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

val settle :
  t ->
  reviewed:bool ->
  files_only:bool ->
  body_complete:bool ->
  untold_error:'error option ->
  tell:(content:string -> (unit, 'notice_error) result) ->
  (unit, 'error) result ->
  (unit, 'error) result
(** A separate notice may follow only an unreviewed file-only answer or
    an unreviewed answer with all text confirmed, including any fallback
    rows. A required attachment can still be unconfirmed. Preserve the
    primary failure, or the supplemental failure if no notice arrived. *)
