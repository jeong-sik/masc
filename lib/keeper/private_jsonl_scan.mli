(** Every complete row of a private JSONL store, from the first, from a given
    row or from the last one back, decoded.

    The file is read a window of rows at a time, each under the store's
    lock ({!Fs_compat.read_private_jsonl_window_locked_result}), and nothing
    is held between windows. A scan ends with the window that reaches the last
    complete row: rows appended before that read are seen, later ones are not.
    Bytes after the last line break are not a row.

    The reader hands a [decode] for one row, with the byte offset it starts
    at, and folds what it returns. The scan decodes the rows in chunks: a
    chunk of at most {!inline_chunk_bytes} where the scan runs, a larger one
    in one job of the CPU pool ({!Domain_pool_ref.submit_cpu_or_inline}), so
    a fiber of the main domain waits instead of holding its domain (#57923).
    The first chunk is {!inline_chunk_bytes}; each next one doubles, up to
    {!max_chunk_bytes}. A chunk is decoded whole, so [f] stopping inside it
    wastes at most that chunk. [decode] may run on another domain: it must
    not use Eio or domain-local state, and shared state it touches must be
    safe across domains. *)

type error =
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Moved
  (** The offset the scan had reached no longer starts a row: the file was
      cut, replaced or removed while it was being read. *)

val error_to_string : error -> string

(** Return the end of the last complete row observed in the same
    locked read as the prefix and target row. Moved covers a missing,
    truncated or changed row. [matches] sees the bytes without LF. *)
val confirm_row_end
  :  string
  -> prefix:string
  -> at:int
  -> past:int
  -> matches:(string -> bool)
  -> (int, error) result

val inline_chunk_bytes : int
val max_chunk_bytes : int

(** [f] gets [decode ~at row] for each row, in order. [rows_per_read] is how
    many rows one locked read takes. No file is no row. A file that goes
    away between two windows is [Moved], not a scan that ended. *)
val fold_decoded
  :  string
  -> rows_per_read:int
  -> decode:(at:int -> string -> 'row)
  -> init:'acc
  -> f:('acc -> 'row -> 'acc)
  -> ('acc, error) result

(** What [f] says after a row: read on, or stop with a value. *)
type ('acc, 'stop) step =
  | Continue of 'acc
  | Stop of 'stop

type ('acc, 'stop) folded =
  | Reached_end of 'acc
      (** [f] had every row from the first one read on; for a scan that goes
          back, every row back to where it was to end. *)
  | Stopped of 'stop

type from_error =
  | Not_a_row_start of
      { from : int
      ; length : int (** The file's length. No file has length 0. *)
      }
  (** [from] is past the last row, inside a row or, when [require_row]
      is set, at a boundary without a complete row. *)
  | Scan_failed of error

(** As {!fold_decoded}, from the row that starts at [from] until [f] stops. A reader
    that saved where it stopped starts there: the rows before [from] are not
    read. No file is no row when [from] is 0. Raises [Invalid_argument] for
    a negative [from], as the window reader does.

    [prefix] checks the start of the file in every window's locked
    read. A mismatched prefix or missing file then reports [Moved].
    [require_row] requires one complete row at the initial position.
    The resulting [Not_a_row_start] includes the length of that read,
    uncommitted trailing bytes included. *)
val fold_from_decoded
  :  ?prefix:string
  -> ?require_row:bool
  -> string
  -> from:int
  -> rows_per_read:int
  -> decode:(at:int -> string -> 'row)
  -> init:'acc
  -> f:('acc -> 'row -> ('acc, 'stop) step)
  -> (('acc, 'stop) folded, from_error) result

(** The rows before [row_end], the last one first, until [f] stops or back to
    [from], the file's first row when it is left out: a row that ends at [from]
    or before it is not read. A reader whose answer lies near the end reads
    that far and no more. [row_end] is where the complete rows ended at an earlier
    read, so rows appended since are not seen. [prefix] is the start of the
    file at that read. Every read checks it, so a file put in this one's place
    is [Moved], and so is a file cut before a row that is still to be read. *)
val fold_back_decoded
  :  ?from:int
  -> string
  -> prefix:string
  -> row_end:int
  -> rows_per_read:int
  -> decode:(at:int -> string -> 'row)
  -> init:'acc
  -> f:('acc -> 'row -> ('acc, 'stop) step)
  -> (('acc, 'stop) folded, error) result

(** As {!fold_back_decoded}, from the last complete row the file has now.
    [None] is no file. A file with no complete row is [Reached_end init]. *)
val fold_back_from_end_decoded
  :  string
  -> rows_per_read:int
  -> decode:(at:int -> string -> 'row)
  -> init:'acc
  -> f:('acc -> 'row -> ('acc, 'stop) step)
  -> (('acc, 'stop) folded option, error) result

(** Every row decoded, in order, in the same chunks, for a reader that has
    its rows already and reads them all. The [int] is the row's key: an
    offset or a line number. *)
val decode_rows : decode:(int -> string -> 'row) -> (int * string) list -> 'row list
