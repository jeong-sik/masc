(** The host request listing and the result answer are strict (RFC
    operator-quiz §4.4): anything else is refused whole. *)
open Alcotest
module Host = Masc.Lane_addon_host_request
module Types = Masc.Lane_addon_types

let exact id = `Assoc [ "kind", `String "exact_output"; "request_id", `String id; "output", `String "author"
                      ; "messages", `List [ `Assoc [ "role", `String "user"; "text", `String "Write one question." ] ] ]

let test_a_listing_keeps_the_package_order () =
  match Host.listing_of_json (`Assoc [ "requests", `List [ exact "b"; exact "a" ] ]) with
  | Ok requests -> check (list string) "in order" [ "b"; "a" ] (List.map Host.request_id requests)
  | Error detail -> fail detail

let test_a_listing_is_refused_whole () =
  List.iter (fun (label, json) -> check bool label true (Result.is_error (Host.listing_of_json json)))
    [ "a kind this host does not have", `Assoc [ "requests", `List [ exact "a"; `Assoc [ "kind", `String "ask"; "request_id", `String "q" ] ] ]
    ; "a request id listed twice", `Assoc [ "requests", `List [ exact "a"; exact "a" ] ]
    ; "a malformed exact request", `Assoc [ "requests", `List [ `Assoc [ "kind", `String "exact_output"; "request_id", `String "a" ] ] ]
    ; "no kind", `Assoc [ "requests", `List [ `Assoc [ "request_id", `String "a" ] ] ]
    ; "another key beside requests", `Assoc [ "requests", `List []; "cursor", `Null ]
    ; "not an object", `List [] ];
  check bool "an empty listing is a listing" true (Host.listing_of_json (`Assoc [ "requests", `List [] ]) = Ok [])

let test_a_page_rises_above_its_cursor () =
  let page ids = `Assoc [ "requests", `List (List.map exact ids) ] in
  let read ~after json = Result.map (List.map Host.request_id) (Host.page_of_json ~after json) in
  let pages = result (list string) string in
  check pages "the first page" (Ok [ "a"; "b" ]) (read ~after:None (page [ "a"; "b" ]));
  let first json =
    Result.map (fun (head : Host.first_page) -> head.preparing, List.map Host.request_id head.requests)
      (Host.first_page_of_json json) in
  let head = result (pair bool (list string)) string in
  check head "existing pages are complete" (Ok (false, [])) (first (page []));
  let ready = "requests", `List [ exact "a" ] and preparing = "preparing", `Bool true in
  check head "a page can list a ready request while preparing another" (Ok (true, ["a"]))
    (first (`Assoc [preparing; ready]));
  check head "a worker can finish explicitly" (Ok (false, ["a"]))
    (first (`Assoc [ready; "preparing", `Bool false]));
  List.iter (fun fields ->
    check bool "invalid head refused" true (Result.is_error (first (`Assoc fields))))
    [[preparing]; [ready; preparing; preparing]; [ready; ready; preparing]; [ready; "preparing", `String "true"];
     [ready; preparing; "extra", `Null]; [preparing; "requests", `List [exact "b"; exact "a"]]];
  check bool "a single answer cannot request another pass" true
    (Result.is_error (Host.listing_of_json (`Assoc [ready; preparing])));
  check bool "a continuation cannot request another pass" true
    (Result.is_error (Host.page_of_json ~after:(Some "0") (`Assoc [ready; preparing])));
  check pages "a page after a cursor" (Ok [ "c" ]) (read ~after:(Some "b") (page [ "c" ]));
  check pages "an empty page" (Ok []) (read ~after:(Some "c") (page []));
  check pages "byte order, not length" (Ok [ "9" ]) (read ~after:(Some "10") (page [ "9" ]));
  check pages "byte order beyond ASCII" (Ok [ "\xc3\xa9" ]) (read ~after:(Some "z") (page [ "\xc3\xa9" ]));
  List.iter (fun (label, after, json) -> check bool label true (Result.is_error (Host.page_of_json ~after json)))
    [ "ids out of order", None, page [ "b"; "a" ]
    ; "a request id listed twice", None, page [ "a"; "a" ]
    ; "the cursor itself", Some "b", page [ "b"; "c" ]
    ; "an id below the cursor", Some "b", page [ "a" ]
    ; "a key beside requests", None, `Assoc [ "requests", `List [ exact "a" ]; "next", `String "a" ] ];
  check bool "the first page is asked with no arguments" true (Host.listing_arguments ~after:None = `Assoc []);
  check bool "the page after an id is asked with that id" true
    (Host.listing_arguments ~after:(Some "b") = `Assoc [ "after", `String "b" ])

let test_a_read_request_is_strict () =
  let read fields = `Assoc [ "requests", `List [ `Assoc (("kind", `String "read_records") :: fields) ] ] in
  (match Host.listing_of_json (read [ "request_id", `String "r"; "source_id", `String "board"; "after", `Null ]) with
   | Ok [ Host.Read_records { source_id; start = Masc.Lane_addon_records.From_beginning; _ } ] ->
     check string "the source" "board" source_id
   | Ok _ | Error _ -> fail "a read from the beginning must decode");
  (match Host.listing_of_json (read [ "request_id", `String "r"; "source_id", `String "board"; "since", `Float 1.5e9 ]) with
   | Ok [ Host.Read_records { start = Masc.Lane_addon_records.Since at; _ } ] -> check (float 0.) "the time" 1.5e9 at
   | Ok _ | Error _ -> fail "a read since a time must decode");
  (match Host.listing_of_json (read [ "request_id", `String "r"; "source_id", `String "board"; "since", `Int 1_500_000_000 ]) with
   | Ok [ Host.Read_records { start = Masc.Lane_addon_records.Since _; _ } ] -> ()
   | Ok _ | Error _ -> fail "a whole-second time must decode");
  List.iter (fun (label, fields) -> check bool label true (Result.is_error (Host.listing_of_json (read fields))))
    [ "an unknown key", [ "request_id", `String "r"; "source_id", `String "board"; "limit", `Int 5 ]
    ; "a repeated key", [ "request_id", `String "r"; "source_id", `String "board"; "source_id", `String "other" ]
    ; "a cursor that is not a string", [ "request_id", `String "r"; "source_id", `String "board"; "after", `Int 3 ]
    ; "a cursor and a time", [ "request_id", `String "r"; "source_id", `String "board"; "after", `String "c"
                             ; "since", `Float 1.5e9 ]
    ; "a time before 0", [ "request_id", `String "r"; "source_id", `String "board"; "since", `Float (-1.) ]
    ; "a time that is not a number", [ "request_id", `String "r"; "source_id", `String "board"; "since", `String "today" ]
    ; "no source", [ "request_id", `String "r" ] ];
  (* The older shapes are the identity a retained result was stored under. *)
  check bool "a read from the beginning keeps its JSON" true
    (Host.to_json (Host.Read_records { request_id = "r"; source_id = "board"; start = Masc.Lane_addon_records.From_beginning })
     = `Assoc [ "kind", `String "read_records"; "request_id", `String "r"; "source_id", `String "board"; "after", `Null ])

let test_a_file_request_is_strict () =
  let file fields = `Assoc [ "requests", `List [ `Assoc (("kind", `String "read_file") :: fields) ] ] in
  (match Host.listing_of_json (file [ "request_id", `String "f"; "source_id", `String "repo"; "commit", `String "abc"; "path", `String "a.md" ]) with
   | Ok [ Host.Read_file { path; _ } ] -> check string "the path" "a.md" path
   | Ok _ | Error _ -> fail "a file request must decode");
  check bool "a repeated path is refused" true
    (Result.is_error (Host.listing_of_json (file [ "request_id", `String "f"; "source_id", `String "repo"; "commit", `String "abc"
                                                 ; "path", `String "a.md"; "path", `String "b.md" ])));
  check bool "no path is refused" true
    (Result.is_error (Host.listing_of_json (file [ "request_id", `String "f"; "source_id", `String "repo"; "commit", `String "abc" ])))

let test_question_requests_are_strict () =
  let listing items = `Assoc [ "requests", `List items ] in
  let question = `Assoc [ "question_id", `String "q"; "header", `String "H"; "prompt", `String "P"; "choices", `List []
                        ; "mode", `String "single"; "free_text", `Assoc [ "kind", `String "allowed"; "hint", `Null ] ] in
  (match Host.listing_of_json (listing [ `Assoc [ "kind", `String "ask"; "request_id", `String "a"; "questions", `List [ question ] ]
                                       ; `Assoc [ "kind", `String "withdraw_ask"; "request_id", `String "w"; "ask_id", `String "a"
                                                ; "reason", `String "done" ] ]) with
   | Ok [ Host.Ask { questions = [ _ ]; context = None; keeper = None; _ }; Host.Withdraw_ask { ask_id = "a"; _ } ] -> ()
   | Ok _ | Error _ -> fail "an ask and a withdrawal must decode");
  let asked_for keeper = `Assoc [ "kind", `String "ask"; "request_id", `String "a"; "questions", `List [ question ]
                                ; "keeper", keeper ] in
  (match Host.listing_of_json (listing [ asked_for (`String "alpha") ]) with
   | Ok [ Host.Ask { keeper = Some keeper; _ } ] ->
     check string "the Keeper" "alpha" (Keeper_id.Keeper_name.to_string keeper)
   | Ok _ | Error _ -> fail "an ask for a Keeper must decode");
  (match Host.listing_of_json (listing [ asked_for `Null ]) with
   | Ok [ Host.Ask { keeper = None; _ } ] -> ()
   | Ok _ | Error _ -> fail "an ask for null is an ask for nobody");
  List.iter (fun (label, item) -> check bool label true (Result.is_error (Host.listing_of_json (listing [ item ]))))
    [ "an ask without questions", `Assoc [ "kind", `String "ask"; "request_id", `String "a"; "questions", `List [] ]
    ; "an ask for a name no Keeper can have", asked_for (`String "../alpha")
    ; "an ask for a blank name", asked_for (`String "")
    ; "an ask for a number", asked_for (`Int 3)
    ; "an ask with a repeated context", `Assoc [ "kind", `String "ask"; "request_id", `String "a"; "questions", `List [ question ]
                                               ; "context", `String "one"; "context", `String "two" ]
    ; "a withdrawal with a repeated reason", `Assoc [ "kind", `String "withdraw_ask"; "request_id", `String "w"; "ask_id", `String "a"
                                                    ; "reason", `String "one"; "reason", `String "two" ]
    ; "a question nobody can answer", `Assoc [ "kind", `String "ask"; "request_id", `String "a"
                                             ; "questions", `List [ `Assoc [ "question_id", `String "q"; "header", `String "H"; "prompt", `String "P"
                                                                          ; "choices", `List []; "mode", `String "single"
                                                                          ; "free_text", `Assoc [ "kind", `String "choices_only" ] ] ] ]
    ; "a withdrawal without a reason", `Assoc [ "kind", `String "withdraw_ask"; "request_id", `String "w"; "ask_id", `String "a" ] ]

let test_question_request_identity_roundtrips () =
  let question = `Assoc ["question_id", `String "rich"; "header", `String "Decision";
    "prompt", `String "Pick and explain\nwhy";
    "choices", `List [`Assoc ["choice_id", `String "a"; "label", `String "First";
      "description", `String "Full description"]; `Assoc ["choice_id", `String "b";
      "label", `String "Second"; "description", `Null]];
    "mode", `String "multi"; "free_text", `Assoc ["kind", `String "allowed";
      "hint", `String "Explain the choice"]] in
  let second = `Assoc ["question_id", `String "plain"; "header", `String "Detail";
    "prompt", `String "Add detail"; "choices", `List []; "mode", `String "single";
    "free_text", `Assoc ["kind", `String "allowed"; "hint", `Null]] in
  let ask = `Assoc ["kind", `String "ask"; "request_id", `String "ask-rich";
    "questions", `List [question; second]; "context", `String "Operator context\nwith details"] in
  let asked_for = `Assoc ["kind", `String "ask"; "request_id", `String "ask-for-alpha";
    "questions", `List [second]; "context", `Null; "keeper", `String "alpha"] in
  let withdraw = `Assoc ["kind", `String "withdraw_ask"; "request_id", `String "withdraw-rich";
    "ask_id", `String "ask-rich"; "reason", `String "Superseded\nby new evidence"] in
  match Host.listing_of_json (`Assoc ["requests", `List [ask; asked_for; withdraw]]) with
  | Error detail -> fail detail
  | Ok requests ->
      check (list string) "every upper request keeps its exact id" ["ask-rich"; "ask-for-alpha"; "withdraw-rich"]
        (List.map Host.request_id requests);
      check bool "canonical questions, context, Keeper, target and reason survive retention" true
        (List.map Host.to_json requests = [ask; asked_for; withdraw]);
      check bool "canonical requests decode back to the same values" true
        (Host.listing_of_json (`Assoc ["requests", `List (List.map Host.to_json requests)]) = Ok requests)

let test_the_answer_is_strict () =
  check bool "accepted" true (Host.accepted_of_json (`Assoc [ "accepted", `Bool true ]) = Ok true);
  check bool "not accepted" true (Host.accepted_of_json (`Assoc [ "accepted", `Bool false ]) = Ok false);
  List.iter (fun json -> check bool "anything else is refused" true (Result.is_error (Host.accepted_of_json json)))
    [ `Assoc []; `Assoc [ "accepted", `String "yes" ]; `Assoc [ "accepted", `Bool true; "detail", `String "x" ] ]

let test_a_result_read_is_request_bound () =
  let request : Host.t = Read_result {request_id="part"; original_request_id="page";
    source_id=Some "board"; sha256=String.make 64 'a'; offset=4096} in
  let listing json = Host.listing_of_json (`Assoc ["requests", `List [json]]) in
  check bool "continuation identity roundtrips" true (listing (Host.to_json request) = Ok [request]);
  let fields = match Host.to_json request with `Assoc fields -> fields | _ -> fail "request must be an object" in
  List.iter (fun fields -> check bool "malformed continuation is refused" true
      (Result.is_error (listing (`Assoc fields))))
    [("offset", `Int (-1)) :: List.remove_assoc "offset" fields;
     ("sha256", `String "arbitrary-hash") :: List.remove_assoc "sha256" fields;
     List.remove_assoc "source_id" fields;
     ("offset", `Int 0) :: fields;
     ("max_bytes", `Int 1) :: fields]

let test_storage_requests () =
  let list fields =
    Host.listing_of_json (`Assoc ["requests", `List [`Assoc (("request_id", `String "s1") :: fields)]])
  in
  let location = ["storage", `String "team"; "directory", `List [`String "초안"]] in
  let file = ("name", `String "take.bin") :: location in
  let add = ("kind", `String "storage_add") :: file in
  List.iter (fun fields -> match list fields with
    | Ok [Host.Storage _ as request] ->
        check bool "round trip" true
          (Host.listing_of_json (`Assoc ["requests", `List [Host.to_json request]]) = Ok [request])
    | Ok _ | Error _ -> fail "valid storage request was rejected")
    [["kind", `String "storage_list"]; ("kind", `String "storage_files") :: location;
     ("kind", `String "storage_read") :: file;
     ("content_base64", `String "AP8=") :: add; ("content_base64", `String "") :: add];
  List.iter (fun fields -> check bool "refuse invalid location, identity or content"
    true (Result.is_error (list fields)))
    [add; ("content_base64", `String "not bytes") :: add;
     ["kind", `String "storage_list"; "installation_id", `String "another"];
     ["kind", `String "storage_files"; "storage", `String "/tmp"];
     ("kind", `String "storage_files") :: ("storage", `String "other") :: location;
     ["kind", `String "storage_files"; "storage", `String "team"; "directory", `List [`String ".."]];
     ("kind", `String "storage_read") :: ("name", `String "x/y") :: location;
     ("kind", `String "storage_read") :: ("path", `String "/file") :: file]

let test_a_package_cannot_export_the_host_tools () =
  List.iter (fun name ->
      check bool name true (Result.is_error (Types.validate_exported_tools ~action_tool:None [ name ])))
    [ Types.host_requests_tool; Types.host_result_tool ]

let () =
  run "lane add-on host requests"
    [ ( "protocol"
      , [ test_case "a listing keeps the package order" `Quick test_a_listing_keeps_the_package_order
        ; test_case "a listing is refused whole" `Quick test_a_listing_is_refused_whole
        ; test_case "a page rises above its cursor" `Quick test_a_page_rises_above_its_cursor
        ; test_case "a read request is strict" `Quick test_a_read_request_is_strict
        ; test_case "a file request is strict" `Quick test_a_file_request_is_strict
        ; test_case "shared folders accept only scoped file operations" `Quick test_storage_requests
        ; test_case "question requests are strict" `Quick test_question_requests_are_strict
        ; test_case "question identities roundtrip through retention" `Quick test_question_request_identity_roundtrips
        ; test_case "the answer is strict" `Quick test_the_answer_is_strict
        ; test_case "a result read is bound to the original request" `Quick test_a_result_read_is_request_bound
        ; test_case "a package cannot export the host tools" `Quick test_a_package_cannot_export_the_host_tools ] ) ]
