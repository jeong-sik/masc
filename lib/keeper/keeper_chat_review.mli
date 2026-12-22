(** The channel-visible words and media descriptions considered by a reply
    reviewer. Transport destinations and upload data stay with the adapter. *)

type block =
  | Link of { title : string; description : string option }
  | Image of { caption : string option }
  | Audio of { message_text : string }

type part =
  | Block of block
  | Embed of
      { has_link : bool
      ; has_image : bool
      ; title : string
      ; description : string option
      ; fields : (string * string) list
      }
  | File of
      { name : string option
      ; title : string option
      ; media_type : string
      ; bytes : int
      ; stand_in : block option
      }
  | Unavailable

val hide_refs : string list -> string -> string
(** Hide the references observed in this delivery, including a playback
    token repeated outside its URL. *)

val map_block : (string -> string) -> block -> block
val text : string -> string
(** Remove resource links, stored file identifiers and credentials from
    the request or the draft before giving either to a reviewer. *)

val draft : private_refs:string list -> text:string -> parts:part list -> string
