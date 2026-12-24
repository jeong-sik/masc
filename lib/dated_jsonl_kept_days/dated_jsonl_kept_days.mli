(** What the day files of a {!Dated_jsonl} store said, folded per file and
    kept between reads.

    A trailing-window answer read every day file its window touched on each
    request. Kept, a file is read whole the first time and afterwards only the
    bytes it gained ({!Dated_jsonl.fold_file_appended_entries_result}): a day
    file is append-only. A file whose cursor no longer holds (rotation moved
    the current file into a segment, or the file was rewritten) is read again
    from its start, and its old fold is dropped, so nothing is counted twice.

    The value is immutable: {!refresh} returns a new one and leaves the one it
    was given as it was, so a reader that fails or is cancelled keeps the
    last whole reading. When the requested days, directory listings
    and file cursors are unchanged, {!refresh} returns the original object. Readers
    may reuse projections only for this same immutable input. *)

type day =
  { date : string  (** ["YYYY-MM-DD"], as the store names the day. *)
  ; starts_at : float  (** The UTC midnight that begins it. *)
  }

val seconds_per_day : float

val day_of : float -> day
(** The UTC day holding the time.
    @raise Invalid_argument for a nonfinite timestamp. *)

val days_between : since:float -> until:float -> day list
(** The UTC days from the one holding [since] to the one holding [until],
    oldest first. Empty when [since] is after [until].
    @raise Invalid_argument if either endpoint is nonfinite. *)

type 'a t

val empty : 'a t

val refresh :
  Dated_jsonl.t ->
  days:day list ->
  init:'a ->
  f:('a -> Dated_jsonl.recent_entry -> 'a) ->
  'a t ->
  ('a t, Dated_jsonl.read_error) result
(** Fold what each day file of [days] gained since the given value read it,
    every row of a file it has not read, and drop the files of any other
    day. [f] sees every physical row of a file once, a malformed one as
    {!Dated_jsonl.Malformed_json}. A store that does not exist is empty.
    Refresh lists only months containing requested days. Unselected days
    are never opened, even within a selected month. If the selected files
    change during a fold, [Io_error] tells the caller to discard its
    partial result. [f] can run before an error and must leave previously
    returned accumulators unchanged. *)

val same_values : 'a t -> 'a t -> bool
(** Whether both keep files of the same days with physically the same folds.
    It holds across a {!refresh} whose [f] returned its accumulator unchanged
    for every new row. *)

val unchanged : days:day list -> 'a t -> bool
(** Whether {!refresh} for these [days], on the store the value was read
    from, would find nothing to read and return the value itself. It looks at
    directory names and at each day file's metadata and opens no day file.
    Never true of {!empty}. *)

val fold : 'a t -> init:'b -> f:('b -> day -> 'a -> 'b) -> 'b
(** Every kept file's fold with its day, oldest day first. *)
