(** Pure field selection, quoting and grouping; no prompt catalog or observation acquisition. *)
val format_prompt_row : (string * string) list -> string
val work_outcome_fields : Keeper_event_queue.work_outcome -> (string * string) list
(** Subject and status come only from the delivered deliberation. An
    unclassified outcome contributes only the text of the outcome. *)

val event_reference : Keeper_world_observation.pending_board_event -> string * string
(** Only events backed by a Board post supply a [post_id] to the model.
    Other rows retain their correlation key as [event_id]. The queue keeps
    the same key for acknowledgement and recovery. *)
val approval_observation_fields : Keeper_world_observation.pending_approval_observation -> (string * string) list
val board_event_fields : Keeper_world_observation.pending_board_event -> (string * string) list
(** The fields of one row. [content] is the event's [preview] as it is; an
    answered Ask carries its typed questions and answers instead. *)
val format_board_event_text : Keeper_world_observation.pending_board_event -> string
val format_scheduled_automation_item : Keeper_world_observation.scheduled_automation_item -> string
val scheduled_wake_fields : occurrence_id:string -> Keeper_event_queue.scheduled_wake -> (string * string) list

type scheduled_wake_group
(** Every occurrence of one series, in the order the events arrived. The
    derived row names only the first and last occurrence ids. *)
val group_scheduled_wake_events : Keeper_world_observation.pending_board_event list -> scheduled_wake_group list
val scheduled_wake_group_fields : scheduled_wake_group -> (string * string) list
val scheduled_wake_group_occurrence_ids : scheduled_wake_group -> string list
(** Each occurrence's id ([event.post_id]), including the ones the derived
    row's first/last ids leave out. *)
