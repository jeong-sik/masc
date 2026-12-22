(** Text, tables and chart files for a Discord message. *)

type coverage = Complete_text | Table_in_upload of string
(** [Table_in_upload source] means the text alone omits rows of the answer.
    [source] is the table as the Keeper wrote it. *)

type 'file projection =
  { content : string
  ; files : 'file list }

type answer = Discord_rest_client.upload projection

val project_reply :
  reply_to_message_id:string option -> filenames:string list ->
  available_bytes:int -> string -> (coverage * Discord_rest_client.upload) projection
(** Generated replies may span multiple messages. [None] means no reply
    reference. Keep each upload's contribution to the answer with that
    upload. If a figure cannot fit on its own, preserve the source. *)

val project :
  filenames:string list -> available_bytes:int -> string -> answer
(** [filenames] reserves all existing files, including slots used by
    attachments supplied with an explicit post. Reserve chart summaries
    before fitting aligned tables into the same Discord message. Preserve
    the source on missing capacity or unrenderable figures. *)

val preview : string -> string
(** Never put an unfinished chart's JSON on the channel. *)
