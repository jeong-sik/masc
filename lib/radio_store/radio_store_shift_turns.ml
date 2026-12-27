module Ask = Radio_store_ask
module Cut = Radio_store_shift_cut
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_panel_laws
module Log = Radio_store_shift_log
module Piece = Radio_store_piece

open Result.Syntax

(* A return belongs to the first eligible line, even across a clock
   hour. A previous line on the same show may have resolved it already. *)
let prior db (cut : Cut.t) log =
  let host = cut.slot.sh_host and first = float_of_int cut.slot.sh_start in
  if not (Log.has_line log host) || cut.edge = Cut.From_start then Ok (Some first, None)
  else
    let* rows = Database.rows db
        "SELECT s.started_at,s.id FROM segments s WHERE s.channel=?1 AND s.kind='voice' AND s.started_at<?2 \
           AND s.programme_key=?3 AND s.ends_at>s.started_at AND s.speaker=?4 AND s.is_panel=0 \
           AND NULLIF(TRIM(s.audio_file),'') IS NOT NULL AND (?5 IS NULL OR s.start_seq<=?5) \
           AND s.status IN ('playing','finished','skipped') \
           AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id) \
             OR EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id)) \
         ORDER BY s.started_at DESC,s.rowid DESC LIMIT 1"
        [ Db.text cut.slot.sh_channel; Db.number cut.slot.sh_start; Db.text cut.key;
          Db.text host; Db.number_or_null (Option.map snd cut.range) ]
        (fun row ->
          let* at = Db.real_at row 0 in
          let+ id = Db.text_at row 1 in
          at, id) in
    match rows with
    | (at, id) :: _ when Cut.since cut at -> Ok (Some at, Some id)
    | [] | _ :: _ ->
      match cut.edge with
      | Entire -> Ok (None, None)
      | After at -> Ok (Some at, None)
      | From_start -> Ok (Some first, None)

let candidates db (cut : Cut.t) log =
  let* previous = prior db cut log in
  let after = match cut.edge with After at -> Some at | Entire | From_start -> None in
  Ask.in_slot db ~channel:cut.slot.sh_channel ~first:cut.slot.sh_start ~past:cut.slot.sh_end
    ~programme:(Some cut.key) ~range:cut.range ~after ~restart:(cut.edge = Cut.From_start)
    ~previous ~order:By_question

let linked_reply (cut : Cut.t) exchange (question : Laws.piece) asked =
  let ( let* ) = Option.bind in
  let ask = exchange.Laws.ex_ask in
  let* reply = Laws.reply exchange in
  let* started = reply.pc_started in
  let first = Instant.parts (float_of_int cut.slot.sh_start) in
  let past = Instant.parts (float_of_int cut.slot.sh_end) in
  if Laws.answered ask.ak_state &&
     Laws.response_within cut.key first past cut.range question reply (Instant.parts asked) started
  then Some (Instant.instant started, reply) else None

let outcome = function
  | Laws.Closed_turn state -> Ask.state_to_string state
  | At_cut -> "open_at_cut"
  | Unlinked -> "unlinked"
  | Playing_answer -> "playing"
  | Interrupted_answer -> "interrupted"
  | Not_aired -> "not_aired"

let optional f = function None -> `Null | Some x -> f x
let text = optional (fun s -> `String s)
let stamp = optional (fun at -> `Float at)

let return_line cut log ~host ~question ~asked ~decided =
  if decided < asked then None
  else
    match Log.returned log ~host ~after:decided ~question with
    | Some (at, id) when Cut.continuous cut asked at ->
      Some (`Assoc [ "id", `String id; "started_at", `Float at; "seconds_after_decision", `Float (at -. decided) ])
    | None | Some _ -> None

type turn = { question : bool; answer : bool; fields : Yojson.Safe.t }

let exchange (cut : Cut.t) log (kept : Ask.kept) =
  let first = float_of_int cut.slot.sh_start and past = float_of_int cut.slot.sh_end in
  let ( let* ) = Option.bind in
  let e = Ask.exchange kept and ask = kept.ask in
  let* q = Laws.question e in
  let* start = q.pc_started in
  if not (Laws.on_record q) then None
  else
    let asked = Instant.instant start and decided = kept.updated_at in
    let raw = linked_reply cut e q asked in
    let related = match raw, ask.ak_state with
      | Some (at, _), _ -> Cut.continuous cut asked at
      | None, (Expired | Declined) -> Cut.continuous cut asked decided
      | None, (Open | Answered | Withdrawn) -> true in
    let reply = if related then raw else None in
    let status = Option.map (fun (_, (p : Laws.piece)) -> p.pc_status) reply in
    let result = Laws.reported ask.ak_state (decided < past) related status in
    let missed = Laws.missed_turn result in
    let next =
      if missed && decided < past then
        return_line cut log ~host:ask.ak_host ~question:q.pc_id ~asked ~decided
      else None in
    let question = asked >= first in
    let response_here = Option.fold ~none:false ~some:(fun (at, _) -> at >= first) reply in
    let answer = Option.is_some reply in
    if not (Laws.mention question response_here (Option.is_some next) (missed && decided >= first && decided < past))
    then None
    else
      let said = if Laws.shows_answer result then Option.bind reply (fun (_, p) -> p.Laws.pc_words) else None in
      let fields = `Assoc [
        "ask_id", `String ask.ak_id; "host", `String ask.ak_host;
        "guest", (if Laws.shows_name ask.ak_state then `String ask.ak_guest else `Null);
        "question_status", `String (Piece.status_to_string q.pc_status); "asked_at", `Float asked;
        "question_from_earlier_slot", `Bool (not question);
        "question", (if Laws.finished q then text q.pc_words else `Null);
        "outcome", `String (outcome result); "answer", text said; "replied_at", stamp (Option.map fst reply);
        "decision_at", (if missed then `Float decided else `Null);
        "decision_from_earlier_slot", `Bool (missed && decided < first);
        "next_host_line", Option.value ~default:`Null next ] in
      Some { question; answer; fields }

let page db cut log ~offset ~limit =
  let+ candidates = candidates db cut log in
  let turns = List.filter_map (exchange cut log) candidates in
  let page = List.take limit (List.drop offset turns) in
  let count f = `Int (List.fold_left (fun n row -> n + Bool.to_int (f row)) 0 turns) in
  let next = if List.length turns - offset > limit then `Int (offset + limit) else `Null in
  [ "questions_started", count (fun row -> row.question); "answers_started", count (fun row -> row.answer);
    "exchanges", `List (List.map (fun row -> row.fields) page); "next_offset", next ]
