(** One observation shared by the playout clock and the editorial desk.
    Both identities depend on the same effective presenter and booking. *)
type context = {
  station : Radio_station.Config.t;
  place : Radio_store_presenters.t;
  programme : string option;
      (** Playout key. Absent outside the channel's active schedule. *)
  playing : Radio_store_piece.kept option;
      (** The playing row, if any. Its end may still need settlement. *)
  at : float;
}
