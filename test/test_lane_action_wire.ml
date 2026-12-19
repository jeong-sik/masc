(* The three outcome names are the wire contract between the host and every
   add-on worker, Python ones included, so they are spelled out here. *)

module Wire = Lane_action_wire

let status = Alcotest.testable
    (fun ppf s -> Format.pp_print_string ppf (Wire.status_name s)) ( = )

let names_are_the_contract () =
  Alcotest.(check (list string)) "names"
    ["confirmed"; "failed_before_effect"; "outcome_unknown"]
    (List.map Wire.status_name Wire.all_of_package_status)

let every_outcome_reads_back () =
  List.iter (fun s ->
      Alcotest.(check (result status string)) (Wire.status_name s)
        (Ok s) (Wire.status_of_json (Wire.status_json s)))
    Wire.all_of_package_status

let anything_else_is_refused () =
  List.iter (fun json ->
      Alcotest.(check bool) (Yojson.Safe.to_string json) true
        (Result.is_error (Wire.status_of_json json)))
    [`String "succeeded"; `String "Confirmed"; `String ""; `Null; `Bool true;
     `Assoc ["status", `String "confirmed"]]

let () =
  Alcotest.run "lane_action_wire"
    [ "status", [ Alcotest.test_case "names" `Quick names_are_the_contract
                ; Alcotest.test_case "round trip" `Quick every_outcome_reads_back
                ; Alcotest.test_case "refusal" `Quick anything_else_is_refused ] ]
