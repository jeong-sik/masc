(* The hourly and daily tool-call totals the Tools page charts, for
   [Query.toolSeries] and the mounted stream. *)

let is_ascii_digit = function '0' .. '9' -> true | _ -> false

let decimal_float_syntax raw =
  let length = String.length raw in
  let rec digits index =
    if index < length && is_ascii_digit raw.[index]
    then digits (index + 1)
    else index
  in
  let integer_end = digits 0 in
  if integer_end = 0
  then false
  else
    let fraction_end =
      if integer_end < length && Char.equal raw.[integer_end] '.'
      then digits (integer_end + 1)
      else integer_end
    in
    if fraction_end < length && Char.equal raw.[fraction_end] '.'
    then false
    else
      let exponent_start =
        if fraction_end < length
           && (Char.equal raw.[fraction_end] 'e' || Char.equal raw.[fraction_end] 'E')
        then
          let index = fraction_end + 1 in
          if index < length && (Char.equal raw.[index] '+' || Char.equal raw.[index] '-')
          then index + 1
          else index
        else fraction_end
      in
      if exponent_start = fraction_end
      then fraction_end = length
      else exponent_start < length && digits exponent_start = length
;;

let positive_float_param ~name ~default = function
  | None -> Ok default
  | Some raw ->
    (match if decimal_float_syntax raw then float_of_string_opt raw else None with
     | Some v when Float.is_finite v && v > 0.0 -> Ok v
     | Some _ | None -> Error (name ^ " must be a positive number"))
;;

(* [utc_offset_min] is signed, unlike the other numeric query values here: a
   viewer west of Greenwich sends a negative one. *)
let signed_int_param ~name ~default = function
  | None -> Ok default
  | Some raw ->
    let negative = String.length raw > 0 && Char.equal raw.[0] '-' in
    let digits = if negative then String.sub raw 1 (String.length raw - 1) else raw in
    (match
       if String.length digits > 0 && String.for_all is_ascii_digit digits
       then int_of_string_opt digits
       else None
     with
     | Some value -> Ok (if negative then -value else value)
     | None -> Error (name ^ " must be an integer"))
;;

let tool_series_max_tool_name_bytes = 128

let tool_name_param = function
  | None -> Ok None
  | Some raw ->
    if String.length raw > 0
       && String.length raw <= tool_series_max_tool_name_bytes
       && String.trim raw = raw
    then Ok (Some raw)
    else
      Error
        (Printf.sprintf
           "tool must be 1 to %d bytes with no leading or trailing whitespace"
           tool_series_max_tool_name_bytes)
;;

(* The store keys its rows by the internal tool name, while the charts and the
   models show the public one ([Execute] for [tool_execute]). A filter by a
   public name matched no row and drew an empty series. The filter goes through
   the projection the runtime uses to name a tool, and an internal or unknown
   name stays as sent. *)
let series_tool_filter raw =
  Result.map
    (Option.map Keeper_tool_descriptor_resolution.canonical_tool_name)
    (tool_name_param raw)
;;

type tool_series_request =
  { since_hours : float
  ; width : Tool_metrics_series.width
  ; utc_offset_min : int
  ; tool_name : string option
  }

let tool_series_window request ~until =
  Tool_metrics_series.sliding_window
    ~span_s:(request.since_hours *. Masc_time_constants.hour)
    ~until
    ~width:request.width
    ~utc_offset_min:request.utc_offset_min
;;

(* The window depends on the clock, so a request is checked against the clock
   once here, and the read builds its window again from the clock it runs at.
   The same request gives the same verdict at both times. *)
let tool_series_request req =
  let open Result.Syntax in
  let* since_hours =
    positive_float_param
      ~name:"since_hours"
      ~default:(Float.of_int Tool_metrics_series.default_since_hours)
      (Server_utils.query_param req "since_hours")
  in
  let* width =
    match Server_utils.query_param req "bucket" with
    | None -> Ok Tool_metrics_series.Hour
    | Some raw -> Tool_metrics_series.width_of_string raw
  in
  let* utc_offset_min =
    signed_int_param
      ~name:"utc_offset_min"
      ~default:0
      (Server_utils.query_param req "utc_offset_min")
  in
  let* tool_name = series_tool_filter (Server_utils.query_param req "tool") in
  let request = { since_hours; width; utc_offset_min; tool_name } in
  let* (_ : Tool_metrics_series.window) =
    tool_series_window request ~until:(Time_compat.now ())
  in
  Ok request
;;

type tool_series_snapshot = { frame : string; next_change_at : float }

let observe_tool_series ~config ~request ~now =
  let open Result.Syntax in
  let* window = tool_series_window request ~until:now in
  Tool_metrics_store.observe_series ~masc_root:(Workspace.masc_dir config)
    ~window ?tool_name:request.tool_name ()
;;

(* Keep the expensive scan in the pool, and with it the writing of its answer
   as text. Only SQLite knows when a commit changed the rows. Only the query
   knows when the moving window changes. *)
let tool_series_snapshot ~config ~request ~clock =
  Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
    let open Result.Syntax in
    let now = clock () in
    let* observed = observe_tool_series ~config ~request ~now in
    let json =
      Tool_metrics_series.to_json ~generated_at:now ?tool_name:request.tool_name
        ~public_names:Keeper_tool_descriptor_resolution.public_names_for_internal
        observed.series
    in
    Ok { frame = Sse_wire.format_event_yojson json; next_change_at = observed.next_change_at }))
;;

let tool_series_view
    ~(config : Workspace.config)
    ~since_hours
    ~width
    ?(utc_offset_min = 0)
    ?tool_name
    ()
  =
  match series_tool_filter tool_name with
  | Error detail -> Error detail
  | Ok tool_name ->
    let request = { since_hours; width; utc_offset_min; tool_name } in
    Pool_work.submit (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      let open Result.Syntax in
      let* observed = observe_tool_series ~config ~request ~now:(Time_compat.now ()) in
      Ok observed.series))
;;
