(** The files of a Discord reply that is being written. *)

open Masc_tui_core
open Masc_tui_protocol

val discord_reply_attempt : Model.t -> Nav.inline_action_kind -> Discord_reply_store.attempt option

val discord_reply_fields : Discord_reply_store.attempt option -> Model.inline_modal_state -> Model.modal_form_field list

val discord_reply_unknown_delivery : Say.t
(** What the reply form says about a way to send that is not offered. *)

val discord_reply_files :
  Model.t -> Nav.inline_action_kind -> Discord_reply_store.file list
(** The files on the open reply form of this workspace. *)

val attach_to_discord_reply :
  now:Clock.Mono.t ->
  Model.t ->
  Model.inline_modal_state ->
  name:string ->
  upload:(Cmd.attachment_upload_target -> Cmd.t) ->
  Model.t * Cmd.t list
(** Puts one uploading file on the open reply form and runs the composer's
    upload command for it. *)

val finish_discord_reply_upload :
  upload_id:string ->
  (Wire_attachment.t, string) result ->
  Model.t ->
  bool * Model.t
(** [false] when no file on the reply form waits for this upload. *)

val remove_from_discord_reply :
  now:Clock.Mono.t -> Model.t -> Model.inline_modal_state -> Model.t * Cmd.t list
(** Takes one file off the reply form, or drops an operation the server has no
    record of. *)

val discord_reply_form :
  Model.t -> Nav.inline_action_kind ->
  (Wire_discord_reply.target * Wire_common.expected_workspace) option
(** The target and workspace of a reply form that names the workspace in view.
    *)
