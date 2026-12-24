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

let receipt transfer result expected () =
  let output = `Assoc ["revision", `Int 7] in
  let actual = Wire.worker_answer transfer ~result ~output in
  let field name = Yojson.Safe.Util.member name actual in
  Alcotest.(check (result status string)) "observed outcome"
    (Ok expected) (Wire.status_of_json (field "status"));
  Alcotest.(check bool) "payload or refusal" true
    (Yojson.Safe.equal (Result.fold ~ok:Fun.id ~error:Fun.id result) (field "result"));
  Alcotest.(check bool) "observation" true (Yojson.Safe.equal output (field "output"))

let receipts =
  let open Wire in
  let answer = Ok (`Assoc ["value", `Int 0]) in
  let refused = Error (`Assoc ["reason", `String "unavailable"]) in
  let case name transfer result expected =
    Alcotest.test_case name `Quick (receipt transfer result expected)
  in
  [ case "read" Not_attempted answer Package_confirmed
  ; case "refused" Not_attempted refused Package_failed_before_effect
  ; case "unacknowledged" Started refused Package_outcome_unknown
  ; case "prepared before sync" Started answer Package_outcome_unknown
  ; case "lost answer" Completed refused Package_outcome_unknown
  ; case "synced" Completed answer Package_confirmed ]

let () =
  Alcotest.run "lane_action_wire"
    [ "status", [ Alcotest.test_case "names" `Quick names_are_the_contract
                ; Alcotest.test_case "round trip" `Quick every_outcome_reads_back
                ; Alcotest.test_case "refusal" `Quick anything_else_is_refused ]
    ; "receipt", receipts ]
