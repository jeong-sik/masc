module Config = Radio_station.Config
module Date = Radio_store.Date
module Instant = Radio_store.Instant
module Laws = Radio_reel_laws

open Result.Syntax

type rule = {
  channels : string list;
  months : int list;
  first : float option;
  past : float option;
  minute : int option;
}

type t = {
  zone : Iana_zone.t;
  width : int;
  minutes : (int * (int -> int * int)) list;
  station : (int -> int * int) list;
}

let create (st : Config.t) rules =
  let all = st.timed_minutes @ List.filter_map (fun rule -> rule.minute) rules in
  let minutes = List.map (fun m -> m, Iana_zone.hourly st.zone ~minute:m) (List.sort_uniq Int.compare all) in
  let station = List.filter_map (fun m -> List.assoc_opt m minutes) st.timed_minutes in
  { zone = st.zone; width = st.timed_window_seconds; minutes; station }

let relative t second =
  let add found pair =
    let prior, later = pair second in
    match found with
    | None -> Some (prior, later)
    | Some (before, after) -> Some (Int.max prior before, Int.min later after) in
  List.fold_left add None t.station

let window t ~now =
  let second = Instant.second now in
  match relative t second with
  | Some (slot, next) when Laws.within slot second t.width ->
    Some (slot, Int.min (slot + t.width) next)
  | Some _ | None -> None

let following t ~after = Option.map snd (relative t (Instant.second after))

let member values key = List.is_empty values || List.mem key values
let targets rule id = member rule.channels id

let in_month rule ~supplied ~channel ~month ~first ~past =
  let overlaps =
    Option.fold ~none:true ~some:(fun end_ -> float_of_int first < end_) rule.past &&
    Option.fold ~none:true ~some:(fun start -> start < float_of_int past) rule.first in
  Laws.in_month supplied (targets rule channel) (member rule.months month) overlaps

let begun rule at = Option.fold ~none:true ~some:(fun first -> first <= at) rule.first

let occupied t months at stop =
  match months with
  | [] -> Ok true
  | _ :: _ ->
    let* start = Date.at t.zone (Instant.second at) in
    let+ last = Date.at t.zone (int_of_float (Float.ceil stop) - 1) in
    let span = (Date.year last - Date.year start) * 12 + Date.month last - Date.month start in
    let rec all offset =
      offset > span || offset >= 12 ||
      (member months ((Date.month start - 1 + offset) mod 12 + 1) && all (offset + 1)) in
    member months (Date.month start) && member months (Date.month last) && all 1

let covers t rule ~channel ~at ~seconds =
  let stop = at +. seconds in
  let* () =
    if Float.is_finite at && Float.is_finite stop && at < stop then Ok ()
    else Error "the recording needs a finite, positive span" in
  let+ months = occupied t rule.months at stop in
  let whole = Option.fold ~none:true ~some:(fun past -> stop <= past) rule.past in
  Laws.covers (targets rule channel) (begun rule at) whole months

let lookup t minute =
  Option.to_result (List.assoc_opt minute t.minutes) ~none:"the booking is not in this station calendar"

let minute t rule =
  match rule.minute with
  | None -> Ok None
  | Some minute -> Result.map Option.some (lookup t minute)

let due t rule ~channel ~at ~seconds =
  let* lookup = minute t rule in
  match lookup with
  | None -> Ok None
  | Some around ->
    let now = Instant.second at in
    let slot, _ = around now in
    let* day = Date.at t.zone slot in
    let opened = begun rule (float_of_int slot) && member rule.months (Date.month day) in
    let+ allowed = covers t rule ~channel ~at ~seconds in
    if Laws.due slot now t.width opened allowed then Some slot else None

let seek t rule ~channel ~after ~inclusive ~until ~seconds ~rested ~served =
  let* lookup = minute t rule in
  match lookup with
  | None -> Ok None
  | Some _ when not (targets rule channel) -> Ok None
  | Some around ->
    (* The first instant worth checking is either the end of a rest
       or the inclusive opening of the campaign. Check the window
       containing it, then advance by real occurrences, never by 3600. *)
    let available = Option.fold ~none:after ~some:(Float.max after) rested in
    let earliest = Option.fold ~none:available ~some:(Float.max available) rule.first in
    let rec seek at =
      if at >= until || Option.fold ~none:false ~some:(fun past -> at +. seconds > past) rule.past then Ok None
      else
        let* booking = due t rule ~channel ~at ~seconds in
        match booking with
        | Some slot when (inclusive || at > after) && Laws.unserved served slot -> Ok (Some at)
        | Some _ | None ->
          let _, later = around (Instant.second at) in
          seek (float_of_int later) in
    seek earliest

let next t rule ~channel ~after ~until ~seconds ~rested ~served =
  seek t rule ~channel ~after ~inclusive:false ~until ~seconds ~rested ~served

let times t ~minute ~first ~past =
  let* around = lookup t minute in
  let rec collect rev time =
    if time >= past then Ok (List.rev rev)
    else collect (time :: rev) (snd (around time)) in
  let before, after = around first in
  collect [] (if before = first then first else after)

let first_play t rule ~channel ~first ~past ~seconds =
  let from = float_of_int first and until = float_of_int past in
  let start = Option.fold ~none:from ~some:(Float.max from) rule.first in
  if start >= until then Ok None
  else match rule.minute with
    | None ->
      let+ allowed = covers t rule ~channel ~at:start ~seconds in
      if allowed then Some start else None
    | Some _ ->
      seek t rule ~channel ~after:start ~inclusive:true ~until ~seconds ~rested:None ~served:None
