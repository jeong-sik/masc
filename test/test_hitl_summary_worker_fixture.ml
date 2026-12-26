open Alcotest

module EO = Agent_core.Exact_output

module Q = Masc.Keeper_approval_queue

module Schema = Masc.Keeper_structured_output_schema
module Worker = Masc.Hitl_summary_worker
module Request = Masc.Hitl_summary_request

let yojson = testable Yojson.Safe.pretty_print Yojson.Safe.equal

let captured ?(reads_results = false) entry =
  Request.capture_context_bundle ~reads_results ~entry |> fst
;;

let context_bundle ?reads_results entry =
  match captured ?reads_results entry |> Masc.Lane_addon_action.canonical with
  | Ok bundle -> bundle
  | Error detail -> fail detail
;;

let judge_schema_instruction () =
  EO.make_output_requirement
    ~schema:Schema.hitl_context_summary_schema
    ~minimum_guarantee:EO.Json_syntax
  |> EO.schema_instruction_text
;;

let judgment_json judgment =
  `Assoc
    [ "context_summary", `String "The exact action matches visible context."
    ; "key_questions", `List [ `String "Is the target current?" ]
    ; "judgment", `String judgment
    ; "rationale", `String "The visible evidence supports this judgment."
    ]
;;

let with_temp_dir prefix f =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () -> f path)
;;

let save_in_masc ~base_path path contents =
  let path = Filename.concat base_path (Filename.concat ".masc" path) in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path contents
;;

let declare_keeper ?group ~base_path ~instructions keeper_name =
  save_in_masc
    ~base_path
    (Printf.sprintf "config/keepers/%s.toml" keeper_name)
    (Printf.sprintf
       "[keeper]\ninstructions = %S\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n%s"
       instructions
       (Option.fold ~none:"" ~some:(Printf.sprintf "group = %S\n") group))
;;

let install_queue base_path =
  Q.For_testing.reset_runtime_state ();
  Masc.Keeper_registry.For_testing.clear ();
  match Q.install_persistence ~base_path with
  | Ok _ -> ()
  | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
;;

let ensure_registered_keeper ~base_path keeper_name =
  match Masc.Keeper_registry.get ~base_path keeper_name with
  | Some _ -> ()
  | None ->
    let meta =
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String keeper_name
          ; "trace_id", `String ("trace-" ^ keeper_name)
          ])
      |> Result.get_ok
    in
    ignore
      (Masc.Keeper_registry.register_offline
         ~base_path
         keeper_name
         meta)
;;

let pending_entry
      ?(input_tag = "default")
      ?(keeper_name = "keeper")
      ?(include_request_context = true)
      ?turn
      ?destination
      ~base_path
      ()
  =
  let place = Option.map (fun place -> Masc.Keeper_gate.destination_key, place) destination in
  let fields =
    match turn with
    | Some (context : Masc.Keeper_gate.causal_context) ->
      Yojson.Safe.Util.to_assoc (context.snapshot ())
    | None ->
      [ ( "initial"
        , `Assoc
            [ "history_messages", `List [ `String "older turn" ]
            ; "user_message", `String "inspect the exact requested operation"
            ; "dynamic_context", `String "current context"
            ] )
      ; "completed_tool_calls", `List []
      ]
  in
  let request_context = `Assoc (fields @ Option.to_list place) in
  let id =
    match
      Q.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name
        ~tool_name:"external-effect"
        ~call_summary:None
        ~input:
          (`Assoc
             [ "target", `String "document"
             ; "body", `String "hello"
             ; "input_tag", `String input_tag
             ])
        ~base_path
        ?request_context:
          (if include_request_context then Some request_context else None)
        ()
    with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match Q.mark_summary_pending ~id with
   | Ok true -> ()
   | Ok false -> fail "summary did not enter pending state"
   | Error error -> fail (Masc.Keeper_approval_queue_result.summary_transition_error_to_string error));
  match Q.For_testing.get_pending_entry_unchecked ~id with
  | Some entry ->
    ensure_registered_keeper ~base_path entry.keeper_name;
    entry
  | None -> fail "pending approval disappeared"
;;

let publish_lane ?(official_clients = []) ?(max_output_tokens = Some 4_096) ?runtime_observations
      slot_ids snapshot =
  match
    Runtime.publish_exact_output_registry
      ?runtime_observations
      ~cli_runtime_ids:official_clients
      ~lanes:
        [ { Runtime_schema.owner = Option.get (Runtime_schema.exact_lane_owner_of_key (Worker.For_testing.lane_id))
          ; enabled = true
          ; steps = Own []
          ; slot_ids = slot_ids @ official_clients
          ; max_output_tokens
          }
        ]
      snapshot
  with
  | Ok _ -> ()
  | Error detail -> fail detail
;;

let run_eio f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env
    ~net
    ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
  @@ fun () -> f ~sw ~net ~clock
;;

let prepare_exn entry =
  match Worker.For_testing.prepare_flow ~entry with
  | Ok prepared -> prepared
  | Error detail -> fail detail
;;

let require_executed = function
  | Worker.Executed -> ()
  | Worker.Identity_unbound_blocked ->
    fail "registered HITL exact-flow owner stopped before binding an identity"
  | Worker.Exact_rejection_blocked _ ->
    fail "registered HITL exact-flow owner hit a deterministic exact rejection"
;;

let exact_queue_ops
      ?bind_writer
      ?release_writer
      ?complete_writer
      ?quarantine_writer
      ?after_bind
      ()
  =
  let bind =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.bind_summary_exact_attempt_with_writer
           ~save_file_atomic_strict_staged)
      bind_writer
  in
  let release_before_dispatch =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.release_summary_exact_attempt_before_dispatch_with_writer
           ~save_file_atomic_strict_staged)
      release_writer
  in
  let complete =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.complete_summary_exact_attempt_with_writer
           ~save_file_atomic_strict_staged)
      complete_writer
  in
  let quarantine =
    Option.map
      (fun save_file_atomic_strict_staged ->
         Q.For_testing.quarantine_summary_exact_attempt_with_writer
           ~save_file_atomic_strict_staged)
      quarantine_writer
  in
  Worker.For_testing.make_exact_queue_ops
    ?bind
    ?release_before_dispatch
    ?complete
    ?quarantine
    ?after_bind
    ()
;;

(* [await_condition] polls every [await_condition_poll_interval_s] for at
   most [await_condition_poll_rounds] rounds: about one second per wait. *)
let await_condition_poll_interval_s = 0.01

let await_condition_poll_rounds = 100

let rec poll_condition ~clock ~remaining ~failure predicate =
  if predicate ()
  then ()
  else if remaining = 0
  then fail failure
  else (
    Eio.Time.sleep clock await_condition_poll_interval_s;
    poll_condition ~clock ~remaining:(remaining - 1) ~failure predicate)
;;

let await_condition ~clock ~failure predicate =
  poll_condition ~clock ~remaining:await_condition_poll_rounds ~failure predicate
;;

(* Through the real setting, so the wiring is covered and not just the
   trimming. *)
let with_saved_int (setting : int File_setting.t) n f =
  Masc_test_deps.with_saved_value setting.store_name (string_of_int n) f
