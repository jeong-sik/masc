(* A link gives the first page. A text search gives the second, including
   a video that only enters the catalogue once it has won a place. *)
module Find = Radio_search.Find
module Services = Radio_search.Services
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks
open Radio_desk_fixture

let station : Find.station =
  let settings = Radio_assignment_cases.settings "Next" in
  { country = "KR"; automatic_first = false;
    access = Radio_store.Recordings.access settings ~current:true;
    ready = (fun _ -> false); rests = (fun _ _ -> false) }

let by = Some "rin"
let pages = [ "https://music.apple.com/kr/song/1220001001"; "forest" ]

(* Only service replies are supplied here. Page selection, registration
   and subsequent reads all use the station's actual database. *)
let services ?(on_response = Fun.id) () =
  let send (request : Services.request) =
    let body = match Uri.path (Uri.of_string request.url) with
      | "/lookup" ->
        {|{"results":[{"trackId":1220001001,"artistName":"Example A","trackName":"Harbor","trackTimeMillis":217000}]}|}
      | "/search" ->
        {|{"results":[{"trackId":1220001002,"artistName":"Example B","trackName":"Forest","trackTimeMillis":194000}]}|}
      | path -> Alcotest.failf "unexpected request to %s" path in
    on_response ();
    Ok { Services.status = 200; body } in
  let video _ ~seconds:_ =
    Ok {|{"id":"otherShow01","title":"Forest","channel":"Example C","duration":183,"artist":"Example C","track":"Forest"}|} in
  Services.create ~send ~yt_dlp:(Some video) ~now:(fun () -> 100.)
    ~apple:(fun () -> None) ~spotify:(fun () -> None)

let check_empty db = Alcotest.(check int) "no partial catalogue" 0 (ok (Tracks.count db))

let change db sql =
  let (_ : int) = write db (fun writer -> Database.change writer sql []) in
  ()

let words () =
  let module Search = Radio_store.Search in
  let rules = "rank_timeout_seconds=30\nrank_line_bytes=65536\nminimum_ascii_length=1\nwhole_ascii_through=4\n" in
  let valid lines = Result.is_ok (Search.validate_matching lines) in
  let empty = "ignore_with_other_terms=[]" in
  Alcotest.(check bool) "no ignored words" true (valid (rules ^ empty));
  Alcotest.(check bool) "a folded word" true (valid (rules ^ "ignore_with_other_terms=[\"공연\"]"));
  List.iter (fun bad ->
    Alcotest.(check bool) bad false (valid (rules ^ bad)))
    [ ""; "ignore_with_other_terms=true"; "ignore_with_other_terms=[\"Live\"]";
      "ignore_with_other_terms=[\"two words\"]"; empty ^ "\nother=1" ];
  List.iter (fun bad ->
    Alcotest.(check bool) bad false (valid (bad ^ "\n" ^ empty)))
    [ "minimum_ascii_length=true\nwhole_ascii_through=2\nrank_timeout_seconds=1\nrank_line_bytes=100";
      "minimum_ascii_length=1\nwhole_ascii_through= -1\nrank_timeout_seconds=1\nrank_line_bytes=100";
      "minimum_ascii_length=1\nwhole_ascii_through=3\nrank_timeout_seconds=0\nrank_line_bytes=100" ];
  let labels = [ "Pokémon"; "Poke\u{301}mon"; "Señor"; "Mötley Crüe"; "Søren"; "Mon"; "BTS(방탄소년단)";
                 "❤️IU(아이유)"; "ที่BTS"; "X\u{301}IU" ] in
  let expect term positions =
    Alcotest.(check (list int)) term positions (Search.positions ~query:term labels) in
  expect "mon" [5];
  expect "mon missing" [5];
  List.iter (fun term -> expect term []) [ "pok"; "se"; "or"; "cr"; "ren" ];
  expect "BTS" [6; 8];
  expect "IU" [7];
  expect "!!!" [0; 1; 2; 3; 4; 5; 6; 7; 8; 9]

let rollback db = Eio_mock.Backend.run_full (fun _ ->
  let search now =
    Find.songs db (services ()) ~by ~now ~station:(fun () -> Ok station) Find.All ~most:3 pages in
  (* The diagnostic only fires if both pages already wrote their first rows. *)
  change db {|
    CREATE TEMP TRIGGER stop_video BEFORE INSERT ON tracks
    WHEN NEW.id='otherShow01'
      AND (SELECT count(*) FROM tracks WHERE id IN ('apple:1220001001','apple:1220001002'))=2
    BEGIN SELECT RAISE(ABORT, 'video registration refused'); END|};
  (match search (fun () -> 101.) with
   | Ok _ -> Alcotest.fail "the second registration must fail"
   | Error reason -> Alcotest.(check string) "second registration" "video registration refused" reason);
  check_empty db;
  change db "DROP TRIGGER stop_video";
  let ticks = ref 0 in
  let now () = incr ticks; 101. +. float_of_int !ticks in
  let results = ok (search now) in
  Alcotest.(check int) "one timestamp for both registrations" 1 !ticks;
  let ids (page : Find.found) =
    List.map (fun (row : Tracks.kept) -> Track.to_string row.id) page.songs |> List.sort String.compare in
  Alcotest.(check (list (list string))) "retry returns both pages"
    [ [ "apple:1220001001" ]; [ "apple:1220001002"; "otherShow01" ] ] (List.map ids results);
  let rows = ok (Tracks.recent db ~most:5 ~without:[] ()) in
  Alcotest.(check int) "one row per recording" 3 (List.length rows);
  List.iter (fun (row : Tracks.kept) ->
    Alcotest.(check (option string)) "original caller" by row.added_by;
    Alcotest.(check (float 0.)) "writer's timestamp" 102. row.added_at) rows)

let market db = Eio_mock.Backend.run_full (fun _ ->
  (* Another writer can commit a change while the services are still answering. *)
  let on_response () = write db (fun writer -> Database.set_meta writer "country" "JP") in
  let batch = ok (Find.collect db (services ~on_response ()) ~by station Find.All ~most:3 pages) in
  check_empty db;
  let authorize reading ~by:_ ~at:_ =
    let country = ok (Database.meta reading "country") |> require "committed country" in
    Ok { station with country } in
  refused "station_changed" (Find.publish batch ~now:(fun () -> 110.) ~authorize);
  check_empty db)

let handover db = Eio_mock.Backend.run_full (fun _ ->
  let batch = ok (Find.collect db (services ()) ~by station Find.All ~most:3 pages) in
  check_empty db;
  let clock = ref 119. in
  let held, acquired = Eio.Promise.create () in
  let waiting, started = Eio.Promise.create () in
  let replace () = write db (fun writer ->
    Eio.Promise.resolve acquired ();
    Eio.Promise.await waiting;
    clock := 120.;
    Database.set_meta writer "presenter" "sangsu") in
  let publish () =
    Eio.Promise.await held;
    let authorize reading ~by:caller ~at =
      Alcotest.(check (option string)) "the request still belongs to rin" by caller;
      Alcotest.(check (float 0.)) "time after acquiring the writer" 120. at;
      let presenter = ok (Database.meta reading "presenter") in
      Alcotest.(check (option string)) "new presenter committed" (Some "sangsu") presenter;
      if presenter = caller then Ok station
      else Command.refused "not_presenter" "The show changed during the search" in
    Eio.Promise.resolve started ();
    refused "not_presenter" (Find.publish batch ~now:(fun () -> !clock) ~authorize) in
  Eio.Fiber.both replace publish;
  check_empty db)
