(** Read-only declaration rows. No metadata, runtime, authentication or sandbox
    is created or probed while listing Keepers. *)
type requirement = Runtime_check_required | Sandbox_check_required | Declaration_invalid

(** The group a declaration names. [Group_unread] when the declaration did
    not parse, so no group can be read from it. *)
type group = Group_unread | Group_declared of string option

type t = { name : Keeper_id.Keeper_name.t; group : group; requirements : requirement list }

val missing : base_path:string -> persisted_names:string list -> t list
(** The configured Keepers whose names are not in [persisted_names]. A
    declaration file whose name is not a Keeper name declares none. *)

val group_fields : group -> (string * Yojson.Safe.t) list
(** No ["group"] key for [Group_unread]; the declared group or [null]
    otherwise. A runtime row whose metadata could not be read writes its
    group the same way. *)
(** What every declaration row says about the runtime it does not have yet:
    never registered, no keepalive, nothing failed. *)
val runtime_class : string
val status : string
val phase : Keeper_state_machine.phase
val attention : Keeper_status_bridge_blocker.attention

val fields : t -> (string * Yojson.Safe.t) list
val to_json : t -> Yojson.Safe.t

(** Which of the two row shapes a keeper list entry is. A [Declaration_row] is
    a Keeper declared in config that has never booted: it has no metadata, no
    runtime diagnostic and no trust, so nothing that reads runtime health may
    ask it for one. *)
type row_kind = Declaration_row | Runtime_row

val row_kind_of_json : Yojson.Safe.t -> (row_kind, string) result
(** Reads the [declaration_only] key {!to_json} writes. [Error] when the key
    holds something other than a boolean. *)
