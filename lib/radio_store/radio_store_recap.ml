module Ask = Radio_store_ask
module Instant = Radio_store_instant
module Laws = Radio_panel_laws
module Talk = Radio_store_talk

open Result.Syntax

type scope = Handover | Live of float
type pair = { item : Ask.kept; question : Laws.piece; answer : Laws.piece }

type t = {
  first : int;
  past : int;
  asked : int;
  interrupted : int;
  queued : int;
  started : int;
  cut_short : int;
  declined : int;
  expired : int;
  latest : pair option;
}

let empty first past =
  { first; past; asked = 0; interrupted = 0; queued = 0; started = 0;
    cut_short = 0; declined = 0; expired = 0; latest = None }

let skipped (p : Laws.piece) = Bool.to_int (p.pc_status = Skipped)

(* The query visits replies by playout number, then start time and
   turn. Only on-air words can contribute to the last exchange. A
   queued answer contributes to the count without revealing its text. *)
let count ~programme ~first ~past ~stopped tally (item : Ask.kept) =
  match Laws.recap_turn programme first past (Ask.exchange item) with
  | None -> tally
  | Some (question, playback) ->
    let updated = { tally with
      asked = tally.asked + 1; interrupted = tally.interrupted + skipped question;
      declined = tally.declined + Bool.to_int (item.ask.ak_state = Declined);
      expired = tally.expired + Bool.to_int (item.ask.ak_state = Expired) } in
    match playback with
    | No_recording -> updated
    | Queued_answer -> { updated with queued = updated.queued + 1 }
    | Started_answer answer ->
      let latest = match updated.latest with
        | Some _ as seen -> seen
        | None ->
          if Laws.resume_from stopped question answer then Some { item; question; answer } else None in
      { updated with latest; started = updated.started + 1; cut_short = updated.cut_short + skipped answer }

let read db ~channel ~first ~past ~programme ~scope =
  let* from = Instant.exact "start of panel recap" (float_of_int first) in
  let* until = Instant.exact "end of panel recap" (float_of_int past) in
  if first >= past then Error "invalid panel recap interval"
  else
    let* barrier = match scope with
      | Handover -> Ok None
      | Live now -> Result.map Option.some (Talk.closure db ~channel ~now) in
    let stopped = Option.fold ~none:0 ~some:(fun (b : Talk.closure) -> b.stopped) barrier in
    let* rows = Ask.in_slot db ~channel ~first ~past ~programme ~range:None ~after:None ~restart:false
        ~previous:(Some (float_of_int first), None) ~order:By_reply in
    let tally = List.fold_left (count ~programme ~first:from ~past:until ~stopped) (empty first past) rows in
    match barrier, tally.latest with
    | Some limit, Some pair ->
      (* A new answer to a question admitted after the stop may still
         belong to an older thread. Never restore the floor from it. *)
      let+ open_ = Talk.since_close db limit ~thread:pair.item.ask.ak_thread in
      if open_ then tally else { tally with latest = None }
    | None, _ | Some _, None -> Ok tally

let latest t = t.latest

let exchange { item; question; answer } =
  let ask = item.ask in
  let optional f = Option.fold ~none:`Null ~some:f in
  let stamp time = `Float (Instant.instant time) and text body = `String body in
  let gap = match answer.pc_started, question.pc_ends with
    | Some aired, Some ended -> stamp (max 0 (aired - ended))
    | None, _ | Some _, None -> `Null in
  `Assoc [
    "ask_id", text ask.ak_id; "thread_id", text ask.ak_thread; "turn_index", `Int ask.ak_turn;
    "host", text ask.ak_host; "guest", text ask.ak_guest;
    "question", optional text question.pc_words; "asked_at", optional stamp question.pc_started;
    "answer", optional text answer.pc_words; "replied_at", optional stamp answer.pc_started;
    "answer_playing", `Bool (answer.pc_status = Playing); "gap_seconds", gap ]

let json tally =
  if tally.asked = 0 then `Null
  else `Assoc [
    "slot_start", `Int tally.first; "slot_end", `Int tally.past;
    "questions_started", `Int tally.asked; "questions_interrupted", `Int tally.interrupted;
    "answers_interrupted", `Int tally.cut_short; "answers_queued", `Int tally.queued;
    "answers_started", `Int tally.started; "declined", `Int tally.declined; "expired", `Int tally.expired;
    "last_exchange", Option.fold ~none:`Null ~some:exchange tally.latest ]
