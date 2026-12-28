module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_panel_laws
module Piece = Radio_store_piece

open Radio_store_ask

open Result.Syntax

let floor_of channel = "panel_pickup:" ^ channel
let closed_through channel = "panel_closed_through:" ^ channel

let forget db key = Result.map ignore (Database.change db "DELETE FROM meta WHERE key = ?" [ Db.text key ])

let close db ~channel =
  let* () = forget db (floor_of channel) in
  let* last =
    Database.rows (Database.reading db) "SELECT max(rowid) FROM segments WHERE channel = ?" [ Db.text channel ]
      (fun row -> Db.number_or_null_at row 0) in
  let* last = Db.only last in
  Option.fold ~none:(Ok ()) ~some:(fun last -> Database.set_meta db (closed_through channel) (Int.to_string last)) last

(* -- What may go on the air. -- *)

let introduction db song =
  let* found =
    Database.rows db "SELECT intro_segment_id FROM track_intros WHERE track_segment_id = ?" [ Db.text song ]
      (fun row -> Db.text_at row 0) in
  Ok (List.nth_opt found 0)

let context_holds db id ~now =
  let* answers = by_reply db id in
  let* introduction = introduction db id in
  let question = Option.bind answers (fun kept -> kept.ask.ak_question) in
  let line = List.find_map Fun.id [ question; introduction ] in
  let* line = Piece.find db (Option.value line ~default:id) in
  match line with
  | None -> Ok false
  | Some { piece = { pc_thread = None; _ }; _ } -> Ok true
  | Some { piece = { pc_thread = Some thread; pc_channel = channel; _ } as line; _ } ->
    let* talk = conversation db ~channel ~thread in
    Ok (Laws.context_holds (Piece.oldest ~now) line (List.map exchange talk))

let reply_may_air db id ~starting ~now =
  let* known = by_reply db id in
  Ok (Option.fold ~none:false ~some:(fun kept -> Laws.may_air starting (Piece.oldest ~now) (exchange kept)) known)

let sources_stand db sources ~now =
  let+ pieces = Masc_result_list.map (Piece.find db) sources in
  let stands = Option.fold ~none:false ~some:(fun (kept : Piece.kept) -> Laws.stands (Piece.oldest ~now) kept.piece) in
  List.for_all stands pieces

let check_sources db sources ~now =
  let* current = sources_stand db sources ~now in
  if current then Ok ()
  else Error "Earlier prepared reply retired. Read radio_inbox again before answering."

let attach_sources db ~reply sources =
  let* sources = Column.texts sources in
  Result.map ignore
    (Database.change db
       "INSERT INTO prepared_reply_sources(source_id, reply_id) SELECT s.id, ? FROM json_each(?) given \
        JOIN segments s ON s.id = given.value WHERE s.status IN ('queued', 'playing')"
       [ Db.text reply; sources ])

(* -- Who has the floor. -- *)

let on_the_floor db channel = Database.meta db (floor_of channel)

let floor db ~channel ~programme =
  let* reply = on_the_floor db channel in
  let* known = Option.fold ~none:(Ok None) ~some:(by_reply db) reply in
  Ok (Option.bind known (fun kept ->
      if Laws.has_the_floor channel programme (exchange kept) then Some kept else None))

let leave_floor db ~channel ~programme =
  let* reply = on_the_floor (Database.reading db) channel in
  match reply with
  | None -> Ok ()
  | Some reply ->
    let* piece = Piece.find (Database.reading db) reply in
    let stays = Option.fold ~none:false ~some:(fun (kept : Piece.kept) -> Laws.belongs channel programme kept.piece) in
    if stays piece then Ok () else forget db (floor_of channel)

(* The clock can be set back while an answer of another conversation is out. *)
let talked_later db ~channel ~now (reply : Piece.kept) =
  let* there =
    Database.rows db
      "SELECT 1 FROM segments WHERE channel = ? AND started_at > ? AND programme_key = ? AND kind = 'voice' \
       AND is_panel = 1 AND status = 'finished' LIMIT 1"
      [ Db.text channel; Db.real now; Db.text_or_null reply.piece.pc_programme ] (fun _ -> Ok ()) in
  Ok (there <> [])

let hands_back db ~channel ~thread ~ask ?reply ~now () =
  let* known = find db ask in
  match known with
  | None | Some { reply = None; _ } -> Ok false
  | Some ({ reply = Some answer; _ } as kept) ->
    let* floor = on_the_floor db channel in
    let* later = talked_later db ~channel ~now answer in
    Ok (Laws.hands_back (Instant.parts now) channel thread floor reply later (exchange kept))

(* -- A song between two questions. -- *)

let ends_at (kept : Piece.kept) = kept.ends_at

let answer_before db (kept : kept) ~programme ~now =
  let ask = kept.ask in
  let* talk = conversation db ~channel:ask.ak_channel ~thread:ask.ak_thread in
  let before kept = Laws.ended_by (Instant.parts now) (ask.ak_turn - 1) ask.ak_host programme (exchange kept) in
  Ok (Option.bind (List.find_opt before talk) (fun kept -> Option.bind kept.reply ends_at))

(* An introduction can leave out which conversation it is about. *)
let talk_before db (intro : Piece.kept) =
  match intro.piece.pc_thread with
  | Some thread -> Ok (Some thread)
  | None ->
    let* asked =
      Database.rows db
        "SELECT q.thread_id FROM segments q JOIN panel_asks a ON a.ask_segment_id = q.id WHERE q.channel = ? \
         AND q.kind = 'voice' AND q.programme_key = ? AND q.started_at <= ? \
         ORDER BY q.started_at DESC, q.rowid DESC LIMIT 1"
        [ Db.text intro.piece.pc_channel; Db.text_or_null intro.piece.pc_programme;
          Column.real_or_null intro.started_at ]
        (fun row -> Db.text_or_null_at row 0) in
    Ok (Option.join (List.nth_opt asked 0))

let last_track db ~channel = Database.meta db ("last_track:" ^ channel)

let last_song db channel =
  let* id = last_track db ~channel in
  match id with
  | None -> Ok None
  | Some id ->
    let* song = Piece.find db id in
    let* intro = introduction db id in
    let* intro = Option.fold ~none:(Ok None) ~some:(Piece.find db) intro in
    Ok (Option.bind song (fun song -> Option.map (fun intro -> song, intro) intro))

let note_song db (kept : kept) ~programme =
  let now = Database.reading db in
  let* since = answer_before now kept ~programme ~now:kept.created_at in
  let* song = last_song now kept.ask.ak_channel in
  match since, song with
  | None, _ | _, None -> Ok ()
  | Some since, Some (song, intro) ->
    let* thread = talk_before now intro in
    if not (Laws.returns_after (Instant.parts since) programme song.piece intro.piece thread kept.ask) then Ok ()
    else
      Result.map ignore
        (Database.change db
           "INSERT INTO panel_returns(ask_id, track_segment_id) SELECT ?1, ?2 \
            WHERE NOT EXISTS (SELECT 1 FROM panel_returns WHERE track_segment_id = ?2)"
           [ Db.text kept.ask.ak_id; Db.text song.piece.pc_id ])

let after_song db ask =
  let* noted =
    Database.rows db "SELECT track_segment_id FROM panel_returns WHERE ask_id = ?" [ Db.text ask ]
      (fun row -> Db.text_at row 0) in
  let* song = Option.fold ~none:(Ok None) ~some:(Piece.find db) (List.nth_opt noted 0) in
  Ok (Option.fold ~none:false ~some:(fun (kept : Piece.kept) -> Laws.on_air kept.piece) song)

(* -- What was said. -- *)

let same (exchange : Laws.exchange) kept = String.equal kept.ask.ak_id exchange.ex_ask.ak_id

let said_before db ~channel ~thread draft =
  let* talk = conversation db ~channel ~thread in
  Ok (Option.bind (Laws.said_before draft (List.map exchange talk)) (fun found -> List.find_opt (same found) talk))

let opening db ~channel ~thread ~told =
  let* first =
    found db "a.channel = ? AND a.thread_id = ? ORDER BY a.turn_index LIMIT 1" [ Db.text channel; Db.text thread ] in
  Ok (List.find_opt (fun kept -> Option.is_some (Laws.quoted told (exchange kept))) first)

let latest_turn db thread =
  Result.map (fun asks -> List.nth_opt asks 0)
    (found db "a.thread_id = ? ORDER BY a.turn_index DESC LIMIT 1" [ Db.text thread ])

let participants db ~thread ~invitation =
  let* talk = found db "a.thread_id = ? ORDER BY a.turn_index" [ Db.text thread ] in
  let there = List.filter (fun kept -> Laws.took_part invitation (exchange kept)) talk in
  let names = List.concat_map (fun kept -> [ kept.ask.ak_host; kept.ask.ak_guest ]) there in
  let once seen name = if List.exists (String.equal name) seen then seen else name :: seen in
  Ok (List.rev (List.fold_left once [] names))

(* -- For the presenter. -- *)

let most_decisions = 20

let number_in db key =
  let* text = Database.meta db key in
  match text with
  | None -> Ok 0
  | Some text -> Option.to_result (int_of_string_opt text) ~none:(key ^ " is not a number")

(* Use the opening invitation's admission number, not the latest
   reply's airtime. Neither a missing question nor a later edit can
   make an old conversation cross a channel closure. *)
let opening_index db ~channel ~thread =
  let* first = found db "a.thread_id = ? ORDER BY a.turn_index LIMIT 1" [ Db.text thread ] in
  match first with
  | start :: _ when String.equal start.ask.ak_channel channel ->
    Ok (Option.map (fun (q : Laws.piece) -> q.pc_admitted) (Laws.question (exchange start)))
  | _ :: _ | [] -> Ok None

let recorded_close db ~channel ~now =
  let* rows =
    Database.rows db
      "SELECT COALESCE(MAX(s.rowid),0) FROM channel_closures c JOIN segments s ON s.id = c.segment_id \
       WHERE c.channel = ? AND c.closed_at <= ?"
      [ Db.text channel; Db.real now ] (fun row -> Db.number_at row 0) in
  Db.only rows

type closure = { channel : string; stopped : int; closed : int }

let closure db ~channel ~now =
  let* stopped = number_in db (closed_through channel) in
  let+ closed = recorded_close db ~channel ~now in
  { channel; stopped; closed }

let since_close db barrier ~thread =
  let+ first = opening_index db ~channel:barrier.channel ~thread in
  match first with
  | Some admitted -> Laws.since_close admitted barrier.stopped barrier.closed
  | None -> false

let continuing db ~channel ~thread ~now ~matches =
  let* first = opening_index db ~channel ~thread in
  let* latest = latest_turn db thread in
  match first, latest with
  | Some first, Some kept when String.equal kept.ask.ak_channel channel ->
    let* barrier = closure db ~channel ~now in
    let check = Option.fold ~none:(Ok false) ~some:matches in
    let* asked = check kept.question in
    let+ answered = check kept.reply in
    if Laws.continues first barrier.stopped barrier.closed (exchange kept) asked answered then Some kept else None
  | (None | Some _), (None | Some _) -> Ok None

let stopped_at db ~channel =
  let key = "stopped_at:" ^ channel in
  let* text = Database.meta db key in
  match text with
  | None -> Ok None
  | Some text ->
    Option.to_result (Option.map Option.some (float_of_string_opt text)) ~none:(key ^ " is not an instant")

let decided_early db ~channel ~host ~programme ?ask ~now () =
  let* closed = number_in db (closed_through channel) in
  let* stopped = stopped_at db ~channel in
  let oldest = Piece.oldest ~now in
  let* there =
    found db
      "a.host = ? AND a.channel = ? AND a.state IN ('answered', 'declined') AND q.started_at IS NULL \
       ORDER BY a.updated_at DESC, a.rowid DESC"
      [ Db.text host; Db.text channel ] in
  let decided kept =
    let asked = Option.fold ~none:true ~some:(String.equal kept.ask.ak_id) ask in
    let decision =
      Laws.decided_early host programme oldest closed (Option.map Instant.parts stopped) (exchange kept) in
    match decision, kept.ask.ak_question with
    | Some decision, Some question when asked ->
      let* holds = context_holds db question ~now in
      Ok (if holds then Some (kept, decision) else None)
    | Some _, Some _ | Some _, None | None, _ -> Ok None in
  let* decisions = Masc_result_list.map decided there in
  Ok (List.filteri (fun index _ -> index < most_decisions) (List.filter_map Fun.id decisions))

(* What came after the answer of [a], as the places in the playout tell. An
   answer without a piece has only the instant of its decision. *)
let since_the_answer =
  [ "EXISTS (SELECT 1 FROM panel_asks n WHERE n.thread_id = a.thread_id AND n.channel = a.channel \
     AND n.turn_index > a.turn_index)";
    "EXISTS (SELECT 1 FROM panel_asks n WHERE n.channel = a.channel AND n.id <> a.id AND n.created_at > a.updated_at)";
    "EXISTS (SELECT 1 FROM segments s WHERE s.channel = a.channel AND s.rowid > coalesce(r.rowid, 0) \
     AND (r.rowid IS NOT NULL OR s.created_at > a.updated_at) \
     AND (s.kind = 'track' OR (s.kind = 'voice' AND s.is_panel = 0)))" ]

(* Only the last callout that calls can count, and it is nearly always among
   the first of these. *)
let callouts_at_a_time = 16

let callout db ~channel ?host ?since () =
  let since = Option.map Instant.parts since in
  let batch passed =
    rows db ~extra:since_the_answer
      "a.channel = ? AND a.callout_guest IS NOT NULL \
       ORDER BY a.updated_at DESC, r.rowid DESC, a.turn_index DESC, a.rowid DESC LIMIT ? OFFSET ?"
      [ Db.text channel; Db.number callouts_at_a_time; Db.number passed ]
      (fun kept row ->
         let* co_next_turn = Column.flag_at row after_the_columns in
         let* co_asked_since = Column.flag_at row (after_the_columns + 1) in
         let* co_moved_on = Column.flag_at row (after_the_columns + 2) in
         Ok (kept, { Laws.co_ask = kept.ask; co_next_turn; co_asked_since; co_moved_on })) in
  let rec look passed =
    let* there = batch passed in
    let callouts = List.map snd there in
    if List.length there = callouts_at_a_time && not (List.exists (Laws.calls host since) callouts) then
      look (passed + callouts_at_a_time)
    else
      Ok (Option.bind (Laws.called host since callouts) (fun (found : Laws.callout) ->
          List.find_map
            (fun (kept, _) -> if String.equal kept.ask.ak_id found.co_ask.ak_id then Some kept else None) there)) in
  look 0
