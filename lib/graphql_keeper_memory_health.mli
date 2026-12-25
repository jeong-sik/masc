(** How each Keeper's Memory is doing ({!Keeper_memory_health}). Every field
    below the two roots takes its value from the row its root read. *)

val health_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field
(** [Query.keeperMemoryHealth]: one Keeper, or [null] when the fleet has no
    Keeper of that name. One of {!Graphql_execution.create}'s
    [pool_fields]. *)

val fleet_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field
(** [Query.keeperMemoryHealthFleet]: every Keeper the caller may read, the
    largest stored Memory first. One of {!Graphql_execution.create}'s
    [read_first_fields]: a row read for the first time parses that Keeper's
    stores, so the fleet is a CPU job of its own. *)
