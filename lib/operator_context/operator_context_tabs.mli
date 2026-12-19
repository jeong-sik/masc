(** The dashboard tabs that have an observer connection open, by device.

    This lives in server memory only: a server that starts again has none,
    and the tabs fill it again as they reconnect. The functions are pure;
    whoever holds the table takes one lock around each call and does no I/O
    under it. That lock is a [Stdlib.Mutex]: {!admit} for a stored signal is
    called inside the device file's turn, which runs on a system thread.

    A tab is open while at least one of its observer connections is. Each
    connection has its own token, so a tab that reconnects and then has its
    old connection's late close seen stays open. *)

open Operator_context_ids

type t

val empty : server_started_at:float -> t

val attach : t -> Device_id.t -> Tab_id.t -> Stream_token.t -> now:float -> t
(** A connection opened. Called before the response head goes out, so the
    tab is open by the time the browser can report. *)

val detach : t -> Device_id.t -> Tab_id.t -> Stream_token.t -> now:float -> t
(** A connection ended. Only its token goes; the tab goes with its last
    token, and the device is closed with its last tab. A token that is not
    there changes nothing. *)

type admission =
  | Admitted of t  (** The number is recorded as the tab's last for the signal. *)
  | Behind  (** Not above the tab's last number for the signal: dropped. *)
  | Tab_closed  (** The tab has no open connection: nothing it says is taken. *)

val admit :
  t -> Device_id.t -> Tab_id.t -> Operator_context_signal.signal -> Report_seq.t -> admission
(** Whether a report from this tab may be applied. Each tab and signal keeps
    its own last number; tabs never compare numbers with each other.

    For a signal kept in the device file, call it from the [~admit] of
    {!Operator_context_devices.record}, so it runs in the file's turn: two
    reports admitted in number order are then written in that order. For
    viewing, call {!report_viewing}, which keeps the value with the number. *)

val report_viewing :
  t -> Device_id.t -> Tab_id.t -> Report_seq.t -> Operator_context_signal.viewing -> now:float ->
  admission
(** {!admit} for the viewing signal, and the tab's value kept when admitted. *)

val restart_viewing : t -> Device_id.t -> t
(** Every tab's viewing value is forgotten, and the device waits for the
    next one. Call it when the viewing signal is turned off, so no value
    from before is shown when it is turned on again, and when it is turned
    on. *)

val forget : t -> Device_id.t -> t
(** The device was forgotten. Its connections may still be open; their
    closes change nothing. *)

type connection =
  | Open of { since : float }
      (** When the device went from no open tab to one. Tabs that open and
          close after that, while another stays open, do not move it. *)
  | Closed of { since : float }  (** When the server saw the last tab close. *)
  | Not_seen_since_start of { server_started_at : float }
      (** No tab of this device since the server started. When it closed
          before that is not known. *)

val connection : t -> Device_id.t -> connection
val open_tabs : t -> Device_id.t -> int

val viewing :
  t -> Device_id.t -> viewing_on:bool ->
  Operator_context_signal.viewing Operator_context_signal.signal_state
(** [Off] when the signal is off. [Waiting] until a tab reports after the
    server started or the signal was turned on. Then [Visible] when any open
    tab is visible, else [Hidden], also with no tab open. [changed_at] is
    when that value changed and [reported_at] the last report or close it
    was worked out from. *)
