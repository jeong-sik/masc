(** Derived working context. Original queue entries remain execution authority. *)
type source = { reference : string; content : Yojson.Safe.t }
type completeness = Current | Needs_reconsideration
type pocket = { id : string; merge_contexts : string list; sources : string list; context : string; next_steps : string list; completeness : completeness }
type snapshot = { generation : string; revision : int; execution_basis : string option; sources : source list; pockets : pocket list }
type version = string * int
type retract_sources_error =
  | Retract_sources_empty
  | Retract_source_reference_empty of { index : int }
  | Retract_source_reference_duplicate of string
  | Retract_snapshot_not_found
  | Retract_snapshot_sha256_invalid
  | Retract_snapshot_conflict of
      { expected_version : version
      ; observed_version : version option
      ; expected_snapshot_sha256 : string
      ; observed_snapshot_sha256 : string option
      }
  | Retract_source_not_found of string
  | Retract_sources_persistence_failed of string
type input =
  { sources : source list
  ; previous : snapshot option
  ; unavailable : string list
  ; withheld : string list
      (** Sources that were read but are not shown: Board policy (pending
          routing or unauthorized Direct access), or a stored event record
          that no longer decodes. Unlike [unavailable] store read failures,
          withheld sources never stall working-context commits or
          empty-context checks. *)
  ; execution_basis : string option
  }
val version : snapshot -> version
val empty : input
val source_of_event : Keeper_event_queue_state.pending_selection -> source
val stimulus_of_source : source -> (Keeper_event_queue.stimulus, string) result option
(** The queue event {!source_of_event} stored in this source. [None] for a
    source that is no queue event (a chat input); [Some (Error _)] for an
    event source whose content no longer decodes. *)

val source_of_chat : Keeper_chat_operation.t -> source
val public_source : source -> source
(** Prompt and review projection without private Slack registration data. *)

val prompt_json : input -> Yojson.Safe.t
val pockets_of_json : sources:source list -> Yojson.Safe.t -> (pocket list, string) result
val select : input -> Yojson.Safe.t -> (pocket list, string) result
val pockets_to_json : pocket list -> Yojson.Safe.t
val snapshot_json : snapshot -> Yojson.Safe.t
(** Exact stored projection, including the original execution routes. *)

val public_snapshot_json : snapshot -> Yojson.Safe.t
(** Display copy for the Admin inventory. The snapshot digest and source
    references still identify the unmodified stored version. *)

val filename_suffix : string
(** [<keeper_id><filename_suffix>] is the snapshot file in the config
    [keepers/] directory. *)
val path : keepers_dir:string -> keeper_id:string -> string
val read_committed_file : string -> (snapshot option, string) result
(** The committed snapshot in this file. An absent file and bytes that do not
    decode are [Ok None]: {!read_for_update} quarantines such bytes and
    rebuilds from the original inputs. A read failure is [Error]. *)
val read : keepers_dir:string -> keeper_id:string -> (snapshot option, string) result
val read_with_snapshot_sha256 : keepers_dir:string -> keeper_id:string ->
  ((snapshot * string) option, string) result
(** One decoded snapshot paired with the lowercase SHA-256 of its exact stored
    bytes, suitable for the source-retraction generation+revision+hash CAS. *)
val snapshot_sha256 : snapshot -> string
(** SHA-256 of the exact canonical bytes the writer stores for [snapshot]. *)
val read_for_update : keepers_dir:string -> keeper_id:string -> (snapshot option, string) result
(** Invalid derived bytes are quarantined under their content hash while the
    file lock is held. IO failures never authorize replacing a snapshot. *)
val commit : ?observed_sources:source list -> ?execution_basis:string -> keepers_dir:string -> keeper_id:string -> expected_version:version option ->
  sources:source list -> pocket list -> (snapshot, string) result
val commit_with : store:(snapshot -> (unit -> (snapshot, string) result) -> ('a, string) result) ->
  ?observed_sources:source list -> ?execution_basis:string ->
  keepers_dir:string -> keeper_id:string -> expected_version:version option ->
  sources:source list -> pocket list -> ('a, string) result
(** [store candidate write] runs under the version lock after validation
    and preparation. It may acquire the projection locks before choosing
    to write. Call [write] at most once, only within [store]. *)
val settle_empty_if :
  ?execution_basis:string ->
  keepers_dir:string ->
  keeper_id:string ->
  expected_version:version option ->
  confirm_empty:(unit -> bool) ->
  unit ->
  (snapshot option, string) result
(** Settle a non-empty snapshot to empty under the working-context file lock,
    calling [confirm_empty ()] while the lock is held. Returns [Ok None] if no
    snapshot is stored, pockets are already empty, or [confirm_empty ()] is
    [false]. *)
(** Exact generation+revision CAS. Explicit merge targets preserve stable pocket
    identity and their prior sources without replaying raw inputs to the model.
    Unselected members survive as Needs_reconsideration with no action advice.
    After the write, each removed event record that no longer decodes is logged
    with its reference and the decoder's error. *)
val retract_sources : keepers_dir:string -> keeper_id:string -> expected_version:version ->
  expected_snapshot_sha256:string ->
  source_references:string list -> (snapshot, retract_sources_error) result
(** Remove a non-empty set of exact source references under the working-context
    file lock and generation+revision+exact-byte SHA-256 CAS. Every reference
    must exist or the snapshot is unchanged. Pockets untouched by the removed
    references are preserved; a pocket that loses some sources becomes
    [Needs_reconsideration] with empty [next_steps], and one that loses all of
    them is removed. *)
val render : input -> (string option, string) result
(** Advice requires matching source and execution-progress evidence. Missing
    managed guidance is an explicit [Error]; no previous pockets is [Ok None]. *)
