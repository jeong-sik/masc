(** Text, tables and chart files for a Discord message. *)

type coverage = Complete_text | Table_in_upload
(** [Table_in_upload] means the text alone omits rows of the answer. *)

type answer =
  { content : string
  ; files : Discord_rest_client.upload list
  ; coverage : coverage
  }

val project :
  filenames:string list -> available_bytes:int -> string -> answer
(** [filenames] reserves all existing files, including slots used by
    attachments supplied with an explicit post. Reserve chart summaries
    before fitting aligned tables into the same Discord message. Preserve
    the source on missing capacity or unrenderable figures. *)

val preview : string -> string
(** Never put an unfinished chart's JSON on the channel. *)
