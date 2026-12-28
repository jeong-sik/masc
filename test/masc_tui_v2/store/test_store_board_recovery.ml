open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture
open Test_store_board_direct

let lost = Error (Msg.Transport Health.Stream_eof)

let check_status original m =
  let pending, ticket, action, variables = request (ctrl "p") m in
  match action with
  | D.Preview _ | D.Publish _ -> Alcotest.fail "checking a send must only request recovery"
  | D.Recover submission ->
      let input = input_for ~mode:"RECOVER" submission variables in
      Alcotest.(check string) "same submission" (submission_id original) (submission_id input);
      List.iter (fun field ->
        let value = Yojson.Safe.Util.member field in
        Alcotest.(check bool) ("recover the original " ^ field) true
          (Yojson.Safe.equal (value original) (value input)))
        ["title"; "body"; "hearth"; "confirmedTargets"];
      pending, ticket

let closed (m : Model.t) =
  Alcotest.(check bool) "editor closed" true (Option.is_none m.inline_modal)

let test_lost_publication () =
  let pending, first, input =
    start (workspace ()) |> type_key tab |> paste "ops" |> reviewed |> send
  in
  Alcotest.(check string) "addressed sub-board" "ops"
    Yojson.Safe.Util.(member "hearth" input |> to_string);
  List.iter (fun result ->
    let paused, commands = receipt first result pending in
    let reads = List.filter (function
      | Cmd.Http_get { req = Cmd.Get_board_feed _; _ } -> true
      | _ -> false) commands in
    Alcotest.(check int) "read the feed once on uncertainty" 1 (List.length reads);
    let checking, second =
      paused |> no_write "no change of audience" (ctrl "o")
      |> no_write "no implicit publish" enter |> paste " @other" |> check_status input
    in
    Alcotest.(check bool) "a fresh HTTP ticket" false (Int.equal first second);
    let checking = checking |> no_write "one lookup" (ctrl "p")
        |> no_write "keep the in-flight operation" (ctrl "n") in
    let waiting, _ = receipt first (Ok (D.Created "stale")) checking in
    Alcotest.(check bool) "a late first answer cannot settle the lookup" true
      (Option.is_some waiting.inline_modal);
    let saved, _ = receipt second (Ok (D.Created "p-stock")) waiting in
    closed saved;
    Alcotest.(check bool) "resolved number released" true (Option.is_none saved.direct_attempt))
    [ lost; Ok (D.Unconfirmed "readback failed")
    ; Error (Msg.Http_error { status = 504; body = ""; api_error = None })
    ; Error (Msg.Decode_error "no receipt") ]

let test_failed_lookups () =
  let pending, first, input = start (workspace ()) |> reviewed |> send in
  let paused, _ = receipt first lost pending in
  let still_unknown, last_ticket =
    List.fold_left (fun (m, _) failure ->
      let checking, ticket = check_status input m in
      let next, _ = receipt ticket failure checking in
      next, ticket)
      (paused, first)
      [ Ok (D.Refused "post not found")
      ; Error (Msg.Http_error { status = 403; body = ""; api_error = None })
      ; Error (Msg.Transport Health.Connect_refused)
      ; Ok (D.Unconfirmed "store unavailable") ]
  in
  let fresh =
    still_unknown |> no_write "choose a new draft" (ctrl "n") |> paste " @cara"
    |> no_write "no old confirmation" (ctrl "p")
  in
  let fresh, _ = receipt last_ticket (Ok (D.Created "late")) fresh in
  let names = ["alice"; "bob"; "cara"] in
  let _, _, revised = reviewed ~names fresh |> send in
  Alcotest.(check bool) "new send, new id" false
    (String.equal (submission_id input) (submission_id revised));
  let open Yojson.Safe.Util in
  Alcotest.(check string) "new text kept" (body ^ " @cara") (member "body" revised |> to_string);
  Alcotest.(check (list string)) "new readers confirmed" names
    (member "confirmedTargets" revised |> to_list |> List.map to_string)

let test_closed_form () =
  let pending, ticket, input = start (workspace ()) |> reviewed |> send in
  let away = no_write "close before the answer" escape pending in
  closed away;
  let reopen = no_write "reopen from Board" (char_key "n") in
  let waiting = reopen away |> no_write "still awaiting a receipt" (ctrl "p") in
  closed (fst (receipt ticket (Ok (D.Created "sent")) waiting));
  let refused, _ = receipt ticket (Ok (D.Refused "readers changed")) away in
  closed refused;
  let _, _, restored = reopen refused |> preview in
  Alcotest.(check string) "a refusal restores the original text" body restored.body;
  let paused, _ = receipt ticket lost away in
  closed paused;
  let checking, second = reopen paused |> no_write "keep for later" escape |> reopen
      |> check_status input in
  let hidden = no_write "close during lookup" escape checking in
  let saved, _ = receipt second (Ok (D.Created "sent")) hidden in
  closed saved;
  Alcotest.(check bool) "success offscreen releases the post" true
    (Option.is_none saved.direct_attempt)

let test_personal_reopen () =
  let west = { east with keeper_id = "stock"; engine_name = "kp-west" } in
  let compose = no_write "open from Personal Keepers" (char_key "B") in
  let pending, ticket, input =
    personal_keepers () |> keeper_list [east] |> compose |> paste "Inventory"
    |> type_key tab |> paste "Count boxes" |> reviewed ~names:[east.engine_name] |> send
  in
  let paused, _ = receipt ticket lost pending in
  let reopened = paused |> type_key escape |> keeper_list [west] |> compose in
  let checking, second = check_status input reopened in
  closed (fst (receipt second (Ok (D.Created "p-east")) checking))

let author : Wire_common.auth_whoami =
  { principal = { kind = Rbac.Human; id = "stockroom" }; role = Rbac.Worker;
    binding = { kind = Rbac.Session; id = "personal" } }

let identify who health (m : Model.t) =
  let probed, _ = step (Msg.Server_health_result { epoch = m.epoch; result = Ok health }) m in
  let signed_in, cmds = reply (Msg.Reply_auth_whoami (Ok who)) probed in
  Alcotest.(check bool) "the handshake cannot send or check a Direct post" false
    (List.exists (function
       | Cmd.Http_post { req = Cmd.Post_board_direct _; _ } -> true
       | _ -> false) cmds);
  signed_in

let test_connection () =
  let health = sample_health () in
  let pending, first, input =
    workspace () |> identify author health |> start |> reviewed |> send
  in
  let restarted, _ = step (Msg.Server_start_result (Ok ())) pending in
  let same = identify author (sample_health ~instance:"new" ()) restarted in
  let stale = Msg.Reply_board_direct
      { modal_submission_id = first; result = Ok (D.Created "old") } in
  let resumed, _ = step (Msg.Http_reply { epoch = pending.epoch; reply = stale }) same in
  let checking, second = check_status input resumed in
  closed (fst (receipt second (Ok (D.Created "recovered")) checking));
  let other = { author with principal = { kind = Rbac.Human; id = "other" } } in
  let scope =
    match health.scope with
    | Wire_common.Public_health -> Alcotest.fail "fixture needs a workspace"
    | Wire_common.Full_health ws ->
        Wire_common.Full_health { ws with workspace_sha256 = Some "other-workspace" }
  in
  List.iter (fun next ->
    closed next;
    Alcotest.(check bool) "cannot inherit a Direct submission" true
      (Option.is_none next.direct_attempt);
    let fresh = fst (Nav_forms.open_inline_modal next Nav.Board_new_post) in
    ignore (no_write "no cross-session check" (ctrl "p") fresh))
    [ identify other health restarted; identify author { health with scope } restarted
    ; identify { author with role = Rbac.Player } health restarted ]

let test_identity_probe () =
  let health = sample_health () in
  let pending, first, input =
    workspace () |> identify author health |> start |> reviewed |> send
  in
  let open_form m = fst (Nav_forms.open_inline_modal m Nav.Board_new_post) in
  let unavailable status =
    let failure = Msg.Http_error { status; body = ""; api_error = None } in
    let answer = Msg.Reply_auth_whoami (Error (Msg.startup_probe_error failure)) in
    let gate, _ = reply answer pending in
    closed gate;
    closed (open_form gate);
    gate
  in
  let temporary = unavailable 503 in
  let blocked, _ = receipt first (Ok (D.Created "late")) temporary in
  let same = identify author health blocked |> open_form in
  let checking, ticket = check_status input same in
  closed (fst (receipt ticket (Ok (D.Created "saved")) checking));
  let rebound = { author with binding = { author.binding with id = "another-session" } } in
  List.iter (fun signed_in ->
    let fresh = open_form signed_in in
    match fresh.inline_modal with
    | None -> Alcotest.fail "an authorized worker can start a new post"
    | Some modal ->
        Alcotest.(check string) "former draft cleared" ""
          (Modal_form.modal_field_raw_value ~key:"body" modal);
        ignore (no_write "no access to the former submission" (ctrl "p") fresh))
    [ identify rebound health temporary
    ; identify author health (unavailable 401)
    ; identify author health (unavailable 403) ]

let suites =
  let quick name = Alcotest.test_case name `Quick in
  [ "board_direct_recovery",
    [ quick "lost publication only checks the same input" test_lost_publication
    ; quick "failed lookups require a deliberate new draft" test_failed_lookups
    ; quick "settle before or after reopening the editor" test_closed_form
    ; quick "a different Keeper selection cannot redirect a lookup" test_personal_reopen
    ; quick "recover after reconnect only for the same author and workspace" test_connection
    ; quick "an outage hides the draft, a rejected login forgets it" test_identity_probe ] ]
