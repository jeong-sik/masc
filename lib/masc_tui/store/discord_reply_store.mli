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
val find : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.target -> t -> attempt option

(** {2 The open reply form}

    One reply form is open at a time. Its files stay across a connection change,
    marked as failed, so the reply is held until the operator takes them off. *)

val open_form : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.target -> t -> t
(** Starts the form of this target. It holds the files of a reply the server
    refused at its first send, and nothing otherwise. *)

val close_form : t -> t
val files : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.target -> t -> file list

val begin_upload : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.target -> name:string -> t -> (t * string) option
(** Puts an uploading file on the form and names its upload. [None] while an
    operation of this target is unresolved. *)

val finish_upload : epoch:Epoch.t -> upload_id:string -> (Wire_attachment.t, string) result -> t -> t option
(** Settles the file that waits for this upload. [None] when no file on the form
    waits for it. *)

val remove_file : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.target -> t -> (t * file) option
(** Takes off the newest failed file, or the newest file when none failed. *)

(** {2 Operations} *)

val compose :
  epoch:Epoch.t ->
  workspace:Wire_common.expected_workspace ->
  Wire_discord_reply.target ->
  content:string ->
  delivery:Wire_discord_reply.delivery ->
  t ->
  (t * Wire_discord_reply.request, held_back) result
(** A new operation that carries [content] and every file on the form. A file
    still uploading or failed holds the reply back. *)

val resume : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.target -> t -> (t * Wire_discord_reply.request) option
(** The next request of the unresolved operation: a resend of exactly what it
    sent, or a read of its receipt. [None] while a request is in flight or when
    no operation is unresolved. *)

val observe : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.request -> (Wire_discord_reply.state, [ `Absent | `Unobserved of Say.t | `Rejected of Say.t ]) result -> t -> t option

type discard_outcome =
  | Refills_form  (** The form takes back the text and files it sent. *)
  | Empties_form  (** Nothing is kept: the connection changed after the send. *)

val discard_outcome : attempt option -> discard_outcome option
(** [Some _] only after the server answered that it has no record of the
    operation and the operation will never be sent again. An operation that can
    still be resent is not offered: the resend carries the same operation id, so
    a request that reaches the server late cannot post the reply twice. *)

val can_discard : attempt option -> bool

val can_resend : attempt option -> bool
(** [true] when the server has no record of the operation and Enter resends
    exactly what it sent. *)

val discard : epoch:Epoch.t -> workspace:Wire_common.expected_workspace -> Wire_discord_reply.target -> t -> (t * Wire_discord_reply.body option) option
(** Drops an operation {!can_discard} allows. The form takes its files back, and
    the result carries what it sent when this connection still holds it. *)

val target_of_form : Nav.inline_action_kind -> (Wire_discord_reply.target * Wire_common.expected_workspace) option
val can_compose : attempt option -> bool
val status : attempt -> [ `Delivered | `Failed | `Pending ] * Say.t

val refused_body : attempt option -> Wire_discord_reply.body option
(** What a reply the server refused had sent: a refused first send, or a receipt
    that says Discord refused it. Nothing was posted, so the form takes it back. *)

(** {2 The two fields of the reply form} *)

type field = Content | Delivery

val field_key : field -> string
val field_of_key : string -> field option
val delivery_value : Wire_discord_reply.delivery -> string
val delivery_values : string list
val delivery_of_value : string -> Wire_discord_reply.delivery option

val cycle_delivery : delta:int -> string -> string option
(** The next way to send. [None] for a value that names none. *)
