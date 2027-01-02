(** Recorded facts for one piece. Reading them neither advances the
    channel nor chooses how the clock classifies its sound. *)

type purpose = Transition | Reading_break | Fallback

type station_play = {
  category : string;  (** The station's label, for the material catalogue. *)
  slot : float option;  (** [None] for an unscheduled play. *)
  purpose : purpose;
}

type t = {
  station_play : station_play option;  (** [None] without a station play. *)
  reading_play : bool;  (** The piece has a reading record. *)
  song_selected : bool;  (** The reading song marker names this piece. *)
  reading_intro : bool;  (** The introduction named by the channel is this piece. *)
  news : bool;  (** At least one newsroom item names this piece. *)
  is_fill : bool;  (** The station or standby marked it as fill. *)
}

val read : Radio_store_database.t -> Radio_store_piece.kept -> (t, string) result
(** Read the links of this piece together. A missing piece, inconsistent
    channel or ambiguous single-valued record is an error. *)
