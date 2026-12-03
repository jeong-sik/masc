(* Freeze current server output and request parser behavior before the switch
   to generated codecs. Use --emit with an existing fixture as the source of
   raw request bodies when intentionally capturing a new baseline. *)

module Cases = Keeper_chat_api_cases
module Wire = Keeper_chat_wire.Keeper_chat_wire_j
module Json = Yojson.Safe
open Json.Util

let fixture_path = "../../apps/fixtures/keeper_chat/api_wire.json"
let json = Alcotest.testable Json.pretty_print Json.equal

let rec normalize_numbers : Json.t -> Json.t = function
  | `Float value when Float.is_integer value
                      && value >= Float.of_int min_int && value < Float.of_int max_int ->
    `Int (Float.to_int value)
  | `Assoc fields ->
    `Assoc (List.map (fun (key, value) -> key, normalize_numbers value) fields)
  | `List values -> `List (List.map normalize_numbers values)
  | value -> value
;;

let check_json name expected actual =
  Alcotest.check json name (normalize_numbers expected) (normalize_numbers actual)
;;

let requests fixture = member "chat_stream_requests" fixture |> to_list
let body request = member "body" request |> to_string
let label request = member "case" request |> to_string

let emit path =
  let observed =
    Cases.with_request_parser (fun parse ->
      Json.from_file path
      |> requests
      |> List.map (fun request ->
           `Assoc
             [ "case", `String (label request)
             ; "body", `String (body request)
             ; "outcome", parse (body request)
             ]))
  in
  let fixture = `Assoc (Cases.responses () @ [ "chat_stream_requests", `List observed ]) in
  print_endline (Json.pretty_to_string ~std:true fixture)
;;

let response_cases fixture group read write =
  member group fixture |> to_assoc
  |> List.map (fun (name, value) ->
       Alcotest.test_case (group ^ "/" ^ name) `Quick (fun () ->
         check_json "ATD round trip" value
           (Json.to_string value |> read |> write |> Json.from_string)))
;;

let mixed_roster_case fixture =
  Alcotest.test_case "decode readable and unreadable roster items together" `Quick (fun () ->
    let items = member "keeper_roster_mixed_items" fixture |> to_list in
    let decode_item item =
      let source = Json.to_string item in
      match List.assoc_opt "effective_meta_error" (to_assoc item) with
      | Some _ -> `Unreadable (Wire.keeper_roster_unreadable_row_of_string source)
      | None -> `Readable (Wire.keeper_roster_row_of_string source)
    in
    match List.map decode_item items with
    | [ `Unreadable unreadable; `Readable readable ] ->
      Alcotest.(check string) "unreadable Keeper" "wire-broken" unreadable.name;
      Alcotest.(check string) "diagnostic Keeper" unreadable.name unreadable.effective_meta_error.keeper;
      Alcotest.(check bool) "needs operator action" true unreadable.effective_meta_error.operator_action_required;
      check_json "readable row round trip" (member "keeper_roster_rows" fixture |> member "resting")
        (Wire.string_of_keeper_roster_row readable |> Json.from_string)
    | _ -> Alcotest.fail "expected one unreadable item and one readable item")
;;

(* These three inputs accept null as an alias for absence. Writers omit them
   when absent. Required nullable keys inside admission_intent stay present. *)
let canonical_request source =
  let is_omitted_alias = function
    | ("surface_context" | "attachments" | "user_blocks"), `Null -> true
    | _ -> false
  in
  `Assoc (source |> Json.from_string |> to_assoc |> List.filter (Fun.negate is_omitted_alias))
;;

let request_case request =
  Alcotest.test_case (label request) `Quick (fun () ->
    Cases.with_request_parser (fun parse ->
      let raw = body request in
      let expected = member "outcome" request in
      check_json "current parser outcome" expected (parse raw);
      if member "accepted" expected <> `Null then (
        let written =
          Wire.keeper_chat_stream_request_of_string raw |> Wire.string_of_keeper_chat_stream_request
        in
        check_json "ATD request round trip" (canonical_request raw) (Json.from_string written);
        check_json "generated request parser outcome" expected (parse written))))
;;

let required_null case field read value =
  Alcotest.test_case case `Quick (fun () ->
    Alcotest.(check bool) "fixture has the null key" true
      (List.assoc_opt field (to_assoc value) = Some `Null);
    let removed = `Assoc (List.remove_assoc field (to_assoc value)) |> Json.to_string in
    match read removed with
    | _ -> Alcotest.failf "decoded a payload without %s" field
    | exception Atdgen_runtime.Oj_run.Error _ -> ())
;;

let test fixture =
  let producers =
    Alcotest.test_case "current server producers" `Quick (fun () ->
      List.iter (fun (name, output) -> check_json name (member name fixture) output)
        (Cases.responses ()))
  in
  let terminal = member "history_pages" fixture |> member "terminal" in
  let audio = member "attachment_meta" fixture |> member "audio" in
  let fallback = member "keeper_attachment" fixture |> member "fallback" in
  Alcotest.run "keeper_chat_api_wire"
    [ "server responses", [ producers ]
    ; "ATD responses",
      mixed_roster_case fixture :: List.concat
        [ response_cases fixture "history_pages"
            Wire.keeper_chat_history_page_of_string Wire.string_of_keeper_chat_history_page
        ; response_cases fixture "attachment_meta"
            Wire.attachment_meta_of_string Wire.string_of_attachment_meta
        ; response_cases fixture "keeper_roster_rows"
            Wire.keeper_roster_row_of_string Wire.string_of_keeper_roster_row
        ; response_cases fixture "keeper_attachment"
            Wire.keeper_attachment_of_string Wire.string_of_keeper_attachment
        ; response_cases fixture "keeper_turn_failed"
            Wire.keeper_turn_failed_of_string Wire.string_of_keeper_turn_failed
        ]
    ; "stream requests", List.map request_case (requests fixture)
    ; "required nullable keys",
      [ required_null "terminal cursor" "next_cursor" Wire.keeper_chat_history_page_of_string terminal
      ; required_null "attachment width" "width" Wire.attachment_meta_of_string audio
      ; required_null "fallback tool call" "tool_call_id" Wire.keeper_attachment_of_string fallback
      ]
    ]
;;

let () =
  Unix.putenv "MASC_CONFIG_DIR" "";
  match Sys.argv with
  | [| _; "--emit"; path |] -> emit path
  | _ -> test (Json.from_file fixture_path)
;;
