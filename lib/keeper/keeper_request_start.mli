(** Where each Keeper's last observed request range started
    (RFC librarian-call-only-proposes §11.3).

    The request builder writes a start when it composes a request from the
    Keeper's history. The next recorded start overwrites it. An official
    client resuming without transmitting a range leaves it in place. It lives
    in this process only: nothing is written to disk or to the turn record, so
    after a restart a Keeper has no start until one is recorded.

    A start is compared with the Memory writer's read end ({!standing}). A
    request that starts past the read end leaves out messages that are in
    neither Memory nor the request. That is warning W2 (§12.2).

    The read end counts closed checkpoint messages ({!Keeper_turn_log.mark}).
    A request position can also span open messages and the rows of
    official-client turns ({!Keeper_turn_rows}). No mark counts those rows,
    so they are compared by turn number. The difference of the two positions
    is not a count of pending work. Counts on opposite sides of a [Reset]
    in the turn log cannot be compared. *)

(** Where the Keeper's turn log ended when the request went out. *)
type log_end =
  | Before_start (** No log identity was available yet. *)
  | Ended_at of { turn_log : Keeper_turn_log.Log_id.t; offset : int }
  (** Lines that start at this offset or later were written after the
      request. *)
  | Unread (** The tail of the turn log could not be read. *)

(** Where in the history a request starts. *)
type place =
  { message : int
  (** The request sends every message from this message number of the
      whole history on, and leaves out the one just before it
      ({!Runtime_model_input_tail_window.sends_from}). The number of the
      list's first message when it sends the whole list. *)
  ; rows_before : Keeper_turn_rows.run option
  (** The rows of turns that end there, which it leaves out. *)
  }

(** The place of a request that starts at atom [first_atom]. *)
val place : Runtime_model_input_tail_window.openings -> first_atom:int -> place

type start =
  | From_message of place
  | From_handoff_list
  (** An ACP session's start sent its handoff list ({!Keeper_acp_start_list}),
      whose messages have no number in the history. *)

type t =
  { trace_id : string
  ; sends_from : start
  ; log_end : log_end
  }

(** The start of a request composed now. Reads the start and committed end of [keeper_name]'s
    turn log for {!log_end}, and logs why when that read fails. *)
val of_request
  :  config:Workspace.config
  -> keeper_name:string
  -> trace_id:string
  -> sends_from:start
  -> t

(** Replaces [keeper_name]'s start. *)
val record : config:Workspace.config -> keeper_name:string -> t -> unit

val latest : config:Workspace.config -> keeper_name:string -> t option

(** Drops [keeper_name]'s start, for a Keeper that is deleted. *)
val forget : config:Workspace.config -> keeper_name:string -> unit

(** Why a start and a read end cannot be compared. *)
type unresolved =
  | Other_trace (** The writer read another trace. *)
  | Handoff_list (** The request started {!From_handoff_list}. *)
  | Reset_between of { offset : int }
  (** A [Reset] line at byte [offset] of the turn log lies after the older
      of the two. *)
  | Log_end_unread (** The start's {!log_end} is {!Unread}. *)
  | Lines_unread
  (** The turn log lines between the two could not be read, or one of them
      does not decode, or the file was replaced or has not started. *)

(** A start and the writer's read end, once they count the same messages. *)
type compared =
  { start : place
  ; read_end : int  (** The closed messages the writer has read. *)
  ; read_through : int option
  (** The last turn it has read to its end, as
      {!Keeper_covered_point.unread_lines} gives it. *)
  }

type standing =
  | Unknown_until_next_request
  (** No request has started since this process did. *)
  | View_unavailable
  (** The writer has no view: it is booting, stopped, or not there. *)
  | No_read_end
  (** The writer has read nothing of the turn log, so no request starts past
      its read end. *)
  | Not_behind of compared
  (** The writer has read every message the request leaves out: the start is
      not past [read_end], or only rows of turns up to [read_through] lie
      between the two. *)
  | Behind of compared
  (** W2: the messages from [read_end] to the start include one that is in
      neither Memory nor the request. *)
  | Not_comparable of unresolved

(** Which turn log lines decide whether a start and a read end count the same
    messages. *)
type lines =
  { turn_log : Keeper_turn_log.Log_id.t
  ; line : int
  ; within : Librarian_log.within
  ; log_end : int
  }

(** The comparison, with the lines read through [lines_since]. A [Reset]
    after the newer of the two does not change either count, and it still
    makes them [Not_comparable]: the scan does not stop there. *)
val of_view
  :  lines_since:(lines -> Keeper_covered_point.unread_lines)
  -> t
  -> Librarian_writer.view
  -> standing

(** [keeper_name]'s latest start against [view], the view of its writer the
    caller holds: [None] when the writer is booting, stopped, retired or not
    made. Reads the turn log lines {!of_view} names.

    The caller passes the view it read, so reading a standing makes no
    writer, and the standing is about the read end the caller shows. *)
val standing
  :  config:Workspace.config
  -> keeper_name:string
  -> Librarian_writer.view option
  -> standing

(** As {!standing}, checking for caller cancellation during the log scan. *)
val standing_with_check
  :  check:(unit -> unit)
  -> config:Workspace.config
  -> keeper_name:string
  -> Librarian_writer.view option
  -> standing
