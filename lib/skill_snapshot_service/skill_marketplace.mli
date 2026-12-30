(** Local provider catalogs. Reading a listing does not install plugins, fetch
    remote sources, or evaluate any scripts or provider configuration. *)

type directory = private
  { position : int
  ; path : string
  ; packages : string list
  }

type obstruction =
  | No_skills
  | Remote
  | Disabled
  | Unavailable of string

type availability = Available of directory list | Blocked of obstruction

type plugin = private
  { name : string
  ; display_name : string option
  ; description : string option
  ; availability : availability
  }
(** Only [name] identifies the selection. Optional presentation text comes
    from the local manifests, never from a Skill body or a remote URL. *)

type diagnostic = private { entry : string; reason : string }
type catalog = private { title : string; plugins : plugin list; warnings : diagnostic list }

val inspect :
  provider:Skill_marketplace_config.provider ->
  path:string ->
  (catalog, string) result

val unavailable_reason : obstruction -> string

type selection = private
  { plugin : string
  ; source : Skill_source_config.source
  ; packages : (string list, string) result
  }

val selected : Skill_marketplace_config.t -> (selection list, string) result
(** In the order the operator chose. Only the named package directories are
    eligible. A plugin with an error must never be scanned. *)
