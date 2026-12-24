(** [masc_keeper_runtime_assign]: an operator Keeper's [[runtime.assignments]]
    entry, written over MCP.

    The caller is judged before this module runs: the catalog row names the
    Keeper with [Operator_admin], so only an Admin session or an Admin-owned
    PAT that names [manage_operator_keeper] reaches it, and only for an
    operator Keeper. Under the [runtime.toml] lock the value is looked up among
    the orders the file declares and then written through the same
    transaction and commit as [masc_keeper_up]'s [runtime_id]. Every call that
    names a judged Keeper and a runtime id leaves one [runtime_config_write]
    audit row; a call refused before it reaches this module leaves none.

    The write compares no revision: when two callers move one Keeper, the
    later value stays, and the commit keeps the lines of the other Keepers.
    A revision of the whole file would refuse a call whenever any other key
    changed. *)

(** Facts about a write that happened but may not be on disk for good. *)
type warning =
  | Durability_unconfirmed of string
      (** The file was replaced; syncing its directory was not confirmed. *)
  | Lock_release_unconfirmed of string
      (** The lock was held and the work done; releasing it was not confirmed. *)

type outcome =
  | Committed of
      { previous : string option
      ; runtime_id : string
      ; warnings : warning list
      }
  | Unchanged of
      { runtime_id : string
      ; warnings : warning list
      }
  | Unknown_runtime of
      { previous : string option
      ; runtime_id : string
      ; choices : string list  (** The orders this Keeper can take, sorted. *)
      }
  | Not_read of
      { runtime_id : string
      ; reason : string
      }
      (** The lock, the read or the parse of [runtime.toml] failed before the
          assignment was looked at. Nothing was written. *)
  | Write_failed of
      { previous : string option
      ; runtime_id : string
      ; reason : string
      }  (** The commit refused or failed; whether bytes moved is unknown. *)

(** Put [keeper_name] on the order called [runtime_id]. [runtime_config_path]
    is the runtime.toml of the workspace. *)
val assign
  :  runtime_config_path:string
  -> keeper_name:string
  -> runtime_id:string
  -> outcome

(** The tool body. [judged_keeper] is the Keeper the access judgment admitted;
    without one the call is refused and nothing is written. *)
val handle
  :  judged_keeper:Keeper_id.Keeper_name.t option
  -> config:Workspace.config
  -> agent_name:string
  -> Yojson.Safe.t
  -> Tool_result.result
