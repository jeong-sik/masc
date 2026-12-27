module Config = Radio_station_config
module Laws = Radio_schedule_laws

type on_air = { show : Config.programme Laws.show option; starts : int; ends : int }

type occurrence = { programme : Config.programme Laws.show; first : int; past : int }

let day_seconds = 86_400
let hour_seconds = 3600
let hours_a_day = 24

(* What the local clock shows, as seconds since its own 1970-01-01 00:00. *)
let shown zone instant = instant + Iana_zone.offset_seconds zone instant

(* An offset lies within a day of UTC, so the two offsets around the clock time
   are the only ones it can have. [early] is right unless the clock jumps
   over the time or the change to that offset is still to come. Between the
   two the clock passes the time once. *)
let first_instant zone clock =
  let before = Iana_zone.offset_seconds zone (clock - day_seconds)
  and after = Iana_zone.offset_seconds zone (clock + day_seconds) in
  let early = clock - max before after and late = clock - min before after in
  let rec between low high =
    if high - low <= 1 then high
    else
      let middle = low + ((high - low) / 2) in
      if shown zone middle < clock then between middle high else between low middle in
  if shown zone early >= clock then early else between early late

let boundary zone ~day ~hour = first_instant zone ((day * day_seconds) + (hour * hour_seconds))

let broadcast_day zone now =
  let day = Iana_zone.local_day zone now in
  boundary zone ~day ~hour:0, boundary zone ~day ~hour:hours_a_day

let at zone (channel : Config.channel) now =
  (* Clocks can go back over the turn of an hour, as St John's did at 00:01.
     The hour that had begun then goes on. *)
  let rec place day hour =
    if hour = hours_a_day then place (day + 1) 0
    else
      let next = boundary zone ~day ~hour:(hour + 1) in
      if next <= now then place day (hour + 1) else (day, hour, next) in
  let local_day = Iana_zone.local_day zone now in
  let day, hour, next = place local_day ((shown zone now - (local_day * day_seconds)) / hour_seconds) in
  match Laws.show_at hour channel.air.ch_shows with
  | Some show ->
    { show = Some show; starts = boundary zone ~day ~hour:show.sh_start; ends = boundary zone ~day ~hour:show.sh_end }
  | None -> { show = None; starts = boundary zone ~day ~hour; ends = next }

(* A day's schedule repeats, and clocks that go back can add an hour. *)
let most_steps_back = hours_a_day + 1

let previous zone channel ~before =
  let rec back steps instant =
    if steps = 0 then None
    else
      let there = at zone channel instant in
      match there.show with
      | Some programme -> Some { programme; first = there.starts; past = there.ends }
      | None -> back (steps - 1) (there.starts - 1) in
  back most_steps_back (before - 1)

(* A day on which the clock skips the whole programme does not count. *)
let occurrences zone (channel : Config.channel) now ~counts =
  let of_show (programme : Config.programme Laws.show) =
    let rec from day =
      let first = boundary zone ~day ~hour:programme.sh_start and past = boundary zone ~day ~hour:programme.sh_end in
      if first < past && counts ~first ~past then { programme; first; past } else from (day + 1) in
    from (Iana_zone.local_day zone now) in
  List.stable_sort (fun a b -> Int.compare a.first b.first) (List.map of_show channel.air.ch_shows)

let today zone channel now = occurrences zone channel now ~counts:(fun ~first:_ ~past -> past > now)

let future zone (channel : Config.channel) ~after =
  if not channel.air.ch_enabled then []
  else occurrences zone channel after ~counts:(fun ~first ~past:_ -> first > after)

let next zone channel ~after = List.nth_opt (future zone channel ~after) 0

let host (channel : Config.channel) on_air = Laws.host_during channel.air on_air.show

let panel (station : Config.t) (channel : Config.channel) on_air =
  Laws.panel_during channel.air station.panelists on_air.show
