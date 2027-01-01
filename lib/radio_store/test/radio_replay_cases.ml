module Archive = Radio_web.Replay
module Cases = Radio_aircheck_cases
module Db = Addon_database
module Json = Yojson.Safe.Util
module Notes = Radio_store.Notes
module Picture = Radio_picture_cases
module Reply = Radio_web.Reply
module Server = Radio_web.Server

let ok = Radio_desk_fixture.ok

let exchange ~state db =
  let programme = Cases.id 40 in
  let change sql = Radio_card_cases.change db sql [] in
  List.iter (fun n ->
    Cases.line db programme n;
    let speaker = if n = 7 then "substitute" else if n mod 2 = 0 then "guest-internal" else Cases.host in
    let thread = if n = 4 then "other" else "private-thread" in
    Radio_card_cases.change db
      "UPDATE segments SET thread_id=?,speaker=?,is_panel=?,speaker_name='Same display name' WHERE id=?"
      [ Db.text thread; Db.text speaker; Db.number (1 - n mod 2); Db.text (Cases.id n) ])
    [ 1; 2; 3; 4; 5; 6; 7 ];
  let config () = Cases.station and now () = 300. in
  let path = [ "replays"; programme ] in
  Eio_main.run (fun env -> Eio.Switch.run (fun connection ->
    ok (Archive.with_archive ~state ~config ~now ~mono:env#mono_clock ~warn:(fun why -> Alcotest.fail why) ~notes:None
        (fun archive ->
          let exchanges () =
            match Archive.page archive path with
            | Server.Shown read ->
              let reply = read { Server.path; query = (fun _ -> None); client = "listener"; range = None; connection } in
              Alcotest.(check int) "available" 200 reply.status;
              (match reply.body with
               | Reply.Whole bytes ->
                 let rows = Yojson.Safe.from_string bytes |> Json.member "items" |> Json.to_list in
                 List.filter_map (fun row ->
                   List.iter (fun key ->
                     Alcotest.(check bool) "private identifiers stay private" false
                       (List.mem_assoc key (Json.to_assoc row))) ["thread_id"; "speaker_id"; "start_seq"];
                   if Json.member "starts_exchange" row |> Json.to_bool
                   then Some (Json.member "id" row |> Json.to_string) else None) rows
               | Pieces _ | Stream _ -> Alcotest.fail "expected JSON")
            | Nothing | Followed _ | Changed _ -> Alcotest.fail "expected a replay" in
          Alcotest.(check (list string)) "same host and thread" [Cases.id 1] (exchanges ());
          change "UPDATE segments SET text=NULL WHERE start_seq=3";
          Alcotest.(check (list string)) "withdrawn turn" [] (exchanges ());
          change "UPDATE segments SET thread_id='private-thread' WHERE start_seq=4";
          change "UPDATE segments SET text=NULL WHERE start_seq=2";
          Alcotest.(check (list string)) "missing intervening starts" [] (exchanges ());
          Ok ()))))

let withdraw ~state ~change_file db = Radio_card_cases.with_notes state (fun shelf ->
  let programme = Cases.id 4 and song = Cases.id 2 in
  let change = Radio_card_cases.change db in
  Cases.line db programme 1;
  change "INSERT INTO tracks(id,source,artist,title,seconds,added_at) \
          VALUES(?,'youtube','Guest','Opening',120,0)" [ Db.text Picture.video ];
  change "INSERT INTO segments(id,kind,status,track_id,duration,programme_key,created_at,started_at,start_seq) \
          VALUES(?,'track','finished',?,1,?,100,102,2)"
    [ Db.text song; Db.text Picture.video; Db.text programme ];
  change "INSERT INTO track_air_credits(segment_id,artist,title) VALUES (?,'Guest','Opening')" [ Db.text song ];
  Cases.line db programme 3;
  let picture = Picture.image Picture.url Picture.png in
  ok (Notes.keep ~picture shelf Picture.address (`String picture.key) ~at:10.);
  let at = ref 300. in
  let config () = Cases.station and now () = !at in
  let path = [ "replays"; programme ] in
  Eio_main.run (fun env -> Eio.Switch.run (fun connection ->
    let get warn =
      ok (Archive.with_archive ~state ~config ~now ~mono:env#mono_clock ~warn ~notes:(Some shelf)
        (fun archive ->
          match Archive.page archive path with
          | Server.Shown read ->
            Ok (read { Server.path; query = (fun _ -> None); client = "listener"; range = None; connection })
          | Nothing | Followed _ | Changed _ -> Alcotest.fail "expected a replay page")) in
    let items (response : Reply.t) =
      Alcotest.(check int) "the programme remains available" 200 response.status;
      match response.body with
      | Reply.Whole bytes -> Yojson.Safe.from_string bytes |> Json.member "items" |> Json.to_list
      | Pieces _ | Stream _ -> Alcotest.fail "expected a JSON transcript" in
    let check_order expected rows =
      Alcotest.(check (list string)) "only current speech and song markers" expected
        (List.map (fun item -> Json.member "id" item |> Json.to_string) rows) in
    let original = items (get (fun reason -> Alcotest.fail reason)) in
    check_order [Cases.id 1; song; Cases.id 3] original;
    (* An invalid picture is optional. The existing warning runs between
       the cover read and the station's response, outside both snapshots. *)
    change_file (Filename.concat state "song-notes.sqlite3")
      "UPDATE answers SET body=json_quote('wrong recording')";
    let during_cover update =
      let observed = ref false in
      let reply = get (fun warning ->
        Alcotest.(check string) "only the cover failed" "The cover does not belong to this video" warning;
        observed := true;
        update ()) in
      Alcotest.(check bool) "the change occurred during this request" true !observed;
      reply in
    let retract n = change "UPDATE segments SET text=NULL WHERE id=?" [ Db.text (Cases.id n) ] in
    check_order [song; Cases.id 3] (items (during_cover (fun () -> retract 1)));
    let expired = during_cover (fun () -> at := 8. *. 86400.) in
    Alcotest.(check int) "the last voice expired during lookup" 404 expired.status;
    at := 300.;
    let missing = during_cover (fun () -> retract 3) in
    Alcotest.(check int) "a song alone does not make a replay" 404 missing.status)))
