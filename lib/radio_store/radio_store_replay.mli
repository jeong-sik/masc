(** Retained recordings on one station. A dedicated reader keeps long
    history queries off the connection used for playout. *)

type t
val open_ : state:string -> (t, string) result
val close : t -> unit

type discussion

type take = private {
  segment : string;
  channel : string;
  programme : string;
  position : int;
  title : string option;
  started : float;
  seconds : float;
  speaker : string option;
  panel : bool;
  discussion : discussion option;
  words : string;
  file : string;
}

type episode = private {
  key : string;
  name : string option;
  first : float;
  duration : float;
}

type marker = private {
  piece : Radio_store_piece.kept;
  at : float;
  credit : Radio_store_history.credit option;
  song : Radio_store_tracks.kept option;
}

type item = (take, marker) Radio_aircheck_laws.replay_item

val starts_exchange : item list -> bool
(** The first three public turns form a host, guest, host exchange in
    one discussion, with no intervening starts in the station log.
    Neither the internal thread nor the participants' IDs go to the page. *)

val programmes : t -> now:float -> channel:string -> (episode list, string) result
(** Newest first by broadcast order. Only a matching programme
    identity can supply the title. *)

val lines :
  t -> now:float -> channel:string -> programme:string ->
  (item list * Radio_store_cards.airing list, string) result
(** Retain the markers for songs that separated spoken turns. Read
    the cover identities from that same station snapshot. *)

val retained : now:float -> item list -> (item list, string) result
(** Drop expired speech and music markers at response time. An
    episode without any retained speech becomes empty. *)

val recording : t -> now:float -> string -> (take option, string) result
(** Repeat this check after accessing the voice file. The caller must
    separately check the current channel configuration. *)

val introduction :
  Radio_store_database.t -> now:float -> Radio_store_cards.airing -> (take option, string) result
(** For a song page in the caller's snapshot. Only a presenter on
    the same channel and earlier in the play order can introduce it. *)
