(* Typed tool dispatch capability.
   See tool_capability.mli for the contract. *)

type kind = Tool_catalog.execution_policy_axis =
  | Read_only
  | Mcp_context_required
  | Idempotent

let allows metadata kind = Option.value (Tool_catalog.declared metadata kind) ~default:false
