(** What the declaration of a Keeper tells it to do: its own instructions, and
    those of the group it names. *)

val group :
  base_path:string ->
  Keeper_types_profile.keeper_profile_defaults ->
  Keeper_group_config.t option
(** The group whose instructions the System carries: the one the declaration
    names, when its file under the config root of [base_path] reads. [None] for
    a declaration that names no group, for a group file that is gone or cannot
    be read, and for a stored value that is not a group id. The Keeper runs
    without it (RFC-keeper-group-is-a-config-file-that-names-its-goals D2). *)

type t =
  { keeper : string  (** [keeper.instructions] of the declaration. *)
  ; group : string option
      (** The instructions of its group. [None] for a Keeper in no group, and for a
          group whose instructions are blank. *)
  }
(** Trimmed, as the System shows them. *)

val read : base_path:string -> keeper_name:string -> (t, string) result
(** Both texts as the files give them now. [Error] says why one of them does not
    read: the declaration is gone, does not load or holds no instructions, or the
    group it names is gone, cannot be read or is not a group id. There is no half
    answer, because the text that is missing may be the one that forbids
    something. *)
