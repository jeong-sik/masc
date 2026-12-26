open Result.Syntax

(* A footer date [Mm.w.d]: weekday [d] (0 is Sunday) of week [w] of month
   [m], week 5 being the last. The [Jn] and [n] forms are refused: no zone
   the system ships uses them, and CPython's zoneinfo reads them off POSIX
   (every [n] a day early, [J59] as Feb 29 in a leap year), so there is no
   answer to match. *)
type rule_date = { month : int; week : int; weekday : int }

(* A change's date and its local wall time in seconds, which may be negative
   or pass 24 hours (RFC 8536 3.3.1). *)
type change = { date : rule_date; time : int }

type daylight = { daylight_offset : int; starts : change; ends : change }
type footer = { standard_offset : int; daylight : daylight option }

type t = { transitions : int array; offsets : int array; initial : int; footer : footer option }

let search_path = [ "/usr/share/zoneinfo"; "/usr/lib/zoneinfo"; "/usr/share/lib/zoneinfo"; "/etc/zoneinfo" ]

let seconds_per_day = 86400
let default_change_time = 7200
let offset_hours = 24  (* POSIX: an offset is at most 24 hours *)
(* 24:59:59, the most a POSIX offset can write. A local time type past it is
   a damaged file, not a zone. *)
let largest_offset = (offset_hours * 3600) + (59 * 60) + 59
let change_hours = 167  (* RFC 8536 3.3.1: a change time is within 167 hours *)

(* -- Civil days (proleptic Gregorian), days since 1970-01-01. *)

let floor_div a b = if a >= 0 then a / b else - ((- a + b - 1) / b)

let days_from_civil year month day =
  let year = if month <= 2 then year - 1 else year in
  let era = floor_div year 400 in
  let year_of_era = year - era * 400 in
  let day_of_year = (153 * ((month + 9) mod 12) + 2) / 5 + day - 1 in
  era * 146097 + year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year - 719468

let year_of_days days =
  let shifted = days + 719468 in
  let era = floor_div shifted 146097 in
  let day_of_era = shifted - era * 146097 in
  let year_of_era =
    (day_of_era - day_of_era / 1460 + day_of_era / 36524 - day_of_era / 146096) / 365 in
  let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100) in
  let march_month = (5 * day_of_year + 2) / 153 in
  year_of_era + era * 400 + (if march_month >= 10 then 1 else 0)

let leap year = (year mod 4 = 0 && year mod 100 <> 0) || year mod 400 = 0

let days_in_month year month =
  match month with
  | 2 -> if leap year then 29 else 28
  | 4 | 6 | 9 | 11 -> 30
  | _ -> 31

(* 1970-01-01 was a Thursday. *)
let weekday days = (days mod 7 + 7 + 4) mod 7

let day_of year { month; week; weekday = wanted } =
  let first = days_from_civil year month 1 in
  let day = first + (wanted - weekday first + 7) mod 7 + (week - 1) * 7 in
  let last = first + days_in_month year month in
  if day >= last then day - 7 else day

(* -- The footer: a POSIX TZ string. *)

let peek text at = if at < String.length text then Some text.[at] else None

let is_digit at text = match peek text at with Some ('0' .. '9') -> true | Some _ | None -> false

(* One to [most] digits; a longer run is refused, so the value always fits. *)
let digits ~most text at =
  let rec stop i = if i - at < most && is_digit i text then stop (i + 1) else i in
  let finish = stop at in
  if finish = at then Error "a number is missing"
  else if is_digit finish text then Error "a number is too long"
  else Ok (int_of_string (String.sub text at (finish - at)), finish)

let name text at =
  match peek text at with
  | Some '<' ->
    (match String.index_from_opt text at '>' with
     | Some close when close > at + 1 -> Ok (close + 1)
     | Some _ | None -> Error "a quoted zone name is not closed")
  | Some ('A' .. 'Z' | 'a' .. 'z') ->
    let rec stop i =
      match peek text i with Some ('A' .. 'Z' | 'a' .. 'z') -> stop (i + 1) | Some _ | None -> i in
    let finish = stop at in
    if finish - at >= 3 then Ok finish else Error "a zone name needs three letters"
  | Some _ -> Error "the footer has an unexpected character"
  | None -> Error "a zone name is missing"

(* [+-]hh[:mm[:ss]] as signed seconds, hh at most [hours]. *)
let clock ~hours:limit text at =
  let sign, at = match peek text at with
    | Some '-' -> -1, at + 1
    | Some '+' -> 1, at + 1
    | Some _ | None -> 1, at in
  let* hours, at = digits ~most:3 text at in
  let part at = match peek text at with
    | Some ':' -> digits ~most:2 text (at + 1)
    | Some _ | None -> Ok (0, at) in
  let* minutes, at = part at in
  let* seconds, at = part at in
  if hours > limit || minutes > 59 || seconds > 59 then Error "a time is out of range"
  else Ok (sign * (hours * 3600 + minutes * 60 + seconds), at)

let in_range low high value = value >= low && value <= high

let change text at =
  let* date, at =
    match peek text at with
    | Some 'M' ->
      let* month, at = digits ~most:2 text (at + 1) in
      let* week, at = if peek text at = Some '.' then digits ~most:1 text (at + 1) else Error "a week is missing" in
      let* day, at = if peek text at = Some '.' then digits ~most:1 text (at + 1) else Error "a weekday is missing" in
      if in_range 1 12 month && in_range 1 5 week && in_range 0 6 day
      then Ok ({ month; week; weekday = day }, at)
      else Error "an M date is out of range"
    | Some _ | None -> Error "a footer date is not of the Mm.w.d form" in
  match peek text at with
  | Some '/' -> let* time, at = clock ~hours:change_hours text (at + 1) in Ok ({ date; time }, at)
  | Some _ | None -> Ok ({ date; time = default_change_time }, at)

(* POSIX offsets count west of UTC; the zone keeps them east. *)
let footer_of_string text =
  let* at = name text 0 in
  let* west, at = clock ~hours:offset_hours text at in
  let standard_offset = - west in
  if at = String.length text then Ok { standard_offset; daylight = None }
  else
    let* at = name text at in
    let* daylight_offset, at =
      match peek text at with
      | Some ',' | None -> Ok (standard_offset + 3600, at)
      | Some _ -> let* west, at = clock ~hours:offset_hours text at in Ok (- west, at) in
    if peek text at <> Some ',' then Error "daylight time names no dates"
    else
      let* starts, at = change text (at + 1) in
      if peek text at <> Some ',' then Error "daylight time names no end"
      else
        let* ends, at = change text (at + 1) in
        if at <> String.length text then Error "the footer has trailing text"
        else Ok { standard_offset; daylight = Some { daylight_offset; starts; ends } }

(* The offset of the latest change at or before [instant]. A change time can
   reach a week past its date, so a change written for one year can land in
   the next, and the order of start and end can differ by year: the rule is
   read for the years around the instant. Both changes of two years back
   come before it, so they seed the search. *)
let footer_offset footer instant =
  match footer.daylight with
  | None -> footer.standard_offset
  | Some { daylight_offset; starts; ends } ->
    let standard_offset = footer.standard_offset in
    let year = year_of_days (floor_div (instant + standard_offset) seconds_per_day) in
    let wall year change = day_of year change.date * seconds_per_day + change.time in
    (* A start is read in standard time, an end in daylight time. *)
    let start year = wall year starts - standard_offset, daylight_offset in
    let finish year = wall year ends - daylight_offset, standard_offset in
    let later (best_at, best) (at, offset) = if at <= instant && at > best_at then at, offset else best_at, best in
    let seed = let (s, _) as begun = start (year - 2) and (f, _) as ended = finish (year - 2) in
      if s > f then begun else ended in
    let _, offset =
      List.fold_left later seed
        (List.concat_map (fun year -> [ start year; finish year ]) [ year - 1; year; year + 1 ]) in
    offset

(* -- The TZif file. *)

type counts = { isutcnt : int; isstdcnt : int; leapcnt : int; timecnt : int; typecnt : int; charcnt : int }

let header bytes at =
  if String.length bytes < at + 44 then Error "a TZif file is cut short"
  else if not (String.equal (String.sub bytes at 4) "TZif") then Error "not a TZif file"
  else
    let count i = Int32.to_int (String.get_int32_be bytes (at + 20 + 4 * i)) in
    let counts = { isutcnt = count 0; isstdcnt = count 1; leapcnt = count 2; timecnt = count 3;
                   typecnt = count 4; charcnt = count 5 } in
    if List.exists (fun n -> n < 0)
         [ counts.isutcnt; counts.isstdcnt; counts.leapcnt; counts.timecnt; counts.typecnt; counts.charcnt ]
    then Error "a TZif header has a negative count"
    else Ok (bytes.[at + 4], counts, at + 44)

let block_length ~size counts =
  counts.timecnt * (size + 1) + counts.typecnt * 6 + counts.charcnt
  + counts.leapcnt * (size + 4) + counts.isstdcnt + counts.isutcnt

(* A 64-bit time outside OCaml's int is read as the nearest int: no instant
   an int can name lies beyond it. *)
let int_of_time value =
  if Int64.compare value (Int64.of_int min_int) < 0 then min_int
  else if Int64.compare value (Int64.of_int max_int) > 0 then max_int
  else Int64.to_int value

let block bytes ~size counts at =
  let length = block_length ~size counts in
  if String.length bytes < at + length then Error "a TZif file is cut short"
  else if counts.typecnt < 1 then Error "a TZif block has no local time type"
  else
    let time i =
      if size = 4 then Int64.of_int32 (String.get_int32_be bytes (at + 4 * i))
      else String.get_int64_be bytes (at + 8 * i) in
    let indexes = at + counts.timecnt * size in
    let types = indexes + counts.timecnt in
    let offset k = Int32.to_int (String.get_int32_be bytes (types + 6 * k)) in
    let times = Array.init counts.timecnt time in
    let kinds = Array.init counts.timecnt (fun i -> Char.code bytes.[indexes + i]) in
    let ascending = ref true in
    Array.iteri (fun i value -> if i > 0 && Int64.compare times.(i - 1) value >= 0 then ascending := false) times;
    if Array.exists (fun kind -> kind >= counts.typecnt) kinds then Error "a transition names no local time type"
    else if not !ascending then Error "transitions are not in order"
    else if Array.exists (fun k -> abs (offset k) > largest_offset) (Array.init counts.typecnt Fun.id)
    then Error "a local time type's offset is out of range"
    else Ok ({ transitions = Array.map int_of_time times; offsets = Array.map offset kinds;
               initial = offset 0; footer = None }, at + length)

(* A version 2 or later file repeats its data with 64-bit times after the
   version 1 block, which is skipped unread (RFC 8536 4). *)
let of_tzif bytes =
  let* version, counts, at = header bytes 0 in
  match version with
  | '\000' -> let* zone, _ = block bytes ~size:4 counts at in Ok zone
  | '2' | '3' | '4' ->
    let* second, counts, at = header bytes (at + block_length ~size:4 counts) in
    let* zone, at = block bytes ~size:8 counts at in
    if second <> version then Error "the two TZif headers name different versions"
    else if peek bytes at <> Some '\n' then Error "the TZif footer is missing"
    else
      (match String.index_from_opt bytes (at + 1) '\n' with
       | None -> Error "the TZif footer is not closed"
       | Some close when close = at + 1 -> Ok zone
       | Some close ->
         let* footer = footer_of_string (String.sub bytes (at + 1) (close - at - 1)) in
         Ok { zone with footer = Some footer })
  | _ -> Error "an unknown TZif version"

(* Every key the system ships fits these characters. Leaving out [.] keeps a
   key from climbing out of the zone folder. *)
let key_char = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' | '+' | '/' -> true | _ -> false

let valid_key key =
  String.for_all key_char key
  && not (List.exists (String.equal "") (String.split_on_char '/' key))

let is_region_key key =
  match String.split_on_char '/' key with
  | [] | [ _ ] | ("posix" | "right") :: _ -> false
  | _ :: _ :: _ -> valid_key key

let load ?(search_path = search_path) key =
  if not (valid_key key)
  then Error (Printf.sprintf "%S is not a time zone key" key)
  else
    (* A missing file sends the search to the next folder. A file that is
       there but cannot be read ends it with the reason, so a refused read
       is not taken for a missing zone. *)
    let read folder =
      let path = Filename.concat folder key in
      match In_channel.with_open_bin path In_channel.input_all with
      | bytes -> Some (Ok bytes)
      | exception Sys_error reason -> if Sys.file_exists path then Some (Error reason) else None in
    match List.find_map read search_path with
    | None -> Error (Printf.sprintf "no time zone %S" key)
    | Some (Error reason) -> Error reason
    | Some (Ok bytes) -> Result.map_error (fun reason -> key ^ ": " ^ reason) (of_tzif bytes)

let offset_seconds zone instant =
  let count = Array.length zone.transitions in
  (* The last transition at or before [instant], or -1. *)
  let rec search low high =
    if low > high then high
    else
      let middle = (low + high) / 2 in
      if zone.transitions.(middle) <= instant then search (middle + 1) high else search low (middle - 1) in
  let last = search 0 (count - 1) in
  match zone.footer with
  | Some footer when count = 0 || (last = count - 1 && zone.transitions.(last) < instant) ->
    footer_offset footer instant
  | Some _ | None -> if last < 0 then zone.initial else zone.offsets.(last)

let local_day zone instant = floor_div (instant + offset_seconds zone instant) seconds_per_day

(* Both lookups must include the pre-transition type and the footer, even
   when those offsets never occur in the explicit transitions. *)
let possible_offsets zone =
  let offsets = zone.initial :: Array.to_list zone.offsets in
  match zone.footer with
  | None -> offsets
  | Some { standard_offset; daylight = None } -> standard_offset :: offsets
  | Some { standard_offset; daylight = Some { daylight_offset; _ } } ->
    standard_offset :: daylight_offset :: offsets

let hourly zone ~minute =
  if minute < 0 || minute >= 60 then invalid_arg "Iana_zone.hourly";
  (* Within each UTC hour only offsets in this actual zone file can
     produce the requested wall time. Verify each candidate with the
     offset at that instant. This also works for transitions between
     two offsets that differ by less than an hour. *)
  let hour = 3600 in
  let within seconds = seconds - (floor_div seconds hour * hour) in
  let wanted = minute * 60 in
  let residue offset = within (wanted - offset) in
  let forward = List.sort_uniq Int.compare (List.map residue (possible_offsets zone)) in
  let backward = List.rev forward in
  let occurs at = within (at + offset_seconds zone at) = wanted in
  fun instant ->
    let base = instant - within instant in
    let rec seek from offsets step keep =
      let actual offset =
        let at = from + offset in
        if keep at && occurs at then Some at else None in
      match List.find_map actual offsets with
      | Some at -> at
      | None -> seek (from + step) offsets step keep in
    seek base backward (-hour) (fun at -> at <= instant),
    seek base forward hour (fun at -> at > instant)

(* The biggest offset gives the earliest instant. Check each candidate
   against the offset that actually applies at that instant. *)
let first_instant zone =
  let offsets = List.sort_uniq (fun a b -> Int.compare b a) (possible_offsets zone) in
  fun ~local ->
    List.find_map (fun offset ->
      let instant = local - offset in
      if offset_seconds zone instant = offset then Some instant else None) offsets

let repeating_from_day zone =
  match Array.length zone.transitions with
  | 0 -> None
  | n ->
    (* Start past the last transition even on the most advanced local clock.
       Divide before adding so a clamped transition at max_int stays valid. *)
    let last_day = floor_div zone.transitions.(n - 1) seconds_per_day in
    let whole_days = (largest_offset + seconds_per_day - 1) / seconds_per_day in
    Some (last_day + 1 + whole_days)
