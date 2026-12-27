module Discussion = Masc.Artifact_discussion

let require = function
  | Ok v -> v
  | Error msg -> Alcotest.fail msg

let make_keeper name = Keeper_id.Keeper_name.of_string name |> require

let test_anchor_resolution_and_utf16 () =
  let block = Draft_block.Block_id.fresh () in
  (* "한😀 alpha beta alpha" — '한' = 1 UTF-16 unit, '😀' = 2 UTF-16 units *)
  let src = "한😀 alpha beta alpha" in
  let unique_anchor =
    { Discussion.block; quote = "beta"; prefix = "alpha "; suffix = " alpha" }
  in
  (match Discussion.resolve_anchor ~block_source:(Some src) unique_anchor with
   | Discussion.Anchored { start; stop } ->
     (* '한'(1) + '😀'(2) + " alpha "(7) = 10; "beta" len = 4 -> 14 *)
     Alcotest.(check int) "utf16 start" 10 start;
     Alcotest.(check int) "utf16 stop" 14 stop
   | Discussion.Anchor_lost | Discussion.Anchor_ambiguous _ | Discussion.Block_gone ->
     Alcotest.fail "expected unique anchored match");
  let disambiguated =
    { Discussion.block; quote = "alpha"; prefix = "beta "; suffix = "" }
  in
  (match Discussion.resolve_anchor ~block_source:(Some src) disambiguated with
   | Discussion.Anchored { start; stop } ->
     Alcotest.(check int) "second alpha start" 15 start;
     Alcotest.(check int) "second alpha stop" 20 stop
   | Discussion.Anchor_lost | Discussion.Anchor_ambiguous _ | Discussion.Block_gone ->
     Alcotest.fail "expected disambiguated match");
  let ambiguous =
    { Discussion.block; quote = "alpha"; prefix = ""; suffix = "" }
  in
  Alcotest.(check bool) "ambiguous returns count 2" true
    ((Discussion.resolve_anchor ~block_source:(Some src) ambiguous)
       = (Discussion.Anchor_ambiguous 2));
  let lost =
    { Discussion.block; quote = "missing"; prefix = ""; suffix = "" }
  in
  Alcotest.(check bool) "lost returns Anchor_lost" true
    ((Discussion.resolve_anchor ~block_source:(Some src) lost)
       = Discussion.Anchor_lost);
  Alcotest.(check bool) "missing block returns Block_gone" true
    ((Discussion.resolve_anchor ~block_source:None unique_anchor)
       = Discussion.Block_gone);
  let replaced =
    Discussion.apply_proposal_to_source ~block_source:src disambiguated
      ~proposal:"OMEGA"
    |> Result.get_ok
  in
  Alcotest.(check string) "proposal replaces only disambiguated span"
    "한😀 alpha beta OMEGA" replaced;
  match Discussion.apply_proposal_to_source ~block_source:src ambiguous ~proposal:"X" with
  | Error (Discussion.Anchor_ambiguous 2) -> ()
  | Ok _ | Error (Discussion.Anchored _ | Discussion.Anchor_lost | Discussion.Anchor_ambiguous _ | Discussion.Block_gone) ->
    Alcotest.fail "ambiguous proposal must be refused"

let test_lifecycle_idempotency_and_json () =
  let block = Draft_block.Block_id.fresh () in
  let alice = make_keeper "alice" in
  let is_keeper k = Keeper_id.Keeper_name.equal k alice in
  let thread_id = Random_id.uuid_v7 () in
  let comment_json =
    `Assoc
      [ "id", `String thread_id
      ; "command",
        `Assoc
          [ "kind", `String "comment"
          ; "anchor",
            `Assoc
              [ "block", `String (Draft_block.Block_id.to_string block)
              ; "quote", `String "old"
              ; "prefix", `String ""
              ; "suffix", `String ""
              ]
          ; "body", `String "Please check @alice and @@all"
          ; "proposal", `String "new"
          ]
      ]
  in
  let comment_req = Discussion.request_of_author_json ~is_keeper comment_json |> require in
  Alcotest.(check int) "extracts only known keeper mention" 1
    (List.length (Discussion.mentions_of_command comment_req.command));
  let mentions =
    [ { Discussion.keeper = alice; request_id = "req-1" } ]
  in
  (* Each event is applied as the journal gives it back. *)
  let append log event =
    Discussion.event_to_json event |> Discussion.event_of_json |> require
    |> Discussion.append log |> require
  in
  let command ?applied_revision ?(mentions = []) ~actor ~at request =
    Discussion.Command { request; actor; at; mentions; applied_revision }
  in
  let log =
    append Discussion.empty
      (command ~mentions ~actor:"operator" ~at:"2026-12-01T00:00:00Z" comment_req)
  in
  (* Idempotent replay succeeds *)
  (match Discussion.check log ~actor:"operator" comment_req |> require with
   | Some _ -> ()
   | None -> Alcotest.fail "expected idempotent replay hit");
  (* Reusing id with a different actor or command fails *)
  (match Discussion.check log ~actor:"other" comment_req with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "reused id by different actor must fail");
  (* Reply, Answered, Accept, Reopen *)
  let reply_req =
    { Discussion.id = Random_id.uuid_v7 ()
    ; command =
        Discussion.Reply
          { thread_id
          ; body = Draft_block.parse_inline ~is_keeper "Looks good"
          }
    }
  in
  let log = append log (command ~actor:"alice" ~at:"2026-12-01T00:01:00Z" reply_req) in
  let log =
    append log
      (Discussion.Answered
         { thread_id; draft_revision = 2; actor = "alice"; at = "2026-12-01T00:02:00Z" })
  in
  let accept_req =
    { Discussion.id = Random_id.uuid_v7 ()
    ; command = Discussion.Accept thread_id
    }
  in
  let log =
    append log
      (command ~applied_revision:3 ~actor:"operator" ~at:"2026-12-01T00:03:00Z" accept_req)
  in
  let ts = Discussion.threads log in
  Alcotest.(check int) "single thread" 1 (List.length ts);
  match ts with
  | [ t ] ->
    Alcotest.(check int) "1 reply" 1 (List.length t.replies);
    Alcotest.(check int) "1 answer" 1 (List.length t.answers);
    Alcotest.(check (option int)) "applied_revision" (Some 3) t.applied_revision;
    (match t.proposal_status, t.status with
     | Discussion.Accepted, Discussion.Resolved -> ()
     | _ -> Alcotest.fail "expected Accepted + Resolved");
    let json =
      Discussion.thread_to_json
        ~anchor_state:(Discussion.Anchored { start = 0; stop = 3 })
        ~mention_statuses:[ "req-1", `Assoc [ "status", `String "accepted" ] ]
        t
    in
    (match json with
     | `Assoc fields ->
       Alcotest.(check bool) "includes anchor_state" true
         (List.mem_assoc "anchor_state" fields)
     | _ -> Alcotest.fail "thread json must be object")
  | [] | _ :: _ :: _ -> Alcotest.fail "expected exactly 1 thread"

(* A mention and its receipt hold the name a Keeper had. The rule for those
   names has refused more of them since. *)
let test_a_mention_of_a_refused_name_closes_no_discussion () =
  let refused = "docker" in
  let text value = `Assoc [ "kind", `String "text"; "text", `String value ] in
  let mention name = `Assoc [ "kind", `String "mention"; "keeper", `String name ] in
  let receipt name request_id =
    `Assoc [ "keeper", `String name; "request_id", `String request_id ]
  in
  let request =
    `Assoc
      [ "id", `String (Random_id.uuid_v7 ())
      ; ( "command"
        , `Assoc
            [ "kind", `String "comment"
            ; ( "anchor"
              , `Assoc
                  [ "block", `String Draft_block.Block_id.(to_string (fresh ()))
                  ; "quote", `String "old"
                  ; "prefix", `String ""
                  ; "suffix", `String ""
                  ] )
            ; ( "body"
              , `List
                  [ text "Ask "; mention "alice"; text " or "; mention refused; text "." ] )
            ] )
      ]
  in
  let stored =
    `Assoc
      [ "event_kind", `String "command"
      ; "request", request
      ; "actor", `String "operator"
      ; "at", `String "2026-12-01T00:00:00Z"
      ; "mentions", `List [ receipt "alice" "req-1"; receipt refused "req-2" ]
      ]
  in
  (match Discussion.event_of_json stored |> require with
   | Discussion.Command
       { request = { Discussion.command = Discussion.Comment { body; _ }; _ }; mentions; _ } ->
     Alcotest.(check string) "the comment keeps its words" "Ask @alice or @docker."
       (Draft_block.inline_to_string body);
     Alcotest.(check (list string)) "a Keeper that can exist keeps its receipt" [ "alice" ]
       (List.map
          (fun (m : Discussion.mention_receipt) -> Keeper_id.Keeper_name.to_string m.keeper)
          mentions)
   | Discussion.Command _ | Discussion.Answered _ ->
     Alcotest.fail "expected the stored comment");
  Alcotest.(check bool) "an author who names it is told" true
    (Result.is_error
       (Discussion.request_of_author_json ~is_keeper:(fun _ -> true) request))

let () =
  Alcotest.run "artifact_discussion"
    [ "anchors", [ Alcotest.test_case "utf16 & disambiguation" `Quick test_anchor_resolution_and_utf16 ]
    ; ( "lifecycle"
      , [ Alcotest.test_case "idempotency & roundtrip" `Quick test_lifecycle_idempotency_and_json
        ; Alcotest.test_case "a mention of a refused name closes no discussion" `Quick
            test_a_mention_of_a_refused_name_closes_no_discussion
        ] )
    ]
