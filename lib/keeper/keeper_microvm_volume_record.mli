(** Which Apple work volume a Keeper last used in this workspace, kept in
    [.masc/microvm/volumes/apple_container/<keeper>.json]. Choosing a volume,
    boot and removal read it, so that a new Keeper does not start on the files
    a removed Keeper of its name left behind.

    Decisions: docs/rfc/RFC-a-volume-without-a-known-owner-is-not-guessed.md. *)

type use_state =
  | In_use
  | Removing  (** The Keeper is gone; its volumes are not dealt with yet. *)

type used =
  { volume : string
  ; state : use_state
  ; keeper_created_at : string option
        (** [None] when a removal wrote the record and no boot had. *)
  }

type leftover_kind =
  | Superseded  (** The Keeper used it before the one it uses now. *)
  | Removed_keeper_legacy
      (** A legacy volume a removed Keeper of this name used. *)

type leftover =
  { left_volume : string
  ; kind : leftover_kind
  }

type t =
  { workspace : string  (** The folder's path when the record was written. *)
  ; used : used option
  ; leftovers : leftover list
  }

val path : base_path:string -> keeper_name:string -> string

val load : base_path:string -> keeper_name:string -> (t option, string) result
(** [Ok None] only when the file is missing. *)

val update :
  base_path:string -> keeper_name:string -> (t option -> t option) -> (unit, string) result
(** Reads, changes and writes the record, or writes nothing when it stays the
    same. A record with no volume in it is deleted. *)

val of_this_folder : base_path:string -> t option -> t option
(** [None] for a record that came with a copy of another folder: its path is
    not this one, and another folder still stands there. A moved folder keeps
    its record. *)

val left_by_removed_keeper : t option -> volume:string -> bool

val withheld : t option -> volume:string -> bool
(** Whether a new Keeper must not start on [volume]: a removed Keeper left it,
    or its removal is not finished. *)

val removal_pending : base_path:string -> t option -> string option
(** The volume of a removal to finish. [None] after the folder moved: another
    workspace may stand at the old path and use a volume of that name. *)

(** {1 Changes} *)

val in_use :
  base_path:string -> created_at:string -> volume:string -> legacy_work:string -> t option -> t

val removing : base_path:string -> found:string option -> t option -> t option
(** Marks the recorded volume, or [found] when no volume is recorded. *)

val removed :
  base_path:string -> scoped_work:string -> legacy_work:string -> t option -> t option
(** After [scoped_work] is deleted. Any other volume stays on the list. *)

val note_in_use :
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  volume:string ->
  (unit, string) result

val note_keeper_removed : base_path:string -> keeper_name:string -> (unit, string) result
(** {!removing} for a Keeper whose volumes are about to be removed. Without a
    record it writes nothing. *)
