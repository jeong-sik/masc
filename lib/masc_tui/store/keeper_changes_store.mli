(** Per-Keeper checkout-grouped [since_fork] changed files store.

    Checkouts are keyed by Keeper name; per-folder changes are keyed by
    [(keeper_name, folder_path)]. Every reply is guarded by epoch (outer HTTP
    guard + {!leave_old_epoch}), active Keeper name, opened/known folder path,
    an outstanding generation (never reused for a pruned folder), and the
    checkout root named by a successful answer. *)

open Masc_tui_core
open Masc_tui_protocol

module String_map : Map.S with type key = string
module String_set : Set.S with type elt = string

module Folder_key : sig
  type t = {
    keeper : string;
    folder : string;
  }

  val compare : t -> t -> int
  val equal : t -> t -> bool
end

module Folder_map : Map.S with type key = Folder_key.t

type 'a slot_entry = {
  slot : 'a Observed.t;
  generation : int;
}

type checkouts_entry = Wire_keeper_git_changes.work_folders slot_entry

type changes_entry = Wire_keeper_git_changes.folder_changes slot_entry

type keeper_ui_state = {
  opened_folders : String_set.t;
  auto_opened : bool;
      (** [false] until checkouts first land for this Keeper; when exactly one
          checkout exists, it auto-opens once. *)
  selected_index : int;
}

type t = {
  checkouts : checkouts_entry String_map.t;
  changes : changes_entry Folder_map.t;
  ui : keeper_ui_state String_map.t;
  epoch_generation_floor : int;
  max_generation : int;
}

type apply_result =
  | Applied of t
  | Stale_ignored of t
      (** Reply was rejected by a staleness guard. When the discarded reply
          matched the slot's current generation, its [Loading]/[Reading]
          reservation is released via [Observed.answer_not_ready] so returning
          to the Keeper or folder fetches cleanly instead of hanging. *)

type list_row =
  | Row_folder of {
      folder : Wire_keeper_git_changes.work_folder;
      opened : bool;
    }
  | Row_uncommitted_file of {
      folder : string;
      file : Wire_keeper_git_changes.uncommitted_kind Wire_keeper_git_changes.changed_file;
    }
  | Row_committed_file of {
      folder : string;
      default_branch : string;
      fork : string;
      file : Wire_keeper_git_changes.change_kind Wire_keeper_git_changes.changed_file;
    }

type checkouts_view_state =
  | Checkouts_pending
  | Checkouts_absent
  | Checkouts_failed of Observed.failure
  | Checkouts_empty_complete
  | Checkouts_empty_incomplete
  | Checkouts_listed of Wire_keeper_git_changes.work_folders

val checkouts_view_state : keeper:string -> t -> checkouts_view_state
(** Classify the Keeper's checkouts slot so views distinguish an empty complete
    scan from an empty incomplete ([complete = false]) scan without collapsing
    the latter into "no checkouts exist". *)

val empty : t

val checkouts_for :
  keeper:string -> t -> Wire_keeper_git_changes.work_folders Observed.t

val changes_for :
  keeper:string -> folder:string -> t -> Wire_keeper_git_changes.folder_changes Observed.t

val opened_folders_for : keeper:string -> t -> string list

val is_folder_open : keeper:string -> folder:string -> t -> bool

val selected_index_for : keeper:string -> t -> int

val next_checkouts_generation : keeper:string -> t -> int

val next_changes_generation : keeper:string -> folder:string -> t -> int

val reserve_checkouts :
  keeper:string -> generation:int -> read:Observed.read -> t -> t

val reserve_changes :
  keeper:string -> folder:string -> generation:int -> read:Observed.read -> t -> t

val is_current_checkouts :
  active_keeper:string option -> keeper:string -> generation:int -> t -> bool

val is_current_changes :
  active_keeper:string option ->
  keeper:string ->
  folder:string ->
  generation:int ->
  t ->
  bool

val release_stale_checkouts :
  active_keeper:string option -> keeper:string -> generation:int -> t -> t
(** Release an in-flight checkouts reservation when a matching-generation reply
    is discarded because the target Keeper is no longer active. Older
    generations leave the current reservation intact. *)

val release_stale_changes :
  active_keeper:string option ->
  keeper:string ->
  folder:string ->
  generation:int ->
  t ->
  t
(** Release an in-flight folder-changes reservation when a matching-generation
    reply is discarded because the target Keeper or folder is no longer active.
    Older generations leave the current reservation intact. *)

val apply_checkouts :
  observed_at:Clock.Mono.t ->
  active_keeper:string option ->
  keeper:string ->
  generation:int ->
  Wire_keeper_git_changes.work_folders ->
  t ->
  apply_result

val fail_checkouts :
  active_keeper:string option ->
  keeper:string ->
  generation:int ->
  settle:(Wire_keeper_git_changes.work_folders Observed.t ->
          Wire_keeper_git_changes.work_folders Observed.t) ->
  t ->
  apply_result

val apply_changes :
  observed_at:Clock.Mono.t ->
  active_keeper:string option ->
  keeper:string ->
  folder:string ->
  generation:int ->
  Wire_keeper_git_changes.folder_changes ->
  t ->
  (apply_result, string) result
(** A current answer naming another checkout is a read failure. Older
    replies are ignored, including a second answer for a settled read. *)

val fail_changes :
  active_keeper:string option ->
  keeper:string ->
  folder:string ->
  generation:int ->
  settle:(Wire_keeper_git_changes.folder_changes Observed.t ->
          Wire_keeper_git_changes.folder_changes Observed.t) ->
  t ->
  apply_result

val toggle_folder : keeper:string -> folder:string -> t -> t * bool
(** Toggle [folder] open or closed for [keeper]. Returns [(next, now_opened)]. *)

val list_rows : keeper:string -> t -> list_row list
(** Selectable rows in display order for [keeper]. *)

val selected_row : keeper:string -> t -> list_row option

val move_selection : keeper:string -> delta:int -> t -> t

val mark_stale_all : t -> t

val leave_old_epoch : t -> t
(** Clear in-flight reads and cached entries across an epoch change while
    advancing the generation floor monotonically. *)
