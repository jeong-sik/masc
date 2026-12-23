(* The cases every screen that shows JSON answers the same way. *)

module Json_tree = Masc_tui_ui.Json_tree
module Json = Yojson.Safe.Util

let cases = Yojson.Safe.from_file "../../fixtures/secret-display.json"

let check_cases ~list ~text is_secret () =
  Json.member list cases |> Json.to_list
  |> List.iter (fun case ->
         let text = Json.member text case |> Json.to_string in
         Alcotest.(check bool) text
           (Json.member "secret" case |> Json.to_bool)
           (is_secret text))

let () =
  Alcotest.run "secret_display"
    [
      ( "shared cases",
        [
          Alcotest.test_case "keys" `Quick
            (check_cases ~list:"keys" ~text:"key" Json_tree.is_secret_key);
          Alcotest.test_case "values" `Quick
            (check_cases ~list:"values" ~text:"text" Json_tree.is_secret_value);
        ] );
    ]
