module Column = Radio_store_column
module Command = Radio_store_command
module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_requests_laws
module Piece = Radio_store_piece
module Presenters = Radio_store_presenters
module Text = Radio_station.Text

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

(* A queued link prevents a second answer even if it points off channel.
   It only occupies the request's airtime on that channel's own queue. *)
type scope = Reservation | Airtime

let found db ~scope where values =
  let linked = "s.id = r.reply_segment_id AND s.status = 'queued'" in
  let waiting = match scope with
    | Reservation -> linked
    | Airtime -> linked ^ " AND s.channel = r.channel" in
  Database.rows db
    (Printf.sprintf
       "SELECT r.id, r.channel, r.track_id, r.status, r.reply_segment_id, \
        EXISTS (SELECT 1 FROM segments s WHERE %s), r.rowid, \
        r.listener_name, r.query_text, r.note, r.handled_by, r.created_at, r.updated_at \
        FROM listener_requests r WHERE %s" waiting where)
    values read

let find db id =
  Result.map (fun requests -> List.nth_opt requests 0) (found db ~scope:Reservation "r.id = ?" [ Db.text id ])

(* Only what is asked stands in the query, so that the index on both serves it. *)
let some_of db ~scope ?channel ?state () =
  let of_channel = Option.map (fun channel -> "r.channel = ?", Db.text channel) channel in
  let in_state = Option.map (fun state -> "r.status = ?", Db.text (state_to_string state)) state in
  let asked = List.filter_map Fun.id [ of_channel; in_state ] in
  let where = String.concat " AND " ("1" :: List.map fst asked) in
  found db ~scope (where ^ " ORDER BY r.created_at, r.rowid") (List.map snd asked)

(* -- Questions. -- *)

let pending db ?channel () = some_of db ~scope:Reservation ?channel ~state:Laws.Pending ()

let pending_count db ~channel =
  let* rows = Database.rows db "SELECT count(*) FROM listener_requests WHERE channel=? AND status=?"
      [ Db.text channel; Db.text (state_to_string Laws.Pending) ] (fun row -> Db.number_at row 0) in
  Db.only rows

let has_pending db ~channel = Result.map (fun count -> count > 0) (pending_count db ~channel)

let pending_tracks db ~channel =
  let+ requests = pending db ~channel () in
  List.filter_map (fun kept -> kept.request.rq_song) requests |> List.sort_uniq String.compare

let unanswered db ?channel ?since () =
  let since = Option.map Instant.parts since in
  Result.map (List.filter (fun kept -> Laws.unanswered since kept.request)) (pending db ?channel ())

let for_airtime db ~channel = some_of db ~scope:Airtime ~channel ~state:Laws.Pending ()
let holding since kept = Laws.holds_airtime since kept.request

let hold_airtime db ~channel ?since () =
  Result.map (List.exists (holding (Option.map Instant.parts since))) (for_airtime db ~channel)

type priority = { pending : string list; recording : bool; holds : bool }

let priority db ~channel ~since ~recording =
  let+ rows = for_airtime db ~channel in
  let recorded kept = Option.equal String.equal (Some kept.id) recording in
  { pending = List.map (fun kept -> kept.id) rows; recording = List.exists recorded rows;
    holds = List.exists (holding (Some since)) rows }

let songs db ~channel =
  Result.map (fun there -> List.sort_uniq String.compare (List.filter_map (fun kept -> kept.request.rq_song) there))
    (pending db ~channel ())

let answered_by db piece = found db ~scope:Reservation "r.reply_segment_id = ?" [ Db.text piece ]

let carried db ~channel ~piece ~songs_only =
  Result.map (List.exists (fun kept -> Laws.carries channel piece songs_only kept.request)) (answered_by db piece)

let inbox db ?channel ?state ?since ~prepared ~most () =
  let since = Option.map Instant.parts since in
  let* there = some_of db ~scope:Reservation ?channel ?state () in
  let marked kept = { kept.request with rq_prepared = List.exists (String.equal kept.id) prepared } in
  (* Each request has its own place, so no two are equal. *)
  let order (_, a) (_, b) = if Laws.before since a b then -1 else 1 in
  let sorted = List.stable_sort order (List.map (fun kept -> kept, marked kept) there) in
  Ok (List.map fst (List.filteri (fun index _ -> index < most) sorted))

(* -- Following one's own requests. -- *)

type submission = Submission of string

let submission value =
  if Text.exactly 32 Text.hexadecimal value then Ok (Submission value)
  else Error "submission_id must be 32 lowercase hexadecimal digits"

(* Stable primary key for a browser submission, including previously issued receipts. *)
let key (Submission nonce) =
  Json.digest_of_values [ `String "radio-request-submission-v1"; `String nonce ]

type answer = Song | Speech

type progress =
  | Received
  | Declined
  | Answered
  | Waiting of answer
  | On_air of answer * float
  | Completed of answer * float * float
  | Interrupted of answer * float * float
  | Unknown

type replay = { programme_id : string; segment_id : string }

type receipt = {
  requested : string;
  received_at : float;
  progress : progress;
  replay : replay option;
}

let unreserved = function
  | Laws.Pending -> Received
  | Laws.Replied -> Answered
  | Laws.Dismissed -> Declined
  | Laws.Played -> Unknown

let airing row state answer =
  let* status = Db.text_at row 5 in
  let* serial = Db.number_at row 6 in
  let* start = Column.real_or_null_at row 7 in
  let* stop = Column.real_or_null_at row 8 in
  let+ duration = Db.real_at row 9 in
  let expected = match answer with Song -> Laws.Played | Speech -> Laws.Replied in
  match Piece.status_of_string status with
  | None -> Unknown
  | Some phase ->
    if serial = 0 && Option.is_none start then
      match phase with
      | Queued when state = Laws.Pending -> Waiting answer
      | Skipped | Failed | Cancelled -> unreserved state
      | Queued | Playing | Finished -> Unknown
    else
      match start, stop with
      | Some at, Some until when state = expected && serial > 0 && duration > 0. && until >= at ->
        (* The request settles at start. A scheduled cut can finish a piece
           before the requested recording was heard to its end. *)
        (match phase with
         | Playing -> On_air (answer, at)
         | Finished when until >= at +. duration -> Completed (answer, at, until)
         | Finished | Skipped | Failed | Cancelled -> Interrupted (answer, at, until)
         | Queued -> Unknown)
      | None, _ | Some _, None | Some _, Some _ -> Unknown

let receipt row =
  let* requested = Db.text_or_null_at row 0 in
  match requested with
  | None -> Ok None
  | Some requested ->
    let* received_at = Db.real_at row 1 in
    let* state = state_at row 2 in
    let* linked = Db.text_or_null_at row 3 in
    let* kind = Db.text_or_null_at row 4 in
    let+ progress =
      if state = Laws.Dismissed || Option.is_none linked then Ok (unreserved state)
      else match Option.bind kind Piece.sort_of_string with
        | Some Track -> airing row state Song
        | Some Voice -> airing row state Speech
        | Some Spot | None -> Ok Unknown in
    Some { requested; received_at; progress; replay = None }

let receipts db ~channel submissions ~extra read =
  let* ids = Masc_result_list.map key submissions in
  let* wanted = Column.texts ids in
  let columns =
    "r.query_text, r.created_at, r.status, r.reply_segment_id, \
     s.kind, s.status, s.start_seq, s.started_at, s.ends_at, s.duration" in
  Database.rows db
    ("SELECT " ^ String.concat ", " (columns :: extra) ^ " FROM json_each(?) ids \
       LEFT JOIN listener_requests r ON r.id=ids.value AND r.channel=? \
       LEFT JOIN segments s ON s.id=r.reply_segment_id AND s.channel=r.channel \
      ORDER BY ids.key")
    [ wanted; Db.text channel ] read

let follow db ~channel submissions = receipts db ~channel submissions ~extra:[] receipt

(* Only a publication flag crosses the database boundary for the script. *)
let replay_columns =
  [ "s.programme_key"; "s.audio_file"; "TRIM(COALESCE(s.text, '')) <> ''";
    "EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id) OR \
     EXISTS (SELECT 1 FROM newsroom_host_reads h WHERE h.segment_id=s.id)" ]

let replay_candidate row ~oldest = function
  | Completed (Speech, started, _) ->
    (* Completed already proves a real start and the full planned duration. *)
    let* segment_id = Db.text_at row 3 in
    let* programme = Db.text_or_null_at row 10 in
    let* file = Db.text_or_null_at row 11 in
    let* words = Column.flag_at row 12 in
    let+ news = Column.flag_at row 13 in
    let recent = Instant.parts started >= oldest in
    let recorded = Option.fold file ~none:false ~some:(fun name -> not (Json.is_blank name)) in
    let public = Radio_aircheck_laws.replayable true recent recorded (Option.is_some programme) words news in
    (match programme, file with
     | Some programme_id, Some name when public && Result.is_ok (Text.sha256 programme_id)
                                         && Result.is_ok (Text.sha256 segment_id) ->
       Some (name, { programme_id; segment_id })
     | Some _, _ | None, _ -> None)
  | Received | Declined | Answered | Waiting _ | On_air _ | Completed (Song, _, _) | Interrupted _ | Unknown ->
    Ok None

let follow_with_replay db ~now ~available ~channel submissions =
  let* _ = Instant.exact "request replay" now in
  let oldest = Piece.oldest ~now in
  let read row =
    let* entry = receipt row in
    match entry with
    | None -> Ok None
    | Some entry ->
      let+ candidate = replay_candidate row ~oldest entry.progress in
      Some (entry, candidate) in
  let+ entries = receipts db ~channel submissions ~extra:replay_columns read in
  (* Finish the whole SQLite read before checking any files. *)
  let publish (entry, candidate) = match candidate with
    | Some (file, address) when available file -> { entry with replay = Some address }
    | Some _ | None -> entry in
  List.map (Option.map publish) entries

(* -- Changes. -- *)

let most_open = 200

type added = Added of kept | Repeated of kept | Submission_mismatch | Closed | Full

let full_message = "Listener request queue is full for this channel"

let insert db ~id ~channel ~listener ~query ~note ~song ~at =
  let* there = pending (Database.reading db) ~channel () in
  if not (Laws.has_room most_open (List.length there)) then Ok Full
  else
    let* (_ : int) =
      Database.change db
        "INSERT INTO listener_requests(id, channel, listener_name, query_text, note, track_id, status, created_at, \
         updated_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)"
        [ Db.text id; Db.text channel; Db.text listener; Db.text query; Db.text note; Db.text_or_null song;
          Db.text (state_to_string Laws.Pending); Db.real at; Db.real at ] in
    let* kept = find (Database.reading db) id in
    let+ kept = Option.to_result kept ~none:"the new request is not there" in
    Added kept

let add db ~channel ~listener ~query ~note ?song ?submission ~accepting ~at () =
  let receive id =
    if accepting then insert db ~id ~channel ~listener ~query ~note ~song ~at
    else Ok Closed in
  match submission with
  | None ->
    let* id = Database.fresh_id db in
    receive id
  | Some proof ->
    (* A reply, a new presenter or a change of catalogue title does not retire the receipt. *)
    let* id = key proof in
    let* previous = find (Database.reading db) id in
    match previous with
    | None -> receive id
    | Some kept ->
      let same =
        String.equal kept.request.rq_channel channel && String.equal kept.listener listener
        && String.equal kept.note note && Option.equal String.equal kept.request.rq_song song
        && (Option.is_some song || String.equal kept.query query) in
      Ok (if same then Repeated kept else Submission_mismatch)

let refusal_to_string = function
  | Laws.Elsewhere -> "Listener request not found on this channel"
  | Laws.Another_song -> "Selected track does not match this listener request"
  | Laws.Taken -> "Listener request already queued or handled"

let claimable db id ~channel ?song () =
  let* known = Command.failed (find db id) in
  let refuse why = Command.refused "invalid_input" (refusal_to_string why) in
  match known with
  | None -> refuse Laws.Elsewhere
  | Some kept ->
    (match Laws.refuses channel song kept.request with
     | None -> Ok kept
     | Some refusal -> refuse refusal)

let check db id ~channel ?song () =
  claimable db id ~channel ?song ()
  |> Result.map_error (function Command.Refused { reason; _ } | Failed reason -> reason)

let attach db id (reply : Piece.kept) =
  let* (_ : kept) = check (Database.reading db) id ~channel:reply.piece.pc_channel ?song:reply.track () in
  Result.map ignore
    (Database.change db "UPDATE listener_requests SET reply_segment_id = ? WHERE id = ?"
       [ Db.text reply.piece.pc_id; Db.text id ])

let ended db id state ~by ~at =
  let* changed =
    Database.change db "UPDATE listener_requests SET status = ?, handled_by = ?, updated_at = ? WHERE id = ?"
      [ Db.text (state_to_string state); Db.text_or_null by; Db.real at; Db.text id ] in
  if changed = 1 then Ok () else Error "the listener request could not be settled"

let resolve db kept claim ~by ~at ~mark_effect =
  match Laws.respond claim kept.request with
  | Unchanged -> Ok false
  | Not_played ->
    Command.refused "not_played" "Pass request_id with the track. Playback confirms the request."
  | Already_handled -> Command.refused "already_handled" "This request is already queued or handled"
  | Save how ->
    mark_effect ();
    let+ () = Command.failed (ended db kept.id (Laws.outcome how) ~by:(Some by) ~at) in
    true

let settle db id how ~by ~at =
  let* known = find (Database.reading db) id in
  match known with
  | None -> Error "Listener request not found"
  | Some kept ->
    resolve db kept (Laws.Say how) ~by ~at ~mark_effect:Fun.id
    |> Result.map_error (function Command.Refused { reason; _ } | Failed reason -> reason)

(* -- A presenter answers the listener (radio_request_reply). -- *)

type reply = { request_id : string; claim : Laws.claim }

let reply value =
  let check code = Result.map_error (fun reason -> Command.Refused { code; reason }) in
  let* fields = check "invalid_input" (Fields.as_object Result.ok "radio_request_reply" value) in
  let required = [ "request_id"; "status" ] in
  let* () = check "invalid_fields" (Fields.only required fields) in
  let* () =
    if List.for_all (fun key -> List.mem_assoc key fields) required then Ok ()
    else Command.refused "invalid_fields" "A request_id and status are required" in
  let text key = check "invalid_input" (Fields.need Fields.as_text key fields) in
  let* id = text "request_id" in
  let* request_id =
    if Json.is_blank id || String.contains id '\000' || List.compare_length_with (Text.scalars id) 64 > 0
    then Command.refused "invalid_input" "request_id must be nonempty text up to 64 characters"
    else check "refused" (Text.sha256 id) in
  let* status = text "status" in
  let+ claim = match state_of_string status with
    | Some Played -> Ok Laws.Check_play
    | Some Replied -> Ok (Laws.Say Answered_in_words)
    | Some Dismissed -> Ok (Laws.Say Turned_down)
    | Some Pending | None -> Command.refused "invalid_input" "status must be played, replied or dismissed" in
  { request_id; claim }

let invoke db ~load ~by ~now ~fits ~mark_effect { request_id; claim } =
  Command.in_one_piece db ~now (fun writing ~now ->
    let reading = Database.reading writing in
    let* station = Presenters.for_participant reading ~load ~by in
    let* found = Command.failed (find reading request_id) in
    match found with
    | None -> Command.refused "not_found" "Listener request not found"
    | Some kept ->
      let id = kept.request.rq_channel in
      let* channel = match List.find_opt (fun (ch : Config.channel) -> String.equal ch.id id) station.channels with
        | Some channel -> Ok channel
        | None -> Command.refused "refused" ("Unknown channel: " ^ id) in
      let* () = Presenters.require_authority reading station channel ~by ~at:now in
      let by = Option.value by ~default:"operator" in
      let page = `Assoc [ "request_id", `String request_id; "channel", `String id;
                          "status", `String (state_to_string (Laws.claimed claim)) ] in
      if not (fits page) then
        Command.refused "response_too_large" "The listener reply would not fit in one message"
      else
        let+ _changed = resolve writing kept claim ~by ~at:now ~mark_effect in
        page)

let answer db station = invoke db ~load:(fun () -> Ok station) ~fits:(Fun.const true)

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
