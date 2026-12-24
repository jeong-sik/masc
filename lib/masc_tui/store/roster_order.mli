(** When each part of the Keeper roster was read, so an answer that started
    earlier cannot replace a later one. *)

open Masc_tui_core
open Masc_tui_protocol

type t

val empty : t

val observer_instance_id : t -> string option
(** The server that answered the last full roster. *)

val candle : t -> Wire_keepers_roster.candle_observation option

val has_member : keeper:string -> t -> bool
(** The last full roster accounted for every Keeper and lists this one. *)

val awaits_roster : t -> bool

val await_roster : since:Clock.Mono.t -> t -> t
(** Only a full roster read that starts at or after [since] is accepted next. *)

val admits_roster : started_at:Clock.Mono.t -> t -> bool
val admits_row : keeper:string -> started_at:Clock.Mono.t -> t -> bool

val add_row : keeper:string -> started_at:Clock.Mono.t -> Wire_keepers_roster.named_roster_row -> t -> t

val installed_row : keeper:string -> started_at:Clock.Mono.t -> before:t -> t -> bool
(** The step from [before] added this row read, including a fresh read of the
    same value. *)

type candle_reading =
  | Current_projection of t
  | Changed_projection of t
      (** The ledger became readable, unreadable or omitted: single rows read
          before this no longer apply. *)
  | Older_projection of Clock.Mono.t
      (** A later read already saw another projection, at this time. *)

val note_candle : started_at:Clock.Mono.t -> Wire_keepers_roster.candle_observation option -> t -> candle_reading

val note_roster_candle :
  observer_instance_id:string option ->
  started_at:Clock.Mono.t ->
  Wire_keepers_roster.candle_observation option ->
  t ->
  candle_reading
(** As {!note_candle}; an answer from another server starts a new order. *)

type settled = {
  order : t;
  newer_rows : (string * Wire_keepers_roster.named_roster_row) list;
      (** Single rows read after this roster started, by Keeper name. *)
  newer_row_unlisted : bool;  (** Such a row names a Keeper this roster does not list. *)
}

val settle_roster :
  observer_instance_id:string option ->
  started_at:Clock.Mono.t ->
  names:string list ->
  total:int option ->
  t ->
  settled
(** [total] is the fleet-wide count when the server did not cut the answer. *)
