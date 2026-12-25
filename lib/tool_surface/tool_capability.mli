(** Dispatch and registration read the same policy fields. A missing
    declaration grants no capability. *)

type kind = Tool_catalog.execution_policy_axis =
  | Read_only
  | Mcp_context_required
  | Idempotent

val allows : Tool_catalog.metadata -> kind -> bool
(** Check a previously selected declaration. *)
