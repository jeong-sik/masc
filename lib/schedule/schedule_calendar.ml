type date = int
type key = Fixed of int | Region of string

let seconds_per_day = 86_400
let max_unix_seconds = 253_402_300_799.0

let day seconds =
  int_of_float (floor (seconds /. float_of_int seconds_per_day))
;;

let date text =
  (* Use UTC only to number the calendar day. Local midnight itself can
     be absent, as can a whole day following a change of date line. *)
  Option.map day (Time_codec.parse_rfc3339_opt (text ^ "T00:00:00Z"))
;;

let fixed name start =
  let pair i =
    match name.[start + i], name.[start + i + 1] with
    | ('0' .. '9' as a), ('0' .. '9' as b) ->
      Some ((Char.code a - Char.code '0') * 10 + Char.code b - Char.code '0')
    | _ -> None
  in
  match name.[start], pair 1, name.[start + 3], pair 4 with
  | (('+' | '-') as sign), Some hours, ':', Some minutes when hours < 24 && minutes < 60 ->
    let east = ((hours * 60) + minutes) * 60 in
    Some (Fixed (if sign = '-' then -east else east))
  | _ -> None
;;

let key text =
  match String.trim text with
  | "UTC" | "Etc/UTC" | "Z" -> Some (Fixed 0)
  | "KST" -> Some (Fixed (9 * 3600))
  | name when Iana_zone.is_region_key name -> Some (Region name)
  | name when String.length name = 6 -> fixed name 0
  | name when String.length name = 9 && String.sub name 0 3 = "UTC" -> fixed name 3
  | _ -> None
;;

let valid_key text = Option.is_some (key text)

let is_region text =
  match key text with
  | Some (Region _) -> true
  | Some (Fixed _) | None -> false
;;

type clock =
  { local_day : int -> int
  ; first : local:int -> int option
  ; repeating_from : int option
  }

module Zones = Map.Make (String)

(* Share successful reads for this server's lifetime. Missing files are
   never cached. A restart picks up the new set of system rules. *)
let zones = Atomic.make Zones.empty

type failure =
  | Unavailable_zone of { timezone : string; reason : string }
  | No_future_occurrence

let region name =
  match Zones.find_opt name (Atomic.get zones) with
  | Some clock -> Ok clock
  | None ->
    match Iana_zone.load name with
    | Error reason -> Error (Unavailable_zone { timezone = name; reason })
    | Ok zone ->
      let clock =
        { local_day = Iana_zone.local_day zone
        ; first = Iana_zone.first_instant zone
        ; repeating_from = Iana_zone.repeating_from_day zone
        }
      in
      let rec publish () =
        let previous = Atomic.get zones in
        match Zones.find_opt name previous with
        | Some found -> Ok found
        | None ->
          if Atomic.compare_and_set zones previous (Zones.add name clock previous)
          then Ok clock
          else publish ()
      in
      publish ()
;;

let resolve text =
  match key text with
  | None -> Error (Unavailable_zone { timezone = text; reason = "invalid time zone" })
  | Some (Region name) -> region name
  | Some (Fixed offset) ->
    Ok
      { local_day = (fun instant -> day (float_of_int (instant + offset)))
      ; first = (fun ~local -> Some (local - offset))
      ; repeating_from = None
      }
;;

let available text = Result.is_ok (resolve text)

(* Calendar dates and weekdays repeat after 400 Gregorian years. Beyond
   the last explicit transition the TZif footer repeats with them. A cron
   rule can select only gaps, e.g. 02:00 on every second Sunday in March. *)
let cycle_days = 146_097

let next ~from_date ~now ~timezone ~on_day ~times =
  let open Result.Syntax in
  let* clock = resolve timezone in
  if not (Float.is_finite now) || now < 0. || now >= max_unix_seconds
  then Error No_future_occurrence
  else
    let today = clock.local_day (int_of_float now) in
    let start = Option.fold ~none:today ~some:(max today) from_date in
    let cycle_start = Option.fold ~none:start ~some:(max start) clock.repeating_from in
    (* Include the first day of the next cycle since today's slot may
       have passed. Both the local date and the instant need four digits. *)
    let last = min (day max_unix_seconds) (cycle_start + cycle_days) in
    let rec search date =
      if date > last then Error No_future_occurrence
      else
        let midnight = date * seconds_per_day in
        let candidate seconds =
          match clock.first ~local:(midnight + seconds) with
          | Some instant when float_of_int instant > now && float_of_int instant <= max_unix_seconds ->
            Some (float_of_int instant)
          | Some _ | None -> None
        in
        if not (on_day (Unix.gmtime (float_of_int midnight))) then search (date + 1)
        else
          match List.find_map candidate times with
          | Some instant -> Ok instant
          | None -> search (date + 1)
    in
    search start
;;
