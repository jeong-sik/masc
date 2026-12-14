(** Gate & scheduled automation GraphQL queries ([Query.keeperAsks] and
    [Query.scheduledAutomation]).

    Standalone polymorphic-['ctx] query builders wired into {!Graphql_api}
    without coupling the schedule or ask projections to the HTTP server layer.

    @stability Evolving *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : (string -> bool) option
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Returns the [[keeperAsks; scheduledAutomation]] root [Query] fields.
    [authorize] must enforce [Graphql_api.field_permissions] before any store
    read runs. [keeperAsks] fails closed when [reads_keeper] is [None] and
    filters every single-keeper and fleet result through [reads_keeper] on the
    calling fiber. *)
