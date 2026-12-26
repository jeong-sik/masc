(** Who may enter each root field and each Node type. *)

(** {1 Authorization table} *)

(** Who may enter a field. *)
type field_gate =
  | Any_caller
      (** Every caller the route signed in. [Query.node] uses it: the Node
          type an id names makes the check its root field makes. *)
  | Holds of Masc_domain.permission
      (** The caller holds the permission ({!Auth_gate.holds}), inheriting role
          permissions, RFC #57350 permission-set narrowing, and PAT
          effect-scope narrowing. *)
  | Owns_provider
      (** The caller manages providers of their own
          ({!Auth_gate.owns_provider}): a human [Admin] or [Worker], whose PAT
          scope allows it. A [Player] and a service own none, and hold
          [CanReadState] all the same. *)
  | Owns_keeper
      (** The caller manages Keepers of their own ({!Auth_gate.owns_keeper}):
          a human [Admin] or [Worker], whose PAT scope allows it. A [Player]
          and a service own none, and hold [CanReadState] all the same. *)

val field_permissions : (string * string * field_gate) list
(** Declarative field-level authorization table:
    [(parent_name, field_name, gate)]. Enforced on the caller every request
    names. *)

val authorize_caller_entry :
  Auth_gate.authenticated -> parent:string -> field:string -> (unit, Gql_field_error.t) result

val authorize_entry :
  Graphql_request_context.ctx -> parent:string -> field:string ->
  (Graphql_request_context.live_ctx, Gql_field_error.t) result
(** Whether the request's caller may enter the field, and what it may then
    read. *)

val start_mutation :
  Graphql_request_context.ctx -> field:string ->
  (Graphql_request_context.live_ctx, Gql_field_error.t) result
(** {!authorize_entry} of a field of [Mutation], made as the field starts: the
    request first forgets what it has read
    ({!Graphql_request_context.forget_reads}). A field that only asks whether
    its reader may write calls {!authorize_entry}. *)

val caller_answers_keeper : Graphql_request_context.live_ctx -> string -> bool

val node_root_field : Graphql_node_ref.node_type -> string

val authorize_node_type :
  Graphql_request_context.ctx -> Graphql_node_ref.node_type ->
  (Graphql_request_context.live_ctx, Gql_field_error.t) result
