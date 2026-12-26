(* Whose words a turn's message is once the host puts the outcome of an approval
   after it, and what a judge of a later turn reads of the two. *)

open Alcotest
open Masc

module Speaker = Keeper_input_speaker
module Input = Keeper_turn_input
module Store = Keeper_canonical_turn_store

(* The outcome of an approval is written from the shipped prompt text. *)
let () = Prompt_defaults.init ()

let keeper_name = "alpha"
let asked = "알려 주세요.\n\nUse the release channel."
let rationale = "Use the release channel."
let account = { Speaker.channel = "slack"; user_id = Some "U1"; user_name = None }

let people =
  let keeper =
    match Keeper_identity.Keeper_id.of_string "beta" with
    | Some id -> id
    | None -> fail "keeper id fixture"
  in
  Speaker.
    [ Owner
    ; Owner_account account
    ; External account
    ; Guest account
    ; Keeper keeper
    ; Agent_session "client"
    ]
;;

(* A request sent again is the host's text and names who asked. *)
let sent_again requested_by = Speaker.sent_again ~requested_by ~request:asked

let speaker =
  testable
    (fun fmt speaker ->
       Format.pp_print_string fmt (Speaker.header_value (Speaker.Present speaker)))
    Speaker.equal
;;

let with_dir f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = Filename.temp_dir "turn-input-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let rejected =
  { Keeper_event_queue.approval_id = "approval-1"
  ; decision = Keeper_event_queue.Hitl_rejected rationale
  ; channel = Keeper_continuation_channel.unrouted "turn input test"
  }
;;

(* The input of a turn that [sender]'s message opened, with the outcome of an
   approval when there is one. *)
let admitted ~base_dir ~sender outcome =
  let context = Keeper_context_runtime.create ~eio:false ~system_prompt:"" in
  match
    Input.admit_answers
      ~resume:Keeper_turn_resume.Admitted_input
      ~answers:
        (Keeper_gate_replay.user_message_with_hitl_resolution
           ~base_path:base_dir
           ~user_message:asked
           outcome)
      ~answered_asks:[]
      ~metadata:Speaker.metadata
      ~keeper_name
      ~session:(Keeper_context_runtime.create_session ~session_id:"trace-1" ~base_dir)
      { Input.context
      ; history = Keeper_turn_history.Full (Keeper_context_runtime.checkpoint_of_context context)
      ; messages = []
      ; demotion_seed = []
      ; checkpoint = None
      ; user_message = asked
      ; speaker = sender
      ; user_blocks = None
      ; already_in_history = false
      }
  with
  | Ok input -> input
  | Error detail -> fail detail
;;

let writers messages =
  List.filter_map
    (fun (message : Agent_core.Types.message) ->
       match Speaker.classify message.metadata with
       | Speaker.Present speaker -> Some speaker
       | Speaker.Absent | Speaker.Invalid _ | Speaker.Duplicate -> None)
    messages
;;

let test_a_message_with_an_outcome_is_the_hosts () =
  with_dir
  @@ fun base_dir ->
  let woken = Speaker.(Host_prompt (Autonomous_wake { answered_asks = [ Owner ] })) in
  let resumed = Speaker.(Host_prompt Official_client_resume) in
  List.iter
    (fun (sender, writer) ->
       let input = admitted ~base_dir ~sender (Some rejected) in
       check speaker "who wrote the message with the outcome" writer input.Input.speaker;
       check
         (list speaker)
         "the copy put into the history says the same"
         [ writer ]
         (writers (Keeper_context_runtime.messages_of_context input.Input.context));
       let alone = admitted ~base_dir ~sender None in
       check speaker "a message without one stays its sender's" sender alone.Input.speaker)
    ((woken, woken)
     :: (resumed, resumed)
     :: List.map (fun person -> Speaker.Person person, sent_again person) people)
;;

(* The judge goes by the mark of each stored message. The run that asked for the
   approval kept the guest's message; the run that went on kept what the host
   sent again, with the guest named. A turn stored without a sender shows none,
   so its message is not taken for anybody's. *)
let test_a_later_judge_reads_the_request_and_the_outcome_apart () =
  with_dir
  @@ fun keepers_dir ->
  let stored = function
    | Ok value -> value
    | Error error -> fail (Store.store_error_to_string error)
  in
  let guest = Speaker.Guest account in
  let went_on = admitted ~base_dir:keepers_dir ~sender:(Speaker.Person guest) (Some rejected) in
  List.iteri
    (fun turn (user_input, input_speaker) ->
       let (_ : Store.canonical_turn) =
         Store.commit_turn
           ~keepers_dir
           ~keeper_id:keeper_name
           ~turn_id:(Ids.Turn_id.of_string (Printf.sprintf "trace-1#%d" turn))
           ~runtime_kind:Store.Official_cli
           ~runtime_id:"client.model"
           ~user_input
           ~input_speaker
           ~tool_calls_json:(`List [])
           ~assistant_output:"Noted."
           ~usage_json:(`Assoc [])
           ~created_at:(float_of_int turn)
           ()
         |> stored
       in
       ())
    [ "An older request.", None
    ; asked, Some (Speaker.Person guest)
    ; went_on.Input.user_message, Some went_on.Input.speaker
    ];
  let shown, omitted =
    Store.list_turns ~keepers_dir ~keeper_id:keeper_name
    |> stored
    |> List.concat_map Store.messages_of_canonical_turn
    |> Keeper_run_tools_setup.gate_history_slice ~first_message:0
  in
  check int "the judge is shown every message" 0 omitted;
  let users =
    List.map Keeper_context_core.message_of_json shown
    |> List.filter (fun (m : Agent_core.Types.message) -> m.role = User)
  in
  match users with
  | [ old; original; quote; outcome ] ->
    check bool "the older request stays unattributed" true
      (Speaker.classify old.metadata = Speaker.Absent);
    check (list speaker) "only the request and its recovered copy are the guest's"
      [ Speaker.Person guest; Speaker.Person guest
      ; Speaker.Host_prompt (Speaker.Request_sent_again { requested_by = guest; request = None })
      ]
      (writers users);
    check bool "the replay creates no fresh order" true
      (original.origin = Conversation && quote.origin = Recovery_instruction
       && outcome.origin = Recovery_instruction);
    let text (message : Agent_core.Types.message) = Agent_core.Types.text_of_content message.content in
    check string "the quote is exactly what was sent" asked (text quote);
    check bool "the outcome is retained" true (not (String.equal (text outcome) ""));
    check string "the split loses nothing" went_on.Input.user_message (text quote ^ text outcome)
  | _ -> fail "the request and the host outcome were not recovered separately"
;;

let test_unverifiable_replay_has_no_person () =
  let module Setup = Keeper_run_tools_setup in
  let guest = Speaker.Guest account in
  let replay speaker content =
    Agent_core.Types.make_message ~metadata:(Speaker.metadata speaker) ~role:User content
  in
  let legacy =
    Speaker.Host_prompt (Speaker.Request_sent_again { requested_by = guest; request = None })
  in
  let bound = sent_again guest in
  List.iter
    (fun (message : Agent_core.Types.message) ->
       let shown, omitted = Setup.gate_history_slice ~first_message:0 [ message ] in
       check int "kept as evidence" 0 omitted;
       match List.map Keeper_context_core.message_of_json shown with
       | [ evidence ] ->
         check bool "unverified text belongs to no person" true
           (evidence.origin = Recovery_instruction && Speaker.classify evidence.metadata = Speaker.Absent);
         check bool "the evidence is still there" true (message.content = evidence.content)
       | _ -> fail "unverified content was split or dropped")
    [ replay legacy [ Text (asked ^ rationale) ]
    ; replay bound [ Text (String.make (String.length asked) 'x' ^ rationale) ]
    ; replay bound [ Text "short" ]
    ; Agent_core.Types.make_message ~role:User
        ~metadata:(Speaker.metadata bound @ Speaker.metadata (Speaker.Person Speaker.Owner))
        [ Text (asked ^ rationale) ]
    ];
  let separated = replay bound [ Text asked; Text rationale ] in
  let shown, _ = Setup.gate_history_slice ~first_message:0 [ separated ] in
  (match List.map Keeper_context_core.message_of_json shown with
   | [ quote; outcome ] ->
     check bool "an existing block boundary preserves the outcome" true
       (quote.content = [ Text asked ] && outcome.content = [ Text rationale ])
   | _ -> fail "the host block was not separated");
  let too_large = replay bound [ Text asked; Text (String.make Setup.gate_history_budget_bytes 'x') ] in
  let shown, omitted = Setup.gate_history_slice ~first_message:0 [ too_large ] in
  check bool "the judge cannot get half the replay" true (List.is_empty shown);
  check int "one stored message was omitted" 1 omitted
;;

let () =
  run
    "keeper turn input"
    [ ( "who wrote it"
      , [ test_case
            "a message with the outcome of an approval is the host's"
            `Quick
            test_a_message_with_an_outcome_is_the_hosts
        ; test_case
            "a later judge reads the request and the outcome apart"
            `Quick
            test_a_later_judge_reads_the_request_and_the_outcome_apart
        ; test_case
            "an unverifiable replay has no person and the history budget keeps the pair together"
            `Quick
            test_unverifiable_replay_has_no_person
        ] )
    ]
;;
