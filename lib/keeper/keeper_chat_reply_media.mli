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

type masking_failure = private { count : int; detail : string }
type preparation = (item list, masking_failure) result

val prepare : base_path:string -> keeper_name:string -> batch -> preparation
(** Apply the Keeper's current masking policy once per batch at settlement.
    Ordered by first appearance across aliases, even when a later read
    recovers a missing file. Repeated content can add a missing title.
    If masking fails, return only a count and a public-safe reason. The
    count excludes earlier [refusals]. No upload has been attempted.
    Each transport enforces its own file count per request. *)

module For_testing : sig
  val prepare_with_snapshot :
    snapshot:(unit -> Keeper_secret_redaction.t) -> batch -> preparation
end

type resolution = Ready of pending | Excluded | Unavailable of string
(** [Excluded] is an intentional policy decision. [Unavailable] is a
    delivery failure even if the text of the reply reaches the channel. *)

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
