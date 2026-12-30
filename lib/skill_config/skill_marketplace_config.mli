(** A local, operator-selected marketplace. A registration alone publishes
    nothing. Only named plugins can contribute read-only Skill sources. *)

type provider = Codex | Claude | Antigravity

type t = private
  { id : string
  ; provider : provider
  ; path : string
  ; plugins : string list
  }

val key : string
val source_prefix : t -> string
(** Namespace reserved for the read-only sources of this registration.
    IDs cannot contain a dot, so these prefixes cannot overlap. *)
val provider_name : provider -> string
val provider_of_string : string -> (provider, string) result
val root : string -> (string, string) result
val make :
  id:string -> provider:provider -> path:string -> plugins:string list -> (t, string) result

val of_document : Keeper_toml_loader.toml_doc -> (t list, string) result
val to_yojson : t -> Yojson.Safe.t
