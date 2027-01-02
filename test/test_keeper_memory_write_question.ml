(* The actual writer, search tool, FTS index and Exact HTTP transport. The
   loopback provider supplies decisions, never replacement memory text. *)
open Alcotest
open Masc
open Test_keeper_memory_write_fixture
module F = Exact_output_fixture
module Fact = Keeper_memory_os_types
module Json = Yojson.Safe.Util
module Rbac = Masc_test_rbac_fixture
module Registry = Runtime_exact_output_registry
module Request = Keeper_memory_search_request

let () = Mirage_crypto_rng_unix.use_default ()
let keeper = "archivist"

let order ~two_models endpoint =
  Printf.sprintf
    {|[runtime]
default = "main"
[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "%s"
max-concurrent = 1
connect-timeout-s = 60.0
exact-body-timeout-s = 60.0
[providers.openrouter.credentials]
type = "env"
key = "OPENROUTER_API_KEY"
[runtime.services.openrouter.models."z-ai/glm-5.3-flash"]
tools-support = true
max-context = 128000
[runtime.services.openrouter.models."deepseek/deepseek-v4-flash"]
tools-support = true
max-context = 128000
[runtime.orders.main]
steps = [{ service = "openrouter", model = "z-ai/glm-5.3-flash" }%s]
|}
    endpoint
    (if two_models then {|, { service = "openrouter", model = "deepseek/deepseek-v4-flash" }|}
     else "")
;;

let with_reader ?(two_models = false)
      ?(respond = fun reply i body -> `OK, F.openai_response (reply i body)) f =
  with_temp_dir @@ fun root ->
  let base_path = Unix.realpath root in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Masc_test_deps.with_process_env "OPENROUTER_API_KEY" (Some "synthetic-loopback") @@ fun () ->
  let old = Runtime_config_commit.For_testing.snapshot () in
  let startup = Runtime_startup_state.get () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.clear_fs ();
    ignore (Registry.unpublish ());
    Runtime_config_commit.For_testing.restore old;
    Runtime_startup_state.set startup;
    Llm_provider.Catalog_snapshot.publish catalog)
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Rbac.with_fixture ~base_path ~operator_keepers:[keeper] @@ fun fx ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  let config = Workspace.default_config base_path in
  Masc_test_deps.ensure_memory_writer ~sw ~config keeper;
  let writers = Option.get (Keeper_memory_writers.find ~base_path) in
  let remember ?(basis = Fact.Observed Fact.Transcript) claim =
    match Librarian_writers.write writers keeper ~by:Librarian_effects.Keeper ~trace:"memory-test"
            (Remember { claim; category = Fact.Preference; basis }) with
    | Written _ -> ()
    | Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _
    | Recovery_required _ | Unavailable _ -> fail "the writer refused the fixture"
  in
  let serve reply =
    Llm_provider.Catalog_snapshot.reset ();
    let prompts = Masc_test_deps.source_path "config/prompts" in
    Prompt_registry.set_markdown_dir prompts;
    Prompt_registry.load_prompts_from_directory prompts;
    let server = F.start_server ~sw ~net ~clock (F.Reply_with (respond reply)) in
    let config_path = Filename.concat root "runtime.toml" in
    Fs_compat.save_file config_path (order ~two_models server.base_url);
    (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
    Server_runtime_bootstrap.publish_exact_output_registry ();
    server
  in
  let search ?(name = keeper) args =
    Keeper_tool_memory_runtime.keeper_memory_search_with_outcome
      ~config ~meta:(make_meta name) ~ctx_work:(empty_ctx ()) ~args ()
  in
  let events () =
    let keepers_dir = (Keeper_memory_writers.binding ~base_path).keepers_dir in
    events_for ~keepers_dir ~keeper_id:keeper
  in
  f ~fx ~remember ~serve ~search ~events
;;

let input body =
  let message =
    Yojson.Safe.from_string body |> Json.member "messages" |> Json.to_list
    |> List.find (fun m -> Json.member "role" m = `String "user")
  in
  let text = match Json.member "content" message with
    | `String text -> text
    | `List blocks -> List.map (string_field "text") blocks |> String.concat ""
    | _ -> fail "missing Exact input"
  in
  List.hd (String.split_on_char '\n' text) |> Yojson.Safe.from_string
;;

let sources body =
  input body |> Json.member "memories" |> Json.to_assoc
  |> List.map (fun (n, row) -> Json.to_string row, int_of_string n)
;;

let plan phrases = `Assoc (List.map (fun (key, value) -> key, `String value) phrases)
let answers groups =
  let group (stance, ids) =
    `Assoc [ "answer", `String stance; "sources", `List (List.map (fun i -> `Int i) ids) ]
  in
  `Assoc ["answers", `List (List.map group groups)]
;;

let raw (out : Keeper_tool_execution.t) = Yojson.Safe.from_string out.raw_output
let success out =
  if Option.is_some (failure_class_of out) then fail out.raw_output;
  raw out
;;
let refused class_ kind out =
  check_failure_class "typed refusal" class_ out;
  let response = raw out in
  check string "reason" kind (string_field "error_kind" response);
  List.iter (fun key ->
    check bool "neither results nor absence" true (Json.member key response = `Null))
    [ "matches"; "no_match"; "retrieval_id"; "judgment" ]
;;
let question ?(extra = []) query text =
  `Assoc (("query", `String query) :: ("question", `String text) :: extra)
;;

let citations judgment = json_field "citations" judgment |> Json.to_list

let only_citation judgment =
  match citations judgment with [row] -> row | _ -> fail "expected one citation"
;;

let alternate_only () =
  with_reader @@ fun ~fx ~remember ~serve ~search ~events ->
  let query = "야간 주차" and ask = "해가 진 뒤 차를 어디 두면 됩니까?" in
  let target = "일몰 이후 차량은 지하 3층에 세운다." in
  let decoy = "야간 주차 안내판 디자인 시안" in
  remember target;
  remember decoy;
  remember ~basis:(personal_memory_fixture_basis ()) "야간 주차 차량 개인 배정 77번";
  let server = serve (fun i body ->
    match i with
    | 0 ->
      check (list string) "first read sees the decoy alone" [decoy] (List.map fst (sources body));
      answers []
    | 1 ->
      (* The writer handles a request without changing a single claim.
         A long question must survive such a new observation interval. *)
      let writers = Option.get (Keeper_memory_writers.find ~base_path:fx.base_path) in
      (match Librarian_writers.write writers keeper ~by:Librarian_effects.Keeper ~trace:"check"
               (Retract { id = Fact.memory_id_of_claim "not stored"; reason = "already gone" }) with
       | Already_absent -> ()
       | Written _ | Already_done | Already_held | Refused _ | Not_a_snapshot _
       | Recovery_required _ | Unavailable _ -> fail "expected an unchanged snapshot");
      plan ["subject","차량"; "event","일몰"; "alternative",query]
    | 2 -> answers ["value", [List.assoc target (sources body)]]
    | _ -> fail "unexpected dispatch") in
  let before = search (`Assoc [ "query", `String query ]) |> success in
  check (list string) "only the decoy is a literal hit" [decoy] (match_texts before);
  check int "lookup is local" 0 (F.post_count server);
  let args = question ~extra:["limit", `Int 2] query ask in
  let result = search args |> success in
  let judgments = json_field "judgment" result in
  check string "verdict" "supported" (string_field "verdict" judgments);
  check int "anchor, question and two more searches" 4 (int_field "search_count" judgments);
  check int "a record seen twice counts once" 2 (int_field "considered_count" judgments);
  let found = only_citation judgments in
  check string "only the planner found this claim" "expansion" (string_field "via" found);
  check bool "no combined rank across planned searches" true (Json.member "rank" found = `Null);
  check (list string) "stored evidence" [target] (match_texts result);
  (match F.request_bodies server with
   | [initial; planner; second] ->
     check string "original question" ask (string_field "question" (input initial));
     check string "original anchor" query (string_field "query" (input planner));
     check string "search intent" ask (string_field "question" (input planner));
     check bool "the planner gets no memories" true (Json.member "memories" (input planner) = `Null);
     check string "unchanged question" ask (string_field "question" (input second));
     check (list string) "one of each ordinary claim, no personal claim"
       (List.sort String.compare [target; decoy])
       (sources second |> List.map fst |> List.sort String.compare)
   | _ -> fail "expected abstention, planning and a new judgment");
  let recorded = string_field "retrieval_id" result in
  let matching (event : Events.event) =
    Option.exists (fun (v : Events.observed_version) -> String.equal v.retrieval_id recorded)
      event.observed_version
  in
  match List.filter matching (events ()), Request.captured ~input:args ~payload:result with
  | [{ memory_id; observed_version = Some v; _ }], Some capture ->
    check string "the sidecar records the selected row only" (Fact.memory_id_of_claim target) memory_id;
    check bool "turn capture proves the same version" true
      (Request.ordinary_event capture ~retrieval_id:recorded ~memory_id ~fact_version:v.fact_version
       = Some (Events.Retrieved {query}));
    check bool "a different question cannot claim this receipt" true
      (Option.is_none (Request.captured ~input:(question query "다른 질문") ~payload:result))
  | _ -> fail "the selected evidence lost its receipt"
;;

let ask = question "permit" "Is the permit valid today?"
let no_hit = question "clearance" "May visitors enter?"

let direct_evidence () =
  with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events:_ ->
  let anchor = "Badge policy under discussion." in
  let answer = "Visitors must leave before sunset." in
  List.iter (fun text -> remember text) [anchor; answer; "The shop sells coffee."];
  let server = serve (fun i body ->
    match i with
    | 0 ->
      let seen = sources body in
      check (list string) "the anchor and the unmodified question have independent pages"
        (List.sort String.compare [anchor; answer]) (List.map fst seen |> List.sort String.compare);
      answers ["value", [List.assoc answer seen]]
    | 1 -> answers []
    | 2 -> plan ["subject","policy"; "event","badge"; "alternative","policy"]
    | _ -> fail "the material for a second judgment did not change") in
  let reply = search (question "badge" "When must visitors leave?") |> success in
  check (list string) "question-only hit retained" [answer] (match_texts reply);
  let citation = only_citation (json_field "judgment" reply) in
  check string "the question reached it without a model rewrite" "question" (string_field "via" citation);
  check int "rank within the question alone" 1 (int_field "rank" citation);
  check int "a decisive read needs no expansion" 1 (F.post_count server);
  let open_question = search (question "Badge" "badge") |> success |> json_field "judgment" in
  check string "no new matches, still indeterminate" "insufficient" (string_field "verdict" open_question);
  check int "one unique initial and one additional expression" 2 (int_field "search_count" open_question);
  check int "no repeat of an identical read" 3 (F.post_count server)
;;

let transport_refusals () =
  let respond _ i _ =
    match i with
    | 0 | 1 | 2 ->
      `Request_entity_too_large,
      {|{"error":{"message":"payload too large","type":"invalid_request_error"}}|}
    | 3 -> `Bad_request, {|{"error":{"message":"bad request","type":"invalid_request_error"}}|}
    | _ -> fail "unexpected retry"
  in
  with_reader ~two_models:true ~respond @@ fun ~fx:_ ~remember ~serve ~search ~events ->
  let server = serve (fun _ _ -> fail "no usable answer") in
  let unstarted = search ask in
  refused Tool_result.Dependency_unavailable "memory_question_writer_unconfirmed" unstarted;
  check string "an unverified store cannot claim emptiness" "not_started"
    (string_field "state" (json_field "memory_writer" (raw unstarted)));
  remember ~basis:(personal_memory_fixture_basis ()) "Private permit assignment";
  let empty = search ask |> success |> json_field "judgment" in
  check string "the empty store" "no_candidates" (string_field "verdict" empty);
  check int "no plan for the empty store" 0 (F.post_count server);
  remember "The permit is valid today.";
  refused Tool_result.Dependency_unavailable "memory_question_too_large" (search ask);
  refused Tool_result.Dependency_unavailable "memory_question_judgment_failed" (search ask);
  check int "both slots had their say on each request" 4 (F.post_count server);
  check bool "neither failure records evidence" true (List.is_empty (events ()))
;;

let strict_answers () =
  with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events ->
  let issued = "The permit is valid today." and revoked = "The permit is invalid today." in
  let duplicate_view = "The office confirms today's permit is valid." in
  List.iter (fun claim -> remember claim) [issued; revoked; duplicate_view];
  let answer = ref (answers []) in
  let expansion = ref (plan []) in
  let server = serve (fun _ body ->
    match Json.member "memories" (input body) with
    | `Null -> !expansion
    | _ -> !answer) in
  let first = search ask |> success in
  check string "abstention" "insufficient" (string_field "verdict" (json_field "judgment" first));
  check bool "abstention proves no absence" true (Json.member "no_match" first = `Null);
  check int "all evidence already reviewed" 1 (F.post_count server);
  let none = search no_hit |> success in
  check string "nothing for a reader to judge" "no_candidates"
    (string_field "verdict" (json_field "judgment" none));
  check int "no judgment on empty input" 2 (F.post_count server);
  List.iter (fun bad ->
    answer := bad;
    refused Tool_result.Dependency_unavailable "memory_question_judgment_failed" (search ask))
    [ answers ["yes", [4]]; answers ["no", []]; answers ["value", [0]]
    ; answers ["yes", [1; 2]; "no", [1]]; answers ["yes", [1; 1]]
    ; answers ["yes", [1]; "yes", [2]]; answers ["no", [1]; "no", [2]]
    ; answers ["value", [2]; "no", [1]]; answers ["yes", [1]; "value", [2]]
    ; answers ["yes", [1]; "no", []]; answers ["other", [2]]
    ; answers ["value", [1]; "value", [2]; "value", [3]]
    ; `Assoc ["answers", `List []; "text", `String "invented"]
    ; `Assoc ["answers", `List [`Assoc [
        "answer", `String "yes"; "sources", `List [`Int 1]; "text", `String "invented"]]] ];
  let many = List.init Workspace_memory_terms.max_words (fun _ -> "word") in
  List.iter (fun bad ->
    expansion := bad;
    refused Tool_result.Dependency_unavailable "memory_question_expansion_failed" (search no_hit))
    [ plan ["invented","words"]; plan ["event"," "]; plan ["subject","x\000y"]
    ; plan ["subject","one"; "event",String.concat " " many]
    ; plan ["subject",String.make Workspace_memory_terms.max_query_bytes 'a'; "alternative","b"] ];
  check bool "no events for invalid or absent evidence" true (List.is_empty (events ()));
  expansion := plan [];
  let rows = sources (List.hd (F.request_bodies server)) in
  let number text = List.assoc text rows in
  answer := answers ["yes", [number issued; number duplicate_view]; "no", [number revoked]];
  let limited n = search (question ~extra:["limit", `Int n] "permit" "Is the permit valid today?") in
  let sent = F.post_count server in
  refused Tool_result.Policy_rejection "invalid_memory_search_arguments" (limited 1);
  check int "a one-sided conflict is refused before dispatch" sent (F.post_count server);
  let conflict = limited 2 |> success in
  check string "minimum page preserves the conflict" "conflicting"
    (string_field "verdict" (json_field "judgment" conflict));
  check (list string) "both sides survive the cut" [issued; revoked] (match_texts conflict);
  check bool "another citation was omitted" true (json_field "truncated" conflict = `Bool true);
  let full = limited 3 |> success in
  check (list string) "a third citation stays with its own side" [issued; revoked; duplicate_view]
    (match_texts full);
  check (list string) "source grouping reaches the caller" ["a"; "b"; "a"]
    (citations (json_field "judgment" full) |> List.map (string_field "side"));
  answer := answers ["no", [number revoked]];
  let refuted = search ask |> success in
  check string "counterevidence" "refuted" (string_field "verdict" (json_field "judgment" refuted));
  check (list string) "no substituted source" [revoked] (match_texts refuted);
  answer := answers ["no", [number revoked]; "yes", [number issued]];
  let reverse = search ask |> success in
  check (list string) "the second side can affirm" [revoked; issued] (match_texts reverse);
  answer := answers ["value", [number issued]; "value", [number revoked]];
  let statuses = search (question "permit" "What is today's permit status?") |> success in
  check string "incompatible values in an open question" "conflicting"
    (string_field "verdict" (json_field "judgment" statuses))
;;

let changed ~during_plan =
  with_reader @@ fun ~fx ~remember ~serve ~search ~events ->
  remember "The permit is valid today.";
  let server = serve (fun i _ ->
    match i with
    | 0 when during_plan -> Rbac.stop_log fx; plan ["subject","permit"]
    | 0 -> remember "The permit was revoked."; answers ["yes", [1]]
    | _ -> fail "unexpected dispatch") in
  if during_plan then (
    refused Tool_result.Policy_rejection "memory_question_access_denied" (search no_hit);
    check int "a revoked account receives no candidates" 1 (F.post_count server))
  else
    refused Tool_result.Dependency_unavailable "memory_question_snapshot_unconfirmed" (search ask);
  check bool "no stale receipt" true (List.is_empty (events ()))
;;

let original_page () =
  with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events:_ ->
  for i = 1 to Request.max_results + 1 do
    remember (Printf.sprintf "Permit number %d" i)
  done;
  let original =
    search (`Assoc ["query", `String "permit"; "limit", `Int Request.max_results])
    |> success |> match_texts
  in
  let last = List.hd (List.rev original) in
  let _server = serve (fun i body ->
    match i with
    | 0 ->
      let offered = sources body in
      check (list string) "the entire original page participates"
        (List.sort String.compare original) (List.map fst offered |> List.sort String.compare);
      answers ["yes", [List.assoc last offered]]
    | _ -> fail "unexpected dispatch") in
  let answer = search ask |> success in
  let judged = json_field "judgment" answer in
  check (list string) "reader can advance the last match" [last] (match_texts answer);
  let citation = only_citation judged in
  check string "original search has priority" "query" (string_field "via" citation);
  check int "original rank survives reranking" Request.max_results (int_field "rank" citation);
  check bool "unconsidered matches remain" true (json_field "more_hits" judged = `Bool true)
;;

let unconfirmed_snapshot () =
  with_reader @@ fun ~fx ~remember ~serve ~search ~events ->
  remember "The permit is valid today.";
  let server = serve (fun _ _ -> fail "no request expected") in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path:fx.base_path).keepers_dir in
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper in
  replace_current_facts ~keepers_dir ~keeper_id:keeper [fact "A stray permit"];
  let mismatch = search ask in
  refused Tool_result.Dependency_unavailable "memory_question_writer_unconfirmed" mismatch;
  check string "writer and disk disagree" "snapshot_mismatch"
    (string_field "state" (json_field "memory_writer" (raw mismatch)));
  Fs_compat.save_file path "{";
  let broken = search ask in
  refused Tool_result.Dependency_unavailable "memory_question_snapshot_invalid" broken;
  check bool "refused before model effects" true
    (broken.failure_effect_disposition = Tool_result.Proven_pre_effect);
  check int "no provider for unverifiable data" 0 (F.post_count server);
  check bool "no spurious retrieval" true (List.is_empty (events ()))
;;

let final_writer_check () =
  with_reader @@ fun ~fx ~remember ~serve ~search:_ ~events ->
  let config = Workspace.default_config fx.base_path in
  let late_write text expected =
    let out =
      Keeper_tool_memory_runtime.For_testing.search
        ~after_question:(fun () -> remember text)
        ~config ~meta:(make_meta keeper) ~ctx_work:(empty_ctx ()) ~args:ask
    in
    refused Tool_result.Dependency_unavailable "memory_question_writer_unconfirmed" out;
    check bool "keep the actual dispatch status" true (out.failure_effect_disposition = expected)
  in
  remember ~basis:(personal_memory_fixture_basis ()) "An assigned permit";
  let server = serve (fun _ _ -> answers ["yes", [1]]) in
  late_write "The permit is valid." Tool_result.Proven_pre_effect;
  check int "no ordinary records to send" 0 (F.post_count server);
  late_write "The permit was revoked." Tool_result.Effect_outcome_unknown;
  check int "a judgment was requested" 1 (F.post_count server);
  check bool "neither answer was published" true (List.is_empty (events ()))
;;

let order_withdrawn () =
  with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events ->
  remember "The permit is valid today.";
  let server = serve (fun _ _ ->
    (match Registry.unpublish () with
     | Ok () -> ()
     | Error error -> fail (Registry.publication_error_to_string error));
    plan ["subject","permit"]) in
  let response = search no_hit in
  refused Tool_result.Dependency_unavailable "memory_question_order_unavailable" response;
  check bool "planning was sent" true
    (response.failure_effect_disposition = Tool_result.Effect_outcome_unknown);
  check int "no evidence dispatched using an old order" 1 (F.post_count server);
  check bool "no old answer" true (List.is_empty (events ()))
;;

let cancellation () =
  with_reader @@ fun ~fx:_ ~remember ~serve ~search ~events ->
  remember "The permit is valid today.";
  let asked, send = Eio.Promise.create () in
  let _server = serve (fun i _ ->
    match i with
    | 0 -> Eio.Promise.resolve send (); Eio.Fiber.await_cancel ()
    | _ -> fail "unexpected dispatch") in
  let finished = ref None in
  Eio.Fiber.first
    (fun () -> finished := Some (search ask))
    (fun () -> Eio.Promise.await asked);
  check bool "the caller cancellation propagates" true (Option.is_none !finished);
  check bool "no receipt for an interrupted judgment" true (List.is_empty (events ()))
;;

let boundaries () =
  with_reader @@ fun ~fx ~remember ~serve ~search ~events:_ ->
  remember "The permit is valid today.";
  let server = serve (fun _ _ -> fail "no request expected") in
  let person = "private-owner" in
  Rbac.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:person ~engine_name:person;
  let denied = search ~name:person ask in
  refused Tool_result.Policy_rejection "memory_question_access_denied" denied;
  check bool "access refusal proves no dispatch" true
    (denied.failure_effect_disposition = Tool_result.Proven_pre_effect);
  List.iter (fun args ->
    refused Tool_result.Policy_rejection "invalid_memory_search_arguments" (search args))
    [ question " " "Why?"; question "valid" "　"
    ; question ~extra:["cursor", `String "invalid"] "valid" "Why?"
    ; question ~extra:["source", `String "history"] "valid" "Why?" ];
  let order = Runtime_order_slots.resolve ~order:None |> Result.get_ok in
  let slot = List.hd (Exact_lane_slots.of_resolved_lane order) in
  let module Admission = Llm_provider.Provider_admission in
  let seat = Exact_lane_slots.seats ~admission_class:Llm_provider.Admission_class.Standard slot in
  (match seat with
   | Seats_of (Admission.Endpoint_seats config) ->
     Admission.with_admission ~config (fun () ->
       refused Tool_result.Dependency_unavailable "memory_question_order_busy" (search ask))
   | Seats_of (Scheduler_seats _) | Refused_before_seat -> fail "expected an HTTP slot");
  let module Quota = Runtime_quota_window in
  Quota.reset_for_testing ();
  Fun.protect ~finally:Quota.reset_for_testing (fun () ->
    let scope = Exact_lane_slots.quota_scope_of slot |> Option.get in
    Quota.note_exhausted ~source:Quota.Provider_quota_refused ~scope
      ~resets_at:(Time_compat.now () +. 3600.);
    let held = search ask in
    refused Tool_result.Dependency_unavailable "memory_question_models_resting" held;
    check bool "quota held before dispatch" true
      (held.failure_effect_disposition = Tool_result.Proven_pre_effect));
  check int "no unauthorized or nested dispatch" 0 (F.post_count server)
;;

let suites =
  [ "question",
    [ test_case "alternative-only evidence keeps the original version and scope" `Quick alternate_only
    ; test_case "read direct evidence first and never judge the same set twice" `Quick direct_evidence
    ; test_case "numbered evidence, conflicts and abstention" `Quick strict_answers
    ; test_case "only unanimous input refusals prove excessive size" `Quick transport_refusals
    ; test_case "original ranking and unseen candidates" `Quick original_page
    ; test_case "unverified and corrupt snapshots keep their own causes" `Quick unconfirmed_snapshot
    ; test_case "writer changes after an empty or a judged answer" `Quick final_writer_check
    ; test_case "withdrawn order receives no evidence" `Quick order_withdrawn
    ; test_case "cancellation while judging evidence" `Quick cancellation
    ; test_case "loss of authorization withholds the candidates" `Quick (fun () -> changed ~during_plan:true)
    ; test_case "writer change withholds the judgment" `Quick (fun () -> changed ~during_plan:false)
    ; test_case "invalid scope, private owner and held parent seat" `Quick boundaries
    ]
  ]
