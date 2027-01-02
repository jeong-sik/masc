module Channels = Radio_store_channels
module Config = Radio_station.Config
module Database = Radio_store_database
module Instant = Radio_store_instant
module Mode = Radio_store_mode
module Piece = Radio_store_piece
module Playback = Radio_store_playback
module Presenters = Radio_store_presenters
module Programme = Radio_store_script_programme
module Requests = Radio_store_requests
module Schedule = Radio_station.Schedule
module Script = Radio_store_script
module Stage = Radio_store_stage
module Talk = Radio_store_talk
open Result.Syntax

module Laws = Radio_clock_laws

include Radio_store_clock_context

type 'a front = {
  id : string;
  private_question : bool;
  voice_ready : bool;
  item : 'a;
}

type 'a clip = { item : 'a; seconds : float }

type 'a available = {
  stage_audio : bool;
  outputs : string list;
  turn_running : bool;
  recording_request : (string * string) option;
  first : 'a front option;
  announced : 'a option;
  chime : 'a option;
  answer_by : float option;
  next_minute : float option;
  served : int option;
  timed : (Laws.occurrence * 'a) option;
  opening : 'a clip option;
  song : 'a clip option;
  news : 'a clip option;
  report : 'a clip option;
  part : 'a clip option;
  ambience : 'a option;
}

type 'a decision = {
  world : Laws.world;
  served : int;
  deadline : float;
  reason : Laws.boundary;
  action : Laws.action;
  start : 'a option;
}

let optional read = function
  | None -> Ok None
  | Some value -> Result.map Option.some (read value)

let rec any check = function
  | [] -> Ok false
  | item :: rest ->
    let* yes = check item in
    if yes then Ok true else any check rest

let inspect db station (channel : Config.channel) ~at =
  let* place = Presenters.now db station channel ~at in
  let* programme = Presenters.key place in
  let+ playing = Piece.playing db ~channel:channel.id in
  { station; place; programme; playing; at }

let context db base ~channel ~at =
  let* station = Channels.on_air db base in
  let* ch = Option.to_result ~none:("Unknown channel: " ^ channel)
      (List.find_opt (fun (ch : Config.channel) -> String.equal ch.id channel) station.channels) in
  if not ch.air.ch_enabled then Error ("Disabled channel: " ^ channel)
  else inspect db station ch ~at

let pause db ~channel (station : Config.t) =
  let* stopped = Talk.stopped_at db ~channel in
  let until at =
    let* _ = Instant.exact "stop" at in
    Instant.exact "end of stop" (at +. float_of_int station.idle_spot_delay_seconds) in
  optional until stopped

let programme db { station; place; _ } ~stage =
  let* pr_live = Mode.on_air db in
  let+ pr_stopped_until = pause db ~channel:place.channel.id station in
  let slot = Presenters.place place in
  { Laws.pr_live; pr_stopped_until; pr_stage = stage; pr_unfilled = slot.sl_empty;
    pr_booked = Option.is_some place.on_air.show; pr_reading = slot.sl_reads;
    pr_host = Option.is_some place.presenter }

let programme_end ctx =
  match ctx.place.channel.air.ch_shows with
  | [] -> None
  | _ :: _ -> Some (float_of_int ctx.place.on_air.ends)

let deadline ctx (available : _ available) =
  let _, midnight = Schedule.broadcast_day ctx.station.zone (Instant.second ctx.at) in
  let* ending = Instant.exact "broadcast day" (float_of_int midnight) in
  let* closing = optional (Instant.exact "programme end") (programme_end ctx) in
  let* timed = optional (Instant.exact "timed minute") available.next_minute in
  let+ window = optional (Instant.exact "answer deadline") available.answer_by in
  Laws.deadline ending closing timed window

(* A pickup is for this programme's answered question and its actual guest.
   An earlier booking with the same hours cannot keep the floor. *)
let pickup db ~channel ~programme ~hold =
  match programme with
  | None -> Ok Laws.No_pickup
  | Some programme ->
    let* answer = Talk.floor db ~channel ~programme in
    match Option.bind answer (fun kept -> kept.reply) with
    | None -> Ok Laws.No_pickup
    | Some reply ->
      match reply.ends_at with
      | Some at when reply.piece.pc_status = Radio_panel_laws.Finished ->
        let* at = Instant.exact "guest sign-off" at in
        if at > max_int - hold then Error "guest sign-off overflows the clock"
        else Ok (Laws.Signed_off at)
      | Some _ | None -> Ok Laws.Reply_on_air

let continues db ~at (line : Radio_panel_laws.piece) =
  let* last = Piece.last_finished db ~channel:line.pc_channel ~at in
  match last, line.pc_sort with
  | None, _ -> Ok false
  | Some last, Track ->
    let+ introduction = Talk.introduction db line.pc_id in
    Radio_panel_laws.named introduction last
  | Some _, (Voice | Spot) -> Script.follows_a_song db line.pc_id

let first db ctx (offered : _ front option) =
  let channel = ctx.place.channel.id in
  let* first = Piece.first db ~channel in
  match first, offered with
  | None, None -> Ok None
  | Some kept, Some line when String.equal kept.piece.pc_id line.id ->
    let* () = Radio_store_expiry.check db ~channel ~now:ctx.at in
    let+ ln_linked = continues db ~at:ctx.at kept.piece in
    let own = Radio_panel_laws.both_named kept.piece.pc_speaker ctx.place.presenter in
    Some { Laws.ln_private = line.private_question; ln_panel = kept.piece.pc_panel;
           ln_linked; ln_own_voice = own && line.voice_ready }
  | Some _, None -> Error "Missing the first queued item on this channel"
  | None, Some _ | Some _, Some _ -> Error "The offered recording is not first in playout order"

let classify db (kept : Piece.kept) =
  let* facts = Playback.read db kept in
  let piece = kept.piece in
  let kind = Piece.sort_to_string piece.pc_sort in
  let track = piece.pc_sort = Radio_panel_laws.Track in
  let spot = piece.pc_sort = Radio_panel_laws.Spot in
  let reading = Laws.book_sound facts.reading_play facts.reading_intro track facts.song_selected in
  match facts.station_play with
  | Some _ when reading -> Ok Laws.PL_reading
  | Some play ->
    Radio_clock_material.station ~kind ~name:play.category
      ~booked:(Option.is_some play.slot) ~chapter:(play.purpose = Playback.Reading_break)
  | None ->
    let air =
      if reading then Laws.PL_reading
      else Laws.unmarked facts.news piece.pc_panel track spot facts.is_fill in
    Radio_clock_material.unlabelled ~kind air

let active db ctx ~now =
  match ctx.playing with
  | None -> Ok (None, None)
  | Some kept ->
    let* ends = optional (Instant.exact "end of segment") kept.ends_at in
    if not (Laws.before_end now ends) then Ok (None, ends)
    else
      let* sound = classify db kept in
      if sound = Laws.PL_nothing then Error "a playing segment has no sound classification"
      else Ok (Some (sound, kept.piece.pc_id), ends)

let sound_of = function
  | None -> Laws.PL_nothing
  | Some (sound, _) -> sound

type broadcast = {
  regime : Laws.regime;
  slot : Laws.slot;
  air : Laws.playing;
  stage_audio : bool;
  segment : string option;
  queue : string list;
}

let broadcast stage station ~channel ~at =
  let* now = Instant.exact "clock" at in
  Database.snapshot (Stage.database stage) (fun db ->
    let* ctx = context db station ~channel ~at in
    let* playing, _ = active db ctx ~now in
    let air = sound_of playing and segment = Option.map snd playing in
    let* waiting = Piece.waiting db ~channel in
    let queue = List.map (fun (item : Piece.kept) -> item.piece.pc_id) waiting in
    let* stage_audio = Stage.has_audio stage ~channel ~at in
    let+ plan = programme db ctx ~stage:stage_audio in
    { regime = Laws.running now plan; slot = Laws.format_of plan; air; stage_audio; segment; queue })

let waiting db ctx ~live =
  match live, ctx.programme with
  | true, Some programme ->
    Radio_store_live_question.waiting db ctx.station ctx.place ~programme ~at:ctx.at
  | false, _ | true, None -> Ok false

let floor db ctx ~live ~hold (available : _ available) =
  let channel = ctx.place.channel.id in
  (* This is the settled queue. A previous programme's withdrawn item
     cannot bar the opening, and a private question is still a head. *)
  let* fl_line = first db ctx available.first in
  let* fl_question = waiting db ctx ~live in
  let+ fl_pickup = pickup db ~channel ~programme:ctx.programme ~hold in
  { Laws.fl_line; fl_question; fl_pickup; fl_turn = available.turn_running;
    fl_announced = Option.is_some available.announced; fl_chime = Option.is_some available.chime }

(* Only presenter copy can name a listener request. A guest reply and
   a newsroom story cannot lend their authors' permissions to a draft.
   The editorial identity includes credits and policy as well as the
   booking, so matching the playout key alone would be insufficient. *)
let reserved_request db ctx ~outputs ~since pending =
  let* scripts = Script.requests_kept db ~channel:ctx.place.channel.id () in
  match scripts with
  | [] -> Ok false
  | _ :: _ ->
    let* programme = Programme.of_context ctx in
    let eligible (kept : Script.kept) =
      (* Once queued, the song owns the request if there is one. Only
         a piece still waiting on this channel can retain that turn. *)
      let request =
        if Radio_scripts_laws.outstanding kept.script then Radio_store_copy.request kept.version.copy
        else Option.map fst (Script.promised kept) in
      match request with
      | None -> Ok false
      | Some id ->
        let script = kept.script in
        let* first = Instant.exact "first submission" kept.first_at in
        if Laws.reserves since first (List.mem id pending) (Radio_scripts_laws.to_record script)
           && String.equal script.sc_programme programme.id then
          Programme.assigned db ctx ~outputs ~reader:false script.sc_author
        else Ok false in
    any eligible scripts

let requests db ctx ~now ~outputs recording =
  let channel = ctx.place.channel.id in
  let start = match ctx.place.channel.air.ch_shows with
    | [] -> 0
    | _ :: _ -> Instant.parts (float_of_int ctx.place.on_air.starts) in
  let hold = Instant.parts (float_of_int ctx.station.request_hold_seconds) in
  let since = Laws.request_start now start hold in
  let recording = match recording, ctx.programme with
    | Some (key, id), Some active when String.equal key active -> Some id
    | Some _, _ | None, _ -> None in
  let* priority = Requests.priority db ~channel ~since ~recording in
  (* Consult the editorial queue only if the recording and the normal
     listener hold would otherwise leave the floor open for fill. *)
  let+ rq_reserved = match priority.pending with
    | [] -> Ok false
    | _ :: _ ->
      if priority.recording || priority.holds then Ok false
      else reserved_request db ctx ~outputs ~since priority.pending in
  { Laws.rq_pending = not (List.is_empty priority.pending); rq_recording = priority.recording;
    rq_holds = priority.holds; rq_reserved }

let offers (available : _ available) =
  let duration name = optional (fun (clip : _ clip) -> Instant.duration name clip.seconds) in
  let* of_opening = duration "opening" available.opening in
  let* of_song = duration "song" available.song in
  let* of_news = duration "news" available.news in
  let* of_report = duration "report" available.report in
  let+ of_part = duration "reading" available.part in
  { Laws.of_timed = Option.map fst available.timed; of_opening; of_song; of_news; of_report; of_part;
    of_ambience = Option.is_some available.ambience }

let start (available : _ available) floor action =
  let required = function
    | Some _ as offered -> Ok offered
    | None -> Error "the clock selected an unavailable start" in
  let queued = Option.map (fun (line : _ front) -> line.item) available.first in
  let clip offered = required (Option.map (fun (clip : _ clip) -> clip.item) offered) in
  match (action : Laws.action) with
  | A_continue | A_stop | A_silence -> Ok None
  | A_ambience -> required available.ambience
  | A_queue ->
    (match Laws.follows floor with
     | Nobody -> Error "the queue has no successor"
     | From_queue -> required queued
     | Announced_song -> required available.announced
     | Reply_chime -> required available.chime)
  | A_panel -> required queued
  | A_timed -> required (Option.map snd available.timed)
  | A_opening -> clip available.opening
  | A_song -> clip available.song
  | A_report -> clip available.report
  | A_news -> clip available.news
  | A_read -> clip available.part

let decide db station ~channel ~at ~observe =
  let* now = Instant.exact "clock" at in
  let* ctx = context db station ~channel ~at in
  let* (available : _ available) = observe ctx in
  let served = Option.value ~default:0 available.served in
  if served < 0 || Option.fold ~none:false ~some:(fun (oc, _) -> oc.Laws.oc_slot < 0) available.timed
  then Error "a booked minute cannot be negative"
  else
    let hold = Instant.parts (float_of_int ctx.station.panel_pickup_hold_seconds) in
    let* plan = programme db ctx ~stage:available.stage_audio in
    let* cut = deadline ctx available in
    let* floor = floor db ctx ~live:plan.pr_live ~hold available in
    let* requests = requests db ctx ~now ~outputs:available.outputs available.recording_request in
    let* offers = offers available in
    let* active, ends = active db ctx ~now in
    let world = Laws.world_of Instant.scale now hold cut plan
        floor requests offers (sound_of active) ends in
    let action = Laws.clock served world in
    let+ start = start available floor action in
    { world; served; deadline = Instant.instant cut.lim_at; reason = cut.lim_reason; action; start }

let read writing = decide (Database.reading writing)

let replay stage station ~channel ~at ~observe =
  Database.snapshot (Stage.database stage) (fun db ->
    let observe ctx =
      let* stage_audio = Stage.has_audio stage ~channel ~at in
      let* (available : _ available) = observe ctx ~stage_audio in
      if Bool.equal stage_audio available.stage_audio then Ok available
      else Error "The clock observation disagrees with the recorded stage" in
    decide db station ~channel ~at ~observe)
