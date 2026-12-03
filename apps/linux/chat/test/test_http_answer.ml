(* HTTP statuses and bodies as Chat_operation inputs. *)

open Masc_desktop_chat

let input =
  Alcotest.testable
    (fun ppf -> function
      | Chat_operation.Frame _ -> Format.pp_print_string ppf "Frame"
      | Unrecognized_frame _ -> Format.pp_print_string ppf "Unrecognized_frame"
      | Malformed_event _ -> Format.pp_print_string ppf "Malformed_event"
      | Disconnected -> Format.pp_print_string ppf "Disconnected"
      | Unauthorized -> Format.pp_print_string ppf "Unauthorized"
      | Refused -> Format.pp_print_string ppf "Refused"
      | Looked_up { known } -> Format.fprintf ppf "Looked_up %b" known
      | Lookup_failed -> Format.pp_print_string ppf "Lookup_failed")
    ( = )

let stream_heads () =
  let check name expected status content_type =
    Alcotest.check (Alcotest.option input) name expected (Http_answer.stream_input ~status ~content_type)
  in
  check "event stream" None 200 (Some "text/event-stream");
  check "with a charset, any case" None 200 (Some "Text/Event-Stream; charset=utf-8");
  check "2xx JSON is another server" (Some Refused) 200 (Some "application/json");
  check "2xx without a type" (Some Refused) 200 None;
  check "401" (Some Unauthorized) 401 None;
  List.iter (fun status -> check (string_of_int status) (Some Disconnected) status None) [ 408; 429; 500; 503; 599 ];
  List.iter (fun status -> check (string_of_int status) (Some Refused) status None) [ 400; 403; 404; 409; 600; 302 ]

let envelope ?(schema = "masc.keeper_chat_operation.error.v1") ?(error = "unknown_operation")
    ?(message = "no such operation") ?(incident_id = "inc-1") ?(keeper = "imp") ?(operation = "op-1") () =
  Printf.sprintf
    {|{"absent_operation":{"keeper_name":%S,"operation_id":%S},"schema":%S,"error":%S,"message":%S,"incident_id":%S}|}
    keeper operation schema error message incident_id

let lookups () =
  let check name expected status body =
    Alcotest.check input name expected
      (Http_answer.lookup_input ~keeper:"imp" ~request_id:"op-1" ~status ~body)
  in
  check "200 known" (Looked_up { known = true }) 200 "{}";
  check "404 confirmed" (Looked_up { known = false }) 404 (envelope ());
  check "404 for another operation" Lookup_failed 404 (envelope ~operation:"op-2" ());
  check "404 for another Keeper" Lookup_failed 404 (envelope ~keeper:"bob" ());
  check "404 with another code" Lookup_failed 404 (envelope ~error:"not_ready" ());
  check "404 with another schema" Lookup_failed 404 (envelope ~schema:"x" ());
  check "404 with a blank message" Lookup_failed 404 (envelope ~message:"  " ());
  check "404 with a blank incident" Lookup_failed 404 (envelope ~incident_id:"" ());
  check "404 with error twice" Lookup_failed 404
    {|{"absent_operation":{"keeper_name":"imp","operation_id":"op-1"},"schema":"masc.keeper_chat_operation.error.v1","error":"unknown_operation","error":"unknown_operation","message":"m","incident_id":"i"}|};
  check "404 not JSON" Lookup_failed 404 "not found";
  check "401" Unauthorized 401 "";
  check "503" Lookup_failed 503 "";
  check "403" Refused 403 ""

let () =
  Alcotest.run "http_answer"
    [
      ("stream", [ Alcotest.test_case "heads" `Quick stream_heads ]);
      ("lookup", [ Alcotest.test_case "answers" `Quick lookups ]);
    ]
