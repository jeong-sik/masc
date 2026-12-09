(** Every complete row of a private JSONL store, from the first or from a
    given row.

    The file is read a window of rows at a time, each under the store's
    lock ({!Fs_compat.read_private_jsonl_window_locked_result}). Rows
    appended while the scan runs are seen, and nothing is held between
    windows. Bytes after the last line break are not a row. *)

type error =
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Moved
  (** The offset the scan had reached no longer starts a row: the file was
      cut, replaced or removed while it was being read. *)

val error_to_string : error -> string

(** [f] gets each row without its line break, with the byte offset it starts
    at. [rows_per_read] is how many rows one locked read takes. No file is
    no row. A file that goes away after the first read is [Moved], not a
    scan that ended. *)
val fold
  :  string
  -> rows_per_read:int
  -> init:'acc
  -> f:('acc -> at:int -> string -> 'acc)
  -> ('acc, error) result

(** What [f] says after a row: read on, or stop with a value. *)
type ('acc, 'stop) step =
  | Continue of 'acc
  | Stop of 'stop

type ('acc, 'stop) folded =
  | Reached_end of 'acc (** [f] had every row from the first one read. *)
  | Stopped of 'stop

type from_error =
  | Not_a_row_start of
      { from : int
      ; length : int (** The file's length. No file has length 0. *)
      }
  (** [from] is past the last row, or not just after a line break. *)
  | Scan_failed of error

(** As {!fold}, from the row that starts at [from] until [f] stops. A reader
    that saved where it stopped starts there: the rows before [from] are not
    read. No file is no row when [from] is 0. Raises [Invalid_argument] for
    a negative [from], as the window reader does. *)
val fold_from
  :  string
  -> from:int
  -> rows_per_read:int
  -> init:'acc
  -> f:('acc -> at:int -> string -> ('acc, 'stop) step)
  -> (('acc, 'stop) folded, from_error) result

(** {2 Decoding rows}

    A reader whose rows cost CPU to decode hands the scan a [decode] for one
    row and folds what it returns. The scan decodes the rows in chunks: a
    chunk of at most {!inline_chunk_bytes} where the scan runs, a larger one
    in one job of the CPU pool ({!Domain_pool_ref.submit_cpu_or_inline}), so
    a fiber of the main domain waits instead of holding its domain. The
    first chunk is {!inline_chunk_bytes}; each next one doubles, up to
    {!max_chunk_bytes}. A chunk is decoded whole, so [f] stopping inside it
    wastes at most that chunk. [decode] may run on another domain: it must
    not use Eio or domain-local state, and shared state it touches must be
    safe across domains. *)

val inline_chunk_bytes : int
val max_chunk_bytes : int

(** As {!fold}, folding [decode ~at row] for each row. *)
val fold_decoded
  :  string
  -> rows_per_read:int
  -> decode:(at:int -> string -> 'row)
  -> init:'acc
  -> f:('acc -> 'row -> 'acc)
  -> ('acc, error) result

(** As {!fold_from}, folding [decode ~at row] for each row until [f]
    stops. *)
val fold_from_decoded
  :  string
  -> from:int
  -> rows_per_read:int
  -> decode:(at:int -> string -> 'row)
  -> init:'acc
  -> f:('acc -> 'row -> ('acc, 'stop) step)
  -> (('acc, 'stop) folded, from_error) result

(** Every row decoded, in order, in the same chunks, for a reader that has
    its rows already and reads them all. The [int] is the row's key: an
    offset or a line number. *)
val decode_rows : decode:(int -> string -> 'row) -> (int * string) list -> 'row list
