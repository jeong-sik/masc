open Radio_desk_fixture

module Db = Addon_database
module Ask = Radio_store.Ask
module Piece = Radio_store.Piece
module Invite = Radio_invitation_cases
module Recap = Radio_recap_cases
module Withdraw = Radio_store.Retraction
module Notices = Radio_store.Panel_notices

let exchange db id = require "missing invitation" (ok (Ask.find db id))
let segment db id = require "missing segment" (ok (Piece.find db id))

let answer db =
  let id = Invite.queued db in
  Recap.air db "question" 1 98.;
  Recap.answer db ~thread:Invite.thread id "answer" 100.;
  let mic = ok (Radio_station.Text.port "mic" "host") in
  Alcotest.(check bool) "the host has a pending announcement" true
    (write db (fun writer ->
       Notices.answered writer Invite.station (Invite.lines [mic]) ~ask:id ~at:100.));
  id, (next db).id

(* The station supplies the queue mutation. Constrain both the row and
   its previous state so the wrong ending cannot satisfy the assertion. *)
let finish writer (row : Piece.kept) ending ~at =
  let id, previous, status = match ending with
    | Withdraw.Cancel_question -> "question", "queued", "cancelled"
    | Cancel_answer -> "answer", "queued", "cancelled"
    | Skip_answer -> "answer", "playing", "skipped" in
  Alcotest.(check string) "end the right recording" id row.piece.pc_id;
  let open Result.Syntax in
  let* changed = Database.change writer
      "UPDATE segments SET status=?, ends_at=? WHERE id=? AND status=?"
      [ Db.text status; Db.real at; Db.text id; Db.text previous ] in
  if changed = 1 then Ok () else Error "unexpected queue transition"

let untouched _ _ _ ~at:_ = Alcotest.fail "no recording should change state"

let withdraw ?(fits = Fun.const true) db id ~actor ~finish =
  let form = accepted (Withdraw.request (`Assoc ["ask_id", `String id])) in
  let marked = ref 0 in
  let result = Withdraw.invoke db ~load:(fun _ -> Ok Invite.station)
      ~actor ~now:(fun () -> now) ~finish ~mark_effect:(fun () -> incr marked) ~fits form in
  Alcotest.(check int) "mark only the completed change" (if Result.is_ok result then 1 else 0) !marked;
  result

let erased db id status (receipt : Withdraw.receipt) =
  let item = exchange db id and row = segment db "answer" in
  let field = Alcotest.(check (option string)) in
  Alcotest.(check string) "closed" "withdrawn" (Ask.state_to_string item.ask.ak_state);
  Alcotest.(check string) "recording state" status (Piece.status_to_string row.piece.pc_status);
  field "no recorded text" None row.piece.pc_words;
  field "no recording link" None row.file;
  field "only the internal receipt holds the file" (Some "recording") receipt.audio;
  field "the question is still identifiable" (Some "question") receipt.question;
  let open Yojson.Safe.Util in
  Alcotest.(check string) "public segment" "answer" (receipt.page |> member "retracted_segment" |> to_string);
  Alcotest.(check bool) "public fields contain no recording or text" true
    (List.sort String.compare (keys receipt.page) =
     ["ask_id"; "channel"; "retracted_segment"; "state"; "thread_id"]);
  Alcotest.(check bool) "no waiting announcement" true (due db = [])

let pending db =
  let id = Invite.queued db in
  Alcotest.(check bool) "invitation waiting" true (Invite.ask_now db [Invite.panel] 97.);
  let invitation = Invite.only_preview db in
  let receipt = accepted (withdraw db id ~actor:(Some "host") ~finish) in
  let question = segment db "question" in
  Alcotest.(check string) "the unheard question is cancelled" "cancelled"
    (Piece.status_to_string question.piece.pc_status);
  Alcotest.(check bool) "no playback stop or answer file" true
    (receipt.stopped = None && receipt.audio = None);
  Alcotest.(check bool) "the invitation cannot leave the queue" false
    (write db (fun writer -> Signals.claim writer invitation))

let guarded db =
  let id, notice = answer db in
  let before = exchange db id in
  List.iter (fun name ->
    refused "not_authorized" (withdraw db id ~actor:(Some name) ~finish:untouched))
    ["host"; "other"];
  refused "response_too_large"
    (withdraw ~fits:(Fun.const false) db id ~actor:(Some Invite.guest) ~finish:untouched);
  let ineffective _ _ _ ~at:_ = Ok () in
  (match withdraw db id ~actor:None ~finish:ineffective with
   | Error (Command.Failed _) -> ()
   | Ok _ | Error (Command.Refused _) -> Alcotest.fail "accepted an unchanged queue row");
  Alcotest.(check bool) "the original answer is intact" true (before = exchange db id);
  Alcotest.(check string) "the announcement still waits" notice (next db).id;
  let receipt = accepted (withdraw db id ~actor:(Some Invite.guest) ~finish) in
  erased db id "cancelled" receipt;
  Alcotest.(check (option string)) "nothing was playing" None receipt.stopped;
  refused "not_authorized" (withdraw db id ~actor:None ~finish:untouched)

let playing db =
  let id, _ = answer db in
  Recap.change db "UPDATE segments SET status='playing', started_at=119, ends_at=125, start_seq=2 WHERE id='answer'" [];
  let receipt = accepted (withdraw db id ~actor:None ~finish) in
  erased db id "skipped" receipt;
  Alcotest.(check (option string)) "stop this answer only" (Some "answer") receipt.stopped;
  Alcotest.(check string) "the question kept its state" "finished"
    (Piece.status_to_string (segment db "question").piece.pc_status)

let aired db =
  let id, _ = answer db in
  Recap.air db "answer" 2 105.;
  let prior = segment db "answer" in
  let receipt = accepted (withdraw db id ~actor:(Some Invite.guest) ~finish:untouched) in
  erased db id "finished" receipt;
  let row = segment db "answer" in
  Alcotest.(check (option string)) "do not stop another recording" None receipt.stopped;
  Alcotest.(check bool) "preserve airtime and the order in which the answer aired" true
    (row.started_at = prior.started_at && row.ends_at = prior.ends_at &&
     row.piece.pc_order = prior.piece.pc_order)

let fail_after_writes db =
  let id, notice = answer db in
  let before = exchange db id in
  let _ = write db (fun writer ->
    Database.change writer
      {|CREATE TEMP TRIGGER interrupt_erase AFTER UPDATE OF text, audio_file ON main.segments
        WHEN NEW.id = 'answer' AND NEW.status = 'cancelled'
          AND NEW.text IS NULL AND NEW.audio_file IS NULL
          AND EXISTS (SELECT 1 FROM panel_asks WHERE reply_segment_id='answer' AND state='withdrawn')
          AND EXISTS (SELECT 1 FROM signals WHERE terminal_error='panel_withdrawn')
        BEGIN SELECT RAISE(FAIL, 'recording unavailable'); END|} []) in
  (match withdraw db id ~actor:(Some Invite.guest) ~finish with
   | Error (Command.Failed detail) -> Alcotest.(check string) "late failure" "recording unavailable" detail
   | Ok _ | Error (Command.Refused _) -> Alcotest.fail "expected a failure after erasure");
  id, notice, before

let retry (id, notice, before) db =
  Alcotest.(check bool) "the decision and recording survived reopening" true (exchange db id = before);
  Alcotest.(check string) "the same announcement survived reopening" notice (next db).id;
  erased db id "cancelled" (accepted (withdraw db id ~actor:(Some Invite.guest) ~finish))
