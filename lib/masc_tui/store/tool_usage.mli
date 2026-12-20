(** A daily observation is shared by Pulse, Runtime and the live stream.
    The longer selection and the selected tool have their own reads. *)
open Masc_tui_core
open Masc_tui_protocol

type window = Last_24h | Last_7d | Last_14d
type request = private { window : window; tool : string option }
type t
type slot = Wire_tool_series.summary Observed.t

val empty : t
val window : t -> window
val hours : window -> int
val chart_window : window -> Masc_tui_ui.Chart.Time_window.t
val cycle : t -> t
val invalidate : now:Clock.Mono.t -> t -> t

val daily : request
val selected : t -> request
val for_tool : t -> string -> request option
val path : request -> string
val decode : request -> Yojson.Safe.t -> (Wire_tool_series.summary, string) result

val observation : request -> t -> slot
val selected_summary : t -> slot
val detail : tool:string -> t -> slot
val bucket_count : slot -> int
type metric = Calls | Failures | Latency_p95
val samples : metric -> Wire_tool_series.bucket list -> Masc_tui_ui.Chart.Series.sample array
(** An idle bucket has two measured counts and no latency sample. *)

val reserve : read:Observed.read -> request -> t -> t
val leave_detail : t -> t

type 'error reception =
  | Ignored
  | Received of t
  | Failed of 'error * ((slot -> slot) -> t)

val receive :
  started_at:Clock.Mono.t -> observed_at:Clock.Mono.t -> inspector:string option ->
  request -> (Wire_tool_series.summary, 'error) result -> t -> 'error reception
(** Compare the starts of GETs, since a follow-up can start before the UI
    sees the first answer. Successful reports from HTTP and the stream use
    the server window end to decide which is newer. A failure that predates
    a stream observation cannot make that observation stale. *)
val publish : observed_at:Clock.Mono.t -> Wire_tool_series.summary -> t -> t
(** Only the unfiltered hourly stream can replace the daily observation. *)
