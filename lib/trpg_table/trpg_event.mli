(** The facts of one campaign, as its log holds them.

    One line of the log holds every event of one write. A write that a crash
    cuts short leaves a line without its end, which is not read: the events
    that belong together are all there, or none is. *)

type choice = {
  text : string;  (** What a character does. *)
  ability : string;  (** The one that it rolls. *)
  difficulty : int;
  gain : int;  (** How far a success moves the goal track. *)
  hp_delta : int;  (** What a failure costs the seat, 0 or less. *)
  danger : int;  (** How far a failure moves the danger track. *)
  item : string option;  (** What a success finds. *)
}
(** One choice of a scene. *)

type roll = { dice : int list; modifier : int; against : int }

type taken =
  | Chose of { choice : int; roll : roll }  (** Counted from 1. *)
  | Held_back  (** Nothing that the table could take came for the seat. *)

type character = {
  seat : string;
  name : string;
  operator : bool;
  abilities : (string * int) list;
  hp : int;
  items : string list;
}

type opened = {
  campaign_id : string;
  premise : string;
  goal : string;
  follows : Trpg_ending.next;  (** What comes after its end. *)
  language : string;
  seed : int;
  ruleset : Trpg_ruleset.t;  (** Whole: the package's file of that name may change. *)
  theme : string;
  party : character list;
  at : float;
}

type told = { of_round : int; narration : string; epilogue : string; at : float }

type scene = { round : int; narration : string; situation : string; choices : choice list; at : float }

type joined = { from_round : int; seat : string; name : string; abilities : (string * int) list; at : float }
(** The operator sat down. Everybody else is there from the first line. *)

type declared = { in_round : int; seat : string; intent : string; taken : taken; at : float }

type responder = (string * Yojson.Safe.t) list
(** Who answered, as the host wrote it. *)

type picture = { request_id : string; of_round : int }

type t =
  | Campaign_opened of opened
  | Pictures_chosen
      (** The campaign draws its scenes. Second in the first line, and nowhere
          else. *)
  | Narration_requested of { request_id : string; round : int; at : float }
  | Scene_narrated of scene
  | Epilogue of told
  | Narration_refused of { request_id : string; round : int; reason : string; at : float }
  | Decision_asked of { ask_id : string; request_id : string; at : float }
  | Decision_answered of { ask_id : string; retry : bool; responder : responder; at : float }
  | Decision_written of { ask_id : string; words : string; responder : responder; at : float }
      (** The operator answered in words. They ask again, and the model reads them. *)
  | Declared of declared
  | Operator_asked of { ask_id : string; round : int; at : float }
  | Operator_answered of { ask_id : string; skipped : bool; responder : responder; at : float }
  | Round_closed of { round : int; at : float }
  | Seat_joined of joined
  | Follows_set of { follows : Trpg_ending.next; at : float }
      (** What follows the campaign, said while it is played or after its end. *)
  | Next_refused of { request_id : string; reason : string; at : float }
      (** An ended campaign asked for the next one, and what came opened none. *)
  | Ended of { ending : Trpg_ending.t; at : float }
  | Picture_requested of { picture : picture; at : float }
  | Picture_drawn of { picture : picture; shapes : Trpg_picture.shape list; at : float }
  | Picture_refused of { picture : picture; reason : string; at : float }

val name : t -> string
(** The kind that the log gives it. *)

val to_json : t -> Yojson.Safe.t
val choice_to_json : choice -> Yojson.Safe.t
