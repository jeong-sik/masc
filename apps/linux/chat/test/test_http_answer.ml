(* HTTP statuses and bodies as Chat_operation inputs. *)

open Masc_desktop_chat

let input =
  Alcotest.testable
    (fun ppf -> function
      | Chat_operation.Frame _ -> Format.pp_print_string ppf "Frame"
      | Unrecognized_frame _ -> Format.pp_print_string ppf "Unrecognized_frame"
      | Malformed_event _ -> Format.pp_print_string ppf "Malformed_event"
      | Disconnected _ -> Format.pp_print_string ppf "Disconnected"
      | Unauthorized -> Format.pp_print_string ppf "Unauthorized"
      | Refused -> Format.pp_print_string ppf "Refused"
      | Looked_up _ -> Format.pp_print_string ppf "Looked_up")
    ( = )

let lookup =
  Alcotest.testable
    (fun ppf answer ->
      Format.pp_print_string ppf
        (match answer with
         | Chat_operation.Known -> "Known"
         | Unknown -> "Unknown"
         | No_answer _ -> "No_answer"
         | Token_refused -> "Token_refused"
         | Lookup_refused -> "Lookup_refused"))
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
  List.iter
    (fun status -> check (string_of_int status) (Some (Disconnected (Unavailable status))) status None)
    [ 408; 429; 500; 503; 599 ];
  List.iter (fun status -> check (string_of_int status) (Some Refused) status None) [ 400; 403; 404; 409; 600; 302 ]

let envelope ?(schema = "masc.keeper_chat_operation.error.v1") ?(error = "unknown_operation")
    ?(message = "no such operation") ?(incident_id = "inc-1") ?(keeper = "imp") ?(operation = "op-1") () =
  Printf.sprintf
    {|{"absent_operation":{"keeper_name":%S,"operation_id":%S},"schema":%S,"error":%S,"message":%S,"incident_id":%S}|}
    keeper operation schema error message incident_id

let lookups () =
  let check name expected status body =
    Alcotest.check lookup name expected
      (Http_answer.lookup ~keeper:"imp" ~request_id:"op-1" ~status ~body)
  in
  check "200 known" Known 200 "{}";
  check "404 confirmed" Unknown 404 (envelope ());
  check "404 for another operation" (No_answer (Unavailable 404)) 404 (envelope ~operation:"op-2" ());
  check "404 for another Keeper" (No_answer (Unavailable 404)) 404 (envelope ~keeper:"bob" ());
  check "404 with another code" (No_answer (Unavailable 404)) 404 (envelope ~error:"not_ready" ());
  check "404 with another schema" (No_answer (Unavailable 404)) 404 (envelope ~schema:"x" ());
  check "404 with a blank message" (No_answer (Unavailable 404)) 404 (envelope ~message:"  " ());
  check "404 with a blank incident" (No_answer (Unavailable 404)) 404 (envelope ~incident_id:"" ());
  check "404 with error twice" (No_answer (Unavailable 404)) 404
    {|{"absent_operation":{"keeper_name":"imp","operation_id":"op-1"},"schema":"masc.keeper_chat_operation.error.v1","error":"unknown_operation","error":"unknown_operation","message":"m","incident_id":"i"}|};
  check "404 not JSON" (No_answer (Unavailable 404)) 404 "not found";
  check "401" Token_refused 401 "";
  check "503" (No_answer (Unavailable 503)) 503 "";
  check "403" Lookup_refused 403 ""

let () =
  Alcotest.run "http_answer"
    [
      ("stream", [ Alcotest.test_case "heads" `Quick stream_heads ]);
      ("lookup", [ Alcotest.test_case "answers" `Quick lookups ]);
    ]
