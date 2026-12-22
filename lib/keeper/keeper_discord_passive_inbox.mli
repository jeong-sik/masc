(** Durable local receipt for an admitted passive Discord item, until
    its exact transcript slot has been committed or confirmed. *)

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

val capture_keeper : base_path:string -> keeper_name:string -> (unit -> bool)
(** Check the same stable Keeper ID on each use. Older metadata without
    an ID matches only another such read. Missing or unreadable metadata
    cannot authorize the gateway. *)

type active_admission = May_record | Confirm_only
type active_message

val active_message :
  base_path:string -> keeper_name:string -> capture_owner:(unit -> unit -> bool) ->
  conversation_id:string -> message_id:string -> active_message
(** Capture the passive claim and transcript lifetime before the owner
    lookup can yield. [capture_owner ()] returns a fresh recipient check. *)

val active_current : active_message -> bool
(** Recheck the receiving Keeper and binding after admission, including
    delayed receipt and reply attempts. *)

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
    Only an admitted original can reach SQLite or the transcript. When the
    log is unavailable, the first prepared admission waits in process until
    matching redelivery or scoped replay. An incompatible original is refused.
    Process exit loses any retry that has yet to reach durable storage. *)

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
(** Admit the selected messages that wait for a readable log, up to the first
    one it still refuses. A message whose channel's binding changed while it
    waited is dropped, which is not a failure of the replay.
    Retry the selected unstored items in one SQLite transaction, then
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

val pending_keepers : base_path:string -> (string list, string) result
(** Keepers with durable receipts or redacted messages awaiting attention
    or storage. An unreadable store returns an error. *)

val purge :
  base_path:string -> keeper_name:string -> remove_transcript:(unit -> ('a, string) result) ->
  ('a, string) result
(** Delete pending receipts under the replay lock before removing the matching
    transcript. Called by the quiesced Keeper cleanup. *)

module For_testing : sig
  val path : base_path:string -> string
  (** The owned SQLite file, for fixture fault injection. *)
end
