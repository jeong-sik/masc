val keeper_costs_max_window_minutes : int
(** The longest window {!keeper_costs} reads. *)

val keeper_costs_window_of_minutes : int -> (int, string) result
(** A window of 1 to {!keeper_costs_max_window_minutes} minutes. Outside it the
    window is refused, never clamped. *)

val keeper_costs :
  config:Workspace.config ->
  window_minutes:int ->
  (Keeper_cost_view.t, string) result
(** The cost window over the Keepers the workspace lists, read now with
    {!keeper_cost_aggregates}. [Error] is an inventory that could not be read.
    [window_minutes] is a window {!keeper_costs_window_of_minutes} accepted. *)

val keeper_cost_aggregates :
  config:Workspace.config ->
  keepers:Keeper_meta_contract.keeper_meta list ->
  window_minutes:int ->
  now_ts:float ->
  Keeper_cost_view.t
(** Each listed Keeper's metrics day files of the widest window are kept for
    the workspace between calls: a call folds only the rows each file gained
    since the last, and drops the Keepers it does not list. *)

val keeper_costs_next_change : base_path:string -> now:float -> float option
(** The earliest instant after [now] at which the default window's answer
    changes with no new row: a kept row's time or a kept day file's day
    leaving the window. [None] when nothing kept is in it. *)

val install_keeper_costs_kept_observer : (base_path:string -> unit) -> unit
(** Called after a cost read that read rows, could not read a Keeper or
    dropped one: what is kept then may change earlier than what was kept
    before. *)

module For_testing : sig
  val with_keeper_costs_refresh_hook :
    (base_path:string -> unit) -> (unit -> 'a) -> 'a
  (** Observe each coalesced workspace refresh in {!keeper_costs} before it
      scans keeper metrics stores; restores the previous hook on return or
      exception. *)
end
