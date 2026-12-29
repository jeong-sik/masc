(** Gate & scheduled automation GraphQL queries ([Query.keeperAsks] and
    [Query.scheduledAutomation]), and the [KeeperAsk] Node's load.

    Standalone polymorphic-['ctx] query builders wired into {!Graphql_api}
    without coupling the schedule or ask projections to the HTTP server layer.

    @stability Evolving *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : string -> bool
  ; answers_keeper : string -> bool
        (** Whether the reader may answer a question of this Keeper. *)
  }

type ask_row_view
(** One question a Keeper asked, with how it was settled. *)

type 'ctx bundle =
  { query_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** [[keeperAsks; scheduledAutomation]] *)
  ; pool_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** [[scheduledAutomation]], for {!Graphql_execution.create}: every
            field below it takes its value from the page or the detail its root
            read. [keeperAsks] is not one: an answered question waits for the
            locks of its Keeper's evidence and tool-call index, and a wait in a
            pool job holds its worker. *)
  ; keeper_ask_typ : ('ctx, ask_row_view option) Gql_field_error.Schema.typ
  }

val load_keeper_ask :
  authorized -> Graphql_node_ref.keeper_ask -> ask_row_view Graphql_node_ref.loaded
(** The question [keeperAsks(keeper:, includeResolved: true)] lists under this
    id for the same reader. [Forbidden] when the reader cannot read the Keeper,
    [Hidden] when that Keeper asked no such question, [Failed] when the
    Keeper's log cannot be read. *)

val make_bundle :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  keeper:('ctx, 'keeper) Graphql_node_ref.pointed ->
  'ctx bundle
(** Build the [KeeperAsk] type and the root [Query] fields once when
    constructing the schema. [authorize] must enforce
    [Graphql_field_permissions.field_permissions] before any store read runs. [keeperAsks]
    filters every single-keeper and fleet result through [reads_keeper] on the
    calling fiber. With [includeResolved] and a positive [resolvedWithinMinutes],
    the list includes all open questions and recent answers and withdrawals.
    [olderByKeeper] counts the other closed questions for each readable Keeper.
    [scheduledAutomation] holds the schedules {!Tool_schedule.schedule_readable_by}
    lets [caller] read, and takes its counts, targets and cursor from those
    alone. The id of any other schedule answers as an id nobody has. *)
