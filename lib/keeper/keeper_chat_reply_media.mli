(** Files a Keeper may attach to a reply without an explicit surface post.
    Inbound files, user uploads and tool captures require a separate,
    authorized post. Loading never fetches an external URL. *)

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
val count : batch -> int
val add : ?max_files:int -> batch -> item -> (batch, limit) result
val items : batch -> item list
(** Ordered by first appearance. Repeated content can add a missing title.
    [add] enforces the total-byte limit before retaining, plus a file
    count when [max_files] is supplied for a single remote request. *)

type resolution = Ready of item | Excluded | Unavailable of string
(** An [Excluded] file is private and never announced. An [Unavailable]
    file must be accounted for if its attempt settles. *)

val extract_local_media_token_from_url : ?base_url:string -> string -> string option
val reply_attachment :
  batch:batch -> base_path:string -> keeper_name:string -> title:string option -> string -> resolution
val load_local_audio_clip :
  batch:batch -> base_path:string -> keeper_name:string -> message_text:string -> string -> resolution

val status_text : has_files:bool -> Keeper_chat_blocks.status_kind -> string
(** Only an approval wait with actual queued files mentions withholding.
    Includes no names, URLs or private approval details. *)

type loss = Not_sent | Unconfirmed
type 'error missing
val missing : 'error missing option -> loss -> 'error -> 'error missing option
val settle_files :
  body:bool -> tell:(content:string -> (unit, 'error) result) ->
  'error missing option -> (unit, 'error) result -> (unit, 'error) result
(** [body] means the full text or status was confirmed. Report missing
    files once even if another block failed, preserving that separate error.
    A file-only answer still needs its files. No metadata reaches the notice. *)
