(** The index of the delivery provenance in a transcript.

    A row may carry [delivery_provenance], the address of the delivery that
    wrote it. [scan_transcript_rows] reads the lines of a transcript, or of a
    part of one, into [scanned_provenance] values: no provenance, a valid one
    with its row id, or a delivery key that the row poisons because its role or
    its execution id does not fit its transcript slot. A line that cannot be
    read at all is an [Error], and nothing is added to any index by the scan.

    A [provenance_index] holds the rows by provenance, by tool ordinal and by
    execution id, and the poisoned delivery keys, in six tables it reaches
    through [find] and [replace] only. [empty_provenance_index] keeps them in
    memory; {!Keeper_chat_store_index_sidecar} keeps them in a SQLite file
    beside the transcript. One set of folding rules writes both.
    [add_scanned_provenance] adds one row. A provenance, a tool ordinal or an
    execution id that appears twice poisons its delivery key. Adding the rows
    of a transcript in file order gives the same index whether they are added
    in one read or in several, so an index of the rows read so far can take
    the rows a later append wrote. A table that cannot be read or written
    answers [Error]: the row, or the lookup, is refused with its detail.

    [find_indexed_provenance] answers from an index: [Ok (Some row_id)] when
    the delivery already has its row and [Ok None] when it has none. It is an
    [Error] when the delivery cannot be answered safely: its key is poisoned,
    its rows are duplicated, or its tool ordinal or execution id belongs to
    another delivery. An autonomous turn whose tool rows have no input binding
    row is poisoned for as long as that row is missing.
    [transcript_provenance_readable] asks only whether every line can be read.
    [Keeper_chat_store] includes this module. *)

type scanned_provenance

type scanned_rows =
  { scanned : scanned_provenance list (** The lines that are not empty, in order. *)
  ; newlines : int (** How many newlines the text holds. *)
  }

val scan_transcript_rows : first_line:int -> string -> (scanned_rows, string) result
(** [first_line] is the number of the text's first line in its transcript; an
    [Error] names the line it could not read by that numbering. *)

type indexed_row =
  { row_id : string
  ; role : Keeper_chat_types.Role.t
  }

type indexed_provenance =
  | Unique_provenance of indexed_row
  | Duplicate_provenance

type indexed_tool_ordinal =
  | Unique_tool_ordinal of Keeper_chat_delivery_identity.transcript_slot * string
      (** The slot and the row id of the one row with this ordinal. *)
  | Duplicate_tool_ordinal

type execution_owner =
  { delivery_key : Keeper_chat_delivery_identity.delivery_key
  ; ordinal : int
  }

type indexed_execution =
  | Unique_execution of execution_owner
  | Reused_execution

type indexed_autonomous_inputs =
  | Tools_without_input_binding
  | Bound_inputs of Keeper_chat_delivery_identity.approval_input_binding list
  | Conflicting_input_bindings

type user_row_delivery =
  | Accepted_for of Keeper_chat_delivery_identity.delivery_key
  (** The row is the accepted user row of this delivery. *)
  | No_accepted_delivery
  (** The row has no provenance. A user row in any other slot poisons its key. *)

type user_row =
  { delivery : user_row_delivery
  ; content_sha256 : string (** Of the content as the line holds it. *)
  }

type indexed_user_row =
  | Indexed_user_row of user_row
  | Poisoned_user_row of string (** Why the row poisons its delivery key. *)
  | Duplicate_user_row (** Two user rows carry the row id. *)

type ('key, 'value) table =
  { find : 'key -> ('value option, string) result
  ; replace : 'key -> 'value -> (unit, string) result
  }
(** One table of an index: [find] answers the value kept for a key, and
    [replace] keeps a value for a key in place of any other. *)

type provenance_index

val provenance_index_of_tables :
  valid:(Keeper_chat_delivery_identity.delivery_provenance, indexed_provenance) table ->
  poisoned_delivery_keys:(Keeper_chat_delivery_identity.delivery_key, string) table ->
  tool_ordinals:(Keeper_chat_delivery_identity.delivery_key * int, indexed_tool_ordinal) table ->
  executions:(Ids.Execution_id.t, indexed_execution) table ->
  autonomous_inputs:
    (Keeper_chat_delivery_identity.delivery_key, indexed_autonomous_inputs) table ->
  user_rows:(string, indexed_user_row) table ->
  provenance_index
(** An index over tables kept elsewhere. Keys are equal as their [_equal]
    functions in {!Keeper_chat_delivery_identity} say. *)

val empty_provenance_index : unit -> provenance_index
(** An index whose tables are kept in memory. Its tables never fail. *)

val add_scanned_provenance : provenance_index -> scanned_provenance -> (unit, string) result

val add_scanned_provenances :
  provenance_index -> scanned_provenance list -> (unit, string) result
(** [add_scanned_provenance] for each row in order, up to the first [Error]. *)

val transcript_provenance_readable : string -> (unit, string) result

val validate_indexed_autonomous_inputs :
  provenance_index ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  Keeper_chat_delivery_identity.approval_input_binding list ->
  (unit, string) result
(** Before any append, require the existing turn's exact ordered binding.
    An unseen turn can be bound once. Missing binding behind existing tools,
    duplicate bindings or another vector are conflicts, never repair inputs. *)

val find_indexed_provenance :
  provenance_index ->
  provenance:Keeper_chat_delivery_identity.delivery_provenance ->
  (string option, string) result

val find_indexed_settled_failure :
  provenance_index ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  (string option, string) result
(** Find an existing settlement row or the delivery's detailed terminal
    failure. An assistant terminal row still needs its own settlement row.
    Uses the same quarantine and slot-owner checks as the exact lookup. *)

val has_indexed_execution : provenance_index -> Ids.Execution_id.t -> (bool, string) result
(** Whether a tool row of any delivery names this execution. *)

val has_indexed_execution_elsewhere :
  provenance_index ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  Ids.Execution_id.t ->
  (bool, string) result
(** Whether a delivery other than [delivery_key] holds a row of this
    execution. *)

val free_tool_ordinals :
  provenance_index ->
  delivery_key:Keeper_chat_delivery_identity.delivery_key ->
  'call list ->
  (('call * int) list, string) result
(** Each call, in order, with a tool ordinal that no row of [delivery_key]
    has. *)

val content_sha256 : string -> string
(** Lowercase hex sha256, the digest a [user_row] keeps. *)

val find_indexed_user_row :
  provenance_index -> row_id:string -> (user_row option, string) result
(** The user row [row_id], whoever wrote it: [Ok None] when no user row has
    that id. Two user rows with the id, a row that poisons its delivery key,
    or a delivery key in quarantine is an [Error]. *)
