(** The table of one campaign as it stands, folded from its log. The same
    lines give the same table after a restart.

    Whose turn it is, what is asked next and when the campaign may end are
    [turns], which only the rules proved in [proofs/trpg_turns] move. What a
    round comes to is counted by [proofs/trpg_rules], and what opens a
    campaign, what a scene may offer and which picture is asked is judged by
    [proofs/trpg_scenes]. The rest of the table is what those rules say
    nothing about: names, texts and times. *)

module Turns = Trpg_turn_laws

type character = {
  seat : string;
  name : string;
  operator : bool;
  scores : Trpg_ruleset.scores;
  hp : int;
  items : string list;
}

type act =
  | Rolled of { choice : int; roll : Trpg_event.roll; outcome : Trpg_ruleset.outcome }  (** Counted from 1. *)
  | Held_back

type declaration = { in_round : int; seat : string; intent : string; act : act; at : float }

type result = {
  of_round : int;
  goal : int;  (** How far the goal track rose. *)
  danger : int;
  lost : (string * int) list;  (** The hit points that a seat lost. *)
  found : (string * string) list;  (** Who found which item, in the order of the choices. *)
}

type pending = {
  request_id : string;
  round : int;
  party : character list;  (** As it was asked: the operator may sit down before the answer comes. *)
}

type stall = {
  request_id : string;
  round : int;
  reason : string;
  words : string option;  (** What the operator last wrote about it. *)
}

type asked = { ask_id : string; about : string }
type question = { ask_id : string; round : int }

type asks
(** What was asked last. {!pending}, {!decision} and {!question} say what of it
    is open. *)

type drawing = { request_id : string; asked_at : float }
type undrawn = { of_round : int; reason : string; at : float }
type untold = { reason : string; at : float }

type next_story = {
  attempt : int;  (** Which request for the next campaign it is, from 1. *)
  untold : untold option;  (** Why the last answer opened none. *)
  waits : bool;  (** Nothing is asked until the operator says what follows. *)
}

type t = private {
  opened : Trpg_event.opened;
  follows : Trpg_ending.next;
  draws : bool;
  turns : (string, Trpg_ending.decision) Turns.table;
  party : character list;
  scenes : Trpg_event.scene list;  (** Oldest first, as the lists below. *)
  declarations : declaration list;
  results : result list;
  goal_track : int;
  danger_track : int;
  asks : asks;
  refusals : int;  (** Of the scene that is asked for now. *)
  rounds_closed : int;
  narrations_refused : int;
  stall : stall option;
  told : Trpg_event.told option;
  ended : Trpg_ending.t option;
  pictures : drawing Trpg_scene_laws.pictures;
  undrawn : undrawn option;  (** The latest picture that was not drawn. *)
  next : next_story;
  at : float;  (** Of the last play. *)
}

val most_seats : int
(** How many seats besides the operator's a campaign opens with at most. The
    package declares an output of the host for each. *)

(** {1 Folding a log} *)

val opening : Trpg_event.opened -> (t, string) Stdlib.result
(** The table that this event opens, or why no campaign opens so. *)

val step : t -> Trpg_event.t -> (t, [> Trpg_json.log_error ]) Stdlib.result
(** The table after one more event. One that is out of place is an error:
    the log would not be this package's. *)

val advance : t option -> Trpg_event.t list -> (t, [> Trpg_json.log_error ]) Stdlib.result
(** The table after one more line. The first line opens it. *)

(** {1 What it waits for}

    [turns] say whether something is open. The log says what was asked. *)

val pending : t -> pending option
(** The scene or the epilogue that the host is to bring. *)

val decision : t -> asked option
(** What the operator decides about a narration that was refused. *)

val question : t -> question option
(** What the operator's seat is asked. *)

val next_request : t -> string option
(** The id of the request for the campaign that follows this one. An ended
    campaign asks for it once its last pictures came. *)

val party_of_scene : t -> character list
(** The party as the scene that is played was asked for. Whoever sat down since
    then is in the next one. *)

(** {1 Reading it} *)

val scene : t -> Trpg_event.scene option
(** The last one. *)

val scene_of : t -> int -> Trpg_event.scene option
val member : t -> string -> character option
val down : character -> bool
val declared_in : t -> int -> declaration list
val result_of : t -> int -> result option
val character : Trpg_ruleset.t -> seat:string -> name:string -> operator:bool -> (string * int) list ->
  (character, string) Stdlib.result
(** Somebody who sits down now, with every hit point of its scores. *)

val scene_flaw : Trpg_ruleset.t -> Trpg_event.choice list -> string option
(** Why a scene of this ruleset cannot offer these choices. *)

val on_one_line : string -> bool
(** Whether a text is written on one line, by the line ends of Unicode. *)

val refusal : t -> Turns.refusal -> string
(** Why the table does not take something now, for who asked. *)
