open Masc
module Context = Keeper_librarian_context
module Runtime = Keeper_librarian_runtime
module Runs = Exact_lane_run_registry
module Fixture = Exact_output_fixture

exception Cancel_review_midflight
let require = function Ok value -> value | Error detail -> Alcotest.fail detail
let chat_ok result = result |> Result.map_error Keeper_chat_operation_store.error_to_string |> require
let member = Yojson.Safe.Util.member
let text = Yojson.Safe.Util.to_string
let check_json label expected actual =
  Alcotest.(check string) label (Yojson.Safe.to_string expected) (Yojson.Safe.to_string actual)
let contains ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.sub text i n = sub || at (i + 1)) in
  at 0

type scenario =
  | Faithful
  | Rejected
  | Uncertain
  | Missing
  | Invalid
  | Http_failure
  | Excluded
  | Stale
  | Cancel_review

let name = function
  | Faithful -> "faithful"
  | Rejected -> "needs-revision"
  | Uncertain -> "insufficient"
  | Missing -> "missing-answer"
  | Invalid -> "invalid-answer"
  | Http_failure -> "http-failure"
  | Excluded -> "excluded"
  | Stale -> "stale"
  | Cancel_review -> "cancel-review"

let verdict = function
  | Rejected -> "needs_revision"
  | Uncertain -> "insufficient_evidence"
  | _ -> "faithful"

let pocket sources context : Context.pocket =
  { id = "fixture"; sources; context; next_steps = [ "Read the original request" ]
  ; merge_contexts = []; completeness = Context.Current }

(* Publish new settings as the Librarian records its intent. The first
   question has not left the process yet. *)
let check_withdrawn_review ~policy ~clock ~keeper_id ~input ~proposed ~requests =
  let module Review = Keeper_librarian_context_review in
  let after_change next =
    Masc_test_deps.with_system_one_policy policy @@ fun () ->
    let last = ref None in
    let observe observation =
      if Option.is_none !last then Masc_test_deps.publish_system_one_policy next;
      last := Some observation
    in
    let result = Review.run ~observe ~clock ~keeper_id ~input ~proposed () in
    result, Review.observation_to_yojson (Option.get !last)
  in
  let previous = List.length !requests in
  List.iter (fun next ->
    let result, recorded = after_change next in
    Alcotest.(check int) "no review sent under a replaced grant" previous (List.length !requests);
    Alcotest.(check bool) "an unsent review does not hold back the proposal" true
      (Review.withholding_kind result = Review.Not_withheld);
    Alcotest.(check string) "the observer learned why review was skipped" "policy_changed"
      (member "reason" recorded |> text))
    [ { policy with excluded_keepers = [ keeper_id ] }
    ; { policy with context_review = false }
    ; { policy with routes = [] } ];
  let _, recorded = after_change { policy with board_attention = not policy.board_attention } in
  Alcotest.(check int) "a Board edit still lets exactly one request reach the reviewer"
    (previous + 1) (List.length !requests);
  Alcotest.(check bool) "the single request was admitted after a settings change" true
    Yojson.Safe.Util.(member "resumed_after_settings_change" recorded |> to_bool);
  Alcotest.(check string) "the reviewer's actual verdict was used" "faithful"
    (member "verdict" recorded |> text)

let test_case ~base_path ~registry scenario () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () ->
  let keeper_id = "context-review-" ^ name scenario in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let chat_path = Keeper_chat_operation_store.path_for_keeper ~keepers_runtime_dir:keepers_dir ~keeper_name:keeper_id in
  Fs_compat.mkdir_p (Filename.dirname chat_path);
  let chat = Keeper_chat_operation_store.open_or_create ~path:chat_path |> chat_ok in
  Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close chat)) @@ fun () ->
  let submit id content =
    let operation_id = Keeper_chat_operation.Operation_id.of_string id |> require in
    let operation = match Keeper_chat_operation_queue.submit chat ~now:100. ~operation_id
      ~source:(`Assoc [ "kind", `String "synthetic-user" ])
      ~input:(`Assoc [ "message", `String content ]) |> chat_ok with
      | Keeper_chat_operation_queue.Accepted operation | Existing operation -> operation in
    operation, Context.source_of_chat operation
  in
  let a, sa = submit "prior-a" "Do not publish the draft without my approval." in
  let b, sb = submit "prior-b" "Keep the deployment task separate." in
  let c, sc = submit "current-c" "Tell me the draft's progress; approval remains pending." in
  let first = Context.commit ~keepers_dir ~keeper_id ~expected_version:None
      ~execution_basis:"earlier-progress" ~sources:[ sa; sb ]
      [ pocket [ sa.reference; sb.reference ] "Draft approval and deployment remain unresolved" ]
      |> require in
  (* A real partial update leaves the remaining prior pocket needing reconsideration. *)
  let previous = Context.commit ~keepers_dir ~keeper_id
      ~expected_version:(Some (Context.version first)) ~execution_basis:"earlier-progress"
      ~sources:[ sb ] [ pocket [ sb.reference ] "Deployment is separate" ] |> require in
  let merged = List.find (fun (p : Context.pocket) -> p.completeness = Context.Needs_reconsideration)
      previous.pockets in
  let alias = List.mapi (fun i (p : Context.pocket) -> p.id, Printf.sprintf "c%d" (i + 1)) previous.pockets
      |> List.assoc merged.id in
  let context_path = Context.path ~keepers_dir ~keeper_id in
  let prior_bytes = Fs_compat.load_file context_path in
  let working_context : Context.input =
    { sources = [ sc ]; previous = Some previous; unavailable = [ "prior inputs outside this selected batch" ]
    ; withheld = []; execution_basis = Some "current-progress" } in
  let input : Keeper_librarian.input =
    { turn_ref = Ids.Turn_ref.make ~trace_id:keeper_id ~absolute_turn:1
    ; goal_context = Keeper_librarian.No_task
    ; keeper_id = Masc_test_deps.keeper_id_fixture keeper_id
    ; keeper_instructions = "Preserve pending approval."
    ; working_context } in
  let proposal = `Assoc [ "merge_contexts", `List [ `String alias ]; "sources", `List [ `String "s1" ]
    ; "context", `String (if scenario = Rejected then "The user approved publication."
                          else "The user asks for progress; publication still needs approval.")
    ; "next_steps", `List [ `String "Answer progress without publishing" ] ] in
  let answer = `Assoc [ Keeper_librarian.wire_field_working_contexts, `List [ proposal ] ] in
  let librarian = Fixture.start_server ~sw ~net ~clock
      (Fixture.Reply (Fixture.openai_response answer)) in
  let requests = ref [] in
  let changed_snapshot = ref None in
  let blocked, signal_blocked = Eio.Promise.create () in
  let handler _ request body =
    let raw = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let json = Yojson.Safe.from_string raw in
    requests := json :: !requests;
    Alcotest.(check string) "managed preservation policy reaches the actual request"
      (Prompt_registry.render_prompt_template Prompt_names.librarian_context_review [] |> require)
      (member "instructions" (member "meaning_preservation" (member "questions" json)) |> text);
    List.iter (fun (label, key) ->
      Alcotest.(check string) "managed preservation meaning reaches the exact criterion"
        (Prompt_registry.render_prompt_template key [] |> require)
        (member label (member "criteria" (member "meaning_preservation" (member "questions" json))) |> text))
      [ "faithful", Prompt_names.librarian_context_review_faithful
      ; "needs_revision", Prompt_names.librarian_context_review_needs_revision
      ; "insufficient_evidence", Prompt_names.librarian_context_review_insufficient_evidence ];
    if scenario = Cancel_review then (
      Eio.Promise.resolve signal_blocked ();
      Eio.Fiber.await_cancel ());
    if scenario = Stale then
      changed_snapshot := Some (Context.commit ~keepers_dir ~keeper_id
        ~expected_version:(Some (Context.version previous)) ~sources:[] [] |> require);
    let choice = verdict scenario in
    let response = `Assoc [ "model", `String "context-reviewer"
      ; "answers", `Assoc (if scenario = Missing then [] else
        [ "meaning_preservation", (if scenario = Invalid then
          `Assoc [ "type", `String "noul"; "noul", `Float 0.8 ]
        else `Assoc [ "type", `String "choice"; "choice", `String choice
          ; "probabilities", `Assoc (List.map (fun label -> label, `Float (if label = choice then 1. else 0.))
            [ "faithful"; "needs_revision"; "insufficient_evidence" ]); "confidence", `Float 1. ]) ]) ] in
    ignore request;
    Cohttp_eio.Server.respond_string
      ~status:(if scenario = Http_failure then `Service_unavailable else `OK)
      ~body:(if scenario = Http_failure then "synthetic outage" else Yojson.Safe.to_string response) ()
  in
  let socket = Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr socket with `Tcp (_, port) -> port | _ -> assert false in
  Eio.Fiber.fork_daemon ~sw (fun () -> Cohttp_eio.Server.run socket
    (Cohttp_eio.Server.make ~callback:handler ()) ~on_error:(fun exn -> raise exn));
  let resolver = Fixture.resolver_snapshot ~source:"context-review-fixture"
      [ { Fixture.id = "context-librarian"; base_url = librarian.base_url } ] in
  (match Runtime_exact_output_registry.publish ~cli_runtime_ids:[] ~lanes:[ { Runtime_schema.owner = Runtime_schema.Builtin Standalone_lane.Librarian
      ; enabled = true; steps = Own []; slot_ids = [ "context-librarian" ]; max_output_tokens = Some 4_096 } ] resolver with
   | Ok _ -> () | Error error -> Alcotest.fail (Runtime_exact_output_registry.publication_error_to_string error));
  Masc_test_deps.with_process_env "CONTEXT_REVIEW_TEST_KEY" (Some "synthetic-context-key") @@ fun () ->
  let policy =
    { (Masc_test_deps.shipped_system_one ()) with lane_enabled = true
    ; routes = [ Context_review, Decision_servers
        ( { Runtime_schema.endpoint = Printf.sprintf "http://127.0.0.1:%d/evaluate" port
          ; model = "requested-context-fixture"
          ; api_key_env = "CONTEXT_REVIEW_TEST_KEY"
          }
        , [] ) ]
    ; default_route = Some (Decision_servers
        ({ endpoint = "http://127.0.0.1:1"; model = "other"; api_key_env = "CONTEXT_REVIEW_TEST_KEY" }, []))
    ; context_review = true
    ; excluded_keepers = if scenario = Excluded then [ keeper_id ] else [] }
  in
  Masc_test_deps.with_system_one_policy policy @@ fun () ->
  let context_commits = ref [] in
  let run () = Runtime.run_best_effort
      ~on_context_committed:(fun version -> context_commits := version :: !context_commits)
      ~base_path ~keepers_dir ~keeper_id input in
  if scenario = Cancel_review then (
    let scope, publish_scope = Eio.Promise.create () in
    let worker = Eio.Fiber.fork_promise ~sw (fun () -> Eio.Cancel.sub (fun cc ->
      Eio.Promise.resolve publish_scope cc; run ())) in
    let await failure = Fixture.await_within_fixture_budget ~clock ~failure in
    let cc = await "runtime did not enter cancellation scope" scope in
    await "the context review request did not start" blocked;
    Eio.Cancel.cancel cc Cancel_review_midflight;
    match await "cancelled runtime did not return" worker with
    | Error (Eio.Cancel.Cancelled Cancel_review_midflight) -> ()
    | Error exn -> Alcotest.fail (Printexc.to_string exn)
    | Ok () -> Alcotest.fail "runtime swallowed cancellation")
  else run ();
  Alcotest.(check int) "one actual Librarian request" 1 (Fixture.post_count librarian);
  Alcotest.(check int) "one review judgement unless excluded"
    (if scenario = Excluded then 0 else 1)
    (List.length !requests);
  List.iter (fun original ->
    match Keeper_chat_operation_store.get chat original.Keeper_chat_operation.operation_id |> chat_ok with
    | Some current -> check_json "raw intake remains queued with identical input and identity"
        (Keeper_chat_operation.to_json original) (Keeper_chat_operation.to_json current)
    | None -> Alcotest.fail "original queued chat disappeared") [ a; b; c ];
  let after = Context.read ~keepers_dir ~keeper_id |> require |> Option.get in
  let review_withheld = match scenario with
    | Rejected | Cancel_review | Missing | Invalid | Http_failure -> true
    | Faithful | Uncertain | Excluded | Stale -> false
  in
  if review_withheld then
    Alcotest.(check string) "unpublished batch leaves prior Context byte-for-byte unchanged"
      prior_bytes (Fs_compat.load_file context_path)
  else if scenario = Stale then
    Alcotest.(check bool) "stale proposal cannot overwrite concurrent Context" true
      (Some after = !changed_snapshot)
  else (
    Alcotest.(check int) "accepted or skipped batch commits once" (previous.revision + 1) after.revision;
    Alcotest.(check bool) "new source enters the organized snapshot" true
      (List.exists (fun (s : Context.source) -> s.reference = sc.reference) after.sources));
  Alcotest.(check bool) "the caller observes exactly the version this pass wrote" true
    (!context_commits = (if review_withheld || scenario = Stale
      then [] else [ Context.version after ]));
  if scenario = Faithful then (
    let rule_line = match Prompt_registry.render_prompt_template
        Prompt_names.librarian_working_contexts_rule [] with
      | Ok rule -> List.hd (String.split_on_char '\n' (String.trim rule))
      | Error detail -> Alcotest.fail detail in
    List.iter (fun body ->
      Alcotest.(check bool) "the request carries the shared working_contexts rule" true
        (contains ~sub:rule_line body);
      Alcotest.(check bool) "working-context request asks for no Memory judgment" false
        (contains ~sub:"new_claims" body))
      (Fixture.request_bodies librarian));
  let run = match List.filter (fun (r : Runs.run) -> r.actor = keeper_id) (Runs.list_runs registry) with
    | [ run ] -> Runs.get registry ~run_id:run.run_id |> Option.get
    | _ -> Alcotest.fail "expected one run" in
  let output = match run.status with Runs.Completed { output; _ } -> output
    | _ -> Alcotest.fail "runtime did not persist terminal evidence" in
  if scenario <> Cancel_review then
    Alcotest.(check string) "explicit Context-only result" "skipped_context_only"
      (member "memory_write" output |> text);
  let review = member "context_review" output and write = member "context_write" output in
  if scenario = Faithful then
    Alcotest.(check bool) "the ordinary review did not need a fresh grant" false
      Yojson.Safe.Util.(member "resumed_after_settings_change" review |> to_bool);
  Alcotest.(check string) "publication outcome is explicit"
    (if scenario = Cancel_review then "not_attempted"
     else if scenario = Rejected || scenario = Missing || scenario = Invalid || scenario = Http_failure then "withheld"
     else if scenario = Stale then "failed"
     else "committed")
    (member "status" write |> text);
  Alcotest.(check string) "review failures never claim preservation"
    (match scenario with Cancel_review -> "incomplete" | Excluded -> "skipped" | Missing | Invalid -> "invalid_answer"
     | Http_failure -> "failed" | _ -> "judged") (member "status" review |> text);
  Alcotest.(check string) "cancellation remains distinct from Context commit"
    (if scenario = Cancel_review then "cancelled" else "succeeded") (Lane_run_status.(label (fst (of_exact run.status))));
  if scenario <> Excluded then (
    let request = List.find (fun json -> member "meaning_preservation" (member "questions" json) <> `Null) !requests in
    let state = member "state" request in
    let prior = member "merged_previous" state |> Yojson.Safe.Util.to_list |> List.hd in
    Alcotest.(check string) "judge sees prior derived incompleteness"
      "needs_reconsideration" (member "completeness" prior |> text);
    let prior_source = member "sources" prior |> Yojson.Safe.Util.to_list |> List.hd in
    check_json "judge receives exact prior raw source, not just summary" sa.content (member "content" prior_source);
    let selected = member "selected_sources" state |> Yojson.Safe.Util.to_list |> List.hd in
    check_json "judge receives current raw request" sc.content (member "content" selected));
  if scenario = Faithful then (
    check_withdrawn_review ~policy ~clock ~keeper_id ~input:input.working_context
      ~proposed:[ pocket [ sc.reference ] "proposal" ] ~requests;
    let dir = Filename.concat base_path "missing-review-prompts" in
    Fs_compat.mkdir_p dir;
    let original = Prompt_registry.get_markdown_dir () |> Option.get in
    let count = List.length !requests in
    Fun.protect ~finally:(fun () ->
      Prompt_registry.clear (); Prompt_registry.set_markdown_dir original;
      Prompt_registry.set_override Prompt_names.librarian_context_review "managed-preservation-policy-fixture" |> require)
      (fun () ->
        Prompt_registry.clear (); Prompt_registry.set_markdown_dir dir;
        let observation = Keeper_librarian_context_review.run ~clock ~keeper_id
          ~input:input.working_context ~proposed:[ pocket [ sc.reference ] "proposal" ] () in
        let json = Keeper_librarian_context_review.observation_to_yojson observation in
        Alcotest.(check string) "missing review policy is a typed skip" "skipped" (member "status" json |> text);
        Alcotest.(check bool) "missing policy records a render reason" true (member "reason" json <> `Null);
        Alcotest.(check bool) "a skipped review preserves the existing publication decision" true
          (Keeper_librarian_context_review.withholding_kind observation
           = Keeper_librarian_context_review.Not_withheld);
        Alcotest.(check int) "missing policy makes no review request" count (List.length !requests)));
  let replayed = Runs.replay (Filename.concat base_path Runs.storage_filename) in
  let replayed_run = Runs.get replayed ~run_id:run.run_id |> Option.get in
  Alcotest.(check bool) "Context review and write survive durable registry replay" true
    (run = replayed_run)

let () =
  Masc_test_deps.ensure_rng_initialized ();
  let base_path = Filename.temp_dir "context-review-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let registry = Runs.create ~path:(Filename.concat base_path Runs.storage_filename) () in
  (match Runs.install_global registry with Ok () -> () | Error _ -> Alcotest.fail "registry already installed");
  let root = Option.value (Sys.getenv_opt "DUNE_SOURCEROOT") ~default:(Sys.getcwd ()) in
  let prompts_dir = Filename.concat root "config/prompts" in
  Prompt_registry.set_markdown_dir prompts_dir;
  Prompt_defaults.init ();
  Prompt_registry.set_override Prompt_names.librarian_context_review "managed-preservation-policy-fixture" |> require;
  (match List.filter (fun key -> String.trim (Prompt_registry.get_prompt key) = "")
     [ Prompt_names.librarian_working_context
     ; Prompt_names.librarian_working_contexts_rule ] with
   | [] -> ()
   | missing ->
     Printf.eprintf
       "prompt markdown dir unresolved: %s does not provide %s; run under dune \
        or set DUNE_SOURCEROOT to the repository root\n%!"
       prompts_dir (String.concat ", " missing);
     exit 2);
  let cases = [ Faithful; Rejected; Uncertain; Missing; Invalid; Http_failure; Excluded; Stale; Cancel_review ] in
  Alcotest.run "Librarian Context review"
    [ "real runtime", List.map (fun scenario -> Alcotest.test_case (name scenario) `Quick
      (test_case ~base_path ~registry scenario)) cases ]
