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
val empty : batch
val count : batch -> int
(** Number of readable files ready to send. *)

val has_files : batch -> bool
(** Include unavailable attachments when explaining an approval wait.
    Deliberately excluded references alone do not warrant a notice. *)

val items : base_path:string -> keeper_name:string -> batch -> item list
(** Apply the Keeper's current masking policy once per batch at settlement.
    Ordered by first appearance across aliases, even when a later read
    recovers a missing file. Repeated content can add a missing title.
    Each transport enforces its own file count per request. *)

type resolution = Ready of pending | Excluded | Unavailable of string
(** An [Excluded] file is private and never announced. An [Unavailable]
    file must be accounted for if its attempt settles. *)

val collect : batch -> token:string -> resolution -> batch
(** Repeated failures for one reference count once per attempt. An
    attachment ID and its hash share a reference. A voice token and an
    attachment ID count separately until a successful clip read links
    them. A later read or policy exclusion clears a provisional failure
    for that reference. An excluded reference cannot erase a byte-limit
    refusal for authorized content. The byte limit applies across all
    requests in the reply. *)

val refusals : batch -> string list
(** Outstanding file failures in first-observed order, without identifiers. *)

val extract_local_media_token_from_url : ?base_url:string -> string -> string option
val reply_attachment :
  batch:batch -> base_path:string -> keeper_name:string -> title:string option -> string -> resolution
val load_local_audio_clip :
  batch:batch -> base_path:string -> keeper_name:string -> message_text:string -> string -> resolution

val status_text : has_files:bool -> Keeper_chat_blocks.status_kind -> string
(** An approval wait explains files withheld or unavailable this attempt.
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
