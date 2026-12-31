(** Durable local receipt for an admitted passive Discord item, until
    its exact transcript slot has been committed or confirmed. *)

val database_name : string
(** The inbox's SQLite file, beside the transcripts in
    {!Keeper_chat_store.chat_dir}. *)

val journal_name : string
(** SQLite's rollback journal of that file, there while a write runs. *)

val decode_live_blob_references_json : string -> (Yojson.Safe.t option, string) result
(** The payload of every pending row of the inbox at this path, for
    {!Tool_blob_maintenance}'s scan. An admitted text is only here until its
    transcript slot is committed, so a blob it names has no other owner.
    Opens the file read-only. An absent or not yet initialized file is
    [Ok None]. A file SQLite cannot read, and a payload that is not JSON, are
    [Error]. *)

type item = Message | Reaction of { user_id : string; emoji : string }

type scope =
  | All
  | One of { conversation_id : string; message_id : string; item : item }
  | Before of { conversation_id : string; trigger_message_id : string }

type receipt = Retained | Already_pending
type replay_outcome = Replayed | Owner_changed

type message =
  { surface : Surface_ref.t
  ; display_name : string option
  ; content : string
  }

type admission_error = Unavailable of string | Incompatible of string

type attention =
  { author_is_user_message : bool
  ; prepare : redact:(string -> string) -> message ->
      refresh:(string -> string) -> (message, admission_error) result
  ; reauthorize : unit -> (unit, admission_error) result
  ; confirm : unit -> (unit, string) result
  }
(** [prepare] receives a redacted message. Its returned admission must
    capture only redacted facts, never the redactor or a gateway payload.
    [refresh] applies the current policy again after a delay.
    [reauthorize] checks the current binding before a deferred admission.
    [confirm] checks a previously admitted original without recording it. *)

val event_id : conversation_id:string -> message_id:string -> item -> string
(** Identity shared by the transcript and ingress replay for this item. *)

val capture_keeper :
  base_path:string -> keeper_name:string -> (unit -> (unit, string) result)
(** Check the same stable Keeper ID on each use. Older metadata without
    an ID matches only another such read. Missing or unreadable metadata
    cannot authorize the gateway. [Error] says why the check failed. *)

type active_admission = May_record | Confirm_only
type active_message

val active_message :
  base_path:string -> keeper_name:string ->
  capture_owner:(unit -> unit -> (unit, string) result) ->
  conversation_id:string -> message_id:string -> active_message
(** Capture the passive claim and transcript lifetime before the owner
    lookup can yield. [capture_owner ()] returns a fresh recipient check. *)

val active_current : active_message -> (unit, string) result
(** Recheck the receiving Keeper and binding after admission, including
    delayed receipt and reply attempts. [Error] says why the message is no
    longer theirs to take. *)

val with_active_admission :
  active_message -> (active_admission -> ('a, string) result) -> ('a, string) result
(** Serialize the decision and attention write for a turn or wake with
    passive receipt and replay. A changed owner or a removal reservation
    prevents even confirmation. A message held at either point permits
    only recovery of an existing original. Dispatch, transcript writes and
    replies run after the callback returns, as they can require replay. *)

val until_purged : base_path:string -> keeper_name:string -> (unit -> bool)
(** Capture the current local transcript lifetime. A successful purge invalidates
    outstanding admission callbacks even when the Keeper name is reused. *)

val retain :
  base_path:string ->
  keeper_name:string ->
  current_owner:(unit -> bool) ->
  attention:attention ->
  conversation_id:string ->
  message_id:string ->
  surface:Surface_ref.t ->
  author_id:string ->
  display_name:string option ->
  content:string ->
  (receipt, string) result
(** Check [current_owner] under the Keeper lifecycle and replay locks.
    A deferred candidate remains distinct from an admitted transcript
    receipt. In-process callbacks also support scoped history reads and
    a temporary SQLite failure. An incompatible original is refused. *)

val retain_reaction :
  base_path:string ->
  keeper_name:string ->
  current_owner:(unit -> bool) ->
  conversation_id:string ->
  message_id:string ->
  surface:Surface_ref.t ->
  user_id:string ->
  display_name:string option ->
  emoji:string ->
  content:string ->
  (receipt, string) result
(** Retain a non-waking reaction. Its identity includes the account and emoji
    and preserves the address of the existing transcript slot on redelivery. *)

val replay :
  base_path:string -> keeper_name:string -> scope:scope -> (unit, string) result
(** Retry the selected unstored items in one SQLite transaction, then
    attempt each durable receipt in admission order. Transcript writes run
    outside a database transaction. A proven replacement retires the old
    Keeper's items without projecting them. Missing or unreadable metadata
    leaves them pending. Receipts predating owner attribution stay in the
    database until purge, outside replay and [pending_keepers]. Successfully confirmed transcript rows
    settle together when SQLite is available. On an admission failure, the
    pass may still project durable items and leaves their receipts for
    settlement on a later pass. *)

val replay_if_owned :
  base_path:string ->
  keeper_name:string ->
  scope:scope ->
  current_owner:(unit -> bool) ->
  (replay_outcome, string) result
(** Replay only while the owner still matches. The check runs under the same
    lock as transcript purge. [Owner_changed] means the replay was skipped. *)

(** Unconfirmed admissions share the inbox's durable first-write identity
    and purge boundary. They are never passive transcript receipts. *)
module Deferred : sig
  type candidate =
    { item : Keeper_external_attention.item
    ; activity_text : string
    ; authored_text : string option
    ; binding : Channel_gate_discord_binding.row
    ; user_message : bool
    }
  type t
  val hold : base_path:string -> message_id:string -> candidate -> (unit, string) result
  val pending : base_path:string -> keeper_name:string -> ?event_id:string -> unit ->
    (t list, string) result
  val message_id : t -> string
  val candidate : t -> candidate
  val mask : base_path:string -> candidate -> candidate
  val current : base_path:string -> t -> (bool, string) result
  val retire : base_path:string -> t -> (unit, string) result
end

val pending_keepers : base_path:string -> (string list, string) result
(** Keepers with durable receipts or redacted messages awaiting attention
    or storage. An unreadable store returns an error. *)

val purge :
  base_path:string -> keeper_name:string -> remove_transcript:(unit -> ('a, string) result) ->
  ('a, string) result
(** Delete pending receipts under the replay lock before removing the matching
    transcript. Called by the quiesced Keeper cleanup. *)

module For_testing : sig
  val forget_callbacks : base_path:string -> keeper_name:string -> unit
  val path : base_path:string -> string
  (** The owned SQLite file, for fixture fault injection. *)
end
