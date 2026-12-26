(** Fact changes in the compacted archive and live commit log. The chronological
    projection powers the diff. The historical-search projection shows only the
    last removal of each fact that is still absent from current Memory. *)

open Keeper_memory_os_types

type left =
  { fact : fact (** As Memory held it when it left. *)
  ; removal : Librarian_effects.removal
  ; at : float (** When the line that removed it was committed. *)
  ; line_at : int (** Byte offset of that line in the commit log (or 0 in cold archive). *)
  }

type t =
  { left : left list
  ; unreadable : int
  }

(** Serialize cold-archive reads and [compact_log] rewrites for the same
    commit-log path across domains/fibers in this process. *)
val with_path_lock : log_path:string -> (unit -> 'a) -> 'a

(** Old sidecars record a removal and its time. New sidecars store the exact
    sequence, revision, source and added/removed facts of each commit. A
    conflicting sequence is excluded and counted as unreadable. *)
val max_detailed_rows : int

type folded =
  { through_seq : int; min_revision : int; max_revision : int; min_at : float; max_at : float }

type damage_origin = Live_log | Cold_archive | Cold_fragment

type damage =
  { origin : damage_origin
  ; after_seq : int
  ; encoded : string
  ; payload_digest : Agent_core_sha256.t
  }

type live_damage = { rows : int; max_after_seq : int }

type cut = { since : int; witness_count : int; digest : string }
(** Sequences through [since] are unknown. The final [witness_count]
    folded removals are from the surviving suffix. The digest binds
    this boundary to the ordered removals. *)

type coverage =
  { detail_rows : int
  ; unsequenced_rows : int
  ; unsequenced_time : (float * float) option
  ; unreadable_rows : int
  ; live_damage : live_damage option
  ; conflicting_sequences : int
  ; last_seq : int
  ; folded_detail : folded option
  ; cut : cut option
  }
(** Counts for one published archive. Its [detail_rows] immediately precede
    this footer. [unsequenced_time] bounds the retained rows with no revision. *)

type cold_row =
  | Left of left
  | Detail of Librarian_memory_change.t
  | Folded of folded
  | Coverage of coverage
  | Id_counts of Memory_id_clset.row
      (** A header or one id's row of the per-id counters compaction keeps;
          the reader joins them. *)
  | Opaque of damage
  | Invalid
val cold_row : string -> cold_row
val damaged_row : origin:damage_origin -> at:int -> after_seq:int -> string -> damage

type retained

type history =
  { unsequenced : left list
  ; changes : Librarian_memory_change.t list
  ; unreadable : int
  ; live_lines : int
  ; folded : folded option
  ; id_counts : Memory_id_clset.t option
  (** Per-id counters of every folded commit, written by compaction. [None]
      while nothing has been folded by a writer that keeps them. *)
  ; retained : retained (** Private malformed bytes and competing versions for the next checkpoint. *)
  }

val history_unlocked : string -> (history, Private_jsonl_scan.error) result
val history : string -> (history, Private_jsonl_scan.error) result

type lineage =
  { active : history
  ; counts : Memory_id_clset.t
  ; coverage : Librarian_observation_laws.Counts.plan
  }

(** Counters and events for the active journal. An incompatible archive
    stays available in the original history, but contributes neither
    removals nor revisions to the active view. *)
val lineage : history -> lineage

(** Whether an earlier folded prefix lacks its own complete counters.
    This is independent of damaged or missing later detail. *)
val missing_folded_counters : history -> bool

(** Cumulative counts across both the folded prefix and detailed changes.
    A damaged or incompletely covered history yields lower bounds. *)
val memory_id_counts : history -> Memory_id_clset.t

val left_of_history : history -> current:fact list -> t

(** Refuses a checkpoint before either file is replaced when folding a
    gap or publishing new counts would erase the last evidence of loss.
    A new Started cannot overwrite another journal's detailed archive.
    The caller keeps both until recovery. *)
val write_history : archive_path:string -> history -> (unit, string) result

(** [current] is the Memory the snapshot holds now. Reads the live commit log
    first and then the cold compacted archive (if present), replaying the live
    log on top of cold entries so concurrent log compaction can never drop an
    entry in the gap between archive write and log rewrite. *)
val read : string -> current:fact list -> (t, Private_jsonl_scan.error) result

type journal =
  { live : (int * Librarian_log.line) option
  (** End position and decoded last complete row of the live scan.
      [None] if missing or undecodable. *)
  ; suffix_covered : bool
  (** The sequence after the retained boundary has no gap. Specific
      departures may still be visible even if older ones are unknown. *)
  ; continuous : bool
  (** The merged sequence suffix is complete after a known prefix.
      A legacy fold with only lower bounds cannot establish absence, and
      neither can a journal in which an operator adopted a snapshot: what
      that snapshot lacks left no exit. *)
  }

(** The evidence comes from the same scan as the removed facts.
    Reopening the journal afterwards could hide a file replacement. *)
val read_with_journal
  :  string
  -> current:fact list
  -> (t * journal, Private_jsonl_scan.error) result

(** As [read_with_journal], but only expose inherited removals when
    the entire prefix is known or their fold witnessed them after
    the most recent cut. Apply this filter before successor walks. *)
val read_for_ledger
  :  string
  -> current:fact list
  -> (t * journal, Private_jsonl_scan.error) result
