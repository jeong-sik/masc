(** Submits the forms of the Work workspace: gates, verifications, tasks, Goals
    and schedules. *)

module Form = Update_submit_form

val reject_gate : Form.t -> string -> Form.sent
val reject_verification : Form.t -> Masc_tui_core.Nav.verification_target -> Form.sent
val overrule_harness : Form.t -> notes_hash:string -> append:bool -> Form.sent
val create_task : Form.t -> Form.sent
val change_task : Form.t -> task_id:string -> Form.sent
val cancel_task : Form.t -> task_id:string -> Form.sent
val link_task_to_goal : Form.t -> task_id:string -> Form.sent

val save_goal : Form.t -> id:string option -> Form.sent
(** Creates a Goal when there is no [id]. *)

val record_goal_measurement : Form.t -> Masc_tui_core.Nav.goal_measure_target -> Form.sent

val drop_goal : Form.t -> goal_id:string -> Form.sent

val confirm_goal : Form.t -> goal_id:string -> Form.sent
(** Sends nothing while the dialog shows no proof to confirm. *)

val create_schedule : Form.t -> Form.sent
