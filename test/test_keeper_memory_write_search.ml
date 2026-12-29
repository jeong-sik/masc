open Test_keeper_memory_write_fixture

module Runtime = Masc.Keeper_tool_memory_runtime
module Current = Masc.Keeper_memory_os_current

let with_history_search ~checkpoint_texts ~current_texts check =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-search" in
  let user text =
    Agent_core.Types.make_message ~role:Agent_core.Types.User [ Agent_core.Types.Text text ]
  in
  let persist trace texts =
    let session =
      Masc.Keeper_context_runtime.create_session
        ~session_id:trace
        ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
    in
    List.iteri
      (fun index text ->
         let turn_ref = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:(index + 1) in
         Masc.Keeper_context_runtime.persist_message
           ~keeper_name:trace ~turn_ref ~source:Masc.Keeper_types_support.Direct_user session (user text);
         Masc.Keeper_context_runtime.persist_message
           ~keeper_name:trace ~turn_ref ~source:Masc.Keeper_types_support.Direct_assistant session
           (Agent_core.Types.make_message ~role:Agent_core.Types.Assistant
              [ Agent_core.Types.Text "Recorded." ]))
      texts;
    if texts <> [] then
      Alcotest.(check int) "all fixture messages remain in History"
        (2 * List.length texts)
        (In_channel.with_open_bin
           (Masc.Keeper_types_support.keeper_history_path config trace)
           (fun input -> List.length (In_channel.input_lines input)))
  in
  persist (Keeper_id.Trace_id.to_string meta.runtime.trace_id) current_texts;
  let ctx_work =
    List.fold_left
      (fun context text -> Masc.Keeper_context_runtime.append context (user text))
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      checkpoint_texts
  in
  let search ?(limit = 10) query =
    let result =
      Runtime.keeper_memory_search_json
        ~config ~meta ~ctx_work
        ~args:(`Assoc [ "source", `String "history"; "query", `String query; "limit", `Int limit ])
      |> Yojson.Safe.from_string
    in
    Alcotest.(check bool) "a clean search has no read-error warning"
      true (Yojson.Safe.Util.member "history_read_errors" result = `Null);
    match_texts result
  in
  check search
;;

let history_search_prefix =
  "The warehouse migration checklist records the database, region, approval, and rollback prerequisites before the final endpoint setting: "
;;

let test_history_search_preserves_distinct_message_endings () =
  let checkpoint_text = history_search_prefix ^ "checkpoint-east" in
  let current_text = history_search_prefix ^ "current-west" in
  with_history_search ~checkpoint_texts:[ checkpoint_text ]
    ~current_texts:[ current_text ]
  @@ fun search ->
  Alcotest.(check (list string))
    "different messages from both stores survive a shared prefix"
    (List.sort String.compare [ checkpoint_text; current_text ])
    (List.sort String.compare (search "warehouse"));
  Alcotest.(check (list string))
    "current history remains searchable by its distinct ending"
    [ current_text ] (search "current-west")
;;

let test_history_search_deduplicates_identical_messages () =
  let text = history_search_prefix ^ "shared-endpoint" in
  with_history_search ~checkpoint_texts:[ text ] ~current_texts:[ text ]
  @@ fun search ->
  Alcotest.(check (list string))
    "the same complete message appears once across stores"
    [ text ] (search "shared-endpoint")
;;

let test_history_search_excludes_runtime_context () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-provenance" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let user ?(origin=Agent_core.Types.Conversation) ~metadata text =
    Agent_core.Types.make_message ~origin ~role:Agent_core.Types.User ~metadata
      [ Agent_core.Types.Text text ]
  in
  let carriers location =
    List.map (fun origin -> user ~origin ~metadata:[]
      ("history-provenance runtime-context-only-sentinel " ^ location))
      Agent_core.Types.[System_context; Historical_system_context;
        Recovery_instruction; Tool_result_followup; Agent_instruction]
  in
  let ordinary location =
    user ~metadata:[ "unrelated", `String "preserve user text" ]
      ("history-provenance ordinary " ^ location)
  in
  let ctx_work =
    List.fold_left Masc.Keeper_context_runtime.append
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      (ordinary "checkpoint" :: carriers "checkpoint")
  in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  List.iteri
    (fun index message ->
       Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
         ~turn_ref:(Ids.Turn_ref.make ~trace_id ~absolute_turn:(index + 1))
         ~source:Masc.Keeper_types_support.Direct_user session message)
    (ordinary "disk" :: carriers "disk");
  let malformed_metadata =
    match Masc.Keeper_context_core.message_to_json
            (user ~metadata:[] "history-provenance runtime-context-only-sentinel malformed") with
    | `Assoc fields -> `Assoc (("metadata", `List []) :: fields)
    | _ -> Alcotest.fail "message serializer returned a non-object"
  in
  Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600
    (Masc.Keeper_types_support.keeper_history_path config trace_id)
    (fun output ->
       List.iter (fun json -> output_string output (Yojson.Safe.to_string json ^ "\n"))
         (malformed_metadata :: List.map (fun origin ->
           match Masc.Keeper_context_core.message_to_json (user ~metadata:[] "invalid stored origin") with
           | `Assoc fields -> `Assoc (("origin", origin) :: List.remove_assoc "origin" fields)
           | _ -> Alcotest.fail "message serializer returned a non-object")
           [`String "unknown"; `Null]));
  List.iter
    (fun source ->
       let search query =
         Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
           ~args:(`Assoc [ "source", `String source; "query", `String query ])
         |> Yojson.Safe.from_string
       in
       let result = search "history-provenance" in
       Alcotest.(check (list string))
         "only user text is searchable from checkpoint and disk"
         [ "history-provenance ordinary checkpoint"; "history-provenance ordinary disk" ]
         (List.sort String.compare (match_texts result));
       Alcotest.(check int) "invalid provenance and malformed metadata are reported" 3
         (int_field "unreadable_rows" (json_field "history_read_errors" result));
       Alcotest.(check (list string)) "context alone cannot become a history match" []
         (match_texts (search "runtime-context-only-sentinel")))
    [ "history"; "all" ]
;;

let history_search_noise count =
  List.init count (fun index -> Printf.sprintf "Routine deployment note %d" index)
;;

let check_retained_history_match ~checkpoint_texts ~current_texts () =
  with_history_search ~checkpoint_texts ~current_texts
  @@ fun search ->
  Alcotest.(check (list string)) "the retained matching message is searchable"
    [ "Migration prerequisite: amber database" ]
    (search ~limit:1 "amber");
  Alcotest.(check (list string)) "an absent query has no matches"
    [] (search "absent-query")
;;

let test_history_complete_query_outranks_retained_fragments () =
  let exact = "alpha tuesday exact decision" in
  let fragments =
    List.init 30 (fun index ->
      Printf.sprintf "alpha deployment note %d for tuesday" index)
  in
  (* [exact] is written first, so it sits behind every fragment in the
     newest-first retained scan. The complete-query tier must still reach it
     before [limit] is allowed to admit a fragment. *)
  with_history_search ~checkpoint_texts:[]
    ~current_texts:(exact :: fragments)
  @@ fun search ->
  Alcotest.(check (list string))
    "a retained complete-query match outranks newer fragment matches"
    [ exact ]
    (search ~limit:1 "alpha tuesday")
;;

let test_history_search_limits_distinct_matches () =
  with_history_search ~checkpoint_texts:[]
    ~current_texts:
      ([ "amber database"; "amber cluster" ] @ List.init 12 (fun _ -> "amber database"))
  @@ fun search ->
  Alcotest.(check (list string)) "duplicate messages do not fill the result limit"
    [ "amber cluster"; "amber database" ]
    (List.sort String.compare (search ~limit:2 "amber"))
;;

let test_history_search_order () =
  with_history_search
    ~checkpoint_texts:[ "amber checkpoint older"; "amber checkpoint newer" ]
    ~current_texts:[ "amber current older"; "amber current newer"; "amber checkpoint newer" ]
  @@ fun search ->
  Alcotest.(check (list string)) "each source is newest-first, with exact cross-source duplicates removed"
    [ "amber checkpoint newer"; "amber checkpoint older"
    ; "amber current newer"; "amber current older"
    ]
    (search ~limit:4 "amber");
  Alcotest.(check (list string)) "the caller limit applies to the selected result order"
    [ "amber checkpoint newer"; "amber checkpoint older"; "amber current newer" ]
    (search ~limit:3 "amber");
  Alcotest.(check (list string))
    "history still needs every term: one shared term is not a match"
    []
    (search "amber gamma")
;;

(* The turn read the end of its saved history only. *)
let test_history_search_goes_on_before_the_messages_the_turn_read () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-tail" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let session_dir = Masc.Keeper_types_support.keeper_session_dir config trace_id in
  Closed_turns_fixture.save ~keeper_name:meta.name ~session_dir ~session_id:trace_id
    (Closed_turns_fixture.exchanges ~session_id:trace_id 3)
    [ 2; 4; 6 ];
  let history =
    match
      Masc.Keeper_turn_history.load ~keeper_name:meta.name ~session_dir ~session_id:trace_id ~from:4
    with
    | Ok history -> history
    | Error error ->
      Alcotest.fail (Masc.Keeper_checkpoint_store.checkpoint_load_error_to_string error)
  in
  Alcotest.(check int) "the turn read the last exchange" 4
    (Masc.Keeper_turn_history.first_message history);
  let ctx_work = Masc.Keeper_context_runtime.context_of_turn_history history in
  let search ~limit query =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
      ~args:(`Assoc [ "source", `String "history"; "query", `String query; "limit", `Int limit ])
    |> Yojson.Safe.from_string
  in
  Alcotest.(check (list string)) "the whole saved history is searched, newest first"
    [ "saved question 3"; "saved question 2"; "saved question 1" ]
    (match_texts (search ~limit:10 "saved question"));
  Alcotest.(check (list string)) "up to the limit"
    [ "saved question 3"; "saved question 2" ]
    (match_texts (search ~limit:2 "saved question"));
  Sys.remove (Masc.Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:trace_id);
  let unread = search ~limit:10 "question 1" in
  let open Yojson.Safe.Util in
  Alcotest.(check (list string)) "a message that could not be read is not found" []
    (match_texts unread);
  Alcotest.(check bool) "the answer says what was not read" true
    (member "saved_history" (member "history_read_errors" unread) <> `Null);
  Alcotest.(check bool) "and does not say that nothing matches" true
    (member "no_match" unread = `Null)
;;

(* What was said is in two files: the conversation in one, and what the Keeper
   wrote in turns of its own in the other. *)
let test_history_search_says_who_said_it () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-authors" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let turn absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  let persist absolute_turn source role text =
    Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
      ~turn_ref:(turn absolute_turn) ~source session
      (Agent_core.Types.make_message ~role [ Agent_core.Types.Text text ])
  in
  persist 1 Masc.Keeper_types_support.Direct_user Agent_core.Types.User "amber question";
  persist 1 Masc.Keeper_types_support.Direct_assistant Agent_core.Types.Assistant "cedar answer";
  Masc.Keeper_context_runtime.persist_tool_observation ~keeper_name:meta.name
    ~turn_ref:(turn 2) session ~tool_name:"birch" ~outcome:Tool_result.Ok;
  persist 2 Masc.Keeper_types_support.Internal_assistant Agent_core.Types.Assistant "maple note";
  let said source query =
    let answer =
      Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
        ~args:(`Assoc [ "source", `String source; "query", `String query ])
      |> Yojson.Safe.from_string
    in
    let open Yojson.Safe.Util in
    Alcotest.(check bool) "every row was read" true
      (member "history_read_errors" answer = `Null);
    member "matches" answer
    |> to_list
    |> List.map (fun row -> string_field "author" row, string_field "text" row)
  in
  List.iter
    (fun source ->
       List.iter
         (fun (query, expected) ->
            Alcotest.(check (list (pair string string))) (source ^ ": " ^ query) expected
              (said source query))
         [ "amber", [ "other_side", "amber question" ]
         ; "cedar", [ "this_keeper", "cedar answer" ]
         ; "maple", [ "this_keeper", "maple note" ]
         ; "birch", []
         ])
    [ "history"; "all" ]
;;

(* A Keeper may repeat a word many times after someone said it once. Its newer
   replies do not take the place of the words they answer, nor does one that
   says the same text. An answer cut at its limit is the start of the whole
   one. *)
let test_history_search_lists_the_other_side_first () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-places" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  let user = Masc.Keeper_types_support.Direct_user, Agent_core.Types.User in
  let reply = Masc.Keeper_types_support.Direct_assistant, Agent_core.Types.Assistant in
  let own_turn = Masc.Keeper_types_support.Internal_assistant, Agent_core.Types.Assistant in
  List.iteri
    (fun index ((source, role), text) ->
       Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
         ~turn_ref:(Ids.Turn_ref.make ~trace_id ~absolute_turn:(index + 1))
         ~source session
         (Agent_core.Types.make_message ~role [ Agent_core.Types.Text text ]))
    [ user, "amber database question"
    ; user, "which database holds amber"
    ; reply, "amber database reply"
    ; reply, "amber database question"
    ; own_turn, "amber database note"
    ; own_turn, "a database note on amber"
    ];
  let search limit =
    let answer =
      Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
        ~args:
          (`Assoc
             [ "source", `String "history"
             ; "query", `String "amber database"
             ; "limit", `Int limit
             ])
      |> Yojson.Safe.from_string
    in
    Yojson.Safe.Util.(member "matches" answer |> to_list)
    |> List.map (fun row -> string_field "author" row, string_field "text" row)
  in
  let whole_answer =
    [ "other_side", "amber database question"
    ; "other_side", "which database holds amber"
    ; "this_keeper", "amber database question"
    ; "this_keeper", "amber database reply"
    ; "this_keeper", "amber database note"
    ; "this_keeper", "a database note on amber"
    ]
  in
  List.iteri
    (fun index _ ->
       let limit = index + 1 in
       Alcotest.(check (list (pair string string))) (Printf.sprintf "limit %d" limit)
         (List.take limit whole_answer) (search limit))
    whole_answer
;;

(* A clear leaves the history files, and what a guest wrote before it is not
   the next conversation's to find. A record that does not read says nothing of
   where that conversation starts, so no row of the files is given. *)
let test_history_search_stays_in_the_running_conversation () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-conversation" in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let turn absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let session =
    Masc.Keeper_context_runtime.create_session ~session_id:trace_id
      ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config)
  in
  let said absolute_turn text =
    Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
      ~turn_ref:(turn absolute_turn) ~source:Masc.Keeper_types_support.Direct_user session
      (Agent_core.Types.make_message ~role:Agent_core.Types.User [ Agent_core.Types.Text text ])
  in
  let noted absolute_turn text =
    Masc.Keeper_context_runtime.persist_message ~keeper_name:meta.name
      ~turn_ref:(turn absolute_turn) ~source:Masc.Keeper_types_support.Internal_assistant session
      (Agent_core.Types.make_message ~role:Agent_core.Types.Assistant [ Agent_core.Types.Text text ])
  in
  let search source =
    Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "source", `String source; "query", `String "harbour" ])
    |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  let place = Masc.Keeper_session_record.place ~base_path ~keeper_name:meta.name in
  Masc_test_deps.start_session_record place;
  said 1 "harbour plan of a guest";
  noted 1 "harbour note of the ended conversation";
  Masc_test_deps.clear_session_record place ~next_turn:(turn 2) ~chat_end:0;
  said 2 "harbour plan after the clear";
  noted 3 "harbour note after the clear";
  List.iter
    (fun source ->
       let found = search source in
       Alcotest.(check (list string)) "only the running conversation is searched"
         [ "harbour plan after the clear"; "harbour note after the clear" ]
         (match_texts found);
       Alcotest.(check bool) "and nothing is left unread" true
         (member "history_read_errors" found = `Null))
    [ "history"; "all" ];
  Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600
    (Masc.Keeper_session_record.path place)
    (fun output -> output_string output "{}\n");
  List.iter
    (fun source ->
       let refused = search source in
       Alcotest.(check (list string)) "a record that does not read gives no row" []
         (match_texts refused);
       Alcotest.(check bool) "the answer says why" true
         (member "conversation_start" (member "history_read_errors" refused) <> `Null);
       Alcotest.(check bool) "and does not say that nothing matches" true
         (member "no_match" refused = `Null))
    [ "history"; "all" ]
;;

let test_history_search_reports_read_errors ~malformed () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "history-read-errors" in
  let current_trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let amber = Agent_core.Types.make_message ~role:Agent_core.Types.User
      [ Agent_core.Types.Text "amber database" ] in
  let session = Masc.Keeper_context_runtime.create_session
      ~session_id:current_trace ~base_dir:(Masc.Keeper_types_support.session_base_dir_ config) in
  let persist source message =
    Masc.Keeper_context_runtime.persist_message
      ~keeper_name:meta.name
      ~turn_ref:(Ids.Turn_ref.make ~trace_id:current_trace ~absolute_turn:1)
      ~source session message
  in
  persist Masc.Keeper_types_support.Direct_user amber;
  (* The other History file stays readable, so its rows are found all the same. *)
  persist Masc.Keeper_types_support.Internal_assistant
    (Agent_core.Types.make_message ~role:Agent_core.Types.Assistant
       [ Agent_core.Types.Text "cedar note" ]);
  let path = Masc.Keeper_types_support.keeper_history_path config current_trace in
  if malformed then
    Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600 path
      (fun output -> output_string output "{invalid JSON}\n")
  else (Sys.remove path; Unix.mkdir path 0o700);
  (* The working context keeps a readable copy, so the incomplete History read
     must still surface it alongside the reported read error. *)
  let ctx_work =
    Masc.Keeper_context_runtime.append
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      amber
  in
  List.iter
    (fun source ->
       List.iter
         (fun query ->
            let result = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
                ~args:(`Assoc [ "source", `String source; "query", `String query ])
                |> Yojson.Safe.from_string in
            let open Yojson.Safe.Util in
            Alcotest.(check int) "readable matches survive an incomplete search"
              (if query = "absent-query" then 0 else 1)
              (member "match_count" result |> to_int);
            Alcotest.(check bool) "an incomplete empty search is not no_match"
              true (member "no_match" result = `Null);
            let errors = member "history_read_errors" result in
            Alcotest.(check int) "visited undecodable rows are reported"
              (if malformed then 1 else 0)
              (member "unreadable_rows" errors |> to_int);
            let unavailable = member "unavailable_traces" errors |> to_list in
            Alcotest.(check int) "unreadable files are reported by trace"
              (if malformed then 0 else 1) (List.length unavailable);
            if not malformed then
              match unavailable with
              | [ error ] ->
                Alcotest.(check string) "the failed trace is named" current_trace
                  (member "trace_id" error |> to_string);
                Alcotest.(check string) "the failure has a bounded error class" "io_error"
                  (member "error_kind" error |> to_string)
              | _ -> Alcotest.fail "missing failed trace")
         [ "absent-query"; "amber"; "cedar" ])
    [ "history"; "all" ]
;;

let test_short_acronym_search_does_not_select_word_interiors () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "short-acronym-search" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let noise = ["source revalidation"; "SRC policy"; "city notes"] in
  let useful = ["RC는 보류한다"; "RC-12 release"; "CI가 끝났다"] in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name
    (List.map fact (noise @ useful));
  let ctx_work = List.fold_left (fun context text ->
    Masc.Keeper_context_runtime.append context
      (Agent_core.Types.make_message ~role:Agent_core.Types.User [Agent_core.Types.Text text]))
      (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"") (noise @ useful) in
  List.iter (fun source ->
    let search query =
      let response = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
        ~args:(`Assoc ["query", `String query; "source", `String source; "limit", `Int 10])
        |> Yojson.Safe.from_string in
      if source <> "current" then check_no_search_selection response;
      match_texts response
    in
    let rc = search "RC" in
    Alcotest.(check bool) (source ^ " finds Korean suffixed acronym") true
      (List.mem "RC는 보류한다" rc);
    Alcotest.(check bool) (source ^ " finds punctuated release identifier") true
      (List.mem "RC-12 release" rc);
    List.iter (fun unrelated ->
      Alcotest.(check bool) (source ^ " excludes " ^ unrelated) false (List.mem unrelated rc)) noise;
    Alcotest.(check bool) (source ^ " CI excludes city") false (List.mem "city notes" (search "CI")))
    ["current"; "history"; "all"]
;;

let test_legacy_memory_time () =
  with_temp_dir @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let module Version = Masc.Keeper_memory_os_fact_version in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "legacy-clock" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let held = { (fact "amber deployment") with first_seen = 1e18; last_seen = 2e18 } in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ held ];
  let before = Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name |> Fs_compat.load_file in
  let search =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["query", `String "amber"; "source", `String "current"])
    |> Yojson.Safe.from_string
  in
  let matched = json_field "matches" search |> Yojson.Safe.Util.to_list |> List.hd in
  let version fact = Option.get (Runtime.ordinary_fact_version fact) in
  Alcotest.(check string) "claim available" held.claim (string_field "text" matched);
  Alcotest.(check string) "same id" (Types.memory_id held) (string_field "memory_id" matched);
  Alcotest.(check string) "same version" (version held) (string_field "fact_version" matched);
  let selection = Types.fact_to_tool_json held in
  List.iter (fun name ->
    Alcotest.(check bool) "search preserves unavailable date" true (json_field name matched = `Null);
    Alcotest.(check bool) "selection agrees" true (json_field name selection = `Null))
    ["first_seen"; "last_seen"];
  let later = { held with last_seen = Float.succ held.last_seen } in
  Alcotest.(check bool) "versions retain numeric time even for two absent displays" false
    (String.equal (version held) (version later));
  let module Render = Masc.Keeper_memory_os_render in
  let line = Render.render_fact held in
  Alcotest.(check int) "budget includes the actual historical row" (String.length line)
    (Render.facts_payload_bytes ~ordinary_facts:[held] ~source_lines:[]);
  Alcotest.(check string) "observation did not repair persisted times" before
    (Current.path_for_keepers_dir ~keepers_dir ~keeper_id:meta.name |> Fs_compat.load_file);
  (* Some old gmtime implementations can print a five-digit year.
     Keep previously issued versions without exposing that invalid date. *)
  let compatible first_seen last_seen =
    let fact = { held with first_seen; last_seen } in
    let fields = Version.fields ~claim:fact.claim ~category:(Types.category_to_string fact.category)
        ~basis:fact.basis ~first_seen ~memory_id:(Types.memory_id fact)
        ~origin:fact.origin.kind ~last_seen in
    let prior =
      List.map (function
        | ("first_seen" as key), _ -> key, `String (Masc_domain.iso8601_of_unix_seconds first_seen)
        | ("last_seen" as key), _ -> key, `String (Masc_domain.iso8601_of_unix_seconds last_seen)
        | pair -> pair) fields
    in
    Alcotest.(check string) "old identity still resolves"
      (Version.of_fields ~first_seen ~last_seen prior) (version fact);
    fields
  in
  let past = compatible (-0.5) 100.875 in
  Alcotest.(check bool) "valid displayed seconds unchanged" true
    (List.assoc "first_seen" past = `String (Masc_domain.iso8601_of_unix_seconds (-0.5)));
  let extended = compatible 201.5 253402300800. in
  Alcotest.(check bool) "no unsupported year in a UTC field" true
    (List.assoc "last_seen" extended = `Null)
;;

let test_search_keeps_exact_matches_in_store_order () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "search-order" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let first_match =
    { (fact "prefix alpha beta suffix") with first_seen = 100.0 }
  in
  let newer_match =
    { (fact "alpha beta newer") with first_seen = 1_000.0 }
  in
  replace_current_facts
    ~keepers_dir
    ~keeper_id:meta.name
    [ fact "alpha only"; first_match; newer_match; fact "beta before alpha" ];
  let search query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String query
           ; "source", `String "current"
           ; "limit", `Int 10
           ])
    |> Yojson.Safe.from_string
  in
  let response = search "alpha beta" in
  Alcotest.(check (list string))
    "whole-query hits keep store order, then every term, then a single term"
    [ first_match.claim; newer_match.claim; "beta before alpha"; "alpha only" ]
    (match_texts response);
  check_current_search_selection ~eligible:4 ~offset:0
    ~reasons:["whole_query"; "whole_query"; "all_terms"; "query_terms"] response;
  let browse = search "" in
  Alcotest.(check (list string)) "unfiltered browsing preserves store order"
    ["alpha only"; first_match.claim; newer_match.claim; "beta before alpha"] (match_texts browse);
  check_current_search_selection ~eligible:4 ~offset:0
    ~reasons:["unfiltered"; "unfiltered"; "unfiltered"; "unfiltered"] browse;
  match json_field "matches" response with
  | `List matches ->
    Alcotest.(check bool)
      "search emits no heuristic score"
      true
      (List.for_all
         (function
           | `Assoc fields -> Option.is_none (List.assoc_opt "score" fields)
           | _ -> false)
         matches);
    let first = List.hd matches in
    Alcotest.(check string) "ordinary match names premise-eligible store"
      "current_memory_snapshot"
      (string_field "store" first);
    Alcotest.(check string) "match exposes exact memory identity"
      (Masc.Keeper_memory_os_types.memory_id first_match)
      (string_field "memory_id" first);
    Alcotest.(check string) "match exposes observed basis" "observed"
      (string_field "kind" (json_field "basis" first));
    Alcotest.(check string) "match shows when the claim entered memory"
      (Masc_domain.iso8601_of_unix_seconds first_match.first_seen)
      (string_field "first_seen" first);
    Alcotest.(check string) "match shows when the claim was last observed again"
      (Masc_domain.iso8601_of_unix_seconds first_match.last_seen)
      (string_field "last_seen" first)
  | _ -> Alcotest.fail "expected matches array"
;;

(* A source path the caller can fix -- missing, outside the read boundary --
   is refused before any store is touched and says so with Policy_rejection;
   only a filesystem that does not answer is a dependency failure. *)
let test_search_uses_snapshot_when_ranking_cache_is_unavailable () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "unavailable-ranking-cache" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let west = "release west" and east = "another release to east" in
  let coffee = "coffee at CAFÉ" and id = "ID용 설정" and deployment = "배포 계획" in
  let claims = [west; east; coffee; id; deployment] in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name (List.map fact claims);
  let index = Masc.Keeper_memory_search_index.db_path ~keepers_dir ~keeper_id:meta.name in
  let search scope query = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["source", `String scope; "query", `String query])
      |> Yojson.Safe.from_string in
  let cases =
    ["west east", [west; east]; "café absent", [coffee]; "ID nope", [id]; "배포 없음", [deployment]] in
  let check scope =
    List.map (fun (query, expected) ->
      let result = match_texts (search scope query) in
      Alcotest.(check (list string)) query (List.sort String.compare expected)
        (List.sort String.compare result);
      result) cases in
  let baseline = List.map (fun scope -> scope, check scope) ["current"; "all"] in
  let saved = index ^ ".saved" in
  Unix.rename index saved;
  Unix.mkdir index 0o700;
  List.iter (fun (scope, expected) ->
    Alcotest.(check (list (list string))) "same ordered answers while the cache is unavailable"
      expected (check scope);
    Alcotest.(check bool) "a complete negative remains conclusive" true
      (Yojson.Safe.Util.member "no_match" (search scope "astronomy") = `Bool true))
    baseline;
  Alcotest.(check bool) "search leaves the unavailable cache in place" true (Sys.is_directory index);
  Unix.rmdir index;
  Unix.rename saved index;
  List.iter (fun (scope, expected) ->
    Alcotest.(check (list (list string))) "restored cache returns the same ranks" expected (check scope)) baseline
;;

let test_failed_memory_ranking_reports_partial_results () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "partial-ranking" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let ordinary = fact "west deployment" and accented = fact "coffee at CAFÉ" in
  let retired = fact "west legacy plan" and removed = fact "west discarded plan" in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ordinary; accented; retired; removed];
  let id = Masc.Keeper_memory_os_types.memory_id in
  supersede_tool ~config ~meta ~old:(id retired) "use the new plan";
  let retracted = retract_tool ~config ~meta
      ~args:(make_retract_args ~memory_id:(id removed) ~reason:"discarded") in
  Alcotest.(check bool) "fact entered dropped history" true
    (Yojson.Safe.Util.member "ok" (Yojson.Safe.from_string retracted.raw_output) = `Bool true);
  let search source query = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["source", `String source; "query", `String query])
      |> Yojson.Safe.from_string in
  let partial response =
    Alcotest.(check bool) "the lookup exposes its incomplete ranking" true
      (Yojson.Safe.Util.member "ranking_unavailable" response = `Bool true);
    Alcotest.(check bool) "partial coverage cannot certify absence" true
      (Yojson.Safe.Util.member "no_match" response = `Null) in
  (* SQLite FTS5 rejects a quoted expression containing NUL. Another token
     of the same legal JSON string still names a stored fact. *)
  List.iter (fun (scope, expected) ->
    let found = search scope "west x\000y" in
    partial found;
    Alcotest.(check (list string)) ("scan " ^ scope) expected (match_texts found);
    let unseen = search scope "café x\000y" in
    partial unseen;
    Alcotest.(check (list string)) "partial scan cannot recover the accented case fold" [] (match_texts unseen))
    ["current", [ordinary.claim]; "absorbed", [retired.claim]; "dropped", [removed.claim];
     "all", [ordinary.claim; retired.claim; removed.claim]];
  List.iter (fun (scope, expected) ->
    let response = search scope "west" in
    Alcotest.(check (list string)) ("healthy " ^ scope) [expected] (match_texts response);
    Alcotest.(check bool) "a healthy left store supplies complete coverage" true
      (Yojson.Safe.Util.member "ranking_unavailable" response = `Null))
    ["absorbed", retired.claim; "dropped", removed.claim];
  let healthy = search "current" "café absent" in
  Alcotest.(check (list string)) "indexed search supplies its Unicode match" [accented.claim] (match_texts healthy);
  Alcotest.(check bool) "a later healthy query has complete coverage" true
    (Yojson.Safe.Util.member "ranking_unavailable" healthy = `Null)
;;

let test_partial_ranking_current_cursor () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "partial-ranking-cursor" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name
    (List.map fact ["west alpha"; "west beta"; "unrelated"]);
  let search query ?cursor limit =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc (["source", `String "current"; "query", `String query;
                      "limit", `Int limit] @ Option.to_list (Option.map (fun c -> "cursor", c) cursor)))
    |> Yojson.Safe.from_string in
  let partial = search "west x\000y" in
  let whole = partial 10 and first = partial 1 in
  let second = partial ~cursor:(json_field "next_cursor" first) 1 in
  List.iter (fun page ->
    Alcotest.(check bool) "both pages identify partial ranking" true
      (Yojson.Safe.Util.member "ranking_unavailable" page = `Bool true);
    Alcotest.(check int) "one item per page" 1 (int_field "match_count" page))
    [first; second];
  Alcotest.(check (list string)) "cursor keeps every partial match in order"
    (match_texts whole) (match_texts first @ match_texts second);
  Alcotest.(check bool) "no cursor after the final partial match" true
    (Yojson.Safe.Util.member "next_cursor" second = `Null);
  (* Construct a cursor from the documented former page payload. The fixtures
     keep its query, ordered matches and persisted corpus fixed while changing
     only whether the previous read had complete ranking. *)
  let corpus = Masc.Snapshot_protocol.revision_of_json ~namespace:"keeper-current-memory-corpus"
      (`Assoc ["ordinary", `List (List.map Masc.Keeper_memory_os_types.fact_to_json
                            (current_facts ~keepers_dir ~keeper_id:meta.name));
               "source", `Null; "unverified_paths", `List []]) in
  (* The revision hashes the ranked answer without [fact_version]. An emitted
     ordinary match carries it (#57005), but it is read from the facts the
     corpus revision already binds, so the cursor calculation leaves it out. *)
  let ranked_answer response =
    match json_field "matches" response with
    | `List matches ->
      `List (List.map (function
        | `Assoc fields when List.mem_assoc "fact_version" fields ->
          `Assoc (List.remove_assoc "fact_version" fields)
        | other -> Alcotest.failf "expected an emitted ordinary match: %s" (Yojson.Safe.to_string other))
        matches)
    | other -> Alcotest.failf "expected a match list: %s" (Yojson.Safe.to_string other) in
  let cursor query response ~incomplete =
    let fields = ["corpus", `String corpus; "keeper", `String meta.name;
                  "workspace", `String config.base_path; "query", `String query;
                  "matches", ranked_answer response] in
    let revision = Masc.Snapshot_protocol.revision_of_json ~namespace:"keeper-current-memory-search-page"
        (`Assoc (if incomplete then fields @ ["ranking_unavailable", `Bool true] else fields)) in
    `String (Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
       (Yojson.Safe.to_string (`Assoc ["revision", `String revision; "offset", `Int 1]))) in
  let check_transition query ~incomplete =
    let answer = search query 10 in
    let continuing = search query ~cursor:(cursor query answer ~incomplete) 1 in
    Alcotest.(check (list string)) "same coverage resumes at the next match"
      (List.drop 1 (match_texts answer)) (match_texts continuing);
    let changed = search query ~cursor:(cursor query answer ~incomplete:(not incomplete)) 1 in
    Alcotest.(check string) "a change in ranking coverage alone rejects the old page"
      "stale_memory_search_cursor" (string_field "error_kind" changed) in
  check_transition "west" ~incomplete:false;
  check_transition "west x\000y" ~incomplete:true
;;

let test_only_dropped_ranking_failure_keeps_all_partial () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "partial-dropped-only" in
  let saved = write_tool ~config ~meta ~args:(make_args ~title:"" ~content:"CAFÉ") in
  let id = string_field "memory_id" (Yojson.Safe.from_string saved.raw_output) in
  let retracted = retract_tool ~config ~meta
      ~args:(make_retract_args ~memory_id:id ~reason:"discarded") in
  Alcotest.(check bool) "only the dropped store holds the fact" true
    (Yojson.Safe.Util.member "ok" (Yojson.Safe.from_string retracted.raw_output) = `Bool true);
  let search scope = Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc ["source", `String scope; "query", `String "café x\000y"])
      |> Yojson.Safe.from_string in
  List.iter (fun scope ->
    let response = search scope in
    Alcotest.(check bool) "empty peer store has complete coverage" true
      (Yojson.Safe.Util.member "no_match" response = `Bool true))
    ["current"; "absorbed"];
  Alcotest.(check bool) "dropped store could not rank" true
    (Yojson.Safe.Util.member "ranking_unavailable" (search "dropped") = `Bool true);
  let partial_reads () =
    Masc.Otel_metric_store.snapshot_named "masc_keeper_memory_search_total"
    |> List.fold_left (fun count (m : Masc.Otel_metric_store.metric) ->
      if List.assoc_opt "source" m.labels = Some "all"
         && List.assoc_opt "outcome" m.labels = Some "no_match_partial_read"
      then count +. m.value else count) 0. in
  let before = partial_reads () in
  let response = search "all" in
  Alcotest.(check (list string)) "no conclusive match in the combined answer" [] (match_texts response);
  Alcotest.(check bool) "the failing store prevents a definitive negative" true
    (Yojson.Safe.Util.member "ranking_unavailable" response = `Bool true
     && Yojson.Safe.Util.member "no_match" response = `Null);
  Alcotest.(check (float 0.)) "the observation records a partial miss" (before +. 1.) (partial_reads ())
;;

module Events = Masc.Keeper_memory_os_events

let string_list_field key json =
  match json_field key json with
  | `List items ->
    List.map
      (function
        | `String s -> s
        | _ -> Alcotest.failf "%s holds a non-string" key)
      items
  | _ -> Alcotest.failf "expected list field: %s" key
;;

(* Every ordinary fact a search returns is a retrieval of that fact,
   recorded with the query and the turn. A miss records nothing. The
   decision-log line names the same ids, so the two records agree, and counts
   the facts searched, so a miss can be told from an empty store. *)
let test_current_search_pages_all_matching_memory () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "current-pages" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let ordinary = List.init 23 (fun index -> fact (Printf.sprintf "deployment decision %02d" index)) in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name ordinary;
  let sandbox_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox_root;
  List.iter (fun index ->
    let source_path = Printf.sprintf "decision-%02d.txt" index in
    Fs_compat.save_file (Filename.concat sandbox_root source_path) "original decision";
    let written = write_tool ~config ~meta
        ~args:(make_source_args ~title:""
          ~content:(Printf.sprintf "deployment source decision %02d" index) ~source_path) in
    Alcotest.(check bool) "source fact persisted" true
      (json_field "ok" (Yojson.Safe.from_string written.raw_output) = `Bool true))
    (List.init 12 Fun.id);
  let search ?cursor ?(source = "current") ?(query = "deployment") ?(limit = 10) () =
    Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc ([ "query", `String query; "source", `String source; "limit", `Int limit ]
        @ match cursor with None -> [] | Some cursor -> [ "cursor", cursor ]))
    |> Yojson.Safe.from_string in
  let first = search () in
  Alcotest.(check int) "first page respects existing page size" 10 (int_field "match_count" first);
  let cursor = json_field "next_cursor" first in
  let rec pages offset response =
    let matches = match_texts response in
    let count = List.length matches in
    check_current_search_selection
      ~eligible:35 ~offset ~reasons:(List.init count (fun _ -> "whole_query")) response;
    if json_field "truncated" response = `Bool true then
      matches @ pages (offset + count) (search ~cursor:(json_field "next_cursor" response) ())
    else (
      (* The last page leaves the field out; [json_field] fails on a missing
         one, so read it as optional. *)
      Alcotest.(check bool) "last page has no next cursor" true
        (Yojson.Safe.Util.member "next_cursor" response = `Null);
      matches) in
  let all = pages 0 first in
  let source_snapshot = match Masc.Keeper_memory_source_current.read_for_keepers_dir
      ~keepers_dir ~keeper_id:meta.name with
    | Ok (Some snapshot) -> snapshot
    | _ -> Alcotest.fail "source snapshot missing" in
  Alcotest.(check (list string)) "every ordinary and source fact appears once in store order"
    (List.map (fun (f : Masc.Keeper_memory_os_types.fact) -> f.claim) ordinary
     @ List.map (fun (f : Masc.Keeper_memory_source_current.fact) -> f.claim) source_snapshot.facts)
    all;
  Alcotest.(check (list string)) "only emitted ordinary facts receive retrievals"
    (List.map Masc.Keeper_memory_os_types.memory_id ordinary)
    (List.map (fun (event : Events.event) -> event.memory_id)
       (events_for ~keepers_dir ~keeper_id:meta.name));
  let count = List.length (events_for ~keepers_dir ~keeper_id:meta.name) in
  let rejected kind response =
    Alcotest.(check string) "cursor rejection is explicit" kind (string_field "error_kind" response);
    Alcotest.(check int) "rejected cursor emits no retrieval" count
      (List.length (events_for ~keepers_dir ~keeper_id:meta.name)) in
  rejected "stale_memory_search_cursor" (search ~cursor ~query:"decision" ());
  rejected "unsupported_memory_search_cursor_scope" (search ~cursor ~source:"all" ());
  rejected "invalid_memory_search_cursor" (search ~cursor:(`String "malformed") ());
  rejected "invalid_memory_search_cursor" (search ~cursor:(`Int 10) ());
  (* The snapshot seeded above is revision 1; replacing it names that one. *)
  replace_current_facts ~expected_revision:1 ~keepers_dir ~keeper_id:meta.name
    (ordinary @ [fact "unrelated new fact changes the corpus"]);
  rejected "stale_memory_search_cursor" (search ~cursor ());
  let restart = search () in
  Alcotest.(check int) "restart after corpus change returns first page" 10 (int_field "match_count" restart);
  let source_cursor = json_field "next_cursor" restart in
  Fs_compat.save_file (Filename.concat sandbox_root "decision-00.txt") "changed source";
  let refused = Runtime.keeper_memory_search_with_outcome ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "query", `String "deployment"; "cursor", source_cursor ]) () in
  Alcotest.(check string) "source invalidation makes the old page cursor stale"
    "stale_memory_search_cursor"
    (string_field "error_kind" (Yojson.Safe.from_string refused.raw_output));
  Alcotest.(check bool) "stale cursor reports the committed source removal" true
    (refused.failure_effect_disposition = Tool_result.Proven_post_effect);
  let verification = Yojson.Safe.from_string refused.raw_output |> json_field "source_verification" in
  let changes = json_field "invalidated_sources" verification |> Yojson.Safe.Util.to_list in
  Alcotest.(check (list string)) "refused page retains the path removed by its own read"
    ["decision-00.txt"] (List.map (string_field "source_path") changes)
;;

let test_search_versions_the_ordinary_fact_observed_by_each_call () =
  with_temp_dir @@ fun base_path ->
  let module Types = Masc.Keeper_memory_os_types in
  let module Store = Masc.Librarian_store in
  let module Direct = Masc.Librarian_direct in
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "search-versions" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let turns_dir = Masc.Workspace.keepers_runtime_dir config in
  let trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  ignore
    (Masc_test_deps.write_closed_turn_log ~keepers_dir:turns_dir
       ~keeper_name:meta.name ~trace_id:trace []);
  let store =
    match Store.boot ~memory_dir:keepers_dir ~turns_dir ~keeper_id:meta.name ~at:100.0 with
    | Ok store -> store
    | Error _ -> Alcotest.fail "could not start the fixture Memory store"
  in
  let remember store ~at ~basis claim =
    let by = Masc.Librarian_effects.Keeper in
    let write = Direct.Remember { claim; category = Types.Fact; basis } in
    match Direct.plan ~by ~at ~trace_id:trace (Store.memory store).facts write with
    | Direct.Writes { effects; _ } ->
      (match Store.commit_direct store ~by ~at ~trace write effects with
       | Store.Committed { store; _ } -> store
       | Store.Recovery_required _ | Store.Stopped _ | Store.Not_a_snapshot _ ->
         Alcotest.fail "the fixture update did not publish Memory")
    | Direct.Already_held | Direct.Already_done | Direct.Already_absent | Direct.Refused _ ->
      Alcotest.fail "the fixture update was not planned"
  in
  let transcript = Types.Observed Types.Transcript in
  let first_claim = "deployment tolerance is 8397 microseconds" in
  let second_claim = "deployment also records the measurement date" in
  let store = remember store ~at:100.125 ~basis:transcript first_claim in
  let store = remember store ~at:100.25 ~basis:transcript second_claim in
  let ctx_work = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"" in
  let search ?cursor source =
    Runtime.keeper_memory_search_json ~config ~meta ~ctx_work
      ~args:(`Assoc
        ([ "query", `String "deployment"; "source", `String source; "limit", `Int 1 ]
         @ match cursor with None -> [] | Some cursor -> [ "cursor", cursor ]))
  in
  let sole_match response =
    match json_field "matches" (Yojson.Safe.from_string response) with
    | `List [ matched ] -> matched
    | _ -> Alcotest.fail "expected one Memory match"
  in
  let fact_version matched =
    let version = string_field "fact_version" matched in
    let prefix = "sha256:" in
    let prefix_bytes = String.length prefix in
    let is_hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false in
    Alcotest.(check bool) "fact version is a SHA-256 identifier" true
      (String.length version = prefix_bytes + 64
       && String.starts_with ~prefix version
       && String.for_all is_hex (String.sub version prefix_bytes 64));
    version
  in
  let check_receipt response matched (snapshot : Current.t) =
    let response = Yojson.Safe.from_string response in
    let retrieval_id = string_field "retrieval_id" response in
    Alcotest.(check bool) "model input omits exact whole-store snapshot metadata" true
      (Yojson.Safe.Util.member "observed_snapshot" response = `Null
       && Yojson.Safe.Util.member "snapshot_sha256" response = `Null);
    let decisions =
      Fs_compat.load_jsonl (Masc.Keeper_types_support.keeper_decision_log_path config meta.name)
      |> List.filter (fun row ->
        Yojson.Safe.Util.member "retrieval_id" row = `String retrieval_id)
    in
    (match decisions with
     | [ decision ] ->
       Alcotest.(check bool) "the generic decision record contains no private snapshot metadata" true
         (Yojson.Safe.Util.member "observed_snapshot" decision = `Null
          && Yojson.Safe.Util.member "snapshot_sha256" decision = `Null)
     | _ -> Alcotest.fail "expected one decision for this retrieval");
    let receipts =
      events_for ~keepers_dir ~keeper_id:meta.name
      |> List.filter_map (fun (event : Events.event) ->
        match event.observed_version with
        | Some version when String.equal version.retrieval_id retrieval_id ->
          Some (event.memory_id, version)
        | Some _ | None -> None)
    in
    (match receipts with
     | [ memory_id, observed ] ->
       Alcotest.(check int) "receipt names the revision read by this call" snapshot.revision
         observed.snapshot_revision;
       Alcotest.(check bool) "receipt records that snapshot's exact write time" true
         (Float.equal snapshot.updated_at observed.snapshot_updated_at);
       Alcotest.(check (option string)) "receipt records the SHA-256 of the captured stored snapshot"
         (Some (Current.snapshot_sha256 snapshot))
         (Option.map
            (fun (digest : Agent_core.Checkpoint_objects.digest) -> (digest :> string))
            observed.snapshot_sha256);
       Alcotest.(check string) "receipt binds the emitted ordinary fact"
         (string_field "memory_id" matched) memory_id;
       Alcotest.(check string) "receipt binds the emitted fact version"
         (string_field "fact_version" matched) observed.fact_version
     | _ -> Alcotest.fail "expected one stored receipt for this retrieval");
    retrieval_id
  in
  let captured_snapshot = Store.memory store in
  let captured = search "current" in
  let first = sole_match captured in
  let prior_version = fact_version first in
  let retrieval_id = check_receipt captured first captured_snapshot in
  let cursor = json_field "next_cursor" (Yojson.Safe.from_string captured) in
  let all = search "all" in
  let all_match = sole_match all in
  Alcotest.(check string) "all and current identify the same observed fact version"
    prior_version (fact_version all_match);
  Alcotest.(check bool) "repeated searches each name their own exact read" true
    (not (String.equal retrieval_id (check_receipt all all_match captured_snapshot)));
  let personal_basis = personal_memory_fixture_basis () in
  let store = remember store ~at:100.5 ~basis:personal_basis "deployment private note" in
  let after_private = search "current" in
  let private_match = sole_match after_private in
  ignore (check_receipt after_private private_match (Store.memory store) : string);
  Alcotest.(check string) "a personal-only commit leaves the ordinary version stable"
    prior_version (fact_version private_match);
  Alcotest.(check bool) "a personal-only commit leaves the ordinary cursor stable"
    true (cursor = json_field "next_cursor" (Yojson.Safe.from_string after_private));
  Alcotest.(check string) "the old cursor still reads its ordinary second page"
    second_claim (string_field "text" (sole_match (search ~cursor "current")));
  ignore (remember store ~at:100.875 ~basis:transcript first_claim : Store.t);
  let touched = sole_match (search "current") in
  Alcotest.(check string) "touch keeps the memory identity"
    (string_field "memory_id" first) (string_field "memory_id" touched);
  Alcotest.(check string) "touch within one second keeps the displayed timestamp"
    (string_field "last_seen" first) (string_field "last_seen" touched);
  Alcotest.(check bool) "touch changes the version despite the same displayed timestamp"
    true (not (String.equal prior_version (fact_version touched)));
  let rejected = Yojson.Safe.from_string (search ~cursor "current") in
  Alcotest.(check string) "touch makes the previous page cursor stale"
    "stale_memory_search_cursor" (string_field "error_kind" rejected);
  Alcotest.(check string) "the captured pre-touch input still opens its original receipt"
    retrieval_id (check_receipt captured (sole_match captured) captured_snapshot)
;;

let test_search_records_a_retrieval_per_ordinary_match () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "search-events" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let hit_a = fact "alpha beta first" in
  let hit_b = fact "second alpha beta" in
  let miss = fact "gamma only" in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ hit_a; miss; hit_b ];
  let search query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:
        (`Assoc
           [ "query", `String query; "source", `String "current"; "limit", `Int 10 ])
    |> Yojson.Safe.from_string
  in
  let response = search "alpha beta" in
  Alcotest.(check int) "two matches" 2 (int_field "match_count" response);
  let id = Masc.Keeper_memory_os_types.memory_id in
  let events = events_for ~keepers_dir ~keeper_id:meta.name in
  Alcotest.(check (list string))
    "one retrieval per matched fact, in result order"
    [ id hit_a; id hit_b ]
    (List.map (fun (e : Events.event) -> e.memory_id) events);
  List.iter
    (fun (e : Events.event) ->
       (match e.kind with
        | Events.Retrieved { query } ->
          Alcotest.(check string) "the query is recorded" "alpha beta" query
        | Events.Browsed ->
          Alcotest.fail "non-blank query should record Retrieved, not Browsed");
       Alcotest.(check string)
         "the turn is recorded"
         (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
         e.trace_id)
    events;
  ignore (search "nothing here");
  Alcotest.(check int)
    "a miss records nothing"
    2
    (List.length (events_for ~keepers_dir ~keeper_id:meta.name));
  let log_lines =
    Fs_compat.load_jsonl
      (Masc.Keeper_types_support.keeper_decision_log_path config meta.name)
  in
  match List.rev log_lines with
  | miss_line :: hit_line :: _ ->
    Alcotest.(check (list string))
      "the hit line names the retrieved ids"
      [ id hit_a; id hit_b ]
      (string_list_field "matched_memory_ids" hit_line);
    Alcotest.(check (list string))
      "the miss line names none"
      []
      (string_list_field "matched_memory_ids" miss_line);
    Alcotest.(check int) "the miss line counts no match" 0
      (int_field "match_count" miss_line);
    Alcotest.(check (list int))
      "both lines count the current facts searched"
      [ 3; 3 ]
      [ int_field "durable_candidates" hit_line; int_field "durable_candidates" miss_line ];
    Alcotest.(check bool) "the miss read every store" false
      (match json_field "read_errors" miss_line with
       | `Bool value -> value
       | _ -> Alcotest.fail "expected bool field: read_errors")
  | _ -> Alcotest.fail "expected one decision-log line per search"
;;

(* A fact that left Memory and comes back in a search answer is retrieved
   like a current one: source=absorbed, source=dropped and source=all record
   it, so whether a fact was needed after it left can be counted (RFC
   a-memory-found-after-it-left-is-recorded-as-found). A miss records
   nothing. *)
let test_search_records_a_retrieval_of_a_fact_that_left () =
  with_temp_dir @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "left-search-events" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let ordinary = fact "west deployment" in
  let retired = fact "west legacy plan" and removed = fact "west discarded plan" in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ ordinary; retired; removed ];
  let id = Masc.Keeper_memory_os_types.memory_id in
  supersede_tool ~config ~meta ~old:(id retired) "use the new plan";
  let retracted = retract_tool ~config ~meta
      ~args:(make_retract_args ~memory_id:(id removed) ~reason:"discarded") in
  Alcotest.(check bool) "fact entered dropped history" true
    (Yojson.Safe.Util.member "ok" (Yojson.Safe.from_string retracted.raw_output) = `Bool true);
  let recorded () =
    List.map (fun (e : Events.event) -> e.memory_id) (events_for ~keepers_dir ~keeper_id:meta.name) in
  (* The ids one search adds to the sidecar, sorted: the answer order is
     tested elsewhere. *)
  let search source query =
    let before = List.length (recorded ()) in
    ignore (Runtime.keeper_memory_search_json ~config ~meta ~ctx_work:(empty_ctx ())
      ~args:(`Assoc [ "source", `String source; "query", `String query ]));
    List.filteri (fun index _ -> index >= before) (recorded ()) |> List.sort String.compare in
  Alcotest.(check (list string)) "an absorbed fact in the answer is retrieved"
    [ id retired ] (search "absorbed" "west");
  Alcotest.(check (list string)) "a dropped fact in the answer is retrieved"
    [ id removed ] (search "dropped" "west");
  (match List.rev (events_for ~keepers_dir ~keeper_id:meta.name) with
   | { Events.kind = Events.Retrieved { query }; trace_id; _ } :: _ ->
     Alcotest.(check string) "the query is recorded" "west" query;
     Alcotest.(check string) "the turn is recorded"
       (Keeper_id.Trace_id.to_string meta.runtime.trace_id) trace_id
   | { Events.kind = Events.Browsed; _ } :: _ ->
     Alcotest.fail "non-blank dropped search should record Retrieved, not Browsed"
   | [] -> Alcotest.fail "no event after a dropped search");
  (match List.rev (Fs_compat.load_jsonl
                     (Masc.Keeper_types_support.keeper_decision_log_path config meta.name)) with
   | line :: _ ->
     Alcotest.(check (list string)) "the decision-log line names the same ids"
       [ id removed ] (string_list_field "matched_memory_ids" line)
   | [] -> Alcotest.fail "no decision-log line after a dropped search");
  Alcotest.(check (list string)) "source=all records current and left facts alike"
    (List.sort String.compare [ id ordinary; id retired; id removed ]) (search "all" "west");
  Alcotest.(check (list string)) "a miss records nothing" [] (search "dropped" "nothing here")
;;

let test_blank_query_search_records_browsed_events_and_retrieval_id () =
  with_temp_dir
  @@ fun base_path ->
  let config = Masc.Workspace.default_config base_path in
  let meta = make_meta "blank-query-browse" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let first = fact "alpha fact for browse" in
  let second = fact "beta fact for browse" in
  replace_current_facts ~keepers_dir ~keeper_id:meta.name [ first; second ];
  let id = Masc.Keeper_memory_os_types.memory_id in
  let search query =
    Runtime.keeper_memory_search_json
      ~config
      ~meta
      ~ctx_work:(empty_ctx ())
      ~args:
        (`Assoc
           [ "query", `String query; "source", `String "current"; "limit", `Int 10 ])
    |> Yojson.Safe.from_string
  in
  let check_browse label query ~expected_total_events =
    let response = search query in
    Alcotest.(check int) (label ^ ": both facts returned") 2 (int_field "match_count" response);
    (* [retrieval_id] is emitted only when every sidecar event validated and
       persisted with zero errors. *)
    let retrieval_id = string_field "retrieval_id" response in
    Alcotest.(check bool) (label ^ ": retrieval_id is non-blank") true
      (String.trim retrieval_id <> "");
    let events = events_for ~keepers_dir ~keeper_id:meta.name in
    Alcotest.(check int) (label ^ ": all sidecar rows are valid") expected_total_events
      (List.length events);
    let matched =
      List.filter
        (fun (e : Events.event) ->
           match e.observed_version with
           | Some version -> String.equal version.retrieval_id retrieval_id
           | None -> false)
        events
    in
    Alcotest.(check (list string)) (label ^ ": browsed ids in result order")
      [ id first; id second ]
      (List.map (fun (e : Events.event) -> e.memory_id) matched);
    List.iter
      (fun (e : Events.event) ->
         (match e.kind with
          | Events.Browsed -> ()
          | Events.Retrieved _ ->
            Alcotest.fail (label ^ ": blank query must record Browsed, not Retrieved"));
         Alcotest.(check string) (label ^ ": turn trace recorded")
           (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
           e.trace_id)
      matched;
    match
      Events.find_observed_version ~keepers_dir ~keeper_id:meta.name ~retrieval_id
        ~memory_id:(id first)
    with
    | Ok (Some found) ->
      (match found.kind with
       | Events.Browsed -> ()
       | Events.Retrieved _ -> Alcotest.fail (label ^ ": receipt kind must be Browsed"))
    | Ok None -> Alcotest.fail (label ^ ": expected stored receipt for retrieval_id")
    | Error (Events.Receipt_scan_failed _ | Events.Malformed_receipt _ | Events.Duplicate_receipt) ->
      Alcotest.fail (label ^ ": receipt lookup failed")
  in
  check_browse "empty query" "" ~expected_total_events:2;
  check_browse "whitespace query" "   " ~expected_total_events:4
;;

let suites =
  [ ( "search"
    , [ tool_case "current search pages every matching fact and refuses stale cursors" `Quick
            test_current_search_pages_all_matching_memory
      ; tool_case "search preserves the ordinary fact version each call observed" `Quick
            test_search_versions_the_ordinary_fact_observed_by_each_call
      ; tool_case "search ranks supplied facts when its derived cache cannot open" `Quick
            test_search_uses_snapshot_when_ranking_cache_is_unavailable
      ; tool_case "unavailable ranking preserves partial matches without declaring absence" `Quick
            test_failed_memory_ranking_reports_partial_results
      ; tool_case "partial current ranking pages all its matches" `Quick test_partial_ranking_current_cursor
      ; tool_case "one unavailable left rank keeps all partial" `Quick test_only_dropped_ranking_failure_keeps_all_partial
      ; tool_case "short acronym search keeps Korean suffixes and excludes word interiors" `Quick
            test_short_acronym_search_does_not_select_word_interiors
      ; tool_case "search preserves old timestamps and identity" `Quick test_legacy_memory_time
      ; tool_case
            "search keeps exact matches in store order"
            `Quick
            test_search_keeps_exact_matches_in_store_order
      ; tool_case
            "search records a retrieval per ordinary match"
            `Quick
            test_search_records_a_retrieval_per_ordinary_match
      ; tool_case
            "search records a retrieval of a fact that left"
            `Quick
            test_search_records_a_retrieval_of_a_fact_that_left
      ; tool_case
            "blank-query search records browsed events and preserves retrieval_id"
            `Quick
            test_blank_query_search_records_browsed_events_and_retrieval_id
      ] )
  ; ( "history search"
    , [ tool_case
            "history search preserves distinct message endings"
            `Quick
            test_history_search_preserves_distinct_message_endings
      ; tool_case
            "history search deduplicates identical messages"
            `Quick
            test_history_search_deduplicates_identical_messages
      ; tool_case
            "history and all search exclude runtime context from checkpoint and disk"
            `Quick
            test_history_search_excludes_runtime_context
      ; tool_case "history search reaches retained current messages" `Quick
            (check_retained_history_match ~checkpoint_texts:[]
               ~current_texts:("Migration prerequisite: amber database" :: history_search_noise 75))
      ; tool_case "history search includes the newest current message" `Quick
            (check_retained_history_match ~checkpoint_texts:[]
               ~current_texts:(history_search_noise 50 @ [ "Migration prerequisite: amber database" ]))
      ; tool_case "history search reaches all working-context messages" `Quick
            (check_retained_history_match ~current_texts:[]
               ~checkpoint_texts:("Migration prerequisite: amber database" :: history_search_noise 100))
      ; tool_case
            "history complete query outranks retained fragments"
            `Quick
            test_history_complete_query_outranks_retained_fragments
      ; tool_case "history search limits distinct matches" `Quick
            test_history_search_limits_distinct_matches
      ; tool_case "history search orders selected messages" `Quick
            test_history_search_order
      ; tool_case "history search goes on before the messages the turn read" `Quick
            test_history_search_goes_on_before_the_messages_the_turn_read
      ; tool_case "history search says who said it" `Quick
            test_history_search_says_who_said_it
      ; tool_case "history search lists the other side first" `Quick
            test_history_search_lists_the_other_side_first
      ; tool_case "history search stays in the running conversation" `Quick
            test_history_search_stays_in_the_running_conversation
      ; tool_case "history search reports malformed rows" `Quick
            (test_history_search_reports_read_errors ~malformed:true)
      ; tool_case "history search reports unreadable files" `Quick
            (test_history_search_reports_read_errors ~malformed:false)
      ] )
  ]
