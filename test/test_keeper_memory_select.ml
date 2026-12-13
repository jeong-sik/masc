open Alcotest
module Current = Masc.Keeper_memory_os_current
module Memory = Masc.Keeper_memory_os_types
module Source = Masc.Keeper_memory_source_current
module Dispatch = Masc.Keeper_tool_runtime
module Fixture = Exact_output_fixture
module Json = Yojson.Safe.Util
let require = function Ok value -> value | Error detail -> fail detail
let member = Json.member
let rows key json = member key json |> Json.to_list
let text key json = member key json |> Json.to_string
let integer key json = member key json |> Json.to_int
let sha bytes = Agent_core_sha256.(digest_string bytes |> to_hex)
let fixture_capture () =
  Yojson.Safe.from_file (Masc_test_deps.source_path "test/fixtures/memory_resolved_selection_replay/actual.json")
  |> member "capture"
let restore ~keepers_dir ~keeper_id capture =
  let bundle=member "state_bundle" capture in
  List.iter (fun (name,path) ->
    let record=member name bundle in
    if member "present" record=`Bool true then (
      let bytes=text "bytes" record in
      check string "fixture store hash" (text "sha256" record) (sha bytes);
      Fs_compat.mkdir_p (Filename.dirname path);
      Fs_compat.save_file_atomic_strict path bytes |> require))
    ["current_snapshot",Current.path_for_keepers_dir ~keepers_dir ~keeper_id]

let write_snapshot ~keepers_dir ~keeper_id ~previous ~now ~source ~facts =
  let revision = match previous with None -> 1 | Some (s : Current.t) -> s.revision + 1 in
  let prev_facts = match previous with None -> [] | Some (s : Current.t) -> s.facts in
  let prev_ids = List.map Memory.memory_id prev_facts in
  let next_ids = List.map Memory.memory_id facts in
  let added = List.filter (fun f -> not (List.mem (Memory.memory_id f) prev_ids)) facts in
  let removed = List.filter (fun f -> not (List.mem (Memory.memory_id f) next_ids)) prev_facts in
  let retained = List.length facts - List.length added in
  let next : Current.t =
    { revision; updated_at = now; source; facts; change = { added; removed; retained; invalidated = [] } }
  in
  Fs_compat.save_file_atomic_strict
    (Current.path_for_keepers_dir ~keepers_dir ~keeper_id)
    (Yojson.Safe.pretty_to_string (Current.to_json next) ^ "\n")
  |> Result.map (fun () -> next)
let answer choice = `Assoc ["type",`String "choice";"choice",`String choice;
  "confidence",`Float 1.;"probabilities",`Assoc (List.map (fun label ->
    label,`Float (if label=choice then 1. else 0.))
      ["current_decision";"comparison";"inspect_source";"not_needed"])]
let response ~choose body =
  let request=Yojson.Safe.from_string body in
  `OK,Yojson.Safe.to_string (`Assoc ["model",`String "fixture";
    "answers",`Assoc (List.map (fun (id,_) -> id,answer (choose id))
      (member "questions" request |> Json.to_assoc))])
let with_fixture ?(writer=false) ?(enabled=true) ?(excluded=false) test =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let net=Eio.Stdenv.net env and clock=Eio.Stdenv.clock env in
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () ->
  let base_path=Filename.temp_dir "memory-select-tool-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key (Some base_path) @@ fun () ->
  Masc_test_deps.with_process_env Env_config_core.config_dir_env_key (Some (Filename.concat base_path "config")) @@ fun () ->
  Config_dir_resolver.reset ();
  Fun.protect ~finally:Config_dir_resolver.reset @@ fun () ->
  let capture=fixture_capture () in
  let keeper_id=text "keeper_id" capture in
  let meta=Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String keeper_id;
    "trace_id",`String "selection-tool-fixture"]) |> require in
  let config=Masc.Workspace.default_config base_path in
  let keepers_dir=Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  restore ~keepers_dir ~keeper_id capture;
  if writer then
    ignore (Masc_test_deps.booted_memory_writer_view ~sw ~config keeper_id
            : Masc.Librarian_writer.view);
  let observed=ref [] in
  let reply=ref (response ~choose:(fun _ -> "not_needed")) in
  let server=Fixture.start_server ~sw ~net ~clock (Fixture.Reply_with (fun _ body ->
    observed:=Yojson.Safe.from_string body :: !observed; !reply body)) in
  let key="MASC_TEST_MEMORY_SELECT_KEY" in
  Masc_test_deps.with_process_env key (Some "synthetic-local-key") @@ fun () ->
  Masc_test_deps.with_typesafeai_policy
    {(Masc_test_deps.shipped_typesafeai ()) with lane_enabled=true;workspace_memory_selection_enabled=enabled;
      excluded_keepers=(if excluded then [keeper_id] else []);
      destinations=({Runtime_schema.endpoint=server.base_url;model="fixture";api_key_env=key},[])} @@ fun () ->
  let context : Dispatch.context =
    {config;meta;publication_recovery={provider=Masc.Keeper_publication_recovery_availability.non_runtime_provider;keeper_name=keeper_id};
     ctx_work=Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"test";
     source_context=None; execution_scope=None;
     turn_sandbox_factory=None;sw=Some sw;clock=Some clock;proc_mgr=None;net=Some net;
     mcp_session_id=None;continuation_channel=None;gate_context=None;
     turn_ref=Some (Ids.Turn_ref.make ~trace_id:"selection-tool-fixture" ~absolute_turn:1);
     gate_grant=None;tool_use_id=None;trace_id=None;result_projection=None; capability_surface=Masc_test_deps.keeper_capability_surface ()} in
  let dispatch ?limit () =
    let descriptor=match Dispatch.descriptor_for_internal "keeper_memory_select" with
      | Some descriptor -> descriptor | None -> fail "registered selection descriptor missing" in
    check bool "descriptor selects the new typed handler" true
      (descriptor.runtime_handler=Masc.Keeper_tool_descriptor.Tool_memory_select);
    let args=`Assoc (["purpose",`String "Distinguish E17 and E18 approval policy scopes."]
      @ match limit with None -> [] | Some n -> ["limit",`Int n]) in
    match Dispatch.handle context ~descriptor ~args with
    | Some execution -> Yojson.Safe.from_string execution.raw_output
    | None -> fail "descriptor dispatch did not handle memory selection" in
  test ~config ~meta ~keepers_dir ~keeper_id ~observed ~reply ~dispatch
let snapshot ~keepers_dir ~keeper_id =
  match Current.read_for_keepers_dir ~keepers_dir ~keeper_id |> require with
  | Some snapshot -> snapshot | None -> fail "current snapshot missing"
let with_prompt_override key value f =
  let previous=(Prompt_registry.resolve_prompt key).override_value in
  Prompt_registry.set_override key value |> require;
  Fun.protect ~finally:(fun () -> match previous with
    | Some value -> Prompt_registry.set_override key value |> require
    | None -> Prompt_registry.clear_prompt_override key) f
let evaluation_journal ~config ~keeper_id =
  Filename.concat (Filename.concat (Masc.Workspace.keepers_runtime_dir config) keeper_id)
    "memory-selection-evaluations.jsonl"
let test_managed_request_context_preserves_exact_evidence () =
  with_fixture @@ fun ~config ~meta:_ ~keepers_dir ~keeper_id ~observed ~reply ~dispatch ->
  let before=snapshot ~keepers_dir ~keeper_id in
  ignore (dispatch ());
  let original=match !observed with [request] -> request | _ -> fail "one baseline request expected" in
  let key=Prompt_names.keeper_memory_selection_request_context in
  with_prompt_override key "MANAGED_EXPLICIT_SELECTION_CONTEXT" @@ fun () ->
  reply:=(fun body ->
    Prompt_registry.set_override key "CHANGED_DURING_EVALUATION" |> require;
    response ~choose:(fun _ -> "not_needed") body);
  let output=dispatch () in
  check string "managed instruction permits the actual selection" "completed" (text "status" output);
  let request=match !observed with request :: [_] -> request | _ -> fail "one managed request expected" in
  let original_state=member "state" original in
  let original_purpose=member "current_purpose" original_state in
  let replace key value json=match json with
    | `Assoc fields -> `Assoc (List.map (fun (name,prior) -> name,if name=key then value else prior) fields)
    | _ -> fail "expected request object" in
  let expected=replace "current_purpose"
      (replace "request_context" (`String "MANAGED_EXPLICIT_SELECTION_CONTEXT") original_purpose)
      original_state in
  check bool "only managed context changes; query, authority and all source JSON remain exact" true
    (member "state" request=expected);
  check bool "editable context cannot alter the typed question schema" true
    (member "questions" request=member "questions" original);
  let journal=Fs_compat.load_file (evaluation_journal ~config ~keeper_id)
    |> String.split_on_char '\n' |> List.filter ((<>) "") |> List.map Yojson.Safe.from_string in
  let id=text "selection_id" output in
  let completed=List.find (fun row -> member "selection_id" row=`String id
    && member "status" row=`String "selection_completed") journal in
  check bool "final durable receipt retains the same context despite an override during judgment" true
    (member "purpose" completed=member "current_purpose" expected);
  check bool "selection leaves the current authority unchanged" true (snapshot ~keepers_dir ~keeper_id=before)
let test_missing_request_context_never_evaluates () =
  with_fixture @@ fun ~config ~meta ~keepers_dir ~keeper_id ~observed ~reply:_ ~dispatch ->
  let key=Prompt_names.keeper_memory_selection_request_context in
  let directory=match Prompt_registry.get_markdown_dir () with
    | Some directory -> directory | None -> fail "prompt directory unavailable" in
  let previous=(Prompt_registry.resolve_prompt key).override_value in
  let missing=Filename.temp_dir "memory-select-missing-context-" "" in
  Fun.protect ~finally:(fun () ->
    Prompt_registry.set_markdown_dir directory;
    (match previous with Some value -> Prompt_registry.set_override key value |> require
     | None -> Prompt_registry.clear_prompt_override key);
    Fs_compat.remove_tree missing) @@ fun () ->
  List.iter (fun name -> Fs_compat.save_file (Filename.concat missing name)
    (Fs_compat.load_file (Filename.concat directory name)))
    ["keeper.memory.selection.md";"keeper.memory.selection.criteria.md";"keeper.memory.selection.candidate.md"];
  Prompt_registry.clear_prompt_override key;
  Prompt_registry.set_markdown_dir missing;
  List.iter (fun key -> ignore (Prompt_registry.render_prompt_template key [] |> require))
    [Prompt_names.keeper_memory_selection;Prompt_names.keeper_memory_selection_current_decision;
     Prompt_names.keeper_memory_selection_comparison;Prompt_names.keeper_memory_selection_inspect_source;
     Prompt_names.keeper_memory_selection_not_needed];
  let question_id=Memory.memory_id (List.hd (snapshot ~keepers_dir ~keeper_id).facts) in
  ignore (Prompt_registry.render_prompt_template Prompt_names.keeper_memory_selection_candidate
    ["question_id",question_id] |> require);
  let journal=evaluation_journal ~config ~keeper_id in
  let stores=List.map (fun path -> path,Fs_compat.load_file_opt path)
    [journal;Current.path_for_keepers_dir ~keepers_dir ~keeper_id] in
  let output=dispatch () in
  check string "missing owner guidance is an explicit unavailable result" "unavailable" (text "status" output);
  check string "owner policy failure has its own diagnostic" "selection_prompt_unavailable" (text "reason" output);
  check bool "the diagnostic identifies the missing owner prompt" true
    (String_util.contains_substring (text "detail" output) key);
  check bool "missing guidance cannot establish empty relevance" true
    (member "incomplete" output=`Bool true && rows "selected" output=[] && member "not_needed_count" output=`Null);
  check int "missing owner context never reaches the real HTTP evaluator" 0 (List.length !observed);
  List.iter (fun (path,bytes) -> check (option string) "no evaluation receipt or authority write"
    bytes (Fs_compat.load_file_opt path)) stores;
  let before=snapshot ~keepers_dir ~keeper_id in
  ignore (write_snapshot ~keepers_dir ~keeper_id ~previous:(Some before)
    ~now:(before.updated_at+.1.) ~source:{Current.kind=Explicit_write;trace_id="empty-selection"}
    ~facts:[] |> require);
  let empty=dispatch () in
  check string "an empty selection needs no unused evaluator context" "completed" (text "status" empty);
  check int "empty authority submits no candidates" 0 (integer "assessed_count" empty);
  check int "empty authority invents no omission judgment" 0 (integer "not_needed_count" empty);
  check int "empty selection never reaches HTTP either" 0 (List.length !observed);
  let completed=Fs_compat.load_file journal |> String.split_on_char '\n'
    |> List.filter ((<>) "") |> List.map Yojson.Safe.from_string
    |> List.find (fun row -> member "status" row=`String "selection_completed"
      && member "selection_id" row=member "selection_id" empty) in
  let purpose=member "purpose" completed in
  check bool "empty completion retains the original query" true (member "current_input" purpose=member "purpose" empty);
  check bool "empty completion retains Keeper instruction data" true (member "keeper_instructions" purpose=`String meta.instructions);
  check bool "empty completion retains its exact turn reference" true
    (member "turn_ref" purpose=Ids.Turn_ref.to_yojson
      (Ids.Turn_ref.make ~trace_id:"selection-tool-fixture" ~absolute_turn:1));
  check bool "unused evaluator context is omitted from the empty receipt" true (member "request_context" purpose=`Null)
let test_grouped_sources_and_compact_results ~limited () =
  with_fixture @@ fun ~config ~meta:_ ~keepers_dir ~keeper_id ~observed ~reply ~dispatch ->
  let before=snapshot ~keepers_dir ~keeper_id in
  let ids=List.map Memory.memory_id before.facts in
  let first,second,third=match ids with [a;b;c] -> a,b,c | _ -> fail "three current fixture identities" in
  reply:=response ~choose:(fun id -> if id=first then "not_needed" else if id=second then "comparison" else "current_decision");
  let output=if limited then dispatch ~limit:1 () else dispatch () in
  check int "all current identities assessed before limit" 3 (integer "assessed_count" output);
  let request=match !observed with [request] -> request | _ -> fail "one grouped HTTP request expected" in
  let candidates=rows "candidates" (member "state" request) in
  check (list string) "each current identity appears once in provider questions" (List.sort String.compare ids)
    (member "questions" request |> Json.to_assoc |> List.map fst |> List.sort String.compare);
  let has key json = List.mem_assoc key (Json.to_assoc json) in
  let check_seen_times detail =
    let fact = member "current_fact" detail in
    check string "first seen is UTC ISO 8601" "2026-10-09T07:13:04Z" (text "first_seen" fact);
    check string "last seen is UTC ISO 8601" "2026-10-09T07:13:04Z" (text "last_seen" fact)
  in
  List.iter (fun row ->
    let detail = member "source_detail" row in
    check_seen_times detail;
    check bool "valid provenance has no added failure field" false (has "receipt_verification" detail);
    check bool "current evaluator input omits retired witness fields" true
      (not (has "direct_admission_witnesses" detail || has "successor_witnesses" detail))) candidates;
  let selected=rows "selected" output in
  check (list string) "limit applies after the earlier candidate was omitted"
    (if limited then [second] else [second;third]) (List.map (text "id") selected);
  check (list string) "retrieval roles remain explicit" (if limited then ["comparison"] else ["comparison";"current_decision"])
    (List.map (text "use") selected);
  check int "omission is distinct from truncation" 1 (integer "not_needed_count" output);
  check int "truncation count" (if limited then 1 else 0) (integer "truncated_count" output);
  Printf.printf "MEMORY_SELECT_TOOL_COMPACT %s\n%!" (Yojson.Safe.to_string (`Assoc
    ["limited",`Bool limited;"assessed_current_identities",`Int (List.length candidates);
     "delivered_current_identities",`Int (List.length selected);
     "tool_output_bytes",`Int (String.length (Yojson.Safe.to_string output));
     "evaluator_source_detail_bytes",`Int (List.fold_left (fun total row ->
       total+String.length (Yojson.Safe.to_string (member "source_detail" row))) 0 candidates)]));
  List.iter (fun selected ->
    let detail=member "current" selected in
    check_seen_times detail;
    check bool "current result omits retired witness counts" true
      (not (has "successor_witness_count" detail || has "direct_admission_witness_count" detail));
    check bool "current identity has a complete scoped claim" true (member "current_fact" detail<>`Null)) selected;
  let journal=Filename.concat (Filename.concat (Masc.Workspace.keepers_runtime_dir config) keeper_id) "memory-selection-evaluations.jsonl" in
  let logs=Fs_compat.load_file journal |> String.split_on_char '\n' |> List.filter ((<>) "") |> List.map Yojson.Safe.from_string in
  check bool "full evidence retained before evaluation" true
    (List.exists (fun row -> member "status" row=`String "started" && member "state" row=member "state" request) logs);
  check bool "final projection retained" true (List.exists (fun row -> member "status" row=`String "selection_completed") logs);
  let events=match Masc.Keeper_memory_os_events.read ~keepers_dir ~keeper_id with Ok rows -> rows | Error _ -> fail "events unreadable" in
  let retrieved=List.filter_map (function _,Ok event -> (match event.Masc.Keeper_memory_os_events.kind with
    | Retrieved _ -> Some event.memory_id) | _,Error _ -> fail "invalid event") events in
  check (list string) "only delivered ordinary identities get Retrieved events"
    (if limited then [second] else [second;third]) retrieved
let test_negative_or_readded_evidence_changes ~readd () =
  with_fixture @@ fun ~config:_ ~meta:_ ~keepers_dir ~keeper_id ~observed:_ ~reply ~dispatch ->
  let before=snapshot ~keepers_dir ~keeper_id in
  let mutation=ref (Ok ()) in
  reply:=(fun body ->
    let result=write_snapshot ~keepers_dir ~keeper_id ~previous:(Some before)
      ~now:(before.updated_at+.1.) ~source:{Current.kind=Explicit_write;trace_id="during-selection"} ~facts:[] in
    mutation:=(match result with Error detail -> Error detail | Ok removed ->
      if not readd then Ok () else write_snapshot ~keepers_dir ~keeper_id
        ~previous:(Some removed) ~now:(before.updated_at+.2.)
        ~source:{Current.kind=Explicit_write;trace_id="readd"} ~facts:before.facts |> Result.map (fun _ -> ()));
    response ~choose:(fun _ -> if readd then "current_decision" else "not_needed") body);
  let output=dispatch () in
  require !mutation;
  check int "stale positive or negative verdict not published" 0 (integer "selected_count" output);
  check int "changed negative is not reported as not needed" 0 (integer "not_needed_count" output);
  check int "all old witnesses remain unresolved" 3 (List.length (rows "deferred" output));
  check bool "changed evidence is explicit" true (member "incomplete" output=`Bool true)
let test_writer_not_started () =
  with_fixture @@ fun ~config ~meta:_ ~keepers_dir:_ ~keeper_id:_ ~observed:_ ~reply:_ ~dispatch ->
  let output = dispatch () in
  check string "standalone result is marked" "none_in_process"
    (text "state" (member "memory_writer" output));
  check bool "selection has not started a writer" true
    (Option.is_none (Masc.Keeper_memory_writers.find ~base_path:config.base_path));
  check bool "local verdicts are available" false (Json.to_bool (member "incomplete" output))

let check_selection_receipt ~config ~keeper_id ~sent output =
  let entries =
    Fs_compat.load_file (evaluation_journal ~config ~keeper_id)
    |> String.split_on_char '\n'
    |> List.filter ((<>) "")
    |> List.map Yojson.Safe.from_string
    |> List.filter (fun row -> member "selection_id" row = member "selection_id" output)
  in
  let started = List.filter (fun row -> text "status" row = "started") entries in
  check int "provider evidence matches actual calls" sent (List.length started);
  let receipt = List.find (fun row -> text "status" row = "selection_completed") entries in
  check bool "receipt preserves the incomplete result" true
    (member "result" (member "outcome" receipt) = output)

let test_writer_same_revision ~before () =
  with_fixture ~writer:true @@ fun ~config ~meta:_ ~keepers_dir ~keeper_id ~observed ~reply ~dispatch ->
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let bytes = In_channel.with_open_bin path In_channel.input_all in
  let replace content = Fs_compat.save_file_atomic_strict path content |> require in
  let mismatch = bytes ^ " " in
  let clean = dispatch () in
  check bool "journal confirmed the selection" true (member "memory_writer" clean = `Null);
  check bool "fixture exercises negative verdicts" true (integer "not_needed_count" clean > 0);
  observed := [];
  if before then replace mismatch;
  reply := (fun body ->
    replace (if before then bytes else mismatch);
    response ~choose:(fun _ -> if before then "current_decision" else "not_needed") body);
  let output = dispatch () in
  check string "both reads must match the journal" "snapshot_mismatch"
    (text "state" (member "memory_writer" output));
  if before then (
    check int "no request for unverified facts" 0 (List.length !observed);
    check int "no assessment" 0 (integer "assessed_count" output);
    check int "withheld ordinary facts" 3 (List.length (rows "unavailable" output));
    check_selection_receipt ~config ~keeper_id ~sent:0 output)
  else check bool "deferred ordinary verdicts" true (rows "deferred" output <> []);
  check bool "no stale positive" true (rows "selected" output = []);
  check int "no stale negative" 0 (integer "not_needed_count" output);
  check bool "cannot infer absence" true (Json.to_bool (member "incomplete" output))

let test_writer_only_verified_file ~broken () =
  with_fixture ~writer:true @@ fun ~config ~meta ~keepers_dir ~keeper_id ~observed ~reply ~dispatch ->
  let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p root;
  Fs_compat.save_file_atomic_strict (Filename.concat root "approval.txt") "source bytes" |> require;
  (match Source.upsert_file_fact
     ~ordinary_facts:(fun ~keepers_dir -> Ok (snapshot ~keepers_dir ~keeper_id).facts)
     ~config ~meta ~keepers_dir ~now:(Time_compat.now ()) ~claim:"Verified file claim"
     ~source_path:"approval.txt" () with
   | Ok _ -> ()
   | Error failure -> fail (Source.write_error_to_string failure));
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let bytes = In_channel.with_open_bin path In_channel.input_all in
  let replace content = Fs_compat.save_file_atomic_strict path content |> require in
  replace (if broken then "{" else bytes ^ " ");
  if broken then (
    let writers = Option.get (Masc.Keeper_memory_writers.find ~base_path:config.base_path) in
    match Masc.Librarian_writers.write writers keeper_id ~by:Keeper ~trace:"external edit"
            (Remember { claim = "diagnostic"; category = Constraint; basis = Observed Transcript }) with
    | Unavailable (Store_stopped (Log_diverged _)) -> ()
    | _ -> fail "the altered snapshot must stop the writer");
  reply := (fun body -> replace bytes; response ~choose:(fun _ -> "current_decision") body);
  let output = dispatch () in
  let request = match !observed with [one] -> one | _ -> fail "one file request expected" in
  let questions = member "questions" request |> Json.to_assoc |> List.map fst in
  check bool "only file evidence reaches the provider" true
    (match questions with [id] -> String.starts_with ~prefix:"source:" id | _ -> false);
  check int "no stale evidence in the request" 1 (List.length (rows "candidates" (member "state" request)));
  check int "count only evaluated identities" 1 (integer "assessed_count" output);
  check_selection_receipt ~config ~keeper_id ~sent:1 output;
  check int "no unrequested verdicts" 0 (List.length (rows "deferred" output));
  let held = List.filter_map (fun row ->
    match member "id" row with `String id -> Some id | _ -> None) (rows "unavailable" output) in
  check int "each withheld or newly visible ID reported once" 3 (List.length held);
  check int "distinct ordinary IDs" 3 (List.length (List.sort_uniq String.compare held));
  check string "independent file decision is delivered" "source_bound_current_memory"
    (text "store" (member "current" (List.hd (rows "selected" output))));
  let writer = member "memory_writer" output in
  if broken then (
    check string "writer failure survives a read error" "store_stopped_log_diverged" (text "stop" writer);
    check bool "store error retained" true
      (List.exists (fun row -> text "kind" row = "current_store_unavailable") (rows "unavailable" output)))
  else check string "restoring the bytes cannot certify the first read" "snapshot_mismatch"
    (text "state" writer);
  check bool "incomplete ordinary evidence" true (Json.to_bool (member "incomplete" output))

let test_unavailable ~enabled ~excluded () =
  with_fixture ~enabled ~excluded @@ fun ~config:_ ~meta:_ ~keepers_dir:_ ~keeper_id:_ ~observed ~reply:_ ~dispatch ->
  let output=dispatch () in
  check string "policy unavailable, not empty relevance result" "unavailable" (text "status" output);
  check bool "absence not established" true (member "incomplete" output=`Bool true);
  check int "no content sent" 0 (List.length !observed)
let test_undurable_selection_never_dispatches () =
  with_fixture @@ fun ~config ~meta:_ ~keepers_dir:_ ~keeper_id ~observed ~reply:_ ~dispatch ->
  let journal=Filename.concat (Filename.concat (Masc.Workspace.keepers_runtime_dir config) keeper_id)
    "memory-selection-evaluations.jsonl" in
  Fs_compat.mkdir_p journal;
  let output=dispatch () in
  check int "failed durable request blocks provider" 0 (List.length !observed);
  check string "unretained projection remains unavailable" "unavailable" (text "status" output);
  check bool "no current evidence delivered" true (rows "selected" output=[]);
  check bool "failure does not establish absence" true (member "incomplete" output=`Bool true)
let test_malformed_answer () =
  with_fixture @@ fun ~config:_ ~meta:_ ~keepers_dir:_ ~keeper_id:_ ~observed ~reply ~dispatch ->
  reply:=(fun _ -> `OK,"{\"model\":\"fixture\",\"answers\":{}}");
  let output=dispatch () in
  check int "one actual HTTP request" 1 (List.length !observed);
  check int "missing answers are not successful absence" 3 (List.length (rows "deferred" output));
  check int "no irrelevant verdict invented" 0 (integer "not_needed_count" output);
  check bool "explicit incomplete" true (member "incomplete" output=`Bool true)
type source_mutation =
  | Unchanged
  | Bytes_changed
  | Claim_replaced
  | Other_table
  | Other_table_during_recheck
let test_source_freshness mode () =
  let module Events = Masc.Keeper_memory_commit_notifications in
  with_fixture @@ fun ~config ~meta ~keepers_dir ~keeper_id ~observed ~reply ~dispatch ->
  let root=Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p root;
  let host_path=Filename.concat root "approval.txt" in
  Fs_compat.save_file_atomic_strict host_path "original source bytes" |> require;
  let write_path source_path claim =
    match Source.upsert_file_fact
      ~ordinary_facts:(fun ~keepers_dir -> Ok (snapshot ~keepers_dir ~keeper_id).facts)
      ~config ~meta ~keepers_dir ~now:(Time_compat.now ()) ~claim ~source_path () with
    | Ok _ -> Ok ()
    | Error failure -> Error (Source.write_error_to_string failure) in
  let write claim = write_path "approval.txt" claim in
  write "Original file-bound approval statement" |> require;
  Eio.Switch.run @@ fun sw ->
  let start_other_table () =
    let elsewhere = Filename.concat config.base_path "different-config" in
    Masc_test_deps.with_process_env Env_config_core.config_dir_env_key (Some elsewhere)
      (fun () ->
         ignore (Masc.Keeper_memory_writers.start ~sw ~config
           ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
           ~start_turn_log:(fun _ -> Error "selection must not start a writer")))
  in
  let arm_recheck_replace = ref false in
  let stop_events =
    Events.subscribe (fun event ->
      if !arm_recheck_replace
         && event.Events.store = Events.Source_bound
         && String.equal event.keeper_id keeper_id
      then (
        arm_recheck_replace := false;
        start_other_table ()))
  in
  Fun.protect ~finally:stop_events @@ fun () ->
  let mutation=ref (Ok ()) in
  reply:=(fun body ->
    mutation:=(match mode with
      | Unchanged -> Ok ()
      | Bytes_changed -> Fs_compat.save_file_atomic_strict host_path "changed bytes"
      | Claim_replaced -> write "Replacement claim over exactly the same bytes"
      | Other_table ->
        start_other_table ();
        Ok ()
      | Other_table_during_recheck ->
        let extra_path = Filename.concat root "extra.txt" in
        Result.bind (Fs_compat.save_file_atomic_strict extra_path "extra source bytes") (fun () ->
          Result.bind (write_path "extra.txt" "Extra file-bound claim") (fun () ->
            Result.map (fun () -> arm_recheck_replace := true)
              (Fs_compat.save_file_atomic_strict host_path "changed bytes"))));
    response ~choose:(fun _ -> "current_decision") body);
  let output=dispatch () in
  require !mutation;
  let request=match !observed with [request] -> request | _ -> fail "one request expected" in
  check int "source and ordinary identities are all judged" 4
    (List.length (rows "candidates" (member "state" request)));
  let source_selected=List.filter (fun row -> text "store" (member "current" row)="source_bound_current_memory") (rows "selected" output) in
  match mode with
  | Unchanged ->
    check int "verified source is delivered separately from ordinary identity" 1 (List.length source_selected);
    let fact=member "current_fact" (member "current" (List.hd source_selected)) in
    check string "exact verified source checksum" ("sha256:" ^ sha "original source bytes") (text "source_sha256" fact);
    check string "current source claim preserved" "Original file-bound approval statement" (text "claim" fact);
    check bool "verified selection complete" true (member "incomplete" output=`Bool false);
    let events=match Masc.Keeper_memory_os_events.read ~keepers_dir ~keeper_id with
      | Ok rows -> rows | Error _ -> fail "events unreadable" in
    check int "source-bound result does not manufacture ordinary Retrieved identity" 3 (List.length events)
  | Other_table | Other_table_during_recheck ->
    check bool "recheck table switch actually fired" false !arm_recheck_replace;
    check int "no answer about the previous table" 0 (List.length (rows "selected" output));
    check string "previous writer status withheld" "writer_changed" (text "state" (member "memory_writer" output));
    check int "all old verdicts withheld" 4 (List.length (rows "deferred" output));
    check bool "the new owner has not been assessed" true (member "incomplete" output = `Bool true);
    check bool "no superseded snapshot advertised" true (member "snapshot_revision" output = `Null);
    check bool "memory_store_changed reported" true
      (List.exists (fun row -> text "kind" row = "memory_store_changed") (rows "unavailable" output));
    check bool "no superseded newly visible candidates leaked" false
      (List.exists (fun row -> text "kind" row = "unassessed_current_candidate") (rows "unavailable" output))
  | Bytes_changed | Claim_replaced ->
    check int "changed source claim cannot be delivered from old decision" 0 (List.length source_selected);
    check bool "changed file or same-byte claim is unresolved" true (member "incomplete" output=`Bool true);
    check bool "old selected source witness becomes deferred" true
      (List.exists (fun row -> text "kind" row="evidence_changed") (rows "deferred" output))
let test_source_read_failure () =
  if Unix.geteuid ()=0 then skip ();
  with_fixture @@ fun ~config ~meta ~keepers_dir ~keeper_id ~observed ~reply:_ ~dispatch ->
  let root=Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p root;
  let host_path=Filename.concat root "unreadable.txt" in
  Fs_compat.save_file_atomic_strict host_path "private fixture bytes" |> require;
  (match Source.upsert_file_fact
    ~ordinary_facts:(fun ~keepers_dir -> Ok (snapshot ~keepers_dir ~keeper_id).facts)
    ~config ~meta ~keepers_dir ~now:(Time_compat.now ()) ~claim:"UNVERIFIABLE_SOURCE_CLAIM"
    ~source_path:"unreadable.txt" () with
   | Ok _ -> () | Error failure -> fail (Source.write_error_to_string failure));
  Unix.chmod host_path 0o000;
  let output=Fun.protect ~finally:(fun () -> Unix.chmod host_path 0o600) (fun () -> dispatch ()) in
  check bool "unavailable source is not an empty successful search" true (member "incomplete" output=`Bool true);
  check bool "source failure explicitly retained" true (rows "unavailable" output<>[]);
  List.iter (fun request -> check bool "unverified source body never enters evaluator" false
    (String_util.contains_substring (Yojson.Safe.to_string request) "UNVERIFIABLE_SOURCE_CLAIM")) !observed
let test_policy_revoked_during_judgment () =
  with_fixture @@ fun ~config:_ ~meta:_ ~keepers_dir:_ ~keeper_id:_ ~observed ~reply ~dispatch ->
  reply:=(fun body ->
    let policy=Runtime_typesafeai_policy.current () in
    Runtime_typesafeai_policy.publish {policy with workspace_memory_selection_enabled=false};
    response ~choose:(fun _ -> "current_decision") body);
  let output=dispatch () in
  check int "one judgment before revocation" 1 (List.length !observed);
  check int "revoked selection does not publish facts" 0 (integer "selected_count" output);
  check int "all choices are deferred after policy revocation" 3 (List.length (rows "deferred" output));
  check bool "policy change is explicit" true
    (List.for_all (fun row -> text "kind" row="selection_policy_changed") (rows "deferred" output))

(* An endpoint that accepts the selection request and never answers. The
   dispatch context's clock must reach the evaluation IO and end that request
   at the HTTP request timeout; without it the tool call never returns. The
   context gets a mock clock that is moved past any request timeout until the
   call returns, and a real-time guard fails the test instead of hanging it. *)
let far_past_any_request_timeout = 1e6
let real_time_guard_seconds = 10.0

let test_stalled_endpoint_ends_at_the_turn_clock () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let net=Eio.Stdenv.net env and real_clock=Eio.Stdenv.clock env in
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_context.with_test_env ~net ~clock:real_clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  Masc_http_client.with_scoped_pool ~sw ~env @@ fun () ->
  let base_path=Filename.temp_dir "memory-select-stalled-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key (Some base_path) @@ fun () ->
  Masc_test_deps.with_process_env Env_config_core.config_dir_env_key (Some (Filename.concat base_path "config")) @@ fun () ->
  Config_dir_resolver.reset ();
  Fun.protect ~finally:Config_dir_resolver.reset @@ fun () ->
  let capture=fixture_capture () in
  let keeper_id=text "keeper_id" capture in
  let meta=Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String keeper_id;
    "trace_id",`String "selection-stalled-fixture"]) |> require in
  let config=Masc.Workspace.default_config base_path in
  let keepers_dir=Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  restore ~keepers_dir ~keeper_id capture;
  let socket=Eio.Net.listen net ~sw ~backlog:4 ~reuse_addr:true
    (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port=match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port | _ -> fail "stalled endpoint has no TCP port" in
  let accepted,accept=Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let _held=Eio.Net.accept ~sw socket in
    Eio.Promise.resolve accept ();
    Eio.Fiber.await_cancel ());
  let key="MASC_TEST_MEMORY_SELECT_STALLED_KEY" in
  Masc_test_deps.with_process_env key (Some "synthetic-stalled-key") @@ fun () ->
  Masc_test_deps.with_typesafeai_policy
    {(Masc_test_deps.shipped_typesafeai ()) with lane_enabled=true;workspace_memory_selection_enabled=true;
      excluded_keepers=[];
      destinations=({Runtime_schema.endpoint=Printf.sprintf "http://127.0.0.1:%d/evaluate" port;
                     model="fixture";api_key_env=key},[])} @@ fun () ->
  let clock=Eio_mock.Clock.make () in
  let context : Dispatch.context =
    {config;meta;publication_recovery={provider=Masc.Keeper_publication_recovery_availability.non_runtime_provider;keeper_name=keeper_id};
     ctx_work=Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"test";
     source_context=None; execution_scope=None;
     turn_sandbox_factory=None;sw=Some sw;
     clock=Some (clock :> float Eio.Time.clock_ty Eio.Resource.t);proc_mgr=None;net=Some net;
     mcp_session_id=None;continuation_channel=None;gate_context=None;
     turn_ref=Some (Ids.Turn_ref.make ~trace_id:"selection-stalled-fixture" ~absolute_turn:1);
     gate_grant=None;tool_use_id=None;trace_id=None;result_projection=None; capability_surface=Masc_test_deps.keeper_capability_surface ()} in
  let descriptor=match Dispatch.descriptor_for_internal "keeper_memory_select" with
    | Some descriptor -> descriptor | None -> fail "registered selection descriptor missing" in
  let args=`Assoc ["purpose",`String "Distinguish E17 and E18 approval policy scopes."] in
  let dispatched=Eio.Fiber.fork_promise ~sw (fun () -> Dispatch.handle context ~descriptor ~args) in
  Eio.Time.with_timeout_exn real_clock real_time_guard_seconds (fun () ->
    Eio.Promise.await accepted;
    (* The request timeout's watcher registers its sleep at an unknown point
       after the request starts; keep moving the clock until it has fired. *)
    let rec push () =
      if not (Eio.Promise.is_resolved dispatched) then begin
        Eio_mock.Clock.set_time clock (Eio.Time.now clock +. far_past_any_request_timeout);
        Eio.Time.sleep real_clock 0.05;
        push ()
      end in
    push ());
  (match Eio.Promise.await_exn dispatched with
   | Some _ -> () | None -> fail "descriptor dispatch did not handle memory selection");
  let journal=Filename.concat (Filename.concat (Masc.Workspace.keepers_runtime_dir config) keeper_id)
    "memory-selection-evaluations.jsonl" in
  let statuses=match Fs_compat.load_file_opt journal with
    | None -> []
    | Some contents -> String.split_on_char '\n' contents
      |> List.filter (fun line -> String.trim line <> "")
      |> List.map (fun line -> text "status" (Yojson.Safe.from_string line)) in
  check (list string) "the stalled request ended as a provider failure"
    ["started"; "provider_failed"]
    (List.filter (fun status -> List.mem status ["started"; "provider_failed"; "response_received"; "cancelled"])
       statuses)

let () = run "personal memory select descriptor HTTP"
  ["selection",[
    test_case "managed request context preserves exact consumer evidence" `Quick
      test_managed_request_context_preserves_exact_evidence;
    test_case "missing owner context never reaches evaluation" `Quick
      test_missing_request_context_never_evaluates;
    test_case "full grouped witnesses produce compact current roles" `Quick (test_grouped_sources_and_compact_results ~limited:false);
    test_case "result limit follows semantic selection" `Quick (test_grouped_sources_and_compact_results ~limited:true);
    test_case "negative verdict invalidated by current retirement" `Quick (test_negative_or_readded_evidence_changes ~readd:false);
    test_case "identical readd cannot reuse selected incarnation" `Quick (test_negative_or_readded_evidence_changes ~readd:true);
    test_case "standalone selection is marked" `Quick test_writer_not_started;
    test_case "verified file alone goes to the provider" `Quick (test_writer_only_verified_file ~broken:false);
    test_case "failed read preserves writer stop and file verdict" `Quick (test_writer_only_verified_file ~broken:true);
    test_case "unchecked ordinary facts never reach the provider" `Quick (test_writer_same_revision ~before:true);
    test_case "a changed file invalidates negative verdicts" `Quick (test_writer_same_revision ~before:false);
    test_case "selection opt-in off never dispatches" `Quick (test_unavailable ~enabled:false ~excluded:false);
    test_case "Keeper exclusion never dispatches" `Quick (test_unavailable ~enabled:true ~excluded:true);
    test_case "verified file-bound claim preserves its source identity" `Quick (test_source_freshness Unchanged);
    test_case "a new table with another store withholds all decisions" `Quick (test_source_freshness Other_table);
    test_case "a table switch during recheck leaks no superseded candidates" `Quick (test_source_freshness Other_table_during_recheck);
    test_case "source bytes changed during HTTP cannot publish" `Quick (test_source_freshness Bytes_changed);
    test_case "same-byte claim replacement cannot publish old decision" `Quick (test_source_freshness Claim_replaced);
    test_case "unreadable source is withheld and remains unresolved" `Quick test_source_read_failure;
    test_case "policy revoked during HTTP prevents publication" `Quick test_policy_revoked_during_judgment;
    test_case "undurable request cannot dispatch or publish" `Quick test_undurable_selection_never_dispatches;
    test_case "malformed provider answer remains unresolved" `Quick test_malformed_answer;
    test_case "a stalled endpoint ends at the turn clock" `Quick test_stalled_endpoint_ends_at_the_turn_clock]]
