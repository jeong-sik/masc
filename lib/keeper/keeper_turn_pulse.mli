(** Turn outcomes and what started each turn, per keeper, counted in
    half-hour slots over the last day (RFC-0515 §2.1, RFC-0511 D5).

    A slot starts on a multiple of {!slot_seconds} of Unix time and counts the
    turns that ended in it. Slots change only when a turn is recorded or the
    pulse is seeded: recording prunes the slots that lie more than
    {!window_seconds} before the newest slot and moves [known_since] up to that
    boundary, and reading computes nothing.
    So a keeper's row carries the same pulse until its next turn,
    and the number of slots a keeper holds is set by time, not by how many
    turns it ran.

    Both lanes count: the autonomous cycle and a direct request. A slot holds
    every turn twice, once by outcome and once by cause, so the two tallies of
    a slot add up to the same number.

    The pulse also keeps which runtime answered last.

    The map is updated through a CAS loop so a reader on another domain sees an
    immutable snapshot. *)

type outcome =
  | Turn_ok
  | Turn_rested
  | Turn_failed

(** Why the scheduler opened a turn, or the direct chat lane. *)
type cause = Scheduled | Reacted | Chat | Own

type tally = {
  ok : int;
  rested : int;
  failed : int;
}

type causes = {
  scheduled : int;
  reacted : int;
  chat : int;
  own : int;
  unknown : int;
      (** A cycle failed before dispatch, or the retained decision and turn
          records do not identify the cause. *)
}

type slot = {
  starts_at : int;  (** Unix seconds, a multiple of {!slot_seconds}. *)
  tally : tally;
  causes : causes;
}

type answer = {
  at : float;  (** Unix seconds. *)
  runtime_id : string;
}

type pulse = {
  known_since : float;
      (** The server knows every turn that ended at or after this Unix time.
          A slot that starts before it may have lost turns. *)
  slots : slot list;  (** Newest first; a slot with no turn is not stored. *)
  last_answer : answer option;
      (** The latest turn a runtime is known to have answered, however old.
          Seeding finds none older than the window it reads. *)
}

val slot_seconds : int
(** 1800: half an hour. *)

val window_seconds : int
(** 86400: the slots kept behind the newest recorded turn's slot. *)

val slot_start : float -> int
(** The start of the slot that holds Unix time [at]. *)

val cause_of_decision : Keeper_world_observation.keeper_cycle_decision -> cause option
(** A skipped decision has no turn cause. *)

val record :
  base_path:string -> keeper_name:string -> at:float -> ?cause:cause -> outcome -> unit
(** Count an outcome. An unknown cause stays unknown. *)

val record_direct_decision :
  base_path:string -> keeper_name:string -> at:float ->
  Keeper_decision_outcome.t -> append:(unit -> unit) -> unit
(** Append the decision of an already ended direct run. Count it once in the
    live pulse even if writing the row raises. Propagate cancellation. *)

val note_answer :
  base_path:string -> keeper_name:string -> at:float -> runtime_id:string -> unit
(** Keep the runtime as the keeper's last answer unless a later one is known.
    It counts no turn. *)

val get : base_path:string -> keeper_name:string -> pulse option
(** [None] when the keeper was neither seeded nor recorded. *)

val window_first_slot : now:float -> int
(** The start of the first of the 48 half-hour slots that end with
    [slot_start now]: the window {!turns_in_window} counts and the dashboard
    draws. *)

val turns_in_window : now:float -> pulse -> int
(** Count [ok + failed] turns across the 48 half-hour slots ending at
    [slot_start now] ({!window_seconds}). Slots older than that window or
    stamped after [slot_start now] do not count, so a keeper that has been
    quiet for more than a day reports [0] rather than its last active day. *)

val failed_in_window : now:float -> pulse -> int
(** The [failed] turns of the same slots {!turns_in_window} counts: what a
    Pulse fail chip shows for the keeper. *)

type coverage =
  { as_of : float
  ; window_start : float
  ; target_keepers : int
  ; invalid_declarations : int
  ; observed_keepers : int
  ; complete_keepers : int
  ; latest_known_since : float option
  ; observed_turns : int option
  ; slot_turns : int list option
  }

val coverage :
  base_path:string -> now:float -> keepers:string list -> invalid_declarations:int -> coverage
(** Capture the eligible Keeper names once from one immutable pulse map.
    [target_keepers] includes refused declarations, which never contribute.
    [latest_known_since] is the start of the shortest observed history.
    [observed_turns] sums executed turns over the aligned window, including
    partial histories. It is absent when no history is available.
    [slot_turns] holds the contributing half-hour counts, oldest first,
    only when every target is observed for the whole window. *)

val complete_turns : coverage -> int option
(** Only a nonempty roster observed throughout the window supplies a total. *)

val pulse_to_json : known_since:float -> slot list -> Yojson.Safe.t
(** [{known_since, slots}] with one object per slot, newest first. *)

val recent_turns_json : base_path:string -> keeper_name:string -> Yojson.Safe.t
(** A keeper row's [recent_turns] field: [{known_since, slots}] with one
    object per slot, newest first, or [null] when the keeper has no pulse. The
    roster and the execution snapshot both send it. *)

val seed_from_decision_log :
  ?now:float -> config:Workspace.config -> keeper_name:string -> unit -> unit
(** Fill a keeper's pulse from the tail of [decisions.jsonl], and from
    [decisions.jsonl.1] when the primary log is missing or was read whole
    without reaching the window start. Rows stamped after [now] are dropped.
    Seeding leaves a keeper that already has a pulse alone.

    A direct request counts as chat. An autonomous row uses the decision's
    recorded channel and reasons. Older scheduled-channel rows identify a
    requested schedule through the due observation or the matching [Opened]
    line. Missing evidence stays unknown.

    [known_since] is the window start when a row older than the window was
    read. Otherwise it is the oldest row read, of any event, since the logs
    hold every turn after it. With no row read or a damaged decision in the
    window, only live coverage from [now] is certain. A decision log that
    exists but cannot be read leaves the keeper unseeded, so [get] stays
    [None]. *)

val seed_all_from_decision_logs : ?now:float -> config:Workspace.config -> unit -> unit

(** One line of a decision log's tail, as {!read_decision_logs} hands it to
    its reader. *)
type tail_line =
  | Unparsable_line  (** Not a JSON object. *)
  | Row of { fields : (string * Yojson.Safe.t) list; at : float option }
      (** A JSON object's fields. [at] is its [ts_unix], when it has one. *)

val read_decision_logs :
  site:string ->
  item:(tail_line -> 'a option) ->
  now:float ->
  window_start:float ->
  config:Workspace.config ->
  keeper_name:string ->
  (float * 'a list, Keeper_memory_recall_exn_class.t) result
(** Read [decisions.jsonl], and [decisions.jsonl.1] when the primary log is
    missing or was read whole, the way the seed reads them: from each file's
    end, at most 4 MiB and 10,000 lines, until a row older than
    [window_start]. [item] sees every line in the window newest first; a row
    stamped after [now] is skipped, and so is a last line still being
    appended. The answer is when the reading is known
    from (as for the seed's [known_since]) and the items newest first. A log
    that exists but cannot be read is [Error]; [site] names the reader in the
    read-error record. *)

val reset_for_tests : unit -> unit
