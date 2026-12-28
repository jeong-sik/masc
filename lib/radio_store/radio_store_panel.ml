module Ask = Radio_store_ask
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Piece = Radio_store_piece
module Signal = Radio_store_signal
module Signals = Radio_store_signals
module Standby = Radio_store_standby
module Talk = Radio_store_talk
module Text = Radio_station.Text

open Ask

open Result.Syntax

(* -- Open questions. -- *)

let undecided db ?channel ?guest ?host ?cutoff () =
  (* The index has only the open questions, and there are few. *)
  let* there =
    found db ~from:"panel_asks a INDEXED BY idx_asks_open_guest" "a.state = 'open' ORDER BY a.created_at, a.rowid"
      [] in
  let is value = Option.fold ~none:true ~some:(String.equal value) in
  let answerable kept =
    Option.fold ~none:true ~some:(fun cutoff -> Laws.usable (Instant.parts cutoff) (exchange kept)) cutoff in
  Ok (List.filter
        (fun kept ->
           is kept.ask.ak_channel channel && is kept.ask.ak_guest guest && is kept.ask.ak_host host && answerable kept)
        there)

let waits kept = Option.fold ~none:false ~some:Laws.queued (Laws.question (exchange kept))

let inbox db ?channel ?guest ~cutoff () =
  let* there = undecided db ?channel ?guest ~cutoff () in
  let waiting, live = List.partition waits there in
  Ok (live @ waiting)

let answerable db id ~question ~cutoff =
  let* known = find db id in
  Ok (Option.fold known ~none:false ~some:(fun kept ->
      let asks (piece : Laws.piece) = String.equal piece.pc_id question in
      Laws.usable (Instant.parts cutoff) (exchange kept)
      && Option.fold ~none:false ~some:asks (Laws.question (exchange kept))))

let introduces db piece =
  let* there =
    Database.rows db "SELECT 1 FROM track_intros WHERE intro_segment_id = ? LIMIT 1" [ Db.text piece ]
      (fun _ -> Ok ()) in
  Ok (there <> [])

let awaits_answer db ~channel ~programme ~cutoff ~may_wait =
  let* there = undecided db ~channel ~cutoff () in
  let reserves kept =
    let* introduces = Option.fold ~none:(Ok false) ~some:(introduces db) kept.ask.ak_question in
    Ok (Laws.reserves (Instant.parts cutoff) programme introduces (may_wait kept) (exchange kept)) in
  Result.map (List.exists Fun.id) (Masc_result_list.map reserves there)

let letter payload =
  let said = Signal.text_in payload in
  { Laws.lt_channel = said "channel"; lt_thread = said "thread_id"; lt_guest = said "guest"; lt_host = said "host" }

let question_of db ~guest ~binding (signal : Signal.kept) =
  let* known = Option.fold ~none:(Ok None) ~some:(find db) (Signal.text_in signal.payload "ask_id") in
  match known with
  | None -> Ok None
  | Some kept ->
    let* id = Signal.id ~binding Radio_signals_laws.Panel_ask ~key:(Signal.question_key kept.ask.ak_id) in
    let theirs = String.equal id signal.id && Laws.addressed guest (letter signal.payload) kept.ask in
    Ok (if theirs then Some kept else None)

let invitation db ~installation ~event ~guest =
  let* binding = Text.port "panel" guest in
  let* return = Text.port "return" guest in
  let sent condition values =
    Signal.found db ("kind = ? AND binding = ? AND reserved = 0 AND " ^ condition)
      (Db.text (Signal.kind_to_string Radio_signals_laws.Panel_ask) :: Db.text binding :: values) in
  let* received = sent "receipt_id = ?" [ Db.text event ] in
  let* on_its_way = sent "receipt_id IS NULL" [] in
  let rec look = function
    | [] -> Ok None
    | (signal : Signal.kept) :: rest ->
      (* A guest hears of a question over its own output or over its return line. *)
      let output = Signal.line signal in
      let* its_event = Signal.event ~installation ~output signal.id in
      if not (String.equal its_event event) then look rest
      else if not (String.equal output binding || String.equal output return) then Ok None
      else
        let* kept = question_of db ~guest ~binding signal in
        Ok (Option.map (fun kept -> kept, output) kept) in
  look (received @ on_its_way)

(* -- Asking and deciding. -- *)

let ask db ~question ~guest ~prompt ~review ~at =
  let* guest = Text.handle guest in
  let now = Database.reading db in
  let* piece = Piece.find now question in
  let invites = Option.bind piece (fun (kept : Piece.kept) ->
      Option.map (fun who -> kept.piece.pc_channel, who) (Laws.invites kept.piece)) in
  let* channel, (host, thread) =
    Option.to_result invites ~none:"Panel invitations require a host voice segment in a conversation" in
  let* turns =
    Database.rows now "SELECT turn_index FROM panel_asks WHERE thread_id = ?" [ Db.text thread ]
      (fun row -> Db.number_at row 0) in
  let* id = Database.fresh_id db in
  let* review =
    if review then Result.map Option.some (Signal.digest [ `String "panel-reply-review"; `String id ]) else Ok None in
  let instant = Instant.parts at in
  let kept =
    { ask =
        { ak_id = id; ak_channel = channel; ak_thread = thread; ak_host = host; ak_guest = guest; ak_prompt = prompt;
          ak_turn = Laws.next_turn turns; ak_question = Some question; ak_reply = None; ak_callout = None;
          ak_state = Laws.Open; ak_created = instant; ak_updated = instant };
      review; shared = false; reason = None; created_at = at; updated_at = at; question = piece; reply = None } in
  let* () = add db kept in
  let* (_ : int) = Standby.call_off db ~relief:guest ~reason:"panel_duty" ~at () in
  Ok kept

type decision =
  | Answers of { reply : string; callout : string option; shared : bool }
  | Declines of string
  | Withdraws of string
  | Runs_out

let state_of = function
  | Answers _ -> Laws.Answered
  | Declines _ -> Laws.Declined
  | Withdraws _ -> Laws.Withdrawn
  | Runs_out -> Laws.Expired

let settle db kept decision ~at =
  let state = state_of decision in
  if not (Laws.decides state kept.ask.ak_state) then Ok None
  else
    let ask = { kept.ask with ak_state = state; ak_updated = Instant.parts at } in
    let kept = { kept with updated_at = at } in
    let kept = match decision with
      | Answers { reply; callout; shared } ->
        { kept with ask = { ask with ak_reply = Some reply; ak_callout = callout }; shared }
      | Declines reason | Withdraws reason -> { kept with ask; reason = Some reason }
      | Runs_out -> { kept with ask; reason = Some "timeout" } in
    let* () = save db kept in
    Ok (Some kept)

let all db asks decision ~at =
  Result.map (List.filter_map Fun.id) (Masc_result_list.map (fun kept -> settle db kept decision ~at) asks)

let decide db id decision ~at =
  let* known = find (Database.reading db) id in
  match known with
  | None -> Ok false
  | Some kept -> Result.map Option.is_some (settle db kept decision ~at)

let no_notice db reason =
  Masc_result_list.iter (fun kept ->
      Signals.withdraw db Radio_signals_laws.Panel_ask ~ask:kept.ask.ak_id ~reason)

let expire db ~channel ~cutoff ~at =
  let* there = undecided (Database.reading db) ~channel () in
  let late = List.filter (fun kept -> Laws.overdue (Instant.parts cutoff) (exchange kept)) there in
  let* expired = all db late Runs_out ~at in
  let* () = no_notice db "panel_expired" expired in
  Ok expired

let withdrawn = "panel_withdrawn"

let retire_notices db ~ask =
  let stop kind = Signals.withdraw db kind ~ask ~reason:withdrawn in
  let* () = stop Panel_ask in
  stop Panel_reply

let close_channel db ~channel ~reason ~at =
  let* () = Talk.close db ~channel in
  let* there = undecided (Database.reading db) ~channel () in
  let* ended = all db there (Withdraws reason) ~at in
  let* () = Signals.withdraw_talk db ~channel ~reason:withdrawn in
  Ok (List.length ended)

let withdraw db id ~reason ~at =
  let* known = find (Database.reading db) id in
  let* ended = all db (Option.to_list known) (Withdraws reason) ~at in
  no_notice db withdrawn ended

let withdraw_before db ~channel start ~at =
  let* there = undecided (Database.reading db) ~channel () in
  Result.map ignore
    (all db (List.filter (fun kept -> kept.created_at < start) there) (Withdraws "programme_changed") ~at)

let withdraw_unheard db ~now =
  let* there = undecided (Database.reading db) () in
  let unheard kept =
    Option.fold ~none:false ~some:(Laws.never_played (Piece.oldest ~now)) (exchange kept).ex_question in
  let* ended = all db (List.filter unheard there) (Withdraws Piece.expired) ~at:now in
  no_notice db withdrawn ended

let expire_piece db id ~now =
  let* question = Ask.by_question (Database.reading db) id in
  let* () =
    match question with
    | None -> Ok ()
    | Some kept -> withdraw db kept.ask.ak_id ~reason:Piece.expired ~at:now in
  let* reply = Ask.by_reply (Database.reading db) id in
  match reply with
  | Some kept when Laws.answered kept.ask.ak_state ->
    Signals.withdraw db Radio_signals_laws.Panel_reply ~ask:kept.ask.ak_id ~reason:withdrawn
  | Some _ | None -> Ok ()
