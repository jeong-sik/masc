module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_shifts_laws
module Text = Radio_station.Text

open Result.Syntax

type kept = {
  id : string;
  channel : string;
  slot_start : int;
  primary : string;
  relief : string;
  programme : string option;
  answer : Laws.answer;
  accepted_segment : string option;
  reason : string option;
  created_at : float;
  expires_at : float;
  updated_at : float;
}

type outcome = Covered of string | Passed of string | Timed_out | Called_off of string

let answers = Laws.[ Awaited; Accepted; Turned_down; Expired; Cancelled ]

let answer_to_string = function
  | Laws.Awaited -> "open"
  | Laws.Accepted -> "accepted"
  | Laws.Turned_down -> "declined"
  | Laws.Expired -> "expired"
  | Laws.Cancelled -> "cancelled"

let answer value = Db.text (answer_to_string value)

let answer_at row column =
  let* text = Db.text_at row column in
  Option.to_result (List.find_opt (fun answer -> String.equal (answer_to_string answer) text) answers)
    ~none:(Printf.sprintf "%S is no state of a standby offer" text)

let columns =
  "id, channel, slot_start, primary_host, relief_host, programme_key, state, accepted_segment_id, decline_reason, \
   created_at, expires_at, updated_at"

let read row =
  let* id = Db.text_at row 0 in
  let* channel = Db.text_at row 1 in
  let* slot_start = Db.number_at row 2 in
  let* primary = Db.text_at row 3 in
  let* relief = Db.text_at row 4 in
  let* programme = Db.text_or_null_at row 5 in
  let* answer = answer_at row 6 in
  let* accepted_segment = Db.text_or_null_at row 7 in
  let* reason = Db.text_or_null_at row 8 in
  let* created_at = Db.real_at row 9 in
  let* expires_at = Db.real_at row 10 in
  let* updated_at = Db.real_at row 11 in
  Ok { id; channel; slot_start; primary; relief; programme; answer; accepted_segment; reason; created_at; expires_at;
       updated_at }

let found db ?(from = "standby_offers") where values =
  Database.rows db (Printf.sprintf "SELECT %s FROM %s WHERE %s" columns from where) values read

let law kept =
  { Laws.of_host = kept.relief; of_answer = kept.answer; of_updated = Instant.parts kept.updated_at;
    of_expires = Instant.parts kept.expires_at }

(* -- Questions. -- *)

let find db id = Result.map (fun offers -> List.nth_opt offers 0) (found db "id = ?" [ Db.text id ])

let open_at offer ~at =
  offer.answer = Laws.Awaited && not (Laws.lapsed (Instant.parts at) (law offer))

let fields (kept : kept) =
  let text name = `String name in
  let optional = Option.fold ~none:`Null ~some:text in
  [ "id", text kept.id; "channel", text kept.channel; "slot_start", `Int kept.slot_start;
    "primary_host", text kept.primary; "relief_host", text kept.relief;
    "programme_key", optional kept.programme; "state", text (answer_to_string kept.answer);
    "accepted_segment_id", optional kept.accepted_segment; "decline_reason", optional kept.reason;
    "created_at", `Float kept.created_at; "expires_at", `Float kept.expires_at;
    "updated_at", `Float kept.updated_at ]

let awaited db ?channel ?relief ?now () =
  (* The index has only the offers without an answer, and there are few. *)
  let* there = found db ~from:"standby_offers INDEXED BY idx_standby_open" "state = 'open' ORDER BY created_at" [] in
  let is value = Option.fold ~none:true ~some:(String.equal value) in
  let still kept =
    Option.fold ~none:true ~some:(fun at -> open_at kept ~at) now in
  Ok (List.filter (fun kept -> is kept.channel channel && is kept.relief relief && still kept) there)

let asked_since db ~channel since =
  let* there = found db "channel = ? AND created_at >= ?" [ Db.text channel; Db.real since ] in
  let asked = List.filter (fun kept -> Laws.asked_already kept.answer) there in
  Ok (List.sort_uniq String.compare (List.map (fun kept -> kept.relief) asked))

let relief db ~channel ~primary ~programme ~since ~reminder ~boundary ~roster =
  let* told =
    Database.rows db
      "SELECT delivered_at FROM signals WHERE id = ? AND delivered_at IS NOT NULL AND terminal_error IS NULL"
      [ Db.text reminder ] (fun row -> Db.real_at row 0) in
  match told with
  | [] -> Ok Laws.Unanswered
  | told :: _ ->
    let* offers = found db "channel = ? AND programme_key = ? AND primary_host = ? AND created_at >= ?"
        [ Db.text channel; Db.text programme; Db.text primary; Db.real since ] in
    Ok (Laws.relief_from roster (Instant.parts told) (Instant.parts boundary) (List.map law offers))

(* -- Changes. -- *)

let offer db ~channel ~slot_start ~primary ~relief ~programme ~expires_at ~at =
  let* channel = Text.slug channel in
  let* primary = Text.handle primary in
  let* relief = Text.handle relief in
  let* id = Database.fresh_id db in
  let kept =
    { id; channel; slot_start; primary; relief; programme; answer = Laws.Awaited; accepted_segment = None;
      reason = None; created_at = at; expires_at; updated_at = at } in
  let* (_ : int) =
    Database.change db
      "INSERT INTO standby_offers(id, channel, slot_start, primary_host, relief_host, programme_key, state, \
       created_at, expires_at, updated_at) VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?8)"
      [ Db.text id; Db.text channel; Db.number slot_start; Db.text primary; Db.text relief; Db.text_or_null programme;
        answer kept.answer; Db.real at; Db.real expires_at ] in
  Ok kept

let meaning = function
  | Covered segment -> Laws.Accepted, Some segment, None
  | Passed reason -> Laws.Turned_down, None, Some reason
  | Timed_out -> Laws.Expired, None, Some "timeout"
  | Called_off reason -> Laws.Cancelled, None, Some reason

let write db kept outcome ~at =
  let wanted, segment, reason = meaning outcome in
  match Laws.answered wanted (Instant.parts at) (law kept) with
  | None -> Ok false
  | Some offer ->
    Result.map (fun changed -> changed = 1)
      (Database.change db
         "UPDATE standby_offers SET state = ?, accepted_segment_id = ?, decline_reason = ?, updated_at = ? WHERE id = ?"
         [ answer offer.of_answer; Db.text_or_null segment; Db.text_or_null reason; Db.real at; Db.text kept.id ])

let settle db id outcome ~at =
  let* kept = find (Database.reading db) id in
  match kept with
  | None -> Ok false
  | Some kept -> write db kept outcome ~at

let all db offers outcome ~at =
  let* ended = Masc_result_list.map (fun kept -> write db kept outcome ~at) offers in
  Ok (List.length (List.filter Fun.id ended))

let expire db ?channel ~now () =
  let* there = awaited (Database.reading db) ?channel () in
  all db (List.filter (fun kept -> Laws.lapsed (Instant.parts now) (law kept)) there) Timed_out ~at:now

let call_off db ?channel ?primary ?relief ~reason ~at () =
  let* there = awaited (Database.reading db) ?channel ?relief () in
  let theirs kept = Option.fold ~none:true ~some:(String.equal kept.primary) primary in
  all db (List.filter theirs there) (Called_off reason) ~at
