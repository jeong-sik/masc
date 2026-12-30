(** Preference changes all edit the same runtime.toml. Preview them locally,
    send one at a time, and keep at most one waiting choice per field. *)

open Masc_tui_core
open Masc_tui_protocol

type t
type submission = private { id : int; change : Wire_config.tui_preference_change }

val empty : t
val busy : t -> bool
val generation : t -> int
val accepts_read : generation:int -> t -> bool

type board_preview = No_preview | Saving of Wire_board.board_sort | Local_choice
type preview = {
  prior_theme : Theme.preset option;
  prior_language : Say.lang option;
  board : board_preview;
}

val choose :
  theme:Theme.preset -> lang:Say.lang -> sort:Wire_board.board_sort ->
  Wire_config.tui_preference_change -> t -> t * submission option

val choose_local_sort : t -> t
(** A Board shortcut supersedes any waiting Settings preview on screen.
    It never creates a preference write. *)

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

val observe : Wire_config.tui_preferences -> t -> t * bool * preview
(** For an accepted read, return whether it still matches the confirmed changes.
    Each expectation is consumed by the first observation after the write. *)
