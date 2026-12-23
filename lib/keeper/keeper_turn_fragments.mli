(** What an official-client turn left in the history files of its trace (RFC
    librarian-lifecycle §10-3).

    What the turn said, and which tools it called, are lines under
    [<session_dir>/history.jsonl] and [<session_dir>/history.internal.jsonl],
    each naming its turn ([turn_ref]) and its [kind]
    ({!Keeper_context_core_history}). A round reads the fragments of a turn by
    that identity: the main file first, then the internal one, each in file
    order.

    A line without a [turn_ref] was written before lines carried one. It is
    [Untagged] and belongs to no turn; a reader passes over it. A line with a
    [turn_ref] the decoder refuses is an [Error]: it is never read as
    untagged, because that would hide a turn's words behind a shape mistake.

    Readers hold the writer lock and never accept an uncommitted final row. *)

type observed_message =
  { turn_ref : Ids.Turn_ref.t
  ; recorded_at : float
  ; source : string option
  ; message : Agent_core.Types.message
  }

type fragment =
  | Message of observed_message
  | Tool_observation of
      { turn_ref : Ids.Turn_ref.t
      ; recorded_at : float
      ; observation : Keeper_librarian.tool_observation
      }

val fragment_turn_ref : fragment -> Ids.Turn_ref.t

type line =
  | Fragment of fragment
  | Untagged  (** No [turn_ref]: written before lines named their turn. *)

type read_error =
  | Not_json of string
  | Malformed of Keeper_memory_os_types.wire_error
  | Message_rejected of string
      (** The message decoder refused the line's message fields. *)

val read_error_to_string : read_error -> string

(** One row of a history file, without its line break. *)
val decode_line : string -> (line, read_error) result

type file =
  | Main
  | Internal

val path : session_dir:string -> file -> string

(** Every newline-terminated line of [file] from byte [from] on, decoded, each
    with the offset it starts at. The lines before [from] are not read: a
    turn's lines lie after the mark its [Opened] line took
    ({!Keeper_turn_log.mark}). What follows the last line break is an append
    that never completed, and no line. From 0, a missing file is [Ok []]. A
    store that cannot be read, or in which no line starts at [from], is
    [Error]. *)
val read
  :  session_dir:string
  -> from:int
  -> file
  -> ((int * (line, read_error) result) list, string) result

type recent_messages =
  { messages : observed_message list
  ; prefix_omitted : bool
  }

val read_recent_messages
  : conversation:Keeper_session_record.conversation
  -> session_dir:string
  -> roles:Agent_core.Types.role list
  -> limit:int
  -> file
  -> (recent_messages, string) result
(** A locked, physically bounded history excerpt for prompt observation.
    Reads the same byte window as Keeper status; tool rows consume no message
    slots, but can exhaust the physical window. Prefix omission remains
    explicit even with no matching message. Missing stores are empty; corrupt,
    incomplete or unavailable sources are errors. Whole included messages keep
    their provenance. This excerpt must not advance durable cursors. *)

(** The fragments of history lines, grouped by the turn each names. *)
type by_turn

(** One pass over [lines]: each turn keeps its fragments in the order of
    [lines]. Untagged and refused lines belong to no turn. A reader of both
    files passes the main file's lines first, then the internal file's. *)
val group_by_turn : (int * (line, read_error) result) list -> by_turn

(** The fragments of [turn_ref], in the order {!group_by_turn} met them.
    Empty when no line names the turn. *)
val fragments_of_turn : by_turn -> Ids.Turn_ref.t -> fragment list

(** The first refused line, if any, with the offset it starts at. Who reads a
    turn's fragments stops at one rather than read past a line it cannot name:
    the line may be a fragment of that very turn. *)
val first_refused
  :  (int * (line, read_error) result) list
  -> (int * read_error) option
