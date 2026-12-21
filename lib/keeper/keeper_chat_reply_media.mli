(** Files a Keeper may attach to a reply without an explicit surface post.
    Inbound files, user uploads and tool captures require a separate,
    authorized post. Loading never fetches an external URL. *)

type disposition = Connector_laws.media_disposition = Include_media | Omit_media
val disposition : Keeper_turn_outcome.t -> disposition
(** Only a settled answer or a media-only turn may carry files. A restart,
    a status and a delivery already made elsewhere carry none. *)

type item =
  { dedup_key : string
  ; filename : string
  ; title : string option
  ; content_type : string
  ; bytes : string
  }

type batch
type limit = File_count | Total_bytes
val empty : batch
val add : max_files:int -> batch -> item -> (batch, limit) result
val items : batch -> item list
(** Ordered by first appearance. Repeated content can add a missing title.
    File and total-byte limits are enforced before retaining. *)

type resolution = Ready of item | Excluded | Unavailable of string
(** [Excluded] is an intentional policy decision. [Unavailable] is a
    delivery failure even if the text of the reply reaches the channel. *)

val extract_local_media_token_from_url : ?base_url:string -> string -> string option
val reply_attachment :
  batch:batch -> base_path:string -> keeper_name:string -> title:string option -> string -> resolution
val load_local_audio_clip :
  batch:batch -> base_path:string -> keeper_name:string -> message_text:string -> string -> resolution
