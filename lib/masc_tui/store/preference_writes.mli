(** Preference changes all edit the same runtime.toml. Preview them locally,
    send one at a time, and keep at most one waiting choice per field. *)

open Masc_tui_protocol

type t
type submission = private { id : int; change : Wire_config.tui_preference_change }

val empty : t
val busy : t -> bool
val generation : t -> int
val awaiting_board_sort : t -> bool
(** Whether an accepted read needs to reconcile a board sort chosen for persistence. *)
val accepts_read : generation:int -> t -> bool

val choose : Wire_config.tui_preference_change -> t -> t * submission option

type confirmation = {
  disk_unconfirmed : bool;
  lock_unconfirmed : bool;
}

type 'error step =
  | Send of submission
  | Confirmed of confirmation
  | Unconfirmed of { error : 'error; unsent : bool }

val settle :
  submission ->
  (Wire_config.tui_preference_receipt, 'error) result ->
  t -> (t * 'error step) option
(** Ignore old answers. If a write cannot be confirmed, stop the queue
    and read the file again before making any claims about its contents. *)

val observe : Wire_config.tui_preferences -> t -> t * bool
(** For an accepted read, return whether it still matches the confirmed changes.
    Each expectation is consumed by the first observation after the write. *)
