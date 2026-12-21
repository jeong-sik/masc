(** [masc_keeper_runtime_assign]: an operator Keeper's [[runtime.assignments]]
    entry, written over MCP (RFC operator-keeper-runtime-over-mcp).

    The caller is judged before this module runs: the catalog row names the
    Keeper with [Operator_admin], so only an Admin session or an Admin-owned
    PAT that names [manage_operator_keeper] reaches it, and only for an
    operator Keeper. The value is checked with
    {!Runtime.resolve_assignment_for_keeper} before anything is written, and
    the write goes through the same transaction and commit as
    [masc_keeper_up]'s [runtime_id]. Every call that reaches the handler
    leaves one [runtime_config_write] audit row. *)

type outcome =
  | Committed of
      { previous : string option
      ; runtime_id : string
      }
  | Unchanged of { runtime_id : string }
  | Unknown_runtime of
      { runtime_id : string
      ; choices : string list  (** The ids this Keeper can take, sorted. *)
      }
  | Runtime_unavailable of { runtime_id : string }
      (** Declared, but its model has no catalog row. *)
  | Write_failed of
      { runtime_id : string
      ; reason : string
      }

(** Check [runtime_id] for [keeper_name] and write it. [runtime_config_path]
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
