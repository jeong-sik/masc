(** A daily observation is shared by Pulse, Runtime and the live stream.
    The longer selection and the selected tool have their own reads. *)
open Masc_tui_core
open Masc_tui_protocol

type window = Last_24h | Last_7d | Last_14d
type request = private { window : window; tool : string option }
type t
type slot = Wire_runtime.tool_series_summary Observed.t

val empty : t
val window : t -> window
val hours : window -> int
val chart_window : window -> Masc_tui_ui.Chart.Time_window.t
val cycle : t -> t
val invalidate : t -> t

val daily : request
val selected : t -> request
val for_tool : t -> string -> request option
val path : request -> string
val decode : request -> Yojson.Safe.t -> (Wire_runtime.tool_series_summary, string) result

val observation : request -> t -> slot
val selected_summary : t -> slot
val detail : tool:string -> t -> slot
val bucket_count : slot -> int
val reserve : read:Observed.read -> request -> t -> t
val leave_detail : t -> t
val receiver :
  started_at:Clock.Mono.t -> inspector:string option -> request -> t ->
  ((slot -> slot) -> t) option
(** Both outcomes must still own their destination. Compare the start of
    each GET, since the executor can start its follow-up before the UI
    sees the first answer. A live observation takes ownership at receipt. *)
val publish : observed_at:Clock.Mono.t -> Wire_runtime.tool_series_summary -> t -> t
(** Only the unfiltered hourly stream can replace the daily observation. *)
