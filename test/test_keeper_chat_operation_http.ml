open Alcotest
open Masc

module Api = Server_dashboard_http_keeper_chat_operations

(* The router judges the Keeper a route names, and the handler serves that
   same one. A blank or escaped-blank first segment is dropped by the route's
   parser, so the name is read from the route and never from the raw path. *)
let test_the_judged_keeper_is_the_served_keeper () =
  List.iter
    (fun path ->
       match Api.get_route path with
       | Some route ->
         check string ("read judges " ^ path) "alpha" (Api.keeper_of_get_route route)
       | None -> fail ("read route did not match: " ^ path))
    [ "/api/v1/keepers/alpha/chat/operations"
    ; "/api/v1/keepers//alpha/chat/operations"
    ; "/api/v1/keepers/%20/alpha/chat/operations/kmsg-1"
    ; "/api/v1/keepers/%09/alpha/chat/direct-requests"
    ; "/api/v1/keepers/%0A/alpha/chat/events"
    ];
  List.iter
    (fun path ->
       match Api.mutation_route path with
       | Some { Api.keeper_name; _ } ->
         check string ("mutation judges " ^ path) "alpha" keeper_name
       | None -> fail ("mutation route did not match: " ^ path))
    [ "/api/v1/keepers/alpha/chat/operations/kmsg-1/cancel"
    ; "/api/v1/keepers//alpha/chat/operations/kmsg-1/edit"
    ; "/api/v1/keepers/%20/alpha/chat/operations/kmsg-1/move-to-end"
    ; "/api/v1/keepers/%0D/alpha/chat/operations/kmsg-1/retry-preparation"
    ]
;;

let test_exact_routes () =
  (match Api.get_route "/api/v1/keepers/alpha/chat/operations" with
   | Some (Api.Operation_list { keeper_name }) ->
     check string "list keeper" "alpha" keeper_name
   | Some _ | None -> fail "operation list route did not match");
  (match Api.get_route "/api/v1/keepers/alpha/chat/operations/kmsg-1" with
   | Some (Api.Operation_exact { keeper_name; raw_operation_id }) ->
     check string "exact keeper" "alpha" keeper_name;
     check string "exact operation" "kmsg-1" raw_operation_id
   | Some _ | None -> fail "exact operation route did not match");
  (match Api.get_route "/api/v1/keepers/alpha/chat/direct-requests" with
   | Some (Api.Direct_requests { keeper_name }) -> check string "direct request receiver" "alpha" keeper_name
   | Some _ | None -> fail "direct request route did not match");
  (match Api.get_route "/api/v1/keepers/alpha/chat/operations/history" with
   | Some (Api.Operation_exact { raw_operation_id; _ }) ->
     check string "existing exact operation ID" "history" raw_operation_id
   | Some _ | None -> fail "direct request history took an existing operation ID");
  (match Api.get_route "/api/v1/keepers/alpha/chat/events" with
   | Some (Api.Chat_events { keeper_name }) ->
     check string "events keeper" "alpha" keeper_name
   | Some _ | None -> fail "chat events route did not match");
  List.iter
    (fun (action, expected) ->
       match
         Api.mutation_route
           ("/api/v1/keepers/alpha/chat/operations/kmsg-1/" ^ action)
       with
       | Some { Api.mutation; _ } ->
         check bool "mutation kind" true (mutation = expected)
       | None -> fail ("mutation route did not match: " ^ action))
    [ "edit", Api.Edit; "move-to-end", Api.Move_to_end; "cancel", Api.Cancel ]
;;

let test_unknown_routes_do_not_match () =
  List.iter
    (fun path ->
       check bool
         ("unknown route rejected: " ^ path)
         true
         (Option.is_none (Api.get_route path)
          && Option.is_none (Api.mutation_route path)))
    [ "/api/v1/keepers/alpha/chat/operations/kmsg-1/retry"
    ; "/api/v1/keepers/alpha/chat/tasks/kmsg-1"
    ; "/api/v1/keepers/alpha/chat/events/kmsg-1"
    ; "/api/v1/keepers/chat/events"
    ]
;;

module E = Keeper_chat_events
module L = Keeper_chat_event_log

(* Seven journaled entries, seq 0..6, ts strictly increasing. *)
let journal : L.journaled_event list =
  [ E.Run_started { run_id = "run-events"; thread_id = "keeper:alpha" }
  ; E.Text_message_start { message_id = "msg-events"; role = E.Assistant }
  ; E.Text_delta {text="one "; response=Server_text}
  ; E.Agent_core_thinking_delta {response={response_generation=0;response_scope=0}; index = 0; delta = "private reasoning" }
  ; E.Text_delta {text="two"; response=Server_text}
  ; E.Text_message_end
  ; E.Run_finished { run_id = "run-events" }
  ]
  |> List.mapi (fun seq event ->
    { L.seq; ts = 1_762_300_000.0 +. (float_of_int seq *. 0.5); event })
;;

(* The journal as the store holds it: one encoded row per line. *)
let rows_of entries =
  String.concat "" (List.map (fun entry -> L.journaled_event_to_string entry ^ "\n") entries)
;;

let rows = rows_of journal
let journal_file = "kmsg-events.jsonl"

(* The only way to build a cursor: the wire spelling the client sends. *)
let at_offset offset =
  match L.page_start_of_wire (Some offset) with
  | Some start -> start
  | None -> failf "offset %d is not a cursor" offset
;;

let served_page ?(start = L.first_row) ~since_seq ~limit rows =
  match L.page_of_rows ~path:journal_file ~since_seq ~start ~limit rows with
  | Ok page -> page
  | Error failure -> fail ("page refused: " ^ L.page_failure_to_string failure)
;;

let page ?(redact_text = Fun.id) ?start ~since_seq ~limit () =
  Api.chat_events_page
    ~operation_id:"kmsg-events"
    ~since_seq
    ~redact_text
    (served_page ?start ~since_seq ~limit rows)
;;

let field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some value -> value
     | None -> fail ("missing field " ^ name))
  | _ -> fail "body is not an object"
;;

let direct_requests_request query =
  Httpun.Request.create `GET ("/api/v1/keepers/receiver/chat/direct-requests?" ^ query)
;;

let allow_direct_request_response ~receiver:_ ~peer:_ = true

let direct_requests_body = function
  | Ok (`OK, body) -> body
  | Ok (status, _) -> failf "unexpected direct request HTTP status %d" (Httpun.Status.to_code status)
  | Error (_, code) -> fail ("unexpected direct request HTTP error: " ^ code)
;;

let check_direct_requests_indexing ~peer = function
  | Ok (`Accepted, `Assoc fields) ->
    check (list string) "indexing contains only public pair identity and schema"
      ["peer"; "receiver"; "schema"] (List.sort String.compare (List.map fst fields));
    check bool "the indexing envelope identifies the requested direction" true
      (List.assoc "schema" fields = `String "masc.keeper_direct_request_indexing.v1"
       && List.assoc "receiver" fields = `String "receiver"
       && List.assoc "peer" fields = `String peer)
  | Ok (status, _) -> failf "expected a direct request indexing envelope, got HTTP %d" (Httpun.Status.to_code status)
  | Error (_, code) -> fail ("expected indexing, got " ^ code)
;;

let test_direct_request_history_checks_both_keepers_before_reading () =
  let no_read ~sender:_ ~before:_ ~limit:_ = fail "unauthorized history opened the store" in
  let can_publish ~receiver:_ ~peer:_ = fail "a refused request reached the response check" in
  List.iter
    (fun can_read ->
      match
        Api.For_testing.direct_requests_page_of_request ~receiver:"receiver" ~can_read ~can_publish ~read:no_read
          (direct_requests_request "peer=sender")
      with
      | Error (`Forbidden, "operation_forbidden") -> ()
      | Error (_, code) -> fail ("unexpected public error: " ^ code)
      | Ok _ -> fail "an unauthorized direction returned a page")
    [String.equal "receiver"; String.equal "sender"; (fun _ -> false)];
  match
    Api.For_testing.direct_requests_page_of_request ~receiver:"receiver" ~can_read:(fun _ -> true)
      ~can_publish ~read:no_read (direct_requests_request "peer=..%2Fother")
  with
  | Error (`Bad_request, "invalid_input") -> ()
  | Error (_, code) -> fail ("unexpected public error: " ^ code)
  | Ok _ -> fail "invalid peer name returned a page"
;;

let test_direct_request_history_publishes_bounded_metadata_and_pair_cursor () =
  let module H = Keeper_direct_request_history in
  let module Index = Server_keeper_direct_request_index in
  let module Operation = Keeper_owner.Chat_operation in
  let operation_id =
    match Operation.Operation_id.of_string "kmsg-recorded" with
    | Ok id -> id
    | Error detail -> fail detail
  in
  let cursor : H.cursor = { created_at = 101.125; operation_id } in
  let read ~sender ~before ~limit =
    check string "peer is passed as the typed sender" "sender"
      (Keeper_identity.Keeper_id.to_string sender);
    check bool "page is bounded" true (limit > 0);
    match before with
    | None ->
      let entry : H.entry = { cursor; state = Operation.State_name.Succeeded; completed_at = Some 105. } in
      Ok (Index.Page { entries = [entry]; next_cursor = Some cursor })
    | Some before ->
      check bool "page retains the original admission time and operation ID" true (before = cursor);
      Ok (Index.Page { entries = []; next_cursor = None })
  in
  let serve ?(receiver = "receiver") ~read query =
    Api.For_testing.direct_requests_page_of_request ~receiver ~can_read:(fun _ -> true)
      ~can_publish:allow_direct_request_response ~read
      (direct_requests_request query)
  in
  let first = serve ~read "peer=sender" |> direct_requests_body in
  check bool "direction is explicit on the wire" true
    (field "peer" first = `String "sender" && field "receiver" first = `String "receiver");
  (match field "requests" first with
   | `List [`Assoc fields] ->
     check (list string) "only safe metadata is returned"
       ["created_at"; "operation_id"; "settled_at"; "state"]
       (List.map fst fields |> List.sort String.compare);
     check bool "status and terminal time come from the recorded row" true
       (List.assoc "state" fields = `String "Succeeded"
        && List.assoc "settled_at" fields = `Float 105.)
   | _ -> fail "expected one request");
  let token =
    match field "next_cursor" first with `String token -> token | _ -> fail "cursor missing"
  in
  let query = "peer=sender&cursor=" ^ token in
  let indexing ~sender:_ ~before ~limit:_ =
    check bool "indexing receives the existing verified cursor" true (before = Some cursor);
    Ok Index.Indexing
  in
  serve ~read:indexing query |> check_direct_requests_indexing ~peer:"sender";
  let next = serve ~read query |> direct_requests_body in
  check bool "exhaustion is an empty page and a null cursor" true
    (field "requests" next = `List [] && field "next_cursor" next = `Null);
  let no_read ~sender:_ ~before:_ ~limit:_ = fail "mismatched cursor opened the store" in
  List.iter
    (fun (receiver, query) ->
      match serve ~receiver ~read:no_read query with
      | Error (`Bad_request, "invalid_input") -> ()
      | Error (_, code) -> fail ("unexpected public error: " ^ code)
      | Ok _ -> fail "invalid cursor was accepted")
    [ "receiver", "peer=other&cursor=" ^ token
    ; "other", "peer=sender&cursor=" ^ token
    ; "receiver", "peer=sender&cursor=!"
    ]
;;

let test_direct_request_history_rechecks_authority_after_the_read () =
  let module Index = Server_keeper_direct_request_index in
  let run_with_revocation label result revoked =
    let revoked_after_admission = ref None in
    let can_read keeper = !revoked_after_admission <> Some keeper in
    let can_publish ~receiver ~peer =
      check string "response checks the original receiver" "receiver" receiver;
      check string "response checks the original peer" "sender" peer;
      check bool "response check follows the pending read" true (Option.is_some !revoked_after_admission);
      can_read receiver && can_read peer
    in
    let read ~sender:_ ~before:_ ~limit:_ =
      revoked_after_admission := Some revoked;
      result
    in
    match
      Api.For_testing.direct_requests_page_of_request ~receiver:"receiver" ~can_read ~can_publish ~read
        (direct_requests_request "peer=sender")
    with
    | Error (`Forbidden, "operation_forbidden") -> ()
    | Error (_, code) -> failf "%s returned %s after revocation" label code
    | Ok _ -> failf "%s was disclosed after revocation" label
  in
  let ready = Index.Page { entries = []; next_cursor = None } in
  List.iter
    (fun revoked ->
      run_with_revocation "ready page" (Ok ready) revoked;
      run_with_revocation "indexing response" (Ok Index.Indexing) revoked;
      run_with_revocation "store error" (Error (Keeper_chat_operation_store.Store_unavailable "fixture")) revoked)
    ["receiver"; "sender"]
;;

let seqs body =
  match field "events" body with
  | `List events ->
    List.map
      (fun event ->
         match field "seq" event with
         | `Int seq -> seq
         | _ -> fail "event seq is not an int")
      events
  | _ -> fail "events is not a list"
;;

let int_field name body =
  match field name body with
  | `Int value -> value
  | _ -> fail (name ^ " is not an int")
;;

let bool_field name body =
  match field name body with
  | `Bool value -> value
  | _ -> fail (name ^ " is not a bool")
;;

(* A page asked for from the first row with a held seq finds where to start
   by bisecting the rows rather than decoding each one it skips. It must
   serve exactly what a row-by-row skip serves, for every held seq and
   limit, blank rows included: rows past the seq up to the limit, whether
   more follow, and the offset of the last row served or, on an empty page,
   of the last row skipped. *)
let test_a_held_seq_without_an_offset_serves_what_a_row_by_row_skip_serves () =
  let pieces =
    List.mapi
      (fun index entry ->
         let blanks = if index mod 3 = 1 then "\n   \n" else "" in
         blanks, L.journaled_event_to_string entry ^ "\n")
      journal
  in
  let rows = String.concat "" (List.map (fun (blanks, row) -> blanks ^ row) pieces) in
  let row_ends =
    List.fold_left
      (fun (offset, ends) (blanks, row) ->
         let row_end = offset + String.length blanks + String.length row in
         row_end, row_end :: ends)
      (0, [])
      pieces
    |> snd
    |> List.rev
    |> Array.of_list
  in
  let journal_length = List.length journal in
  List.iter
    (fun held ->
       List.iter
         (fun limit ->
            let page = served_page ~since_seq:(L.After_seq held) ~limit rows in
            let past = List.filter (fun seq -> seq > held) (List.init journal_length Fun.id) in
            let served = List.filteri (fun index _ -> index < limit) past in
            let expected_offset =
              match List.rev served with
              | last :: _ -> row_ends.(last)
              | [] -> if held >= 0 then row_ends.(min held (journal_length - 1)) else 0
            in
            let label what = Printf.sprintf "held %d, limit %d: %s" held limit what in
            check (list int) (label "seqs")
              served
              (List.map (fun (entry : L.journaled_event) -> entry.seq) page.L.events);
            check bool (label "has more") (List.length past > limit) page.L.has_more;
            check int (label "next offset") expected_offset page.L.next_offset)
         (List.init (journal_length + 1) (fun index -> index + 1)))
    (List.init (journal_length + 2) (fun index -> index - 1))
;;

(* A corrupt row fails only a page that reads it. A probe that lands on it
   cannot say which side of the held seq it is on, so the page reads on row by
   row from what the bisection had settled: a page whose last row, and the
   row after it that decides [has_more], come before the corrupt row is
   served, and a page that reaches it fails. *)
let test_a_corrupt_row_fails_only_a_first_row_page_that_reads_it () =
  let upto_four, past_four =
    List.partition (fun (entry : L.journaled_event) -> entry.seq <= 4) journal
  in
  let rows = rows_of upto_four ^ "this complete row is not an envelope\n" ^ rows_of past_four in
  List.iter
    (fun held ->
       let page = served_page ~since_seq:(L.After_seq held) ~limit:(3 - held) rows in
       check (list int)
         (Printf.sprintf "held %d: the rows up to seq 3" held)
         (List.init (3 - held) (fun index -> held + 1 + index))
         (List.map (fun (entry : L.journaled_event) -> entry.seq) page.L.events);
       check bool (Printf.sprintf "held %d: seq 4 says more follow" held) true page.L.has_more)
    [ 0; 1; 2 ];
  match L.page_of_rows ~path:journal_file ~since_seq:(L.After_seq 3) ~start:L.first_row ~limit:1 rows with
  | Error (L.Page_corrupt _) -> ()
  | Error failure -> fail ("wrong refusal: " ^ L.page_failure_to_string failure)
  | Ok _ -> fail "a page that reads the corrupt row was served"
;;

(* The skip is bisected, so a page near the end of a long journal decodes a
   handful of rows, not the journal. Decoding every row allocates many times
   the journal's length; the budget is its length once. *)
let test_a_held_seq_near_the_end_of_a_long_journal_decodes_a_handful_of_rows () =
  let length = 20_000 in
  let rows =
    rows_of
      (List.init length (fun seq ->
         { L.seq; ts = 1_762_300_000.0 +. float_of_int seq; event = E.Text_delta {text="x"; response=Server_text} }))
  in
  let held = length - 5 in
  let before = Gc.allocated_bytes () in
  let page = served_page ~since_seq:(L.After_seq held) ~limit:L.page_max_limit rows in
  let allocated = Gc.allocated_bytes () -. before in
  check (list int) "the rows past the held seq" [ held + 1; held + 2; held + 3; held + 4 ]
    (List.map (fun (entry : L.journaled_event) -> entry.seq) page.L.events);
  let budget = float_of_int (String.length rows) in
  if allocated > budget
  then
    failf "a page past seq %d allocated %.0f bytes, over the %.0f byte budget" held
      allocated budget
;;

let test_chat_events_page_walks_by_seq () =
  let first = page ~since_seq:L.Whole_turn ~limit:3 () in
  check string
    "schema"
    "masc.keeper_chat_events.v2"
    (match field "schema" first with `String s -> s | _ -> "");
  check string
    "operation id"
    "kmsg-events"
    (match field "operation_id" first with `String s -> s | _ -> "");
  check (list int) "first page seqs" [ 0; 1; 2 ] (seqs first);
  check bool "first page has more" true (bool_field "has_more" first);
  check int "cursor is the last seq served" 2 (int_field "next_since_seq" first);
  let second = page ~since_seq:(L.After_seq (int_field "next_since_seq" first)) ~limit:3 () in
  check (list int) "second page continues without gap or repeat" [ 3; 4; 5 ] (seqs second);
  check bool "second page has more" true (bool_field "has_more" second);
  let third = page ~since_seq:(L.After_seq (int_field "next_since_seq" second)) ~limit:3 () in
  check (list int) "third page is the tail" [ 6 ] (seqs third);
  check bool "tail has no more" false (bool_field "has_more" third);
  check int "tail cursor" 6 (int_field "next_since_seq" third);
  let empty = page ~since_seq:(L.After_seq 6) ~limit:3 () in
  check (list int) "past the end is empty" [] (seqs empty);
  check bool "empty page has no more" false (bool_field "has_more" empty);
  check int
    "an empty page hands the caller's cursor back unchanged"
    6
    (int_field "next_since_seq" empty);
  let nothing = page ~since_seq:L.Whole_turn ~limit:3 () in
  check (list int) "a whole-turn page starts at seq 0" [ 0; 1; 2 ] (seqs nothing);
  (* An empty page for the whole journal has no seq to hand back, and a
     response field cannot be absent the way the request's was: it is null,
     which a client reads as the whole journal again. *)
  check bool
    "an empty whole-journal page hands back null"
    true
    (field
       "next_since_seq"
       (Api.chat_events_page
          ~operation_id:"kmsg-events"
          ~since_seq:L.Whole_turn
          ~redact_text:Fun.id
          (L.empty_page L.first_row))
     = `Null);
  check int
    "an empty page from the first row hands back offset 0"
    0
    (int_field
       "next_since_offset"
       (Api.chat_events_page
          ~operation_id:"kmsg-events"
          ~since_seq:L.Whole_turn
          ~redact_text:Fun.id
          (L.empty_page L.first_row)))
;;

(* The pages a client reads by feeding both cursors back are the journal
   filtered past the position it started from: no row twice, none missing,
   and each page starts where the page before ended in the bytes. *)
let test_chat_events_page_walks_by_offset () =
  let seqs_of entries = List.map (fun (entry : L.journaled_event) -> entry.seq) entries in
  let walk ~since_seq =
    let rec next ~since_seq ~start acc =
      let body = page ~start ~since_seq ~limit:3 () in
      let acc = List.rev_append (seqs body) acc in
      let next_since_seq =
        match field "next_since_seq" body with
        | `Int seq -> L.After_seq seq
        | `Null -> L.Whole_turn
        | _ -> fail "next_since_seq is neither an int nor null"
      in
      let start = at_offset (int_field "next_since_offset" body) in
      if bool_field "has_more" body
      then next ~since_seq:next_since_seq ~start acc
      else List.rev acc
    in
    next ~since_seq ~start:L.first_row []
  in
  check (list int)
    "a walk from the whole journal serves every row once"
    (seqs_of journal)
    (walk ~since_seq:L.Whole_turn);
  check (list int)
    "a walk from a held seq serves the rows past it once"
    (seqs_of (List.filter (fun (entry : L.journaled_event) -> entry.seq > 1) journal))
    (walk ~since_seq:(L.After_seq 1));
  let first = page ~since_seq:L.Whole_turn ~limit:3 () in
  check int
    "the first page ends in the bytes after its last row"
    (String.length (rows_of (List.filteri (fun index _ -> index < 3) journal)))
    (int_field "next_since_offset" first);
  let last = page ~since_seq:L.Whole_turn ~limit:L.page_max_limit () in
  check int
    "a page to the end hands back the end of the rows"
    (String.length rows)
    (int_field "next_since_offset" last);
  check bool
    "the wire spells the first row as an absent offset"
    true
    (L.page_start_of_wire None = Some L.first_row
     && L.page_start_to_wire (at_offset 0) = Some 0
     && Option.is_none (L.page_start_of_wire (Some (-1))))
;;

(* A page decodes the rows it serves and the one after, not the rest: a
   corrupt row further down fails only the page that reaches it. A cursor the
   rows cannot place is refused by its own name. *)
let test_chat_events_page_refuses_what_it_cannot_place () =
  let with_corrupt_tail = rows ^ "this complete row is not an envelope\n" in
  check (list int)
    "a page before the corrupt row is served"
    [ 0; 1; 2 ]
    (List.map
       (fun (entry : L.journaled_event) -> entry.seq)
       (served_page ~since_seq:L.Whole_turn ~limit:3 with_corrupt_tail).events);
  let refused ~since_seq ~start ~limit rows =
    match L.page_of_rows ~path:journal_file ~since_seq ~start ~limit rows with
    | Ok page ->
      failf "a page was served with %d events" (List.length page.L.events)
    | Error failure -> failure
  in
  check bool
    "the page that reaches the corrupt row is corrupt"
    true
    (match
       refused
         ~since_seq:(L.After_seq 5)
         ~start:(at_offset (String.length (rows_of (List.filteri (fun index _ -> index < 6) journal))))
         ~limit:3
         with_corrupt_tail
     with
     | L.Page_corrupt _ -> true
     | L.Page_offset_past_rows _ | L.Page_offset_inside_row _ | L.Page_cursor_mismatch _
     | L.Page_limit_not_positive _ | L.Page_unsupported_version _ ->
       false);
  check bool
    "an offset inside a row is refused"
    true
    (match refused ~since_seq:L.Whole_turn ~start:(at_offset 1) ~limit:3 rows with
     | L.Page_offset_inside_row 1 -> true
     | L.Page_offset_inside_row _ | L.Page_offset_past_rows _ | L.Page_cursor_mismatch _
     | L.Page_limit_not_positive _ | L.Page_corrupt _ | L.Page_unsupported_version _ -> false);
  check bool
    "an offset past the rows is refused"
    true
    (match
       refused
         ~since_seq:L.Whole_turn
         ~start:(at_offset (String.length rows + 1))
         ~limit:3
         rows
     with
     | L.Page_offset_past_rows { offset; rows_end } ->
       offset = String.length rows + 1 && rows_end = String.length rows
     | L.Page_offset_inside_row _ | L.Page_cursor_mismatch _ | L.Page_limit_not_positive _
     | L.Page_corrupt _ | L.Page_unsupported_version _ -> false);
  let first = page ~since_seq:L.Whole_turn ~limit:3 () in
  let mismatch ~since_seq ~start =
    match refused ~since_seq ~start ~limit:3 rows with
    | L.Page_cursor_mismatch mismatch -> mismatch
    | L.Page_offset_past_rows _ | L.Page_offset_inside_row _ | L.Page_limit_not_positive _
    | L.Page_corrupt _ | L.Page_unsupported_version _ ->
      fail "a cursor pair was not refused as a mismatch"
  in
  (* The offset is behind its seq: the rows between them are ones the client
     already holds, so the page would serve them twice. *)
  check bool
    "an offset paired with a seq from a later page is refused"
    true
    (match
       mismatch
         ~since_seq:(L.After_seq 5)
         ~start:(at_offset (int_field "next_since_offset" first))
     with
     | L.Row_at_offset_not_past_held_seq { since_seq; row_seq; _ } ->
       since_seq = 5 && row_seq = 3
     | L.Row_before_offset_past_held_seq _ | L.Offset_without_held_seq _ -> false);
  (* The offset is ahead of its seq: rows 3, 4 and 5 lie between the two and
     nothing would ever serve them. Refused, not served from seq 6. *)
  check bool
    "an offset ahead of its seq is refused instead of skipping the rows between"
    true
    (match
       mismatch
         ~since_seq:(L.After_seq 2)
         ~start:
           (at_offset
              (String.length (rows_of (List.filteri (fun index _ -> index < 6) journal))))
     with
     | L.Row_before_offset_past_held_seq { offset; since_seq; row_seq } ->
       offset
       = String.length (rows_of (List.filteri (fun index _ -> index < 6) journal))
       && since_seq = 2
       && row_seq = 5
     | L.Row_at_offset_not_past_held_seq _ | L.Offset_without_held_seq _ -> false);
  (* The whole journal starts at the first row; an offset beside it places
     nothing, and would silently skip whatever lies before it. *)
  check bool
    "an offset with no held seq is refused"
    true
    (match
       mismatch
         ~since_seq:L.Whole_turn
         ~start:(at_offset (int_field "next_since_offset" first))
     with
     | L.Offset_without_held_seq offset ->
       offset = int_field "next_since_offset" first
     | L.Row_before_offset_past_held_seq _ | L.Row_at_offset_not_past_held_seq _ -> false);
  check bool
    "a page of no rows is refused rather than never advancing"
    true
    (match refused ~since_seq:L.Whole_turn ~start:L.first_row ~limit:0 rows with
     | L.Page_limit_not_positive 0 -> true
     | L.Page_limit_not_positive _ | L.Page_offset_past_rows _
     | L.Page_offset_inside_row _ | L.Page_cursor_mismatch _ | L.Page_corrupt _ | L.Page_unsupported_version _ -> false)
;;

(* An empty page still hands back a pair: the offset moves past every row it
   skipped, so feeding both cursors back reads what the journal grew. Before,
   a page that skipped the whole journal handed back offset 0 beside the held
   seq, and the same reader refused that pair as a mismatch. *)
let test_an_empty_page_hands_back_a_pair_it_accepts () =
  let held = List.length journal - 1 in
  let empty = page ~since_seq:(L.After_seq held) ~limit:3 () in
  check (list int) "the page is empty" [] (seqs empty);
  check int
    "the offset moved past every row it skipped"
    (String.length rows)
    (int_field "next_since_offset" empty);
  let appended =
    { L.seq = held + 1
    ; ts = 1_762_400_000.0
    ; event = E.Text_delta {text="after the empty page"; response=Server_text}
    }
  in
  let grown = rows ^ L.journaled_event_to_string appended ^ "\n" in
  let next =
    Api.chat_events_page
      ~operation_id:"kmsg-events"
      ~since_seq:(L.After_seq held)
      ~redact_text:Fun.id
      (served_page
         ~start:(at_offset (int_field "next_since_offset" empty))
         ~since_seq:(L.After_seq held)
         ~limit:3
         grown)
  in
  check (list int) "the pair reads the row appended after it" [ held + 1 ] (seqs next)
;;

(* The route's own path: the query is read once and the whole of it reaches
   the page, so a cursor cannot be parsed and then left out. *)
let test_the_route_reads_both_cursors_from_the_query () =
  let request query =
    Httpun.Request.create `GET ("/api/v1/keepers/alpha/chat/events?" ^ query)
  in
  let served query rows =
    match
      Api.For_testing.events_page_of_request ~path:journal_file (request query) rows
    with
    | Ok body -> body
    | Error (_status, code) -> failf "the route refused the query: %s" code
  in
  let after_two =
    String.length (rows_of (List.filteri (fun index _ -> index < 3) journal))
  in
  check (list int)
    "a query with both cursors serves the rows after them"
    [ 3; 4 ]
    (seqs
       (served
          (Printf.sprintf
             "operation_id=kmsg-events&since_seq=2&since_offset=%d&limit=2"
             after_two)
          rows));
  check (list int)
    "the same seq without the offset serves the same rows"
    [ 3; 4 ]
    (seqs (served "operation_id=kmsg-events&since_seq=2&limit=2" rows));
  let refused query rows =
    match
      Api.For_testing.events_page_of_request ~path:journal_file (request query) rows
    with
    | Ok _ -> fail "a page was served for a query that cannot be placed"
    | Error (status, code) -> status, code
  in
  check bool
    "a mismatched pair is a 400 naming the cursor"
    true
    (refused
       (Printf.sprintf
          "operation_id=kmsg-events&since_seq=5&since_offset=%d&limit=2"
          after_two)
       rows
     = (`Bad_request, "cursor_mismatch"));
  check bool
    "an offset inside a row is a 400 naming the cursor"
    true
    (refused "operation_id=kmsg-events&since_seq=0&since_offset=1&limit=2" rows
     = (`Bad_request, "since_offset_inside_row"));
  check bool
    "an offset past the rows is a 400 naming the cursor"
    true
    (refused
       (Printf.sprintf
          "operation_id=kmsg-events&since_seq=0&since_offset=%d&limit=2"
          (String.length rows + 1))
       rows
     = (`Bad_request, "since_offset_past_rows"));
  check bool
    "a held offset against a journal with no rows yet is refused, not echoed"
    true
    (refused "operation_id=kmsg-events&since_seq=0&since_offset=40&limit=2" ""
     = (`Bad_request, "since_offset_past_rows"))
;;

(* The response is the journal as written: each element is the stage-1
   envelope, reasoning delta included. *)
let test_chat_events_are_the_journal_lines () =
  let body = page ~since_seq:L.Whole_turn ~limit:Keeper_chat_event_log.page_default_limit () in
  (match field "events" body with
   | `List events ->
     check int "every entry served" (List.length journal) (List.length events);
     List.iter2
       (fun served (entry : L.journaled_event) ->
          check bool
            (Printf.sprintf "seq %d served exactly as journaled" entry.seq)
            true
            (Yojson.Safe.equal served (L.journaled_event_to_json entry)))
       events
       journal
   | _ -> fail "events is not a list");
  (match field "events" body with
   | `List events ->
     let thinking =
       List.find_opt (fun event -> int_field "seq" event = 3) events
       |> Option.map (fun event -> field "delta" (field "event" event))
     in
     check bool
       "the reasoning delta is served verbatim"
       true
       (match thinking with
        | Some (`String delta) -> String.equal delta "private reasoning"
        | Some _ | None -> false)
   | _ -> fail "events is not a list");
  check bool
    "limit ceiling is above the default"
    true
    (Keeper_chat_event_log.page_max_limit > Keeper_chat_event_log.page_default_limit)
;;

(* The served lines pass through the caller's redaction; the journal line
   itself is untouched. *)
let mask_private text =
  if Astring.String.is_infix ~affix:"private" text then "[REDACTED]" else text
;;

let test_chat_events_are_redacted_per_line () =
  let body =
    page
      ~redact_text:mask_private
      ~since_seq:L.Whole_turn
      ~limit:Keeper_chat_event_log.page_default_limit
      ()
  in
  match field "events" body with
  | `List events ->
    let served =
      List.find_opt (fun event -> int_field "seq" event = 3) events
      |> Option.map (fun event -> field "delta" (field "event" event))
    in
    check bool
      "the reasoning delta is served redacted"
      true
      (match served with
       | Some (`String delta) -> String.equal delta "[REDACTED]"
       | Some _ | None -> false);
    check bool
      "redaction is at serving, not in the journal line"
      true
      (Yojson.Safe.to_string (L.journaled_event_to_json (List.nth journal 3))
       |> Astring.String.is_infix ~affix:"private reasoning")
  | _ -> fail "events is not a list"
;;

let test_missing_journal_is_classified_by_the_row () =
  let classify = Api.classify_missing_journal in
  check bool "no row is an unknown operation" true (classify None = Api.Unknown_operation);
  check bool
    "a queued row has nothing journaled yet"
    true
    (classify (Some Keeper_owner.Chat_operation.Queued) = Api.Nothing_journaled_yet);
  check bool
    "a running row has nothing journaled yet"
    true
    (classify (Some (Keeper_owner.Chat_operation.Running { started_at = 1.0 }))
     = Api.Nothing_journaled_yet);
  check bool
    "a succeeded row with no journal is a settled operation without one"
    true
    (classify
       (Some
          (Keeper_owner.Chat_operation.Succeeded
             { completed_at = 2.0; outcome_ref = "outcome-1" }))
     = Api.No_journal_for_settled_operation);
  check bool
    "a cancelled row with no journal is a settled operation without one"
    true
    (classify (Some (Keeper_owner.Chat_operation.Cancelled { completed_at = 2.0 }))
     = Api.No_journal_for_settled_operation);
  (* The server cannot tell a retention prune from an append that never
     created the file, so the message names the operation and its ended
     state and claims no cause. *)
  let message =
    Api.For_testing.no_journal_for_settled_operation_message ~operation_id:"kmsg-gone"
  in
  check bool
    "the message names the operation"
    true
    (Astring.String.is_infix ~affix:"kmsg-gone" message);
  List.iter
    (fun claim ->
       check bool
         ("the message does not claim a cause: " ^ claim)
         false
         (Astring.String.is_infix ~affix:claim message))
    [ "retention"; "aged"; "prune" ]
;;

(* F3 from the adversarial review: pin the permission through the same
   authorizer the router runs, not only the table. Worker holds CanReadState,
   which reads operations; the events log is CanAdmin. *)
let temp_base prefix =
  let path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))
  in
  Unix.mkdir path 0o700;
  path
;;

let test_direct_request_index_reads_durable_history () =
  let module History = Keeper_direct_request_history in
  let module Index = Server_keeper_direct_request_index in
  let store_ok = function
    | Ok result -> result
    | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
  in
  Eio_main.run (fun env ->
    let previous_fs = Fs_compat.get_fs_opt () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let base_path = temp_base "keeper-direct-request-index" in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree base_path;
      match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ())
      (fun () ->
        Eio.Switch.run (fun sw ->
          let config = Workspace.default_config base_path in
          let receiver = "receiver" in
          let index = Index.create ~sw in
          let read ~sender ~before ~limit = Index.read index ~config ~receiver ~sender ~before ~limit in
          let serve ?(can_read = fun _ -> true) query =
            Api.For_testing.direct_requests_page_of_request ~receiver ~can_read
              ~can_publish:allow_direct_request_response ~read
              (direct_requests_request query)
          in
          let initial = serve "peer=sender" |> direct_requests_body in
          check bool "an absent ledger returns an authoritative empty page" true
            (field "requests" initial = `List [] && field "next_cursor" initial = `Null);
          let path = store_ok (History.storage_path ~config ~receiver) in
          check bool "an empty read did not create a ledger" false (Sys.file_exists path);
          Fs_compat.mkdir_p (Filename.dirname path);
          let store = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
          Fun.protect ~finally:(fun () -> store_ok (Keeper_chat_operation_store.close store)) (fun () ->
            let continuation_channel =
              match Keeper_continuation_channel.keeper ~keeper_name:"sender" with
              | Ok channel -> channel
              | Error detail -> fail detail
            in
            let source =
              match Keeper_chat_operation_payload.source_to_json ~submitted_by:"sender"
                ~thread_id:"keeper:receiver" ~continuation_channel ~surface:Surface_ref.Agent
                ~channel:"agent" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
                ~conversation_id:None ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
                ~sender_keeper:(Keeper_identity.Keeper_id.of_string "sender")
                ~user_row_origin:Keeper_chat_store.Needs_append with
              | Ok source -> source
              | Error detail -> fail detail
            in
            let submit n =
              let operation_id =
                match Keeper_chat_operation.Operation_id.of_string (Printf.sprintf "recorded-%02d" n) with
                | Ok id -> id
                | Error detail -> fail detail
              in
              ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:(100. +. float_of_int n) ~operation_id ~source
                ~input:(`Assoc ["text", `String "private request body"])) : Keeper_chat_operation_queue.admission)
            in
            let requests body = match field "requests" body with
              | `List entries -> entries
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
                fail "requests is not a list"
            in
            let clock = Eio.Stdenv.clock env in
            let rec wait_ready query =
              match serve query with
              | Ok (`Accepted, _) -> Eio.Time.sleep clock 0.001; wait_ready query
              | outcome -> direct_requests_body outcome
            in
            let ready query = Eio.Time.with_timeout_exn clock 5.0 (fun () -> wait_ready query) in
            List.init 41 Fun.id |> List.iter submit;
            serve "peer=sender" |> check_direct_requests_indexing ~peer:"sender";
            (match serve ~can_read:(String.equal receiver) "peer=sender" with
             | Error (`Forbidden, "operation_forbidden") -> ()
             | Error (_, code) -> fail ("unexpected permission error: " ^ code)
             | Ok _ -> fail "a receiver-only caller learned the index state");
            let first = ready "peer=sender" in
            let first_rows = requests first in
            check int "the real journal serves one bounded page" 40 (List.length first_rows);
            (match first_rows with
             | first :: _ ->
               check bool "the real typed source supplies the latest matching request" true
                 (field "operation_id" first = `String "recorded-40"
                  && field "state" first = `String "Queued")
             | [] -> fail "first page was empty");
            let cursor = match field "next_cursor" first with
              | `String cursor -> cursor
              | _ -> fail "the real journal did not produce a cursor"
            in
            let query = "peer=sender&cursor=" ^ cursor in
            submit 41;
            serve query |> check_direct_requests_indexing ~peer:"sender";
            let next = ready query in
            check bool "the same cursor keeps its page after catch-up" true
              (List.map (field "operation_id") (requests next) = [`String "recorded-00"]
               && field "next_cursor" next = `Null);
            let no_match = serve "peer=other" |> direct_requests_body in
            check bool "complete coverage for an unmatched peer is an empty page" true
              (requests no_match = [] && field "next_cursor" no_match = `Null)))))
;;

let test_side_questions_stay_separate_after_reopen () =
  let module Body = Server_keeper_chat_operation_input in
  let module Input = Keeper_chat_operation_payload in
  let module Store = Keeper_chat_operation_store in
  let module Queue = Keeper_chat_operation_queue in
  let get = function Ok value -> value | Error detail -> fail detail in
  let stored = function Ok value -> value | Error error -> fail (Store.error_to_string error) in
  let operator = match Authz_types.User_id.of_string "user-9" with
    | Ok user -> user | Error _ -> fail "invalid test user" in
  let keeper_name = "receiver" in
  let parse id fields =
    `Assoc (["request_id", `String id; "name", `String keeper_name; "message", `String "Status?"] @ fields)
    |> Yojson.Safe.to_string
    |> Server_keeper_chat_request.parse_keeper_chat_stream_request
         ~media_store:(Agent_core.History.Memory_store.create ())
    |> get
  in
  let question id = parse id ["reply_mode", `String "side_question"] in
  let first = question "one" in
  let instructions =
    match Server_keeper_chat_request.turn_instructions_for_request first with
    | Some text when String.trim text <> "" -> text
    | Some _ | None -> fail "the requested reply style was not resolved" in
  (* A custom client can ask for exactly the same wording. Its request
     still belongs to the normal composer. *)
  let ordinary id = parse id ["turn_instructions", `String instructions] in
  let source = get (Body.operation_source_of_payload first
      ~thread_id:(Ag_ui.keeper_thread_id keeper_name)
      ~principal:(Authz_types.Principal.Human operator)
      ~person:(Body.Writer operator) ~user_row_origin:Keeper_chat_store.Needs_append) in
  let base_path = temp_base "chat-side-questions" in
  let with_store f =
    let path = Filename.concat base_path "operations.sqlite" in
    let store = stored (Store.open_or_create ~path) in
    Fun.protect ~finally:(fun () -> stored (Store.close store)) (fun () -> f store) in
  let submit store (payload : Server_keeper_chat_request.keeper_chat_stream_request) =
    stored (Queue.submit store ~now:100. ~operation_id:payload.request_id ~source
      ~input:(Body.operation_input_of_payload payload)) in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    with_store (fun store ->
      List.iter (fun payload ->
        match submit store payload with
        | Queue.Accepted _ -> ()
        | Existing _ -> fail "expected a new operation")
        [ first; question "two"; ordinary "btw-three"; ordinary "four" ]);
    with_store (fun store ->
      (match submit store first with
       | Queue.Existing _ -> ()
       | Accepted _ -> fail "reopening submitted the question twice");
      match stored (Queue.list_queued store ~after_sequence:None ~limit:10) with
      | [a; b; c; d] ->
          let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
          let queued operation =
            Api.For_testing.public_operation_json ~redaction operation
            |> field "input" |> Input.input_of_json |> get in
          check bool "the panel receives its exact mode after reloading" true
            ((queued a).guidance = Input.Side_question && (queued b).guidance = Input.Side_question);
          check bool "custom instructions stay ordinary despite the id and text" true
            ((queued c).guidance = Input.Ordinary (Some instructions));
          let batched head rest =
            Option.is_some (get (Keeper_chat_operation_batch.select head (head :: rest))) in
          check bool "two questions each own their answer" false (batched a [b]);
          check bool "an ordinary turn stops at a question" false (batched c [a]);
          check bool "ordinary messages can still share a turn" true (batched c [d])
      | _ -> fail "four requests must survive the reopen"))
;;

let test_public_operation_source_integrity_tracks_actual_redaction () =
  let base_path = temp_base "keeper-source-integrity" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let secret_files =
      List.mapi (fun index secret ->
        let path = Filename.concat base_path (Printf.sprintf "identity-secret-%d" index) in
        Out_channel.with_open_bin path (fun out -> output_string out (secret ^ "\n"));
        path)
        [ "orchid river seventy nine"; "[redacted]" ] in
    let redaction = Keeper_secret_redaction.snapshot_with_additional_secret_files
        ~redact_identity_scalars:true ~additional_secret_files:secret_files
        ~base_path ~keeper_name:"receiver" in
    let marker_secret_file = Filename.concat base_path "marker-secret" in
    Out_channel.with_open_bin marker_secret_file (fun out ->
      output_string out "[REDACTED]\n");
    let marker_redaction = Keeper_secret_redaction.snapshot_with_additional_secret_files
        ~redact_identity_scalars:true ~additional_secret_files:[marker_secret_file]
        ~base_path ~keeper_name:"receiver" in
    let source_with_reply ~sender ~submitted_by ~reply_to =
      let sender_keeper = Keeper_identity.Keeper_id.of_string sender in
      let continuation_channel = match Keeper_continuation_channel.keeper ~keeper_name:reply_to with
        | Ok route -> route | Error detail -> fail detail in
      match Keeper_chat_operation_payload.source_to_json ~submitted_by
              ~thread_id:"keeper:receiver" ~continuation_channel
              ~surface:Surface_ref.Agent ~channel:"agent" ~channel_user_id:""
              ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
              ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
              ~sender_keeper ~user_row_origin:Keeper_chat_store.Needs_append with
      | Ok source -> source | Error detail -> fail detail in
    let source ~sender ~submitted_by =
      source_with_reply ~sender ~submitted_by ~reply_to:"sender" in
    let operation source : Keeper_owner.Chat_operation.t =
      let operation_id = match Keeper_owner.Chat_operation.Operation_id.of_string "peer-integrity" with
        | Ok id -> id | Error detail -> fail detail in
      { operation_id; batch_membership=None; admission_digest="admission";
        execution_digest="execution"; sequence=1L; source; input=None;
        state=Queued; created_at=100. } in
    let project ~redaction source =
      Api.For_testing.public_operation_json ~redaction (operation source) in
    let integrity json = Yojson.Safe.Util.(json |> member "source_integrity" |> to_string) in
    let ordinary = source ~sender:"alice" ~submitted_by:"sender" in
    let receipt mutation state =
      let route : Api.mutation_route =
        { keeper_name = "alpha"; raw_operation_id = "peer-integrity"; mutation } in
      Api.For_testing.public_mutation_json ~redaction route { (operation ordinary) with state }
    in
    let moved = receipt Api.Move_to_end Keeper_owner.Chat_operation.Queued in
    let cancelled = receipt Api.Cancel (Keeper_owner.Chat_operation.Cancelled { completed_at = 102. }) in
    List.iter (fun (body, action, state) ->
      let text key = Yojson.Safe.Util.(body |> member key |> to_string) in
      check string "Keeper affected by the write" "alpha" (text "keeper_name");
      check string "operation returned by the store" "peer-integrity" (text "operation_id");
      check string "queue action" action (text "mutation");
      check string "resulting state" state (text "state");
      check string "source projection survives" "intact" (integrity body))
      [ moved, "move_to_end", "Queued"; cancelled, "cancel", "Cancelled" ];
    check string "unmasked source has positive provenance" "intact"
      (integrity (project ~redaction ordinary));
    let masked = source ~sender:"orchid river seventy nine" ~submitted_by:"sender" in
    let public = project ~redaction masked in
    check string "masked sender cannot be treated as identity" "redacted" (integrity public);
    check bool "projection does not expose the exact secret" false
      (Astring.String.is_infix ~affix:"orchid river seventy nine" (Yojson.Safe.to_string public));
    (* submitted_by is kept byte-for-byte, unlike Keeper_id which is lowered.
       A secret exactly equal to the replacement yields identical source JSON,
       so equality of the projected JSON cannot prove that no masking occurred. *)
    let marker = source ~sender:"alice" ~submitted_by:"[REDACTED]" in
    check string "a literal marker is safe when it was copied" "intact"
      (integrity (project ~redaction:Keeper_secret_redaction.empty marker));
    let masked_marker = project ~redaction:marker_redaction marker in
    check bool "masked marker leaves the whole source unchanged" true
      (field "source" masked_marker = marker);
    check string "an unchanged projection can still contain a masked secret" "redacted"
      (integrity masked_marker);
    (* Older sources can retain a noncanonical sender spelling. The wire
       projection remains unchanged, but decoding that sender lowercases it
       to a secret and must not make the resulting Keeper identity trusted. *)
    let legacy_marker = match ordinary with
      | `Assoc fields ->
        `Assoc (List.map (fun (key, value) ->
          if String.equal key "sender_keeper" then key, `String "[REDACTED]"
          else key, value) fields)
      | _ -> fail "valid source is not an object" in
    let decoded_sender =
      match Keeper_chat_operation_payload.source_of_json legacy_marker with
      | Ok { sender_keeper = Some sender; _ } -> Keeper_identity.Keeper_id.to_string sender
      | Ok { sender_keeper = None; _ } -> fail "legacy sender missing"
      | Error detail -> fail detail in
    check string "legacy sender is normalized" "[redacted]" decoded_sender;
    check string "normalized sender is a configured secret" "[REDACTED]"
      (Keeper_secret_redaction.redact_text redaction decoded_sender);
    let projected_legacy = project ~redaction legacy_marker in
    check bool "legacy source projection itself is unchanged" true
      (field "source" projected_legacy = legacy_marker);
    check string "normalized masked sender is not trusted" "redacted"
      (integrity projected_legacy);
    let secret_reply = source_with_reply ~sender:"alice" ~submitted_by:"sender"
        ~reply_to:"orchid river seventy nine" in
    let public_reply = project ~redaction secret_reply in
    check bool "sender remains visible when only the reply route is secret" true
      (field "sender_keeper" (field "source" public_reply) = `String "alice");
    check string "a masked reply route cannot be trusted" "redacted"
      (integrity public_reply);
    check bool "secret reply route is not exposed" false
      (Astring.String.is_infix ~affix:"orchid river seventy nine"
         (Yojson.Safe.to_string public_reply));
    let marker_reply = source_with_reply ~sender:"alice" ~submitted_by:"sender"
        ~reply_to:"[REDACTED]" in
    let public_marker_reply = project ~redaction:marker_redaction marker_reply in
    check bool "masked marker reply route leaves source unchanged" true
      (field "source" public_marker_reply = marker_reply);
    check string "an unchanged masked reply route is not trusted" "redacted"
      (integrity public_marker_reply);
    (* The gate address is an object in the wire source. The JSON key policy
       masks its api_key independently of the configured exact secrets. *)
    let imessage_source key value =
      let continuation_channel =
        match Keeper_continuation_channel.imessage ~chat_identifier:"conversation"
                ~chat_guid:None ~user_id:"speaker" with
        | Ok route -> route | Error detail -> fail detail in
      match Keeper_chat_operation_payload.source_to_json ~submitted_by:"speaker"
              ~thread_id:"keeper:receiver" ~continuation_channel
              ~surface:(Surface_ref.Gate { label="imessage"; address=[key, value] })
              ~channel:"imessage" ~channel_user_id:"speaker" ~channel_user_name:""
              ~channel_workspace_id:"" ~conversation_id:None ~external_message_id:None
              ~workspace_id:None ~extra_mentions:[] ~sender_keeper:None
              ~user_row_origin:Keeper_chat_store.Needs_append with
      | Ok source -> source | Error detail -> fail detail in
    let key_value source =
      field "api_key" (field "address" (field "surface" source)) in
    let clear_key = imessage_source "api_key" "opaque-credential-value" in
    let public_key = project ~redaction:Keeper_secret_redaction.empty clear_key in
    check bool "JSON key policy actually masks the gate address" true
      (key_value (field "source" public_key) = `String "[REDACTED]");
    check string "a key-policy-redacted source is not trusted" "redacted"
      (integrity public_key);
    let marker_key = imessage_source "api_key" "[REDACTED]" in
    let public_marker_key = project ~redaction:Keeper_secret_redaction.empty marker_key in
    check bool "key policy can mask an already identical source" true
      (field "source" public_marker_key = marker_key);
    check string "unchanged key-policy masking is not trusted" "redacted"
      (integrity public_marker_key);
    let secret_key_name = imessage_source "[REDACTED]" "ordinary-value" in
    check string "the literal gate key is copied with no configured secret" "intact"
      (integrity (project ~redaction:Keeper_secret_redaction.empty secret_key_name));
    let public_secret_key_name = project ~redaction:marker_redaction secret_key_name in
    check bool "masked marker key leaves source unchanged" true
      (field "source" public_secret_key_name = secret_key_name);
    check string "an unchanged masked gate key is not trusted" "redacted"
      (integrity public_secret_key_name);
    let masked_other_field = source ~sender:"alice" ~submitted_by:"orchid river seventy nine" in
    check string "a redacted source is not asserted to be intact" "redacted"
      (integrity (project ~redaction masked_other_field));
    check string "malformed source is unavailable" "unavailable"
      (integrity (project ~redaction (`Assoc []))))
;;

let test_http_journal_redacts_content_without_rewriting_native_identity () =
  let base_path = temp_base "keeper-http-redaction" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let keeper_name = "alpha" in
    let call_id = "native-call-secret-ownership" in
    let provider_id = "provider-message-secret-id" in
    let secrets = ["heartbeat_reported"; "elapsed_seconds"; call_id; provider_id] in
    let token_file = Keeper_secret_redaction.ssh_remote_token_file ~base_path ~keeper_name in
    Fs_compat.mkdir_p (Filename.dirname token_file);
    Out_channel.with_open_bin token_file (fun out -> output_string out (String.concat "\n" secrets));
    let snapshot = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
    let redact_text = Keeper_secret_redaction.redact_text snapshot in
    List.iter (fun secret -> check string "fixture captures the exact collision" "[REDACTED]"
      (redact_text secret)) secrets;
    let body = "payload " ^ String.concat " / " secrets in
    let redacted_body = "payload [REDACTED] / [REDACTED] / [REDACTED] / [REDACTED]" in
    let native : E.native_tool =
      {occurrence={stream_scope=2;block_index=7;provider_message_id=Some provider_id};
       tool_call_id=Some call_id;tool_call_name=Some "Read"} in
    let entries = [E.Native_tool_start native;
      E.Native_tool_progress (native,Runtime_native_tools.Heartbeat_reported {elapsed_seconds=30});
      E.Text_delta {text=body; response=Server_text};
      E.Agent_core_thinking_delta {response={response_generation=0;response_scope=0};index=0;delta=body};
      E.Native_tool_progress (native,Runtime_native_tools.Message_reported {message=body});
      E.Native_tool_end (native,Runtime_native_tools.end_observed)]
      |> List.mapi (fun seq event -> {L.seq;ts=1_762_300_000. +. float_of_int seq;event}) in
    let rows = rows_of entries in
    let page = served_page ~since_seq:L.Whole_turn ~limit:L.page_default_limit rows in
    let response = Api.chat_events_page ~operation_id:call_id ~since_seq:L.Whole_turn ~redact_text page in
    let served = match field "events" response with
      | `List values -> List.map (fun value -> match L.journaled_event_of_json value with
        | Ok entry -> entry | Error error -> fail (L.decode_failure_to_string error)) values
      | _ -> fail "events is not a list" in
    List.iter2 (fun (before:L.journaled_event) (after:L.journaled_event) ->
      check int "sequence unchanged" before.seq after.seq;
      check (float 0.) "publish time unchanged" before.ts after.ts) entries served;
    let check_native observed =
      check bool "literal call and provider identities unchanged" true (observed=native) in
    (match List.map (fun (entry:L.journaled_event) -> entry.event) served with
     | [E.Native_tool_start start;
        E.Native_tool_progress (progress,Runtime_native_tools.Heartbeat_reported {elapsed_seconds});
        E.Text_delta {text=text; response=Server_text}; E.Agent_core_thinking_delta {response={response_generation=0;response_scope=0};index=0;delta=thinking};
        E.Native_tool_progress (message,Runtime_native_tools.Message_reported {message=reported});
        E.Native_tool_end (ended,completion)] ->
         List.iter check_native [start;progress;message;ended];
         check int "heartbeat remains decodable" 30 elapsed_seconds;
         List.iter (fun content -> check string "content still redacted" redacted_body content)
           [text;thinking;reported];
         check bool "no success or receipt inference" true
           (completion=Runtime_native_tools.end_observed)
     | _ -> fail "typed event structure changed");
    check int "cursor follows original source bytes" (String.length rows)
      (int_field "next_since_offset" response);
    check string "serving leaves original durable content untouched" rows (rows_of entries))
;;

let test_mutation_bodies_are_closed () =
  let input =
    `Assoc
      [ "schema", `String "masc.keeper_chat_operation.input.v1"
      ; "message", `String "edited"
      ; "user_blocks", `List []
      ; "turn_instructions", `Null
      ; "surface_context", `Null
      ; "attachments", `List []
      ]
  in
  let body = `Assoc [ "input", input ] |> Yojson.Safe.to_string in
  (match Api.For_testing.parse_mutation_body Api.Edit body with
   | Ok (Some observed) when Yojson.Safe.equal input observed -> ()
   | Ok _ -> fail "edit input projection changed"
   | Error code -> fail ("valid edit rejected: " ^ code));
  List.iter
    (fun body ->
       match Api.For_testing.parse_mutation_body Api.Edit body with
       | Error "invalid_input" -> ()
       | Error code -> fail ("wrong edit error: " ^ code)
       | Ok _ -> fail ("invalid edit body accepted: " ^ body))
    [ {|{"input":{"message":"edited"},"obsolete_authority":"old"}|}
    ; {|{"input":{"message":"edited"}}|}
    ; {|{"input":{},"input":{}}|}
    ; {|{"message":"flattened body"}|}
    ];
  List.iter
    (fun mutation ->
       (match Api.For_testing.parse_mutation_body mutation "{}" with
        | Ok None -> ()
        | Ok (Some _) -> fail "empty mutation unexpectedly returned input"
        | Error code -> fail ("empty mutation rejected: " ^ code));
       List.iter
         (fun body ->
            match Api.For_testing.parse_mutation_body mutation body with
            | Error "invalid_input" -> ()
            | Error code -> fail ("wrong closed mutation error: " ^ code)
            | Ok _ -> fail ("unknown mutation field accepted: " ^ body))
         [ {|{"obsolete_authority":"old"}|}; {|{"input":null}|} ])
    [ Api.Move_to_end; Api.Cancel ];
  let retry digest =
    `Assoc [ "expected_revision", `Int 1; "execution_digest", `String digest ]
    |> Yojson.Safe.to_string
    |> Api.For_testing.parse_mutation_body Api.Retry_preparation
  in
  let digest = Agent_core_sha256.(to_hex (digest_string "execution")) in
  (match retry digest with
   | Ok None -> ()
   | Ok (Some _) -> fail "a retry returned an input"
   | Error code -> fail ("valid retry rejected: " ^ code));
  List.iter
    (fun damaged ->
       match retry damaged with
       | Error "invalid_input" -> ()
       | Error code -> fail ("wrong retry error: " ^ code)
       | Ok _ -> fail ("a retry took text that is no digest: " ^ damaged))
    [ "execution"; String.uppercase_ascii digest; String.sub digest 0 63 ]
;;


let error_contains text needle =
  let n = String.length needle in
  let rec loop i = i+n <= String.length text &&
    (String.sub text i n = needle || loop (i+1)) in
  loop 0
;;

let assert_private_error_absent body =
  let wire = Yojson.Safe.to_string body in
  List.iter (fun value -> check bool "private error value stays internal" false
    (error_contains wire value))
    ["orchid river seventy nine";"/private/example/.masc/keepers/alpha"];
  let incident = Yojson.Safe.Util.(body |> member "incident_id" |> to_string) in
  check bool "server incident joins operator diagnostics" true (String.length incident > 0)
;;

let test_owner_error_has_safe_public_response () =
  let keeper_name = "alpha" in
  let operation_id = Result.get_ok (Keeper_owner.Chat_operation.Operation_id.of_string "request_1") in
  let scope = { Keeper_chat_operation_read.keeper_name; operation_id } in
  let status, body = Api.For_testing.absent_operation_response ~keeper_name operation_id in
  check bool "a successful exact lookup reports its scoped absence"
    true (status = `Not_found && Keeper_chat_operation_read.confirms_absence scope body);
  List.iter (fun cause ->
      let status, body = Api.For_testing.command_error_response
          (Keeper_owner_registry.Command_lookup_failed cause) in
      check bool "an unavailable lookup keeps its old 404 and provides no absence proof"
        true (status = `Not_found && not (Keeper_chat_operation_read.confirms_absence scope body)))
    [ Keeper_owner_registry.Owner_not_found keeper_name; Owner_unavailable keeper_name;
      Inventory_not_installed "/private/example" ];
  let detail = "orchid river seventy nine at /private/example/.masc/keepers/alpha" in
  let cause = Keeper_owner_registry.Command_rejected (Keeper_owner_error.Store_unavailable detail) in
  let status,body = Api.For_testing.command_error_response cause in
  check bool "store refusal keeps its HTTP status" true (status=`Service_unavailable);
  check string "typed store code" "store_commit_unknown"
    Yojson.Safe.Util.(body |> member "error" |> to_string);
  assert_private_error_absent body;
  check bool "the original typed diagnostic still renders internally" true
    (error_contains (Keeper_owner_registry.command_error_to_string cause) detail);
  (* A fence refuses before the store is touched; it says so on the wire. *)
  let fenced = Keeper_owner_registry.Command_rejected (Keeper_owner_error.Store_fenced detail) in
  let status,body = Api.For_testing.command_error_response fenced in
  check bool "a fenced store keeps its HTTP status" true (status=`Service_unavailable);
  check string "fenced store code" "store_fenced"
    Yojson.Safe.Util.(body |> member "error" |> to_string);
  assert_private_error_absent body
;;

let test_journal_error_has_safe_public_response () =
  let cause = L.Page_corrupt
    "orchid river seventy nine at /private/example/.masc/keepers/alpha/events" in
  let status,body = Api.For_testing.page_failure_response cause in
  check bool "corruption keeps its HTTP status" true (status=`Service_unavailable);
  check string "typed journal code" "journal_corrupt"
    Yojson.Safe.Util.(body |> member "error" |> to_string);
  assert_private_error_absent body;
  check bool "operator retains the private journal diagnostic" true
    (error_contains (L.page_failure_to_string cause) "orchid river seventy nine")
;;


let test_unsupported_journal_epoch_has_owned_public_error () =
  let rows = "{\"v\":1,\"seq\":0,\"ts\":1,\"event\":{\"type\":\"agent_core_stream_message_start\"}}\n" in
  let failure = match L.page_of_rows ~path:"preserved-v1" ~since_seq:L.Whole_turn
      ~start:L.first_row ~limit:1 rows with
    | Error failure -> failure
    | Ok _ -> fail "old journal was served as current events" in
  let status, body = Api.For_testing.page_failure_response failure in
  check bool "persisted epoch conflict is stable, not transient corruption" true (status = `Conflict);
  check string "explicit unsupported codec code" "journal_unsupported_version"
    Yojson.Safe.Util.(body |> member "error" |> to_string);
  check bool "shared client vocabulary recognizes the same fact" true
    (Keeper_chat_public_error.of_code "journal_unsupported_version"
      = Some Keeper_chat_public_error.Journal_unsupported_version);
  check string "public message names the unsupported stored version"
    "This server does not support the stored event journal version."
    Yojson.Safe.Util.(body |> member "message" |> to_string)
;;

let test_parser_error_has_safe_public_response () =
  let status,body = Api.For_testing.invalid_input_response
    "invalid json: orchid river seventy nine at /private/example/.masc/keepers/alpha" in
  check bool "parser rejection keeps HTTP status" true (status=`Bad_request);
  check string "typed invalid input code" "invalid_input"
    Yojson.Safe.Util.(body |> member "error" |> to_string);
  assert_private_error_absent body
;;

let test_cursor_error_keeps_its_owned_code () =
  let status,body = Api.For_testing.page_failure_response (L.Page_offset_inside_row 3) in
  check bool "cursor refusal stays a bad request" true (status=`Bad_request);
  check string "journal owns the cursor wire spelling"
    (L.cursor_refusal_to_wire L.Offset_inside_row)
    Yojson.Safe.Util.(body |> member "error" |> to_string)
;;

let test_valid_event_cursors_do_not_log_errors () =
  List.iter
    (fun query ->
      let request = Httpun.Request.create `GET
          ("/api/v1/keepers/alpha/chat/events?operation_id=kmsg-cursor&" ^ query) in
      let before = (Log.Ring.bounds ()).total in
      (match Api.For_testing.events_page_of_request ~path:"unused-empty-journal" request "" with
       | Ok _ -> ()
       | Error (_, code) -> failf "healthy cursor was rejected: %s" code);
      check int "healthy query emits no error incident" before (Log.Ring.bounds ()).total)
    [""; "since_seq=0"; "since_offset=0"]
;;

let test_invalid_event_cursor_logs_only_its_actual_error () =
  List.iter
    (fun query ->
      let request = Httpun.Request.create `GET
          ("/api/v1/keepers/alpha/chat/events?operation_id=kmsg-cursor&" ^ query) in
      let before = (Log.Ring.bounds ()).total in
      (match Api.For_testing.events_page_of_request ~path:"unused-empty-journal" request "" with
       | Error (`Bad_request, "invalid_input") -> ()
       | Error (_, code) -> failf "wrong cursor error: %s" code
       | Ok _ -> fail "invalid cursor was accepted");
      check int "only the rejected cursor emits an incident" (before + 1)
        (Log.Ring.bounds ()).total)
    ["since_seq=bad"; "since_offset=bad"; "since_seq=-1"; "since_offset=-1"]
;;

let () =
  run
    "keeper chat operation http"
    [ ( "routes"
      , [ test_case
            "the judged Keeper is the served Keeper"
            `Quick
            test_the_judged_keeper_is_the_served_keeper
        ; test_case "side questions after queue reopen" `Quick test_side_questions_stay_separate_after_reopen
        ; test_case "operation source identity records actual redaction" `Quick
            test_public_operation_source_integrity_tracks_actual_redaction
        ; test_case "exact operation routes" `Quick test_exact_routes
        ; test_case "private access for both direct request endpoints" `Quick
            test_direct_request_history_checks_both_keepers_before_reading
        ; test_case "direct requests expose metadata and a pair-scoped cursor" `Quick
            test_direct_request_history_publishes_bounded_metadata_and_pair_cursor
        ; test_case "direct requests recheck private access before publication" `Quick
            test_direct_request_history_rechecks_authority_after_the_read
        ; test_case "direct request indexing serves typed durable history after catch-up" `Quick
            test_direct_request_index_reads_durable_history
        ; test_case "unknown routes do not match" `Quick test_unknown_routes_do_not_match
        ; test_case "mutation bodies are closed" `Quick test_mutation_bodies_are_closed
        ; test_case "owner errors preserve only public facts" `Quick test_owner_error_has_safe_public_response
        ; test_case "journal errors preserve only public facts" `Quick test_journal_error_has_safe_public_response
        ; test_case "unsupported journal epoch has its own public error" `Quick test_unsupported_journal_epoch_has_owned_public_error
        ; test_case "parser errors preserve only public facts" `Quick test_parser_error_has_safe_public_response
        ; test_case "cursor errors preserve their owned code" `Quick test_cursor_error_keeps_its_owned_code
        ; test_case "healthy event cursors produce no error incidents" `Quick test_valid_event_cursors_do_not_log_errors
        ; test_case "invalid event cursor produces only its actual incident" `Quick test_invalid_event_cursor_logs_only_its_actual_error
        ] )
    ; ( "chat events"
      , [ test_case "page walks by seq" `Quick test_chat_events_page_walks_by_seq
        ; test_case "page walks by offset" `Quick test_chat_events_page_walks_by_offset
        ; test_case
            "a held seq without an offset serves what a row-by-row skip serves"
            `Quick
            test_a_held_seq_without_an_offset_serves_what_a_row_by_row_skip_serves
        ; test_case
            "a held seq near the end of a long journal decodes a handful of rows"
            `Quick
            test_a_held_seq_near_the_end_of_a_long_journal_decodes_a_handful_of_rows
        ; test_case
            "a corrupt row fails only a first-row page that reads it"
            `Quick
            test_a_corrupt_row_fails_only_a_first_row_page_that_reads_it
        ; test_case
            "page refuses what it cannot place"
            `Quick
            test_chat_events_page_refuses_what_it_cannot_place
        ; test_case
            "an empty page hands back a pair it accepts"
            `Quick
            test_an_empty_page_hands_back_a_pair_it_accepts
        ; test_case
            "the route reads both cursors from the query"
            `Quick
            test_the_route_reads_both_cursors_from_the_query
        ; test_case
            "events are the journal lines"
            `Quick
            test_chat_events_are_the_journal_lines
        ; test_case
            "events are redacted per line"
            `Quick
            test_chat_events_are_redacted_per_line
        ; test_case
            "HTTP journal preserves native identity while redacting content"
            `Quick
            test_http_journal_redacts_content_without_rewriting_native_identity
        ; test_case
            "missing journal is classified by the row"
            `Quick
            test_missing_journal_is_classified_by_the_row
        ] )
    ]
;;
