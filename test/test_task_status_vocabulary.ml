(** Task statuses advertised to callers survive the runtime JSON boundary. *)

open Alcotest
module D = Masc_domain

let advertised_statuses name schemas =
  match List.find_opt (fun (s : D.tool_schema) -> String.equal s.name name) schemas with
  | None -> failf "%s is missing from its tool registry" name
  | Some schema ->
    let open Yojson.Safe.Util in
    schema.input_schema
    |> member "properties" |> member "status" |> member "enum"
    |> to_list |> List.map to_string |> List.sort String.compare
;;

let task_fields status =
  let timestamp = "2026-10-04T00:00:00Z" in
  [ "status", `String status
  ; "assignee", `String "keeper"
  ; "claimed_at", `String timestamp
  ; "started_at", `String timestamp
  ; "submitted_at", `String timestamp
  ; "verification_id", `String "verification-1"
  ; "completed_at", `String timestamp
  ; "cancelled_by", `String "keeper"
  ; "cancelled_at", `String timestamp
  ]
;;

let test_advertised_statuses_roundtrip () =
  let statuses = List.sort String.compare D.valid_task_status_strings in
  List.iter
    (fun (name, schemas) ->
      check (list string) (name ^ " offers every status") statuses
        (advertised_statuses name schemas))
    [ "masc_tasks", Masc.Config.raw_all_tool_schemas
    ; "keeper_tasks_list", Tool_shard_types.taskboard_tools
    ];
  List.iter
    (fun status ->
      match D.task_status_of_yojson (`Assoc (task_fields status)) with
      | Ok parsed ->
        check string "fleet reports the advertised status" status
          (Masc.Workspace.task_status_label parsed);
        let row = D.task_status_to_yojson parsed in
        check string "stored status can be used as a filter" status
          Yojson.Safe.Util.(row |> member "status" |> to_string);
        (match D.task_status_of_yojson row with
         | Ok reparsed ->
           check (testable D.pp_task_status ( = )) "status payload roundtrip"
             parsed reparsed
         | Error message -> failf "serialized %S was rejected: %s" status message)
      | Error message ->
        failf "advertised status %S was rejected: %s" status message)
    statuses
;;

let test_unknown_status_is_rejected () =
  match D.task_status_of_yojson (`Assoc [ "status", `String "unknown-status" ]) with
  | Error _ -> ()
  | Ok status -> failf "unknown status was parsed as %s" (D.task_status_to_string status)
;;

let test_missing_and_blank_required_fields_are_rejected () =
  let check_rejected label json =
    match D.task_status_of_yojson json with
    | Error _ -> ()
    | Ok parsed ->
      failf "%s was accepted as %s" label (D.task_status_to_string parsed)
  in
  let without key fields = List.remove_assoc key fields in
  let with_value key value fields = (key, `String value) :: List.remove_assoc key fields in
  check_rejected "missing status" (`Assoc []);
  check_rejected "empty status" (`Assoc [ "status", `String "" ]);
  check_rejected "whitespace status" (`Assoc [ "status", `String "  \t " ]);
  List.iter
    (fun (status, required_key) ->
      let fields = task_fields status in
      check_rejected (status ^ " missing " ^ required_key) (`Assoc (without required_key fields));
      check_rejected (status ^ " empty " ^ required_key) (`Assoc (with_value required_key "" fields));
      check_rejected
        (status ^ " whitespace " ^ required_key)
        (`Assoc (with_value required_key "  \t " fields)))
    [ "claimed", "assignee"
    ; "in_progress", "assignee"
    ; "done", "assignee"
    ; "awaiting_verification", "assignee"
    ; "awaiting_verification", "verification_id"
    ; "cancelled", "cancelled_by"
    ]
;;

let () =
  Alcotest.run "Task status vocabulary"
    [ "JSON boundary",
      [ test_case "advertised statuses roundtrip" `Quick
          test_advertised_statuses_roundtrip
      ; test_case "unknown status is rejected" `Quick test_unknown_status_is_rejected
      ; test_case "missing and blank required fields are rejected" `Quick
          test_missing_and_blank_required_fields_are_rejected
      ]
    ]
;;
