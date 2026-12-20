open Masc_tui_core
open Masc_tui_protocol

type window = Last_24h | Last_7d | Last_14d
type request = { window : window; tool : string option }
type slot = Wire_runtime.tool_series_summary Observed.t
type report = { owned_since : Clock.Mono.t option; observed : slot }
type t =
  { selected_window : window
  ; day : report
  ; longer : report
  ; detail : (string * report) option
  }

let missing = { owned_since = None; observed = Observed.unreported }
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

let invalidate t =
  let mark report = { report with observed = Observed.invalidate report.observed } in
  { t with day = mark t.day; longer = mark t.longer
  ; detail = Option.map (fun (name, data) -> name, mark data) t.detail }

let daily = { window = Last_24h; tool = None }
let selected t = { window = t.selected_window; tool = None }

let for_tool t tool =
  match String.trim tool with
  | "" -> None
  | name -> Some { window = t.selected_window; tool = Some name }

let path { window; tool } =
  Wire_runtime.tool_series_filtered_path ~bucket:(width window) ~since_hours:(hours window)
    ?tool ()

let decode { window; tool } json =
  Wire_runtime.decode_tool_series_summary_graphql ~bucket_width:(width window) ?tool_filter:tool json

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

let assign t owner at f =
  let next = { owned_since = Some at; observed = f (report t owner).observed } in
  match owner with
  | `Daily -> { t with day = next }
  | `Longer -> { t with longer = next }
  | `Named tool -> { t with detail = Some (tool, next) }

let reserve ~(read : Observed.read) query t =
  match target query t with
  | None -> t
  | Some owner -> assign t owner read.since_ns (Observed.supersede read)

let receiver ~started_at ~inspector query t =
  match target query t with
  | None -> None
  | Some (`Named tool) when not (Option.exists
      (fun name -> String.equal (String.trim name) tool) inspector) -> None
  | Some owner ->
      match (report t owner).owned_since with
      | Some when_started when Clock.Mono.compare when_started started_at > 0 -> None
      | Some _ | None -> Some (assign t owner started_at)

let publish ~observed_at (summary : Wire_runtime.tool_series_summary) t =
  match summary.tool_filter, summary.series.bucket_width with
  | None, `Hour ->
      (match Observed.to_option t.day.observed with
       | Some last when last.series.generated_at_unix > summary.series.generated_at_unix -> t
       | Some _ | None ->
           assign t `Daily observed_at (fun _ -> Observed.known ~observed_at summary))
  | Some _, _ | None, `Day -> t
