(** Direct, occurrence-scoped fact transitions. A successor carries the source
    of its displayed body independently from the ID established by the removal. *)
type range = Librarian_history_window.range = Time of float * float | Revisions of int * int
type position =
  { seq : int option
  ; revision : int option
  ; at : float
  ; source : Keeper_memory_os_current_types.source option
  }

type relation = Revision | Program_revision | Program_absorption [@@deriving enumerate]
type body_source = Same_commit | Held_before | Current_snapshot | Archived_fact [@@deriving enumerate]
type event =
  | Added of Keeper_memory_os_types.fact
  | Updated of { before : Keeper_memory_os_types.fact; after : Keeper_memory_os_types.fact;
                 relation : relation; body_source : body_source }
  | Successor_unavailable
      (** A fact gave way to one that is no longer known. *)
  | Removed of { fact : Keeper_memory_os_types.fact; reason : string option; missing : string list option }

type gap = { first_seq : int; last_seq : int }
type t =
  { events : (position * event) list
  ; ticks : Librarian_memory_change.t list
  ; gaps : gap list
  ; unsequenced_in_range : int
  ; snapshot_ahead : bool
  ; snapshot_behind : bool
  ; events_limited : bool
  }

val project : range:range -> current:Keeper_memory_os_types.fact list -> revision:int -> Librarian_archive.history -> t

val project_window : range:range -> current:Keeper_memory_os_types.fact list -> revision:int -> Librarian_history_window.t -> t
