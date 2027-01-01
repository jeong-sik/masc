(** Channel 1 Human Action Queue.

    Aggregates items requiring an operator decision right now
    ({!Health.attention_kind}): held tool approvals, pending keeper asks, and
    verified goals awaiting completion confirmation, approvals first. It powers both the
    persistent fast-path Approval Strip ([Y]/[N]) and rapid 1-key Ask triage. The dashboard's
    Inbox is another queue: it orders all kinds by waiting time and also holds failed
    schedule dispatches. *)

open Masc_tui_core
open Masc_tui_protocol

(** Opaque queue keys. Only the components go over the wire. *)
val ask_id : keeper:string -> ask_id:string -> string
val tool_id : keeper:string -> tool_call_id:string -> approval_id:string -> string

type payload =
  | Payload_tool_approval of Wire_approvals.held_tool_approval
  | Payload_gate of Wire_gate.gate_pending
  | Payload_ask of Wire_approvals.ask_row
  | Payload_goal_confirmation of Wire_goals.goal

type entry = {
  id : string;
  kind : Health.attention_kind;
  payload : payload;
  title : string;
  summary : string;
  keeper : string option;
  created_at_unix : float option;
}

type reads = private { generation : int; checking : string list }

type t = {
  items : entry list;
  selected_id : string option;
      (** Selected entry, even while filtered out or absent from the queue.
          [None] before a selection allows the default to follow urgency. *)
  triage_index : int;
  triage_scroll_offset : int;
  auto_advance : bool;
  in_flight_ids : string list;
  ask_reads : reads;
  tool_reads : reads;
}

val empty : t

val after_decision : check:string option -> reads -> reads
(** Advance the list generation. Keep any uncertain decisions blocked until
    a fresh list for this generation confirms which rows still wait. *)

val confirmed_read : reads -> reads
val is_checking : id:string -> t -> bool
val busy : id:string -> t -> bool
(** Sending a decision or waiting for a list that can settle it. *)

val rebuild :
  asks:Wire_approvals.ask_row list ->
  tool_approvals:Wire_approvals.held_tool_approval list ->
  gate_pending:Wire_gate.gate_pending list ->
  goals:Wire_goals.goal list ->
  t ->
  t
(** Rebuild the sorted queue from authoritative server slices while preserving
    selection and pending submissions. A missing row is not a write response. *)

val top_fast_path : ?query:string -> ?eligible:(entry -> bool) -> t -> entry option
(** Highest-urgency item (within [filtered_items ~query t]) that is not busy
    and satisfies [eligible], when supplied. *)

val current_triage_item : t -> entry option
(** Currently focused item for rapid 1-key Inbox / Ask triage. *)

val filtered_items : query:string -> t -> entry list
(** Filter queue entries case-insensitively by title, summary, keeper, or id. *)

val selected_index_in_filtered : query:string -> t -> int option
(** Zero-based position of the selected entry in {!filtered_items}. A hidden
    or missing selected identity has no highlighted or actionable row. *)

val current_filtered_item : query:string -> t -> entry option
(** Currently focused item within {!filtered_items}. *)

val sync_selection : query:string -> t -> t
(** Recompute the position for the current filter, preserving a hidden or
    missing identity. The highest-priority visible row remains the default until
    an item is selected. *)

val move_triage : ?query:string -> ?viewport_rows:int -> delta:int -> t -> t
val select_triage_index : ?query:string -> int -> t -> t
val set_auto_advance : bool -> t -> t

val is_in_flight : id:string -> t -> bool
val mark_in_flight : id:string -> t -> t
val clear_in_flight : id:string -> t -> t
val detach_epoch : t -> t
(** Drop in-flight markers when the old replies are abandoned. Visible
    Keeper decisions that lost their response wait for a new list. *)
val advance_past_in_flight : ?query:string -> t -> t
(** When [auto_advance] is enabled and the highlighted triage item (within
    [filtered_items ~query t]) is busy, move [selected_id] and
    [triage_index] to the next available filtered item so selection and
    strip advance together without ever silently jumping to an unrelated row. *)

val advance_after_resolution : ?query:string -> resolved_id:string -> t -> t
(** Advance from the highlighted item when it was resolved and [auto_advance]
    is enabled. If the resolved item is still selected, restore the default
    priority selection. Remove [resolved_id] and its in-flight flag. *)

val count : t -> int
val is_empty : t -> bool
