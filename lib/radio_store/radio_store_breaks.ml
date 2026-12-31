module Database = Radio_store_database
module Db = Addon_database
module History = Radio_store_history
module Instant = Radio_store_instant
module Laws = Radio_breaks_laws
module Piece = Radio_store_piece
module Script = Radio_store_script
module Scripts = Radio_scripts_laws
module Shifts = Radio_store_shifts
module Verdict = Radio_store_script_verdict

open Result.Syntax

type review = { pending : bool; holds : bool }

let progress = function
  | None -> Laws.Lost
  | Some (message : Script.sent) ->
    match message.delivery with
    | Undeliverable | Called_back -> Laws.Lost
    | Sending -> Laws.sending message.signal.signal.sg_attempts
    | Arrived -> Laws.Received

let handed_over (draft : Script.kept) =
  match draft.script.sc_state, draft.version.review with
  | Sent_back, Some answer -> Ok answer.decided_at
  | Sent_back, None -> Error "a returned script has no review"
  | (In_review | Queued | Cancelled), _ -> Ok draft.version.submitted_at

let covering db ~host ~playing ~fill ~awaiting ~since =
  match playing with
  | None -> Ok (false, false)
  | Some (sound : Piece.kept) ->
    let* started = Option.to_result sound.started_at ~none:"the current sound has no start" in
    let+ duty = History.duty db sound.piece.pc_id in
    let colleague = duty = Radio_panel_laws.Newsroom && sound.piece.pc_speaker <> Some host in
    started < since, not (fill || awaiting || colleague)

let review db ~channel ~host ~current ~playing ~fill ~awaiting =
  let* pending = Script.in_line db ~channel () in
  let rec first = function
    | [] -> Ok None
    | (draft : Script.kept) :: rest ->
      if Script.is_presenters draft && String.equal draft.script.sc_author host then
        let* active = current draft in
        if active then Ok (Some draft) else first rest
      else first rest in
  let* ours = first pending in
  match ours with
  | None -> Ok { pending = false; holds = false }
  | Some draft ->
    let script = draft.script in
    let scripts = List.map (fun (kept : Script.kept) -> kept.script) pending in
    let* front = Option.to_result (Scripts.head script.sc_programme scripts)
        ~none:"the pending script has no place in its own programme" in
    let* front_kept = Option.to_result ~none:"the pending script has gone"
        (List.find_opt (fun (kept : Script.kept) -> String.equal kept.script.sc_id front.sc_id) pending) in
    (* The host keeps a question until it has an answer, and what a patch
       approved waits only for its sound. A letter to an editor can be lost. *)
    let* on_its_way = Verdict.on_its_way db front_kept in
    let* reached =
      if on_its_way then Ok Laws.Received
      else Result.map progress (Script.last_message db front.sc_id) in
    let* since = handed_over draft in
    let+ playing_before, substantial = covering db ~host ~playing ~fill ~awaiting ~since in
    let holds = Laws.holds_turn (front.sc_state = In_review) (script.sc_state = Sent_back)
        (String.equal front.sc_id script.sc_id) reached playing_before substantial in
    { pending = true; holds }

(* A check-in is the start time of the line, not the time the script
   was filed. The row linking a host-read bulletin to the booking
   survives a later change of presenter in the same hour. *)
let finished_line db (kept : Shifts.kept) ~programme ~since ~now =
  let shift = kept.shift in
  match kept.last_checkin_at with
  | None -> Ok false
  | Some at ->
    let+ found = Database.rows db
      "SELECT 1 FROM segments s \
       WHERE s.channel = ? AND s.speaker = ? AND s.programme_key = ? \
         AND s.started_at = ? AND s.started_at >= ? AND s.status = 'finished' \
         AND s.ends_at > s.started_at AND s.ends_at > ? AND s.ends_at <= ? \
         AND s.kind = 'voice' AND s.is_panel = 0 AND NULLIF(s.audio_file, '') IS NOT NULL \
         AND NOT EXISTS (SELECT 1 FROM panel_asks a WHERE a.ask_segment_id = s.id) \
         AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id = s.id) \
           OR EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id = s.id AND r.shift_id = ?)) \
       LIMIT 1"
      [ Db.text shift.sh_channel; Db.text shift.sh_host; Db.text programme; Db.real at;
        Db.real (Float.max kept.created_at (float_of_int shift.sh_start)); Db.real since;
        Db.real now; Db.text shift.sh_id ] (fun _ -> Ok ()) in
    not (List.is_empty found)

let seconds field value = Instant.exact field (float_of_int value)

let instant field = function
  | None -> Ok None
  | Some at -> Result.map Option.some (Instant.exact field at)

(* The on-air contract leaves the final five seconds free of reminders. *)
let last_seconds = 5 * Instant.scale

let song ~eligible ~ready ~now ~ends ~lead ~delay ~sent =
  let* now = Instant.exact "song cue time" now in
  let* ends = Instant.exact "end of song" ends in
  let* lead = seconds "pre-break lead" lead in
  let* delay = seconds "reminder delay" delay in
  let+ sent = instant "pre-break call" sent in
  let elapsed = Option.map (fun at -> max 0 (now - at)) sent in
  Laws.while_playing eligible ready (max 0 (ends - now)) lead delay last_seconds elapsed

let relief ~away ~queued ~fits ~outstanding ~delay ~now ~since =
  let* delay = seconds "standby delay" delay in
  let* now = Instant.exact "offer time" now in
  let+ since = instant "start of the presenter wait" since in
  Laws.offer_relief away queued fits outstanding delay now since
