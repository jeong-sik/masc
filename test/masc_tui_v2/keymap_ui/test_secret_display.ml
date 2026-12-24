(* The values every screen that shows JSON hides or shows the same way. *)

module Json = Yojson.Safe.Util

let cases = Yojson.Safe.from_file "../../fixtures/secret-display.json"

let test_values () =
  Json.member "values" cases |> Json.to_list
  |> List.iter (fun case ->
         let text = Json.member "text" case |> Json.to_string in
         Alcotest.(check bool) text
           (Json.member "secret" case |> Json.to_bool)
           (Masc_tui_ui.Json_tree.is_secret_value text))

let () =
  Alcotest.run "secret_display"
    [ ("shared cases", [ Alcotest.test_case "values" `Quick test_values ]) ]
