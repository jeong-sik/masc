module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Instant = Radio_store_instant
module Laws = Radio_signals_laws
module Piece = Radio_store_piece
module Signal = Radio_store_signal

open Result.Syntax

type t = { channel : string; host : string; programme : string; mic : string; revision : string }

let scope db ~channel ~host ~programme =
  let* mic = Radio_station.Text.port "mic" host in
  let+ words = Radio_store_script.latest_words db ~channel ~author:host in
  let revision = match words with
    | None -> ""
    | Some kept -> Printf.sprintf ":%s:%d" kept.script.sc_id kept.version.revision in
  { channel; host; programme; mic; revision }

let key t base = base ^ t.revision
let microphone t = key t (t.host ^ ":" ^ t.programme)

type anchor = Clip of string | Gap of string

let gap ~slot ~last = Gap (Option.value last ~default:(string_of_int slot))

let reminder_key id = "fill-reminder:" ^ id
let report_key id = "standby-unfilled:" ^ id

let name t anchor =
  let reason, id = match anchor with Clip id -> "station_fill", id | Gap id -> "idle", id in
  String.concat ":" [ reason; t.channel; t.host; t.programme; id ]

type call = { name : string; id : string; since : float }

let belongs t (notice : Signal.kept) =
  let matches field expected = Signal.text_in notice.payload field = Some expected in
  matches "channel" t.channel && matches "host" t.host && matches "programme_key" t.programme &&
  (String.equal notice.binding t.mic || String.equal notice.binding Signal.cue)

let began (notice : Signal.kept) =
  let timestamp field default =
    match Fields.may Fields.as_real field notice.payload with
    | Ok None -> Some default
    | Error _ -> None
    | Ok (Some seconds) -> Result.to_option (Instant.exact field seconds) in
  let+ sent = Instant.exact "presenter call" notice.created_at in
  match timestamp "slot_start" 0, timestamp "waiting_since" sent with
  | Some first, Some claimed -> Laws.waiting_since first sent claimed
  | (Some _ | None), _ -> sent

let placed db t kind name =
  let key = key t name in
  let* own = Signal.id ~binding:t.mic kind ~key in
  let* shared = Signal.id ~binding:Signal.cue kind ~key in
  let+ rows = Signal.found db "id IN (?, ?) ORDER BY rowid DESC" [ Db.text own; Db.text shared ] in
  List.find_opt (fun (notice : Signal.kept) ->
    notice.signal.sg_call.cl_kind = kind && belongs t notice) rows

let previous db t anchor =
  let name = name t anchor in
  let* known = placed db t Laws.Break_due name in
  match known with
  | None -> Ok None
  | Some notice ->
    let call = notice.signal.sg_call in
    let same = match anchor with
      | Clip clip -> call.cl_reason = Station_fill && Signal.text_in notice.payload "segment_id" = Some clip
      | Gap _ -> call.cl_reason = Idle && Option.is_none (Signal.text_in notice.payload "segment_id") in
    if not (same && Laws.absence call) then Ok None
    else
      let+ since = began notice in
      Some ({ name; id = notice.id; since = Instant.instant since }, notice.signal.sg_state)

let in_gap db t last =
  let+ prior = previous db t (Gap last) in
  Option.map fst prior

(* Every start gets a sequence number under the station writer. Use
   timestamps only for records from before that sequence existed. The
   page size limits memory use and never cuts off recovery. *)
type cursor = Newest | Earlier of int | Legacy | Before of float * int

type started = {
  clip : string;
  cursor : cursor;
  programme : string option;
  started_at : float;
  ends_at : float option;
  aired : bool;
  skipped : bool;
  standby : bool;
  fill : bool;
  automatic : bool;
  speaker : string option;
}

let page db (t : t) cursor =
  let condition, order, values = match cursor with
    | Newest -> "s.start_seq > 0", "s.start_seq DESC", []
    | Earlier n -> "s.start_seq > 0 AND s.start_seq < ?", "s.start_seq DESC", [ Db.number n ]
    | Legacy -> "s.start_seq = 0", "s.started_at DESC, s.rowid DESC", []
    | Before (at, row) ->
      "s.start_seq = 0 AND (s.started_at, s.rowid) < (?, ?)", "s.started_at DESC, s.rowid DESC",
      [ Db.real at; Db.number row ] in
  let sql = Printf.sprintf
    "SELECT s.id, s.start_seq, s.started_at, s.rowid, s.programme_key, s.status, \
            s.station_fill OR s.standby_fill, p.category IS NOT NULL, s.speaker, \
            s.ends_at, s.standby_fill \
       FROM segments s LEFT JOIN station_plays p ON p.segment_id = s.id \
      WHERE s.channel = ? AND s.started_at IS NOT NULL AND %s ORDER BY %s LIMIT 32"
    condition order in
  Database.rows db sql (Db.text t.channel :: values) (fun row ->
    let* clip = Db.text_at row 0 in
    let* seq = Db.number_at row 1 in
    let* at = Db.real_at row 2 in
    let* id = Db.number_at row 3 in
    let* programme = Db.text_or_null_at row 4 in
    let* status = Db.text_at row 5 in
    let* fill = Column.flag_at row 6 in
    let* automatic = Column.flag_at row 7 in
    let* speaker = Db.text_or_null_at row 8 in
    let* ends_at = Column.real_or_null_at row 9 in
    let+ standby = Column.flag_at row 10 in
    let cursor = if seq > 0 then Earlier seq else Before (at, id) in
    let is state = String.equal status (Piece.status_to_string state) in
    { clip; cursor; programme; started_at = at; ends_at; aired = is Playing || is Finished;
      skipped = is Skipped; standby; fill; automatic; speaker })

let recover db (t : t) =
  let rec more cursor newest bulletin =
    let* rows = page db t cursor in
    match cursor, rows with
    | (Newest | Earlier _), [] -> more Legacy newest bulletin
    | (Legacy | Before _), [] -> Ok newest
    | _, head :: tail -> read newest bulletin head tail
  and read newest bulletin piece rest =
    (* Only the next actual start can explain an interruption. Passing
       a page boundary consumes no start, passing a recording does. *)
    let next ?bulletin kept = match rest with
      | [] -> more piece.cursor kept bulletin
      | head :: tail -> read kept bulletin head tail in
    let same = piece.programme = Some t.programme in
    let* colleague =
      if not same || not piece.aired || piece.fill || piece.automatic || piece.speaker = Some t.host then Ok false
      else
        let+ duty = Radio_store_history.duty db piece.clip in
        duty = Radio_panel_laws.Newsroom in
    let bulletin_at_cut = match piece.ends_at, bulletin with
      | Some ending, Some start -> Float.equal ending start
      | _ -> false in
    let edge = { Laws.was_standby = piece.standby; was_skipped = piece.skipped; bulletin_at_cut } in
    match Laws.trace same piece.aired piece.fill piece.automatic colleague edge with
    | Stop_here -> Ok newest
    | Look_earlier -> next newest
    | Before_bulletin -> next ~bulletin:piece.started_at newest
    | Find_call ->
      let* old = previous db t (Clip piece.clip) in
      match newest, old with
      | _, None -> next newest
      | None, Some (call, _) -> next (Some call)
      | Some latest, Some (older, state) ->
        match Laws.earlier_wait (Instant.parts latest.since) (Instant.parts older.since) state with
        | None -> Ok newest
        | Some since -> next (Some { latest with since = Instant.instant since }) in
  more Newest None None

type lookup = Missing | Covered | Current of Signal.kept * bool

let find db (t : t) ?expected id =
  let covered =
    "EXISTS (SELECT 1 FROM signals cue WHERE cue.coalesce_key = ? AND cue.rowid > signals.rowid \
        AND cue.delivered_at IS NOT NULL AND cue.terminal_error IS NULL \
        AND json_extract(cue.payload_json, '$.programme_key') = ? \
        AND json_extract(cue.payload_json, '$.track_segment_id') IS NOT NULL)" in
  let* rows = Signal.rows_with db covered "id = ?"
      [ Db.text ("break:" ^ t.channel ^ ":" ^ t.host); Db.text t.programme; Db.text id ] in
  match rows with
  | (notice, newer) :: _ when belongs t notice && Laws.absence notice.signal.sg_call ->
    let* wanted = match expected with
      | None -> Ok id
      | Some base -> Signal.id ~binding:notice.binding Laws.Break_due ~key:(key t base) in
    if not (String.equal wanted notice.id) then Ok Missing
    else
      (match Laws.reconcile newer notice.signal with
       | Ignore_call -> Ok Covered
       | Keep_call -> Ok (Current (notice, false))
       | Resume_call -> Ok (Current (notice, true)))
  | _ :: _ | [] -> Ok Missing

let uncovered db t id =
  let+ result = find db t id in
  match result with
  | Missing | Covered -> None
  | Current (notice, _) -> Some notice

let restore db t call =
  let* result = find (Database.reading db) t ~expected:call.name call.id in
  match result with
  | Missing | Covered | Current (_, false) -> Ok result
  | Current (notice, true) ->
    let waiting = { notice with stopped = None; signal = { notice.signal with sg_state = Laws.Waiting } } in
    let+ () = Signal.save db waiting in
    Current (waiting, true)

let reconcile db t call =
  let+ result = restore db t call in
  match result with
  | Missing | Covered -> None, false
  | Current (notice, resumed) -> Some notice, resumed

let reminder_due (notice : Signal.kept) ~delay ~now =
  let* clock = Instant.exact "presenter reminder" now in
  let* received = match notice.delivered_at with
    | None -> Ok None
    | Some at -> Result.map Option.some (Instant.exact "presenter receipt" at) in
  let+ interval = Instant.exact "reminder delay" (float_of_int delay) in
  Laws.reminder interval clock received

type next =
  | Quiet
  | Ask of float option
  | Keep of call
  | Remind of call * Signal.kept

(* A current gap has its own call even if an earlier fill remains
   visible in the start history. Never resume that older call first. *)
let earlier db t anchor known =
  let fallback () = match known with
    | Some _ -> Ok known
    | None -> recover db t in
  match anchor with
  | Clip _ -> fallback ()
  | Gap last ->
    let* here = in_gap db t last in
    match here with
    | Some _ -> Ok here
    | None -> fallback ()

let current db t anchor = earlier db t anchor None

let follow db t ~anchor ~known ~since ~after_song ~delay ~now =
  let need = Laws.pursue (Option.is_some since) after_song false None in
  let same (call : call) = String.equal call.name (name t anchor) in
  let* previous = match need with
    | Call_once when not (Option.fold ~none:false ~some:same known) ->
      earlier (Database.reading db) t anchor known
    | Call_once | Leave_alone | Check_receipt -> Ok known in
  match previous with
  | None when need = Call_once -> Ok (Ask since, false)
  | None -> Ok (Quiet, false)
  | Some saved ->
    let* current = restore db t saved in
    match current with
    | Missing -> Ok (Quiet, false)
    | Covered -> Ok ((if Laws.fresh_break after_song (same saved) then Ask since else Quiet), false)
    | Current (notice, resumed) ->
      let+ next = match Laws.pursue true after_song (same saved) (Some notice.signal.sg_state) with
        | Leave_alone -> Ok (Keep saved)
        | Call_once -> Ok (Ask (Some saved.since))
        | Check_receipt ->
          let+ due = reminder_due notice ~delay ~now in
          if due then Remind (saved, notice) else Keep saved in
      next, resumed
