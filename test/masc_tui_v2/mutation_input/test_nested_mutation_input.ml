module T = Input_fixture_graphql_t
module Request = Input_fixture_graphql_mutation

let body mode device =
  Request.post_body ~id:"outer" ~sent:{ T.id = "attempt"; mode; targets = ["ana"; "min"] }
    ~device
  |> Yojson.Safe.Util.member "variables" |> Yojson.Safe.Util.member "input"

let test_publish () =
  let open Yojson.Safe.Util in
  let input = body T.First (Some { T.client_tag = Some "tty" }) in
  let send = member "submission" input in
  Alcotest.(check string) "outer id" "outer" (member "id" input |> to_string);
  Alcotest.(check string) "nested id" "attempt" (member "id" send |> to_string);
  Alcotest.(check string) "publish" "PUBLISH" (member "mode" send |> to_string);
  Alcotest.(check (list string)) "recipients" ["ana"; "min"]
    (member "targets" send |> to_list |> List.map to_string);
  Alcotest.(check string) "nested wire name" "tty"
    (member "device" input |> member "clientTag" |> to_string)

let test_recover () =
  let open Yojson.Safe.Util in
  let input = body T.Check None in
  Alcotest.(check string) "lookup" "RECOVER"
    (member "submission" input |> member "mode" |> to_string);
  Alcotest.(check bool) "absent record omitted" false (List.mem_assoc "device" (to_assoc input));
  let client = body T.Check (Some { T.client_tag = None }) |> member "device" |> to_assoc in
  Alcotest.(check bool) "absent nested field omitted" false (List.mem_assoc "clientTag" client)

let () =
  Alcotest.run "Nested mutation inputs"
    [ "request", [
        Alcotest.test_case "separate labels and wire values" `Quick test_publish;
        Alcotest.test_case "recovery without optional fields" `Quick test_recover;
      ] ]
