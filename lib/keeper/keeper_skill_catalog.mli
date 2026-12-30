(** SKILL.md-backed catalog of Keeper instruction skills.

    {!Agent_core.Skill_document} is the parse authority for one SKILL.md file.
    This module projects the documents of a {!Skill_catalog_snapshot} into the
    instruction skills served through {!Keeper_instruction_skill}. *)

type provenance = private
  { source_root : string option
  ; marketplace_root : string option
  ; resource_read_max_bytes : Skill_source_config.resource_read_max_bytes option
  ; directory : string
  }

type skill = private
  { name : string
  ; description : string
  ; body : string
  ; reference : Skill_reference.t option
  ; provenance : provenance option
  }

type t

type error =
  | Definition_rejected of
      { directory : string
      ; diagnostics : Agent_core.Skill_document.diagnostic list
      }
  | Body_blank of { skill : string }

type projection_diagnostic = private
  { identity : Skill_catalog_snapshot.identity
  ; error : error
  }

type entry_projection =
  | Projected of skill
  | Entry_unavailable of error

type turn_unavailable =
  | Configured_skill_name_unavailable of { name : string }

type configured_name_unavailable = private Configured_name_unavailable of string

type turn_projection = private
  { catalog : t
  ; unavailable : turn_unavailable list
  ; outside_selection : t
      (** The Skills of the global catalog that a [skills] names selection
          leaves out: not listed to the model, but readable by exact name
          (#60628). Empty when there is no selection. *)
  }

val parse_document : Agent_core.Skill_document.t -> (skill, error) result
(** Check the readable instruction body of an already decoded document.
    This does not authorize a new source or grant a reference. *)

val parse_skill : directory:string -> string -> (skill, error) result

type authored_source_error =
  | Source_too_large of { bytes : int; max_bytes : int }
  | Invalid_document of error

val validate_authored_source :
  directory:string -> string -> (skill, authored_source_error) result

type projected_entry =
  { snapshot_entry : Skill_catalog_snapshot.entry
  ; projection : entry_projection
  ; effective : bool
      (** Whether no earlier source declares the same name. *)
  }

val project_snapshot : Skill_catalog_snapshot.t -> projected_entry list
(** Every document of the snapshot, in its order. *)

val of_snapshot : Skill_catalog_snapshot.t -> t * projection_diagnostic list
(** The Skills a name reads: the effective entries. *)

val all_entries_of_snapshot : Skill_catalog_snapshot.t -> t * projection_diagnostic list
(** The shadowed entries too. *)

val project_turn : names:string list option -> global:t -> turn_projection

val turn_unavailable_to_string : turn_unavailable -> string
val configured_names_unavailable : turn_projection -> configured_name_unavailable list
val exact_is_executable : turn_projection -> Skill_reference.t -> bool

val empty : t
val skills : t -> skill list

val without : string list -> t -> t
(** The catalog without the Skills that come from these source ids. *)

val find : t -> string -> skill option
val instruction_entries : t -> (string * string * string) list
val error_code : error -> string
val error_to_string : error -> string
