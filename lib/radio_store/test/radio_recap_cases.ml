module Db = Addon_database
module Panel = Radio_store.Panel
module Recap = Radio_store.Recap
module Json = Yojson.Safe.Util

open Radio_desk_fixture

let change = Radio_break_cases.change
let channel = "main"

(* Seed the station's recordings. Invitations and their decisions go through
   the same writes as a presenter and a guest. *)
let voice db ~thread ~panel id at =
  change db
    "INSERT INTO segments(id,kind,status,speaker,is_panel,thread_id,text,audio_file, \
                          duration,programme_key,created_at) \
     VALUES (?1,'voice','queued',?2,?3,?4,?1,'recording',1,'show',?5)"
    [ Db.text id; Db.text (if panel then "guest" else "host"); Db.number (Bool.to_int panel);
      Db.text thread; Db.real at ]

let air db id order at =
  change db
    "UPDATE segments SET status='finished', started_at=?1, ends_at=?1+1, start_seq=?2 WHERE id=?3"
    [ Db.real at; Db.number order; Db.text id ]

let ask db ~thread id order at =
  voice db ~thread ~panel:false id at;
  let kept = write db (fun w ->
    Panel.ask w ~question:id ~guest:"guest" ~prompt:"Your turn" ~review:false ~at) in
  air db id order at;
  kept.ask.ak_id

let decide db id decision at =
  Alcotest.(check bool) "the open invitation accepts its decision" true
    (write db (fun w -> Panel.decide w id decision ~at))

let answer db ~thread id reply at =
  voice db ~thread ~panel:true reply at;
  decide db id (Panel.Answers { reply; callout = None; shared = false }) at

let read db ~first ~past ~programme scope =
  ok (Recap.read db ~channel ~first ~past ~programme ~scope)

let count tally field expected =
  Alcotest.(check int) field expected (Recap.json tally |> Json.member field |> Json.to_int)

let latest tally expected =
  let answer = Option.map (fun pair -> Recap.exchange pair |> Json.member "answer" |> Json.to_string)
      (Recap.latest tally) in
  Alcotest.(check (option string)) "latest answer available to the presenter" expected answer;
  let shown = Recap.json tally |> Json.member "last_exchange" in
  Alcotest.(check (option string)) "latest answer on the wire" expected
    (if shown = `Null then None else Some (shown |> Json.member "answer" |> Json.to_string))

let airtime db =
  let thread = "morning" in
  let id = ask db ~thread "question" 1 198. in
  answer db ~thread id "unheard" 199.;
  let before () = read db ~first:100 ~past:200 ~programme:(Some "show") Recap.Handover in
  let after programme = read db ~first:200 ~past:300 ~programme Recap.Handover in
  let waiting = before () in
  count waiting "answers_queued" 1;
  count waiting "answers_started" 0;
  latest waiting None;
  air db "unheard" 2 200.;
  count (before ()) "answers_started" 0;
  let heard = after (Some "show") in
  count heard "questions_started" 1;
  count heard "answers_started" 1;
  latest heard (Some "unheard");
  Alcotest.(check bool) "no carry between unnamed slots" true (Recap.json (after None) = `Null);
  change db "UPDATE segments SET status='skipped' WHERE id='unheard'" [];
  let cut = after (Some "show") in
  count cut "answers_started" 1;
  count cut "answers_interrupted" 1;
  latest cut None;
  change db "UPDATE segments SET programme_key='other' WHERE id='unheard'" [];
  Alcotest.(check bool) "no cross-programme reply" true (Recap.json (after (Some "show")) = `Null)

let decisions db =
  let decline = ask db ~thread:"first" "a" 1 190. in
  let expire = ask db ~thread:"second" "b" 2 192. in
  decide db decline (Panel.Declines "busy") 200.;
  decide db expire Panel.Runs_out 300.;
  let at first = read db ~first ~past:(first + 100) ~programme:(Some "show") Recap.Handover in
  let earlier = at 200 and later = at 300 in
  count earlier "questions_started" 1;
  count earlier "declined" 1;
  count earlier "expired" 0;
  count later "questions_started" 1;
  count later "declined" 0;
  count later "expired" 1

let restart db =
  let exchange ~thread name seq at =
    let id = ask db ~thread (name ^ "-question") seq at in
    answer db ~thread id name (at +. 1.);
    air db name (seq + 1) (at +. 2.) in
  let view = read db ~first:100 ~past:200 ~programme:(Some "show") in
  let live () = view (Recap.Live 199.) in
  exchange ~thread:"old" "before" 1 160.;
  latest (live ()) (Some "before");
  write db (fun w -> Radio_store.Talk.close w ~channel);
  exchange ~thread:"old" "late" 3 170.;
  count (live ()) "answers_started" 2;
  latest (live ()) None;
  latest (view Recap.Handover) (Some "late");
  (* The clock moved back. The newer playout belongs to a fresh thread. *)
  exchange ~thread:"new" "fresh" 5 150.;
  let resumed = live () in
  count resumed "answers_started" 3;
  latest resumed (Some "fresh");
  change db
    "INSERT INTO channel_closures(channel,closed_at,segment_id) VALUES ('main',180,'fresh')" [];
  latest (view (Recap.Live 179.)) (Some "fresh");
  latest (view (Recap.Live 180.)) None;
  latest (view Recap.Handover) (Some "fresh")
