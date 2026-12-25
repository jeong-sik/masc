(** Server-side elicitation: destructive tools pause for a recorded answer.

    Every case runs without an HTTP server. The verdict table and the
    single-use pending store are pure or in-process, so what is pinned
    here is the refusal-before-execution rule that a live client could
    not show us by itself. *)

let check = Alcotest.check
let bool_ = Alcotest.bool
let string_ = Alcotest.string
let yojson = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

module E = Masc.Mcp_elicitation

let owner =
  E.owner ~workspace:"fixture" ~profile:"full" ~agent_name:"fixture-user"
    ~credential:"fixture-client-credential"

let evaluate = E.evaluate ~authorization:(Ok ()) ~owner:(Some owner)

let args = `Assoc [ ("post_id", `String "p-abc") ]

let accept_answer request_id =
  `Assoc
    [
      ( request_id
      , `Assoc [ ("action", `String "accept") ] );
    ]

let test_needs_confirmation_set_is_exact () =
  check bool_ "destructive delete asks" true (E.needs_confirmation "masc_board_delete");
  check bool_ "sub-board delete asks" true (E.needs_confirmation "masc_board_sub_board_delete");
  check bool_ "bulk cleanup asks" true (E.needs_confirmation "masc_board_cleanup");
  check bool_ "keeper clear asks" true (E.needs_confirmation "masc_keeper_clear");
  check bool_ "read tool does not ask" false (E.needs_confirmation "masc_board_post_get");
  check bool_ "near-miss does not ask" false (E.needs_confirmation "masc_board_delete_all");
  check bool_ "empty name does not ask" false (E.needs_confirmation "")

let test_legacy_never_elicits () =
  E.reset_store_for_test ();
  match
    evaluate
      ~stateless:false
      ~supports_form_elicitation:true
      ~tool_name:"masc_board_delete"
      ~arguments:args
      ~request_state:None
      ~input_responses:None
  with Proceed false -> ()
  | _ -> Alcotest.fail "legacy request elicited"

let test_nondestructive_proceeds_without_capability () =
  E.reset_store_for_test ();
  match
    evaluate
      ~stateless:true
      ~supports_form_elicitation:false
      ~tool_name:"masc_board_post_get"
      ~arguments:args
      ~request_state:None
      ~input_responses:None
  with Proceed false -> ()
  | _ -> Alcotest.fail "read-only tool was gated"

let test_no_capability_refuses_destructive () =
  E.reset_store_for_test ();
  match
    evaluate
      ~stateless:true
      ~supports_form_elicitation:false
      ~tool_name:"masc_board_delete"
      ~arguments:args
      ~request_state:None
      ~input_responses:None
  with
  | Refuse { message; decision = None } ->
      check string_ "refusal names the missing form capability"
        "destructive tool requires user confirmation, and this client's capabilities \
         do not declare form elicitation; the call was not executed"
        message
  | _ -> Alcotest.fail "destructive tool without capability executed"

let test_first_call_asks () =
  E.reset_store_for_test ();
  match
    evaluate
      ~stateless:true
      ~supports_form_elicitation:true
      ~tool_name:"masc_board_delete"
      ~arguments:args
      ~request_state:None
      ~input_responses:None
  with
  | Ask pending ->
      check bool_ "pending is registered" true
        (E.pending_for_test pending.id |> Option.is_some);
      check bool_ "message names the tool" true
        (try
           ignore (String.index (E.confirmation_message ~tool_name:pending.tool_name) 'm');
           true
         with Not_found -> false)
  | _ -> Alcotest.fail "first destructive call did not ask"

let test_accept_resume_proceeds_once () =
  E.reset_store_for_test ();
  let pending =
    match
      evaluate
        ~stateless:true
        ~supports_form_elicitation:true
        ~tool_name:"masc_board_delete"
        ~arguments:args
        ~request_state:None
        ~input_responses:None
    with Ask pending -> pending | _ -> Alcotest.fail "expected Ask"
  in
  let answer = accept_answer pending.request_id in
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name:"masc_board_delete"
       ~arguments:args
       ~request_state:(Some pending.id)
       ~input_responses:(Some answer)
   with Proceed true -> ()
   | _ -> Alcotest.fail "accepted resume did not proceed");
  (* Single use: the same state cannot approve a second call. *)
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name:"masc_board_delete"
       ~arguments:args
       ~request_state:(Some pending.id)
       ~input_responses:(Some answer)
   with Refuse _ -> ()
   | _ -> Alcotest.fail "consumed state approved twice")

let test_decline_and_cancel_refuse () =
  List.iter
    (fun (action, expected) ->
      E.reset_store_for_test ();
      let pending =
        match
          evaluate
            ~stateless:true
            ~supports_form_elicitation:true
            ~tool_name:"masc_board_sub_board_delete"
            ~arguments:args
            ~request_state:None
            ~input_responses:None
        with Ask pending -> pending | _ -> Alcotest.fail "expected Ask"
      in
      let answer = `Assoc [ (pending.request_id, `Assoc [ ("action", `String action) ]) ] in
      match
        evaluate
          ~stateless:true
          ~supports_form_elicitation:true
          ~tool_name:"masc_board_sub_board_delete"
          ~arguments:args
          ~request_state:(Some pending.id)
          ~input_responses:(Some answer)
      with Refuse { decision = Some decision; _ } ->
        Alcotest.(check bool) "refusal preserves the user's action" true (decision = expected)
      | _ -> Alcotest.fail (Printf.sprintf "%s did not refuse" action))
    [ "decline", E.Decline; "cancel", E.Cancel ]

let test_unknown_state_and_state_only_resume_refuse () =
  E.reset_store_for_test ();
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name:"masc_board_delete"
       ~arguments:args
       ~request_state:(Some "elicit_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
       ~input_responses:(Some (accept_answer "confirm_forged"))
   with Refuse _ -> ()
   | _ -> Alcotest.fail "forged state did not refuse");
  let pending =
    match
      evaluate
        ~stateless:true
        ~supports_form_elicitation:true
        ~tool_name:"masc_board_delete"
        ~arguments:args
        ~request_state:None
        ~input_responses:None
    with Ask pending -> pending | _ -> Alcotest.fail "expected Ask"
  in
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name:"masc_board_delete"
       ~arguments:args
       ~request_state:(Some pending.id)
       ~input_responses:None
   with Refuse _ -> ()
   | _ -> Alcotest.fail "state-only resume without an answer proceeded")

let test_mismatched_resume_refuses () =
  E.reset_store_for_test ();
  let pending =
    match
      evaluate
        ~stateless:true
        ~supports_form_elicitation:true
        ~tool_name:"masc_board_delete"
        ~arguments:args
        ~request_state:None
        ~input_responses:None
    with Ask pending -> pending | _ -> Alcotest.fail "expected Ask"
  in
  let other_args = `Assoc [ ("post_id", `String "p-other") ] in
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name:"masc_board_delete"
       ~arguments:other_args
       ~request_state:(Some pending.id)
       ~input_responses:(Some (accept_answer pending.request_id))
   with Refuse _ -> ()
   | _ -> Alcotest.fail "mismatched arguments approved")

let test_malformed_answers_refuse () =
  List.iter
    (fun answer_for ->
      E.reset_store_for_test ();
      let pending =
        match
          evaluate
            ~stateless:true
            ~supports_form_elicitation:true
            ~tool_name:"masc_board_delete"
            ~arguments:args
            ~request_state:None
            ~input_responses:None
        with Ask pending -> pending | _ -> Alcotest.fail "expected Ask"
      in
      match
        evaluate
          ~stateless:true
          ~supports_form_elicitation:true
          ~tool_name:"masc_board_delete"
          ~arguments:args
          ~request_state:(Some pending.id)
          ~input_responses:(Some (answer_for pending.request_id))
      with Refuse _ -> ()
      | _ -> Alcotest.fail "malformed answer did not refuse")
    [
      (fun request_id -> `Assoc [ (request_id, `Assoc []) ]);
      (fun request_id -> `Assoc [ (request_id, `String "accept") ]);
      (fun _ -> accept_answer "confirm_wrong");
      (fun _ -> `Assoc []);
    ]

let test_input_requests_shape () =
  E.reset_store_for_test ();
  let pending = E.new_pending ~owner ~tool_name:"masc_board_delete" ~arguments:args in
  let request = E.input_requests_json pending in
  (match request with
   | `Assoc [ (key, (`Assoc fields)) ] ->
       check string_ "request key is the pending one" pending.request_id key;
       check yojson "method is elicitation/create" (`String "elicitation/create")
         (List.assoc_opt "method" fields |> Option.value ~default:`Null);
       (match List.assoc_opt "params" fields with
        | Some (`Assoc params) ->
          check yojson "requestedSchema asks for no fields"
            (`Assoc [ "type", `String "object"; "properties", `Assoc [] ])
            (List.assoc_opt "requestedSchema" params |> Option.value ~default:`Null);
          check bool_ "no schema alias" false (List.mem_assoc "schema" params)
        | Some _ | None -> Alcotest.fail "params must be an object")
   | _ -> Alcotest.fail "inputRequests is not a one-entry object")

let test_dry_cleanup_proceeds_and_live_cleanup_asks () =
  E.reset_store_for_test ();
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name:"masc_board_cleanup"
       ~arguments:(`Assoc [ ("dry_run", `Bool true) ])
       ~request_state:None
       ~input_responses:None
   with Proceed false -> ()
   | _ -> Alcotest.fail "dry cleanup asked");
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name:"masc_board_cleanup"
       ~arguments:(`Assoc [ ("dry_run", `Bool false) ])
       ~request_state:None
       ~input_responses:None
   with Ask _ -> ()
   | _ -> Alcotest.fail "live cleanup did not ask")

let check_unissued_continuation_refused ~tool_name ~arguments =
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name
       ~arguments
       ~request_state:(Some "opaque")
       ~input_responses:None
   with Refuse _ -> ()
   | _ -> Alcotest.fail "unissued continuation executed");
  (match
     evaluate
       ~stateless:true
       ~supports_form_elicitation:true
       ~tool_name
       ~arguments
       ~request_state:None
       ~input_responses:(Some (`Assoc []))
   with Refuse _ -> ()
   | _ -> Alcotest.fail "unissued answer executed")

let test_nondestructive_continuation_refuses () =
  E.reset_store_for_test ();
  check_unissued_continuation_refused ~tool_name:"masc_status" ~arguments:args;
  check_unissued_continuation_refused ~tool_name:"masc_board_cleanup"
    ~arguments:(`Assoc []);
  check_unissued_continuation_refused ~tool_name:"masc_board_cleanup"
    ~arguments:(`Assoc [ ("dry_run", `Bool true) ])

let test_answer_without_state_refuses () =
  E.reset_store_for_test ();
  match
    evaluate
      ~stateless:true
      ~supports_form_elicitation:true
      ~tool_name:"masc_board_delete"
      ~arguments:args
      ~request_state:None
      ~input_responses:(Some (`Assoc []))
  with Refuse { decision = None; _ } -> ()
  | _ -> Alcotest.fail "answer without state did not refuse"

let test_form_capability () =
  let declares modes =
    Some
      (`Assoc
        [ "_meta",
          `Assoc
            [ Mcp_transport_protocol.client_capabilities_meta_key,
              `Assoc [ "elicitation", modes ]
            ]
        ])
  in
  let supports params = Mcp_transport_protocol.request_supports_form_elicitation params in
  check bool_ "form declared" true (supports (declares (`Assoc [ "form", `Assoc [] ])));
  check bool_ "empty shorthand" true (supports (declares (`Assoc [])));
  check bool_ "URL only" false (supports (declares (`Assoc [ "url", `Assoc [] ])));
  check bool_ "malformed form capability" false
    (supports (declares (`Assoc [ "form", `Bool true ])))
;;

let test_authentication_required () =
  match E.evaluate ~stateless:true ~supports_form_elicitation:true ~authorization:(Ok ()) ~owner:None
    ~tool_name:"masc_board_delete" ~arguments:args ~request_state:None ~input_responses:None with
  | E.Refuse { decision = None; _ } -> ()
  | E.Proceed _ | E.Ask _ | E.Forbidden _ | E.Refuse { decision = Some _; _ } ->
    Alcotest.fail "confirmation requires an authenticated request"
;;

let test_lost_permission_keeps_the_pending () =
  E.reset_store_for_test ();
  let call ~authorization ~request_state ~input_responses =
    E.evaluate ~stateless:true ~supports_form_elicitation:true ~authorization
      ~owner:(Some owner) ~tool_name:"masc_board_delete" ~arguments:args
      ~request_state ~input_responses
  in
  let forbidden =
    Error
      (Masc_domain.Auth
         (Masc_domain.Auth_error.Forbidden
            { agent = "fixture-user"; action = "masc_board_delete" }))
  in
  let pending =
    match call ~authorization:(Ok ()) ~request_state:None ~input_responses:None with
    | Ask pending -> pending
    | _ -> Alcotest.fail "expected Ask"
  in
  (match
     call ~authorization:forbidden ~request_state:(Some pending.id)
       ~input_responses:(Some (accept_answer pending.request_id))
   with
   | Forbidden _ -> ()
   | _ -> Alcotest.fail "an accepted call ran without permission");
  check bool_ "the question is still open" true
    (Option.is_some (E.pending_for_test pending.id))
;;

let () =
  Alcotest.run "mcp_elicitation"
    [
      ( "gate",
        [ Alcotest.test_case "client declares form mode" `Quick test_form_capability
        ; Alcotest.test_case "confirmation requires an authenticated request" `Quick
            test_authentication_required
        ; Alcotest.test_case "a lost permission refuses the answer" `Quick
            test_lost_permission_keeps_the_pending
        ; Alcotest.test_case "destructive set is exact" `Quick test_needs_confirmation_set_is_exact
        ; Alcotest.test_case "legacy never elicits" `Quick test_legacy_never_elicits
        ; Alcotest.test_case "read-only proceeds without capability" `Quick
            test_nondestructive_proceeds_without_capability
        ; Alcotest.test_case "no capability refuses destructive" `Quick
            test_no_capability_refuses_destructive
        ; Alcotest.test_case "first call asks" `Quick test_first_call_asks
        ; Alcotest.test_case "accept resume proceeds once" `Quick test_accept_resume_proceeds_once
        ; Alcotest.test_case "decline and cancel refuse" `Quick test_decline_and_cancel_refuse
        ; Alcotest.test_case "unknown state and state-only refuse" `Quick
            test_unknown_state_and_state_only_resume_refuse
        ; Alcotest.test_case "mismatched resume refuses" `Quick test_mismatched_resume_refuses
        ; Alcotest.test_case "malformed answers refuse" `Quick test_malformed_answers_refuse
        ; Alcotest.test_case "inputRequests shape" `Quick test_input_requests_shape
        ; Alcotest.test_case "dry cleanup proceeds and live cleanup asks" `Quick
            test_dry_cleanup_proceeds_and_live_cleanup_asks
        ; Alcotest.test_case "nondestructive continuation refuses" `Quick
            test_nondestructive_continuation_refuses
        ; Alcotest.test_case "answer without state refuses" `Quick
            test_answer_without_state_refuses
        ] );
    ]
