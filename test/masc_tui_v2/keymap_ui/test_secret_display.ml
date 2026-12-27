(* The values every screen that shows JSON hides or shows the same way. *)

module Json = Yojson.Safe.Util
module Tree = Masc_tui_ui.Json_tree

let cases = Yojson.Safe.from_file "../../fixtures/secret-display.json"

let test_values () =
  Json.member "values" cases |> Json.to_list
  |> List.iter (fun case ->
         let text = Json.member "text" case |> Json.to_string in
         let secret = Json.member "secret" case |> Json.to_bool in
         Alcotest.(check bool) text secret (Tree.is_secret_value text);
         let rows = Tree.flatten (`Assoc [ "description", `String text ]) in
         match List.find_opt (fun (row : Tree.line) -> row.key = Some "description") rows with
         | None -> Alcotest.fail "missing description row"
         | Some row ->
           Alcotest.(check bool) "mask the value under an ordinary key" secret
             (Tree.equal_value_display Tree.Redacted_secret row.value))

let () =
  Alcotest.run "secret_display"
    [ ("shared cases", [ Alcotest.test_case "values" `Quick test_values ]) ]
