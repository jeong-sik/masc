(** Mounted private GET, a real writer and its journal. This runs beside the
    other Keeper Memory reads so it shares their route and RBAC fixture. *)

open Masc
open Alcotest
module Memory = Keeper_memory_os_types
module Log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Capture = Keeper_prompt_capture
module Json = Yojson.Safe.Util

let required = function Ok result -> result | Error _ -> fail "fixture operation failed"
let field = Json.member
let number key json = Json.to_int (field key json)
let word key json = Json.to_string (field key json)
let turn trace_id absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn
let id = Memory.memory_id_of_claim
let second = "Keep the staging deployment in region two."
let third = "Keep the staging deployment in region three."

let args ?before content =
  `Assoc (("content", `String content) ::
          (match before with None -> [] | Some name -> ["supersedes", `String (id name)]))
;;

let write config keeper trace args =
  let meta = required (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper; "trace_id", `String trace])) in
  let result = Keeper_tool_memory_write.write ~config ~meta ~args in
  result.raw_output
;;

let add_call ~config ~keeper ~ref_ ?(tool = "keeper_memory_write") ?(extras = [])
    ?(failed = false) execution_id input output =
  let observation : Tool_observation.t =
    { attribution = Agent_observation.Pathless; turn_ref = ref_; declared_progress = None } in
  let store = Dated_jsonl.open_store (Dated_jsonl.Store.at
      (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Tool_calls) in
  let trace = Ids.Turn_ref.trace_id ref_ in
  Dated_jsonl.append store
    (`Assoc (extras @
      [ "ts", `Float (Unix.gettimeofday ()); "keeper", `String keeper; "record_kind", `String "tool_call"
      ; "agent_name", `String keeper; "execution_id", `String execution_id
      ; "trace_id", `String trace; "session_id", `String trace; "turn", `Int 0
      ; "keeper_turn_id", `Int (Ids.Turn_ref.absolute_turn ref_); "planned_index", `Int 0
      ; "turn_kind", `String "direct"; "tool", `String tool; "tool_use_id", `String "provider-use"
      ; "tool_observation", Tool_observation.to_yojson observation
      ; "wire_outcome", `String (if failed then "error" else "ok")
      ; "input", input; "output", `String output; "result_bytes", `Int (String.length output) ]))
;;

let path keeper ref_ execution_id =
  "/api/v1/keepers/" ^ keeper ^ "/memory-replacement?"
  ^ Uri.encoded_of_query ["turn_ref", [Ids.Turn_ref.to_string ref_]; "execution_id", [execution_id]]
;;

let admitted ~config ~keeper =
  let path = Keeper_turn_log_finished.path ~config ~keeper_name:keeper in
  let reader () =
    match required (Store.read_for_scan path) with
    | Some r -> r
    | None -> fail "memory writer did not start a turn log"
  in
  let start = (reader ()).start in
  let append (line : Log.line) =
    let at_end = (reader ()).rows_end in
    (required (Store.append ~path ~at_end (line, []))).last_at
  in
  let admit ?(runtime = "native") ?(end_ = Some Log.Completed) ref_ =
    let opened = append (Opened { at = 100.; turn_ref = ref_; runtime; task = No_task;
                                  stimuli = []; baseline = start.mark }) in
    Option.iter (fun outcome ->
      (* Clocks can move backwards. The close still names the right admission. *)
      ignore (append (Closed { turn = opened; at = 99.; outcome; after = start.mark;
                               unattributed = []; own = [] }) : int)) end_
  in
  let reset () =
    ignore (append (Reset {at = 101.; cause = Unannounced; before = start.mark;
                           after = start.mark; closed_before = []}) : int)
  in
  admit, reset
;;

let capture ~config ~keeper ref_ claims =
  let facts = List.map (fun claim -> Memory.observed ~claim ~category:Fact ~now:0.
      ~origin:{kind = Authored; trace_id = Ids.Turn_ref.trace_id ref_}) claims in
  let digest = Keeper_memory_digest.compile ~keeper_id:keeper ~revision:1 ~facts in
  let blocks = match claims with
    | [] -> [Prompt_block_id.Dynamic_context, "an input without recall"]
    | _ :: _ -> [Prompt_block_id.Memory_os_recall, digest.rendered] in
  Capture.write ~config ~keeper ~trace_id:(Ids.Turn_ref.trace_id ref_)
    ~absolute_turn:(Ids.Turn_ref.absolute_turn ref_) ~ordinary_memory_ids:(Some digest.inline_memory_ids)
    ~assembly:(Keeper_context_assembly.assemble ~dynamic_context_partition:None
        ~existing_extra_system_context:None ~blocks)
;;

let compact (config : Workspace.config) keeper =
  let memory_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
  let turns_dir = Workspace.keepers_runtime_dir config in
  let at = Time_compat.now () in
  let store = required (Librarian_store.boot ~memory_dir ~turns_dir ~keeper_id:keeper ~at) in
  ignore (required (Librarian_store.compact_log store ~at) : Librarian_store.t * int)
;;

let setup ~keeper ~original config =
  let trace = "trace-" ^ keeper in
  let source = turn trace 7 in
  let request = args ~before:original second in
  let output = write config keeper trace request in
  let post = add_call ~config ~keeper ~ref_:source in
  post "change" (`String "{shortened input") output;
  source, request, output
;;

let cases ~keeper ~original ~run =
  let case name exercise =
    test_case name `Quick (fun () ->
      run (fun config fetch json ->
        let read path =
          let status, raw = fetch ~other:false path in
          check int "private read" 200 status;
          json raw
        in
        let status ?(other=false) path = fst (fetch ~other path) in
        exercise config read status))
  in
  [ case "a cancelled turn, runtime handoff, correction chain and archive"
      (fun config read status ->
        let source, _, output = setup ~keeper ~original config in
        let admit, reset = admitted ~config ~keeper in
        admit ~end_:(Some Cancelled) source;
        let next = turn "another-runtime" 1 and after = turn "another-runtime" 2 in
        admit ~runtime:"codex" ~end_:(Some Errored) next;
        admit after;
        admit (turn "another-runtime" 3);
        reset ();
        admit (turn "after-reset" 1);
        capture ~config ~keeper next [original];
        capture ~config ~keeper next [second];
        capture ~config ~keeper after [];
        let trace = Ids.Turn_ref.trace_id source in
        ignore (write config keeper trace (args ~before:second third) : string);
        let url = path keeper source "change" in
        let response = read url in
        check string "preview can be backed by a real receipt" "committed" (word "outcome" response);
        check string "original memory" (id original) (word "before" response);
        check string "immediate replacement" (id second) (word "after" response);
        check int "receipt revision survives a later edit" (number "revision" (Yojson.Safe.from_string output))
          (number "revision" response);
        check bool "no summary was retained" false (Json.to_bool (field "summary_retained" response));
        let journal = field "journal" response in
        check string "full direct evidence" "direct" (word "status" journal);
        let successor = function
          | [move] -> check string "follows the named edit" (id third) (word "target" move)
          | _ -> fail "missing or ambiguous successor"
        in
        successor (Json.to_list (field "moves" journal));
        let page = field "subsequent" response in
        check string "source cancellation is independent of a commit" "cancelled" (word "source_outcome" page);
        check string "end at reset" "reset" (word "coverage" page);
        (match Json.to_list (field "turns" page) with
         | [one; two; three] ->
           check string "admission order across a trace change" (Ids.Turn_ref.to_string next) (word "turn_ref" one);
           check string "runtime preserved" "codex" (word "runtime" one);
           check string "failure stays visible" "errored" (word "outcome" one);
           check bool "superseded preparation excluded" false (Json.to_bool (field "before" (field "assembly" one)));
           check bool "newest preparation contains replacement" true (Json.to_bool (field "after" (field "assembly" one)));
           check bool "observed absence" false (Json.to_bool (field "after" (field "assembly" two)));
           check string "no capture is a separate answer" "missing" (word "status" (field "assembly" three))
         | _ -> fail "omitted an admission or crossed a reset");
        compact config keeper;
        let folded = field "journal" (read url) in
        check string "compaction loses actor attribution" "compacted" (word "status" folded);
        check int "same observed edit" (number "matched_seq" journal) (number "matched_seq" folded);
        successor (Json.to_list (field "moves" folded));
        check int "permission rechecked even after a successful read" 403 (status ~other:true url);
        check int "workspace binding" 409
          (status (url ^ "&expected_base_path=%2Felsewhere&expected_masc_root=%2Felsewhere")))
  ; case "exact caller, settled output and no competing write"
      (fun config read status ->
        let source, request, output = setup ~keeper ~original config in
        let post = add_call ~config ~keeper ~ref_:source in
        let url = path keeper source in
        let expect execution result = check string execution result (word "outcome" (read (url execution))) in
        post "original" request output;
        expect "original" "committed";
        post "other-claim" (args ~before:original third) output;
        expect "other-claim" "unconfirmed";
        post "other-target" (args ~before:third second) output;
        expect "other-target" "unconfirmed";
        post ~extras:["truncated_to", `Int 1] "truncated" request output;
        expect "truncated" "unconfirmed";
        post "duplicate-key" request ("{\"ok\":true," ^ String.sub output 1 (String.length output - 1));
        expect "duplicate-key" "unconfirmed";
        post ~failed:true "not-success" request output;
        expect "not-success" "unconfirmed";
        let repeat = write config keeper (Ids.Turn_ref.trace_id source) request in
        post "repeat" request repeat;
        expect "repeat" "unchanged";
        let stale = args ~before:original third in
        post ~failed:true "recheck" stale (write config keeper (Ids.Turn_ref.trace_id source) stale);
        expect "recheck" "refused";
        check int "duplicate query key refused" 400 (status (url "change" ^ "&execution_id=change"));
        check int "different turn" 409 (status (path keeper (turn "other" 7) "change"));
        post ~tool:"keeper_memory_retract" "wrong-tool" request output;
        check int "different operation" 409 (status (url "wrong-tool"));
        check int "no retained call" 404 (status (url "absent"));
        post "change" request output;
        check int "no first-row wins" 409 (status (url "change")))
  ; case "reobserving an existing successor still accounts for every dependent"
      (fun config read _ ->
        let trace = "trace-" ^ keeper in
        let source = turn trace 8 in
        let tool = write config keeper trace in
        ignore (tool (args second) : string);
        let derived = `Assoc ["content", `String "use the previous endpoint";
                              "rule_id", `String "fixture";
                              "premise_ids", `List [`String (id original)]] in
        check bool "derivation accepted" true
          (Json.to_bool (field "ok" (Yojson.Safe.from_string (tool derived))));
        let request = args ~before:original second in
        let output = tool request in
        let post = add_call ~config ~keeper ~ref_:source in
        post "reuse" request output;
        let answer name = read (path keeper source name) in
        let result = answer "reuse" in
        check string "existing fact touched" "reobserved" (word "disposition" result);
        check int "derived fact invalidated" 1 (number "invalidated" result);
        check string "same support loss" "direct" (word "status" (field "journal" result));
        let change key value name =
          let fields = Json.to_assoc (Yojson.Safe.from_string output) in
          let replaced = `Assoc ((key, value) :: List.remove_assoc key fields) in
          post name request (Yojson.Safe.to_string replaced);
          answer name
        in
        check string "omitted dependent" "unconfirmed"
          (word "outcome" (change "support_invalidations" (`List []) "missing-dependent"));
        check string "duplicate removal" "unconfirmed"
          (word "outcome" (change "removed_memory_ids"
            (`List [`String (id original); `String (id original)]) "duplicate-removal"));
        let contradicted = change "working_state_retained" (`Bool true) "summary-conflict" in
        check string "summary cannot be inferred from the later snapshot" "conflict"
          (word "status" (field "journal" contradicted)))
  ; case "removal followed by identical text does not restore the old chain"
      (fun config read _ ->
        let source, _, _ = setup ~keeper ~original config in
        let trace = Ids.Turn_ref.trace_id source in
        let meta = required (Masc_test_deps.meta_of_json_fixture
          (`Assoc ["name", `String keeper; "trace_id", `String trace])) in
        let retract = Keeper_tool_memory_write.retract ~config ~meta
          ~args:(`Assoc ["memory_id", `String (id second); "reason", `String "expired"]) in
        check bool "retracted" true (Json.to_bool (field "ok" (Yojson.Safe.from_string retract.raw_output)));
        ignore (write config keeper trace (args second) : string);
        ignore (write config keeper trace (args ~before:second third) : string);
        let journal = field "journal" (read (path keeper source "change")) in
        check string "matching first edit" "direct" (word "status" journal);
        check bool "retraction is terminal" true (number "removed_at" journal < number "through_seq" journal);
        check bool "new lifetime cannot provide a successor" true (Json.to_list (field "moves" journal) = []))
  ; case "cycles and mismatched traces cannot establish a path"
      (fun config read _ ->
        let source, request, output = setup ~keeper ~original config in
        let other = turn "another-trace" 7 in
        add_call ~config ~keeper ~ref_:other "other" request output;
        let history turn name = field "journal" (read (path keeper turn name)) in
        check string "same revision with another trace" "conflict" (word "status" (history other "other"));
        ignore (write config keeper (Ids.Turn_ref.trace_id source) (args ~before:second original) : string);
        check string "A to B to A" "conflict" (word "status" (history source "change")))
  ; case "an invalid admission order or missing journal cannot become negative evidence"
      (fun config read _ ->
        let source, _, _ = setup ~keeper ~original config in
        let admit, _ = admitted ~config ~keeper in
        admit source;
        admit ~end_:None (turn "open" 1);
        admit (turn "unexpected" 1);
        let url = path keeper source "change" in
        let state = field "subsequent" (read url) in
        check string "do not skip over overlapping admissions" "overlap" (word "coverage" state);
        let keepers_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
        let journal = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper in
        Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 journal
          (fun file -> output_string file "{broken}\n");
        let result = read url in
        check string "receipt survives a gap" "committed" (word "outcome" result);
        check string "unreadable later record" "unavailable" (word "status" (field "journal" result)))
  ; case "page continuation fixes the end and refuses another log"
      (fun config read status ->
        let source, _, _ = setup ~keeper ~original config in
        let admit, _ = admitted ~config ~keeper in
        admit source;
        let limit = Capture.default_index_limit in
        for i = 1 to limit + 1 do admit (turn "history" i) done;
        let url = path keeper source "change" in
        let page url = field "subsequent" (read url) in
        let first = page url in
        let next = url ^ "&cursor=" ^ Uri.pct_encode (word "next" first) in
        admit (turn "history" (limit + 2));
        let last = page next in
        check string "reached original end" "complete" (word "coverage" last);
        check (list string) "exclude concurrent append" [Ids.Turn_ref.to_string (turn "history" (limit + 1))]
          (List.map (word "turn_ref") (Json.to_list (field "turns" last)));
        let log = Keeper_turn_log_finished.path ~config ~keeper_name:keeper in
        let bytes = In_channel.with_open_bin log In_channel.input_all in
        let start = Option.get (required (Store.read_start log)) in
        let new_start = Keeper_turn_log_codec.to_json
            (Log_started {id = Log.Log_id.fresh (); at = start.at; mark = start.mark}) in
        let tail = String.index bytes '\n' in
        required (Fs_compat.save_file_atomic_strict log
          (Yojson.Safe.to_string new_start ^ String.sub bytes tail (String.length bytes - tail)));
        check int "no cursor reuse after replacement" 409 (status next))
  ]
;;
