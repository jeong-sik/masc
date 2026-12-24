(** What one campaign comes to, read from its table. A tally is never stored.
    A campaign that is still played has no result: nothing is counted from the
    clock. *)

type seat = {
  seat : string;
  name : string;
  operator : bool;
  hp : int;
  down : bool;
  declared : int;
  rolled : int;
  succeeded : int;
}

type finished = {
  ending : Trpg_ending.t;
  at : float;
  score : int;
  opens_next : bool;  (** Whether another campaign follows without the operator. *)
  goal : int;
  danger : int;
}

type t = {
  number : int;
  opened : Trpg_event.opened;
  follows : Trpg_ending.next;
  design : Trpg_scene_laws.proposal option;
  seats : seat list;
  rounds : int;
  refused : int;
  finished : finished option;
}

val shown : int
(** How many campaigns are shown, the last first. An observation stays the
    same size however many were played. *)

val finished : Trpg_state.t -> finished option
val of_table : int -> Trpg_state.t -> t

val tracks_to_json : Trpg_ruleset.t -> goal:int -> danger:int -> Yojson.Safe.t
val to_json : ?seconds:float -> t -> Yojson.Safe.t
(** [seconds]: how long it took, for an end that is measured before its time
    is known. *)
