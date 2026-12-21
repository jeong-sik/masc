(** Text, tables and chart files for a Discord message. *)

type answer =
  { content : string
  ; files : Discord_rest_client.upload list
  }

val project :
  filenames:string list -> available_bytes:int -> string -> answer
(** [filenames] reserves all existing files, including slots used by
    attachments supplied with an explicit post. Preserve the source
    on missing capacity or unrenderable figures. *)

val preview : string -> string
(** Never put an unfinished chart's JSON on the channel. *)
