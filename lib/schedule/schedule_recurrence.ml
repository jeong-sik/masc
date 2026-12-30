open Result.Syntax

type recurrence =
  | One_shot
  | Interval of { interval_sec : int }
  | Daily of
      { hour : int
      ; minute : int
      ; second : int
      ; timezone : string
      }
  | Cron of
      { expression : string
      ; timezone : string
      }

let recurrence_kind = function
  | One_shot -> Schedule_contract_values.One_shot
  | Interval _ -> Schedule_contract_values.Interval
  | Daily _ -> Schedule_contract_values.Daily
  | Cron _ -> Schedule_contract_values.Cron
;;

let recurrence_kind_to_string recurrence =
  recurrence
  |> recurrence_kind
  |> Schedule_contract_values.recurrence_kind_to_string
;;

let recurrence_to_yojson recurrence =
  let kind = recurrence_kind_to_string recurrence in
  match recurrence with
  | One_shot -> `Assoc [ "kind", `String kind ]
  | Interval { interval_sec } ->
    `Assoc [ "kind", `String kind; "interval_sec", `Int interval_sec ]
  | Daily { hour; minute; second; timezone } ->
    `Assoc
      [ "kind", `String kind
      ; "hour", `Int hour
      ; "minute", `Int minute
      ; "second", `Int second
      ; "timezone", `String timezone
      ]
  | Cron { expression; timezone } ->
    `Assoc
      [ "kind", `String kind
      ; "expression", `String expression
      ; "timezone", `String timezone
      ]
;;

type recurrence_error =
  | Nonpositive_interval
  | Hour_out_of_range
  | Minute_out_of_range
  | Second_out_of_range
  | Unsupported_timezone
  | Invalid_cron of string
  | Impossible_date

(* Structural validity only. The decoder ([recurrence_of_yojson] ->
   [schedule_request_of_yojson] -> [Schedule_store]) and [create_request]
   share it, so a stored row loads whenever its interval is positive. Whether
   the runner can fire an interval as often as it says is a separate question,
   asked on create and modify by [interval_fires_as_declared]. *)
let validate_interval interval_sec =
  if interval_sec <= 0
  then Error Nonpositive_interval
  else Ok interval_sec
;;

let validate_daily ~known ~hour ~minute ~second ~timezone =
  if hour < 0 || hour > 23 then Error Hour_out_of_range
  else if minute < 0 || minute > 59 then Error Minute_out_of_range
  else if second < 0 || second > 59 then Error Second_out_of_range
  else if not (known timezone) then Error Unsupported_timezone
  else Ok (Daily { hour; minute; second; timezone })
;;

type cron_field =
  { starts_with_wildcard : bool
  ; values : int list
  }

type cron_spec =
  { minute : cron_field
  ; hour : cron_field
  ; dom : cron_field
  ; month : cron_field
  ; dow : cron_field
  }

let split_char sep value =
  let rec loop acc start idx =
    if idx >= String.length value
    then List.rev (String.sub value start (idx - start) :: acc)
    else if Char.equal value.[idx] sep
    then loop (String.sub value start (idx - start) :: acc) (idx + 1) (idx + 1)
    else loop acc start (idx + 1)
  in
  loop [] 0 0
;;

let int_of_token ~field token =
  try Ok (int_of_string token) with
  | Failure _ -> Error (Printf.sprintf "recurrence.cron.%s has non-numeric token: %s" field token)
;;

let dedupe_sorted values =
  values
  |> List.sort_uniq Int.compare
;;

let range_values ~field ~min_v ~max_v ~map_value start stop step =
  if step <= 0
  then Error (Printf.sprintf "recurrence.cron.%s step must be positive" field)
  else if start > stop
  then Error (Printf.sprintf "recurrence.cron.%s range start must be <= end" field)
  else if start < min_v || stop > max_v
  then
    Error
      (Printf.sprintf
         "recurrence.cron.%s value must be in %d..%d"
         field
         min_v
         max_v)
  else (
    let rec loop acc value =
      if value > stop
      then Ok (List.rev acc)
      else
        let* mapped = map_value value in
        let acc = mapped :: acc in
        (* Compare against the remaining bounded field before adding, so a
           valid large step cannot overflow into negative calendar values. *)
        if step > stop - value then Ok (List.rev acc)
        else loop acc (value + step)
    in
    loop [] start)
;;

let parse_cron_atom ~field ~min_v ~max_v ~map_value atom =
  let atom = String.trim atom in
  if String.equal atom ""
  then Error (Printf.sprintf "recurrence.cron.%s contains an empty token" field)
  else (
    let* base, explicit_step =
      match split_char '/' atom with
      | [ base ] -> Ok (base, None)
      | [ base; step_s ] ->
          let* step = int_of_token ~field step_s in
          Ok (base, Some step)
      | _ -> Error (Printf.sprintf "recurrence.cron.%s has invalid step syntax: %s" field atom)
    in
    let step = Option.value explicit_step ~default:1 in
    if step <= 0
    then Error (Printf.sprintf "recurrence.cron.%s step must be positive" field)
    else if String.equal base "*"
    then (
      let* values = range_values ~field ~min_v ~max_v ~map_value min_v max_v step in
      Ok { starts_with_wildcard = true; values })
    else (
      let* values = match split_char '-' base with
      | [ one ] ->
        (match explicit_step with
         | Some _ -> Error (Printf.sprintf
             "recurrence.cron.%s single-value steps are unsupported; use */s or n-m/s: %s"
             field atom)
         | None ->
             let* value = int_of_token ~field one in
             range_values ~field ~min_v ~max_v ~map_value value value step)
      | [ start_s; stop_s ] ->
        let* start = int_of_token ~field start_s in
        let* stop = int_of_token ~field stop_s in
        range_values ~field ~min_v ~max_v ~map_value start stop step
      | _ ->
        Error
          (Printf.sprintf
             "recurrence.cron.%s token must be *, n, n-m, */s, or n-m/s: %s"
             field
             atom)
      in
      Ok { starts_with_wildcard = false; values }))
;;

let parse_cron_field ~field ~min_v ~max_v ?(map_value = fun value -> Ok value) raw =
  let raw = String.trim raw in
  if String.equal raw ""
  then Error (Printf.sprintf "recurrence.cron.%s must be non-empty" field)
  else (
    match split_char ',' raw with
    | [] -> Error (Printf.sprintf "recurrence.cron.%s must be non-empty" field)
    | first :: rest ->
      let* first = parse_cron_atom ~field ~min_v ~max_v ~map_value first in
      let rec loop acc = function
        | [] -> Ok { first with values = dedupe_sorted acc }
        | atom :: rest ->
          let* parsed = parse_cron_atom ~field ~min_v ~max_v ~map_value atom in
          loop (List.rev_append parsed.values acc) rest
      in
      loop first.values rest)
;;

let parse_cron_expression expression =
  let fields =
    expression
    |> String.trim
    |> String.split_on_char ' '
    |> List.filter (fun part -> not (String.equal part ""))
  in
  match fields with
  | [ minute_s; hour_s; dom_s; month_s; dow_s ] ->
    let dow_map value =
      match value with
      | 7 -> Ok 0
      | value -> Ok value
    in
    let* minute = parse_cron_field ~field:"minute" ~min_v:0 ~max_v:59 minute_s in
    let* hour = parse_cron_field ~field:"hour" ~min_v:0 ~max_v:23 hour_s in
    let* dom = parse_cron_field ~field:"day_of_month" ~min_v:1 ~max_v:31 dom_s in
    let* month = parse_cron_field ~field:"month" ~min_v:1 ~max_v:12 month_s in
    let* dow = parse_cron_field ~field:"day_of_week" ~min_v:0 ~max_v:7 ~map_value:dow_map dow_s in
    Ok { minute; hour; dom; month; dow }
  | _ ->
    Error
      "recurrence.cron.expression must be a 5-field cron expression: minute hour day-of-month month day-of-week"
;;

let max_possible_day_of_month = function
  | 2 -> Some 29
  | 4 | 6 | 9 | 11 -> Some 30
  | 1 | 3 | 5 | 7 | 8 | 10 | 12 -> Some 31
  | _ -> None
;;

let cron_has_possible_date spec =
  (* With no leading wildcard, DOM/DOW use OR, so the non-empty DOW supplies
     future dates. Otherwise they use AND: a selected month must admit a
     selected DOM. That date eventually occurs on every weekday in the
     Gregorian cycle, including February 29. *)
  (not spec.dom.starts_with_wildcard && not spec.dow.starts_with_wildcard)
  || List.exists
       (fun month ->
          match max_possible_day_of_month month with
          | None -> false
          | Some max_day -> List.exists (fun day -> day <= max_day) spec.dom.values)
       spec.month.values
;;

let check ~known = function
  | One_shot -> Ok One_shot
  | Interval { interval_sec } ->
    let* interval_sec = validate_interval interval_sec in
    Ok (Interval { interval_sec })
  | Daily { hour; minute; second; timezone } ->
    validate_daily ~known ~hour ~minute ~second ~timezone
  | Cron { expression; timezone } ->
    if not (known timezone) then Error Unsupported_timezone
    else
      let* spec =
        parse_cron_expression expression |> Result.map_error (fun detail -> Invalid_cron detail)
      in
      if cron_has_possible_date spec
      then Ok (Cron { expression; timezone })
      else Error Impossible_date
;;

let check_recurrence = check ~known:Schedule_calendar.available
let check_recurrence_shape = check ~known:Schedule_calendar.valid_key

let field_matches field value = List.mem value field.values

let cron_day_matches spec tm =
  let dom_matches = field_matches spec.dom tm.Unix.tm_mday in
  let dow_matches = field_matches spec.dow tm.Unix.tm_wday in
  if spec.dom.starts_with_wildcard || spec.dow.starts_with_wildcard
  then dom_matches && dow_matches
  else dom_matches || dow_matches
;;

let cron_date_matches spec tm =
  field_matches spec.month (tm.Unix.tm_mon + 1) && cron_day_matches spec tm
;;

let second_of_day hour minute second = (hour * 3600) + (minute * 60) + second

let cron_times spec =
  List.concat_map
    (fun hour -> List.map (fun minute -> second_of_day hour minute 0) spec.minute.values)
    spec.hour.values
;;

type start_date = Schedule_calendar.date

let start_date = Schedule_calendar.date

let calendar_occurrence ?from_date ~now = function
  | One_shot | Interval _ -> Error Schedule_calendar.No_future_occurrence
  | Daily { hour; minute; second; timezone } ->
    Schedule_calendar.next ~from_date ~now ~timezone ~on_day:(fun _ -> true)
      ~times:[ second_of_day hour minute second ]
  | Cron { expression; timezone } ->
    match parse_cron_expression expression with
    | Error _ -> Error Schedule_calendar.No_future_occurrence
    | Ok spec when not (cron_has_possible_date spec) -> Error Schedule_calendar.No_future_occurrence
    | Ok spec ->
      Schedule_calendar.next ~from_date ~now ~timezone ~on_day:(cron_date_matches spec)
        ~times:(cron_times spec)
;;

let first_due_after ?from_date ~now recurrence =
  Result.to_option (calendar_occurrence ?from_date ~now recurrence)
;;
