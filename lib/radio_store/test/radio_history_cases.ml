module Database = Radio_store.Database
module Db = Addon_database
module History = Radio_store.History

let ok = Radio_desk_fixture.ok

let check_ranges ~root ~label kind instructions =
  (* In EXPLAIN, OpenRead names a B-tree by root page (P2) and database
     number (P3). Main is zero. Query plan descriptions are free text. *)
  let count opened row =
    match ok (Db.text_at row 1) with
    | "Sort" | "SorterOpen" | "SorterSort" ->
      Alcotest.failf "%s allocated a temporary sort" label
    | "OpenRead" ->
      let page = ok (Db.number_at row 3) and database = ok (Db.number_at row 4) in
      if database = 0 && page = root then opened + 1 else opened
    | _ -> opened in
  let ranges = match kind with History.Words -> 2 | Voices | Spots -> 1 in
  Alcotest.(check int) (label ^ " ordered index ranges") ranges
    (List.fold_left count 0 instructions)

let scripts db =
  let root = ok (Database.rows db
    "SELECT rootpage FROM main.sqlite_schema WHERE type='index' AND tbl_name='segments' \
     AND name='idx_segments_channel_kind_started'" [] (fun row -> Db.number_at row 0)) |> Db.only |> ok in
  let rows = {|
    INSERT INTO segments(id, channel, kind, status, text, duration, created_at, started_at) VALUES
      ('b','main','spot', 'finished','second',1,0,20),
      ('a','main','voice','finished','first', 1,0,20),
      ('d','main','spot', 'finished','fourth',1,0,20),
      ('c','main','voice','finished','third', 1,0,20),
      ('e','main','voice','finished','older', 1,0,10),
      ('f','main','spot', 'finished','older', 1,0,10),
      ('g','main','spot', 'finished','   ',   1,0,25),
      ('h','main','voice','queued',  'next',  1,0,NULL),
      ('i','side','voice','finished','other', 1,0,30),
      ('j','main','track','finished','song',  1,0,35)
  |} in
  ignore (Radio_desk_fixture.write db (fun writer -> Database.change writer rows []) : int);
  let channel = "main" and most = 2 in
  let page label kind cursor expected =
    let seen = ok (History.scripts db ~channel ~kind ~cursor ~most) in
    let ids = List.map (fun (item : History.script) -> item.spoken.piece.pc_id) seen in
    Alcotest.(check (list string)) label expected ids;
    check_ranges ~root ~label kind
      (ok (History.For_testing.script_plan db ~channel ~kind ~cursor ~most)) in
  let pages name kind latest tied earlier =
    page (name ^ " first page") kind History.Latest latest;
    page (name ^ " after c") kind (History.Before_piece (20., "c")) tied;
    page (name ^ " before the tie") kind (History.Before 20.) earlier in
  pages "all" History.Words [ "d"; "c" ] [ "b"; "a" ] [ "f"; "e" ];
  pages "voices" History.Voices [ "c"; "a" ] [ "a"; "e" ] [ "e" ];
  pages "spots" History.Spots [ "d"; "b" ] [ "b"; "f" ] [ "f" ]
