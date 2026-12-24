(** How a campaign ends, and what follows it, by the names the log gives
    them. The endings are those of [proofs/trpg_campaigns]; the ones that a
    round can decide are those of [proofs/trpg_rules]. An ending holds no
    words. *)

module Laws = Trpg_campaigns_laws

type t = Laws.ending

val name : t -> string
val said : t -> string
(** A short English line for a person, with the cause of a broken one. *)

val to_fields : t -> (string * Yojson.Safe.t) list
(** [ending], and [cause] for a broken one. *)

val of_fields : (string * Yojson.Safe.t) list -> others:string list -> string -> (t, [> Trpg_json.log_error ]) result
(** The ending of an object that holds [others] beside it and nothing else. *)

(** {1 An end that a round decided} *)

type decision = Trpg_rules_laws.decision

val of_decision : decision -> t

val decision : t -> decision option
(** [None] for a campaign that was stopped or broke. *)

val same_decision : decision -> decision -> bool

(** {1 What follows a campaign} *)

type next = Laws.choice

val next_name : next -> string
val next_of_json : Yojson.Safe.t -> string -> (next, [> Trpg_json.log_error ]) result
