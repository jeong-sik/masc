(** The Gate's connectors: connection, directory, targets, bindings, and the names they know. *)

val non_blank : string -> string option

val gate_connector_typ :
  (Graphql_request_context.ctx, Channel_gate_connector.reading option) Gql_field_error.Schema.typ

val gate_connector_audit_limit : int

type gate_connector_name_scope =
  | Gns_channel
  | Gns_server
  | Gns_person
[@@deriving enumerate]

val keeper_scope_of_gate_connector_name_scope :
  gate_connector_name_scope -> Keeper_connector_names.scope

val gate_connector_name_scope_arg_typ :
  gate_connector_name_scope option Gql_field_error.Schema.Arg.arg_typ

type gate_connector_names_row =
  { gcn_connector_id : string
  ; gcn_scope : gate_connector_name_scope
  ; gcn_after_id : string option
  ; gcn_page : Keeper_connector_names.page
  }

val gate_connector_name_mapping_typ :
  (Graphql_request_context.ctx, (string * string) option) Gql_field_error.Schema.typ

val gate_connector_names_typ :
  (Graphql_request_context.ctx, gate_connector_names_row option) Gql_field_error.Schema.typ
