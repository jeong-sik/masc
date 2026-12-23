(** The Candle ledger file, [<base path>/.masc/candle-ledger.jsonl]
    (RFC-goal-candle-ledger 3.1).

    Rows are only ever appended. Every read and every append goes through one
    family of [Fs_compat] private JSONL functions (the cursor family), because
    that family's lock only excludes writers that use the same family. Appends
    fsync and roll back on failure.

    A row that does not read fails the whole read. Paying and buying refuse to
    run on a ledger nobody can read, so a bad row has to stop them, not be
    skipped. Settlement rows must also agree with preceding obligation,
    Snapshot and Candidates rows. An append is admitted under today's payout
    rules ({!Candle_payout.validate_record}); a read judges a stored settlement
    by the Candidates list recorded when it was written
    ({!Candle_payout.validate_replay}), so changing the eligibility window does
    not make an old row unreadable. Candidate-window hold facts are validated
    and retained before any later payout can be admitted. *)

val path : base_path:string -> string

(** The ledger as one read saw it, and the position that read ended at. *)
type view

val events : view -> Candle_event.t list
(** In file order. *)

val pending : view -> (Candle_payout.waiting * Candle_event.t list) list
(** Open obligations in first-owed order, each with its own records in file
    order. Shared only across reads of the same ledger contents. *)

val may_owe_another : view -> string list
(** {!Candle_payout.History.may_owe_another} of these rows. *)

val goal_events : view -> goal_id:string -> Candle_event.t list
(** The Goal's records from this view in file order, without balance events. *)

val is_missing : view -> bool
(** Whether the ledger file was absent in the same locked observation that
    produced [events]. A present empty file is different from an absent file. *)

type read_error =
  | Store_failed of
      { path : string
      ; detail : string
      }
  | Row_rejected of
      { path : string
      ; line_number : int  (** From 1. *)
      ; detail : string
      }
  | Locked of { path : string }
      (** Another process holds the ledger's lock. The read did not wait for it. *)

val read_error_to_string : read_error -> string

val read : base_path:string -> (view, read_error) result
(** A missing file is an empty ledger. A file that ends inside a row is a
    {!Store_failed}: {!recover_at_start} is the only place that cuts it. *)

val recover_at_start : base_path:string -> (view, read_error) result
(** {!read} for server start only. A tail that ends inside a row, left by an
    append that never finished, is cut back to the last full row and the cut is
    fsynced, so appends can follow. *)

(** An incremental read position for a derived ledger view. Its position
    covers validated rows and can include the opening bytes of the next row. *)
type reader

val reader : reader

type read_chunk =
  | More of reader * (int * Candle_event.t) list
  | At_tip of reader * (int * Candle_event.t) list
  | Source_changed

val reader_matches_file : base_path:string -> reader -> (bool, read_error) result
(** Check the append-only source identity and length against this reader.
    No ledger bytes are read and the writer lock is not acquired. Only
    {!read_chunk} can validate and publish additional rows. *)

val read_chunk : base_path:string -> reader -> (read_chunk, read_error) result
(** Validate a bounded committed byte chunk in file order and return complete
    rows with their 1-based ledger position. Replacement requires starting
    from {!reader}; a rejected row fails the projection. *)

type 'error update_error =
  | Read_failed of read_error
  | Refused of 'error  (** The caller's [decide] returned [Error]. Nothing was written. *)
  | Event_unwritable of string
      (** An event would not read back, or a new [Paid] row does not satisfy
          the current payout arithmetic. Nothing was written. *)
  | Write_failed of
      { path : string
      ; detail : string
      }
  | Write_locked of { path : string }
      (** Another process took the ledger's lock between the read and the
          append. Nothing was written. *)

val update_error_to_string : ('error -> string) -> 'error update_error -> string

type 'a update_attempt = Updated of 'a | Changed

val install_append_observer : (Candle_event.t list -> unit) -> unit
(** Called with the events {!update_once} appended, once the append returns
    and the ledger's lock is released. A failed append is reported too,
    because a failed durable write can still have reached the file; another
    writer's append and a held lock report nothing. Appends made by another
    process are not seen. The observer must not raise or yield; the server
    installs one that tells roster readers which Keepers' rows moved. *)

val update_once :
  base_path:string
  -> (view -> (Candle_event.t list * 'result, 'error) result)
  -> ('result update_attempt, 'error update_error) result
(** One read/decide/append attempt. [Changed] means another writer changed the
    cursor before this append, and no events from this attempt were written.
    The caller can release other locks and retry later. *)

val update :
  base_path:string
  -> (view -> (Candle_event.t list * 'result, 'error) result)
  -> ('result, 'error update_error) result
(** Reads the ledger, lets [decide] look at it and name the events to append,
    and appends them if the file is still as it was read. If another writer
    appended first, nothing is written and [update] reads again and asks
    [decide] again, so [decide] must give an answer that depends only on the
    view it is given. There is no count or time limit: a round that fails this
    way means another writer finished one.

    A lock that another process holds is not waited for. [update] returns
    [Read_failed (Locked _)] or [Write_locked _] at once, and the caller decides
    whether to ask again later.

    An empty event list writes nothing. Any other failure, an unreadable file
    or a write that failed, is returned and not retried. New [Paid] rows pass
    {!Candle_payment.validate_for_append}; reading existing rows never invokes
    that check or changes their recorded allocations. *)

val file_name : string
(** The ledger file below [<base>/.masc]. *)
