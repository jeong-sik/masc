module Laws = Signal_pulse_laws

type t = { expression : string; schedule : Laws.schedule }

type error =
  | Field_count of string
  | Empty_element of string
  | Bad_step of string
  | Bad_range of string
  | Out_of_bounds of string
  | Bad_token of string
  | Range_out_of_bounds of string
  | Too_many_digits of string

let ( let* ) = Result.bind
let sunday_alias = 7

type bounds = { low : int; high : int; seven_is_sunday : bool }

let minute_bounds = { low = 0; high = 59; seven_is_sunday = false }
let hour_bounds = { low = 0; high = 23; seven_is_sunday = false }
let day_bounds = { low = 1; high = 31; seven_is_sunday = false }
let month_bounds = { low = 1; high = 12; seven_is_sunday = false }
let weekday_bounds = { low = 0; high = 6; seven_is_sunday = true }

(* A field is read into a set of small numbers held as bits: bit n is set when
   n is in it. The largest, minutes, needs 60 bits. *)
let rec add_range set ~start ~stop ~step ~map =
  if start > stop then set else add_range (set lor (1 lsl map start)) ~start:(start + step) ~stop ~step ~map

let number part text ~not_digits =
  match Signal_text.ascii_number text with
  | `Number value -> Ok value
  | `Not_digits -> Error (not_digits part)
  | `Too_long -> Error (Too_many_digits part)

let cut separator text =
  match String.index_opt text separator with
  | Some at -> Some (String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1))
  | None -> None

(* One item of a field, added to [set]: _parse_cron_field's loop body. *)
let item bounds ~spec set part =
  if String.length part = 0 then Error (Empty_element spec)
  else begin
    let* base, step =
      match cut '/' part with
      | None -> Ok (part, None)
      | Some (base, step) ->
        let* step = number part step ~not_digits:(fun part -> Bad_step part) in
        if step <= 0 then Error (Bad_step part) else Ok (base, Some step) in
    let* range =
      if String.equal base "*" then Ok (`Range (bounds.low, bounds.high))
      else
        match cut '-' base with
        | Some (first, last) -> (
          let first = Signal_text.ascii_number first and last = Signal_text.ascii_number last in
          match (first, last) with
          | `Number first, `Number last -> Ok (`Range (first, last))
          | (`Not_digits, (`Not_digits | `Number _ | `Too_long)) | ((`Number _ | `Too_long), `Not_digits) ->
            Error (Bad_range part)
          | (`Too_long, (`Number _ | `Too_long)) | (`Number _, `Too_long) -> Error (Too_many_digits part))
        | None ->
          let* value = number part base ~not_digits:(fun part -> Bad_token part) in
          let value = if bounds.seven_is_sunday && value = sunday_alias then 0 else value in
          if value < bounds.low || value > bounds.high then Error (Out_of_bounds part)
          else Ok (match step with Some _ -> `Range (value, bounds.high) | None -> `Single value) in
    match range with
    | `Single value -> Ok (set lor (1 lsl value))
    | `Range (start, stop) ->
      let step = Option.value step ~default:1 in
      if bounds.seven_is_sunday && stop = sunday_alias then
        if start < bounds.low || start > sunday_alias || start > stop then Error (Range_out_of_bounds part)
        else Ok (add_range set ~start ~stop ~step ~map:(fun day -> if day = sunday_alias then 0 else day))
      else if start < bounds.low || stop > bounds.high || start > stop then Error (Range_out_of_bounds part)
      else Ok (add_range set ~start ~stop ~step ~map:Fun.id)
  end

let field bounds spec =
  List.fold_left (fun set part -> Result.bind set (fun set -> item bounds ~spec set part)) (Ok 0) (String.split_on_char ',' spec)

let wildcard spec = String.equal spec "*" || String.equal spec "*/1"

let members set bounds = List.filter (fun value -> set land (1 lsl value) <> 0) (List.init (bounds.high + 1) Fun.id)

let parse text =
  let expression = Signal_text.strip text in
  match Signal_text.split expression with
  | [ minute; hour; day; month; weekday ] ->
    let* minutes = field minute_bounds minute in
    let* hours = field hour_bounds hour in
    let* days_of_month = field day_bounds day in
    let* months = field month_bounds month in
    let* days_of_week = field weekday_bounds weekday in
    Ok
      { expression;
        schedule =
          { Laws.minutes = members minutes minute_bounds;
            hours = members hours hour_bounds;
            days_of_month = members days_of_month day_bounds;
            months = members months month_bounds;
            days_of_week = members days_of_week weekday_bounds;
            every_day_of_month = wildcard day;
            every_day_of_week = wildcard weekday } }
  | [] | [ _ ] | [ _; _ ] | [ _; _; _ ] | [ _; _; _; _ ] | _ :: _ :: _ :: _ :: _ :: _ :: _ -> Error (Field_count text)

let expression cron = cron.expression
let schedule cron = cron.schedule

module Local_time = struct
  type t = { clock : Laws.clock; minute : int }

  let make ~minute (tm : Unix.tm) =
    { clock =
        { Laws.minute = tm.tm_min; hour = tm.tm_hour; day_of_month = tm.tm_mday; month = tm.tm_mon + 1;
          day_of_week = tm.tm_wday };
      minute }

  let seconds_per_minute = 60.
  let at seconds = make ~minute:(Float.to_int (Float.floor (seconds /. seconds_per_minute))) (Unix.localtime seconds)
  let minute time = time.minute
end

let matches cron (time : Local_time.t) = Laws.matches cron.schedule time.clock
