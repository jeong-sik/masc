(** What the package says beside its code: how far a narrated scene may go
    ([schemas/narrate.json]), the rulesets, and the themes of the screen. The
    files are written into the program, so a package and its worker cannot
    differ. *)

type bounds = private {
  choices : Trpg_rules_laws.range;  (** How many a scene offers. *)
  difficulty : Trpg_rules_laws.range;
  gain : Trpg_rules_laws.range;
  hp_delta : Trpg_rules_laws.range;
  danger : Trpg_rules_laws.range;
}

type t = private {
  bounds : bounds;
  scene : Yojson.Safe.t;  (** The schema of a narrated scene, in [schemas/narrate.json]. *)
  epilogue : Yojson.Safe.t;
  declare : Yojson.Safe.t;  (** What a seat answers. *)
  next : Yojson.Safe.t;  (** The story of the campaign that follows. *)
  rulesets : Trpg_ruleset.catalog;
  themes : string list;
  default_theme : string;
}

val read : (string * string) list -> (t, [> Trpg_json.log_error ]) result
(** The package with these files, each a path and its text. A ruleset that reaches past the schema is
    refused: the host would refuse scenes that its rules accept. *)

val here : (t, [> Trpg_json.log_error ]) result
(** The package that this program carries. *)

val covered : bounds -> Trpg_ruleset.t -> (unit, [> Trpg_json.log_error ]) result
(** That the ruleset stays within the schema. The one a campaign keeps in its
    log is checked by this too. *)

val ruleset : t -> string -> (Trpg_ruleset.t, string) result
(** The one of this name, or which names there are. *)
