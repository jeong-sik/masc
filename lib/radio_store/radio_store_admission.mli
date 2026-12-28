(** Write a voice or song and link the song to its introduction.
    All rows belong to the caller's open transaction. *)

type admission = {
  channel : string;
  sort : Radio_panel_laws.sort;
  speaker : string option;
  speaker_name : string option;
  panel : bool;  (** A guest answers with it. *)
  words : string option;
  title : string option;
  file : string option;
  track : string option;
  thread : string option;
  programme : string option;
  seconds : float;  (** It lasts a second at least. *)
}

val duration : float -> float
(** The span the queue reserves when admitting a recording. *)

val admit : Radio_store_database.writing -> ?id:string -> admission -> at:float -> (string, string) result
(** Its id. *)

val introduce : Radio_store_database.writing -> song:string -> words:string -> (unit, string) result
(** These words announce that song. *)
