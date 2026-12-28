(* Keeper_chat_tool_trail turns the tool events a connector adapter deliberately
   does not project into one block it can carry on the reply. These cases pin
   what a reader gets from that block. *)

module Trail = Masc.Keeper_chat_tool_trail
module Events = Masc.Keeper_chat_events

let subject ~args = Trail.tool_subject ~redact_text:Fun.id ~args

let check_subject description ~args expected =
  Alcotest.(check (option string)) description expected (subject ~args)
;;

(* --- subject ------------------------------------------------------------- *)

let test_subject_argv () =
  check_subject
    "argv renders as the command that ran"
    ~args:{|{"argv":["git","fetch","origin"],"cwd":"repos/masc","timeout_sec":120}|}
    (Some "git fetch origin")
;;

(* Execute takes argv or a shell line, and 376 of the fleet's Execute calls in
   one day carried the line. Without the line's key in the subject keys the row
   fell through to the whole-object rendering, and the path inside the line then
   met the path-tail shortener: a keeper's command read as a JSON fragment
   ending in a directory name. *)
let test_subject_command () =
  check_subject
    "a shell line renders as the line that ran"
    ~args:{|{"command":"rg -n prompt_fingerprint lib/ | head -20","cwd":".","timeout_sec":60}|}
    (Some "rg -n prompt_fingerprint lib/ | head -20")
;;

(* argv keeps its place: a call that carries both is not one the schema
   accepts, and the direct form is the one that names a program. *)
let test_subject_argv_wins_over_command () =
  check_subject
    "argv is read before command"
    ~args:{|{"argv":["git","status"],"command":"git status"}|}
    (Some "git status")
;;

let test_subject_file_path () =
  check_subject
    "a file call is named by its path"
    ~args:{|{"file_path":"repos/masc/lib/tool_agent.ml","limit":40}|}
    (Some "repos/masc/lib/tool_agent.ml")
;;

let test_subject_pattern_before_path () =
  check_subject
    "a search is named by what it looked for, not where"
    ~args:{|{"glob":"*.ml","path":"repos/masc/lib","pattern":"agent block"}|}
    (Some "agent block")
;;

(* The known keys are a preference, not a gate. A shape none of them matches
   ([{"limit":20}]) is still named by its arguments, because the alternative is
   a bare tool name, which says only that some tool ran. *)
(* [keeper_skill] carries its identity one level down, and the whole-object
   fallback below could not reach it: the envelope
   [{"identity":{"source_id":"…","package_id":"…"] spends the 72-cell budget
   before the [name] value begins, so two skills published from one source
   scrolled back as the same row.

   The name is what a reader of the conversation is after -- which skill ran
   -- so the descent names it. *)
let test_subject_reaches_a_nested_identity () =
  check_subject
    "a skill call names the skill, not its envelope"
    ~args:
      {|{"identity":{"source_id":"project-masc","package_id":"masc-keeper-autonomy","name":"root-cause-first"},"content_revision":"a1b2c3"}|}
    (Some "root-cause-first")
;;

(* Two skills from one source used to render alike: the shared prefix is what
   the budget spent itself on. This is the pair that made it visible. *)
let test_two_skills_from_one_source_read_apart () =
  let subject_of args =
    subject ~args
  in
  let first =
    subject_of
      {|{"identity":{"source_id":"project-masc","package_id":"masc-keeper-autonomy","name":"root-cause-first"}}|}
  in
  let second =
    subject_of
      {|{"identity":{"source_id":"project-masc","package_id":"masc-keeper-autonomy","name":"work-intake"}}|}
  in
  Alcotest.(check bool)
    "the two calls do not read the same" false
    (Option.equal String.equal first second)
;;

(* The descent does not outrank a key the object carries itself. A tool that
   names its own subject keeps naming it. *)
let test_a_direct_key_still_wins () =
  check_subject
    "the object's own key comes first"
    ~args:{|{"file_path":"lib/a.ml","identity":{"name":"root-cause-first"}}|}
    (Some "lib/a.ml")
;;

let test_subject_absent_keys () =
  check_subject
    "an argument shape with no known key is named by its arguments"
    ~args:{|{"include_done":true,"if_revision":12}|}
    (Some {|{"include_done":true,"if_revision":12}|})
;;

(* The empty object is the one shape that legitimately names nothing: there is
   no argument to show. *)
let test_subject_empty_object () =
  check_subject "an empty argument object names nothing" ~args:"{}" None
;;

(* The six tool calls one live keeper had actually made, as the transcript
   stored them. Three of them named nothing before the fallback, which is what
   sent an operator looking for the tool trail that was already there. *)
let test_subject_names_the_live_masc_shapes () =
  check_subject "an agent timeline is named by whose it is"
    ~args:
      {|{"agent_name":"keeper-bandleader-agent","limit":5,"include_tasks":true}|}
    (Some "keeper-bandleader-agent");
  check_subject "a call with only a limit still says its limit"
    ~args:{|{"limit":20}|}
    (Some {|{"limit":20}|});
  check_subject "a card with no arguments names nothing" ~args:"{}" None;
  check_subject "an Execute is named by the command it ran"
    ~args:{|{"argv":["git","-C","repos/masc","status","--short"]}|}
    (Some "git -C repos/masc status --short")
;;

let test_subject_empty_args () = check_subject "no arguments name nothing" ~args:"" None

let test_subject_empty_value () =
  check_subject "an empty value is not a name" ~args:{|{"file_path":"   "}|} None
;;

let test_subject_partial_json () =
  (* Arguments stream in as fragments; a fragment still names the call better
     than nothing does. *)
  check_subject
    "an unparsable fragment falls back to its own text"
    ~args:{|{"file_path":"lib/keep|}
    (Some {|{"file_path":"lib/keep|})
;;

let test_subject_keeps_path_tail () =
  let long = "repos/masc/" ^ String.concat "" (List.init 20 (fun _ -> "nested/")) ^ "target.ml" in
  match subject ~args:(Printf.sprintf {|{"file_path":%S}|} long) with
  | None -> Alcotest.fail "a long path should still name the call"
  | Some rendered ->
    Alcotest.(check bool) "keeps the file name" true (Filename.basename rendered = "target.ml");
    Alcotest.(check bool) "marks the cut" true (String.length rendered > 0 && rendered.[0] = '\xe2');
    Alcotest.(check bool) "stays within the row budget" true (String.length rendered <= 72)
;;

(* --- accumulation and rendering ------------------------------------------ *)

let trail_of events =
  let t = Trail.create () in
  List.iter (Trail.on_event t) events;
  t
;;

let occurrence id =
  { Events.stream_scope = 0; provider_message_id = None; block_index = Hashtbl.hash id }
;;

let tool_start id name =
  Events.Tool_call_start
    { occurrence = occurrence id
    ; tool_call_id = Some id
    ; tool_call_name = name
    }
;;

let tool_args id delta =
  Events.Tool_call_args
    { occurrence = occurrence id; tool_call_id = Some id; delta }
;;

let tool_snapshot id snapshot =
  Events.Tool_call_args_snapshot
    { occurrence = occurrence id; tool_call_id = Some id; snapshot }
;;

let tool_end id =
  Events.Tool_call_end { occurrence = occurrence id; tool_call_id = Some id }
;;

let test_no_tools_renders_nothing () =
  let t = trail_of [ Events.Text_delta {text="answered from memory"; response=Server_text} ] in
  Alcotest.(check int) "no calls" 0 (Trail.call_count t);
  Alcotest.(check (option string)) "no block" None (Trail.render t)
;;

let test_channel_drops_arguments () =
  let t = Trail.for_channel () in
  let emit = Trail.on_event t in
  emit (tool_start "a" "Read");
  emit (tool_args "a" {|{"file_path":"/internal/document"}|});
  Alcotest.(check (option string)) "a channel receives no path"
    (Some "└ Read") (Trail.render t);
  emit (tool_snapshot "a" {|{"command":"private command"}|});
  Alcotest.(check (option string)) "snapshots cannot change channel titles"
    (Some "Read") (Trail.label t (occurrence "a"))
;;

let test_argument_deltas_accumulate () =
  let t =
    trail_of
      [ tool_start "c1" "Read"
      ; tool_args "c1" {|{"file_pa|}
      ; tool_args "c1" {|th":"lib/a.ml"}|}
      ]
  in
  Alcotest.(check (option string))
    "deltas join into one argument object"
    (Some "└ Read lib/a.ml")
    (Trail.render t)
;;

let test_snapshot_replaces_deltas () =
  (* The provider sends a snapshot instead of its deltas, not in addition. *)
  let t =
    trail_of
      [ tool_start "c1" "Read"; tool_args "c1" {|{"file_path":"wr|}
      ; tool_snapshot "c1" {|{"file_path":"lib/right.ml"}|}
      ]
  in
  Alcotest.(check (option string))
    "the snapshot wins"
    (Some "└ Read lib/right.ml")
    (Trail.render t)
;;

let test_interleaved_fragments_and_replacements () =
  let t = Trail.create () in
  let emit event = Trail.on_event t event in
  let korean = "한글" in
  emit (tool_start "c1" "Read");
  emit (tool_start "c2" "Execute");
  emit (tool_args "c1" {|{"file_path":"lib/|});
  (* Split a UTF-8 scalar across events, as a byte stream may do. *)
  emit (tool_args "c1" (String.sub korean 0 1));
  emit (tool_end "c1");
  emit (tool_end "c1");
  emit (tool_snapshot "c2" {|{"argv":["pwd"]}|});
  emit (tool_args "c1" (String.sub korean 1 (String.length korean - 1)));
  emit (tool_args "c1" {|.ml"}|});
  emit (tool_end "c1");
  emit (tool_args "c1" "");
  let check expected =
    Alcotest.(check (option string)) "each occurrence keeps its own arguments"
      (Some expected) (Trail.render t)
  in
  check "├ Read    lib/한글.ml\n└ Execute pwd";
  (* A snapshot discards every earlier fragment, and later deltas extend it. *)
  emit (tool_snapshot "c1" {|{"file_path":"lib/|});
  emit (tool_start "c1" "Read");
  emit (tool_args "c1" {|after.ml"}|});
  check "├ Read    lib/after.ml\n└ Execute pwd";
  emit (tool_snapshot "c1" "");
  check "├ Read\n└ Execute pwd";
  emit (tool_args "c1" {|{"file_path":"lib/final.ml"}|});
  check "├ Read    lib/final.ml\n└ Execute pwd"
;;

let test_a_shortened_row_keeps_no_password () =
  let t = Trail.create () in
  Trail.on_event t (tool_start "c1" "Execute");
  Trail.on_event t
    (tool_args "c1"
       {|{"command":"cd /srv/work && git clone --depth 1 https://deploy:fixture-pw@github.com/example-org/service.git"}|});
  Alcotest.(check (option string)) "the URL is redacted before the row is cut"
    (Some "└ Execute …/example-org/service.git")
    (Trail.render t)
;;

let test_admission_keeps_occurrence_correlation () =
  let t = Trail.create () in
  let occurrence =
    { Events.stream_scope = 4; provider_message_id = Some "message-a"; block_index = 7 }
  in
  let admit occurrence tool_call_id tool_call_name =
    Trail.on_event t
      (Events.Tool_call_admitted
         { occurrence; tool_call_id; provider_tool_name = "Read"; tool_call_name })
  in
  Trail.on_event t
    (Events.Tool_call_start { occurrence; tool_call_id = Some "call-a"; tool_call_name = "Read" });
  Trail.on_event t
    (Events.Tool_call_args { occurrence; tool_call_id = Some "call-a";
                             delta = {|{"file_path":"lib/a.ml"}|} });
  admit occurrence (Some "other-call") "Wrong";
  admit {occurrence with provider_message_id = Some "other-message"} (Some "call-a") "Wrong";
  Alcotest.(check (option string)) "conflicting correlation cannot rename the call"
    (Some "└ Read lib/a.ml") (Trail.render t);
  admit occurrence (Some "call-a") "Resolved";
  admit occurrence (Some "call-a") "Other";
  Alcotest.(check (option string)) "the admitted name and arguments stay together"
    (Some "└ Resolved lib/a.ml") (Trail.render t)
;;

let test_fragment_for_unknown_id_is_dropped () =
  let t = trail_of [ tool_args "never-opened" {|{"file_path":"lib/a.ml"}|} ] in
  Alcotest.(check int) "no call opened" 0 (Trail.call_count t);
  Alcotest.(check (option string)) "nothing to render" None (Trail.render t)
;;

let test_repeated_start_is_one_call () =
  let t = trail_of [ tool_start "c1" "Read"; tool_start "c1" "Read" ] in
  Alcotest.(check int) "same id is the same call" 1 (Trail.call_count t)
;;

let test_rows_keep_call_order_and_branch () =
  let t =
    trail_of
      [ tool_start "c1" "Read"
      ; tool_snapshot "c1" {|{"file_path":"lib/a.ml"}|}
      ; tool_start "c2" "Execute"
      ; tool_snapshot "c2" {|{"argv":["git","status"]}|}
      ]
  in
  Alcotest.(check (option string))
    "rows follow the order the calls opened, last one closing the branch"
    (Some "├ Read    lib/a.ml\n└ Execute git status")
    (Trail.render t)
;;

let test_rows_past_the_cap_become_a_count () =
  let events =
    List.concat_map
      (fun i ->
        let id = Printf.sprintf "c%d" i in
        [ tool_start id "Read"; tool_snapshot id (Printf.sprintf {|{"file_path":"lib/%d.ml"}|} i) ])
      (List.init 5 Fun.id)
  in
  match Trail.render ~max_rows:2 (trail_of events) with
  | None -> Alcotest.fail "five calls should render"
  | Some rendered ->
    let lines = String.split_on_char '\n' rendered in
    Alcotest.(check int) "two rows and the count" 3 (List.length lines);
    Alcotest.(check string) "the count names what it left out" "└ 그 외 3개" (List.nth lines 2)
;;

let test_call_without_arguments_still_gets_a_row () =
  let t = trail_of [ tool_start "c1" "keeper_context_status" ] in
  Alcotest.(check (option string))
    "a call with no arguments is still work the reader should see"
    (Some "└ keeper_context_status")
    (Trail.render t)
;;

(* Each run numbers its occurrences from the first, so the journal of a request
   that ran twice holds one occurrence twice. *)
let test_executed_calls_of_two_runs () =
  let started run_id = Events.Run_started { run_id; thread_id = "keeper:trail" } in
  let ran id execution_id =
    Events.Tool_result_ready
      { occurrence = occurrence id
      ; tool_call_id = Some id
      ; execution_id = Ids.Execution_id.of_string execution_id
      ; is_error = None
      }
  in
  let t =
    trail_of
      [ started "run-1"; tool_start "c1" "Read"; tool_args "c1" {|{"file_path":"lib/a.ml"}|}
      ; tool_end "c1"; ran "c1" "exec-1"
      ; started "run-2"; tool_start "c1" "Edit"; tool_args "c1" {|{"file_path":"lib/b.ml"}|}
      ; tool_end "c1"; ran "c1" "exec-2"; tool_start "c2" "Execute"; tool_end "c2"
      ]
  in
  Alcotest.(check (list (triple string string (option string))))
    "the calls that ran, each with its own name and arguments"
    [ "Read", {|{"file_path":"lib/a.ml"}|}, Some "exec-1"
    ; "Edit", {|{"file_path":"lib/b.ml"}|}, Some "exec-2"
    ]
    (List.map
       (fun (call : Masc.Keeper_chat_types.tool_call) ->
          call.call_name, call.args, Option.map Ids.Execution_id.to_string call.execution_id)
       (Trail.executed_calls t));
  (* A provider id that two calls opened with names neither. *)
  Alcotest.(check (list (option string)))
    "the execution that a provider id names"
    [ None; None; None ]
    (List.map
       (fun call_id ->
          Option.map Ids.Execution_id.to_string (Trail.execution_of_provider_call t ~call_id))
       [ "c1"; "c2"; "c3" ]);
  Alcotest.(check (option string))
    "an id that one call opened with names its execution"
    (Some "exec-1")
    (Option.map Ids.Execution_id.to_string
       (Trail.execution_of_provider_call ~call_id:"c1"
          (trail_of [ started "run-1"; tool_start "c1" "Read"; tool_end "c1"; ran "c1" "exec-1" ])))
;;

(* A run that goes on with an open model call runs the calls of that answer that
   had not started. It publishes the result alone, under an occurrence of its
   own. *)
let test_a_later_run_gets_the_result_of_a_cut_call () =
  let started run_id = Events.Run_started { run_id; thread_id = "keeper:trail" } in
  let result_alone =
    Events.Tool_result_ready
      { occurrence = occurrence "alone"
      ; tool_call_id = Some "c1"
      ; execution_id = Ids.Execution_id.of_string "exec-1"
      ; is_error = None
      }
  in
  let opened name = [ tool_start "c1" name; tool_end "c1" ] in
  List.iter
    (fun (name, events, expected) ->
       Alcotest.(check (list (pair string (option string)))) name expected
         (List.map
            (fun (call : Masc.Keeper_chat_types.tool_call) ->
               call.call_name, Option.map Ids.Execution_id.to_string call.execution_id)
            (Trail.executed_calls (trail_of events))))
    [ ( "the call of the cut run has the result"
      , (started "run-1" :: opened "Read") @ [ started "run-2"; result_alone ]
      , [ "Read", Some "exec-1" ] )
    ; ( "an id that two calls opened with names neither"
      , (started "run-1" :: opened "Read") @ (started "run-2" :: opened "Edit")
        @ [ started "run-3"; result_alone ]
      , [] )
    ; ( "a call of the same run is not taken over"
      , (started "run-1" :: opened "Read") @ [ result_alone ]
      , [] )
    ]
;;

(* The next run is told of these calls, so each one must really have been cut: a
   call that has its result, or whose run ended itself, is not one of them. *)
let test_the_calls_that_the_end_of_the_process_cut () =
  let started run_id = Events.Run_started { run_id; thread_id = "keeper:trail" } in
  let ended run_id = Events.Run_finished { run_id } in
  let opened id command =
    [ tool_start id "Execute"
    ; tool_snapshot id (Yojson.Safe.to_string (`Assoc [ "command", `String command ]))
    ]
  in
  let result id =
    Events.Tool_result_ready
      { occurrence = occurrence id
      ; tool_call_id = Some id
      ; execution_id = Ids.Execution_id.of_string ("exec-" ^ id)
      ; is_error = None
      }
  in
  let push = "Execute", Some "git push origin main" in
  let multiline =
    "cd /srv/work/keeper-project && git push origin fix/cut-calls-reach-the-next-run\n"
    ^ "tail -3 /tmp/deploy.log"
  in
  List.iter
    (fun (name, events, expected) ->
       Alcotest.(check (list (pair string (option string)))) name expected
         (List.map
            (fun (call : Trail.cut_call) -> call.tool, call.subject)
            (Trail.cut_calls (trail_of (List.concat events)))))
    [ ( "the call that was running"
      , [ [ started "run-1" ]; opened "c1" "git status"; [ result "c1" ]
        ; opened "c2" "git push origin main" ]
      , [ push ] )
    ; ( "a long command retains the operation and line breaks"
      , [ [ started "run-1" ]; opened "c1" multiline ]
      , [ "Execute", Some multiline ] )
    ; ( "a call whose arguments had not arrived"
      , [ [ started "run-1"; tool_start "c1" "Execute" ] ]
      , [ "Execute", None ] )
    ; ( "a run that ended itself left nothing cut"
      , [ [ started "run-1" ]; opened "c1" "git push origin main"; [ ended "run-1" ] ]
      , [] )
    ; ( "a later run got the result"
      , [ [ started "run-1" ]; opened "c1" "git push origin main"
        ; [ started "run-2"; result "c1" ] ]
      , [] )
    ; ( "a run that ended after a cut one does not settle its call"
      , [ [ started "run-1" ]; opened "c1" "git push origin main"
        ; [ started "run-2" ]; opened "c2" "git status"; [ ended "run-2" ] ]
      , [ push ] )
    ; ( "a request that was cut twice"
      , [ [ started "run-1" ]; opened "c1" "git push origin main"
        ; [ started "run-2" ]; opened "c2" "git status" ]
      , [ push; "Execute", Some "git status" ] )
    ]
;;

(* --- result digest ------------------------------------------------------- *)

let () =
  Alcotest.run
    "keeper_chat_tool_trail"
    [ ( "subject"
      , [ Alcotest.test_case "argv" `Quick test_subject_argv
        ; Alcotest.test_case "command" `Quick test_subject_command
        ; Alcotest.test_case "argv before command" `Quick test_subject_argv_wins_over_command
        ; Alcotest.test_case "file_path" `Quick test_subject_file_path
        ; Alcotest.test_case "pattern before path" `Quick test_subject_pattern_before_path
        ; Alcotest.test_case "unknown keys" `Quick test_subject_absent_keys
        ; Alcotest.test_case "a nested identity is reached" `Quick
            test_subject_reaches_a_nested_identity
        ; Alcotest.test_case "two skills from one source read apart" `Quick
            test_two_skills_from_one_source_read_apart
        ; Alcotest.test_case "a direct key still wins" `Quick
            test_a_direct_key_still_wins
        ; Alcotest.test_case "empty object" `Quick test_subject_empty_object
        ; Alcotest.test_case "live masc shapes" `Quick
            test_subject_names_the_live_masc_shapes
        ; Alcotest.test_case "empty args" `Quick test_subject_empty_args
        ; Alcotest.test_case "empty value" `Quick test_subject_empty_value
        ; Alcotest.test_case "partial json" `Quick test_subject_partial_json
        ; Alcotest.test_case "long path keeps its tail" `Quick test_subject_keeps_path_tail
        ] )
    ; ( "trail"
      , [ Alcotest.test_case "no tools" `Quick test_no_tools_renders_nothing
        ; Alcotest.test_case "channel arguments are private" `Quick test_channel_drops_arguments
        ; Alcotest.test_case "deltas accumulate" `Quick test_argument_deltas_accumulate
        ; Alcotest.test_case "snapshot replaces" `Quick test_snapshot_replaces_deltas
        ; Alcotest.test_case "interleaved fragments and replacements" `Quick
            test_interleaved_fragments_and_replacements
        ; Alcotest.test_case "admission keeps occurrence correlation" `Quick
            test_admission_keeps_occurrence_correlation
        ; Alcotest.test_case "unknown id dropped" `Quick test_fragment_for_unknown_id_is_dropped
        ; Alcotest.test_case "repeated start" `Quick test_repeated_start_is_one_call
        ; Alcotest.test_case "executed calls of two runs" `Quick test_executed_calls_of_two_runs
        ; Alcotest.test_case "a later run gets the result of a cut call" `Quick
            test_a_later_run_gets_the_result_of_a_cut_call
        ; Alcotest.test_case "the calls that the end of the process cut" `Quick
            test_the_calls_that_the_end_of_the_process_cut
        ; Alcotest.test_case "order and branch" `Quick test_rows_keep_call_order_and_branch
        ; Alcotest.test_case "cap becomes a count" `Quick test_rows_past_the_cap_become_a_count
        ; Alcotest.test_case "no arguments" `Quick test_call_without_arguments_still_gets_a_row
        ; Alcotest.test_case "a cut row keeps no password" `Quick
            test_a_shortened_row_keeps_no_password
        ] )
    ]
;;
