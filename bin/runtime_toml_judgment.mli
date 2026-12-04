(** The runtime.toml a BasePath's server reads, judged by this build the way
    the raw save ([POST /api/v1/runtime/config/raw]) judges text before it
    writes and the way boot loads it. The deployment helper's
    [validate-runtime-config] prints the verdict, and [masc restart] asks for it
    before it stops a running server, so both refuse the same files. *)

(** The file passes. *)
type acceptance =
  | Accepted of { path : string }  (** The file exists and this build accepts it. *)
  | Seeded_at_boot of { path : string }
      (** The file is absent, and boot writes the shipped seed there. *)
  | Empty_workspace of { path : string }
      (** The file is absent, boot writes none, and the caller allowed an
          intentionally new workspace. *)

(** The file does not pass. *)
type refusal =
  | Base_path_unresolvable of { base_path : string; reason : string }
  | Config_root_invalid of { base_path : string; warnings : string list }
  | Absent_unseeded of { path : string; reason : string }
      (** The file is absent and boot writes none, so the server would start
          with no model. *)
  | Refused of { path : string; detail : string }
      (** The file exists and this build refuses it. [detail] is the first
          refusal: an unknown or invalid Keeper setting, a runtime or Skill
          table this build does not read, or a boot that would run degraded. *)

val judge :
  base_path:string -> allow_empty_workspace:bool -> (acceptance, refusal) result
(** Resolves [base_path] through symlinks and publishes it as this process's
    workspace, as [main_eio] does for its commands. Judging fills this
    process's runtime state and publishes its host-tool account access, which a
    process does once. Call it once per process and read nothing of that state
    afterwards. *)

val refusal_to_string : refusal -> string
(** One line that names the file and the reason. *)
