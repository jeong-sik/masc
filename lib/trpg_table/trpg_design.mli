(** What a scenario designer proposes for the campaign that opens next, and
    what the game master notes on a proposal. Both are kept outside the
    campaign folders, in [designs/log.jsonl]: an ended campaign takes no write
    but the next open. Which proposal comes next, takes a note or opens a
    campaign is judged by [proofs/trpg_scenes]. *)

type name = Trpg_scene_laws.proposal

type proposed = {
  proposal : name;
  by : string;
  at : float;
  premise : string;
  goal : string;
  ruleset : string;  (** The package's ruleset that it narrows. *)
  difficulty : Trpg_ruleset.difficulty;
  reason : string;
}

type noted = { on : name; by : string; at : float; note : string }
type line = Proposed of proposed | Noted of noted

val line_to_json : line -> Yojson.Safe.t
val line_of_json : Yojson.Safe.t -> (line, [> Trpg_json.log_error ]) result

type t = private {
  named : name list;  (** Newest first. *)
  proposals : proposed list;  (** Oldest first. *)
  notes : noted list;
}

val none : t
val step : t -> line -> (t, [> Trpg_json.log_error ]) result
val proposals_for : t -> int -> proposed list
val notes_for : t -> int -> noted list

(** {1 What a designer, a game master and an open may do} *)

val propose : t -> opening:int -> by:string -> at:float -> premise:string -> goal:string -> ruleset:string ->
  difficulty:Trpg_ruleset.difficulty -> reason:string -> (proposed, string) result
(** The proposal for the campaign that opens next, or why it is refused. *)

val note : t -> opening:int -> by:string -> at:float -> on:name -> string -> (noted, string) result

val opens_from : t -> opening:int -> name -> (proposed * Trpg_ruleset.t, string) result
(** The proposal and the ruleset that it narrows, checked again: the
    package's ruleset may have changed since. *)

(** {1 The log} *)

module Log : sig
  type designs = t
  type t

  val create : string -> t
  (** [<state>/trpg-table/designs/log.jsonl] of this state folder of the worker. *)

  val read : t -> (designs, [> Addon_records.Log.error ]) result
  val confirm : ?writes:Addon_records.Writes.t -> t -> (unit, [> Addon_records.Log.error ]) result
  val append : ?writes:Addon_records.Writes.t -> t -> line -> (unit, [> Addon_records.Log.error ]) result
  (** A line out of place is refused before anything is written. *)
end
