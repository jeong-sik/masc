(** The {!Prompt_block_id.Available_skills} text of one turn: the Skills this
    Keeper sees, and when to read one.

    The list used to sit in the [keeper_skill] tool description. A resumed
    Claude Code conversation keeps the tool definitions it recorded until it is
    compacted, so a changed list never reached it, and every change to the list
    rewrote the provider cache from the front of the request. As a context
    block the list goes out when the conversation does not already hold the
    same text (docs/rfc/RFC-the-skill-catalog-rides-in-the-conversation-and-goes-out-when-it-changes.md). *)

type t

val of_turn
  :  snapshot:Skill_catalog_snapshot.t
  -> projection_diagnostics:Keeper_skill_catalog.projection_diagnostic list
  -> skill_names:string list option
  -> withheld_sources:string list
  -> surface:Keeper_capability_surface.t
  -> (t, Tool_bridge.schema_error) result
(** Read once from the turn's frozen snapshot and surface, so every request of
    the turn carries the same list. [skill_names] is the Keeper's own selection,
    the one [surface] was made with. The block names each source that was not
    read whole, unless every Skill the selection names is published.
    [projection_diagnostics] came with the catalog [surface] was made from: a
    Skill file with no body is read and still not in the list. A source at an
    absolute path that is gone counts as unread; an absent folder under the
    base path or the home does not.
    [withheld_sources] are the source ids the turn's authority keeps from this
    Keeper, so they are never named to it. Skills without a list setting are
    {!Keeper_instruction_skill.available_list_missing}, as they are for the
    reader tool. *)

type carried =
  { text : string
  ; writers : Outside_text_writer.identity list
        (** Whose words [text] carries. A listed Skill is a row without a
            record of who wrote it, as its body is when it is read. The frame
            and the names of sources an operator configured name nobody. *)
  }

val carried : checkpoint_owner:Runtime_execution.checkpoint_owner -> t -> carried option
(** The block for a request of [checkpoint_owner]. [None] for a Keeper whose
    MASC tools do not include the Skill reader.

    A resumed official client still holds the list an earlier turn sent, so
    "no Skill is listed" and "find one by search" are said to it. An Agent Core
    request is composed whole each time and says neither: a list that is not in
    the request is not in the conversation. Both are told when the [[skills]]
    settings or a source could not be read. *)
