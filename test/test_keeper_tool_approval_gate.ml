open Alcotest

module Gate = Masc.Keeper_tool_approval_gate
module Observed = Masc.Keeper_gate_tool_events
module Registry = Masc.Keeper_tool_approval_registry
module Events = Masc.Keeper_chat_events
module Keeper_chat_events_publish = Masc.Keeper_chat_events

let keeper = "keeper.one"
let workspace = "/tmp/test-workspace"

let invocation ~tool_use_id =
  Agent_core.Tool_contract.Invocation.create ~tool_use_id ~turn:1
    ~schedule:
      { Agent_core.Tool_contract.planned_index = 0
      ; batch_index = 0
      ; batch_size = 1
      ; execution_mode = Agent_core.Tool_contract.Serial
      }
    ~completion:Agent_core.Tool_contract.Continue_after_success

let pre_tool_use_event ~tool_name ~input =
  Agent_core.Hooks.PreToolUse
    { invocation = invocation ~tool_use_id:"call-1"
    ; tool_name
    ; input
    ; usage = None
    }

let decision_to_string : Agent_core.Hooks.hook_decision -> string = function
  | Agent_core.Hooks.Continue -> "continue"
  | Agent_core.Hooks.ElicitToolApproval { question } -> "ask:" ^ question
  | Agent_core.Hooks.Block reason -> "block:" ^ reason
  | Agent_core.Hooks.AdjustParams _ -> "adjust"
  | Agent_core.Hooks.ElicitInput _ -> "elicit"
  | Agent_core.Hooks.Nudge _ -> "nudge"
  | Agent_core.Hooks.HookFailed _ -> "hook_failed"

let approval_to_string : Agent_core.Hooks.tool_approval -> string = function
  | Agent_core.Hooks.Approved -> "approved"
  | Agent_core.Hooks.Denied -> "denied"
  | Agent_core.Hooks.Timed_out -> "timed_out"

let approval = testable (Fmt.of_to_string approval_to_string) ( = )

let check_rejections expected =
  let counts reads_keeper =
    Observed.tool_rejection_counts ~base_path:workspace ~reads_keeper
      ~include_unattributed:false ~now_ts:(Unix.gettimeofday ()) ~window_minutes:60 ()
  in
  let rows = list (triple string string int) in
  check rows "the final decision is counted once for this Keeper" expected
    (counts (String.equal keeper));
  check rows "the decision is hidden from another Keeper" []
    (counts (String.equal "keeper.other"))

let with_gate ?(redact_text = Fun.id) ?(occurrence_for = Fun.const None) ~timeout_sec f =
  Eio_main.run (fun env ->
      Observed.reset_for_testing ();
      let clock = Eio.Stdenv.clock env in
      let registry = Registry.create () in
      let events = Events.create () in
      let gate =
        Gate.create ~occurrence_for ~origin:Gate.Non_slack ~redact_text ~registry
          ~late_approvals:(Masc.Keeper_late_approval.create ())
          ~publish:(Keeper_chat_events_publish.publish events)
          ~clock ~base_path:workspace ~keeper_name:keeper ~timeout_sec:(fun () -> Some timeout_sec)
      in
      f ~clock ~registry ~events ~gate)

(* Drain what the stream holds without blocking on an empty one. *)
let rec drain events acc =
  match Events.take_nonblocking events with
  | None -> List.rev acc
  | Some event -> drain events (event :: acc)

let event_labels events =
  let requested = Hashtbl.create 4 in
  drain events []
  |> List.filter_map (function
       | Events.Tool_approval_requested { tool_call_id; approval_id; question; because; _ } ->
           check bool "the gate publishes a fresh approval identity" true (approval_id <> "");
           Hashtbl.replace requested tool_call_id approval_id;
           Some
             (Printf.sprintf "requested(%s,%s,%s)" tool_call_id question because)
       | Events.Tool_approval_settled { tool_call_id; approval_id; outcome } ->
           check (option string) "the answer names the published approval"
             (Some approval_id) (Hashtbl.find_opt requested tool_call_id);
           Some
             (Printf.sprintf
                "settled(%s,%s)"
                tool_call_id
                (Events.approval_settlement_to_string outcome))
       | _ -> None)

(* ── the hook half ────────────────────────────────────────────────── *)

let test_a_read_runs_without_asking () =
  with_gate ~timeout_sec:1.0 (fun ~clock:_ ~registry:_ ~events:_ ~gate ->
      check string "reading is not put to an operator" "continue"
        (decision_to_string
           (gate.Gate.pre_tool_use ~identity_tool_index:gate.Gate.identity_tool_index
              (pre_tool_use_event ~tool_name:"Read"
                 ~input:(`Assoc [ "file_path", `String "a.ml" ])))))

let test_execute_hook_delegates_without_interactive_wait () =
  with_gate ~timeout_sec:1.0 (fun ~clock:_ ~registry ~events ~gate ->
      List.iter (fun argv ->
          let input = `Assoc [ "argv", `List (List.map (fun arg -> `String arg) argv)
                            ; "cwd", `String "." ] in
          check string "Execute reaches its runtime permission owner" "continue"
            (decision_to_string (gate.Gate.pre_tool_use ~identity_tool_index:gate.Gate.identity_tool_index
               (pre_tool_use_event ~tool_name:"Execute" ~input))))
        [ [ "ls" ]; [ "rg"; "needle"; "." ]; [ "rm"; "fixture-only" ] ];
      check int "no duplicate interactive wait" 0 (List.length (Registry.pending registry));
      check (list string) "no duplicate approval event" [] (event_labels events))

let test_filesystem_hook_delegates_without_interactive_wait () =
  with_gate ~timeout_sec:180.0 (fun ~clock:_ ~registry ~events ~gate ->
    List.iter (fun tool_name ->
      check string "filesystem call reaches its resolved authorization owner" "continue"
        (decision_to_string (gate.Gate.pre_tool_use ~identity_tool_index:gate.Gate.identity_tool_index
          (pre_tool_use_event ~tool_name ~input:(`Assoc ["file_path", `String "result.txt"])))))
      ["Write"; "Edit"; "tool_write_file"; "tool_edit_file"];
    check int "no native wait created" 0 (List.length (Registry.pending registry));
    check (list string) "no native approval event" [] (event_labels events))

let test_other_stages_pass_through () =
  with_gate ~timeout_sec:1.0 (fun ~clock:_ ~registry:_ ~events:_ ~gate ->
      (* Installed at pre_tool_use only; a stage that reaches it anyway must
         not be turned into an approval prompt. *)
      check string "a turn boundary is not a tool call" "continue"
        (decision_to_string
           (gate.Gate.pre_tool_use ~identity_tool_index:gate.Gate.identity_tool_index
              (Agent_core.Hooks.BeforeTurn { turn = 1; messages = [] }))))

(* ── the callback half ────────────────────────────────────────────── *)

let request ~tool_name ~input =
  { Agent_core.Hooks.prompt =
      { question = "Run it?"; because = "policy: needs an operator's eye" }
  ; invocation = invocation ~tool_use_id:"call-1"
  ; tool_name
  ; input
  }

let wait_until_pending registry ~clock =
  let rec wait attempts =
    if Registry.pending registry = [] && attempts > 0 then begin
      Eio.Time.sleep clock 0.005;
      wait (attempts - 1)
    end
  in
  wait 100

let settle_when_pending registry ~clock decision =
  wait_until_pending registry ~clock;
  let pending =
    Registry.pending registry
    |> List.find (fun (p : Registry.pending) ->
           p.keeper_name = keeper && p.tool_call_id = "call-1")
  in
  ignore
    (Registry.settle registry ~keeper_name:keeper ~tool_call_id:"call-1"
       ~approval_id:pending.approval_id decision)

let test_an_approval_lets_the_call_through () =
  with_gate ~timeout_sec:5.0 (fun ~clock ~registry ~events ~gate ->
      let answer =
        Eio.Fiber.pair
          (fun () ->
            gate.Gate.tool_approval
              (request ~tool_name:"Edit"
                 ~input:(`Assoc [ "file_path", `String "a.ml" ])))
          (fun () -> settle_when_pending registry ~clock Registry.Approve)
        |> fst
      in
      check approval "the call is admitted" Agent_core.Hooks.Approved answer;
      check_rejections [];
      check (list string) "the stream carried the question, its reason and its answer"
        [ "requested(call-1,Run it?,policy: needs an operator's eye)"
        ; "settled(call-1,approve)" ]
        (event_labels events))

let test_a_denial_stops_the_call () =
  with_gate ~timeout_sec:5.0 (fun ~clock ~registry ~events ~gate ->
      let answer =
        Eio.Fiber.pair
          (fun () ->
            gate.Gate.tool_approval
              (request ~tool_name:"Edit" ~input:(`Assoc [])))
          (fun () -> settle_when_pending registry ~clock Registry.Deny)
        |> fst
      in
      check approval "the call is refused" Agent_core.Hooks.Denied answer;
      check_rejections [ "Edit", "denied", 1 ];
      check (list string) "and the refusal is on the stream"
        [ "requested(call-1,Run it?,policy: needs an operator's eye)"
        ; "settled(call-1,deny)" ]
        (event_labels events))

let test_nobody_answering_does_not_admit_the_call () =
  with_gate ~timeout_sec:0.05 (fun ~clock:_ ~registry:_ ~events ~gate ->
      (* The whole point of the gate: silence must not run the call it was
         built to hold. *)
      let answer =
        gate.Gate.tool_approval (request ~tool_name:"Edit" ~input:(`Assoc []))
      in
      check approval "silence is not consent" Agent_core.Hooks.Timed_out answer;
      check_rejections [ "Edit", "timed_out", 1 ];
      check (list string) "the pane is told the prompt is over"
        [ "requested(call-1,Run it?,policy: needs an operator's eye)"
        ; "settled(call-1,timed_out)" ]
        (event_labels events))

let test_the_settled_event_is_sent_on_every_path () =
  (* A prompt with no closing event would stay on screen forever, so this is
     checked across the outcomes rather than only the happy one. *)
  with_gate ~timeout_sec:0.05 (fun ~clock:_ ~registry:_ ~events ~gate ->
      ignore (gate.Gate.tool_approval (request ~tool_name:"Edit" ~input:(`Assoc [])));
      let settled =
        event_labels events
        |> List.filter (fun label ->
               String.length label >= 7 && String.sub label 0 7 = "settled")
      in
      check int "exactly one closing event" 1 (List.length settled))

(* A stand-in for the turn's secret redaction: it masks one known value where
   it stands as a whole word. *)
let secret = "fixture-secret-value"

let mask_secret text =
  String.split_on_char ' ' text
  |> List.map (fun word -> if String.equal word secret then "[REDACTED]" else word)
  |> String.concat " "

(* What the server hands the gate ({!Keeper_secret_redaction.redact_approval_text}):
   the known values first, then the patterns. *)
let mask_for_approval text =
  mask_secret text |> Approval_text_mask.redact ~redact_text:Secret_patterns.redact_text

let test_the_listing_carries_what_the_gate_published () =
  (* An operator reads a held call in two places: the request the gate
     publishes to the stream and the listing of open waits. The listing is
     read while the wait is open, so it is taken here before the answer. A
     secret in the call is masked in both: the gate redacts the three texts
     once and gives both the same values. *)
  let source : Events.tool_stream_occurrence =
    { stream_scope = 7; block_index = 3; provider_message_id = None }
  in
  let occurrence_for invocation =
    let module I = Agent_core.Tool_contract.Invocation in
    if I.turn invocation = 1 && I.planned_index invocation = 0 then Some source else None
  in
  with_gate ~occurrence_for ~redact_text:mask_for_approval ~timeout_sec:5.0
    (fun ~clock ~registry ~events ~gate ->
      let listed = ref [] in
      let answer =
        Eio.Fiber.pair
          (fun () ->
            gate.Gate.tool_approval
              { Agent_core.Hooks.prompt =
                  { question = "Run with " ^ secret ^ " ?"
                  ; because = "policy saw " ^ secret ^ " in the call"
                  }
              ; invocation = invocation ~tool_use_id:"call-1"
              ; tool_name = "Edit"
              ; input =
                  `Assoc
                    [ "command", `String ("deploy --token " ^ secret ^ " --password ab now\ncurl -H 'Cookie: a=b' u\nrun") ]
              })
          (fun () ->
            wait_until_pending registry ~clock;
            listed :=
              List.map
                (fun (p : Registry.pending) -> p.args, p.question, p.because)
                (Registry.pending registry);
            settle_when_pending registry ~clock Registry.Approve)
        |> fst
      in
      check approval "the call is admitted" Agent_core.Hooks.Approved answer;
      let texts = list (triple string string string) in
      check texts "the listing masks the secret in the arguments, question and reason"
        [ ( {|{"command":"deploy --token [REDACTED] --password [REDACTED] now\ncurl -H 'Cookie: [REDACTED]' u\nrun"}|}
          , "Run with [REDACTED] ?"
          , "policy saw [REDACTED] in the call" )
        ]
        !listed;
      check texts "the published request carries the same three texts" !listed
        (drain events []
         |> List.filter_map (function
              | Events.Tool_approval_requested { occurrence; args; question; because; _ } ->
                  check bool "redaction preserves the planned occurrence" true (occurrence = Some source);
                  Some (args, question, because)
              | _ -> None)))

let test_a_synthetic_composition_asks_with_its_node_name () =
  (* Composition DAG engine has been retired; unclassified synthetic names still ask. *)
  with_gate ~timeout_sec:1.0 (fun ~clock:_ ~registry:_ ~events:_ ~gate ->
      match gate.Gate.pre_tool_use ~identity_tool_index:gate.Gate.identity_tool_index (pre_tool_use_event
             ~tool_name:"unclassified_fixture_tool"
             ~input:(`Assoc [])) with
      | Agent_core.Hooks.ElicitToolApproval _ -> ()
      | other ->
          Alcotest.fail
            ("unclassified tool should ask, got: " ^ decision_to_string other))

let test_the_hook_redacts_before_the_question_is_cut () =
  with_gate ~redact_text:mask_secret ~timeout_sec:1.0
    (fun ~clock:_ ~registry:_ ~events:_ ~gate ->
      let command = String.make 55 'a' ^ " " ^ secret in
      check string "a secret that crosses the cut is masked whole"
        ("ask:Run unclassified_fixture_tool on " ^ String.make 55 'a' ^ " [REDACTED]?")
        (decision_to_string
           (gate.Gate.pre_tool_use ~identity_tool_index:gate.Gate.identity_tool_index
              (pre_tool_use_event ~tool_name:"unclassified_fixture_tool"
                 ~input:(`Assoc [ "command", `String command ])))))

let test_cancellation_publishes_settled_cancelled_event () =
  with_gate ~timeout_sec:5.0 (fun ~clock ~registry ~events ~gate ->
      Eio.Fiber.first
        (fun () ->
          ignore
            (gate.Gate.tool_approval
               (request ~tool_name:"Edit" ~input:(`Assoc []))))
        (fun () -> wait_until_pending registry ~clock);
      check_rejections [];
      check int "wait is removed after cancellation" 0
        (List.length (Registry.pending registry));
      check (list string) "cancellation emits settled(cancelled) so UI prompt clears"
        [ "requested(call-1,Run it?,policy: needs an operator's eye)"
        ; "settled(call-1,cancelled)" ]
        (event_labels events))

let test_unbounded_wait_stays_open_without_timer () =
  Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let registry = Registry.create () in
      let late = Masc.Keeper_late_approval.create () in
      let events = Events.create () in
      let wait_sec = ref None in
      let gate =
        Gate.create ~occurrence_for:(Fun.const None) ~origin:Gate.Non_slack ~redact_text:Fun.id ~registry
          ~late_approvals:late
          ~publish:(Keeper_chat_events_publish.publish events)
          ~clock ~base_path:workspace ~keeper_name:keeper ~timeout_sec:(fun () -> !wait_sec)
      in
      let outcome = ref None in
      Eio.Fiber.both
        (fun () ->
          outcome :=
            Some (gate.Gate.tool_approval (request ~tool_name:"Edit" ~input:(`Assoc []))))
        (fun () ->
          wait_until_pending registry ~clock;
          let wait = List.hd (Registry.pending registry) in
          check (option (float 0.0001)) "unbounded wait exposes no timeoutSec"
            None wait.timeout_sec;
          Eio.Time.sleep clock 0.05;
          check int "wait remains open after time elapses" 1
            (List.length (Registry.pending registry));
          check bool "explicit approval settles unbounded wait" true
            (Registry.settle ~base_path:workspace registry ~keeper_name:keeper
               ~tool_call_id:wait.tool_call_id ~approval_id:wait.approval_id
               Registry.Approve));
      check (option approval) "unbounded wait completes with operator approval"
        (Some Agent_core.Hooks.Approved) !outcome;
      wait_sec := Some 0.01;
      check approval "the same gate's next wait takes the changed time"
        Agent_core.Hooks.Timed_out
        (gate.Gate.tool_approval (request ~tool_name:"Edit" ~input:(`Assoc []))))

let () =
  run "keeper_tool_approval_gate"
    [ ( "deciding whether to ask"
      , [ test_case "a read runs without asking" `Quick
            test_a_read_runs_without_asking
        ; test_case "Execute delegates without duplicate interactive wait" `Quick
            test_execute_hook_delegates_without_interactive_wait
        ; test_case "filesystem calls delegate without native wait" `Quick test_filesystem_hook_delegates_without_interactive_wait
        ; test_case "a synthetic composition asks with its node name" `Quick
            test_a_synthetic_composition_asks_with_its_node_name
        ; test_case "the hook redacts before the question is cut" `Quick
            test_the_hook_redacts_before_the_question_is_cut
        ; test_case "other stages pass through" `Quick
            test_other_stages_pass_through
        ] )
    ; ( "asking"
      , [ test_case "an approval lets the call through" `Quick
            test_an_approval_lets_the_call_through
        ; test_case "unbounded wait stays open without timer" `Quick
            test_unbounded_wait_stays_open_without_timer
        ; test_case "a denial stops the call" `Quick test_a_denial_stops_the_call
        ; test_case "nobody answering does not admit the call" `Quick
            test_nobody_answering_does_not_admit_the_call
        ; test_case "the settled event is sent on every path" `Quick
            test_the_settled_event_is_sent_on_every_path
        ; test_case "cancellation emits settled(cancelled)" `Quick
            test_cancellation_publishes_settled_cancelled_event
        ; test_case "the listing carries what the gate published" `Quick
            test_the_listing_carries_what_the_gate_published
        ] )
    ]
