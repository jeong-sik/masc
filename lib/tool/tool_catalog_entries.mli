(** Built-in tool declarations. The catalog owns the required permission
    and the Keeper column even when a tool publishes a new implementation. *)

type visibility = Default | Hidden
type metadata = {
  visibility : visibility;
  reason : string option;
  allow_direct_call_when_hidden : bool;
  readonly : bool option;
  mcp_context_required : bool option;
  idempotent : bool option;
  required_permission : Masc_domain.permission;
}

val default_metadata : required_permission:Masc_domain.permission -> metadata
val explicit_metadata : (string * metadata) list
val keeper_column : string -> Keeper_access_scope.column option
