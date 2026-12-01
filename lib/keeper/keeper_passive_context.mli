(** Which passive rows a triggered turn quotes, and how far succeeded turns
    have read (RFC discord-server-binding-and-passive-reading, section 2.2).

    No read position is stored. A triggered turn records what it quoted on its
    own user row, and that quote counts as read once the Keeper chat operation
    ledger holds the turn's operation as succeeded. A turn that answered
    through a tool counts like one that answered in reply text. A failed or
    cancelled operation counts for nothing, including one whose reply was
    written but could not be delivered, and so does one that has not settled.
    Each succeeded quote covers earlier passive and reaction rows through its
    last selected row and below its own trigger's Discord message ID. A later
    settlement can add coverage. It cannot remove previous coverage.

    A quote holds passive message rows and reaction rows. A reaction row is
    ordered by the message the reaction was put on.

    Every function takes the whole transcript in file order, as
    {!Keeper_chat_store.load_all_or_read_error} returns it, and looks only at
    rows of [conversation_id]. A parent channel and each of its threads are separate
    conversations. *)

type error =
  | Trigger_id_not_a_message_id of { message_id : string }
      (** The trigger's id is not a Discord message id, so no row can be
          ordered against it. *)
  | Quoted_row_not_found of { row_id : string }
      (** A recorded quote names a row that is not a passive row of the
          conversation. *)
  | Quote_trigger_id_unavailable of { operation_id : string }
      (** A succeeded quote has no valid recorded trigger ID. *)
  | Operation_unread of
      { operation_id : string
      ; detail : string
      }
      (** The ledger could not say whether a quoting operation succeeded, so
          the read position is unknown. *)

val error_to_string : error -> string

val message_precedes_trigger : trigger_message_id:string -> string -> bool
(** Whether both IDs are well-formed Discord snowflakes and the message is
    older than the trigger. *)

val select :
  succeeded:(Keeper_chat_delivery_identity.Request_id.t -> (bool, string) result) ->
  conversation_id:string ->
  trigger_message_id:string ->
  Keeper_chat_store.chat_message list ->
  (Keeper_chat_store.passive_quote option, error) result
(** [succeeded] answers from the operation ledger: [Ok true] only for an
    operation it holds as succeeded. The read checks the operation and its
    accepted user row before extending coverage to earlier passive and reaction rows.

    The result is the uncovered passive message and reaction rows whose
    ordering message is older than [trigger_message_id]. Each kind keeps its
    newest {!Keeper_world_observation_message_scope.default_recent_direct_limit}
    rows, and [omitted_older] counts what both cuts left out. [Ok None] when
    there are no eligible rows.

    The trigger's own id is the upper bound. Discord message ids order by
    creation time and the id is already part of the accepted operation. The
    Discord server layer lists a passive write before it takes the next gateway
    event and a triggered turn runs the listed writes before it reads, so while
    that process keeps running the rows of messages handled before a trigger
    are in the transcript the turn selects from. The list is in memory: a
    trigger that runs after a restart is quoted without a row that had not been
    written, and nothing says so. A
    passive row appended after the selected rows stays uncovered until a
    subsequent eligible trigger. A row newer than a previous trigger stays
    uncovered even when it occurs earlier in the file. A row without a Discord
    message ID cannot be ordered and is never quoted. *)

(** What a quoted row records, read from its typed disposition. A quote line
    shows it ahead of anything its writer chose, so a message that types the
    words of a reaction row still reads as a message. *)
type source =
  | Message of { message_id : string option }
  | Reaction of Keeper_chat_store.reaction

type line =
  { speaker_id : string option
        (** The account that wrote the row, as the connector recorded it. A
            display name does not tell two accounts apart. *)
  ; source : source
  ; speaker : string
  ; text : string
  }
(** One quoted row, every part already cut and collapsed to one line by
    {!Keeper_world_observation_message_scope.preview_text}. They are other
    people's words. *)

val quoted_lines :
  conversation_id:string ->
  Keeper_chat_store.passive_quote ->
  Keeper_chat_store.chat_message list ->
  (line list, error) result
(** The rows a quote names, oldest first. A retry of the same trigger reads its
    recorded quote through this instead of selecting again. *)
