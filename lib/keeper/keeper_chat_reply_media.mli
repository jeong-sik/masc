(** Files a Keeper may attach to a reply without an explicit surface post.
    Inbound files, user uploads and tool captures require a separate,
    authorized post. Loading never fetches an external URL. *)
type 'a item =
  { dedup_key : string
  ; filename : string
  ; title : string option
  ; content_type : string
  ; bytes : string
  ; fallback_block : 'a option
  }

type 'a batch
type limit = File_count | Total_bytes
val empty : 'a batch
val add : max_files:int -> 'a batch -> 'a item -> ('a batch, limit) result
val items : 'a batch -> 'a item list
(** Ordered by first appearance. Repeated IDs only enrich the title and
    fallback. File and total-byte limits are enforced before retaining. *)

val resolved_base_url_opt : ?base_url:string -> unit -> string option
val public_voice_audio_url : ?base_url:string -> string -> string
val public_audio_url : ?base_url:string -> string -> string option
val extract_local_media_token_from_url : ?base_url:string -> string -> string option
val reply_attachment :
  batch:'a batch -> base_path:string -> keeper_name:string -> title:string option -> string -> 'a item option
val load_local_audio_clip :
  batch:'a batch -> base_path:string -> keeper_name:string -> message_text:string -> string -> 'a item option
