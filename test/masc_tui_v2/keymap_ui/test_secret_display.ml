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
         let rows = Tree.flatten ~redact_secrets:true (`Assoc [ "note", `String text ]) in
         match List.find_opt (fun (row : Tree.line) -> String.equal row.path "$.note") rows with
         | None -> Alcotest.fail "Missing note in JSON tree"
         | Some row ->
           let expected = if secret then Tree.Redacted_secret else Tree.String_val text in
           Alcotest.(check bool) text true (Tree.equal_value_display expected row.value);
           if secret then
             Alcotest.(check string) "masked copy" "[REDACTED]"
               (snd (Tree.copy_payload_of_line row)))

let () =
  Alcotest.run "secret_display"
    [ ("shared cases", [ Alcotest.test_case "values" `Quick test_values ]) ]
