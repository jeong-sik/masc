open Masc_tui_core
open Masc_tui_protocol

type t
type attempt

type upload =
  | Uploading
  | Uploaded of Wire_attachment.t
  | Upload_failed of Say.t

type file = { upload_id : string; name : string; upload : upload }
(** One file on the open reply form. *)

type held_back =
  | Not_composable
  | Upload_running
  | Upload_broken
  | Unsendable of Wire_discord_reply.body_error
(** Why the open reply form sends nothing. *)

val empty : t
val find : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.target -> t -> attempt option

(** {2 The open reply form}

    One reply form is open at a time. Its files stay across a connection change,
    marked as failed, so the reply is held until the operator takes them off. *)

val open_form : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.target -> t -> t
(** Starts the form of this target. It holds the files of a reply the server
    refused at its first send, and nothing otherwise. *)

val close_form : t -> t
val files : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.target -> t -> file list

val begin_upload : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.target -> name:string -> t -> (t * string) option
(** Puts an uploading file on the form and names its upload. [None] while an
    operation of this target is unresolved. *)

val finish_upload : epoch:Epoch.t -> upload_id:string -> (Wire_attachment.t, string) result -> t -> t option
(** Settles the file that waits for this upload. [None] when no file on the form
    waits for it. *)

val remove_file : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.target -> t -> (t * file) option
(** Takes off the newest failed file, or the newest file when none failed. *)

(** {2 Operations} *)

val compose :
  epoch:Epoch.t ->
  workspace:Wire_work.expected_workspace ->
  Wire_discord_reply.target ->
  content:string ->
  delivery:Wire_discord_reply.delivery ->
  t ->
  (t * Wire_discord_reply.request, held_back) result
(** A new operation that carries [content] and every file on the form. A file
    still uploading or failed holds the reply back. *)

val resume : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.target -> t -> (t * Wire_discord_reply.request) option
(** The next request of the unresolved operation: a resend of exactly what it
    sent, or a read of its receipt. [None] while a request is in flight or when
    no operation is unresolved. *)

val observe : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.request -> (Wire_discord_reply.state, [ `Absent | `Unobserved of Say.t | `Rejected of Say.t ]) result -> t -> t option

val can_discard : attempt option -> bool
(** [true] only after the server answered that it has no record of the
    operation. *)

val discard : epoch:Epoch.t -> workspace:Wire_work.expected_workspace -> Wire_discord_reply.target -> t -> (t * Wire_discord_reply.body option) option
(** Drops an operation {!can_discard} allows. The form takes its files back, and
    the result carries what it sent when this connection still holds it. *)

val target_of_form : Nav.inline_action_kind -> (Wire_discord_reply.target * Wire_work.expected_workspace) option
val can_compose : attempt option -> bool
val status : attempt -> [ `Delivered | `Failed | `Pending ] * Say.t

val rejected_body : attempt option -> Wire_discord_reply.body option
(** What a reply the server refused at its first send had sent. *)

(** {2 The two fields of the reply form} *)

val content_field : string
val delivery_field : string
val delivery_value : Wire_discord_reply.delivery -> string
val delivery_values : string list
val delivery_of_value : string -> Wire_discord_reply.delivery option
