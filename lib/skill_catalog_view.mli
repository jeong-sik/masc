(** What a reader of the Skill catalog is shown, read from the workspace's
    published snapshot. [GET /api/v1/skills] and [Query.skills] answer from
    {!read}; neither scans the filesystem or builds a competing catalog. *)

type surface =
  | Instruction of
      { reference : Skill_reference.t
      ; profile : Keeper_skill_observability.profile
      ; diagnostics : string list
            (** Why the entry projects with a problem; empty when it does not. *)
      }
  | Unavailable of
      { reference : Skill_reference.t
      ; error : string
            (** A published entry the Keeper catalog could not project. *)
      }

type unready =
  | Invalid_workspace  (** The base path does not name a workspace. *)
  | Not_registered  (** No Skill workspace exists for this base path. *)
  | Uninitialized  (** A workspace exists and has published nothing yet. *)

type ready =
  { snapshot : Skill_catalog_snapshot.t
  ; surfaces : surface list
        (** Instructions first, then the entries that did not project. *)
  }

type t =
  | Unready of unready
  | Ready of ready

val read : base_path:string -> t

(** The body of [GET /api/v1/skills], schema [masc.skill-snapshot/v1]. *)
val to_yojson : t -> Yojson.Safe.t
