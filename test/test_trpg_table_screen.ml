(* masc.trpg_table's screen lays its lines out as fixtures/trpg_table/layout.json
   says. The page's own tests (addons/tests/trpg_table_screen.test.mjs) draw by
   that file, so the page counts the columns that the package counted. *)

let laid_out () =
  let kept = Yojson.Safe.from_file "fixtures/trpg_table/layout.json" in
  let text value = Yojson.Safe.pretty_to_string (Yojson.Safe.sort value) in
  Alcotest.(check string) "the layout" (text kept) (text (`Assoc (Trpg_table.Screen.layout ())))

let () = Alcotest.run "trpg_table_screen" [
    "layout", [ Alcotest.test_case "as the page's tests read it" `Quick laid_out ];
  ]
