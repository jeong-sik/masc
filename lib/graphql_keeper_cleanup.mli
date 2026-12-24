(** [Query.keeperCleanup]: what the storage cleanup of the Keepers' sandboxes
    last did ({!Keeper_cleanup_status.Published}).

    The rows that ask for a look come first: a step that failed, and one that
    ran to its end and could not remove everything it judged
    ({!Keeper_cleanup_status.needs_look}). *)

val make_field :
  authorize:('ctx -> (unit, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Build the field once with the schema. The reasons in a row name paths on
    the server, so the caller authorizes the read as it does the sandboxes. *)
