(** What one run adds to the text of its reply: links and pictures as Slack
    blocks, and files to upload.

    Only explicit events add any. A URL inside the prose cannot opt the
    recipient into fetching an extra image. *)

type share =
  on_sharing:(Slack_rest_client.post_state -> unit) ->
  Slack_rest_client.upload_file_spec list ->
  (string list, Slack_rest_client.upload_failure) result
(** Share one group of files. *)

type t

val create : keeper_name:string -> ?base_path:string -> ?base_url:string -> unit -> t

(** {1 What the run adds} *)

val link : t -> url:string -> title:string -> description:string option -> unit
val image : t -> caption:string option -> string -> unit

val generated : t -> media_type:string -> string -> unit
(** Media of the open response, at its URL. *)

val attachment : t -> title:string option -> Agent_core_sha256.t -> unit
val voice : t -> message_text:string -> string -> unit

val keep_private : t -> Agent_core_sha256.t -> unit
(** A stored file that the reply does not carry. A reviewer never sees the
    reference. *)

val restart : t -> Keeper_chat_review.restart -> unit
(** Drop the previous delivery. Only a new run forgets its references. *)

val drop_files : t -> because:string -> unit

(** {1 At the end of the run} *)

val blocks : t -> Keeper_chat_slack_blocks.described_block list
val private_refs : t -> string list

val unread_files : t -> int
(** The files that could not be read. *)

val prepare :
  t ->
  prepare_files:
    (base_path:string ->
     keeper_name:string ->
     Keeper_chat_reply_media.batch ->
     Keeper_chat_reply_media.preparation) ->
  Keeper_chat_reply_media.preparation

val send_files :
  t ->
  share:share option ->
  receipt:Keeper_chat_slack_receipt.t ->
  on_upload:(Connector_upload.t -> unit) ->
  required:bool ->
  preview:Connector_laws.effect_evidence ->
  before_send:(unit -> unit) ->
  Keeper_chat_reply_media.preparation Lazy.t ->
  bool
(** Upload the files group by group and say whether one arrived. Each group is
    reported once, also when the turn is interrupted. [required]: the files are
    the answer, not an addition to its text. [preview]: what a failure here
    leaves of the reply. *)

val note_missing : t -> Keeper_chat_slack_post.error -> unit
(** A part of the reply other than a file did not arrive. *)

val missing : t -> Keeper_chat_slack_post.error option
(** The first required part that did not arrive. *)

val untold : t -> Keeper_chat_slack_post.error option
(** The first file that only supplements the text and did not arrive. The
    channel hears how many are missing. This counts only when it cannot. *)

val settle :
  t ->
  reviewed:bool ->
  files_only:bool ->
  body_complete:bool ->
  tell:(content:string -> (unit, 'notice_error) result) ->
  (unit, Keeper_chat_slack_post.error) result ->
  (unit, Keeper_chat_slack_post.error) result
(** {!Keeper_chat_left_out.settle} for the files of this reply. *)
