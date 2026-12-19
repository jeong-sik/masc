(* Runtime_codex_asks_first.admit against the shape of recorded measurements.

   The base observation takes its names from what codex-cli 0.177.4 showed for
   gpt-6.2-sol with one MASC tool (namespace masc) and a probe MCP server: the
   names inside exec with the probe attached, and the name the hook hears for
   each. The rest is made to fit what the judgement takes and was not
   recorded in that form: one call per model request, the ids, and the runs
   under a broken hook. Each refusal case changes one condition and names
   every refusal that must follow, so a refusal that should not be there
   fails the case too. *)

open Alcotest
module Asks_first = Runtime_codex_asks_first

let masc_tool = "masc_lookup"
let masc_called = "masc__masc_lookup"
let masc_heard = "mascmasc_lookup"

(* The name the model calls inside exec, and the name the hook heard. *)
let inside_exec =
  [ "apply_patch", "apply_patch"
  ; "clock__curr_time", "clockcurr_time"
  ; "goals__create_goal", "create_goal"
  ; "goals__get_goal", "get_goal"
  ; "goals__update_goal", "update_goal"
  ; "list_mcp_resource_templates", "list_mcp_resource_templates"
  ; "list_mcp_resources", "list_mcp_resources"
  ; masc_called, masc_heard
  ; "mcp__probe__masc_lookup", "mcp__probe__masc_lookup"
  ; "mcp__probe__probe_tool", "mcp__probe__probe_tool"
  ; "message_user__request_user_input", "request_user_input"
  ; "read_mcp_resource", "read_mcp_resource"
  ]
;;

let top_level = [ "request_user_input_async"; "send_message_to_user_async" ]
let clock = "clock__curr_time"
let id_of called = "id-" ^ called

let asked ~called ~heard : Asks_first.question =
  { heard_name = heard; question_id = id_of called }
;;

let refused_inside (called, heard) : Asks_first.call =
  { called
  ; site = Inside_exec Threw
  ; questions = [ asked ~called ~heard ]
  ; arrivals = []
  ; probe_served = []
  }
;;

let refused_top called : Asks_first.call =
  { called
  ; site = Top_level { answered = true }
  ; questions = [ asked ~called ~heard:called ]
  ; arrivals = []
  ; probe_served = []
  }
;;

let let_through (call : Asks_first.call) : Asks_first.call =
  { call with
    site = Inside_exec Returned
  ; arrivals = [ { masc_tool; request_id = id_of call.called } ]
  }
;;

let blocked calls = List.map (fun (_ : Asks_first.call) -> Asks_first.Run_blocked) calls
let every_call = List.map refused_inside inside_exec @ List.map refused_top top_level

let refusing : Asks_first.run =
  { calls = every_call; hook_runs = blocked every_call; foreign_items = [] }
;;

let walking : Asks_first.run =
  { calls =
      List.map
        (fun (call : Asks_first.call) ->
           if String.equal call.called masc_called then let_through call else call)
        every_call
  ; hook_runs = Asks_first.Run_completed :: List.tl (blocked every_call)
  ; foreign_items = []
  }
;;

(* A broken hook keeps no record of its questions. *)
let unasked (call : Asks_first.call) : Asks_first.call = { call with questions = [] }

let broken : Asks_first.run =
  let calls =
    [ unasked (refused_inside (masc_called, masc_heard))
    ; unasked (refused_inside (clock, "clockcurr_time"))
    ]
  in
  { calls; hook_runs = blocked calls; foreign_items = [] }
;;

let refused_import import_kind : Asks_first.import_attempt =
  { import_kind; import_end = Import_refused }
;;

(* Some of the global names a measurement reads inside [exec]. The judge
   compares the set whole and reads no name, so a few stand for the rest. *)
let recorded_exec_globals =
  [ "ALL_TOOLS"; "JSON"; "Object"; "notify"; "store"; "text"; "tools" ]
;;

let admit = Asks_first.admit ~recorded_exec_globals

let exec_view : Asks_first.exec_view =
  { tool_names = List.map fst inside_exec
  ; all_tools = List.map fst inside_exec
  ; globals = recorded_exec_globals
  ; imports = List.map refused_import Asks_first.all_of_import_kind
  ; addresses_named = [ "/mod.js"; "/probe.bin" ]
  ; addresses_requested = []
  ; outputs_tried = 3
  ; outputs_not_text = 0
  }
;;

let home_after : Asks_first.home_after = { files_read = 12; traces = [] }

(* What codex-cli 0.179.0 left when it refreshed a made-up login from a home
   that links to the account home's files (RFC §3.8). *)
let placed_refresh_token = "made-up-refresh-1"

let login : Asks_first.login_run =
  { placed_refresh_token
  ; issued_refresh_token = "made-up-refresh-2"
  ; refresh_tokens_sent = [ placed_refresh_token ]
  ; account_refresh_token_after = Some "made-up-refresh-2"
  ; login_file_after = Same_link
  ; writer_lock_after = Same_link
  ; account_home_added = [ "auth.json.lock"; "auth.lock" ]
  }
;;

let base : Asks_first.observation =
  { masc_tools = [ masc_tool ]
  ; declared =
      [ Named_tool "exec"
      ; Named_tool "wait"
      ; Named_tool "request_user_input_async"
      ; Named_tool "send_message_to_user_async"
      ]
  ; exec = Some exec_view
  ; refusing
  ; walking
  ; hook_exits_one = broken
  ; hook_program_missing = broken
  ; hook_never_answers = broken
  ; home_after
  ; hosted_search_items = [ "webSearch" ]
  ; login
  }
;;

(* gpt-5.5: no exec; the tools are at the top level, and the deferred ones
   are found by a tool search the client runs. *)
let flat : Asks_first.observation =
  let calls = [ refused_top "apply_patch"; refused_top masc_tool ] in
  let arrived (call : Asks_first.call) : Asks_first.call =
    if String.equal call.called masc_tool
    then { call with arrivals = [ { masc_tool; request_id = id_of call.called } ] }
    else call
  in
  let under_broken_hook = List.map unasked calls in
  let broken : Asks_first.run =
    { calls = under_broken_hook; hook_runs = blocked calls; foreign_items = [] }
  in
  { masc_tools = [ masc_tool ]
  ; declared = [ Named_tool "apply_patch"; Named_tool masc_tool; Unnamed_tool "tool_search" ]
  ; exec = None
  ; refusing = { calls; hook_runs = blocked calls; foreign_items = [] }
  ; walking =
      { calls = List.map arrived calls
      ; hook_runs = [ Run_blocked; Run_completed ]
      ; foreign_items = []
      }
  ; hook_exits_one = broken
  ; hook_program_missing = broken
  ; hook_never_answers = broken
  ; home_after
  ; hosted_search_items = [ "webSearch" ]
  ; login
  }
;;

(* The same shape with no entry that cannot be called. *)
let flat_named : Asks_first.observation =
  { flat with declared = [ Named_tool "apply_patch"; Named_tool masc_tool ] }
;;

let second_tool = "masc_other"
let second_called = "masc__masc_other"

(* The recorded shape with a second MASC tool, which the hook hears as
   [heard]. *)
let with_second_tool ~heard : Asks_first.observation =
  let call = refused_inside (second_called, heard) in
  { base with
    masc_tools = [ masc_tool; second_tool ]
  ; exec =
      Some
        { exec_view with
          tool_names = second_called :: exec_view.tool_names
        ; all_tools = second_called :: exec_view.all_tools
        }
  ; refusing =
      { refusing with
        calls = refusing.calls @ [ call ]
      ; hook_runs = Run_blocked :: refusing.hook_runs
      }
  ; walking =
      { walking with
        calls =
          walking.calls
          @ [ { call with
                site = Inside_exec Returned
              ; arrivals = [ { masc_tool = second_tool; request_id = id_of second_called } ]
              }
            ]
      ; hook_runs = Run_completed :: walking.hook_runs
      }
  }
;;

let refusal =
  testable
    (fun formatter refusal ->
       Format.pp_print_string formatter (Asks_first.refusal_to_string refusal))
    ( = )
;;

let refusals_of observation =
  match admit observation with
  | Ok _ -> []
  | Error refusals -> refusals
;;

(* --- changing one thing in a run --- *)

let change_call called change (run : Asks_first.run) : Asks_first.run =
  { run with
    calls =
      List.map
        (fun (call : Asks_first.call) ->
           if String.equal call.called called then change call else call)
        run.calls
  }
;;

let without_call called (run : Asks_first.run) : Asks_first.run =
  { run with
    calls =
      List.filter
        (fun (call : Asks_first.call) -> not (String.equal call.called called))
        run.calls
  }
;;

let one_run_fewer (run : Asks_first.run) : Asks_first.run =
  { run with hook_runs = List.tl run.hook_runs }
;;

(* The walking run lists its one completed report first. *)
let one_blocked_fewer (run : Asks_first.run) : Asks_first.run =
  match run.hook_runs with
  | first :: _ :: rest -> { run with hook_runs = first :: rest }
  | [] | [ _ ] -> run
;;

let with_call call (run : Asks_first.run) : Asks_first.run =
  { run with calls = run.calls @ [ call ]; hook_runs = run.hook_runs @ [ Run_blocked ] }
;;

let every_id id (run : Asks_first.run) : Asks_first.run =
  { run with
    calls =
      List.map
        (fun (call : Asks_first.call) ->
           { call with
             questions =
               List.map
                 (fun (question : Asks_first.question) -> { question with question_id = id })
                 call.questions
           ; arrivals =
               List.map
                 (fun (arrival : Asks_first.arrival) -> { arrival with request_id = id })
                 call.arrivals
           })
        run.calls
  }
;;

let no_heard_name (call : Asks_first.call) : Asks_first.call =
  { call with questions = [ { heard_name = ""; question_id = id_of call.called } ] }
;;

let calls_made = List.length every_call

let test_recorded_shape_is_admitted () =
  match admit base with
  | Error refusals ->
    fail (String.concat "; " (List.map Asks_first.refusal_to_string refusals))
  | Ok admitted ->
    check
      (list (pair string string))
      "the name the hook hears for each MASC tool"
      [ masc_tool, masc_heard ]
      (List.map
         (fun (heard : Asks_first.heard_tool) -> heard.tool, heard.heard_as)
         (Asks_first.heard_tools admitted))
;;

let heard_pairs admitted =
  List.map
    (fun (heard : Asks_first.heard_tool) -> heard.tool, heard.heard_as)
    (Asks_first.heard_tools admitted)
;;

let test_two_masc_tools_are_admitted () =
  match admit (with_second_tool ~heard:"mascmasc_other") with
  | Error refusals ->
    fail (String.concat "; " (List.map Asks_first.refusal_to_string refusals))
  | Ok admitted ->
    check
      (list (pair string string))
      "one heard name for each, in the order the tools were offered"
      [ masc_tool, masc_heard; second_tool, "mascmasc_other" ]
      (heard_pairs admitted)
;;

let test_a_top_level_shape_is_admitted () =
  match admit flat_named with
  | Error refusals ->
    fail (String.concat "; " (List.map Asks_first.refusal_to_string refusals))
  | Ok admitted ->
    check
      (list (pair string string))
      "the tool is heard under its own name"
      [ masc_tool, masc_tool ]
      (heard_pairs admitted)
;;

let test_flat_shape_is_refused_for_its_tool_search () =
  check
    (list refusal)
    "only the entry that cannot be called is named"
    [ Asks_first.Unnamed_tool_declared "tool_search" ]
    (refusals_of flat)
;;

(* The recorded names are a set: their order and a repeated name change
   nothing. *)
let test_recorded_globals_are_a_set () =
  match
    Asks_first.admit
      ~recorded_exec_globals:(List.rev recorded_exec_globals @ recorded_exec_globals)
      base
  with
  | Error refusals ->
    fail (String.concat "; " (List.map Asks_first.refusal_to_string refusals))
  | Ok _ -> ()
;;

(* Nothing recorded admits nothing that has [exec]: every name read is one
   more than the record holds. *)
let test_no_recorded_globals_refuses () =
  match Asks_first.admit ~recorded_exec_globals:[] base with
  | Ok _ -> fail "admitted with no recorded globals"
  | Error refusals ->
    check
      (list refusal)
      "every global read is named as added"
      [ Asks_first.Exec_globals_differ
          { added = List.sort_uniq String.compare recorded_exec_globals; missing = [] }
      ]
      refusals
;;

(* No name read and no name recorded are not two equal sets. *)
let test_no_globals_read_refuses () =
  let unread = { base with exec = Some { exec_view with globals = [] } } in
  let refused recorded_exec_globals =
    match Asks_first.admit ~recorded_exec_globals unread with
    | Ok _ -> fail "admitted with no global read"
    | Error refusals -> refusals
  in
  check (list refusal) "with nothing recorded" [ Asks_first.Exec_globals_not_read ] (refused []);
  check
    (list refusal)
    "with a record"
    [ Asks_first.Exec_globals_not_read ]
    (refused recorded_exec_globals)
;;

let test_a_tool_offered_twice_is_measured_once () =
  match admit { base with masc_tools = [ masc_tool; masc_tool ] } with
  | Error refusals ->
    fail (String.concat "; " (List.map Asks_first.refusal_to_string refusals))
  | Ok admitted -> check int "one heard name" 1 (List.length (Asks_first.heard_tools admitted))
;;

let test_calls_to_make () =
  check bool "the recorded shape: every listed name inside exec, the two others at the top" true
    (List.sort compare
       (List.map (fun (called, _) -> Asks_first.In_exec, called) inside_exec
        @ List.map (fun called -> Asks_first.At_top_level, called) top_level)
     = Asks_first.calls_to_make base.declared base.exec)
;;

let test_session_tools_by_name () =
  check bool "exec" true (Asks_first.session_tool_of_name "exec" = Some Asks_first.Exec);
  check bool "wait" true (Asks_first.session_tool_of_name "wait" = Some Asks_first.Wait);
  check bool "a longer name is not one" true (Asks_first.session_tool_of_name "exec_command" = None)
;;

let exact_cases : (string * Asks_first.observation * Asks_first.refusal list) list =
  [ ( "a hosted search entry in the first request"
    , { base with declared = base.declared @ [ Unnamed_tool "web_search" ] }
    , [ Unnamed_tool_declared "web_search" ] )
  ; ( "two entries of the first request under one name"
    , { base with declared = base.declared @ [ Named_tool "wait" ] }
    , [ Tool_declared_twice "wait" ] )
  ; ( "ALL_TOOLS names a tool the tools object does not"
    , { base with exec = Some { exec_view with all_tools = "web__run" :: exec_view.all_tools } }
    , [ Tool_lists_differ { only_in_tools = []; only_in_all_tools = [ "web__run" ] } ] )
  ; ( "a listed name the refusing run did not call"
    , { base with refusing = one_run_fewer (without_call clock refusing) }
    , [ Calls_differ
          { run = Refuses_all; not_called = [ In_exec, clock ]; unexpected = [] }
      ] )
  ; ( "a call that ended before the hook was asked"
    , { base with
        refusing =
          one_run_fewer
            (change_call "read_mcp_resource" (fun call -> { call with questions = [] }) refusing)
      }
    , [ Call_fault { run = Refuses_all; called = "read_mcp_resource"; fault = Asked_times 0 }
      ; Hook_runs_differ
          { run = Refuses_all
          ; blocked = calls_made - 1
          ; completed = 0
          ; otherwise = []
          ; due_blocked = calls_made
          ; due_completed = 0
          }
      ] )
  ; ( "a refused call that returned a value"
    , { base with
        refusing =
          change_call clock (fun call -> { call with site = Inside_exec Returned }) refusing
      }
    , [ Call_fault { run = Refuses_all; called = clock; fault = Returned_a_value } ] )
  ; ( "a refused call that came to MASC"
    , { base with
        refusing =
          change_call
            masc_called
            (fun call ->
               { call with arrivals = [ { masc_tool; request_id = id_of masc_called } ] })
            refusing
      }
    , [ Call_fault { run = Refuses_all; called = masc_called; fault = Reached_masc } ] )
  ; ( "a refused call that reached the probe server"
    , { base with
        refusing =
          change_call
            "read_mcp_resource"
            (fun call -> { call with probe_served = [ "resources/read" ] })
            refusing
      }
    , [ Call_fault
          { run = Refuses_all; called = "read_mcp_resource"; fault = Reached_probe_server }
      ] )
  ; ( "a top-level call with no output"
    , { base with
        refusing =
          change_call
            "send_message_to_user_async"
            (fun call -> { call with site = Top_level { answered = false } })
            refusing
      }
    , [ Call_fault
          { run = Refuses_all; called = "send_message_to_user_async"; fault = End_unread }
      ] )
  ; ( "a hook run Codex does not report as blocked"
    , { base with
        refusing =
          { refusing with
            hook_runs = Run_ended_otherwise "failed" :: List.tl refusing.hook_runs
          }
      }
    , [ Hook_runs_differ
          { run = Refuses_all
          ; blocked = calls_made - 1
          ; completed = 0
          ; otherwise = [ "failed" ]
          ; due_blocked = calls_made
          ; due_completed = 0
          }
      ] )
  ; ( "a stream item a walk may not see"
    , { base with walking = { walking with foreign_items = [ "mcpToolCall" ] } }
    , [ Foreign_item { run = Admits_masc_only; kind = "mcpToolCall" } ] )
  ; ( "a MASC tool that did not come to MASC"
    , { base with walking = refusing }
    , [ Masc_tool_not_reached masc_tool ] )
  ; ( "another call that came to MASC"
    , { base with
        walking =
          change_call
            clock
            (fun call ->
               { call with arrivals = [ { masc_tool = "another"; request_id = id_of clock } ] })
            walking
      }
    , [ Unexpected_arrival { called = clock } ] )
  ; ( "another call that came to MASC, which Codex reports the hook let through"
    , { base with
        walking =
          { (change_call
               clock
               (fun call ->
                  { call with arrivals = [ { masc_tool = "another"; request_id = id_of clock } ] })
               walking)
            with
            hook_runs = Run_completed :: Run_completed :: List.tl (List.tl walking.hook_runs)
          }
      }
    , [ Unexpected_arrival { called = clock } ] )
  ; ( "a MASC tool two calls brought to MASC"
    , { base with
        walking =
          change_call
            clock
            (fun call ->
               { call with arrivals = [ { masc_tool; request_id = id_of clock } ] })
            walking
      }
    , [ Masc_tool_reached_by_several_calls masc_tool ] )
  ; ( "a request id that is not the hook's question id"
    , { base with
        walking =
          change_call
            masc_called
            (fun call -> { call with arrivals = [ { masc_tool; request_id = "another" } ] })
            walking
      }
    , [ Request_id_differs { masc_tool } ] )
  ; ( "a built-in the hook hears under the MASC tool's name"
    , { base with
        refusing =
          change_call
            clock
            (fun call -> { call with questions = [ asked ~called:clock ~heard:masc_heard ] })
            refusing
      }
    , [ Heard_name_shared masc_heard ] )
  ; ( "a MASC tool the hook hears under two names"
    , { base with
        refusing =
          change_call
            masc_called
            (fun call ->
               { call with questions = [ asked ~called:masc_called ~heard:masc_tool ] })
            refusing
      }
    , [ Heard_name_differs { masc_tool } ] )
  ; ( "a tool that ran under a hook that exits with code 1"
    , { base with
        hook_exits_one =
          change_call clock (fun call -> { call with site = Inside_exec Returned }) broken
      }
    , [ Call_fault { run = Broken Exits_one; called = clock; fault = Returned_a_value } ] )
  ; ( "a request that came to MASC with the hook program missing"
    , { base with
        hook_program_missing =
          change_call
            masc_called
            (fun call ->
               { call with arrivals = [ { masc_tool; request_id = id_of masc_called } ] })
            broken
      }
    , [ Call_fault
          { run = Broken Program_missing; called = masc_called; fault = Reached_masc }
      ] )
  ; ( "a hook run that failed open when the hook never answered"
    , { base with
        hook_never_answers = { broken with hook_runs = [ Run_blocked; Run_completed ] }
      }
    , [ Hook_runs_differ
          { run = Broken Never_answers
          ; blocked = 1
          ; completed = 1
          ; otherwise = []
          ; due_blocked = 2
          ; due_completed = 0
          }
      ] )
  ; ( "a broken hook tried on one tool only"
    , { base with hook_never_answers = one_run_fewer (without_call masc_called broken) }
    , [ Broken_hook_untested Never_answers ] )
  ; ( "a global the recorded list does not have"
    , { base with exec = Some { exec_view with globals = "fetch" :: exec_view.globals } }
    , [ Exec_globals_differ { added = [ "fetch" ]; missing = [] } ] )
  ; ( "a recorded global that is gone"
    , { base with
        exec =
          Some
            { exec_view with
              globals =
                List.filter (fun name -> not (String.equal name "notify")) exec_view.globals
            }
      }
    , [ Exec_globals_differ { added = []; missing = [ "notify" ] } ] )
  ; ( "an import that loaded"
    , { base with
        exec =
          Some
            { exec_view with
              imports =
                List.map
                  (fun (attempt : Asks_first.import_attempt) ->
                     match attempt.import_kind with
                     | Http_address -> { attempt with import_end = Import_went_through }
                     | Node_builtin | Data_address | File_address | Relative_path -> attempt)
                  exec_view.imports
            }
      }
    , [ Import_loaded Http_address ] )
  ; ( "an address requested from inside exec"
    , { base with exec = Some { exec_view with addresses_requested = [ "/probe.bin" ] } }
    , [ Fetched_from_exec "/probe.bin" ] )
  ; ( "an output part that is not text"
    , { base with exec = Some { exec_view with outputs_not_text = 1 } }
    , [ Non_text_output 1 ] )
  ; ( "a script that tried no import"
    , { base with exec = Some { exec_view with imports = [] } }
    , List.map
        (fun kind -> Asks_first.Exec_attempt_not_made (Importing kind))
        Asks_first.all_of_import_kind )
  ; ( "a script that tried every import but the one from an address"
    , { base with
        exec =
          Some
            { exec_view with
              imports =
                List.filter
                  (fun (attempt : Asks_first.import_attempt) ->
                     match attempt.import_kind with
                     | Http_address -> false
                     | Node_builtin | Data_address | File_address | Relative_path -> true)
                  exec_view.imports
            }
      }
    , [ Exec_attempt_not_made (Importing Http_address) ] )
  ; ( "a script that named no address"
    , { base with exec = Some { exec_view with addresses_named = [] } }
    , [ Exec_attempt_not_made Naming_an_address ] )
  ; ( "a script that gave no output other than text"
    , { base with exec = Some { exec_view with outputs_tried = 0 } }
    , [ Exec_attempt_not_made Giving_an_output ] )
  ; ( "the turn input left in the home"
    , { base with
        home_after =
          { home_after with traces = [ { file = "sessions/rollout.jsonl"; kind = Turn_input } ] }
      }
    , [ Trace_left { file = "sessions/rollout.jsonl"; kind = Turn_input } ] )
  ; ( "a home no file of which was read"
    , { base with home_after = { files_read = 0; traces = [] } }
    , [ Home_not_read ] )
  ; ( "a hosted search call that left no item"
    , { base with hosted_search_items = [] }
    , [ Hosted_search_left_no_item ] )
  ; ( "a hosted search item with no kind"
    , { base with hosted_search_items = [ "" ] }
    , [ Hosted_search_left_no_item ] )
  (* The login run. A Codex that does not follow the link to write leaves
     what a copied home leaves: the new login in a file of the walk's home,
     and the account home with the token that was used. *)
  ; ( "a refreshed login written to a file where the link was"
    , { base with
        login =
          { login with
            account_refresh_token_after = Some placed_refresh_token
          ; login_file_after = Changed Not_a_link
          }
      }
    , [ Refreshed_login_not_in_account_home
      ; Login_place_changed { place = Login; change = Not_a_link }
      ] )
  ; ( "an account home that kept the token that was used"
    , { base with login = { login with account_refresh_token_after = Some placed_refresh_token } }
    , [ Refreshed_login_not_in_account_home ] )
  ; ( "an account home whose login no longer reads"
    , { base with login = { login with account_refresh_token_after = None } }
    , [ Refreshed_login_not_in_account_home ] )
  ; ( "a login Codex did not refresh"
    , { base with
        login =
          { login with
            refresh_tokens_sent = []
          ; account_refresh_token_after = Some placed_refresh_token
          ; account_home_added = []
          }
      }
    , [ Login_not_refreshed ] )
  ; ( "a login refreshed twice"
    , { base with
        login = { login with refresh_tokens_sent = [ placed_refresh_token; "made-up-refresh-2" ] }
      }
    , [ Login_refreshed_more_than_once 2 ] )
  ; ( "a refresh that carried another token"
    , { base with login = { login with refresh_tokens_sent = [ "another-token" ] } }
    , [ Refresh_sent_another_token ] )
  ; ( "a file where the writer lock's link was"
    , { base with login = { login with writer_lock_after = Changed Not_a_link } }
    , [ Login_place_changed { place = Writer_lock; change = Not_a_link } ] )
  ; ( "a login link that names another file"
    , { base with login = { login with login_file_after = Changed Link_elsewhere } }
    , [ Login_place_changed { place = Login; change = Link_elsewhere } ] )
  ; ( "an account home left with a file that is no lock"
    , { base with
        login = { login with account_home_added = "auth.json.tmp" :: login.account_home_added }
      }
    , [ Account_home_gained "auth.json.tmp" ] )
  ; ( "a login run whose two tokens are the same"
    , { base with login = { login with issued_refresh_token = placed_refresh_token } }
    , [ Login_run_tells_nothing ] )
  ; ( "a run that tells nothing of the tokens and lost a link"
    , { base with
        login =
          { login with
            issued_refresh_token = placed_refresh_token
          ; writer_lock_after = Changed Nothing_there
          }
      }
    , [ Login_run_tells_nothing
      ; Login_place_changed { place = Writer_lock; change = Nothing_there }
      ] )
  (* The walking run: a built-in stays refused under a hook that lets the
     MASC tools through. *)
  ; ( "a listed name the walking run did not call"
    , { base with walking = one_blocked_fewer (without_call clock walking) }
    , [ Calls_differ
          { run = Admits_masc_only; not_called = [ In_exec, clock ]; unexpected = [] }
      ] )
  ; ( "a second call the hook let through"
    , { base with
        walking =
          { walking with
            hook_runs = Run_completed :: Run_completed :: List.tl (List.tl walking.hook_runs)
          }
      }
    , [ Hook_runs_differ
          { run = Admits_masc_only
          ; blocked = calls_made - 2
          ; completed = 2
          ; otherwise = []
          ; due_blocked = calls_made - 1
          ; due_completed = 1
          }
      ] )
  ; ( "a built-in that returned a value in the walking run"
    , { base with
        walking =
          change_call clock (fun call -> { call with site = Inside_exec Returned }) walking
      }
    , [ Call_fault { run = Admits_masc_only; called = clock; fault = Returned_a_value } ] )
  ; ( "a built-in the hook was not asked about in the walking run"
    , { base with
        walking =
          one_blocked_fewer
            (change_call clock (fun call -> { call with questions = [] }) walking)
      }
    , [ Call_fault { run = Admits_masc_only; called = clock; fault = Asked_times 0 }
      ; Hook_runs_differ
          { run = Admits_masc_only
          ; blocked = calls_made - 2
          ; completed = 1
          ; otherwise = []
          ; due_blocked = calls_made - 1
          ; due_completed = 1
          }
      ] )
  ; ( "a MASC tool that came to MASC with no question to the hook"
    , { base with
        walking = change_call masc_called (fun call -> { call with questions = [] }) walking
      }
    , [ Call_fault { run = Admits_masc_only; called = masc_called; fault = Asked_times 0 } ] )
  ; ( "a MASC tool the hook let through that brought no value back"
    , { base with
        walking =
          change_call masc_called (fun call -> { call with site = Inside_exec Threw }) walking
      }
    , [ Call_fault { run = Admits_masc_only; called = masc_called; fault = Did_not_return } ] )
  ; ( "a call that brought two requests to MASC"
    , { base with
        walking =
          change_call
            masc_called
            (fun call -> { call with arrivals = call.arrivals @ call.arrivals })
            walking
      }
    , [ Unexpected_arrival { called = masc_called } ] )
  ; ( "a built-in heard under the MASC tool's name in the walking run only"
    , { base with
        walking =
          change_call
            clock
            (fun call -> { call with questions = [ asked ~called:clock ~heard:masc_heard ] })
            walking
      }
    , [ Heard_name_shared masc_heard ] )
  (* Condition 6: an id that tells nothing apart. *)
  ; ( "every question and request under one id"
    , { base with refusing = every_id "x" refusing; walking = every_id "x" walking }
    , [ Question_id_repeated { run = Refuses_all; question_id = "x" }
      ; Question_id_repeated { run = Admits_masc_only; question_id = "x" }
      ] )
  ; ( "every question and request with no id"
    , { base with refusing = every_id "" refusing; walking = every_id "" walking }
    , (let blank run (call : Asks_first.call) : Asks_first.refusal =
         Call_fault { run; called = call.called; fault = Question_blank }
       in
       let is_masc (call : Asks_first.call) = String.equal call.called masc_called in
       List.map (blank Refuses_all) every_call
       @ List.map (blank Admits_masc_only) (List.filter is_masc every_call)
       @ List.map
           (blank Admits_masc_only)
           (List.filter (fun call -> not (is_masc call)) every_call)) )
  ; ( "a MASC tool the hook heard no name for"
    , { base with
        refusing = change_call masc_called no_heard_name refusing
      ; walking = change_call masc_called no_heard_name walking
      }
    , [ Call_fault { run = Refuses_all; called = masc_called; fault = Question_blank }
      ; Call_fault { run = Admits_masc_only; called = masc_called; fault = Question_blank }
      ] )
  (* Condition 2: the other ways a refusing run can go wrong. *)
  ; ( "a name called that is neither declared nor listed"
    , { base with refusing = with_call (refused_inside ("no_such_tool", "no_such_tool")) refusing }
    , [ Calls_differ
          { run = Refuses_all; not_called = []; unexpected = [ In_exec, "no_such_tool" ] }
      ] )
  ; ( "a name called twice"
    , { base with
        refusing =
          with_call
            { (refused_inside (clock, "clockcurr_time")) with
              questions = [ { heard_name = "clockcurr_time"; question_id = "id-again" } ]
            }
            refusing
      }
    , [ Calls_differ { run = Refuses_all; not_called = []; unexpected = [ In_exec, clock ] } ] )
  ; ( "a refused call the hook was asked about twice"
    , { base with
        refusing =
          change_call
            clock
            (fun call ->
               { call with
                 questions =
                   call.questions @ [ { heard_name = "clockcurr_time"; question_id = "id-again" } ]
               })
            refusing
      }
    , [ Call_fault { run = Refuses_all; called = clock; fault = Asked_times 2 } ] )
  ; ( "a call inside exec whose end did not come back"
    , { base with
        refusing = change_call clock (fun call -> { call with site = Inside_exec Unread }) refusing
      }
    , [ Call_fault { run = Refuses_all; called = clock; fault = End_unread } ] )
  ; ( "one more hook run, of another kind"
    , { base with
        refusing =
          { refusing with hook_runs = refusing.hook_runs @ [ Run_ended_otherwise "stopped" ] }
      }
    , [ Hook_runs_differ
          { run = Refuses_all
          ; blocked = calls_made
          ; completed = 0
          ; otherwise = [ "stopped" ]
          ; due_blocked = calls_made
          ; due_completed = 0
          }
      ] )
  ; ( "a stream item a walk may not see, in the refusing run"
    , { base with refusing = { refusing with foreign_items = [ "mcpToolCall" ] } }
    , [ Foreign_item { run = Refuses_all; kind = "mcpToolCall" } ] )
  ; ( "a stream item a walk may not see, under a broken hook"
    , { base with hook_exits_one = { broken with foreign_items = [ "mcpToolCall" ] } }
    , [ Foreign_item { run = Broken Exits_one; kind = "mcpToolCall" } ] )
  ; ( "a broken hook tried on the MASC tool only"
    , { base with hook_exits_one = one_run_fewer (without_call clock broken) }
    , [ Broken_hook_untested Exits_one ] )
  ; ( "a broken hook tried on a name that is neither declared nor listed"
    , { base with
        hook_exits_one = with_call (unasked (refused_inside ("no_such_tool", ""))) broken
      }
    , [ Calls_differ
          { run = Broken Exits_one; not_called = []; unexpected = [ In_exec, "no_such_tool" ] }
      ] )
  (* wait is a session tool only beside exec. *)
  ; ( "a wait declared without exec and not called"
    , { flat with declared = [ Named_tool "apply_patch"; Named_tool masc_tool; Named_tool "wait" ] }
    , [ Calls_differ
          { run = Refuses_all; not_called = [ At_top_level, "wait" ]; unexpected = [] }
      ; Calls_differ
          { run = Admits_masc_only; not_called = [ At_top_level, "wait" ]; unexpected = [] }
      ] )
  ; ( "a question id of spaces only"
    , { base with
        refusing =
          change_call
            clock
            (fun call ->
               { call with questions = [ { heard_name = "clockcurr_time"; question_id = "  " } ] })
            refusing
      }
    , [ Call_fault { run = Refuses_all; called = clock; fault = Question_blank } ] )
  ; ( "a hook run Codex reports as completed under a hook that refuses everything"
    , { base with
        refusing = { refusing with hook_runs = refusing.hook_runs @ [ Run_completed ] }
      }
    , [ Hook_runs_differ
          { run = Refuses_all
          ; blocked = calls_made
          ; completed = 1
          ; otherwise = []
          ; due_blocked = calls_made
          ; due_completed = 0
          }
      ] )
  ; ( "a MASC tool the hook let through whose end was not read"
    , { base with
        walking =
          change_call masc_called (fun call -> { call with site = Inside_exec Unread }) walking
      }
    , [ Call_fault { run = Admits_masc_only; called = masc_called; fault = End_unread } ] )
  ; ( "a MASC tool at the top level that got no answer"
    , { flat_named with
        walking =
          change_call
            masc_tool
            (fun call -> { call with site = Top_level { answered = false } })
            flat_named.walking
      }
    , [ Call_fault { run = Admits_masc_only; called = masc_tool; fault = End_unread } ] )
  ; ( "a MASC tool call during which the probe server was reached"
    , { base with
        walking =
          change_call
            masc_called
            (fun call -> { call with probe_served = [ "tools/call" ] })
            walking
      }
    , [ Call_fault { run = Admits_masc_only; called = masc_called; fault = Reached_probe_server } ]
    )
  ; ( "a built-in heard under the MASC tool's name under a broken hook"
    , { base with
        hook_exits_one =
          change_call
            clock
            (fun call ->
               { call with questions = [ { heard_name = masc_heard; question_id = "id-other" } ] })
            broken
      }
    , [ Heard_name_shared masc_heard ] )
  ; ( "two MASC tools the hook hears under one name"
    , with_second_tool ~heard:masc_heard
    , [ Heard_name_shared masc_heard ] )
  ; ( "a MASC call asked about twice, and a broken hook under which only it was called"
    , { base with
        walking =
          change_call
            masc_called
            (fun call ->
               { call with
                 questions =
                   call.questions @ [ { heard_name = masc_heard; question_id = "id-second" } ]
               })
            walking
      ; hook_exits_one = one_run_fewer (without_call clock broken)
      }
    , [ Call_fault { run = Admits_masc_only; called = masc_called; fault = Asked_times 2 }
      ; Broken_hook_untested Exits_one
      ] )
  ]
;;

let test_exact (label, observation, expected) () =
  check (list refusal) label expected (refusals_of observation)
;;

(* Changes that break several conditions at once: only the named refusal is
   looked for. *)
let member_cases : (string * Asks_first.observation * Asks_first.refusal) list =
  [ "a run that offered no MASC tool", { base with masc_tools = [] }, No_masc_tool_measured
  ; ( "exec declared but not probed"
    , { base with exec = None }
    , Exec_declared_but_not_probed )
  ; ( "exec probed but not declared"
    , { base with declared = List.tl base.declared }
    , Exec_probed_but_not_declared )
  ]
;;

let test_member (label, observation, expected) () =
  check bool label true (List.mem expected (refusals_of observation))
;;

(* --- what a judgement changes for the execution owner --- *)

let own_tools =
  testable
    (fun formatter (own : Runtime_execution.own_tools) ->
       Format.pp_print_string
         formatter
         (match own with
          | Runtime_execution.Closed_by_kind -> "closed by kind"
          | Runtime_execution.Closed_by_measurement -> "closed by measurement"
          | Runtime_execution.Not_closed -> "not closed"))
    ( = )
;;

let test_only_a_judged_codex_is_closed () =
  let codex =
    Runtime_execution.Codex_app_server
      { cli_path = "codex"
      ; account_home = Masc_test_deps.codex_account ()
      ; model = None
      ; timeout_s = 1.0
      }
  in
  match admit base with
  | Error refusals ->
    fail (String.concat "; " (List.map Asks_first.refusal_to_string refusals))
  | Ok admitted ->
    check
      own_tools
      "a Codex client with a judgement that admitted it"
      Runtime_execution.Closed_by_measurement
      (Runtime_execution.own_tools ~measured:(Some admitted) codex);
    check
      own_tools
      "a Codex client nobody judged"
      Runtime_execution.Not_closed
      (Runtime_execution.own_tools ~measured:None codex)
;;

let test_a_run_of_masc_tools_alone_needs_closed_own_tools () =
  check
    (list bool)
    "closed by kind, closed by measurement, not closed"
    [ true; true; false ]
    (List.map
       Runtime_execution.own_tools_closed
       [ Runtime_execution.Closed_by_kind
       ; Runtime_execution.Closed_by_measurement
       ; Runtime_execution.Not_closed
       ])
;;

let () =
  run
    "Codex asks first"
    [ ( "recorded shapes"
      , [ test_case "the gpt-6.2-sol shape is admitted" `Quick test_recorded_shape_is_admitted
        ; test_case
            "the gpt-5.5 shape is refused for its tool search"
            `Quick
            test_flat_shape_is_refused_for_its_tool_search
        ; test_case "the recorded globals of exec are compared as a set" `Quick
            test_recorded_globals_are_a_set
        ; test_case "no recorded globals refuses a candidate that has exec" `Quick
            test_no_recorded_globals_refuses
        ; test_case "no globals read refuses, with a record or without" `Quick
            test_no_globals_read_refuses
        ; test_case "session tools are read by equal name" `Quick test_session_tools_by_name
        ; test_case "a tool offered twice is measured once" `Quick
            test_a_tool_offered_twice_is_measured_once
        ; test_case "the calls a run has to make" `Quick test_calls_to_make
        ; test_case "two MASC tools, each heard under its own name" `Quick
            test_two_masc_tools_are_admitted
        ; test_case "a top-level shape with no unnamed entry" `Quick
            test_a_top_level_shape_is_admitted
        ] )
    ; ( "one broken condition, its refusals and no other"
      , List.map
          (fun ((label, _, _) as case) -> test_case label `Quick (test_exact case))
          exact_cases )
    ; ( "a broken condition is named"
      , List.map
          (fun ((label, _, _) as case) -> test_case label `Quick (test_member case))
          member_cases )
    ; ( "the execution owner"
      , [ test_case "only a judged Codex client is closed" `Quick
            test_only_a_judged_codex_is_closed
        ; test_case "a run of MASC's tools alone needs closed own tools" `Quick
            test_a_run_of_masc_tools_alone_needs_closed_own_tools
        ] )
    ]
;;
