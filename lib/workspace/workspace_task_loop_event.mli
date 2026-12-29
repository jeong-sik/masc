(** The two rows of the task event log that say how a Task went round the
    submit–verdict loop: a transition and a completion verdict.

    The writers ([Workspace_task_classify.transition_log_event] and the
    verdict audit in [Workspace_task_transitions]) take the names here to
    write those rows, and {!of_json} reads them back by the same names, so a
    name is spelled once. The rows carry more than this; only what the loop
    is measured from is read. *)

(** The names both rows share. *)
module Key : sig
  val event_type : string
  val recorded_at : string
  val from_status : string
  val to_status : string

  val transition_task : string
  (** The Task's id on a transition row. *)

  val verdict_task : string
  (** The Task's id on a verdict row. The two rows name it differently. *)

  val verdict : string
end

val claim_type : string
val claim_next_type : string
(** Discriminators of the direct and next-available claim records. Neither
    enters the submit–verdict measurement. *)

val transition_type : string
(** A transition row's {!Key.event_type}. *)

val verdict_type : string
(** A verdict row's {!Key.event_type}. *)

type t =
  | Transition of
      { task_id : string
      ; at : float
      ; from_status : Masc_domain.Task_status_tag.t
      ; to_status : Masc_domain.Task_status_tag.t
      }
  | Verdict of
      { task_id : string
      ; at : float
      ; verdict : Masc_domain.Completion_verdict_tag.t
      }

(** What one row of the event log is to the loop. *)
type row =
  | Event of t
  | Unreadable_loop_row
      (** A transition or verdict row whose Task, time, statuses or verdict
          do not read. It takes no part in a measurement, and a reader counts
          it so the measurement can say it is short. *)
  | Not_a_loop_row  (** A row of another type. *)

val of_json : Yojson.Safe.t -> row
