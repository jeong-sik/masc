(** Files a Keeper may attach to a reply without an explicit surface post.
    Inbound files, user uploads and tool captures require a separate,
    authorized post. Loading never fetches an external URL. *)

type pending
(** An authorized local file. Its name and title have not yet been masked. *)

type item = private
  { filename : string
  ; title : string option
  ; content_type : string
  ; bytes : string }

type batch
type limit = File_count | Total_bytes
val empty : batch
val add : ?max_files:int -> batch -> pending -> (batch, limit) result
val count : batch -> int
val items : base_path:string -> keeper_name:string -> batch -> item list
(** Apply the Keeper's current masking policy once per batch at settlement.
    Ordered by first appearance. Repeated content can add a missing title.
    [add] enforces the total-byte limit before retaining, plus a file
    count when [max_files] is supplied for a single remote request. *)

type resolution = Ready of pending | Excluded | Unavailable of string
(** [Excluded] is an intentional policy decision. [Unavailable] is a
    delivery failure even if the text of the reply reaches the channel. *)

val extract_local_media_token_from_url : ?base_url:string -> string -> string option
val reply_attachment :
  batch:batch -> base_path:string -> keeper_name:string -> title:string option -> string -> resolution
val load_local_audio_clip :
  batch:batch -> base_path:string -> keeper_name:string -> message_text:string -> string -> resolution
