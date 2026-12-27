open Test_keeper_turn_driver_failover_fixture

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order

module Keeper_turn_driver = Masc.Keeper_turn_driver

(* A lane that holds two image-capable candidates, with the vision reader
   of [runtime.media] outside it. *)
let runtime_toml_media_lane_with_two_vision_candidates =
  {|
[runtime]
default = "main"

[runtime.media]
vision_reader = { service = "outsidevision", model = "vision_model" }

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[providers.lanevision]
display-name = "Lane Vision Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1

[providers.backupvision]
display-name = "Backup Vision Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:4"
max-concurrent = 1

[providers.outsidevision]
display-name = "Outside Vision Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "primary", model = "text_model" }]

[runtime.orders.resilient]
steps = [
  { service = "primary", model = "text_model" },
  { service = "lanevision", model = "vision_model" },
  { service = "backupvision", model = "vision_model" },
]

[runtime.services.primary.models.text_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.lanevision.models.vision_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.lanevision.models.vision_model.capabilities]
supports-image-input = true

[runtime.services.backupvision.models.vision_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.backupvision.models.vision_model.capabilities]
supports-image-input = true

[runtime.services.outsidevision.models.vision_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.outsidevision.models.vision_model.capabilities]
supports-image-input = true
|}

let test_lane_media_reroute_prefers_lane_candidate () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    match Runtime.resolve_assignment "resilient" with
    | `Missing ->
      Alcotest.fail "expected resilient assignment to resolve to a lane"
    | `Lane lane ->
      let first_candidate_id, remaining_candidate_ids =
        match Runtime_lane.ordered_candidates lane with
        | first :: rest -> first, rest
        | [] -> Alcotest.fail "expected non-empty lane candidates"
      in
      let first_candidate =
        match Runtime.get_runtime_by_id first_candidate_id with
        | Some runtime -> runtime
        | None -> Alcotest.fail "missing first candidate"
      in
      let remaining_runtimes =
        List.map
          (fun runtime_id ->
             match Runtime.get_runtime_by_id runtime_id with
             | Some runtime -> runtime
             | None -> Alcotest.failf "missing lane candidate %s" runtime_id)
          remaining_candidate_ids
      in
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      match
        Keeper_turn_driver.For_testing.lane_modality_reroute_decision
          ~checkpoint_messages:[]
          ~initial_messages:[]
          ~goal_blocks:[ image_block ]
          ~first_candidate
          ~candidates:
            (Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
               ~now:(Unix.gettimeofday ())
               ~first_candidate
               ~remaining_runtimes)
      with
      | Runtime_agent.Reroute { target; _ } ->
        Alcotest.(check string)
          "the reroute picks the lane's capable candidate"
          "lanevision.vision_model"
          target.Runtime_instance.id
      | Runtime_agent.No_reroute_needed ->
        Alcotest.fail "text-only first candidate should require image reroute"
      | Runtime_agent.No_capable_runtime _ ->
        Alcotest.fail "lane second candidate should be image-capable")

(* An image turn reroutes over its lane only. A lane with no candidate that
   takes the image gets [No_capable_runtime] and walks its own runtime, even
   though [runtime.media] names an image-capable model. *)
let test_lane_media_reroute_stays_in_lane () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id =
      match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" id
    in
    let ids = List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id) in
    let head = runtime "primary.text_model" in
    let image_block =
      Agent_core.Types.Image
        { media_type = "image/png"
        ; source = (stored_source ~media_type:"image/png" "image")
        }
    in
    let candidates remaining_runtimes =
      Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
        ~now:(Unix.gettimeofday ())
        ~first_candidate:head
        ~remaining_runtimes
    in
    Alcotest.(check (list string))
      "the reroute set is the lane"
      [ "primary.text_model"; "lanevision.vision_model" ]
      (ids (candidates [ runtime "lanevision.vision_model" ]));
    let text_only_lane = candidates [] in
    Alcotest.(check (list string))
      "a text-only lane's reroute set holds only its own runtime"
      [ "primary.text_model" ]
      (ids text_only_lane);
    (match
       Keeper_turn_driver.For_testing.lane_modality_reroute_decision
         ~checkpoint_messages:[]
         ~initial_messages:[]
         ~goal_blocks:[ image_block ]
         ~first_candidate:head
         ~candidates:text_only_lane
     with
     | Runtime_agent.No_capable_runtime _ -> ()
     | Runtime_agent.Reroute { target; _ } ->
       Alcotest.failf "an image turn left its lane for %s" target.Runtime_instance.id
     | Runtime_agent.No_reroute_needed ->
       Alcotest.fail "a text-only head must not claim the image");
    Alcotest.(check (list string))
      "the turn walks its own runtime and nothing outside the lane"
      [ "primary.text_model" ]
      (ids
         (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
            ~media_walk:
              (Runtime_agent.media_walk ~candidates:text_only_lane [ image_block ])
            ~lane:[ head ])))

(* A lane candidate whose account answered a hard quota rejection with no
   stated reset rests until the fallback cap. Until then the reroute picks the
   live candidate, the image walk leaves the resting one out, and the turn
   reaches it only in the degrade tail; after the cap it is back in the image
   walk. A text turn keeps its lane order. *)
let test_lane_media_reroute_walks_past_exhausted_candidate () =
  with_runtime_config runtime_toml_media_lane_with_two_vision_candidates (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let runtime id =
        match Runtime.get_runtime_by_id id with
        | Some runtime -> runtime
        | None -> Alcotest.failf "missing runtime %s" id
      in
      let ids = List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id) in
      let head = runtime "primary.text_model" in
      let lanevision = runtime "lanevision.vision_model" in
      let backupvision = runtime "backupvision.vision_model" in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime lanevision);
      let now = Unix.gettimeofday () in
      let candidates_at now =
        Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
          ~now
          ~first_candidate:head
          ~remaining_runtimes:[ lanevision; backupvision ]
      in
      let candidates = candidates_at now in
      Alcotest.(check (list string))
        "the resting lane candidate is left out until the cap"
        [ "primary.text_model"; "backupvision.vision_model" ]
        (ids candidates);
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      (match
         Keeper_turn_driver.For_testing.lane_modality_reroute_decision
           ~checkpoint_messages:[]
           ~initial_messages:[]
           ~goal_blocks:[ image_block ]
           ~first_candidate:head
           ~candidates
       with
       | Runtime_agent.Reroute { target; _ } ->
         Alcotest.(check string)
           "the reroute picks the live candidate"
           "backupvision.vision_model"
           target.Runtime_instance.id
       | Runtime_agent.No_reroute_needed ->
         Alcotest.fail "a text-only head must reroute an image turn"
       | Runtime_agent.No_capable_runtime _ ->
         Alcotest.fail "two image-capable candidates are in the lane");
      let media_walk = Runtime_agent.media_walk ~candidates [ image_block ] in
      Alcotest.(check (list string))
        "the image walk holds only the live image-capable candidate"
        [ "backupvision.vision_model" ]
        (ids media_walk);
      (* The text-only head is still walked after the image candidates, where
         per-attempt projection turns the image into a reading, so a turn whose
         media candidates all answer 402 degrades instead of ending in an
         error. The resting candidate keeps its lane place in that tail. *)
      Alcotest.(check (list string))
        "the turn walks the live candidate, degrades on the head, then reaches the resting one"
        [ "backupvision.vision_model"
        ; "primary.text_model"
        ; "lanevision.vision_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk
              ~lane:[ head; lanevision; backupvision ]));
      let after_the_cap =
        now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () +. 1.0
      in
      Alcotest.(check (list string))
        "after the cap the image walk holds both candidates in lane order"
        [ "lanevision.vision_model"; "backupvision.vision_model" ]
        (ids
           (Runtime_agent.media_walk ~candidates:(candidates_at after_the_cap)
              [ image_block ]));
      (* The degrade tail keeps the lane's declared order. Stand-ins: the
         function orders by identity, so any three runtimes show it. *)
      Alcotest.(check (list string))
        "text candidates after the image walk keep the declared order"
        [ "lanevision.vision_model"
        ; "primary.text_model"
        ; "backupvision.vision_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk:[ lanevision ]
              ~lane:[ head; lanevision; backupvision ]));
      Alcotest.(check (list string))
        "a text turn keeps the lane order"
        [ "primary.text_model"
        ; "lanevision.vision_model"
        ; "backupvision.vision_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk:
                (Runtime_agent.media_walk ~candidates
                   [ Agent_core.Types.Text "hello" ])
              ~lane:[ head; lanevision; backupvision ]))))

(* An assigned runtime that takes the image itself never reroutes -- the
   decision reads capability, not the account -- so the exhausted head is still
   the head after the decision. The turn must start from the walk anyway, or
   every image turn calls the dead account first while a live lane candidate
   sits behind it. The head's quota observation states no reset, so it rests
   until the fallback cap: the walk leaves it out, and the turn reaches it at
   its lane place after the live candidate. *)
let test_media_turn_starts_from_the_live_walk_head () =
  with_runtime_config runtime_toml_media_lane_with_two_vision_candidates (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let runtime id =
        match Runtime.get_runtime_by_id id with
        | Some runtime -> runtime
        | None -> Alcotest.failf "missing runtime %s" id
      in
      let ids = List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id) in
      let assigned = runtime "lanevision.vision_model" in
      let text_only = runtime "primary.text_model" in
      let backupvision = runtime "backupvision.vision_model" in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime assigned);
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      let candidates =
        Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
          ~now:(Unix.gettimeofday ())
          ~first_candidate:assigned
          ~remaining_runtimes:[ text_only; backupvision ]
      in
      (match
         Keeper_turn_driver.For_testing.lane_modality_reroute_decision
           ~checkpoint_messages:[]
           ~initial_messages:[]
           ~goal_blocks:[ image_block ]
           ~first_candidate:assigned
           ~candidates
       with
       | Runtime_agent.No_reroute_needed -> ()
       | Runtime_agent.Reroute { target; _ } ->
         Alcotest.failf
           "an image-capable head must not reroute, got %s"
           target.Runtime_instance.id
       | Runtime_agent.No_capable_runtime _ ->
         Alcotest.fail "the assigned runtime takes the image");
      let media_walk = Runtime_agent.media_walk ~candidates [ image_block ] in
      Alcotest.(check (list string))
        "the walk leaves the resting head out and leads with the live candidate"
        [ "backupvision.vision_model" ]
        (ids media_walk);
      Alcotest.(check (list string))
        "the turn starts from the live candidate, not the exhausted head"
        [ "backupvision.vision_model"
        ; "lanevision.vision_model"
        ; "primary.text_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk
              ~lane:[ assigned; text_only; backupvision ]))))

(* A text-only lane head and one image-capable candidate whose path rests: the
   lane shape that sent every image turn to a weekly-limited account and back
   to the head (2026-10-20). Every rest ends at a known time -- a rate limit
   with or without a stated wait, a quota window with a stated reset, a quota
   observation at the fallback cap -- and keeps the candidate out of the
   reroute until then, so the turn degrades on the serving head and reaches
   the resting one only after it; at the release the candidate leads image
   turns again. *)
let test_image_turn_degrades_while_its_capable_candidate_rests () =
  let stated_sec = 3600.0 in
  let rests =
    [ ( "stated rate limit"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_candidate_backpressure.note_rate_limit
            ~candidate:runtime.candidate_backpressure
            ~retry_after:(Some stated_sec))
      , stated_sec )
    ; ( "unstated rate limit"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_candidate_backpressure.note_rate_limit
            ~candidate:runtime.candidate_backpressure
            ~retry_after:None)
      , Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec )
    ; ( "dated quota window"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
            ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
            ~resets_at:(Unix.gettimeofday () +. stated_sec))
      , stated_sec )
    ; ( "quota observation"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
            ~scope:(Runtime_instance.quota_scope_of_runtime runtime))
      , Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () )
    ]
  in
  List.iter
    (fun (store, rest, release_after) ->
       with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
         Runtime_quota_window.reset_for_testing ();
         Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
           let runtime id =
             match Runtime.get_runtime_by_id id with
             | Some runtime -> runtime
             | None -> Alcotest.failf "missing runtime %s" id
           in
           let ids =
             List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id)
           in
           rest (runtime "lanevision.vision_model");
           let image_block =
             Agent_core.Types.Image
               { media_type = "image/png"
               ; source = (stored_source ~media_type:"image/png" "image")
               }
           in
           let walk = Keeper_walk_owner.Fresh_walk_by test_recorder in
           (* The lane as [run_agent_turn] holds it: the fresh walk's order. *)
           let lane_at now =
             match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now ~walk "resilient" with
             | Ok { Keeper_walk_order.order; _ } -> List.map runtime order
             | Error _ -> Alcotest.fail "expected the resilient lane"
           in
           let turn_at now =
             match lane_at now with
             | [] -> Alcotest.fail "expected a non-empty lane"
             | first_candidate :: remaining_runtimes ->
               let candidates =
                 Keeper_turn_driver.For_testing.modality_reroute_candidates
                   ~walk
                   ~now
                   ~first_candidate
                   ~remaining_runtimes
               in
               let decision =
                 Keeper_turn_driver.For_testing.lane_modality_reroute_decision
                   ~checkpoint_messages:[]
                   ~initial_messages:[]
                   ~goal_blocks:[ image_block ]
                   ~first_candidate
                   ~candidates
               in
               let attempts =
                 Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
                   ~media_walk:(Runtime_agent.media_walk ~candidates [ image_block ])
                   ~lane:(first_candidate :: remaining_runtimes)
               in
               decision, ids attempts
           in
           let candidate_leads now what =
             match turn_at now with
             | Runtime_agent.Reroute { target; _ }, attempts ->
               Alcotest.(check string)
                 (store ^ ": " ^ what ^ ", the candidate takes the image")
                 "lanevision.vision_model"
                 target.Runtime_instance.id;
               Alcotest.(check (list string))
                 (store ^ ": " ^ what ^ ", the candidate leads the turn")
                 [ "lanevision.vision_model"; "primary.text_model" ]
                 attempts
             | (Runtime_agent.No_capable_runtime _ | Runtime_agent.No_reroute_needed), _ ->
               Alcotest.failf "%s: %s, the candidate must lead the image turn" store what
           in
           let now = Unix.gettimeofday () in
           (match turn_at now with
            | Runtime_agent.No_capable_runtime { required }, attempts ->
              Alcotest.(check (list string))
                (store ^ ": the turn degrades for the image")
                [ "image" ]
                (List.map Runtime_agent.required_modality_to_string required);
              Alcotest.(check (list string))
                (store ^ ": the serving head runs first, the resting candidate after it")
                [ "primary.text_model"; "lanevision.vision_model" ]
                attempts
            | Runtime_agent.Reroute { target; _ }, _ ->
              Alcotest.failf
                "%s: the image turn rerouted to %s while it rests"
                store
                target.Runtime_instance.id
            | Runtime_agent.No_reroute_needed, _ ->
              Alcotest.failf "%s: a text-only head must not claim the image" store);
           candidate_leads (now +. release_after +. 1.0) "after its release")))
    rests

let test_run_named_reroutes_an_image_to_the_recorders_marked_candidate () =
  with_runtime_config runtime_toml_media_lane_with_two_vision_candidates (fun () ->
    let marked = Option.get (Runtime.get_runtime_by_id "lanevision.vision_model") in
    Runtime_candidate_backpressure.note_failed_attempt
      ~candidate:marked.Runtime_instance.candidate_backpressure
      ~failure:Runtime_candidate_backpressure.Provider_timeout
      ~recorded_by:keeper_a;
    let goal_blocks =
      [ Agent_core.Types.Text "describe the image"
      ; Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      ]
    in
    Alcotest.(check string) "keeper-a's image turn starts on the vision candidate it saw fail"
      "lanevision.vision_model"
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_a) ~goal_blocks "resilient");
    Alcotest.(check string) "keeper-b's image turn starts on the other vision candidate"
      "backupvision.vision_model"
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_b) ~goal_blocks "resilient"))
;;

let suites =
  [ ( "image turns"
    , [ Alcotest.test_case
            "lane media reroute prefers a lane candidate"
            `Quick
            test_lane_media_reroute_prefers_lane_candidate
      ; Alcotest.test_case
            "lane media reroute stays in the lane"
            `Quick
            test_lane_media_reroute_stays_in_lane
      ; Alcotest.test_case
            "lane media reroute walks past an exhausted candidate"
            `Quick
            test_lane_media_reroute_walks_past_exhausted_candidate
      ; Alcotest.test_case
            "a media turn starts from the live walk head"
            `Quick
            test_media_turn_starts_from_the_live_walk_head
      ; Alcotest.test_case
            "an image turn degrades while its capable candidate rests"
            `Quick
            test_image_turn_degrades_while_its_capable_candidate_rests
      ; Alcotest.test_case
            "run_named reroutes an image to the recorder's marked candidate"
            `Quick
            test_run_named_reroutes_an_image_to_the_recorders_marked_candidate
      ] )
  ]
