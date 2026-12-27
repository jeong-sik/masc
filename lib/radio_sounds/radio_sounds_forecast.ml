module Calendar = Radio_sounds_calendar
module Config = Radio_station.Config
module Date = Radio_store.Date
module Laws = Radio_reel_laws
module Reel = Radio_sounds_reel
module Schedule = Radio_station.Schedule

module Minutes = Map.Make (Int)
module Files = Map.Make (String)

open Result.Syntax

type material = {
  clip : Reel.clip;
  days : (Date.t * Date.t) option;
  fresh : bool;
}

type shortage = {
  minute : int;
  kinds : Laws.kind list;
  first_slot : int;
  last_slot : int;
  slots : int;
  recordings : int;
}

type month = {
  name : string;
  materials : material list;
  gaps : (Laws.kind * Date.t) list;
  shortages : shortage list;
}

let compare_kind a b = String.compare (Reel.kind_name a) (Reel.kind_name b)

let compare_clip (a : Reel.clip) (b : Reel.clip) =
  let by_kind = compare_kind a.kind b.kind in
  if by_kind = 0 then String.compare a.sha256 b.sha256 else by_kind

let missing report = report.slots - report.recordings

type station = {
  calendar : Calendar.t;
  channel : string;
  continuous : bool;
  periods : (int * int) list;
  width : int;
  rest : int;
  zone : Iana_zone.t;
}

let windows t day =
  let edge hour = Schedule.boundary t.zone ~day ~hour in
  List.map (fun (a, b) -> edge a, edge b) t.periods

let possible t (clip : Reel.clip) slots =
  let rec loop = function
    | [] -> Ok false
    | (first, past) :: rest ->
      let* start = Calendar.first_play t.calendar clip.rule ~channel:t.channel ~first ~past ~seconds:clip.seconds in
      let complete = Option.fold ~none:false
          ~some:(fun at -> at +. clip.seconds <= float_of_int past) start in
      if Laws.fits_day t.continuous (Option.is_some clip.music_after) complete (Option.is_some start)
      then Ok true else loop rest in
  loop slots

let timed clips =
  let keep entries (clip : Reel.clip) =
    match clip.rule.minute with
    | None -> entries
    | Some minute ->
      Minutes.update minute (fun known -> Some (clip :: Option.value ~default:[] known)) entries in
  Minutes.bindings (List.fold_left keep Minutes.empty clips)

(* If at least one recording would fit, grant the entire eligible
   pool for this occurrence. Overcounting choices can only lower the
   shortage. The proof covers every pair within the retained run. *)
let pool t at past clips =
  let at_s = float_of_int at in
  let rec collect choices fits = function
    | [] -> Ok (if fits then Some choices else None)
    | (clip : Reel.clip) :: rest ->
      let* slot = Calendar.due t.calendar clip.rule ~channel:t.channel ~at:at_s ~seconds:clip.seconds in
      if slot <> Some at then collect choices fits rest
      else
        let complete = at_s +. clip.seconds <= float_of_int past in
        let fits = fits || Laws.fits_day t.continuous (Option.is_some clip.music_after) complete true in
        collect (Files.add clip.sha256 clip.kind choices) fits rest in
  collect Files.empty false clips

(* Newest first. An absent local hour has no slot and a fold can have
   two. The retained run crosses midnight and the end of a month. *)
let compare_runs t minute at options recent reports =
  let previous = Option.value ~default:[] (Minutes.find_opt minute recent) in
  let locked (time, _) = Laws.inside_rest time at t.width t.rest in
  let history = (at, options) :: List.filter locked previous in
  let rec consider best slots choices = function
    | [] -> best
    | (first_slot, pool) :: rest ->
      let choices = Files.union (fun _ same _ -> Some same) pool choices in
      let recordings = Files.cardinal choices in
      let prior = Option.fold ~none:0 ~some:missing best in
      let best = if not (Laws.stronger slots recordings prior) then best
        else
          let kinds = List.sort_uniq compare_kind (List.map snd (Files.bindings choices)) in
          Some { minute; first_slot; last_slot = at; slots; recordings; kinds } in
      consider best (slots + 1) choices rest in
  let reports = Minutes.update minute (fun best -> consider best 1 Files.empty history) reports in
  Minutes.add minute history recent, reports

let shortages t ~windows ~first ~past timed recent reports =
  let rec occurrences clips minute recent reports = function
    | [] -> Ok (recent, reports)
    | at :: rest ->
      let* choices = match List.find_opt (fun (a, b) -> a <= at && at < b) windows with
        | Some (_, end_) -> pool t at end_ clips
        | None -> Ok None in
      let recent, reports = match choices with
        | Some options -> compare_runs t minute at options recent reports
        | None -> recent, reports in
      occurrences clips minute recent reports rest in
  let rec loop recent reports = function
    | [] -> Ok (recent, reports)
    | (minute, clips) :: rest ->
      let* times = Calendar.times t.calendar ~minute ~first ~past in
      let* recent, reports = occurrences clips minute recent reports times in
      loop recent reports rest in
  loop recent reports timed

let track_day t day ~slots ~clips known =
  let rec loop used kinds = function
    | [] -> Ok (used, kinds)
    | (clip : Reel.clip) :: rest ->
      let* fits = possible t clip slots in
      if not fits then loop used kinds rest
      else
        let extend = function None -> Some (day, day) | Some (first, _) -> Some (first, day) in
        let used = Files.update clip.sha256 extend used in
        loop used (clip.kind :: kinds) rest in
  loop known [] clips

let month t ~today ~since ~until ~expected ~stock ~prior recent =
  let first = Date.day since and past = Date.day until in
  let midnight day = Schedule.boundary t.zone ~day ~hour:0 in
  let begin_at = midnight first and end_at = midnight past in
  let listed ((clip : Reel.clip), supplied) =
    if Calendar.in_month clip.rule ~supplied ~channel:t.channel ~month:(Date.month since)
         ~first:begin_at ~past:end_at
    then Some clip else None in
  let clips = List.sort compare_clip (List.filter_map listed stock) in
  let booked = timed clips in
  let rec visit number used recent reports gaps =
    if number >= past then Ok (used, recent, reports, gaps)
    else
      let* day = Date.of_day number in
      let slots = windows t number in
      let* used, kinds = track_day t day ~slots ~clips used in
      if number < today then visit (number + 1) used recent reports gaps
      else
        let* recent, reports = shortages t ~windows:slots ~first:(midnight number)
            ~past:(midnight (number + 1)) booked recent reports in
        let absent gaps kind =
          if List.mem kind kinds || List.mem_assoc kind gaps then gaps else (kind, day) :: gaps in
        visit (number + 1) used recent reports (List.fold_left absent gaps expected) in
  let+ used, recent, reports, gaps = visit first Files.empty recent Minutes.empty [] in
  let material (clip : Reel.clip) =
    let days = Files.find_opt clip.sha256 used in
    { clip; days; fresh = Option.is_some days && not (Files.mem clip.sha256 prior) } in
  let name = Date.month_to_string (Date.year since) (Date.month since) in
  let shortages = List.map snd (Minutes.bindings reports) in
  { name; materials = List.map material clips; gaps = List.rev gaps; shortages }, used, recent

let project (config : Config.t) (channel : Config.channel) calendar (stock : Reel.forecast) ~today =
  let periods = List.map (fun (s : _ Radio_schedule_laws.show) -> s.sh_start, s.sh_end) channel.air.ch_shows in
  let continuous = List.is_empty periods in
  let periods = if continuous then [ 0, 24 ] else periods in
  let t = { calendar; channel = channel.id; continuous; periods; zone = config.zone;
            width = config.timed_window_seconds; rest = config.timed_rest_seconds } in
  let target ((clip : Reel.clip), _) =
    if Calendar.targets clip.rule t.channel then Some clip.kind else None in
  let expected = List.sort_uniq compare_kind (Laws.Bumper :: Original :: List.filter_map target stock.stock) in
  (* Last month is the comparison base for the new recordings in this
     month. There is no assumption that a month has a fixed length. *)
  let rec project since offset prior recent =
    if offset = 3 then Ok []
    else
      let* until = Date.start_of_month today (offset + 1) in
      let* row, used, recent = month t ~today:(Date.day today) ~since ~until ~expected ~stock:stock.stock
          ~prior recent in
      let+ rest = project until (offset + 1) used recent in
      if offset < 0 then rest else row :: rest in
  let* since = Date.start_of_month today (-1) in
  project since (-1) Files.empty Minutes.empty
