module Ask = Radio_store_ask
module Column = Radio_store_column
module Copy = Radio_store_copy
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_scripts_laws
module Mode = Radio_store_mode
module Panel = Radio_store_panel
module Piece = Radio_store_piece
module Playout = Radio_panel_laws
module Signal = Radio_store_signal
module Signals = Radio_store_signals
module Text = Radio_station.Text
module Unread = Radio_store_unread

open Result.Syntax
let change db sql values = Result.map (ignore : int -> unit) (Database.change db sql values)

type review = {
  by : string;
  decision : Laws.decision;
  feedback : string option;
  suggestion : string option;
  decided_at : float;
}

type version = {
  revision : int;
  copy : Copy.t;
  submitted_at : float;
  event : string option;
  beside : string option;
  review : review option;
}

type kept = {
  script : Laws.script;
  channel : string;
  context : (string * Yojson.Safe.t) list;
  reason : string option;
  first_at : float;
  version : version;
  voice : Piece.kept option;
  song : Piece.kept option;
}

let state_to_string = function
  | Laws.In_review -> "in_review"
  | Laws.Sent_back -> "changes_requested"
  | Laws.Queued -> "queued"
  | Laws.Cancelled -> "cancelled"

let state_of_string text =
  List.find_opt (fun state -> String.equal (state_to_string state) text)
    Laws.[ In_review; Sent_back; Queued; Cancelled ]

let decision_to_string = function
  | Laws.Approve -> "approve"
  | Laws.Revise -> "revise"
  | Laws.Reselect -> "reselect"

let decision_of_string text =
  List.find_opt (fun decision -> String.equal (decision_to_string decision) text) Laws.[ Approve; Revise; Reselect ]

(* -- Rows. -- *)

let named what of_string text =
  Option.to_result (of_string text) ~none:(Printf.sprintf "%S is no %s of a script" text what)

let of_the_version =
  "v.revision, v.copy_json, v.submitted_at, v.review_event_id, v.review_ask_id, v.reviewer, v.decision, v.feedback, \
   v.suggestion, v.reviewed_at"

let version_width = 10

let review_at row at =
  let* by = Db.text_or_null_at row at in
  let* decision = Db.text_or_null_at row (at + 1) in
  let* feedback = Db.text_or_null_at row (at + 2) in
  let* suggestion = Db.text_or_null_at row (at + 3) in
  let* decided_at = Column.real_or_null_at row (at + 4) in
  match by, decision, decided_at with
  | Some by, Some decision, Some decided_at ->
    let* decision = named "decision" decision_of_string decision in
    Ok (Some { by; decision; feedback; suggestion; decided_at })
  | None, None, None -> Ok None
  | Some _, _, _ | _, Some _, _ | _, _, Some _ -> Error "a review of a script is not whole"

let version_at row at =
  let* revision = Db.number_at row at in
  let* written = Db.text_at row (at + 1) in
  let* copy = Result.map_error (fun reason -> "what a script says: " ^ reason) (Copy.of_string written) in
  let* submitted_at = Db.real_at row (at + 2) in
  let* event = Db.text_or_null_at row (at + 3) in
  let* beside = Db.text_or_null_at row (at + 4) in
  let* review = review_at row (at + 5) in
  Ok { revision; copy; submitted_at; event; beside; review }

let first_version =
  "(SELECT f.submitted_at FROM radio_script_versions f WHERE f.script_id = s.script_id AND f.revision = 1)"

let of_the_script = [ "script_id"; "channel"; "author"; "programme"; "context_json"; "state"; "cancellation_reason" ]
let first_version_at = List.length of_the_script
let the_version_at = first_version_at + 1
let voice_at = the_version_at + version_width
let song_at = voice_at + Piece.width

let columns =
  String.concat ", "
    (List.map (fun name -> "s." ^ name) of_the_script
     @ [ first_version; of_the_version; Piece.columns "voice"; Piece.columns "song" ])

let programme_at row column =
  let* written = Db.text_at row column in
  let* context = Json.of_string written in
  match context with
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "the programme of a script is not an object"

let read row =
  let* sc_id = Db.text_at row 0 in
  let* channel = Db.text_at row 1 in
  let* sc_author = Db.text_at row 2 in
  let* sc_programme = Db.text_at row 3 in
  let* context = programme_at row 4 in
  let* sc_state = Result.bind (Db.text_at row 5) (named "state" state_of_string) in
  let* reason = Db.text_or_null_at row 6 in
  let* first_at = Db.real_at row first_version_at in
  let* version = version_at row the_version_at in
  let* voice = Piece.read row voice_at in
  let* song = Piece.read row song_at in
  let sc_decision = Option.map (fun (review : review) -> review.decision) version.review in
  Ok { script = { sc_id; sc_author; sc_programme; sc_state; sc_revision = version.revision; sc_decision };
       channel; context; reason; first_at; version; voice; song }

let found db where values =
  Database.rows db
    (Printf.sprintf
       "SELECT %s FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision) \
        LEFT JOIN segments voice ON voice.id = s.voice_segment_id \
        LEFT JOIN segments song ON song.id = s.track_segment_id WHERE %s" columns where)
    values read

let first result = Result.map (fun scripts -> List.nth_opt scripts 0) result
let find db id = first (found db "s.script_id = ?" [ Db.text id ])

(* One statement binds the presenter's revision, its two linked air
   records and the current catalog entry. Looking up one prepared song
   should not load a whole channel's broadcast history. *)
let aired_pairs db ~channel ~before ?script () =
  let which, selected = match script with
    | None -> "", []
    | Some id -> " AND s.script_id = ?", [ Db.text id ] in
  let pair row =
    let* script = read row in
    let at = song_at + Piece.width in
    let+ song = Radio_store_tracks.read (Array.sub row at (Array.length row - at)) in
    script, song in
  Database.rows db
    (Printf.sprintf
       "SELECT %s, %s FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision) \
        JOIN track_intros i ON i.track_segment_id = s.track_segment_id AND i.intro_segment_id = s.voice_segment_id \
        JOIN segments voice ON voice.id = i.intro_segment_id AND voice.channel = s.channel AND voice.speaker = s.author \
        JOIN segments song ON song.id = i.track_segment_id AND song.channel = s.channel AND song.speaker = s.author \
        JOIN tracks t ON t.id = song.track_id \
        WHERE s.channel = ? AND s.state = ? AND v.decision = ? \
          AND voice.kind = ? AND song.kind = ? AND voice.status = ? AND song.status = ? \
          AND song.ends_at <= ?%s ORDER BY song.started_at DESC, song.rowid DESC"
       columns Radio_store_tracks.columns which)
    ([ Db.text channel; Db.text (state_to_string Queued); Db.text (decision_to_string Approve);
       Db.text (Piece.sort_to_string Voice); Db.text (Piece.sort_to_string Track);
       Db.text (Piece.status_to_string Finished); Db.text (Piece.status_to_string Finished); Db.real before ] @ selected)
    (* A rejected historical row must not discard every newer broadcast.
       Keep SQLite failure on the outer result. *)
    (fun row -> Ok (pair row))

(* What is not given does not count. *)
let given wanted =
  let given = List.filter_map (fun (condition, value) -> Option.map (fun value -> condition, value) value) wanted in
  List.map fst given, List.map (fun (_, value) -> Db.text value) given

let all_of conditions = String.concat " AND " conditions

(* -- Questions. -- *)

let waiting_states = "('in_review', 'changes_requested')"

let outstanding db ?channel ?programme ?author () =
  let conditions, values = given [ "s.channel = ?", channel; "s.programme = ?", programme; "s.author = ?", author ] in
  found db (all_of (("s.state IN " ^ waiting_states) :: conditions) ^ " ORDER BY s.rowid") values

(* An editor has it, or has accepted it and its sound is due. *)
let has_its_turn kept =
  kept.script.sc_state = Laws.In_review
  && (Option.is_some kept.version.event || Option.is_some kept.script.sc_decision)

let listeners_first there =
  let song kept = Option.is_some (Copy.song kept.version.copy) in
  let asked kept = Option.is_some (Copy.request kept.version.copy) in
  let requested = List.filter_map (fun kept ->
      if Laws.keeps_place kept.script && song kept && asked kept then Some kept.script.sc_programme else None) there in
  let gives_way kept =
    let copy = kept.version.copy in
    song kept && not (asked kept) && not (has_its_turn kept)
    && Option.is_none (Copy.thread copy) && Option.is_none (Copy.follows copy)
    && List.mem kept.script.sc_programme requested in
  let after, before = List.partition gives_way there in
  before @ after

let in_line db ?channel ?programme ?author () =
  let+ there = outstanding db ?channel ?programme ?author () in
  List.filter (fun kept -> Laws.keeps_place kept.script) (listeners_first there)

let is_presenters kept = match kept.version.copy with
  | Copy.Presents _ -> true
  | Copy.Answers _ | Copy.Reads _ -> false

let channels db =
  Database.rows db ("SELECT DISTINCT channel FROM radio_scripts WHERE state IN " ^ waiting_states) []
    (fun row -> Db.text_at row 0)

let to_record db ~channel =
  Result.map (List.filter (fun kept -> Laws.to_record kept.script)) (outstanding db ~channel ())

let beside_it db kept =
  let+ there = outstanding db ~programme:kept.script.sc_programme () in
  List.map (fun kept -> kept.script) (listeners_first there)

let at_the_head db kept =
  Result.map (fun scripts -> Laws.at_the_head scripts kept.script) (beside_it db kept)

let asked_of_a_patch db ~programme =
  Database.rows db
    "SELECT s.script_id FROM radio_scripts s WHERE s.programme = ? AND EXISTS \
       (SELECT 1 FROM radio_script_patch_rounds p WHERE p.script_id = s.script_id AND p.revision = s.revision)"
    [ Db.text programme ] (fun row -> Db.text_at row 0)

(* A handoff takes the copy out of the editor's line immediately, even
   while the station is still fetching the source cited by its author. *)
let editors_line db kept =
  let* there = beside_it db kept in
  let+ asked = asked_of_a_patch db ~programme:kept.script.sc_programme in
  List.filter (fun (script : Laws.script) -> not (List.mem script.sc_id asked)) there

let for_the_editor db kept =
  if Laws.outstanding kept.script then
    Result.map (fun line -> Laws.for_the_editor line kept.script) (editors_line db kept)
  else Ok false

(* Two scripts can be with a patch at once, and the later one can come back
   first. *)
let may_be_opened db kept =
  let* came_back =
    if kept.script.sc_state <> Laws.Sent_back then Ok false
    else if is_presenters kept then Ok true
    else Result.map (List.mem kept.script.sc_id) (asked_of_a_patch db ~programme:kept.script.sc_programme) in
  if came_back then Ok true
  else Result.map (fun line -> Laws.at_the_head line kept.script) (editors_line db kept)

let latest_words db ~channel ~author =
  let* there = outstanding db ~channel ~author () in
  match List.find_opt is_presenters there with
  | Some kept -> Ok (Some kept)
  | None ->
    first
      (found db
         "s.channel = ? AND s.author = ? AND json_type(v.copy_json, '$.newsroom') IS NULL \
          AND json_type(v.copy_json, '$.panel_reply') IS NULL ORDER BY v.rowid DESC LIMIT 1"
         [ Db.text channel; Db.text author ])

(* As SQLite reads LIMIT. *)
let without_limit = -1

let versions db id ?before ?most () =
  Database.rows db
    (Printf.sprintf
       "SELECT %s FROM radio_script_versions v WHERE v.script_id = ?1 AND (?2 IS NULL OR v.revision < ?2) \
        ORDER BY v.revision DESC LIMIT ?3" of_the_version)
    [ Db.text id; Db.number_or_null before; Db.number (Option.value most ~default:without_limit) ]
    (fun row -> version_at row 0)

let collection channel author = [ "s.channel = ?", channel; "s.author = ?", author ]

let belongs db ~channel ~author id =
  let conditions, values = given (collection channel author) in
  let where = all_of ("s.script_id = ?" :: conditions) in
  let+ matches = Database.rows db ("SELECT 1 FROM radio_scripts s WHERE " ^ where)
      (Db.text id :: values) (fun row -> Column.flag_at row 0) in
  not (List.is_empty matches)

let all db ?channel ?author ?before ~most () =
  let cursor = "s.rowid < (SELECT rowid FROM radio_scripts WHERE script_id = ?)" in
  let conditions, values = given (collection channel author @ [ cursor, before ]) in
  found db (all_of ("1" :: conditions) ^ " ORDER BY s.rowid DESC LIMIT ?") (values @ [ Db.number most ])

(* -- What they keep. -- *)

(* Those of a channel that are outstanding, or of which a piece is in the
   queue. The archive grows, so each of these looks only at live work. *)
let at_work db ~channel =
  let in_the_queue index column =
    Printf.sprintf
      "SELECT o.rowid FROM segments line INDEXED BY idx_segments_queue CROSS JOIN radio_scripts o INDEXED BY %s \
       ON o.%s = line.id WHERE line.channel = ?1 AND line.status = 'queued'" index column in
  found db
    (Printf.sprintf
       "s.channel = ?1 AND s.rowid IN (SELECT rowid FROM radio_scripts INDEXED BY idx_radio_scripts_pending \
        WHERE channel = ?1 AND state IN %s UNION %s UNION %s) ORDER BY s.rowid" waiting_states
       (in_the_queue "idx_radio_scripts_track" "track_segment_id")
       (in_the_queue "idx_radio_scripts_voice" "voice_segment_id"))
    [ Db.text channel ]

let waits (piece : Piece.kept) = Playout.queued piece.piece

let place kept =
  { Laws.pl_words = Option.fold ~none:false ~some:waits kept.voice; pl_song = Option.map waits kept.song }

let songs_kept db ~channel =
  let keeps kept = Option.is_some (Copy.song kept.version.copy) && Laws.keeps_song kept.script (place kept) in
  Result.map (List.filter keeps) (at_work db ~channel)

let requests_kept db ~channel ?request () =
  let wanted kept = match Copy.request kept.version.copy, request with
    | Some answered, Some request -> String.equal answered request
    | Some _, None -> true
    | None, _ -> false in
  Result.map (List.filter (fun kept -> wanted kept && Laws.keeps_request kept.script (place kept)))
    (at_work db ~channel)

let promised kept =
  let owner = match Copy.song kept.version.copy, kept.song with
    | None, None -> kept.voice
    | Some _, song | None, (Some _ as song) -> song in
  match kept.script.sc_state, Copy.request kept.version.copy, owner with
  | Laws.Queued, Some id, Some line when waits line && String.equal kept.channel line.piece.pc_channel ->
    Some (id, line)
  | (In_review | Sent_back | Queued | Cancelled), _, _ -> None

let patch_round db kept ~open_only =
  let* rows =
    Database.rows db
      "SELECT EXISTS (SELECT 1 FROM radio_script_patch_rounds WHERE script_id=? AND revision=? \
       AND (NOT ? OR settled_at IS NULL))"
      [ Db.text kept.script.sc_id; Db.number kept.script.sc_revision; Column.flag open_only ]
      (fun row -> Column.flag_at row 0) in
  Db.only rows

let next_song_kept db ~channel ?but ~stand_in ~for_request () =
  let counts kept =
    not (Option.equal String.equal but (Some kept.script.sc_id))
    && Option.is_some (Copy.song kept.version.copy)
    && (not for_request || Option.is_some (Copy.request kept.version.copy)) in
  let rec held = function
    | [] -> Ok false
    | kept :: rest when not (counts kept) -> held rest
    | kept :: _ when Laws.keeps_the_turn stand_in true kept.script -> Ok true
    | kept :: rest ->
      (* A retry reserves its turn as soon as the presenter submits it.
         The worker can still be preparing the question for that round. *)
      let* waiting =
        if Laws.unjudged kept.script then patch_round db kept ~open_only:true else Ok false in
      if waiting then Ok true else held rest in
  Result.bind (outstanding db ~channel ()) held

let queued_song db ~channel ~station_songs ~for_request =
  let* rows =
    Database.rows db
      "SELECT EXISTS (SELECT 1 FROM segments s \
       WHERE s.channel=? AND s.status=? AND s.kind=? \
         AND (? OR NOT EXISTS (SELECT 1 FROM station_plays p WHERE p.category='reserve' AND \
           p.segment_id=COALESCE((SELECT i.intro_segment_id FROM track_intros i WHERE i.track_segment_id=s.id),s.id))) \
         AND (NOT ? OR EXISTS (SELECT 1 FROM listener_requests r \
                                 WHERE r.reply_segment_id=s.id AND r.channel=s.channel)))"
      [ Db.text channel; Db.text (Piece.status_to_string Queued); Db.text (Piece.sort_to_string Track);
        Column.flag station_songs; Column.flag for_request ]
      (fun row -> Column.flag_at row 0) in
  Db.only rows

let of_story db id =
  let* there =
    found db
      (Printf.sprintf
         "(s.state IN %s OR voice.status = 'queued') AND json_extract(v.copy_json, '$.newsroom.id') = ? \
          ORDER BY s.rowid" waiting_states) [ Db.text id ] in
  Ok (List.find_opt (fun kept -> Laws.keeps_story kept.script (place kept)) there)

(* -- In the queue. -- *)

let of_piece db id = first (found db "s.voice_segment_id = ?1 OR s.track_segment_id = ?1" [ Db.text id ])
let of_words db id = first (found db "s.voice_segment_id = ?" [ Db.text id ])

let follows_a_song db piece =
  let* kept = of_words db piece in
  Ok (Option.is_some (Option.bind kept (fun kept -> Copy.follows kept.version.copy)))

let invitations db =
  let* there = found db "s.state = 'queued' AND voice.status = 'queued' ORDER BY s.rowid" [] in
  let invited kept = match Copy.guest kept.version.copy, kept.voice with
    | Some invitation, Some piece -> Some (invitation, piece)
    | None, _ | _, None -> None in
  Ok (List.filter_map invited there)

let news_of_the_desk =
  "EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id = line.id AND n.status = 'queued')"

let news_of_a_script =
  "EXISTS (SELECT 1 FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision) \
   WHERE s.voice_segment_id = line.id AND s.state = 'queued' AND json_type(v.copy_json, '$.newsroom') IS NOT NULL)"

let news_waits db ~channel =
  let* counted =
    Database.rows db
      (Printf.sprintf
         "SELECT EXISTS (SELECT 1 FROM newsroom_items WHERE channel = ?1 AND status = 'queued') \
          OR EXISTS (SELECT 1 FROM segments line WHERE line.channel = ?1 AND line.status = 'queued' AND %s)"
         news_of_a_script)
      [ Db.text channel ] (fun row -> Column.flag_at row 0) in
  Db.only counted

let only_news_waits db ~channel ?reader () =
  let* queue =
    Database.rows db
      (Printf.sprintf
         "SELECT line.speaker, %s OR %s FROM segments line WHERE line.channel = ? AND line.status = 'queued'"
         news_of_the_desk news_of_a_script)
      [ Db.text channel ]
      (fun row ->
         let* wt_speaker = Db.text_or_null_at row 0 in
         let* wt_news = Column.flag_at row 1 in
         Ok { Laws.wt_speaker; wt_news }) in
  Ok (Laws.only_news reader queue)

(* -- Messages. -- *)

type sent = {
  signal : Signal.kept;
  delivery : Laws.delivery;
}

let about id = "script:" ^ id

let posted (signal : Signal.kept) =
  let superseded = Option.equal String.equal (Some Signal.superseded) in
  { Laws.po_called_back = superseded signal.receipt || superseded signal.stopped;
    po_stopped = Option.is_some signal.stopped; po_arrived = Option.is_some signal.delivered_at;
    po_next = Instant.parts signal.next_attempt_at }

let last_signal db id =
  Result.map (fun signals -> List.nth_opt signals 0)
    (Signal.found db "coalesce_key = ? ORDER BY rowid DESC LIMIT 1" [ Db.text (about id) ])

let last_message db id =
  Result.map (Option.map (fun signal -> { signal; delivery = Laws.delivery_of (posted signal) })) (last_signal db id)

let may_still_help db id ~until =
  let helps signal = Laws.can_help (Instant.parts until) (posted signal) in
  Result.map (Option.fold ~none:false ~some:helps) (last_signal db id)

let the_desk = "script_review"

(* An older station reserved a different event name for the same outbox id.
   Identify a reservation only. Decisions still require the current event. *)
let former_event ~installation id =
  let* digest =
    Signal.digest [ `String "lane-webhook-event-v1"; `String installation; `String the_desk; `String id ] in
  Ok ("webhook:" ^ digest)

let restore_invitations db ~installation =
  let* waiting =
    Database.rows (Database.reading db)
      ("SELECT id FROM signals WHERE kind = ? AND binding = ? AND " ^ Signal.waiting)
      [ Db.text (Signal.kind_to_string Radio_signals_laws.Script_review); Db.text the_desk ]
      (fun row -> Db.text_at row 0) in
  let restore id =
    let* previous = former_event ~installation id in
    let* event = Signal.event ~installation ~output:the_desk id in
    change db "UPDATE radio_script_versions SET review_event_id = ? WHERE review_event_id = ? AND decision IS NULL"
      [ Db.text event; Db.text previous ] in
  Masc_result_list.iter restore waiting

let post db kept kind ~binding ~key ~at =
  let { Laws.sc_id; sc_revision; _ } = kept.script in
  let payload = [ "script_id", `String sc_id; "revision", `Int sc_revision; "channel", `String kept.channel ] in
  (* None of these goes over a return line. *)
  Signals.post db ~binding kind payload ~key ~coalesce:(about sc_id) ~returns:(fun _ -> None) ~at ()

let version_key kept = Printf.sprintf "%s:%d" kept.script.sc_id kept.script.sc_revision

let last_round db kept =
  let* counted =
    Database.rows db
      "SELECT COALESCE(MAX(round), 0) FROM radio_script_verdicts WHERE script_id = ? AND revision = ?"
      [ Db.text kept.script.sc_id; Db.number kept.script.sc_revision ] (fun row -> Db.number_at row 0) in
  Db.only counted

(* The same words can come back more than once without a judgment, and their
   author has to hear of each time. *)
let notice_key db kept =
  if Laws.unjudged kept.script then
    let+ round = last_round db kept in
    Printf.sprintf "%s:%d" (version_key kept) round
  else Ok (version_key kept)

let invite_the_editor db ~installation kept ?instead_of ?(recover = false) ~at () =
  let* () =
    let* assigned = patch_round (Database.reading db) kept ~open_only:false in
    if assigned || Laws.to_record kept.script then Error "This revision cannot be invited for an editorial decision"
    else Ok () in
  let key = version_key kept in
  let* key = match instead_of with
    | None -> Ok key
    | Some message -> Signal.digest [ `String key; `String message ] in
  let* message = post db kept Radio_signals_laws.Script_review ~binding:the_desk ~key ~at in
  let id = message.id in
  let* event = Signal.event ~installation ~output:the_desk id in
  let* () =
    change db "UPDATE radio_script_versions SET review_event_id = ? WHERE script_id = ? AND revision = ?"
      [ Db.text event; Db.text kept.script.sc_id; Db.number kept.script.sc_revision ] in
  let* () =
    if not message.wakes then Ok ()
    else
      let* live = if recover then Mode.on_air (Database.reading db) else Ok false in
      Database.invitations db
        (Unread.offer ~enabled:recover ~live ~original:(Option.is_none instead_of)
           ~channel:kept.channel ~message:id ~event kept.script) in
  Ok id

let invite_first db ~installation ~(station : Radio_station.Config.t) ~current (kept : kept) ~at =
  if Option.is_some kept.version.event then Error "This revision already has an editor invitation"
  else
    let recover = current && station.recover_unread_reviews in
    invite_the_editor db ~installation kept ~recover ~at ()

(* A guest has a private line already, and need not be a presenter. *)
let line_of_the_author kept =
  let line = match kept.version.copy with
    | Copy.Answers _ -> "panel"
    | Copy.Presents _ | Copy.Reads _ -> "script" in
  Text.port line kept.script.sc_author

let review_lines ~outputs ~role who =
  let+ returns = Text.port role who in
  List.mem the_desk outputs && List.mem returns outputs

let wired ~outputs host =
  let+ present = review_lines ~outputs ~role:"script" host in
  List.is_empty outputs || present

let guest_wired ~outputs guest = Result.map (fun line -> List.mem line outputs) (Text.port "panel" guest)

let tell_the_author db kept ~queued ~at =
  let kind = if queued then Radio_signals_laws.Script_queued else Radio_signals_laws.Script_changes in
  let* binding = line_of_the_author kept in
  let* key = notice_key (Database.reading db) kept in
  Result.map ignore (post db kept kind ~binding ~key ~at)

let recall_notices db kept ~at = Signals.call_back db ~coalesce:(about kept.script.sc_id) ~at

let names (signal : Signal.kept) = match List.assoc_opt "revision" signal.payload with
  | Some (`Int revision) ->
    Option.bind (Signal.text_in signal.payload "script_id") (fun id ->
        Option.map (fun channel -> id, revision, channel) (Signal.text_in signal.payload "channel"))
  | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None -> None

(* The desk can reissue an invitation for the very same revision. Its
   saved event, not just the revision number, identifies that invitation.
   An answer goes to the author's original line, including a panel-only
   guest. No script notice travels over a return line. *)
let destination db ~installation (notice : Signal.kept) kept revision =
  let kind = notice.signal.sg_call.cl_kind in
  match kind with
  | Radio_signals_laws.Script_review ->
    let* event = Signal.event ~installation ~output:the_desk notice.id in
    if not (String.equal notice.binding the_desk && revision = kept.script.sc_revision &&
            Option.equal String.equal kept.version.event (Some event))
    then Ok false
    else for_the_editor db kept
  | Script_changes | Script_queued ->
    let* binding = line_of_the_author kept in
    let* key = notice_key db kept in
    let+ id = Signal.id ~binding kind ~key in
    let back = kind = Script_changes in
    Laws.brings back kept.script.sc_author revision kept.script &&
    String.equal binding notice.binding && String.equal id notice.id
  | Break_due | Break_reminder | Shift_prepare | Shift_start | Shift_closing | Shift_invite
  | Standby_offer | Panel_ask | Panel_reply | Newsroom_brief | Listener_request -> Ok false

let for_delivery db ~installation (notice : Signal.kept) =
  match notice.back, names notice with
  | None, Some (id, revision, channel) ->
    let* sent = last_message db id in
    (match sent with
     | Some { signal; delivery = Sending } when String.equal signal.id notice.id &&
         String.equal signal.binding notice.binding && Option.is_none signal.back &&
         signal.signal.sg_call.cl_kind = notice.signal.sg_call.cl_kind && signal.payload = notice.payload ->
       let* known = find db id in
       (match known with
        | Some kept when String.equal channel kept.channel ->
          let+ correct = destination db ~installation signal kept revision in
          if correct then Some kept else None
        | Some _ | None -> Ok None)
     | Some { delivery = (Sending | Arrived | Undeliverable | Called_back); _ } | None -> Ok None)
  | Some _, _ | None, None -> Ok None

let brought_to_the_editor db ~event = first (found db "v.review_event_id = ?" [ Db.text event ])

let brought_back db ~installation ~event ~author =
  let* script = Text.port "script" author in
  let* panel = Text.port "panel" author in
  let kind value = Db.text (Signal.kind_to_string value) in
  (* The event can be there before its receipt. *)
  let* there =
    Signal.found db
      "binding IN (?, ?) AND kind IN (?, ?) AND terminal_error IS NULL \
       AND (receipt_id = ? OR (delivered_at IS NULL AND receipt_id IS NULL))"
      [ Db.text script; Db.text panel; kind Radio_signals_laws.Script_changes; kind Radio_signals_laws.Script_queued;
        Db.text event ] in
  let rec look = function
    | [] -> Ok None
    | (signal : Signal.kept) :: rest ->
      let* its_event = Signal.event ~installation ~output:signal.binding signal.id in
      if not (String.equal its_event event) then look rest
      else
        let* id, revision, channel = Option.to_result (names signal) ~none:"a message about a script names none" in
        let back = signal.signal.sg_call.cl_kind = Radio_signals_laws.Script_changes in
        let holds kept = Laws.brings back author revision kept.script && String.equal kept.channel channel in
        let* known = find db id in
        Ok (Option.bind known (fun kept -> if holds kept then Some kept else None)) in
  look there

(* -- Changes. -- *)

let there db id =
  let* known = find (Database.reading db) id in
  Option.to_result known ~none:"Unknown script"

(* Only the last turn of a conversation can be the source of what follows. *)
let beside db ~channel ~author copy =
  match Copy.invitation copy with
  | None -> Ok None
  | Some (thread, { guest; _ }) ->
    let* turns =
      Ask.found db "a.channel = ? AND a.thread_id = ? ORDER BY a.turn_index DESC, a.rowid DESC LIMIT 1"
        [ Db.text channel; Db.text thread ] in
    let turn ({ ask; shared; _ } : Ask.kept) =
      { Laws.tu_ask = ask.ak_id; tu_host = ask.ak_host; tu_guest = ask.ak_guest; tu_answered = Playout.answered ask.ak_state;
        tu_shared = shared } in
    Ok (Laws.shown_answer author guest (Option.map turn (List.nth_opt turns 0)))

let add_version db id ~revision ~channel ~author copy ~at =
  let* beside = beside (Database.reading db) ~channel ~author copy in
  let* written = Copy.written copy in
  change db
    "INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at, review_ask_id) \
     VALUES(?, ?, ?, ?, ?)"
    [ Db.text id; Db.number revision; Db.text written; Db.real at; Db.text_or_null beside ]

let state value = Db.text (state_to_string value)

let add db ~id ~channel ~author ~programme ~context copy ~at =
  let* context =
    Result.map_error Json.describe
      (Json.dumps ~ensure_ascii:true ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false (`Assoc context)) in
  let* () =
    change db
      "INSERT INTO radio_scripts(script_id, channel, author, programme, context_json, revision, state) \
       VALUES(?, ?, ?, ?, ?, 1, ?)"
      [ Db.text id; Db.text channel; Db.text author; Db.text programme; Db.text context; state Laws.In_review ] in
  let* () = add_version db id ~revision:1 ~channel ~author copy ~at in
  there db id

let becomes db (script : Laws.script) =
  change db "UPDATE radio_scripts SET state = ?, revision = ? WHERE script_id = ?"
    [ state script.sc_state; Db.number script.sc_revision; Db.text script.sc_id ]

let stale = "Stale script revision or decision. Read radio_scripts again."

(* Whoever acts on a script has read this revision of it, and its turn has come. *)
let in_turn db id ~revision turn =
  let* kept = there db id in
  let* its_turn = turn (Database.reading db) kept in
  if not (Int.equal revision kept.script.sc_revision) then Error stale
  else if its_turn then Ok kept
  else Error "Review the first outstanding script of the current programme"

let revise db id ~revision copy ~at =
  let* kept = in_turn db id ~revision may_be_opened in
  let* script = Option.to_result (Laws.revised kept.script) ~none:stale in
  let* () =
    add_version db id ~revision:script.sc_revision ~channel:kept.channel ~author:script.sc_author copy ~at in
  let* () = becomes db script in
  there db id

type verdict =
  | Accepts of { feedback : string option }
  | Wants_changes of { other_song : bool; feedback : string; suggestion : string option }

let decision_of = function
  | Accepts _ -> Laws.Approve
  | Wants_changes { other_song = true; _ } -> Laws.Reselect
  | Wants_changes { other_song = false; _ } -> Laws.Revise

let possible copy = function
  | Accepts _ | Wants_changes { other_song = false; _ } -> true
  | Wants_changes { other_song = true; _ } ->
    Laws.other_song_possible (Option.is_some (Copy.song copy)) (Option.is_some (Copy.request copy))

let note db kept verdict ~by ~at =
  let decided = [ Db.text by; Db.text (decision_to_string (decision_of verdict)); Db.real at ] in
  let this = [ Db.text kept.script.sc_id; Db.number kept.script.sc_revision ] in
  match verdict with
  | Accepts { feedback } ->
    change db
      "UPDATE radio_script_versions SET reviewer = ?, decision = ?, reviewed_at = ?, feedback = ? \
       WHERE script_id = ? AND revision = ?" (decided @ (Db.text_or_null feedback :: this))
  | Wants_changes { feedback; suggestion; other_song = _ } ->
    change db
      "UPDATE radio_script_versions SET reviewer = ?, decision = ?, reviewed_at = ?, feedback = ?, suggestion = ? \
       WHERE script_id = ? AND revision = ?"
      (decided @ (Db.text feedback :: Db.text_or_null suggestion :: this))

let says_something = function
  | Accepts { feedback } -> Option.is_some feedback
  | Wants_changes _ -> true

let assess kept verdict ~by ~event =
  let { copy; event = invited; _ } = kept.version in
  let writer = Option.map (fun (story : Copy.story) -> story.author) (Copy.story copy) in
  let* script = Option.to_result (Laws.decided (decision_of verdict) kept.script) ~none:stale in
  if not (Laws.may_decide script.sc_author writer invited by event) then
    Error "Only an independent Patchbay recipient for this revision can review it"
  else if not (possible copy verdict) then
    Error "Only a presenter song without a listener request can be reselected"
  else Ok script

let decide db id ~revision verdict ~by ~event ~at =
  let* kept = in_turn db id ~revision may_be_opened in
  let* script = assess kept verdict ~by ~event in
  if not (Laws.decides_anew (says_something verdict) kept.script) then Ok kept
  else
    let* () = note db kept verdict ~by ~at in
    let* () = Database.invitations db (Unread.remove id) in
    let* () = becomes db script in
    there db id

(* Whose answer it is does not matter here, nor whose turn it is: a question
   about one script can end while an earlier one is still open. *)
let ruled db kept verdict ~by ~at =
  let* script = Option.to_result (Laws.decided (decision_of verdict) kept.script) ~none:stale in
  let* () = note db kept verdict ~by ~at in
  let* () = becomes db script in
  there db script.sc_id

let moves db move kept =
  let* script = Option.to_result (move kept.script) ~none:stale in
  let* () = becomes db script in
  there db script.sc_id

let unanswered db kept = moves db Laws.unanswered kept
let asked_again db kept = moves db Laws.asked_again kept

let dropped_question = "dropped"

(* Nobody needs the answer any more. The words of the question go with it. *)
let drop_question db id ~at =
  change db
    "UPDATE radio_script_verdicts SET outcome = ?, settled_at = ?, request_json = NULL \
     WHERE script_id = ? AND settled_at IS NULL"
    [ Db.text dropped_question; Db.real at; Db.text id ]

let credit db id offer =
  let* kept = there db id in
  match kept.version.copy with
  | Copy.Presents ({ about = { song = Some song; _ } as about; _ } as said) ->
    let copy = Copy.Presents { said with about = { about with song = Some { song with offer } } } in
    let* written = Copy.written copy in
    change db "UPDATE radio_script_versions SET copy_json = ? WHERE script_id = ? AND revision = ?"
      [ Db.text written; Db.text id; Db.number kept.script.sc_revision ]
  | Copy.Presents { about = { song = None; _ }; _ } | Copy.Answers _ | Copy.Reads _ ->
    Error "only the recording of a presenter's script was offered by somebody"

let queue db id ~revision ~voice ?song () =
  let* kept = in_turn db id ~revision at_the_head in
  let* script = Option.to_result (Laws.queued kept.script) ~none:stale in
  let* () = becomes db script in
  let* () =
    change db "UPDATE radio_scripts SET voice_segment_id = ?, track_segment_id = ? WHERE script_id = ?"
      [ Db.text voice; Db.text_or_null song; Db.text id ] in
  there db id

let same_invitation (kept : kept) (signal : Signal.kept) ~message =
  signal.signal.sg_call.cl_kind = Radio_signals_laws.Script_review &&
  String.equal signal.id message && String.equal signal.binding the_desk &&
  Option.is_none signal.back &&
  names signal = Some (kept.script.sc_id, kept.script.sc_revision, kept.channel)

let replaceable db ~installation (kept : kept) ~message =
  let* readable = for_the_editor db kept in
  if not readable then Ok false
  else
    let* last = last_message db kept.script.sc_id in
    let* event = Signal.event ~installation ~output:the_desk message in
    let* previous = former_event ~installation message in
    let reserved name = Option.equal String.equal kept.version.event (Some name) in
    let this { signal; delivery } =
      same_invitation kept signal ~message && Laws.may_be_replaced delivery && (reserved event || reserved previous) in
    Ok (Option.fold ~none:false ~some:this last)

let invite_again db ~installation id ~revision ~message ~at =
  let* kept = in_turn db id ~revision may_be_opened in
  let* valid = replaceable (Database.reading db) ~installation kept ~message in
  if valid then invite_the_editor db ~installation kept ~instead_of:message ~at ()
  else Error "This review delivery is pending or has changed. Read radio_scripts again."

(* A manual reissue can replace an undeliverable signal. An automatic
   recovery requires the actual receipt and the unchanged invitation. *)
let reconsider db ~installation ~outputs ~current ~at (entry : Unread.invitation) =
  let reading = Database.reading db in
  let* found = find reading entry.script in
  match found with
  | Some kept when kept.script.sc_revision = entry.revision && String.equal kept.channel entry.channel ->
    let* first = for_the_editor reading kept in
    let* latest = last_message reading entry.script in
    (match latest with
     | None -> Ok None
     | Some { signal; delivery } ->
       let* event = Signal.event ~installation ~output:the_desk entry.message in
       let same = same_invitation kept signal ~message:entry.message && String.equal event entry.event &&
                  Option.equal String.equal (Some event) kept.version.event &&
                  Option.equal String.equal (Some event) signal.receipt in
       let* valid = current kept in
       if not (Laws.reissue (List.mem the_desk outputs) valid first same delivery) then Ok None
       else
         let+ (_ : string) = invite_the_editor db ~installation kept ~instead_of:entry.message ~at () in
         Some kept.script.sc_programme)
  | None | Some _ -> Ok None

let recover_unread db ~installation ~channel ~enabled ~outputs ~pending ~current ~at =
  let* live = Mode.on_air (Database.reading db) in
  let offered (entry : Unread.invitation) =
    List.exists (fun kept ->
      let script = kept.script in
      String.equal script.sc_id entry.script && Int.equal script.sc_revision entry.revision &&
      script.sc_state = Laws.In_review && Option.equal String.equal kept.version.event (Some entry.event)) pending in
  let* requests = Database.edit_invitations db
      (Unread.take ~channel ~enabled:(enabled && live) ~pending:offered) in
  let+ changed = Masc_result_list.map (reconsider db ~installation ~outputs ~current ~at) requests in
  List.filter_map Fun.id changed

let heard (piece : Piece.kept) = Playout.began piece.piece

let give_up db kept ~reason ~at =
  match Laws.withdrawn (Option.fold ~none:false ~some:heard kept.voice) kept.script with
  | None -> Ok false
  | Some script ->
    let* () = match kept.version.copy with
      | Copy.Answers { about; _ } -> Panel.withdraw db about.ask ~reason ~at
      | Copy.Presents _ | Copy.Reads _ -> Ok () in
    let* () =
      change db "UPDATE radio_scripts SET state = ?, cancellation_reason = ? WHERE script_id = ?"
        [ state script.sc_state; Db.text reason; Db.text script.sc_id ] in
    let* () = drop_question db script.sc_id ~at in
    let* () = Database.invitations db (Unread.remove script.sc_id) in
    let* () = Signals.call_back db ~coalesce:(about script.sc_id) ~at in
    Ok true

let withdraw db id ~reason ~at =
  let* kept = there db id in
  give_up db kept ~reason ~at

type removal = Expired | Withdraw of string

(* A rollback of the clock can leave either half waiting. Report exactly
   the pieces this change removed, including a younger introduction. *)
let cancel_pair db kept removal ~at =
  let reason, ending = match removal with
    | Expired -> Piece.expired, None
    | Withdraw reason -> reason, Some at in
  let drop (piece : Piece.kept) =
    let id = piece.piece.pc_id in
    let+ changed =
      Database.change db
        "UPDATE segments SET status = 'cancelled', ends_at = COALESCE(?, ends_at) \
         WHERE status = 'queued' AND id = ?"
        [ Column.real_or_null ending; Db.text id ] in
    if changed = 1 then Some id else None in
  let* removed = Masc_result_list.map drop (List.filter_map Fun.id [ kept.voice; kept.song ]) in
  let* (_ : bool) = give_up db kept ~reason ~at in
  Ok (List.filter_map Fun.id removed)

let cancel_unplayed db id removal ~at =
  let* scripts =
    found (Database.reading db)
      "s.state = 'queued' AND (s.voice_segment_id = ?1 OR s.track_segment_id = ?1)" [ Db.text id ] in
  Result.map List.concat (Masc_result_list.map (fun kept -> cancel_pair db kept removal ~at) scripts)

let recover_notices db ~installation ~now =
  let* () = restore_invitations db ~installation in
  (* Before the queue and the desk shared a transaction, a cancelled piece
     could still be announced to its author as queued. Only read the script
     copy for a candidate that has passed the same retention boundary. *)
  let oldest = Piece.oldest ~now in
  let* scripts =
    found (Database.reading db)
      "s.state = 'queued' AND voice.status = 'cancelled' AND voice.started_at IS NULL \
       AND voice.created_at < ?" [ Db.real (Instant.instant oldest) ] in
  let dropped (piece : Piece.kept) = Playout.never_played oldest piece.piece in
  let recover kept =
    if Option.fold ~none:false ~some:dropped kept.voice then cancel_pair db kept Expired ~at:now
    else Ok [] in
  Result.map List.concat (Masc_result_list.map recover scripts)

let withdraw_channel db ~channel ~reason ~at =
  let* there = at_work (Database.reading db) ~channel in
  let unheard = List.filter (fun kept -> Laws.keeps_story kept.script (place kept)) there in
  Masc_result_list.iter (fun kept -> Result.map (ignore : bool -> unit) (give_up db kept ~reason ~at)) unheard

(* -- What was heard of them. -- *)

type opening = {
  heard : bool;
  report : Copy.report option;
}

let opening db ~channel ~thread =
  let* there =
    Ask.found db "a.channel = ? AND a.thread_id = ? AND a.turn_index = 1" [ Db.text channel; Db.text thread ] in
  match Option.bind (List.nth_opt there 0) (fun (first : Ask.kept) -> first.question) with
  | None -> Ok None
  | Some piece ->
    let* script = of_words db piece.piece.pc_id in
    let accepted kept = String.equal kept.channel channel && Laws.accepted kept.script in
    let report = Option.bind script (fun kept -> if accepted kept then Copy.report kept.version.copy else None) in
    Ok (Some { heard = Option.is_some piece.started_at; report })

(* What an editor made of the answer to one question. *)
let reviewed db (asked : Ask.kept) =
  let* script = Option.fold ~none:(Ok None) ~some:(find db) asked.review in
  let answer kept = match kept.version.copy with
    | Copy.Answers { words; about; _ } when String.equal kept.channel asked.ask.ak_channel ->
      let by = Option.map (fun (review : review) -> review.by) kept.version.review in
      let piece = Option.map (fun (piece : Piece.kept) -> piece.piece.pc_id) kept.voice in
      Some (kept, { Laws.an_script = kept.script; an_editor = by; an_ask = about.ask; an_words = words;
                    an_piece = piece })
    | Copy.Answers _ | Copy.Presents _ | Copy.Reads _ -> None in
  Ok (Option.bind script answer)

let reply_draft db (asked : Ask.kept) ~reader =
  let+ review = reviewed db asked in
  Option.bind review (fun (draft, answer) ->
    if Laws.pending_answer reader asked.ask.ak_guest asked.ask.ak_id answer then Some draft else None)

let as_accepted (asked : Ask.kept) (piece : Piece.kept) answer =
  let says words =
    Laws.says_what_was_accepted asked.ask.ak_id asked.ask.ak_guest piece.piece.pc_id words answer in
  Option.fold ~none:false ~some:says piece.piece.pc_words

let was_accepted db (asked : Ask.kept) (piece : Piece.kept) =
  let theirs = Playout.said_by asked.ask asked.ask.ak_guest piece.piece && piece.piece.pc_panel in
  let* reviewed = reviewed db asked in
  Ok (theirs && Option.fold ~none:false ~some:(fun (_, answer) -> as_accepted asked piece answer) reviewed)

type advice = {
  about : Piece.kept;
  said : string;
  feedback : string option;
}

let is_over (piece : Piece.kept) ~now = match piece.started_at, piece.ends_at with
  | Some started, Some ends -> started < ends && ends <= now
  | None, _ | _, None -> false

(* The last answer that was heard decides. One that was not reviewed does not
   bring back what was said of an older one. *)
let last_answer db (asked : Ask.kept) ~reader ~now =
  let { Radio_panel_laws.ak_channel; ak_thread; ak_guest; ak_host; ak_turn; ak_question; _ } = asked.ask in
  let* earlier =
    Ask.found db
      "a.channel = ? AND a.thread_id = ? AND a.guest = ? AND a.host = ? AND a.turn_index < ? \
       AND r.speaker = a.guest AND r.channel = a.channel AND r.thread_id = a.thread_id AND r.is_panel = 1 \
       AND r.kind = 'voice' AND r.status = 'finished' \
       AND r.programme_key = (SELECT programme_key FROM segments WHERE id = ?) ORDER BY a.turn_index DESC LIMIT 1"
      [ Db.text ak_channel; Db.text ak_thread; Db.text ak_guest; Db.text ak_host; Db.number ak_turn;
        Db.text_or_null ak_question ] in
  match earlier with
  | ({ reply = Some piece; _ } as last) :: _ when is_over piece ~now && Playout.answered last.ask.ak_state ->
    let* reviewed = reviewed db last in
    Ok (Option.bind reviewed (fun (kept, answer) ->
        match piece.piece.pc_words with
        | Some said when String.length said > 0 && as_accepted last piece answer
                         && Laws.may_recall reader ak_guest answer ->
          Some { about = piece; said;
                 feedback = Option.bind kept.version.review (fun (review : review) -> review.feedback) }
        | Some _ | None -> None))
  | _ :: _ | [] -> Ok None

type scope =
  | Since of float
  | In_thread of string

type correction = {
  of_ : string;
  revision : int;
  was_said : string;
  advised : string;
}

(* The last words that were heard to the end decide, also when nobody wanted
   anything to be changed in them. *)
let last_correction db ~channel ~author ~programme scope ~now =
  let index, within, from, as_guest = match scope with
    | Since start -> "idx_segments_airtime", "line.started_at >= ?5", Db.real start, false
    | In_thread thread -> "idx_segments_thread", "line.thread_id = ?5", Db.text thread, true in
  let* there =
    Database.rows db
      (Printf.sprintf
         "SELECT s.script_id, s.revision, line.text, CASE WHEN line.ends_at <= ?1 THEN prior.feedback END \
          FROM segments line INDEXED BY %s CROSS JOIN radio_scripts s ON s.voice_segment_id = line.id \
          JOIN radio_script_versions final ON final.script_id = s.script_id AND final.revision = s.revision \
          LEFT JOIN radio_script_versions prior ON prior.script_id = s.script_id \
          AND prior.revision = s.revision - 1 AND prior.decision = 'revise' AND s.state = 'queued' \
          WHERE line.channel = ?2 AND line.kind = 'voice' AND %s AND line.status = 'finished' \
          AND line.ends_at > line.started_at AND line.programme_key = ?3 AND line.speaker = ?4 \
          AND line.is_panel = ?6 AND s.author = line.speaker AND s.channel = line.channel \
          AND final.decision = 'approve' AND json_type(final.copy_json, '$.newsroom') IS NULL \
          ORDER BY line.start_seq DESC, line.started_at DESC, line.rowid DESC LIMIT 1" index within)
      [ Db.real now; Db.text channel; Db.text programme; Db.text author; from; Column.flag as_guest ]
      (fun row ->
         let* of_ = Db.text_at row 0 in
         let* revision = Db.number_at row 1 in
         let* words = Db.text_or_null_at row 2 in
         let* feedback = Db.text_or_null_at row 3 in
         match words, feedback with
         | Some was_said, Some advised when String.length was_said > 0 && String.length advised > 0 ->
           Ok (Some { of_; revision; was_said; advised })
         | Some _, Some _ | None, _ | _, None -> Ok None) in
  Ok (Option.join (List.nth_opt there 0))
