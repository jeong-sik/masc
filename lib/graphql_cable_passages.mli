(** What passed over a patch's cables: the counts beside a cable, its latest lines, and the rows still waiting in Keeper queues. *)

val pending_patchbay_rows :
  base_path:string ->
  string ->
  (Patchbay_passage.queued_row list, string) result
(** The rows of the Keeper's queue a cable can have added, each with the
    running turn that took it. [Error] when the queue was not read. The
    patchbay's waiting counts and the server's cable line watch both read a
    queue with it. *)

type undelivered_reason =
  | Reason_receiver_refused
  | Reason_keeper_absent
  | Reason_operator_patch_required
  | Reason_owner_mismatch
  | Reason_patch_owner_inactive
  | Reason_addon_not_live
  | Reason_addon_ambiguous
  | Reason_goal_links_unread
  | Reason_no_group_member
  | Reason_self_running_loop
  | Reason_no_pointer
  | Reason_group_members_unread
  | Reason_keeper_owner_unread
  | Reason_quorum_short
  | Reason_gate_unread
  | Reason_gate_shut
  | Reason_writer_filtered
[@@deriving enumerate]

val undelivered_reason_of : Patchbay_passage.undelivered -> undelivered_reason

val undelivered_reason_name : undelivered_reason -> string

type passage_line_outcome =
  | Line_delivered
  | Line_already_held
  | Line_undelivered
[@@deriving enumerate]

val passage_line_outcome_of : Patchbay_passage.outcome -> passage_line_outcome

val passage_line_outcome_name : passage_line_outcome -> string

val passage_line_keeper : Patchbay_passage.t -> string option

val passage_line_channel : Patchbay_passage.t -> string option

val passage_line_refusal : Patchbay_passage.t -> string option

val passage_line_for_reader : sanitize:(string -> string) -> Patchbay_passage.t -> Patchbay_passage.t

type cable_waiting_view = {
  waiting_rows : int;
  waiting_oldest_at : float option;
  waiting_turns : Patchbay_passage.turn list;
}

type cable_passage_view = {
  undelivered : Patchbay_passage.undelivered_count list;
  cable_waiting : cable_waiting_view option;
      (* [None]: the queue of a Keeper the cable added a row for, or the day
         file that names the row, was not read. *)
  recent_deliveries : Patchbay_passage.delivery_slot list;
      (* The half hours of the last day in which it delivered, oldest
         first. *)
}

type passage_line_view = {
  passage_line : Patchbay_passage.t;
  turn : Keeper_patchbay_turns.observation;
  in_queue : bool option;
      (* [None]: the line added no row to a Keeper's queue, or that queue was
         not read. *)
}

type passage_page = {
  cursor : string option;
  outcome : passage_line_outcome option;
  search : string option;
  since : float option;
  until : float option;
}

type cable_lines_view = {
  newest_lines : passage_line_view list;
  delivery_keepers : string list;
  (** Recipients of this exact wiring across all pages. Not a public roster. *)
  lines_total : int;
  current_cursor : string option;
  next_cursor : string option;
  lines_waiting : cable_waiting_view option;
      (* The cable's rows as [cable_waiting] counts them. A line older than
         [newest_lines] can have a row in a queue too. *)
  lines_unread_queues : string list;
      (* The Keepers the cable added a row for whose queue was not read. *)
}

type passages = {
  passage_reading : (Patchbay_passage_store.reading, string) result;
  rows_waiting : (Patchbay_passage.waitings, string) result;
  rows_pending : Keeper_patchbay_turns.queue_sample option Patchbay_passage.Row_map.t;
      (* The rows the queues that were read hold, by Keeper and event id. *)
  queues_unread : Set.Make(String).t;
      (* The Keepers whose queue was not read. *)
}

val no_passages : passages

val load_passages : config:Workspace_utils.config -> passages

val project_cable_passage : passages -> patch_id:string -> cable:Patchbay_signal.cable -> string option * float option * cable_passage_view option

val view_cable_lines : config:Workspace_utils.config -> reads_keeper:(string -> bool) ->
  page:passage_page option -> selection:Keeper_patchbay_turns.selection -> patch_id:string -> cable_id:string ->
  ends:Patchbay_signal.cable_ends -> limit:int -> (cable_lines_view, string) result
