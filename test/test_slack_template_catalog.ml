(* The Slack templates a build offers: which files under slack-templates/ are
   read, how a broken or stray file is reported, and that every shipped seed
   reads and fills its own example. The shipped case reads the binary's
   embedded config tree; the others use an in-memory file list. *)

module C = Slack_template_catalog

let refusal =
  Alcotest.testable (fun fmt error -> Format.pp_print_string fmt (C.refusal_to_string error)) ( = )
;;

let minimal =
  {|category = "c"
summary = "s"
blocks = '''[{"type":"header","text":{"type":"plain_text","text":{"$slot":"title"}}}]'''
[slots]
title = { type = "text", max_chars = 10 }
[example]
title = "t"
|}
;;

let test_scan_offers_and_refuses () =
  let files =
    [ "runtime.toml"
    ; "slack-templates/a.toml"
    ; "slack-templates/Bad.toml"
    ; "slack-templates/gone.toml"
    ; "slack-templates/notes.md"
    ; "slack-templates/sub/b.toml"
    ; "patch-templates/a.toml"
    ]
  in
  let read = function
    | "slack-templates/a.toml" | "slack-templates/Bad.toml" -> Some minimal
    | _ -> None
  in
  let result = C.scan ~files ~read in
  Alcotest.(check (list string))
    "only the valid template is offered"
    [ "a" ]
    (List.map Slack_template.id result.templates);
  Alcotest.(check (list refusal))
    "every other file under the directory is reported, in path order"
    [ C.Refused { id = "Bad"; refusal = Slack_template.Invalid_id "Bad" }
    ; C.Unreadable "slack-templates/gone.toml"
    ; C.Stray_file "slack-templates/notes.md"
    ; C.Stray_file "slack-templates/sub/b.toml"
    ]
    result.refused
;;

let test_every_seed_reads_and_fills () =
  let shipped = C.shipped () in
  Alcotest.(check (list refusal)) "no shipped template is refused" [] shipped.refused;
  Alcotest.(check bool) "the build ships templates" true (shipped.templates <> []);
  List.iter
    (fun template ->
       let id = Slack_template.id template in
       match Slack_template.fill template (Slack_template.example template) with
       | Ok (_ :: _) -> ()
       | Ok [] -> Alcotest.failf "%s fills its example to no blocks" id
       | Error error -> Alcotest.failf "%s: %s" id (Slack_template.fill_error_to_string error))
    shipped.templates
;;

let () =
  Alcotest.run
    "slack_template_catalog"
    [ ( "catalog"
      , [ Alcotest.test_case "scan" `Quick test_scan_offers_and_refuses
        ; Alcotest.test_case "shipped seeds" `Quick test_every_seed_reads_and_fills
        ] )
    ]
;;
