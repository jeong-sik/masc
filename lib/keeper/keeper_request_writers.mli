(** Whose words one provider request carries beside its conversation (RFC
    a-turn-that-read-others-text-asks-before-acting-outward §3.5).

    The request hook assembles every block a request sends
    ({!Keeper_context_assembly}): the dynamic context, split into its
    renderer's sections, and the other typed blocks. Each source names its
    writers here, in an exhaustive match: a new block or section does not
    compile until it says whose words it carries.

    A stored row that does not carry a record of who wrote it (a Goal, a Task,
    a Board post, a memory, a world article) is [Unknown_writer]
    ({!Outside_text_laws.Carried_row} [None]). So is a section of queue rows:
    the names some rows carry are recorded when the turn starts
    ({!Keeper_unified_prompt.pending_event_writers}). Text the host writes from
    its own facts (ids, counts, routes, clocks, names an operator configured)
    names no writer. This is not the classification the wire channels use
    ({!Keeper_context_assembly.split_outside_context}): an operator's note
    goes on the outside channel and an article on the host one, while both
    are rows here. *)

val section_writers : Keeper_context_layers.source -> Outside_text_writer.identity list
(** The writers of one dynamic-context section. *)

val block_writers : Prompt_block_id.t -> Outside_text_writer.identity list
(** The writers of one block other than [Dynamic_context], whose sections
    {!section_writers} names. [Constitution_amendments] names none: its
    articles are counted by {!system_writers}. [Available_skills] names none:
    {!Keeper_skill_catalog_block.carried} names the writers of its list. *)

val system_writers : Keeper_turn_system.t -> Outside_text_writer.identity list
(** The writers of the world articles a request sends with its System: in
    the System's [<norms>] and in the norms block beside it
    ({!Keeper_turn_system.carried_articles}). [Unknown_writer] when it carries
    an article or when which articles it carries is not known; none when it
    carries no article. *)

val of_assembly : Keeper_context_assembly.t -> Outside_text_writer.identity list
(** Everyone whose words the request's blocks carry, each once, except the
    world articles, which {!system_writers} names: a request records both
    lists. A block or
    section with no text adds none. A [Dynamic_context] block that cannot be
    named section by section ({!Keeper_context_assembly.dynamic_context_sections}
    is [None]) is [Unknown_writer]. *)
