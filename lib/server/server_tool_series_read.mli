(** The hourly and daily tool-call totals the Tools page charts.
    [Query.toolSeries] reads {!tool_series_view}; the stream
    [GET /api/v1/tool-metrics/series/stream] parses its query with
    {!tool_series_request} and sends {!tool_series_snapshot}. *)

(** Read an absent value as [default], otherwise require a finite positive
    decimal number. *)
val positive_float_param
  :  name:string
  -> default:float
  -> string option
  -> (float, string) Result.t

val signed_int_param
  :  name:string
  -> default:int
  -> string option
  -> (int, string) Result.t
(** Read an absent value as [default], otherwise require decimal digits with
    an optional leading [-]. *)

val tool_series_max_tool_name_bytes : int
(** The longest [tool] filter a read takes. *)

val tool_name_param : string option -> (string option, string) Result.t
(** Read an absent [tool] filter as no filter, otherwise require 1 to
    {!tool_series_max_tool_name_bytes} bytes with no leading or trailing
    whitespace. A supplied filter is never silently dropped. *)

val series_tool_filter : string option -> (string option, string) Result.t
(** {!tool_name_param}, then the internal name of the tool. The store keys its
    rows by internal name, so [Execute] reads as [tool_execute]. An internal or
    unknown name is unchanged. *)

type tool_series_request = {
  since_hours : float;
  width : Tool_metrics_series.width;
  utc_offset_min : int;
  tool_name : string option;
}

val tool_series_request : Httpun.Request.t -> (tool_series_request, string) result

type tool_series_snapshot = {
  frame : string;  (** The SSE event that carries the answer. *)
  next_change_at : float;
}

val tool_series_snapshot :
  config:Masc.Workspace.config ->
  request:tool_series_request ->
  clock:(unit -> float) ->
  (tool_series_snapshot, string) result
(** One frame of the mounted stream. The pool worker reads the clock once for
    the window, the frame and the next deadline, and writes the frame's text. *)

val tool_series_view :
  config:Masc.Workspace.config ->
  since_hours:float ->
  width:Tool_metrics_series.width ->
  ?utc_offset_min:int ->
  ?tool_name:string ->
  unit ->
  (Tool_metrics_series.t, string) result
(** [Query.toolSeries] uses the same window, filter and SQLite observation
    as {!tool_series_snapshot}; only the stream encodes the answer as JSON. *)
