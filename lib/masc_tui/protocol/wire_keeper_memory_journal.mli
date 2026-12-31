(** Keeper memory journal and Memory OS internals wire codecs. *)

(** {1 Per-Keeper Memory OS Internals ([/api/v1/keepers/:name/memory-os-internals])} *)

val keeper_memory_os_internals_path : keeper:string -> string
val keeper_memory_journal_path :
  keeper:string -> ?limit:int -> ?activity:bool -> unit -> string
(** GET of GraphQL [Query.keeperMemoryJournal]. *)

type compaction_internals = {
  present : bool;
  epoch_count : int;
  archived_turns_count : int;
  anchor_bytes : int;
  latest_epoch_id : int option;
  covers_through_turn : string option;
  archived_epochs_through : int option;
  observations_count : int option;
  read_error : string option;
}

type canonical_turns_internals = {
  present : bool;
  turn_count : int;
  latest_turn_id : string option;
  latest_runtime_kind : string option;
  latest_runtime_id : string option;
  compaction_watermark_seq : int option;
  compaction_watermark_epoch : int option;
  history_resets_count : int;
  latest_reset_at_unix : float option;
  read_error : string option;
}

type memory_digest_internals = {
  present : bool;
  revision : int option;
  digest_sha256 : string option;
  bytes : int;
  fact_count : int;
  derived_count : int;
}

type librarian_molt_internals = {
  writer_kind : string;
  writer_state : string option;
  pending_molt_kind : string option;
  pending_molt_categories : string list;
  available_act_tokens : string list;
}

type memory_os_internals = {
  keeper : string;
  compaction : compaction_internals;
  canonical_turns : canonical_turns_internals;
  memory_digest : memory_digest_internals;
  librarian_molt : librarian_molt_internals;
}

val decode_memory_os_internals :
  Yojson.Safe.t -> (memory_os_internals, string) result

type memory_journal_entry =
  | Committed of {
      structural_id : string;
      recorded_at : float;
      revision : int;
      source_kind : string;
      added : int;
      removed : int;
      retained : int option;  (** The current memory file may be unreadable. *)
      invalidated : int;
    }
  | Undecodable of { structural_id : string; error : string }

type journal_activity =
  | Activity_unreported
  | Activity_read of Wire_keeper_memory.keeper_memory_activity
  | Activity_unreadable of string

type keeper_memory_journal = {
  keeper : string;
  returned : int;
  undecodable_lines : int;
  entries : memory_journal_entry list;
  activity : journal_activity;
}

type memory_journal_read =
  | Memory_journal_ready of keeper_memory_journal
  | Memory_journal_read_error of string

val decode_keeper_memory_journal :
  ?limit:int ->
  ?expect_activity:bool ->
  Yojson.Safe.t ->
  (memory_journal_read, string) result
(** Decodes the GraphQL [Query.keeperMemoryJournal] answer. A malformed journal
    fails the read. A server-reported [KeeperMemoryJournalReadError] is returned
    as [Memory_journal_read_error] so the executor maps it to a retryable HTTP
    500 error. A server-reported unreadable log line remains visible alongside
    the committed entries in the same page. The separately read activity stream
    can fail without hiding those entries. *)
