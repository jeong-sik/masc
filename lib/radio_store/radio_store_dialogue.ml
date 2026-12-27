module Aired = Radio_store_aired
module Ask = Radio_store_ask
module Clock = Radio_store_clock
module Column = Radio_store_column
module Cut = Radio_store_shift_cut
module Database = Radio_store_database
module Db = Addon_database
module Handover = Radio_store_handover
module Instant = Radio_store_instant
module Laws = Radio_panel_laws
module Piece = Radio_store_piece
module Presenters = Radio_store_presenters
module Schedule = Radio_station.Schedule
module Recap = Radio_store_recap
module Talk = Radio_store_talk

open Result.Syntax

let text s = `String s
let stamp n = `Float (Instant.instant n)
let optional f = Option.fold ~none:`Null ~some:f

(* The presenter compares what listeners heard. A guest's private
   prompt cannot be a search term or part of the result. *)
let previous db ~programme (pair : Recap.pair) =
  let a = pair.item.ask in
  match pair.question.pc_words with
  | None -> Ok `Null
  | Some words ->
    let draft =
      { Laws.df_host = a.ak_host; df_guest = a.ak_guest; df_prompt = None;
        df_words = words; df_answer = pair.answer.pc_words; df_programme = Some programme;
        df_ask = None; df_before = Some a.ak_turn; df_told = [] } in
    let+ found = Talk.said_before db ~channel:a.ak_channel ~thread:a.ak_thread draft in
    match found with
    | None -> `Null
    | Some earlier ->
      match Laws.quoted [] (Ask.exchange earlier) with
      | None -> `Null
      | Some (q, r) ->
        `Assoc [ "ask_id", text earlier.ask.ak_id; "turn_index", `Int earlier.ask.ak_turn;
                 "question", optional text q.pc_words; "answer", optional text r.pc_words;
                 "asked_at", optional stamp q.pc_started; "answered_at", optional stamp r.pc_started ]

type interval = {
  channel : string;
  programme : string;
  first : int;
  now : float;
  seq : int;
  ended : float;
}

(* A recording that starts with an introduction only becomes music
   at its first note. An opening has its own start in the spot ledger. *)
let music db span =
  let+ rows = Database.rows db
      "SELECT 1 FROM segments \
       WHERE channel=?1 AND kind='track' AND started_at BETWEEN ?2 AND ?3 AND started_at<ends_at \
         AND (start_seq,started_at)>=(?4,?5) \
       UNION ALL SELECT 1 FROM interludes i JOIN segments s ON s.id=i.segment_id \
       WHERE i.music_at BETWEEN ?2 AND ?3 AND s.channel=?1 AND s.started_at IS NOT NULL \
         AND (s.start_seq,i.music_at)>=(?4,?5) AND i.music_at<s.ends_at \
       UNION ALL SELECT 1 FROM segments s JOIN station_plays p ON p.segment_id=s.id AND p.channel=s.channel \
       WHERE s.channel=?1 AND s.kind='spot' AND s.started_at BETWEEN ?2 AND ?3 AND s.started_at<s.ends_at \
         AND (s.start_seq,s.started_at)>=(?4,?5) AND p.category='opening' LIMIT 1"
      [ Db.text span.channel; Db.number span.first; Db.real span.now;
        Db.number span.seq; Db.real span.ended ] (fun _ -> Ok ()) in
  not (List.is_empty rows)

let interval db span =
  if span.seq <= 0 then Ok []
  else
    let+ spots = Database.rows db
        "SELECT s.started_at,s.duration,s.ends_at,s.status='finished' \
         FROM segments s JOIN station_plays p ON p.segment_id=s.id AND p.channel=s.channel \
         WHERE s.channel=? AND s.kind='spot' AND s.started_at BETWEEN ? AND ? AND s.programme_key=? \
           AND s.station_fill=1 AND s.start_seq>? AND p.category IN ('bumper','promo','weather','traffic')"
        [ Db.text span.channel; Db.number span.first; Db.real span.now; Db.text span.programme; Db.number span.seq ]
        (fun row ->
          let* started = Db.real_at row 0 in
          let* seconds = Db.real_at row 1 in
          let* ended = Column.real_or_null_at row 2 in
          let+ finished = Column.flag_at row 3 in
          Option.fold ~none:false
            ~some:(fun ended -> Aired.complete ~finished ~seconds ~started ~ended ~through:span.now) ended) in
    let count = List.fold_left (fun n whole -> n + Bool.to_int whole) 0 spots in
    if count = 0 then []
    else [ "reply_interval", `Assoc [ "seconds", `Int (int_of_float (span.now -. span.ended));
                                       "finished_spots", `Int count ] ]

let comment db span (ask : Laws.ask) =
  let+ lines = Database.rows db
      "SELECT s.text,s.ends_at FROM segments s INDEXED BY idx_segments_thread \
       WHERE s.thread_id=? AND s.channel=? AND s.programme_key=? AND s.speaker=? \
         AND s.kind='voice' AND s.is_panel=0 AND s.status='finished' AND s.start_seq>? \
         AND s.started_at<s.ends_at AND NULLIF(TRIM(s.audio_file),'') IS NOT NULL \
         AND NULLIF(TRIM(s.text),'') IS NOT NULL \
         AND NOT EXISTS (SELECT 1 FROM panel_asks a WHERE a.ask_segment_id=s.id) \
       ORDER BY s.start_seq DESC LIMIT 1"
      [ Db.text ask.ak_thread; Db.text span.channel; Db.text span.programme;
        Db.text ask.ak_host; Db.number span.seq ] (fun row ->
        let* words = Db.text_at row 0 in
        let+ ended = Db.real_at row 1 in
        words, ended) in
  match lines with
  | (words, ended) :: _ when ended <= span.now ->
    [ "host_comment", `Assoc [ "text", text words; "ended_at", `Float ended ] ]
  | _ :: _ | [] -> []

let after_reply db (ctx : Clock.context) ~programme (pair : Recap.pair) ended =
  let channel = ctx.place.channel.id and now = ctx.at and ask = pair.item.ask in
  let first = ctx.place.on_air.starts and past = ctx.place.on_air.ends in
  let* barrier = Talk.closure db ~channel ~now in
  let* after = Cut.live_interruption db ~channel ~programme ~now in
  let* rows = Ask.in_slot db ~channel ~first ~past ~programme:(Some programme) ~range:None
      ~after ~restart:true ~previous:(None, None) ~order:Latest_question in
  let units t = Instant.parts (float_of_int t) in
  if not (Laws.latest_answer programme (units first) (units past) barrier.stopped
            (Instant.parts now) ask (List.map Ask.exchange rows))
  then Ok []
  else
    let span = { channel; programme; first; now; seq = pair.answer.pc_order; ended = Instant.instant ended } in
    let* playing = music db span in
    let* elapsed = interval db span in
    let+ words = comment db span ask in
    let fields = [ "thread_id", text ask.ak_thread; "turn_index", `Int ask.ak_turn;
                   "music_since_reply", `Bool playing ] in
    [ "after_reply", `Assoc (fields @ elapsed @ words) ]

let for_presenter db (ctx : Clock.context) ~current ~actor ~matches (pair : Recap.pair) =
  let a = pair.item.ask and place = ctx.place in
  let own = Option.equal String.equal actor (Some a.ak_host) && String.equal place.channel.id a.ak_channel in
  let available = Option.fold ~none:true ~some:(String.equal a.ak_host) place.presenter in
  match ctx.programme with
  | None -> Ok []
  | Some _ when not (Laws.reads_return current own available) -> Ok []
  | Some programme ->
    match Presenters.require_authority db ctx.station place.channel ~by:actor ~at:ctx.at with
    | Error (Refused _) -> Ok []
    | Error (Failed why) -> Error why
    | Ok () ->
      let* held = Talk.continuing db ~channel:a.ak_channel ~thread:a.ak_thread ~now:ctx.at ~matches in
      match held with
      | None -> Ok []
      | Some _ ->
        let* earlier = previous db ~programme pair in
        let+ heard = match pair.answer.pc_ends with
          | Some ended when pair.answer.pc_status = Finished -> after_reply db ctx ~programme pair ended
          | Some _ | None -> Ok [] in
        ("previous_exchange", earlier) :: heard

type page = {
  handover : Yojson.Safe.t;
  fields : Radio_store_fields.fields;
}

let inherited db (ctx : Clock.context) =
  let place = ctx.place and zone = ctx.station.zone in
  let cut = place.on_air.starts and channel = place.channel in
  let* previous = Handover.read db zone channel cut in
  match previous with
  | None -> Ok (`Null, None)
  | Some handover ->
    let prior = Schedule.at zone channel (cut - 1) in
    let programme =
      if List.is_empty channel.air.ch_shows && Option.equal String.equal handover.host place.presenter
      then ctx.programme else None in
    let+ report = Recap.read db ~channel:channel.id ~first:prior.starts ~past:prior.ends
        ~programme ~scope:Handover in
    `Assoc (("panel_recap", Recap.json report) :: handover.details), Recap.latest report

(* A continuous programme can span several hours. Recover just the
   recorded answer that still holds the microphone for this presenter. *)
let pickup db (ctx : Clock.context) ~actor ~matches =
  let place = ctx.place in
  let channel = place.channel.id in
  match ctx.programme, actor with
  | Some programme, Some host when List.is_empty place.channel.air.ch_shows &&
                                  Option.equal String.equal actor place.presenter ->
    let* held = Talk.floor db ~channel ~programme in
    (match Option.bind held (fun item -> item.reply) with
     | Some { started_at = Some start; piece; _ } ->
       let slot = Schedule.at ctx.station.zone place.channel (Instant.second start) in
       let* prior = Recap.read db ~channel ~first:slot.starts ~past:slot.ends ~programme:ctx.programme
           ~scope:(Live ctx.at) in
       (match Recap.latest prior with
        | Some pair when String.equal host pair.item.ask.ak_host &&
                         String.equal pair.answer.pc_id piece.pc_id ->
          let* turn = Talk.continuing db ~channel ~thread:pair.item.ask.ak_thread ~now:ctx.at ~matches in
          (match turn with
           | Some latest when String.equal latest.ask.ak_id pair.item.ask.ak_id -> Ok (Some pair)
           | Some _ | None -> Ok None)
        | Some _ | None -> Ok None)
     | Some _ | None -> Ok None)
  | (Some _ | None), _ -> Ok None

let exchange db (ctx : Clock.context) ~actor ~matches recap prior =
  match Recap.latest recap, prior with
  | Some pair, _ -> Ok (Some pair)
  | None, Some (pair : Recap.pair) ->
    let thread = pair.item.ask.ak_thread and channel = ctx.place.channel.id in
    let* current = Talk.continuing db ~channel ~thread ~now:ctx.at ~matches in
    (match current with None -> pickup db ctx ~actor ~matches | Some _ -> Ok (Some pair))
  | None, None -> pickup db ctx ~actor ~matches

let opening db ~channel ~thread =
  let+ first = Talk.opening db ~channel ~thread ~told:[] in
  match first with
  | None -> `Null
  | Some pair ->
    match Laws.quoted [] (Ask.exchange pair) with
    | None -> `Null
    | Some (q, r) ->
      `Assoc [ "thread_id", text thread; "host", text pair.ask.ak_host; "guest", text pair.ask.ak_guest;
               "question", optional text q.pc_words; "answer", optional text r.pc_words ]

let read db (ctx : Clock.context) ~current ~actor ~matches ~show ~discussion =
  let place = ctx.place and now = ctx.at in
  let channel = place.channel.id in
  let* handover, prior = inherited db ctx in
  let* recap = Recap.read db ~channel ~first:place.on_air.starts ~past:place.on_air.ends
      ~programme:ctx.programme ~scope:(Live now) in
  let* last = exchange db ctx ~actor ~matches recap prior in
  let+ lines, first, details = match last with
    | None -> Ok ([], `Null, [])
    | Some pair ->
      let thread = pair.item.ask.ak_thread in
      let* entries = Piece.heard_in db ~channel ~thread ~words_only:false ~most:10 in
      let* lines = Masc_result_list.map show entries in
      let* first = if List.is_empty entries then Ok `Null else opening db ~channel ~thread in
      let+ details = if discussion then for_presenter db ctx ~current ~actor ~matches pair else Ok [] in
      lines, first, details in
  let fields =
    [ "panel_recap", Recap.json recap; "panel_thread", `List lines; "panel_opening", first ] @ details in
  { handover; fields }
