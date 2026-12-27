(* The newsroom shares the sender's transaction. The external desks supply
   decisions, but the channel, alert, deferral and retirement are real. *)
module Config = Radio_station.Config
module Database = Radio_store.Database
module Desk = Radio_newsroom.Desk
module Editors = Radio_store.Editors
module Laws = Radio_calls_laws
module Line = Radio_calls.Line
module Recipients = Radio_store.Recipients
module Signal = Radio_store.Signal
module Story = Radio_store.Story

open Result.Syntax

let ok = function Ok value -> value | Error why -> Alcotest.fail why
let at = 120.
let outputs = [ Signal.cue ]
let config = ok (Config.of_toml {|
station = { timezone = "UTC" }
[[channels]]
id = "main"
name = "Main"
default_host = "rin"
[[channels]]
id = "quiet"
name = "Quiet"
enabled = false
|})

let desk ?(current = false) ?(wired = outputs) db ~warn =
  let unexpected () = Alcotest.fail "the sender already has the lineup" in
  let untouched _ _ = Alcotest.fail "a reservation cannot withdraw a story" in
  Desk.create ~settings:"news-feeds.json"
    { records = db; config = unexpected; current = (fun () -> current);
      outputs = (fun () -> wired); cancel = untouched; withdraw = untouched;
      wake = (fun () -> Alcotest.fail "no replacement was posted"); now = (fun () -> at); warn }

let read db id =
  ok (Option.to_result (ok (Signal.find db id)) ~none:"alert disappeared")

let post db ~key payload =
  let posted = ok (Database.transaction db (fun writer ->
    Radio_store.Signals.post writer ~binding:Signal.cue Signal.Laws.Newsroom_brief payload
      ~key ~returns:(fun _ -> None) ~at ())) in
  read db posted.id

let unexpected_owner _ _ _ ~outputs:_ ~current:_ = Alcotest.fail "consulted the wrong desk"
let unexpected_warning why = Alcotest.fail why

let instruction = Alcotest.testable
    (fun fmt action -> Format.pp_print_string fmt (match action with
      | Laws.Send -> "send" | Keep_waiting -> "wait" | Omit_story -> "omit story")) ( = )

let decisions db payload route =
  let newsroom = desk db ~warn:unexpected_warning in
  let check key decision =
    let alert = post db ~key (("channel", `String "main") :: payload) in
    let calls = ref 0 in
    let inspect reader (ctx : Radio_store.Clock.context) (known : Signal.kept) ~outputs:wires ~current =
      incr calls;
      Alcotest.(check bool) "same connection" true (reader == db);
      Alcotest.(check string) "channel" "main" ctx.place.channel.id;
      Alcotest.(check (option string)) "presenter" (Some "rin") ctx.place.presenter;
      Alcotest.(check (float 0.)) "reservation time" at ctx.at;
      Alcotest.(check (list string)) "outputs" outputs wires;
      Alcotest.(check bool) "settings not current" false current;
      Alcotest.(check string) "same alert" alert.id known.id;
      Ok decision in
    (* The copy in the queue predates the current payload. Only the stored
       alert can tell the sender which of the two desks to consult. *)
    let seen = { alert with payload = [] } in
    let reserve = Desk.reserve newsroom ~config ~desks:(route inspect) ~heartbeat:None in
    let review = ok (Database.transaction db (fun writer -> reserve writer seen ~at)) in
    review.publish ();
    Alcotest.(check int) "one decision" 1 !calls;
    let saved = read db alert.id in
    let action, stopped, deferred = match decision with
      | Recipients.Deliver -> Laws.Send, None, false
      | Wait -> Laws.Keep_waiting, None, true
      | Retire -> Laws.Keep_waiting, Some Signal.superseded, false in
    Alcotest.check instruction "permission to send" action review.action;
    Alcotest.(check (option string)) "retirement" stopped saved.stopped;
    Alcotest.(check bool) "deferred" deferred (saved.next_attempt_at > at) in
  check "deliver" Recipients.Deliver;
  check "wait" Recipients.Wait;
  check "retire" Recipients.Retire

let calendar db =
  decisions db [ "source", `String "editorial"; "reason", `String "calendar_review" ]
    (fun calendar -> { Desk.calendar; music = unexpected_owner })

let music db =
  decisions db [ "source", `String "music" ]
    (fun music -> { Desk.calendar = unexpected_owner; music })

let no_desks = { Desk.calendar = unexpected_owner; music = unexpected_owner }

(* An assignment is checked again at reservation. Keep the same queued copy
   across the change so only the live story or broadcast day can retire it. *)
let recheck db ~config ~wired ~change =
  let alert = match ok (Radio_store.Signals.due db ~busy:[] ~early:false ~most:2 ~now:at) with
    | [ alert ] -> alert
    | [] | _ :: _ :: _ -> Alcotest.fail "expected a single newsroom notice" in
  let newsroom = desk ~current:true ~wired db ~warn:unexpected_warning in
  let inspect heartbeat =
    let reserve = Desk.reserve newsroom ~config ~desks:no_desks ~heartbeat in
    let review = ok (Database.transaction db (fun writer -> reserve writer alert ~at)) in
    review.publish ();
    review.action in
  Alcotest.check instruction "current assignment" Laws.Send (inspect None);
  let heartbeat = change () in
  Alcotest.check instruction "assignment has ended" Laws.Keep_waiting (inspect heartbeat);
  Alcotest.(check (option string)) "retired in the store" (Some Signal.superseded) (read db alert.id).stopped

let submission db =
  let channel = List.find_opt (fun (ch : Config.channel) -> ch.id = "main") config.channels
    |> Option.to_result ~none:"no main channel" |> ok in
  let story, _ = ok (Database.transaction db (fun writer ->
    let* ctx = Radio_store.Clock.inspect (Database.reading writer) config channel ~at in
    Radio_store.News_alerts.add writer ctx ~outputs ~kind:Story.Laws.Bulletin ~actor:None
      ~title:"Notice" ~body:"A message for the host" ~priority:1 ~at ())) in
  recheck db ~config ~wired:outputs ~change:(fun () ->
    let changed = ok (Database.transaction db (fun writer ->
      Story.decide writer story.id Story.Laws.Dismissed ~by:"rin" ~at ())) in
    Alcotest.(check bool) "dismissed" true changed;
    None)

let planning db =
  let config = ok (Config.of_toml {|
station = { timezone = "UTC" }
participants = { newsroom = ["editor"] }
[[channels]]
id = "main"
name = "Main"
brief_editor = "editor"
shows = [ { start_hour = 0, end_hour = 1, title = "Morning", host = "rin" } ]
|}) in
  let wired = [ ok (Radio_station.Text.port "desk" "editor") ] in
  ok (Database.transaction db (fun writer ->
    Editors.request writer config Editors.Day_plans ~outputs:wired ~current:true ~at ~heartbeat:None));
  (* The clock can move back after tomorrow's broadcast has begun. *)
  let _, next = Radio_station.Schedule.broadcast_day config.zone (Radio_store.Instant.second at) in
  recheck db ~config ~wired ~change:(fun () -> Some (float_of_int next))

let disabled db =
  let alert = post db ~key:"disabled" [ "source", `String "music"; "channel", `String "quiet" ] in
  let reserve = Desk.reserve (desk db ~warn:unexpected_warning) ~config ~desks:no_desks ~heartbeat:None in
  let review = ok (Database.transaction db (fun writer -> reserve writer alert ~at)) in
  review.publish ();
  Alcotest.check instruction "no send" Laws.Keep_waiting review.action;
  Alcotest.(check (option string)) "stopped" (Some Signal.superseded) (read db alert.id).stopped

let publication db =
  let alert = post db ~key:"damaged" [ "source", `String "unknown" ] in
  let warned = ref 0 in
  let newsroom = desk db ~warn:(fun _ -> incr warned) in
  let reserve = Desk.reserve newsroom ~config ~desks:no_desks ~heartbeat:None in
  let attempt ~rollback =
    let check writer known ~at =
      let* review = reserve writer known ~at in
      Alcotest.(check bool) "deferred inside transaction" true ((read db alert.id).next_attempt_at > at);
      Alcotest.(check int) "not published yet" 0 !warned;
      if rollback then Error "reservation refused" else Ok review in
    Eio_mock.Backend.run_full (fun env ->
      let line = { Line.workspace = ""; port = 0; installation = "radio" } in
      let stop, _ = Eio.Promise.create () in
      Line.inspected env#clock db line ~now:(fun () -> at) ~check ~stop
        ~connections:(fun () -> Alcotest.fail "a damaged notice cannot be sent") alert) in
  Alcotest.(check bool) "rollback reached" true (attempt ~rollback:true = Error "reservation refused");
  Alcotest.(check int) "no warning after rollback" 0 !warned;
  Alcotest.(check (float 0.)) "still due" at (read db alert.id).next_attempt_at;
  Alcotest.(check bool) "committed without sending" true (ok (attempt ~rollback:false) = Line.Not_now);
  Alcotest.(check bool) "deferral persisted" true ((read db alert.id).next_attempt_at > at);
  Alcotest.(check int) "warned only on commit" 1 !warned
