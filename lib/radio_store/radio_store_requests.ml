module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_requests_laws
module Piece = Radio_store_piece

open Result.Syntax

type kept = {
  id : string;
  request : Laws.request;
  listener : string;
  query : string;
  note : string;
  handled_by : string option;
  created_at : float;
  updated_at : float;
}

let state_to_string = function
  | Laws.Pending -> "pending"
  | Laws.Played -> "played"
  | Laws.Replied -> "replied"
  | Laws.Dismissed -> "dismissed"

let state_of_string text =
  List.find_opt (fun state -> String.equal (state_to_string state) text)
    Laws.[ Pending; Played; Replied; Dismissed ]

(* -- Rows. -- *)

let state_at row column =
  let* text = Db.text_at row column in
  Option.to_result (state_of_string text) ~none:(Printf.sprintf "%S is no state of a request" text)

let read row =
  let* id = Db.text_at row 0 in
  let* rq_channel = Db.text_at row 1 in
  let* rq_song = Db.text_or_null_at row 2 in
  let* rq_state = state_at row 3 in
  let* rq_reply = Db.text_or_null_at row 4 in
  let* rq_coming = Column.flag_at row 5 in
  let* rq_place = Db.number_at row 6 in
  let* listener = Db.text_at row 7 in
  let* query = Db.text_at row 8 in
  let* note = Db.text_at row 9 in
  let* handled_by = Db.text_or_null_at row 10 in
  let* created_at = Db.real_at row 11 in
  let* updated_at = Db.real_at row 12 in
  Ok { id;
       request =
         { rq_channel; rq_song; rq_state; rq_reply; rq_coming; rq_prepared = false;
           rq_created = Instant.parts created_at; rq_place };
       listener; query; note; handled_by; created_at; updated_at }

let found db where values =
  Database.rows db
    (Printf.sprintf
       "SELECT r.id, r.channel, r.track_id, r.status, r.reply_segment_id, \
        EXISTS (SELECT 1 FROM segments s WHERE s.id = r.reply_segment_id AND s.status = 'queued'), r.rowid, \
        r.listener_name, r.query_text, r.note, r.handled_by, r.created_at, r.updated_at \
        FROM listener_requests r WHERE %s" where)
    values read

let find db id = Result.map (fun requests -> List.nth_opt requests 0) (found db "r.id = ?" [ Db.text id ])

(* Only what is asked stands in the query, so that the index on both serves it. *)
let some_of db ?channel ?state () =
  let of_channel = Option.map (fun channel -> "r.channel = ?", Db.text channel) channel in
  let in_state = Option.map (fun state -> "r.status = ?", Db.text (state_to_string state)) state in
  let asked = List.filter_map Fun.id [ of_channel; in_state ] in
  let where = String.concat " AND " ("1" :: List.map fst asked) in
  found db (where ^ " ORDER BY r.created_at, r.rowid") (List.map snd asked)

(* -- Questions. -- *)

let pending db ?channel () = some_of db ?channel ~state:Laws.Pending ()

let unanswered db ?channel ?since () =
  let since = Option.map Instant.parts since in
  Result.map (List.filter (fun kept -> Laws.unanswered since kept.request)) (pending db ?channel ())

let holding since kept = Laws.holds_airtime since kept.request

let hold_airtime db ~channel ?since () =
  Result.map (List.exists (holding (Option.map Instant.parts since))) (pending db ~channel ())

type priority = { pending : string list; recording : bool; holds : bool }

let priority db ~channel ~since ~recording =
  let+ rows = pending db ~channel () in
  let recorded kept = Option.equal String.equal (Some kept.id) recording in
  { pending = List.map (fun kept -> kept.id) rows; recording = List.exists recorded rows;
    holds = List.exists (holding (Some since)) rows }

let songs db ~channel =
  Result.map (fun there -> List.sort_uniq String.compare (List.filter_map (fun kept -> kept.request.rq_song) there))
    (pending db ~channel ())

let answered_by db piece = found db "r.reply_segment_id = ?" [ Db.text piece ]

let carried db ~channel ~piece ~songs_only =
  Result.map (List.exists (fun kept -> Laws.carries channel piece songs_only kept.request)) (answered_by db piece)

let inbox db ?channel ?state ?since ~prepared ~most () =
  let since = Option.map Instant.parts since in
  let* there = some_of db ?channel ?state () in
  let marked kept = { kept.request with rq_prepared = List.exists (String.equal kept.id) prepared } in
  (* Each request has its own place, so no two are equal. *)
  let order (_, a) (_, b) = if Laws.before since a b then -1 else 1 in
  let sorted = List.stable_sort order (List.map (fun kept -> kept, marked kept) there) in
  Ok (List.map fst (List.filteri (fun index _ -> index < most) sorted))

(* -- Changes. -- *)

let most_open = 200

type added = Added of kept | Full

let full_message = "Listener request queue is full for this channel"

let add db ~channel ~listener ~query ~note ?song ~at () =
  let* there = pending (Database.reading db) ~channel () in
  if not (Laws.has_room most_open (List.length there)) then Ok Full
  else
    let* id = Database.fresh_id db in
    let* (_ : int) =
      Database.change db
        "INSERT INTO listener_requests(id, channel, listener_name, query_text, note, track_id, status, created_at, \
         updated_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)"
        [ Db.text id; Db.text channel; Db.text listener; Db.text query; Db.text note; Db.text_or_null song;
          Db.text (state_to_string Laws.Pending); Db.real at; Db.real at ] in
    let* kept = find (Database.reading db) id in
    let+ kept = Option.to_result kept ~none:"the new request is not there" in
    Added kept

let refusal_to_string = function
  | Laws.Elsewhere -> "Listener request not found on this channel"
  | Laws.Another_song -> "Selected track does not match this listener request"
  | Laws.Taken -> "Listener request already queued or handled"

let check db id ~channel ?song () =
  let* known = find db id in
  match known with
  | None -> Error (refusal_to_string Laws.Elsewhere)
  | Some kept ->
    (match Laws.refuses channel song kept.request with
     | None -> Ok kept
     | Some refusal -> Error (refusal_to_string refusal))

let attach db id (reply : Piece.kept) =
  let* (_ : kept) = check (Database.reading db) id ~channel:reply.piece.pc_channel ?song:reply.track () in
  Result.map ignore
    (Database.change db "UPDATE listener_requests SET reply_segment_id = ? WHERE id = ?"
       [ Db.text reply.piece.pc_id; Db.text id ])

let ended db id state ~by ~at =
  Result.map ignore
    (Database.change db "UPDATE listener_requests SET status = ?, handled_by = ?, updated_at = ? WHERE id = ?"
       [ Db.text (state_to_string state); Db.text_or_null by; Db.real at; Db.text id ])

let settle db id how ~by ~at =
  let* known = find (Database.reading db) id in
  match known with
  | None -> Error "Listener request not found"
  | Some { request; _ } ->
    (match Laws.settles how request with
     | Some state -> Result.map (fun () -> true) (ended db id state ~by:(Some by) ~at)
     | None ->
       if String.equal (state_to_string request.rq_state) (state_to_string (Laws.outcome how)) then Ok false
       else Error "This request is already queued or handled")

let plays_a_song (piece : Piece.kept) =
  match piece.piece.pc_sort with
  | Radio_panel_laws.Track -> true
  | Radio_panel_laws.Voice | Radio_panel_laws.Spot -> false

let aired db (piece : Piece.kept) ~at =
  let* there = answered_by (Database.reading db) piece.piece.pc_id in
  let ends kept =
    match Laws.aired (plays_a_song piece) piece.piece.pc_id kept.request with
    | Some state -> ended db kept.id state ~by:piece.piece.pc_speaker ~at
    | None -> Ok () in
  Masc_result_list.iter ends there
