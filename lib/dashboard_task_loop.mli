(** How Tasks went round the submit–verdict loop over a window of time.

    The source is the Task event log ({!Workspace_task_loop_event}).
    Readers can reuse its decoded rows and a projection over the same
    event boundaries. The review registry keeps only the newest rows and
    is not used for historical measurements. *)

type durations =
  { samples : int  (** How many durations were measured. Never zero. *)
  ; p50_s : float
  ; p90_s : float
  }
(** Percentiles by nearest rank, in seconds. *)

(** What became of the rejections committed in the window, by the next move
    of each one's Task. *)
type after_rejection =
  { resubmitted : int
  ; released : int
  ; cancelled : int
  ; completed : int
  ; unanswered : int  (** No move yet by the window's end. *)
  }

type t =
  { window_start : float
  ; window_end : float
  ; approved : int
  ; rejected : int
  ; submit_to_verdict : durations option
      (** From a submission to its verdict, for verdicts in the window. [None]
          when none was measured. *)
  ; verdicts_without_submission : int
      (** Verdicts in the window with no pending submission in the events
          read. They count as verdicts but have no measured duration. *)
  ; rejection_to_next_move : durations option
  ; rejection_to_resubmission : durations option
  ; after_rejection : after_rejection
  }

val of_events
  :  window_start:float
  -> window_end:float
  -> Workspace_task_loop_event.t list
  -> t
(** The loop over [[window_start, window_end]]. Events without finite
    timestamps are ignored. A finite duration of zero is a measurement.
    Events are taken in time order. Supply events at the same instant in
    the order they were written. A verdict counts when it was recorded
    inside the window.
    Events before [window_start] are read only to find the submission a
    verdict in the window answers. Events after [window_end] cannot
    answer a rejection in that window. *)

val to_json : t -> Yojson.Safe.t

type reading =
  { loop : t
  ; unreadable_rows : int
      (** Rows of the days read that are not JSON, or are a transition or
          verdict row that does not read. They took no part in [loop]; the
          count says the measurement is short by that many. *)
  }

val read
  :  Workspace.config
  -> window_start:float
  -> window_end:float
  -> (reading, Dated_jsonl.read_error) result
(** {!of_events} of the task event log's rows for the UTC days the window
    touches, in the order the log holds them. Only those day files are
    opened. A log that is not there yet is an empty one. A day file that
    cannot be listed or read returns [Error]. A reversed window, nonfinite
    endpoint or date outside the store calendar gives [Invalid_date_range].
    Matching file cursors and event positions permit sharing the previous
    measurement. The requested start and end remain specific to the call. *)
