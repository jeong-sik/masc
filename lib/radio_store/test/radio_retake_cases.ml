open Radio_desk_fixture

module Draft = Radio_script_cases
module Review = Radio_store.Script_review
module Retakes = Radio_store.Retakes
module Script = Radio_store.Script
module Json = Yojson.Safe.Util

let start db =
  let notice = Draft.submit db ~author:"rin" (Draft.presenter ()) in
  Radio_author_cases.received db notice;
  Retakes.create db, notice

let desk ?(usable = true) ?(prepared = false)
    ?(origin = fun _ _ -> Alcotest.fail "no song") station : Review.desk = {
  inputs = { current = (fun _ -> Alcotest.fail "not a shelf lookup");
             usable = (fun _ -> Ok usable); refusal = Retakes.refusal station };
  prepared;
  passage = (fun _ _ -> Alcotest.fail "no excerpt");
  origin;
}

let decide ?(actor = Some "editor") ?usable ?origin ?(revision = 1)
    ?feedback ?(verified_source = false) ?(decision = "approve") ?(fits = Fun.const true) station notice at =
  let event = Draft.event notice in
  let fields = ("decision", `String decision) :: ("webhook_event_id", `String event)
    :: Radio_author_cases.fields revision in
  let fields = if verified_source then ("verified_source", `Bool true) :: fields else fields in
  let args = `Assoc (match feedback with
    | None -> fields
    | Some words -> ("feedback", `String words) :: fields) in
  let request = accepted (Review.request ~grant:(Some event) args) in
  let desk = desk ?usable ?origin station in
  Retakes.decide station (fun db ->
    Review.invoke db ~load:(fun _ ~at:_ -> Ok desk) ~actor ~now:(fun () -> at)
      ~mark_effect:ignore ~fits request)

let candidates ?(channels = ["main"]) station at =
  ok (Retakes.candidates station ~channels ~now:(fun () -> at))

let only station at =
  match candidates station at with
  | [copy] -> copy
  | rows -> Alcotest.failf "expected one recording, got %d" (List.length rows)

let empty label station at =
  Alcotest.(check int) label 0 (List.length (candidates station at))

let retry_seconds () = 4

let retry station ~start ~finish =
  let clock = ref start in
  let attempted = ref false in
  let result = Retakes.run station ~now:(fun () -> !clock) ~retry_seconds (only station start)
      (fun _ ->
        attempted := true;
        clock := finish;
        Ok (Retakes.Retry "input unavailable")) in
  Alcotest.(check bool) "attempted the recording" true !attempted;
  Alcotest.(check bool) "nothing queued" false (ok result)

let refusal label station copy expected =
  Alcotest.(check (option string)) label expected (Retakes.refusal station copy)

let deadline db =
  let station, invitation = start db in
  refused "missing_editor" (decide ~actor:None station invitation 105.);
  refused "invalid_review" (decide ~actor:(Some "rin") station invitation 105.);
  refused "stale_script" (decide ~usable:false station invitation 105.);
  refused "stale_script" (decide ~revision:2 station invitation 105.);
  empty "nobody approved the copy" station 106.;
  let _ = accepted (decide ~feedback:"heard" station invitation 110.) in
  let first = only station 110. in
  Alcotest.(check int) "no clock for the channel" 0
    (List.length (candidates ~channels:["other"] station 110.));
  retry station ~start:110. ~finish:120.;
  empty "four seconds from completion" station 123.;
  retry station ~start:124. ~finish:130.;
  let reject page =
    Alcotest.(check bool) "staged approval" true
      (Json.to_bool (Json.member "awaiting_recording" page));
    false in
  Radio_author_cases.failed "The script summary exceeds the reply limit"
    (decide ~fits:reject ~feedback:"not saved" station invitation 131.);
  refusal "a rollback preserves the original failure" station first (Some "input unavailable");
  empty "a rollback preserves the eight second wait" station 137.;
  let retained = only station 138. in
  let verdict = require "lost the original review" retained.version.review in
  Alcotest.(check (option string)) "the rejected decision was not stored" (Some "heard") verdict.feedback;
  retry station ~start:138. ~finish:140.;
  let _ = accepted (decide station invitation 141.) in
  let approved = only station 141. in
  refusal "a committed approval permits an immediate retry" station approved None;
  Alcotest.(check (float 0.)) "no new note, keep the recorded review" 110.
    (require "the approval disappeared" approved.version.review).decided_at

let during_recording ~sw db =
  let station, invitation = start db in
  let _ = accepted (decide station invitation 110.) in
  let original = only station 110. in
  let current attempt = ok (Database.snapshot db (Retakes.current attempt)) in
  let attempt = ref None in
  let clock = ref 111. in
  let now () = !clock in
  let retry_seconds () = Alcotest.fail "a displaced or settled take needs no retry setting" in
  let compete () =
    let result = Retakes.run station ~now ~retry_seconds original
        (fun _ -> Alcotest.fail "two recordings overlapped") in
    Alcotest.(check bool) "the earlier attempt still owns the turn" false (ok result) in
  let result = Retakes.run station ~now ~retry_seconds original (fun active ->
    attempt := Some active;
    Alcotest.(check bool) "the original can commit" true (current active);
    (* A separate fiber has to acquire the SQLite writer. The owner can
       re-enter it, which would hide a lock held throughout recording.
       This approval leaves the row itself unchanged. *)
    let editor = Eio.Fiber.fork_promise ~sw (fun () ->
      compete ();
      clock := 112.;
      let _ = accepted (decide station invitation (now ())) in
      compete ()) in
    Eio.Promise.await_exn editor;
    empty "wait for the first recording to return" station (now ());
    Alcotest.(check bool) "earlier recording displaced" false (current active);
    let late = ok (Retakes.commit active ~now
        (fun _ ~at:_ _ -> Alcotest.fail "the displaced attempt published")) in
    Alcotest.(check bool) "the late writer was ignored" true (Option.is_none late);
    Ok (Retakes.Retry "late response")) in
  Alcotest.(check bool) "no recording queued" false (ok result);
  let ended = require "first attempt did not start" !attempt in
  let retry = only station (now ()) in
  refusal "no rejection belongs to the next recording" station retry None;
  let queue writer ~at (copy : Script.kept) =
    let open Result.Syntax in
    let* _rows = Database.change writer
      "INSERT INTO segments(id, kind, status, speaker, text, duration, created_at) \
       VALUES ('voice', 'voice', 'queued', 'rin', 'Back to the studio', 2, ?)"
      [Addon_database.real at] in
    Script.queue writer copy.script.sc_id ~revision:copy.version.revision ~voice:"voice" () in
  let run = Retakes.run station ~now ~retry_seconds retry (fun active ->
    Alcotest.(check bool) "the old handle stays invalid" false (current ended);
    let queued = require "missing queue entry" (ok (Retakes.commit active ~now queue)) in
    Alcotest.(check string) "the new attempt queued this copy" "queued"
      (Script.state_to_string queued.script.sc_state);
    Ok Retakes.Settled) in
  Alcotest.(check bool) "ask the clock to consider the queue" true (ok run);
  empty "nothing else to record" station (now ())

let superseded db =
  Eio_mock.Backend.run_full (fun env ->
    Eio.Time.with_timeout_exn env#clock 1. (fun () ->
      Eio.Switch.run (fun sw -> during_recording ~sw db)))

let during_settings_read db =
  let station, invitation = start db in
  let approve at = ignore (accepted (decide station invitation at)) in
  approve 110.;
  let clock = ref 111. and reads = ref 0 in
  let settings () =
    incr reads;
    clock := 112.;
    approve !clock;
    retry_seconds () in
  let first = only station !clock in
  let run = Retakes.run station ~now:(fun () -> !clock) ~retry_seconds:settings first
      (fun _ -> Ok (Retakes.Retry "before reapproval")) in
  Alcotest.(check bool) "nothing queued" false (ok run);
  Alcotest.(check int) "one settings read" 1 !reads;
  let fresh = only station !clock in
  refusal "the old failure did not delay the new approval" station fresh None;
  (* Repeating an approval without feedback keeps the original decision.
     Readiness is observable by claiming it again before the delay ends. *)
  Alcotest.(check bool) "the stored approval was not rewritten" true
    (first.version = fresh.version);
  let again = Retakes.run station ~now:(fun () -> !clock) ~retry_seconds:settings fresh
      (fun active ->
        let current = ok (Database.snapshot db (Retakes.current active)) in
        Alcotest.(check bool) "the retry owns the approved script" true current;
        Ok Retakes.Settled) in
  Alcotest.(check bool) "immediately recordable" true (ok again);
  Alcotest.(check int) "no delay needed after settling" 1 !reads

let before_reopen db =
  let station, invitation = start db in
  let _ = accepted (decide ~feedback:"keep this note" station invitation 110.) in
  retry station ~start:110. ~finish:120.;
  empty "the old scheduler is waiting" station 121.

let reopened db =
  let station = Retakes.create db in
  let copy = only station 121. in
  let review = require "approval disappeared with the scheduler" copy.version.review in
  Alcotest.(check (pair string (option string))) "the approval belongs to the script"
    ("editor", Some "keep this note") (review.by, review.feedback);
  refusal "the delay and its reason belong to the old process" station copy None

let returned db =
  let station, invitation = start db in
  let changes ?fits () =
    decide ?fits ~feedback:"shorten the introduction" ~decision:"revise" station invitation 110. in
  Radio_author_cases.failed "The script summary exceeds the reply limit"
    (changes ~fits:(Fun.const false) ());
  Alcotest.(check string) "no return notice escaped the rollback" invitation.id (Draft.latest db).id;
  let _ = accepted (changes ()) in
  let reply = next db in
  Draft.check_delivery db "one revision request" reply (Some (Draft.draft, 1));
  refused "stale_script" (decide station reply 111.);
  let replacement = write db (fun w ->
    let open Result.Syntax in
    let* kept = Script.revise w Draft.draft ~revision:1 (Draft.presenter ()) ~at:112. in
    Script.invite_the_editor w ~installation:Draft.installation kept ~at:113. ()) in
  let next_notice = Draft.latest db in
  Alcotest.(check string) "new invitation" replacement next_notice.id;
  refused "stale_script" (decide ~revision:2 station invitation 114.);
  refused "stale_script" (decide station next_notice 114.);
  empty "the old grant cannot approve a new copy" station 114.;
  let _ = accepted (decide ~revision:2 station next_notice 115.) in
  Alcotest.(check int) "only the replacement is due" 2 (only station 115.).version.revision
