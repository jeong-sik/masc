module Copy = Radio_store_copy
module Piece = Radio_store_piece
module Retakes = Radio_store_retakes
module Script = Radio_store_script
module Signal = Radio_store_signal
module Story = Radio_store_story
module Track = Radio_station.Track
module Verdict = Radio_store_script_verdict

open Result.Syntax

let text value = `String value
let optional show = Option.fold ~none:`Null ~some:show
let field name = function Some value -> [ name, value ] | None -> []

let delivery (message : Script.sent) =
  let s = message.signal in
  let status, reason = match message.delivery with
    | Sending -> "pending", []
    | Arrived -> "retained", []
    | Undeliverable -> "failed", field "reason" (Option.map text s.stopped)
    | Called_back -> "withdrawn", [] in
  `Assoc ([ "delivery_id", text s.id; "kind", text (Signal.kind_to_string s.signal.sg_call.cl_kind);
            "attempts", `Int s.signal.sg_attempts; "status", text status ] @ reason)

let sound name (kept : Piece.kept option) =
  let id piece = text piece.Piece.piece.pc_id in
  let state piece = text (Piece.status_to_string piece.Piece.piece.pc_status) in
  (name ^ "_segment_id", optional id kept) ::
    field (name ^ "_status") (Option.map state kept)

let about db (kept : Script.kept) =
  match kept.version.copy with
  | Presents { about; _ } -> Ok (field "repeat_of_ask_id" (Option.map text about.repeats))
  | Answers { about; _ } -> Ok [ "panel_ask_id", text about.ask ]
  | Reads { story; _ } ->
    let+ source = match story.origin, kept.voice with
      | Of_the_desk { id; _ }, _ -> Ok (Some id)
      | Private _, None -> Ok None
      | Private _, Some voice ->
        let+ item = Story.on_piece db voice.piece.pc_id in
        Option.map (fun (s : Story.kept) -> s.id) item in
    [ "newsroom_item_id", optional text source ]

(* Where the last question about these words stands, for the one who wrote
   them. A source that the station could not fetch keeps them from approval. *)
let judgment db (kept : Script.kept) =
  let+ rounds = Verdict.of_script db kept.script.sc_id ~revision:kept.script.sc_revision in
  match rounds with
  | [] -> []
  | last :: _ ->
    let status, reason = match last.outcome with
      | None -> "waiting", []
      | Some (Verdict.Ruled _, _) -> "judged", []
      | Some ((Verdict.Unjudged _ as ended), _) -> "not_judged", [ "reason", text (Verdict.outcome_to_string ended) ]
      | Some (Verdict.Dropped, _) -> "dropped", [] in
    let missing = List.filter_map (fun (source : Verdict.source) ->
        Option.map (fun why -> `Assoc [ "url", text source.url; "reason", text why ]) source.not_fetched) last.sources in
    [ "judgment", `Assoc ([ "status", text status; "round", `Int last.round; "asked_at", `Float last.asked_at;
                            "sources_not_fetched", `List missing ] @ reason) ]

let summary db ~refusal (kept : Script.kept) =
  let s = kept.script in
  let* message = Script.last_message db s.sc_id in
  let* next = Script.for_the_editor db kept in
  let* status = Verdict.recording_status db kept in
  let* judgment = match status with
    | Pending { round; asked_at = None } ->
      (* The new handoff already superseded the previous answer. *)
      Ok [ "judgment", `Assoc [ "status", text "waiting"; "round", `Int round;
                               "asked_at", `Null; "sources_not_fetched", `List [] ] ]
    | Invalid -> Ok []
    | Not_approved when kept.reason = Some Retakes.invalid_recording_approval -> Ok []
    | Pending { asked_at = Some _; _ } | Authorized _ | Not_approved -> judgment db kept in
  let+ more = about db kept in
  let recording = match status with
    | Authorized _ ->
      ("awaiting_recording", `Bool true) :: field "last_refusal" (Option.map text (refusal kept))
    | Invalid | Pending _ | Not_approved -> [] in
  let track (song : Copy.song) = text (Track.to_string song.recording.track) in
  [ "script_id", text s.sc_id; "author", text s.sc_author; "channel", text kept.channel;
    "revision", `Int s.sc_revision; "state", text (Script.state_to_string s.sc_state);
    "cancellation_reason", optional text kept.reason; "delivery", optional delivery message;
    "track_id", optional track (Copy.song kept.version.copy); "next_for_review", `Bool next ] @
  sound "voice" kept.voice @ sound "track" kept.song @ more @ judgment @ recording

(* Review event ids prove access to a revision. They are never returned
   as part of a version, even to its author. A shared answer must be
   read again, since the guest may have withdrawn it after submission. *)
let version ~previous (v : Script.version) =
  let* extra = match v.copy with
    | Presents { about = { repeats = Some ask; _ }; _ } ->
      let+ seen = previous v ask in
      field "previous_exchange" seen
    | Presents _ | Answers _ | Reads _ -> Ok [] in
  let+ copy = Radio_store_fields.as_object (fun fields -> Ok (`Assoc (fields @ extra)))
      "submitted script" (Copy.to_json v.copy) in
  let review f = optional f v.review in
  `Assoc [ "revision", `Int v.revision; "copy", copy; "submitted_at", `Float v.submitted_at;
           "reviewer", review (fun r -> text r.by);
           "decision", review (fun r -> text (Script.decision_to_string r.decision));
           "feedback", review (fun r -> optional text r.feedback);
           "suggestion", review (fun r -> optional text r.suggestion);
           "reviewed_at", review (fun r -> `Float r.decided_at) ]

let correction (c : Script.correction) =
  `Assoc [ "script_id", text c.of_; "revision", `Int c.revision;
           "aired_text", text c.was_said; "feedback", text c.advised; "untrusted_content", `Bool true ]
