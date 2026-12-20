(** Whose words one provider request carries beside its conversation (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.5).

    The request hook assembles every block a request sends
    ({!Keeper_context_assembly}): the dynamic context, split into its
    renderer's sections, and the other typed blocks. Each source names its
    writers here, in an exhaustive match: a new block or section does not
    compile until it says whose words it carries.

    A stored row that does not carry a record of who wrote it (a Goal, a Task,
    a Board post, a memory, an article, a queue row) is [Unknown_writer]
    ({!Outside_text_laws.Carried_row} [None]). Text the host writes from its
    own facts (ids, counts, routes, clocks, names an operator configured)
    names no writer. This is not the classification the wire channels use
    ({!Keeper_context_assembly.split_outside_context}): an operator's note
    goes on the outside channel and an article on the host one, while both
    are rows here. *)

val section_writers : Keeper_context_layers.source -> Outside_text_writer.identity list
(** The writers of one dynamic-context section. *)

val block_writers : Prompt_block_id.t -> Outside_text_writer.identity list
(** The writers of one block other than [Dynamic_context], whose sections
    {!section_writers} names. *)

val of_assembly : Keeper_context_assembly.t -> Outside_text_writer.identity list
(** Everyone whose words the request's blocks carry, each once. A block or
    section with no text adds none. A [Dynamic_context] block that cannot be
    named section by section ({!Keeper_context_assembly.dynamic_context_sections}
    is [None]) is [Unknown_writer]. *)
