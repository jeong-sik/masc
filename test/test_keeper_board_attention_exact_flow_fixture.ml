open Masc

module Candidate = Keeper_board_attention_candidate

module Exact_flow = Keeper_board_attention_exact_flow
module Fixture = Exact_output_fixture

module Partition = Keeper_board_attention_partition

let with_prompt_registry f =
  Fun.protect
    ~finally:Prompt_registry.clear
    (fun () ->
      Prompt_registry.clear ();
      Prompt_defaults.init ();
      f ())
;;

let run_eio f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  f
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
;;

let with_temp_base prefix f =
  let base_path = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    Masc_test_deps.Board_attention_parent_fixture.with_source ~base_path
      (fun () -> f base_path))
;;

let prepare_exact ~net candidate =
  let keeper_name =
    "board-attention-exact-test-" ^ candidate.Candidate.candidate_id
  in
  let base_path = "/tmp/masc-board-attention-exact-flow" in
  (match Keeper_registry.get ~base_path keeper_name with
   | Some _ -> ()
   | None ->
     let meta =
       Masc_test_deps.meta_of_json_fixture
       (`Assoc
          [ "name", `String keeper_name ])
       |> Result.get_ok
     in
     ignore (Keeper_registry.register_offline ~base_path keeper_name meta));
  Exact_flow.prepare
    ~base_path
    ~net
    candidate
;;

let signal post_id : Board_dispatch.board_signal =
  let post_id = Masc_test_deps.Board_attention_parent_fixture.post_id post_id in
  { kind = Board_dispatch.Board_post_created
  ; post_id
  ; author = "external-author"
  ; title = "Board update"
  ; content = "Persisted Board evidence"
  ; hearth = Some "hearth-1"
  ; updated_at = Some 42.0
  }
;;

let candidate post_id : Candidate.candidate =
  let signal = signal post_id in
  let keeper_name = "alpha" in
  let candidate_id = Candidate.candidate_id_of_signal ~keeper_name signal in
  { candidate_id
  ; keeper_name
  ; signal
  ; audience = Board.Discoverable
  ; author = Candidate.Human_author
  ; recorded_at = 1.0
  ; keeper_context =
      `Assoc
        [ "lane_keeper_name", `String keeper_name
        ; "board_interests", `List [ `String "runtime" ]
        ]
  ; status = Candidate.Pending { last_delivery_failure = None }
  }
;;

let judgment_output ~candidate_id =
  `Assoc
    [ ( "verdicts"
      , `List
          [ `Assoc
              [ "candidate_id", `String candidate_id
              ; "decision", `String "relevant"
              ; "rationale", `String "The persisted Board evidence requires attention."
              ]
          ] )
    ]
;;

let target id base_url : Fixture.target_fixture = { id; base_url }

let publish_lane ?(requires_api_keys = []) ?(official_clients = []) ?runtime_observations fixtures =
  let snapshot =
    Fixture.resolver_snapshot
      ~requires_api_keys
      ~supports_response_format_json:true
      ~supports_structured_output:false
      ~source:"Board attention exact-flow conformance"
      fixtures
  in
  ignore
    (Fixture.publish_registry
       ?runtime_observations
       ~official_clients
       ~lane_id:Exact_flow.lane_id
       ~slot_ids:(List.map (fun (fixture : Fixture.target_fixture) -> fixture.id) fixtures)
       snapshot
      : Runtime_exact_output_registry.t)
;;

let visit_slot_id = function
  | Partition.Http_visit (provenance : Partition.exact_provenance) -> provenance.slot_id
  | Partition.Cli_visit { runtime_id; call_id = _; prompt_sha256 = _ } -> runtime_id
;;

let slot_name = function
  | Partition.Http_slot { slot_id } -> slot_id
  | Partition.Cli_slot { runtime_id } -> runtime_id
;;

(* --- cli tail ------------------------------------------------------------ *)

let contains_substring ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec at i = i + n <= h && (String.sub haystack i n = needle || at (i + 1)) in
  n = 0 || at 0
;;

let prepared_with_cli_tail ~net ~official_clients candidate =
  let server_url = "http://127.0.0.1:1" in
  publish_lane ~official_clients [ target "board-attention-primary" server_url ];
  ignore net;
  match prepare_exact ~net candidate with
  | Ok prepared -> prepared
  | Error _ -> Alcotest.fail "board attention flow did not prepare"
;;

let openai_text_response text =
  let encoded_content = Yojson.Safe.to_string (`String text) in
  Printf.sprintf
    {|{"id":"masc-conformance","model":"fixture","choices":[{"index":0,"message":{"role":"assistant","content":%s},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
    encoded_content
;;

let board_attention_run_ids () =
  Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
  |> List.filter_map (fun (run : Exact_lane_run_registry.run) ->
    if run.lane = Exact_lane_run_registry.Board_attention
    then Some run.run_id
    else None)
;;

let new_board_attention_run ~before =
  Exact_lane_run_registry.list_runs (Exact_lane_run_registry.global ())
  |> List.find_opt (fun (run : Exact_lane_run_registry.run) ->
    run.lane = Exact_lane_run_registry.Board_attention
    && not (List.mem run.run_id before))
  |> function
  | Some run -> run
  | None -> Alcotest.fail "board attention exact run was not recorded"
;;

let check_cli_run_selected ~before ~slot_id =
  match (new_board_attention_run ~before).Exact_lane_run_registry.status with
  | Exact_lane_run_registry.Completed
      { outcome = Exact_lane_run_registry.Succeeded; selected_slot; _ }
  | Exact_lane_run_registry.Completion_persistence_failed
      { intended_outcome = Exact_lane_run_registry.Succeeded; selected_slot; _ } ->
    Alcotest.(check (option string))
      "the exact run names the CLI slot that answered"
      (Some slot_id)
      selected_slot
  | Exact_lane_run_registry.Running
  | Exact_lane_run_registry.Completed _
  | Exact_lane_run_registry.Completion_persistence_failed _ ->
    Alcotest.fail "the mixed exact run did not close as a CLI success"
;;

let cli_success_runner candidate calls =
  fun ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ ->
    incr calls;
    Ok
      (Yojson.Safe.to_string
         (judgment_output ~candidate_id:candidate.Candidate.candidate_id))
;;

let board_policy_marker = "managed-board-policy-fixture"

(* The HTTP slot of [prepared_with_cli_tail] is a closed port, so the walk
   leaves it and calls the CLI slots after it, the path production takes when
   a quota pool is spent. Callbacks accept every bind and move. *)
let execute_with_tail ~clock ~runner prepared =
  Exact_flow.execute
    ~cli_runner:runner
    ~clock
    ~callback_error_to_string:Fun.id
    ~before_visit:(fun _ -> Ok ())
    ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
    prepared
;;
