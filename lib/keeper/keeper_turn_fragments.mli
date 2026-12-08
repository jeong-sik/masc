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
  | Incomplete_line

val read_error_to_string : read_error -> string

(** One row of a history file, without its line break. *)
val decode_line : string -> (line, read_error) result

type file =
  | Main
  | Internal

val path : session_dir:string -> file -> string

(** Every newline-terminated line of [file], numbered from 1, decoded. A
    missing file is [Ok []]. A store that cannot be read is [Error]. *)
val read
  :  session_dir:string
  -> file
  -> ((int * (line, read_error) result) list, string) result

type recent_messages =
  { messages : observed_message list
  ; prefix_omitted : bool
  }

val read_recent_messages
  : session_dir:string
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

(** The first refused line that follows the first line naming a turn, if
    any. A round that meets one stops (RFC §4.4 row 2c) rather than read past
    a line it cannot name: the line may be a fragment of the very turn it is
    reading. Lines before the first named one predate turn-named history and
    belong to no turn, so a refusal among them stops nothing. *)
val first_refused
  :  (int * (line, read_error) result) list
  -> (int * read_error) option
