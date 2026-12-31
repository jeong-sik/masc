(** The rulesets that a campaign can be played by, and what one makes of
    scores and dice.

    A ruleset is one file of the package. Its numbers are judged by the rules
    proved in [proofs/trpg_rules]: a file that breaks an assumption of theirs
    is refused as it is read. A campaign keeps its ruleset whole in its log,
    so a later package that changes the file does not change that campaign. *)

module Laws = Trpg_rules_laws

type said = { en : string; ko : string }

val in_language : string -> said -> string
(** A campaign told in another language reads the English text. *)

type ability = { id : string; name : said; short : said }

type t = private {
  title : said;
  about : said;
  called : string;  (** The name of the file, as a campaign names it. *)
  abilities : ability list;
  difficulty : Laws.range;  (** How hard a check of a scene may be. *)
  points : Trpg_campaigns_laws.points;
  rules : string list;  (** What the game master is told, in the language of its prompt. *)
  numbers : Laws.ruleset;  (** An ability is its place in [abilities]. *)
}

val of_json : string -> Yojson.Safe.t -> (t, [> Trpg_json.log_error ]) result
(** The ruleset of this name. An error names the field. *)

val to_json : t -> Yojson.Safe.t
(** What {!of_json} reads as this ruleset. *)

val range_text : Laws.range -> string
val place : t -> string -> int option
(** Where the ruleset lists this ability, from 0. *)

(** {1 The rulesets of the package} *)

type catalog = private { all : t list; default : t }

val catalog : files:(string * string) list -> default:string -> (catalog, [> Trpg_json.log_error ]) result
(** The rulesets in these files, each a name and its text, by name. *)

val find : catalog -> string -> t option

(** {1 A seat's scores} *)

type scores = private {
  named : (string * int) list;  (** As the log writes them. *)
  placed : (int * int) list;
  most_hp : int;
}

val scores : t -> (string * int) list -> (scores, string) result
(** A score for each ability of the ruleset, in its range, or why not. *)

val modifier : t -> scores -> string -> int option
(** What this seat adds to a roll on the ability. *)

type outcome = { total : int; success : bool }

val outcome : t -> scores -> ability:string -> dice:int list -> dc:int -> outcome option
(** What the dice come to, or [None] when they are not the dice of a check. *)

(** {1 The numbers of one campaign} *)

type difficulty = { narrowed : Laws.design; checks : Laws.range }

val difficulty_of_json : Yojson.Safe.t -> string -> (difficulty, [> Trpg_json.log_error ]) result
val difficulty_to_json : difficulty -> Yojson.Safe.t

val widest : t -> difficulty
(** The ruleset's own numbers, which a campaign may narrow. *)

val narrow : t -> difficulty -> (t, string) result
(** The ruleset played by these numbers. They must lie in its own; the error
    names the first field that does not. *)
