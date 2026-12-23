(* masc.trpg_table's screen lays its lines out as fixtures/trpg_table/layout.json
   says, for the page to count the columns that the package counted. *)

(* Which letters are wide changes with the edition of Unicode, so another one
   needs the file written again. *)
let edition () = Alcotest.(check string) "the edition of Unicode of the file" "17.0.0" Uucp.unicode_version

let laid_out () =
  let kept = Yojson.Safe.from_file "fixtures/trpg_table/layout.json" in
  let text value = Yojson.Safe.pretty_to_string (Yojson.Safe.sort value) in
  Alcotest.(check string) "the layout" (text kept) (text (`Assoc (Trpg_table.Screen.layout ())))

let () = Alcotest.run "trpg_table_screen" [
    "layout", [
      Alcotest.test_case "by the same Unicode" `Quick edition;
      Alcotest.test_case "as the page's tests read it" `Quick laid_out;
    ];
  ]
