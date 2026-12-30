(** Explicit, admin-only discovery on the MASC host. No full client config is
    returned and a discovered root is never itself a Skill registration. *)

type candidate = private
  { provider : Skill_marketplace_config.provider
  ; label : string
  ; path : string
  }

type t = { candidates : candidate list; warnings : string list }

val discover :
  base_path:string -> user_home:string option ->
  codex_home:string option -> claude_home:string option -> t
