(** Rich payload of one selected attempt. The adapter sends these writes
    at [Run_finished] before reporting the delivery result. A new attempt
    starts with an empty payload. *)
type t

type destination =
  { base_path : string
  ; keeper_name : string }

type file =
  { coverage : Keeper_chat_discord_visuals.coverage
  ; upload : Discord_rest_client.upload
  ; description : string option }

type write =
  | Embed of Discord_rest_client.embed
  | Upload of file * file list
  | Refused of Keeper_chat_discord_visuals.coverage * Discord_rest_client.error
  | Unread of Discord_rest_client.error

val create : ?destination:destination -> ?base_url:string -> unit -> t

val restart : t -> Keeper_chat_review.restart -> t
(** A fresh delivery to the same destination. Only a new run forgets the
    references hidden from the reviewer. *)

val image : t -> url:string -> caption:string option -> unit
val attachment : t -> attachment_id:Agent_core_sha256.t -> caption:string option -> unit
val generated : t -> media_type:string -> media_ref:string -> unit
val audio : t -> token:string -> message_text:string -> unit
val embed : t -> Discord_rest_client.embed -> unit
(** A text-derived image or link can only add a remote embed. It cannot
    authorize an upload of local bytes. *)

val keep_private : t -> Agent_core_sha256.t -> unit
(** A stored file that the reply does not carry. A reviewer never sees the
    reference, nor that of any file added above. *)

val private_refs : t -> string list

val project : t -> reply_to_message_id:string option -> string -> string
(** Replace supported figures with their accessible message text and
    queue their files in this attempt. Invoke once at settlement. *)

type pending = { embeds : int; uploads : int }

val pending : t -> pending option
(** Counts only. Includes unavailable files, never duplicate aliases.
    No file preparation, network request or access to a media store. *)

val finish : t -> reply_to_message_id:string option -> write list
(** Group the files into whole requests in their original order. [None]
    means each request is a stand-alone message. An upload too large for
    its own request produces a refusal, preserving adjacent uploads. *)
