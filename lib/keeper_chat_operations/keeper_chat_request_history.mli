(** The history of requests by sender, read page by page through an index beside the store file. *)

module Operation = Keeper_chat_operation

type request_history_cursor =
  { created_at : float
  ; operation_id : Operation.Operation_id.t
  }

type request_history_entry =
  { cursor : request_history_cursor
  ; state : Operation.State_name.t
  ; completed_at : float option
  }

type request_history_page =
  { entries : request_history_entry list
  ; next_cursor : request_history_cursor option
  }

type request_index
(** A candidate view of one pinned recipient journal. Older values from the
    same generation may be discarded, but closing any value releases the
    shared read-only pin. The caller owns that lifetime. *)

type request_history_index_advance =
  | Index_advance_behind of
      { index : request_index
      ; through_sequence : int64
      ; observed_next_sequence : int64
      }
  | Index_advance_ready of request_index
  | Index_advance_changed

type covered_request_history =
  | Covered_page of request_history_page
  | Covered_behind
  | Covered_source_changed

val open_request_index : path:string -> (request_index option, Keeper_chat_operation_store.error) result
(** Open a process-local generation pin. [None] means the journal is absent
    with no orphan sidecars. Never creates or changes it. *)

val close_request_index : request_index -> (unit, Keeper_chat_operation_store.error) result
(** Release the pin. Idempotent. The caller retires and closes the generation
    after either operation reports a source change. Both operations treat a
    closed pin as a changed generation. *)

val advance_request_history_index
  : request_index
  -> scan_limit:int
  -> (request_history_index_advance, Keeper_chat_operation_store.error) result
(** Read at most [scan_limit] source rows from the recipient's v3 sequence
    index to advance the candidate view. A source without a readable sender adds
    no candidate. Keep the returned view for later reads or advances.
    [Index_advance_ready] describes the inspected snapshot. The next read
    verifies coverage against a current snapshot again. *)

val read_covered_request_history
  : request_index
  -> sender:string
  -> validate_source:(Yojson.Safe.t -> (unit, Keeper_chat_operation_store.error) result)
  -> before:request_history_cursor option
  -> limit:int
  -> (covered_request_history, Keeper_chat_operation_store.error) result
(** Check source generation and coverage without advancing the index. A
    [Covered_page], even when empty, proves coverage in the same snapshot
    used for bounded point reads of typed selected requests and their batch
    states. No page is returned when coverage lags or the source changes.
    [sender] is the canonical filter key. The caller authorizes both Keepers
    before reading. [validate_source] must confirm each matching durable
    source with the current typed decoder. The cursor is exclusive in
    descending [(created_at, operation_id)] order. No input or reply is read. *)
