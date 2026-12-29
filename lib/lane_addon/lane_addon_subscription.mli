(** Subscriptions publish references, never original source bodies. When
    [wake] is [false] (the default when omitted on input), a subscription never
    wakes its Keeper; when [wake] is [true], the server's save and observation
    observers may enqueue an idempotent one-shot [masc.keeper_wake] schedule
    for each of {!unread_wake_candidates}.
    Read receipts and explicit acknowledgements are distinct from semantic use.
    An unreadable producer phase cannot authorize reading or acknowledgement.
    Cursor bytes and their exact parent are strictly synced before accepting a
    position, including after restart. A post-rename write failure reports
    [acknowledged=false], [published=true], and unconfirmed durability. Retrying
    exactly the current receipt revalidates its output and does not consume the
    next receipt. These guarantees concern process restart, not power loss. *)
type subscription = {
  keeper_name : string;
  run_id : string;
  installation_id : string;
  output_id : string;
  wake : bool;
}
type wake_candidate = {
  subscription : subscription;
  instance_id : string;
  after_sequence : int;
  latest_sequence : int;
}
type operation = Inspect | Save | Read | Acknowledge
type publication = Durable | Unconfirmed of string
type error =
  | Policy_rejected of string
  | Request_rejected of string
  | Authorization_unread of string
      (** Whether the caller has access was not judged, because the
          authorization records cannot be trusted. Nothing was changed. *)
val error_to_string : error -> string
val operation_of_args : Yojson.Safe.t -> (operation, string) result
(** The [operation] field of a request: [inspect], [save], [read] or
    [acknowledge]. Any other value, or none, is an error. *)
val filename : string
(** The subscription file below the config root. *)
val cursors_directory : string
(** The directory below the Lane Add-on store root that keeps, per subscription,
    the last position its Keeper acknowledged. *)
val key : subscription -> string
(** Deterministic SHA-256 identity derived strictly from the 4-tuple
    [(keeper_name, run_id, installation_id, output_id)]. Toggling [wake]
    preserves both {!key} and the persisted cursor receipt file. *)
val json : subscription -> Yojson.Safe.t
val decode : Yojson.Safe.t -> (subscription, string) result
(** Omitted [access] is unauthenticated; caller text cannot grant private ownership. *)
val dispatch : ?access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller -> config:Workspace.config -> caller:string -> operation:operation ->
  Yojson.Safe.t -> (Yojson.Safe.t, error) result
(** [caller] selects a subscription; only explicit, verified [access] grants
    its private read or update authority. The default is unauthenticated. *)
val add : access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller -> config:Workspace.config ->
  caller:string -> replaces:subscription option -> subscription -> (publication option, error) result
(** {!dispatch} with [Save] of the rows [Inspect] shows this caller and this
    one, in place of the row of the same {!key}. [Ok None]: that row is not
    [replaces], and nothing was saved. A file that changes in between is a
    revision conflict. [Some (Unconfirmed reason)] means the new document
    was published, but the sync of its parent directory failed. *)
val observe : config:Workspace.config -> keeper_name:string -> (Yojson.Safe.t, string) result
val unread_wake_candidates : config:Workspace.config -> (wake_candidate list, string) result
(** Subscriptions with [wake = true] that have an unread observation selecting
    other rows than the acknowledged one, as {!Lane_addon_types.changed_outputs}
    compares them, also when the newest one selects the acknowledged rows
    again. An observation that repeats the acknowledged rows stays unread and
    makes no candidate. Nothing acknowledged from the current worker counts as
    no rows, and an observation that cannot be read back counts as changed.
    What was compared is kept in memory, so a call reads the observations that
    came since the last call, and the acknowledged one to compare them with.
    Each subscription is evaluated under its Keeper's own read authority.
    Unauthorized, stopped, or unreadable producers are skipped individually
    without masking healthy ones. A failed cursor sync leaves the affected
    subscription unavailable. A manual worker (absent or null configuration)
    has no declaration to publish for. [Error] if a declared binding has an
    ambiguous or incomplete address, a file does not identify its instance,
    the store is unreadable, or nobody's access can be judged
    ({!Authorization_unread}). *)
val active_wake_subscription_keys : config:Workspace.config -> (string list, string) result
(** Deterministic 4-tuple {!key} values for currently configured subscriptions
    with [wake = true] whose subscribing Keeper resolves to a readable turn
    caller. Used to withdraw stale pending wakes when [wake] is disabled, a
    subscription is removed, or Keeper authority is revoked. [Error] when
    nobody's access can be judged ({!Authorization_unread}), which withdraws
    none. *)
val with_wake_choice :
  config:Workspace.config -> subscription_key:string -> (active:bool -> 'a) -> ('a, string) result
(** Check the saved choice and the Keeper's own turn authority at the point
    of a schedule change. Saves wait for the callback and vice versa. The
    callback must not save subscriptions or wait for a Keeper intake.
    An unreadable decision runs no callback. *)

val configured : config:Workspace.config -> (subscription list, string) result
(** The saved subscriptions, in the file's order, for a screen that shows who
    subscribes to what. It reads the subscription file and nothing else: no
    cursor is read or moved, no producer is asked, and no wake is enqueued.
    [Ok []] when the file is not there. [Error] when it is there and does not
    read as subscriptions. It says nothing about whether a row's Keeper may
    read its producer; {!dispatch} with [Inspect] answers that. *)
val install_save_observer : (config:Workspace.config -> unit) -> unit
(** Invoked after a published [Save] releases both locks. A visible but
    unsynced document also changes the desired wake settings. *)
val render : (Yojson.Safe.t, string) result -> string option
val handle : ?access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller -> config:Workspace.config -> caller:string -> Yojson.Safe.t -> (Yojson.Safe.t, error) result
val handle_attributed : ?access:Lane_addon_sources.access -> keeper_caller:Keeper_access.caller -> config:Workspace.config -> caller:string -> Yojson.Safe.t ->
  (Yojson.Safe.t * (string * string) option, error) result
(** {!handle}, with the installation and the output a [Read] handed over. *)

module For_testing : sig
  val handle :
    ?access:Lane_addon_sources.access ->
    keeper_caller:Keeper_access.caller ->
    replace_file:(string -> string -> (unit, Fs_compat.atomic_replace_failure) result) ->
    sync_file:(Unix.file_descr -> unit) -> sync_parent:(Unix.file_descr -> unit) ->
    config:Workspace.config -> caller:string -> Yojson.Safe.t -> (Yojson.Safe.t, error) result
  val observe : sync_file:(Unix.file_descr -> unit) -> sync_parent:(Unix.file_descr -> unit) ->
    config:Workspace.config -> keeper_name:string -> (Yojson.Safe.t, string) result
  val unread_wake_candidates : sync_parent:(Unix.file_descr -> unit) ->
    config:Workspace.config -> (wake_candidate list, string) result
end
