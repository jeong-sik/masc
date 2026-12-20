(** The TOML changes in a Keeper update. The parser constructs one patch.
    Repair, metadata resolution and the staged writer consume that patch.
    Optional fields without a clear operation use [option]. For a removable
    field [Keep] preserves the file, [Clear] removes the key, and [Store v]
    writes [v], including [false] and the empty list. *)

type 'a edit = 'a Group_membership_laws.edit = Keep | Store of 'a | Clear

val apply : 'a edit -> 'a option -> 'a option
(** Resolve a removable field against the value it would otherwise retain. *)

type t =
  { instructions : string option
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; network_mode : Keeper_types_profile_sandbox.network_mode option
  ; mention_targets : string list option
  ; board_interests : string list option
  ; activation_mode : Keeper_activation_mode.t option
  ; group : string edit
  ; sandbox_image : string edit
  ; microvm_backend : Keeper_microvm_backend.t edit
  ; remote_endpoint : string edit
  ; max_context_override : int edit
  ; skill_names : string list edit
  ; native_tool_posture : Runtime_native_tools.posture edit
  ; masc_tools_enabled : bool edit
  }

val empty : t
(** An update that changes no fields. *)

val for_manifest : created:bool -> profile_group:string option -> t -> t
(** Resolve whether the manifest is created under the lock. A missing
    group argument inherits a profile group only on creation. *)

val group_to_check : t -> string option
(** A [Store] names the file that must be readable under the group lock. *)

val edits : t -> (string * Keeper_toml_loader.toml_edit) list
(** The same typed fields produce the repair and staged update operations. *)
