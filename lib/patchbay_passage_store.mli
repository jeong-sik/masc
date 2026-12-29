(** The passage record on disk:
    [<base>/.masc/patchbay-passages/YYYY-MM/DD.jsonl], one
    {!Patchbay_passage.t} a line.

    {!Patchbay_runtime} appends a line for each delivery it makes or
    withholds. The rack reads counts from the lines. Routing reads none of
    it. The day files are removed with the other date-split stores
    ({!Dated_jsonl.Store.retention}). *)

val append : masc_root:string -> Patchbay_passage.t -> (unit, string) result
(** Adds the line to the day file of its [at]. [masc_root] is [<base>/.masc].
    [Error] when the line is not in the file: the write failed, or the
    process's append guard declined it. [Eio.Cancel.Cancelled] propagates. *)

type reading = {
  tallies : Patchbay_passage.tallies;
      (** Every line the record holds, counted by cable id. *)
  slots : Patchbay_passage.slot_counts;
      (** The deliveries of the last day
          ({!Patchbay_passage.slots_of_day}). *)
  oldest_at : float option;
      (** The [at] of the oldest line; [None] when the record holds none. *)
  unreadable_lines : int;
      (** Lines that are not a passage line. They are counted nowhere else. *)
}

val read : masc_root:string -> now:float -> (reading, string) result
(** The record from its oldest day file to the day of [now]. A record that
    does not exist is empty.

    A day file is read whole the first time and afterwards only the bytes it
    gained; what it said is kept in this process
    ({!Dated_jsonl_kept_days}). [Error] names the file or directory that
    could not be listed or read, and leaves what was kept as it was. *)

val delivered_events :
  masc_root:string ->
  now:float ->
  (Patchbay_passage.delivered_events list, string) result
(** The rows the [Delivered] lines of each day file added, newest file first,
    from the oldest to the day of [now]. A record that does not exist has no
    file. A file that has not grown since the last read gives the same object
    again, so a reader can pass over it by [==].

    The day files are kept between reads as {!read} keeps its files, apart
    from what {!read} and {!waiting} keep: {!waiting} narrows its own days to
    the ones it is asked about, and this read keeps every day. A line that is
    not a passage line adds no row; {!read} counts it. [Error] is as
    {!read}'s. *)

type cable_lines = {
  newest : Patchbay_passage.t list;
      (** At most the [limit] asked for, newest first. *)
  total : int;  (** Every line the record holds under the cable id. *)
}

type page = {
  lines : cable_lines;
  current_cursor : string option;
  next_cursor : string option;
}

(** A page of one wiring. [since] is inclusive and [until] exclusive.
    [accept] sees only lines in that interval, before the page limit.
    [total] is still the size of the entire retained wiring. A cursor pins
    the first line of a page even if newer lines arrive. A missing or
    changed anchor fails the read instead of selecting a different page. *)
val page_at :
  masc_root:string ->
  now:float ->
  patch_id:string ->
  cable_id:string ->
  ends:Patchbay_signal.cable_ends ->
  limit:int ->
  cursor:string option ->
  since:float option ->
  until:float option ->
  accept:(Patchbay_passage.t -> bool) ->
  (page, string) result

val cable_lines :
  masc_root:string ->
  now:float ->
  patch_id:string ->
  cable_id:string ->
  limit:int ->
  (cable_lines, string) result
(** The newest lines under one cable id, whatever the cable was when each
    was written. A cable id of another patch is another cable.

    The record is read as {!read} reads it. Then only the day files that
    hold a line of the cable are read whole, newest day first, until [limit]
    lines are found. Lines of one day keep the order they were written in.
    A line that is not a passage line is passed over. *)

val cable_lines_at :
  masc_root:string ->
  now:float ->
  patch_id:string ->
  cable_id:string ->
  ends:Patchbay_signal.cable_ends ->
  limit:int ->
  (cable_lines, string) result
(** Like {!cable_lines}, restricted to lines written with [ends]
    ({!Patchbay_signal.equal_cable_ends}). Lines from an earlier wiring that
    reused the same [cable_id] with different jacks are excluded from both
    [newest] and [total]. *)

val waiting :
  masc_root:string ->
  pending:Patchbay_passage.queued_row list ->
  (Patchbay_passage.waitings, string) result
(** The rows of [pending] by the id of the cable that added each. The time a
    row arrived names the day file its line is in: {!Patchbay_runtime} writes a
    line with the time it gives the row.

    A row no line of the record names belongs to no cable. Only the day
    files of the arrival days are read, and they are kept between reads as
    {!read} keeps its files. *)
