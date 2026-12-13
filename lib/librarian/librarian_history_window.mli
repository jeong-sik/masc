(** The diff reads bounded cold and live tails. It keeps requested events,
    sequence coordinates for detecting gaps, and their direct successor witnesses. *)
type range = Time of float * float | Revisions of int * int
val includes : range -> at:float -> revision:int option -> bool
val intersects : range -> Librarian_archive.folded -> bool
type cut = { by_rows : bool; by_bytes : bool }

(** Every source has observed the sequenced suffix from this point. A cut
    without any agreeing detail cannot put an upper bound on its lost prefix. *)
type sequence_suffix = From_sequence of int | Unknown_suffix

type t =
  { unsequenced : Librarian_archive.left list
  ; changes : Librarian_memory_change.t list
  ; folded : Librarian_archive.folded option
  ; unreadable : int
  ; conflicting : int
  ; unsequenced_count : int
  ; live_cut : cut
  ; archive_cut : cut
  ; details_limited : bool
  ; sequence_suffix : sequence_suffix
  ; input_limited : bool
  }
(** [archive_cut] describes limits relevant to the requested range.
    [details_limited] says that either source may have omitted sequenced rows.
    Omitting only unsequenced rows can limit input without hiding diagnostics
    derived from the sequenced rows. *)
val read : range:range -> max_bytes:int -> string -> (t, Private_jsonl_scan.error) result

type formation =
  { rows : Librarian_formation_row.t list
  ; starts_empty : bool
  }
(** [starts_empty] requires the original Started row to name the exact
    initial empty snapshot. Imported revision-one snapshots may hold facts. *)

val read_with_formation
  :  current:Keeper_memory_os_current_types.t option
  -> range:range
  -> max_bytes:int
  -> string
  -> (t * formation option, Private_jsonl_scan.error) result
(** As [read], with ordinary replay evidence from the same live bytes and
    any predecessor segments selected by its checkpoint. The live direct
    write and its recorded effects must agree before ordinary projection.
    The reader also checks recorded support loss against the ordinary IDs
    in [current], using the last recorded change to recover exact prior
    versions. The optional rows run from the retention boundary to the
    observed head. Complete cold detail is compared before the range
    projection releases out-of-window bodies. An older archive may
    retain only a trimmed trace and no original direct command.
    Each source is bounded. Failure to prove a balance leaves the diff intact. *)

val undecodable_rows : t -> int
(** The unreadable rows plus one for each conflicting sequence, saturated
    at the largest representable count. *)
