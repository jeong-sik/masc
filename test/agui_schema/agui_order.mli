(** The order rules of AG-UI 1.0 a recorded response must keep
    (RFC-agui-1-0-conformance D1 「순서 시험」). The schema checks each frame
    alone and cannot see these.

    From the 1.0 pages, read 2026-12-01:
    - [lifecycle.md] "The run": a stream begins with [RUN_STARTED] or
      [RUN_ERROR].
    - [lifecycle.md] "After a run closes": after [RUN_FINISHED] only
      [RUN_STARTED] or [RUN_ERROR]; after [RUN_ERROR] only [RUN_STARTED].
    - [lifecycle.md] "Several runs on one stream": no [RUN_STARTED] while a
      run is active.
    - [basic/patterns/streaming.md] "Open, content, close": no open of an
      open id, no content or end for an id that is not open, every item
      closed before [RUN_FINISHED]. [reasoning.md] applies the same to
      reasoning spans.
    - [CUSTOM] and [MESSAGES_SNAPSHOT] belong to an active run: the first
      rule refuses them before [RUN_STARTED], the second after its end.

    Two rules are masc's, stricter than 1.0:
    - An id opens once per stream. 1.0 lets a closed message reopen and
      appends to it; masc never reopens, so a second open is a duplicate.
    - A recorded response is complete: it ends with its run closed. 1.0
      calls a stream cut before its end truncated, not wrong. *)

type family =
  | Text_message  (** [TEXT_MESSAGE_*], by [messageId] *)
  | Reasoning_span  (** [REASONING_START] / [REASONING_END], by [messageId] *)
  | Reasoning_message  (** [REASONING_MESSAGE_*], by [messageId] *)
  | Tool_call  (** [TOOL_CALL_*], by [toolCallId] *)

type item = { family : family; id : string }

type rule =
  | Not_a_frame  (** no string [type] *)
  | Unknown_type of string  (** a [type] this checker has no rule for *)
  | Missing_id  (** an item frame without its id field *)
  | Starts_with_another_event
  | Run_started_while_active
  | Opened_while_open of item
  | Opened_again of item  (** masc: closed earlier in this stream *)
  | Not_open of item
  | Open_at_run_finished of item list
  | After_run_finished
  | After_run_error
  | Ends_with_run_open  (** masc: a recorded response is complete *)

type violation = { index : int  (** 0-based frame index *); rule : rule }

val check : Yojson.Safe.t list -> (unit, violation) result
(** The first frame that breaks a rule, in stream order. *)

val rule_to_string : rule -> string

val frames_of_sse : string -> ((string option * Yojson.Safe.t) list, string) result
(** Each SSE event's [id] and its [data] read as JSON, in order. Comment
    lines and events without data are skipped; several [data] lines join
    with a newline. [Error] names the event whose data is not JSON. *)
