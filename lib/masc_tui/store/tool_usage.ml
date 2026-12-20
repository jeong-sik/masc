open Masc_tui_core
open Masc_tui_protocol

type window = Last_24h | Last_7d | Last_14d
type request = { window : window; tool : string option }
type slot = Wire_tool_series.summary Observed.t
type report =
  { request_at : Clock.Mono.t option
  ; streamed_at : Clock.Mono.t option
  ; notice_at : Clock.Mono.t option
  ; observed : slot
  }
type t =
  { selected_window : window
  ; day : report
  ; longer : report
  ; detail : (string * report) option
  }

let missing =
  { request_at = None; streamed_at = None; notice_at = None; observed = Observed.unreported }
let empty = { selected_window = Last_24h; day = missing; longer = missing; detail = None }

let window t = t.selected_window

let hours = function Last_24h -> 24 | Last_7d -> 7 * 24 | Last_14d -> 14 * 24

let width = function Last_24h -> `Hour | Last_7d | Last_14d -> `Day

let chart_window : window -> Masc_tui_ui.Chart.Time_window.t = function
  | Last_24h -> Last_24h
  | Last_7d -> Last_7d
  | Last_14d -> Last_14d

let cycle t =
  let selected_window =
    match t.selected_window with
    | Last_24h -> Last_7d
    | Last_7d -> Last_14d
    | Last_14d -> Last_24h
  in
  { t with selected_window; longer = missing; detail = None }

let leave_detail t = { t with detail = None }

let invalidate ~now t =
  let mark report =
    { report with notice_at = Some now; observed = Observed.invalidate report.observed }
  in
  { t with day = mark t.day; longer = mark t.longer
  ; detail = Option.map (fun (name, data) -> name, mark data) t.detail }

let daily = { window = Last_24h; tool = None }
let selected t = { window = t.selected_window; tool = None }

let for_tool t tool =
  match String.trim tool with
  | "" -> None
  | name -> Some { window = t.selected_window; tool = Some name }

let path { window; tool } =
  Wire_tool_series.path ~bucket:(width window) ~since_hours:(hours window)
    ?tool ()

let decode { window; tool } json =
  Wire_tool_series.decode_graphql ~bucket_width:(width window) ?tool_filter:tool json

let named tool t =
  match t.detail with
  | Some (held, report) when String.equal held tool -> report
  | Some _ | None -> missing

let detail ~tool t = (named (String.trim tool) t).observed

let target query t =
  match query.window, query.tool with
  | Last_24h, None -> Some `Daily
  | window, _ when window <> t.selected_window -> None
  | (Last_7d | Last_14d), None -> Some `Longer
  | _, Some name -> Some (`Named name)

let report t = function
  | `Daily -> t.day
  | `Longer -> t.longer
  | `Named name -> named name t

let observation query t =
  match target query t with
  | None -> Observed.unreported
  | Some owner -> (report t owner).observed

let selected_summary t = observation (selected t) t

let bucket_count (slot : slot) =
  match Observed.to_option slot with
  | Some report -> List.length report.series.buckets
  | None -> 0

type metric = Calls | Failures | Latency_p95

let samples metric buckets =
  let module S = Masc_tui_ui.Chart.Series in
  let data = Array.make (List.length buckets) S.Absent in
  List.iteri
    (fun i (b : Wire_tool_series.bucket) ->
      data.(i) <-
        match metric, b.activity with
        | (Calls | Failures), Series_idle -> S.Zero
        | Latency_p95, Series_idle -> S.Absent
        | Calls, Series_active s -> S.sample (Float.of_int s.calls)
        | Failures, Series_active s -> S.sample (Float.of_int s.failures)
        | Latency_p95, Series_active s -> S.sample s.p95_ms)
    buckets;
  data

let assign t owner next =
  match owner with
  | `Daily -> { t with day = next }
  | `Longer -> { t with longer = next }
  | `Named tool -> { t with detail = Some (tool, next) }

let reserve ~(read : Observed.read) query t =
  match target query t with
  | None -> t
  | Some owner ->
      let held = report t owner in
      (* The executor coalesces a notice behind the active GET. Keep the
         active owner's timestamp until a new read can actually start. *)
      let observed = Observed.reserve read held.observed in
      if observed == held.observed then t
      else assign t owner { held with request_at = Some read.since_ns; observed }

type 'error reception =
  | Ignored
  | Received of t
  | Failed of 'error * ((slot -> slot) -> t)

let compare_report (summary : Wire_tool_series.summary) (slot : slot) =
  match Observed.to_option slot with
  | None -> 1
  | Some prev -> Float.compare summary.series.generated_at_unix prev.series.generated_at_unix

let keep_current = function
  | Observed.Value { data; reading = Reading _; freshness = Fresh; observed_at } ->
      Observed.known ~observed_at data
  | Observed.Value { reading = Reading _; freshness = Stale; _ } as held ->
      Observed.settle Observed.answer_not_ready held
  | (Observed.Value { reading = Idle | Read_failed _; _ } | Observed.Unreported
    | Observed.Absent | Observed.Failed _ | Observed.Loading _) as held -> held

let receive ~started_at ~observed_at ~inspector query result t =
  match target query t with
  | None -> Ignored
  | Some (`Named tool) when not (Option.exists
      (fun name -> String.equal (String.trim name) tool) inspector) -> Ignored
  | Some owner ->
      let held = report t owner in
      let later = Option.exists (fun at -> Clock.Mono.compare at started_at > 0) in
      let set f =
        (* A follow-up can be running in the executor after the first
           receipt settled the slot. A newer notice still applies, even
           when the user left the view and no third GET was reserved. *)
        let observed = f held.observed in
        let observed =
          if later held.notice_at then Observed.invalidate observed else observed
        in
        assign t owner { held with request_at = Some started_at; observed }
      in
      if later held.request_at then Ignored
      else
        match result with
        | Error _ when later held.streamed_at -> Ignored
        | Error error -> Failed (error, set)
        | Ok summary ->
            let order = compare_report summary held.observed in
            if order < 0 || (order = 0 && later held.streamed_at)
            then Received (set keep_current)
            else Received (set (fun _ -> Observed.known ~observed_at summary))

let publish ~observed_at (summary : Wire_tool_series.summary) t =
  match summary.tool_filter, summary.series.bucket_width with
  | None, `Hour when compare_report summary t.day.observed >= 0 ->
      { t with day = { t.day with streamed_at = Some observed_at; notice_at = None;
                                  observed = Observed.known ~observed_at summary } }
  | None, `Hour -> t
  | Some _, _ | None, `Day -> t
