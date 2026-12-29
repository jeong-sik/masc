(** Read-only GraphQL projection of the non-hierarchical Keeper Gate
    ([Query.dashboardGate]).

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Disk reads run through
    {!Domain_pool_ref.submit_io_or_inline}. *)

(** Per-Keeper access for one [Query.dashboardGate] request. Every row of
    [approvalQueue], [recentResolved], and [approvalRules] is filtered through
    [reads_keeper]. [forTurn] selects one authorized Keeper and narrows
    queue and decisions to its exact request origin before pagination.
    Only this read looks up closed continuations by those decision ids.
    The [decision_route] of a visible request determines who
    can act on it and whether to expose its unmasked [originalInputJson]. *)
type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  ; decision_route :
      Keeper_approval_queue_rules_types.pending_approval -> Keeper_approval_reviewer.route option
  }

val make_fields :
  history_typ:('ctx, Keeper_patchbay_turns.history option) Gql_field_error.Schema.typ ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  keeper:('ctx, 'keeper) Graphql_node_ref.pointed ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~history_typ ~authorize ~keeper] returns [[ dashboardGate ]].
    [authorize] must enforce [CanReadState] before accessing workspace Gate
    state, pass the caller's per-Keeper read judge as [reads_keeper], and pass
    {!Keeper_approval_reviewer.route} as [decision_route]. Only the dashboard
    Gate route can include an unmasked original.

    Executes on a pool domain ([Graphql_execution.create]'s [pool_fields]): the
    queue, the caches and the lanes are behind locks or in atomics, and each row
    masks and prints its input when a field asks for it. The compiled masks
    belong to the domain that made them, so a row must not be handed to another
    domain before its input is shown. *)
