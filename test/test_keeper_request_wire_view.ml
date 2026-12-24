(* The request is composed in the durable vocabulary and projected for the
   wire afterwards (RFC keeper-context-window-in-tokens §10.4): the window
   counts atoms of the checkpoint history whatever the dialect deletes, so a
   front read from another runtime's record names the same atom here. *)

module Keeper_carried_range = Masc.Keeper_carried_range
module Keeper_request_view = Masc.Keeper_request_view
module Keeper_turn_driver_try_provider = Masc.Keeper_turn_driver_try_provider
module Front = Masc.Keeper_carried_front
module Types = Agent_core.Types
module Window = Runtime_model_input_tail_window
module Replay = Agent_core.Llm_provider.Reasoning_replay_contract

let message role content : Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }
;;

let user text = message Types.User [ Types.Text text ]
let assistant text = message Types.Assistant [ Types.Text text ]

(* A response that was only reasoning: the stream ended before any text or
   tool call, as a repeated-reasoning cut leaves it. *)
let reasoning_only text =
  message Types.Assistant [ Types.Thinking { content = text; signature = None } ]
;;

(* Sizes play no part here. *)
let measure_message_bytes (_ : Types.message) = 1

(* An OpenAI-compatible binding replays no reasoning: the projection deletes
   the thinking block, and an assistant message left with nothing the wire
   can carry is deleted whole. *)
let provider_config =
  Agent_core.Llm_provider.Provider_config.make
    ~kind:Agent_core.Llm_provider.Provider_config.OpenAI_compat
    ~model_id:"model-a"
    ~base_url:"https://provider.example"
    ()
;;

(* Seven atoms: every [User] and [Assistant] message opens one. *)
let history =
  [ user "one"
  ; assistant "1"
  ; user "two"
  ; reasoning_only "hmm"
  ; user "three"
  ; assistant "3"
  ; user "four"
  ]
;;

(* A front measured on [history]: its index and the message that opens it. *)
let seed first_atom : Front.seed =
  match Window.atom_opening_digest history first_atom with
  | Some front_digest -> { first_atom; front = Model_input_front.At_atom front_digest; source = Front.Ledger }
  | None -> Alcotest.fail "the history has the seed's atom"
;;

let view ~front history : Keeper_request_view.request_view =
  match Keeper_turn_driver_try_provider.For_testing.request_view
    ~prepare_request_media:(fun _selected -> Ok (fun messages -> Ok messages))
    ~to_wire:(Agent_core.History.to_wire_message (Agent_core.History.Memory_store.create ()))
    ~provider_config
    ~measure_message_bytes
    ~measure_wire_bytes:(Masc.Keeper_model_input_wire_bytes.measurer ~config:provider_config)
    ~accepted:None ~front
    ~history_digest_at:(Window.atom_opening_digest history)
    ~current_turn_results:Keeper_carried_range.Current_turn_verbatim
    ~base_path:""
    ~turn_boundary:(Masc.Keeper_carried_front.Turn_boundary { end_atom = 0 })
    ~materialize:(fun ~pending:_ messages -> messages)
    history
  with
  | Ok view -> view
  | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
;;

let declined error =
  Alcotest.fail
    (Agent_core.Llm_provider.Reasoning_history_projection.error_to_string error)
;;

(* The contrast the order exists for: projected first, the same history has
   six atoms, every atom after the deleted one moves back one index, and a
   front measured on the history past that point opens with another message
   there: [for_history] drops it and the whole history starts over. *)
let test_projected_first_the_atom_count_would_be_the_dialects () =
  (* The dialect projects the wire form; read back as history, it is what a
     history-first window would have counted. This history holds no media. *)
  let media_store = Agent_core.History.Memory_store.create () in
  let media_ok = function
    | Ok value -> value
    | Error error -> Alcotest.fail (Agent_core.Error.to_string (Agent_core.Error.Media error))
  in
  match
    Agent_core.Llm_provider.Complete_common.transmitted_history
      ~config:provider_config
      (media_ok (Agent_core.History.to_wire_messages media_store history))
  with
  | Error error -> declined error
  | Ok wire ->
    let projected =
      List.map (fun message -> media_ok (Agent_core.History.of_wire_message media_store message)) wire
    in
    let _, atoms = Window.annotate projected in
    Alcotest.(check int) "one atom fewer" 6 atoms;
    Alcotest.(check bool) "a front measured on the history is dropped there" true
      (Front.for_history ~digest_at:(Window.atom_opening_digest projected) (seed 4)
       = Error Front.Front_message_differs)
;;

(* Reasoning provenance on a [User] message is a malformed history: the
   projection declines, and the carried range is handed over as the
   checkpoint holds it for the backend to refuse with its typed error. *)
let test_a_declined_projection_hands_over_the_carried_range () =
  let source =
    match
      Types.Reasoning_source.create
        ~provider_kind:Agent_core.Llm_provider.Provider_config.OpenAI_compat
        ~provider_instance:
          (Types.Reasoning_source.provider_instance
             ~base_url:"https://provider.example"
             ~request_path:"/v1/chat/completions")
        ~canonical_model_id:"model-a"
        ~replay_contract:
          { Replay.replay_policy = Replay.No_replay
          ; streaming = Replay.No_streaming_reasoning
          ; output_wire = Replay.No_output_control; content_carrier = Canonical_blocks
          }
    with
    | Ok source -> source
    | Error detail -> Alcotest.fail detail
  in
  let malformed =
    { (user "four") with Types.metadata = Types.Reasoning_source.metadata source }
  in
  let v = view ~front:None [ user "one"; assistant "1"; malformed ] in
  Alcotest.(check bool) "declined" true (Result.is_error v.Keeper_request_view.transmitted);
  Alcotest.(check int) "the carried range stands in" 3 (List.length v.Keeper_request_view.carried)
;;

let () =
  Alcotest.run
    "keeper_request_wire_view"
    [ ( "order"
      , [ Alcotest.test_case "projected first the count would be the dialect's" `Quick
            test_projected_first_the_atom_count_would_be_the_dialects
        ; Alcotest.test_case "a declined projection hands over the carried range" `Quick
            test_a_declined_projection_hands_over_the_carried_range
        ] )
    ]
;;
