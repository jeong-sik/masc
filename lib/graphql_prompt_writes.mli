(** [Mutation.savePromptOverride] and [Mutation.deletePromptOverride]: what an
    operator saves for a prompt.

    Both take the revision read with the texts the write was made over, and
    {!Prompt_override_write.write} changes nothing once those are
    other texts. The answer carries the prompt as it is afterwards, so a client
    that keeps objects by [id] shows it without reading the catalog again. A
    field error is a request that could not mean anything, such as the [id] of
    another type. *)

val mutation_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list
