open Alcotest
open Masc
open Test_keeper_official_client_host_fixture

module Host = Keeper_official_client_host

(* A goal's stored images come back in the type every official-client runtime
   takes: the stored bytes as base64, in goal order, with the goal's texts
   joined by newlines. A source this process never read, and a block no
   transport projects, are refused rather than dropped. *)
let test_goal_images_are_read_back_as_the_runtimes_image_input () =
  let media_store = Agent_core.History.Memory_store.create () in
  let stored media_type raw =
    match media_store.Agent_core.History.put ~media_type ~raw with
    | Ok stored ->
      Agent_core.Types.Image { media_type; source = Agent_core.Types.Stored stored }
    | Error _ -> fail "the media store refused the image"
  in
  let project blocks =
    Host.text_and_images_of_blocks
      ~media_store ~runtime_label:"Codex" ~field:"goal_blocks" blocks
  in
  (match
     project
       [ text "first"
       ; stored "image/png" "png-bytes"
       ; text "second"
       ; stored "image/jpeg" "jpeg-bytes"
       ]
   with
   | Error _ -> fail "a goal of texts and stored images was refused"
   | Ok (prompt, images) ->
     check string "texts are joined in goal order" "first\nsecond" prompt;
     check
       (list (pair string string))
       "images keep goal order and carry the stored bytes as base64"
       [ "image/png", "cG5nLWJ5dGVz"; "image/jpeg", "anBlZy1ieXRlcw==" ]
       (List.map
          (fun (image : Runtime_official_client_tool.image_input) ->
            ( image.Runtime_official_client_tool.media_type
            , image.Runtime_official_client_tool.base64_data ))
          images);
     check
       (result unit string)
       "the shared turn image check accepts what the projection builds"
       (Ok ())
       (Runtime_official_client_tool.validate_image_inputs images));
  (match project [ text "only text" ] with
   | Error _ -> fail "a goal of text alone was refused"
   | Ok (prompt, images) ->
     check string "a goal of text alone is the text" "only text" prompt;
     check int "and carries no image" 0 (List.length images));
  let refusal blocks =
    match project blocks with
    | Ok _ -> fail "the goal was accepted"
    | Error error -> Agent_core.Error.category_label (Agent_core.Error.category error)
  in
  let configuration = Agent_core.Error.category_label Agent_core.Error.Config_category in
  let png source = Agent_core.Types.Image { media_type = "image/png"; source } in
  check string "an image that is a URL is a configuration error" configuration
    (refusal [ png (Agent_core.Types.Url "https://example.invalid/a.png") ]);
  check string "an image that is a provider file id is a configuration error"
    configuration
    (refusal [ png (Agent_core.Types.File_id "file-1") ]);
  check string "a block no transport projects is a configuration error" configuration
    (refusal [ text "kept"; Agent_core.Types.RedactedThinking "payload" ]);
  check string "an image the store does not hold is a media error"
    (Agent_core.Error.category_label Agent_core.Error.Media_category)
    (refusal
       [ png (Agent_core.Types.Stored (Agent_core.History.stored_of_raw "never put")) ])
;;

let prepare messages =
  Host.prepare_turn ~composed_context:None
    ~runtime_label:"Fixture"
    ~keeper_name:"seed-fixture"
    ~turn_count:1
    ~system_prompt:"SYS"
    ~tools:[]
    ~initial_messages:messages
    ~model_input_projection:None
    ~hooks:None
    ~configured_reasoning_effort:None
;;

let prepare_prompt ?(hooks = None) ?(composed_context = None) system_prompt =
  Host.prepare_turn
    ~runtime_label:"Fixture"
    ~keeper_name:"prompt-fixture"
    ~turn_count:1
    ~system_prompt
    ~tools:[]
    ~initial_messages:[ msg Agent_core.Types.User "history" ]
    ~model_input_projection:None
    ~hooks
    ~composed_context
    ~configured_reasoning_effort:None
;;

(* The refusal is checked on the typed [InvalidConfig] field, not on a
   substring of the detail. *)
let check_refused_system_prompt what result =
  match result with
  | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; _ })) ->
    check string (what ^ " names the prompt field") "system_prompt" field
  | Error error ->
    fail (what ^ " failed elsewhere: " ^ Agent_core.Error.to_string error)
  | Ok _ -> fail (what ^ " was admitted")
;;

let test_blank_system_prompt_is_refused () =
  check_refused_system_prompt "a whitespace prompt" (prepare_prompt " \n\t ");
  check_refused_system_prompt "an empty prompt" (prepare_prompt "")
;;

(* The override is applied before the check, so a hook cannot blank the
   prompt past it either. *)
let test_hook_override_to_blank_system_prompt_is_refused () =
  let hooks =
    { Agent_core.Hooks.empty with
      before_turn_params =
        Some
          (fun _ ->
             Agent_core.Hooks.AdjustParams
               { Agent_core.Hooks.default_turn_params with
                 system_prompt_override = Some "   "
               })
    }
  in
  check_refused_system_prompt
    "a hook override to whitespace"
    (prepare_prompt ~hooks:(Some hooks) "SYS")
;;

(* A Goal is an observation, so its nonblank bytes cannot supply the Keeper
   instructions the official lane already requires. The assembly is published
   by the actual hook; reading it before that hook would miss this refusal. *)
let test_goal_observation_cannot_mask_blank_keeper_instructions () =
  let prepare_composed ~initial ~override () =
    let issued = ref None in
    let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
        let current_params = {current_params with system_prompt_override=override} in
        let base_system_prompt = Option.value ~default:initial current_params.system_prompt_override in
        let partition = Keeper_context_layers.singleton Keeper_context_layers.Active_goals
            "Goal observation: current revision and reported measurement 1/3" in
        let assembly = Keeper_run_prompt.assemble_request_context ~skill_catalog:None ~checkpoint_owner:Runtime_execution.Official_client ~system:(system_of_text base_system_prompt)
            ~post_tool_round:false ~previous_assembly:None ~dynamic_context_partition:(Some partition)
            ~existing_extra_system_context:None
            ~blocks:[Prompt_block_id.Dynamic_context, Keeper_context_layers.text partition] in
        issued := Some assembly;
        Agent_core.Hooks.AdjustParams {current_params with
          extra_system_context=assembly.extra_system_context;
          system_prompt_override=Keeper_context_assembly.system_prompt_override
            ~previous:current_params.system_prompt_override assembly}
      | BeforeTurn _ | AfterTurn _ | AfterRestoredTurn _ | PreToolUse _ | PostToolUse _ | PostToolUseFailure _
      | OnStop _ | OnError _ | OnToolError _ -> Agent_core.Hooks.Continue)} in
    let result = prepare_prompt ~hooks:(Some hooks)
        ~composed_context:(Some (fun () -> !issued)) initial in
    check bool "the actual hook issued an observation carrier" true
      (match !issued with
       | Some {system_prompt=Some {observations=_ :: _;_};_} -> true
       | Some _ | None -> false);
    result in
  List.iter (fun (initial, override) -> check_refused_system_prompt
      "observation over blank selected Keeper instructions"
      (prepare_composed ~initial ~override ()))
    ["",None; " \n\t ",None; "valid configured instructions",Some "";
     "valid configured instructions",Some " \n\t "];
  match prepare_composed ~initial:"" ~override:(Some "valid selected instructions") () with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok prepared -> check bool "a valid selected override and its Goal remain admitted" true
      (String.starts_with ~prefix:"valid selected instructions\n\n" prepared.Host.system_prompt)
;;

let test_non_blank_system_prompt_reaches_the_lane_unchanged () =
  match prepare_prompt "  SYS with edges  " with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok prepared ->
    check
      string
      "the prompt is passed through as given"
      "  SYS with edges  "
      prepared.Host.system_prompt
;;

let test_extra_system_context_keeps_typed_provenance () =
  let initial_messages = [ msg Agent_core.Types.User "history" ] in
  let projected_messages = ref None in
  let hooks =
    { Agent_core.Hooks.empty with
      before_turn_params =
        Some
          (fun event ->
             match event with
             | Agent_core.Hooks.BeforeTurnParams { current_params; _ } ->
               Agent_core.Hooks.AdjustParams
                 { current_params with
                   extra_system_context = Some "dynamic context"
                 }
             | _ -> Agent_core.Hooks.Continue)
    }
  in
  let result =
    Host.prepare_turn ~composed_context:None
      ~runtime_label:"Fixture"
      ~keeper_name:"provenance-fixture"
      ~turn_count:1
      ~system_prompt:"SYS"
      ~tools:[]
      ~initial_messages
      ~model_input_projection:
        (Some
           (fun ~tools:_ messages ->
              projected_messages := Some messages;
              Ok messages))
      ~hooks:(Some hooks)
      ~configured_reasoning_effort:None
  in
  (match result with
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> ());
  match !projected_messages with
  | None -> fail "official-client projection did not observe the provider input"
  | Some messages ->
    check int "one typed context carrier appended" 2 (List.length messages);
    let carrier = List.nth messages 1 in
    check bool "context stays on the system channel" true (carrier.role = System);
    check string
      "context text stays byte-identical"
      "dynamic context"
      (Agent_core.Types.text_of_content carrier.content);
    check
      bool
      "context retains typed provenance"
      true
      (carrier.origin = Agent_core.Types.System_context);
    (match
       Keeper_agent_prompt_metrics.provider_content_of_transmitted
         ~outside_context_present:false
         ~prompt_context_present:true
         ~messages
     with
     | Error failure ->
       fail
         ("input composition could not identify the typed carrier: "
          ^ Keeper_agent_prompt_metrics.provenance_failure_reason failure)
     | Ok retained ->
       check int "typed carrier is removed exactly once" 1 (List.length retained);
       check string
         "original history remains"
         "history"
         (Agent_core.Types.text_of_content (List.hd retained).content))
;;

let text_of (m : Agent_core.Types.message) =
  m.content
  |> List.filter_map (function Agent_core.Types.Text t -> Some t | _ -> None)
  |> String.concat ""
;;

(* An official-client turn 1 seeds the vendor conversation with the whole
   history, so an unbounded seed is what pins a keeper at turn_count = 1
   forever: it overflows the model window, never reaches turn 2, and a fresh
   session makes the next turn a start turn again. Measured on the live fleet
   as claude_code ~2,227,119 tokens against a 1,000,000 limit and codex "ran
   out of room in the model's context window".

   The history is 240 messages because the cut is quantized to
   [messages_per_window] (120): a handful of messages has no cut position below
   "keep everything", so a small fixture would exercise the refusal path
   instead of the windowing path and prove nothing about either. Real keepers
   carry thousands. *)
let seed_history () =
  List.init 240 (fun i ->
    msg
      (if i mod 2 = 0 then Agent_core.Types.User else Agent_core.Types.Assistant)
      (Printf.sprintf "history message %03d" i))
;;

(* The seed reaches the provider whole. This is the assertion that fails if a
   preemptive cut is reintroduced here: the provider owns its context window
   and refuses an oversized conversation in a typed terminal that the shrink
   sequence retries, so a second ceiling applied before that one could only
   discard history the provider had not yet objected to. Byte count is checked
   alongside the message count because a cut that replaced content while
   keeping the list length would pass a count-only check. *)
let test_seed_reaches_the_provider_whole () =
  let messages = seed_history () in
  let total = List.fold_left (fun acc m -> acc + Host.measure_message_bytes m) 0 messages in
  match prepare messages with
  | Error e ->
    fail ("a large seed must not fail the turn: " ^ Agent_core.Error.to_string e)
  | Ok prepared ->
    check int "keeps every message" 240 (List.length prepared.messages);
    let kept =
      List.fold_left (fun acc m -> acc + Host.measure_message_bytes m) 0 prepared.messages
    in
    check int "keeps every byte" total kept;
    (match prepared.messages with
     | first :: _ ->
       check string "keeps the oldest" "history message 000" (text_of first)
     | [] -> fail "the seed must not be emptied");
    (match List.rev prepared.messages with
     | last :: _ ->
       check string "keeps the newest" "history message 239" (text_of last)
     | [] -> fail "the seed must not be emptied")
;;

(* Two atoms the Memory writer read, then one the keeper is still on. *)
let absorbed_messages =
  [ msg Agent_core.Types.User "Build the patch."
  ; msg Agent_core.Types.Assistant "The build passed."
  ]
;;

let start_seed_messages =
  absorbed_messages @ [ msg Agent_core.Types.User "Now review it." ]
;;

let working_state = "Build passed. Review is open."

(* Every atom of [absorbed_messages] is read. *)
let absorbed_end = snd (Runtime_model_input_tail_window.annotate absorbed_messages)

(* The writer's read end after [absorbed_messages], with the working state it
   committed ([state], the fixture's by default). *)
let absorbed ?(state = working_state) () =
  Keeper_turn_continuity.Covered { Keeper_turn_continuity.end_atom = absorbed_end; working_state = Some state }
;;

(* The same read end with no working state. *)
let read_end_alone end_atom = Keeper_turn_continuity.Covered { Keeper_turn_continuity.end_atom; working_state = None }

let start_range_runtime = "claude_code.claude-sonnet-5"

let start_range
      ?(librarian_front = Keeper_turn_continuity.No_read_end)
      ?(own_first_atom = 0)
      ?(turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 })
      ?carried_front_seed
      messages
  =
  Host.carried_start_range
    ~keeper_name:"alpha"
    ~runtime_id:start_range_runtime
    ~carried_front_seed
    ~librarian_front
    ~own_first_atom
    ~turn_start
    messages
;;

let texts messages =
  List.filter_map
    (fun (message : Agent_core.Types.message) ->
       match message.content with
       | [ Agent_core.Types.Text text ] -> Some text
       | _ -> None)
    messages
;;

(* The atoms the writer read are in the keeper's memory, so the seed starts
   after them and carries the working state in their place. *)
let test_a_start_seed_begins_at_the_librarian_position () =
  let carried = start_range ~librarian_front:(absorbed ()) start_seed_messages in
  check int "the first atom is the one the writer did not read"
    absorbed_end carried.Host.first_atom;
  check bool "the front says so" true
    (match carried.Host.front with
     | Host.Covered_with_working_state { end_atom } -> end_atom = absorbed_end
     | Host.Carried_seed _ | Host.Lane_cut | Host.Turn_start | Host.Turn_start_unknown _ | Host.Past_refused_start _ | Host.Past_librarian_point _
     | Host.Covered _ -> false);
  check string "and the log names it after the Agent Core lane's word"
    "covered_with_working_state"
    (Host.carried_start_front_to_string carried.Host.front);
  let carried_texts = texts carried.Host.messages in
  let ends_with ~suffix text =
    let extra = String.length text - String.length suffix in
    extra >= 0 && String.equal (String.sub text extra (String.length suffix)) suffix
  in
  check bool "the working state is carried" true
    (List.exists (ends_with ~suffix:working_state) carried_texts);
  check bool "the read atoms are not" false
    (List.exists (String.equal "The build passed.") carried_texts);
  check bool "the atom the keeper is still on is" true
    (List.exists (String.equal "Now review it.") carried_texts)
;;

(* A working state the window cannot carry beside the atoms after it is
   left out, and the range goes from the read end alone with the same
   atoms. The budget fits the read end's range exactly. *)
let test_a_working_state_the_window_cannot_carry_is_left_out () =
  let module Window = Runtime_model_input_tail_window in
  let with_state = absorbed ~state:(String.make 10_000 's') () in
  let position = read_end_alone absorbed_end in
  let range librarian_front = start_range ~librarian_front start_seed_messages in
  let alone = range position in
  let labelled, atom_count = Window.annotate alone.Host.messages in
  let _, floor_bytes =
    Window.project_from_atom ~first_message:0 ~allow_empty_history:true
      ~measure_message_bytes:Host.measure_message_bytes ~first_atom:atom_count
      alone.Host.messages
  in
  let atom_bytes =
    List.fold_left
      (fun bytes (message, label) ->
         match label with
         | Window.Pinned -> bytes
         | Window.Atom (_ : int) -> bytes + Host.measure_message_bytes message)
      0 labelled
  in
  let compose librarian_front =
    let carried = range librarian_front in
    Window.project_with_drop ~measure_message_bytes:Host.measure_message_bytes
      ~capacity_bytes:(floor_bytes + atom_bytes) ~reserved_bytes:0 carried.Host.messages
    |> Result.map_error Window.budget_error_to_core_error
    |> Result.map (fun (projection : Window.projection) ->
      { Host.carried
      ; sent = projection.Window.messages
      ; atoms_kept = projection.Window.atom_count - projection.Window.dropped_atoms
      })
  in
  let require = function
    | Ok value -> value
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  let position_alone = compose position |> require in
  check int "the budget keeps every atom of the position's range" atom_count
    position_alone.Host.atoms_kept;
  check bool "the same budget cannot carry the working state" true
    (Result.is_error (compose with_state));
  let composed =
    Host.compose_librarian_range ~keeper_name:"alpha" ~runtime_id:start_range_runtime ~compose
      with_state
    |> require
  in
  check bool "the working state is left out" false
    (List.exists Window.is_working_state composed.Host.sent);
  check int "the atoms are the ones the position alone keeps" position_alone.Host.atoms_kept
    composed.Host.atoms_kept
;;

(* A reading that does not describe these messages leaves the lane's own
   front standing. *)
let test_a_seed_without_a_librarian_position_is_unchanged () =
  let carried = start_range start_seed_messages in
  check int "starts at the oldest atom" 0 carried.Host.first_atom;
  check bool "the turn start, which is 0 with no completed turn" true
    (match carried.Host.front with
     | Host.Turn_start -> true
     | Host.Carried_seed _ | Host.Lane_cut | Host.Turn_start_unknown _ | Host.Past_refused_start _ | Host.Past_librarian_point _ | Host.Covered_with_working_state _
     | Host.Covered _ -> false)
;;

(* RFC-librarian-lifecycle §4.10: a new session whose seed this runtime
   refused opens strictly after where that seed opened. The Librarian read
   two atoms; three more follow, and the last completed turn ended at 4. *)
let refused_seed_messages =
  absorbed_messages
  @ [ msg Agent_core.Types.User "Now review it."
    ; msg Agent_core.Types.Assistant "Reviewed."
    ; msg Agent_core.Types.User "Ship it."
    ]
;;

let latest_log_seq () =
  match Log.Ring.recent ~limit:1 () with
  | [] -> -1
  | entry :: _ -> entry.Log.Ring.seq
;;

let warnings_for ~keeper_name ~since_seq =
  Log.Ring.recent ~since_seq ~min_level:(Log.level_to_int Log.Warn) ()
  |> List.filter (fun (entry : Log.Ring.entry) ->
    Option.equal String.equal entry.keeper_name (Some keeper_name))
  |> List.length
;;

(* An unknown turn start is reported by the range a lane sends, not by
   composing one: a Claude Code resume composes a range it never sends, and
   with a Librarian position in hand the unknown start decides nothing. *)
let test_an_unknown_turn_start_is_reported_by_the_range_sent () =
  let unknown = Keeper_carried_front.Turn_boundary_unknown { reason = "no end line matches" } in
  let before_opening = latest_log_seq () in
  let opened = start_range ~turn_start:unknown start_seed_messages in
  check bool "nothing else chose the start" true
    (match opened.Host.front with
     | Host.Turn_start_unknown _ -> true
     | Host.Carried_seed _ | Host.Lane_cut | Host.Turn_start | Host.Past_refused_start _ | Host.Past_librarian_point _
     | Host.Covered_with_working_state _ | Host.Covered _ -> false);
  check int "composing the range says nothing" 0
    (warnings_for ~keeper_name:"alpha" ~since_seq:before_opening);
  let before_sending = latest_log_seq () in
  Host.warn_if_sent_on_unknown_start ~keeper_name:"alpha" opened.Host.front;
  check int "sending it is reported once" 1
    (warnings_for ~keeper_name:"alpha" ~since_seq:before_sending);
  let decided =
    start_range
      ~librarian_front:(absorbed ())
      ~turn_start:unknown start_seed_messages
  in
  check bool "the read end chose the start" true
    (match decided.Host.front with
     | Host.Covered_with_working_state _ -> true
     | Host.Carried_seed _ | Host.Lane_cut | Host.Turn_start | Host.Turn_start_unknown _ | Host.Past_refused_start _ | Host.Past_librarian_point _
     | Host.Covered _ -> false);
  let before_librarian = latest_log_seq () in
  Host.warn_if_sent_on_unknown_start ~keeper_name:"alpha" decided.Host.front;
  check int "a range the unknown start did not open is not reported" 0
    (warnings_for ~keeper_name:"alpha" ~since_seq:before_librarian)
;;

(* The Librarian read through the last completed turn, so the position names
   the atom this request has to answer. A range always carries the newest
   atom, so the position is clamped and that turn is sent again beside the
   summary — a request with a summary and nothing to answer is the view a
   provider refuses. *)
let test_a_fully_absorbed_history_still_carries_its_newest_atom () =
  let carried = start_range ~librarian_front:(absorbed ()) absorbed_messages in
  check int "the range starts one atom before the read end"
    (absorbed_end - 1) carried.Host.first_atom;
  check bool "and still says the read end named the front" true
    (match carried.Host.front with
     | Host.Covered_with_working_state { end_atom } -> end_atom = absorbed_end
     | _ -> false);
  check bool "the newest atom is on the wire" true
    (List.exists (String.equal "The build passed.") (texts carried.Host.messages));
  check bool "and the read atom before it is not" false
    (List.exists (String.equal "Build the patch.") (texts carried.Host.messages))
;;

(* The read end and the opener of a range that opened past the read end. *)
let past_librarian_point (carried : Host.carried_start) =
  match carried.Host.front with
  | Host.Past_librarian_point { end_atom; opened_at } -> Some (end_atom, opened_at)
  | Host.Carried_seed _ | Host.Lane_cut | Host.Turn_start | Host.Turn_start_unknown _
  | Host.Past_refused_start _ | Host.Covered_with_working_state _ | Host.Covered _ -> None
;;

(* The lane's own cut is later than what the Librarian read: the request must
   not widen back to the Librarian's position. The working state still goes
   in front of the cut's range (RFC-librarian-lifecycle §4.10, rule 4): it
   covers the atoms before the read end, and the range holds none of them. *)
let test_a_later_lane_cut_wins () =
  let carried =
    start_range
      ~librarian_front:(absorbed ())
      ~own_first_atom:(absorbed_end + 1)
      refused_seed_messages
  in
  check int "the later position stands" (absorbed_end + 1) carried.Host.first_atom;
  check bool "the lane's cut opened it past the read end" true
    (match past_librarian_point carried with
     | Some (end_atom, Host.Opened_at_lane_cut) -> end_atom = absorbed_end
     | Some
         ( _
         , (Host.Opened_at_seed _ | Host.Opened_at_turn_start | Host.Opened_on_newest_atom _) )
     | None -> false);
  check string "and the log names both" "past_librarian_point:lane_cut"
    (Host.carried_start_front_to_string carried.Host.front);
  check bool "the working state is carried" true
    (List.exists Runtime_model_input_tail_window.is_working_state carried.Host.messages);
  check bool "the atom between the read end and the cut is not" false
    (List.exists (String.equal "Now review it.") (texts carried.Host.messages))
;;

(* The turn start is where a request with no absorbed point begins, so it is
   not weighed against the Librarian: a position behind the last completed
   turn still wins, and the atoms between the two go out instead of being
   neither carried nor summarised. *)
let test_a_librarian_position_behind_the_turn_start_still_wins () =
  let carried =
    start_range
      ~librarian_front:(absorbed ())
      ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = absorbed_end + 1 })
      start_seed_messages
  in
  check int "the range starts where the writer read" absorbed_end
    carried.Host.first_atom;
  check bool "and the front is the read end's" true
    (match carried.Host.front with
     | Host.Covered_with_working_state { end_atom } -> end_atom = absorbed_end
     | Host.Carried_seed _ | Host.Lane_cut | Host.Turn_start | Host.Turn_start_unknown _ | Host.Past_refused_start _ | Host.Past_librarian_point _
     | Host.Covered _ -> false)
;;

(* The writer's read end comes with no working state (it has committed
   none): the range starts there and carries nothing for the atoms before
   it, which are in the keeper's memory -- the start the Agent Core lane
   takes for the same read end. *)
let test_a_read_position_alone_starts_the_range_without_a_working_state () =
  let end_atom = 2 in
  let carried =
    start_range
      ~librarian_front:(read_end_alone end_atom)
      ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
      start_seed_messages
  in
  check int "the range starts at the read position" end_atom carried.Host.first_atom;
  check bool "the front says so" true
    (match carried.Host.front with
     | Host.Covered { end_atom = at } -> at = end_atom
     | Host.Carried_seed _ | Host.Lane_cut | Host.Turn_start | Host.Turn_start_unknown _ | Host.Past_refused_start _ | Host.Past_librarian_point _
     | Host.Covered_with_working_state _ -> false);
  check string "and logs the Agent Core lane's word for it" "covered"
    (Host.carried_start_front_to_string carried.Host.front);
  let carried_texts = texts carried.Host.messages in
  check bool "the read atoms are not sent" false
    (List.exists (String.equal "The build passed.") carried_texts);
  check bool "the atom after the position is" true
    (List.exists (String.equal "Now review it.") carried_texts);
  check bool "no working state is invented" false
    (List.exists
       (String.starts_with ~prefix:"[Librarian working state:")
       carried_texts)
;;

(* A read end with no working state that the lane's own cut has passed loses
   to the cut, and nothing goes in front of the cut's range. *)
let test_a_read_position_behind_the_lane_cut_loses () =
  let carried =
    start_range
      ~librarian_front:(read_end_alone 1)
      ~own_first_atom:2
      start_seed_messages
  in
  check int "the cut stands" 2 carried.Host.first_atom;
  check bool "and the front is the lane's" true
    (match carried.Host.front with
     | Host.Lane_cut -> true
     | Host.Carried_seed _ | Host.Turn_start | Host.Turn_start_unknown _ | Host.Past_refused_start _ | Host.Past_librarian_point _
     | Host.Covered_with_working_state _ | Host.Covered _ -> false)
;;

(* #39445: the bundle's declaration decides each tool's loading; without one
   every tool keeps the on-demand shape the lanes had before. *)
let test_loading_plan_names_the_on_demand_tools () =
  let is_on_demand plan name =
    match Host.loading_of_plan plan name with
    | Runtime_official_client_tool.On_demand -> true
    | Runtime_official_client_tool.Upfront -> false
  in
  check bool "no declaration keeps a tool on demand" true
    (is_on_demand Host.All_on_demand "masc_board_post");
  let declared =
    Host.declared_plan ~on_demand:[ "masc_board_post" ] ~result_bounds:[]
  in
  check bool "a named tool loads on demand" true
    (is_on_demand declared "masc_board_post");
  check bool "an unnamed tool loads upfront" false
    (is_on_demand declared "keeper_task_done")
;;

let suites =
  [ ( "goal projection"
    , [ test_case
            "stored goal images come back as the runtimes' image input"
            `Quick
            test_goal_images_are_read_back_as_the_runtimes_image_input
      ] )
  ; ( "start-turn seed budget"
    , [ test_case
            "extra context keeps typed provenance"
            `Quick
            test_extra_system_context_keeps_typed_provenance
      ; test_case
            "seed reaches the provider whole"
            `Quick
            test_seed_reaches_the_provider_whole
      ] )
  ; ( "system prompt refusal"
    , [ test_case "a blank prompt is refused" `Quick test_blank_system_prompt_is_refused
      ; test_case "Goal observations cannot mask blank Keeper instructions" `Quick
            test_goal_observation_cannot_mask_blank_keeper_instructions
      ; test_case
            "a hook override to blank is refused"
            `Quick
            test_hook_override_to_blank_system_prompt_is_refused
      ; test_case
            "a non-blank prompt reaches the lane unchanged"
            `Quick
            test_non_blank_system_prompt_reaches_the_lane_unchanged
      ] )
  ; ( "where a start seed begins"
    , [ test_case
            "it begins at the Librarian position"
            `Quick
            test_a_start_seed_begins_at_the_librarian_position
      ; test_case "a working state the window cannot carry is left out" `Quick
            test_a_working_state_the_window_cannot_carry_is_left_out
      ; test_case
            "without one the lane's own front stands"
            `Quick
            test_a_seed_without_a_librarian_position_is_unchanged
      ; test_case
            "an unknown turn start is reported by the range sent"
            `Quick
            test_an_unknown_turn_start_is_reported_by_the_range_sent
      ; test_case
            "a later lane cut wins"
            `Quick
            test_a_later_lane_cut_wins
      ; test_case
            "a Librarian position behind the turn start still wins"
            `Quick
            test_a_librarian_position_behind_the_turn_start_still_wins
      ; test_case
            "a read position alone starts the range without a working state"
            `Quick
            test_a_read_position_alone_starts_the_range_without_a_working_state
      ; test_case
            "a read position behind the lane cut loses"
            `Quick
            test_a_read_position_behind_the_lane_cut_loses
      ; test_case
            "a fully absorbed history still carries its newest atom"
            `Quick
            test_a_fully_absorbed_history_still_carries_its_newest_atom
      ; test_case
            "the loading plan names the on-demand tools"
            `Quick
            test_loading_plan_names_the_on_demand_tools
      ] )
  ]
