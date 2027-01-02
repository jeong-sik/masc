(** The finished turns in which a Keeper used a connected service
    ([Keeper_connector_turns]), and [Query.connectorTurns] over them.

    The writers the server uses make every record: the turn log, the tool-call
    ledger, the turn's journal and the schedule store. The connected service is
    declared here, so these tests pin nothing of a shipped one. *)

open Masc
module Turns = Keeper_connector_turns
module Closing = Keeper_turn_closing
module Turn_log = Keeper_turn_log
module Store = Keeper_turn_log_store
module Events = Keeper_chat_events
module Journal = Keeper_chat_event_log
module Ledger = Keeper_tool_call_log

let ok what = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" what detail
;;

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let write_file path text =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let append_text path text =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path (fun channel ->
    Out_channel.output_string channel text)
;;

(* {1 A workspace with a connected service} *)

let service = "tracker"

let declaration =
  {|
id = "tracker"
label = "Tracker"
mcp_url = "https://mcp.tracker.test/mcp"
access_token_env = "TRACKER_ACCESS_TOKEN"
expires_at_env = "TRACKER_ACCESS_TOKEN_EXPIRES_AT"
refresh_token_file = "/home/keeper/.tracker/refresh_token"
renew_before_sec = 600

[[works_on]]
label = "ticket"
id = "{key}"
url = "https://tracker.test/browse/{key}"
|}
;;

(* A Keeper's row names the runtime the Keeper runs on, and fails when none is
   loaded. No test calls this one. *)
let runtime_declaration =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}
;;

(* The ledger stamps a call with the time it is logged. By default turns
   bracket [now], the time the workspace was made, by a minute before and
   at least an hour after. The boundary tests set the clock explicitly. *)
type workspace =
  { config : Workspace.config
  ; now : float
  ; domain_mgr : Eio.Domain_manager.ty Eio.Resource.t
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  }

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Masc_test_deps.setup_test_workspace () in
  let declared_before = Keeper_oauth_declarations.runtime_dirs () in
  let runtime_before = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Option.iter
        (fun ledger_dir -> Keeper_tool_call_index.forget_for_ledger ~ledger_dir)
        (Ledger.store_dir ());
      Ledger.reset_for_testing ();
      (match declared_before with
       | Some dirs -> Keeper_oauth_declarations.set_runtime_dirs dirs
       | None -> Keeper_oauth_declarations.clear_runtime_dirs ());
      Runtime_config_commit.For_testing.restore runtime_before;
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
      let overrides_dir = Filename.concat base_path "identity-overrides" in
      write_file (Filename.concat overrides_dir (service ^ ".toml")) declaration;
      Keeper_oauth_declarations.set_runtime_dirs
        { Keeper_oauth_declarations.identity_dir = None; overrides_dir; client_setup_dir = None };
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file runtime_path runtime_declaration;
      Runtime.init_default ~config_path:runtime_path |> ok "runtime.toml";
      let config = Workspace.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      Ledger.init ~base_path ();
      f { config; now = Unix.gettimeofday (); domain_mgr = Eio.Stdenv.domain_mgr env;
          clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t) })
;;

(* {1 Records} *)

let log_id =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> Alcotest.fail "the test log id is not 32 hexadecimal characters"
;;

let mark : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages = 0
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let log_path ws keeper =
  Store.path_for_keepers_dir
    ~keepers_dir:(Workspace.keepers_runtime_dir ws.config)
    ~keeper_id:keeper
;;

let log_end path =
  match Store.read_tail path with
  | Ok Store.Nothing_written -> 0
  | Ok (Store.Written { rows_end; _ }) -> rows_end
  | Error error -> Alcotest.failf "turn log: %s" (Store.read_error_to_string error)
;;

(* Appends a line to the Keeper's turn log and answers where it starts. *)
let append ws keeper line =
  let path = log_path ws keeper in
  let at_end = log_end path in
  match Store.append ~path ~at_end (line, []) with
  | Ok _ -> at_end
  | Error _ -> Alcotest.fail "the turn log refused a line"
;;

let write_catalog ws keeper tools =
  let tool name =
    `Assoc
      [ "name", `String name
      ; "description", `String "works on a ticket"
      ; "input_schema", `Assoc [ "type", `String "object" ]
      ]
  in
  write_file
    (Keeper_identity_tools.catalog_path ~base_path:ws.config.Workspace.base_path
       ~keeper_name:keeper ~provider_id:service ~account:Keeper_oauth_account.default)
    (Yojson.Safe.to_string
       (`Assoc
           [ "provider_id", `String service
           ; "provider_label", `String "Tracker"
           ; "discovered_at", `Float 1786000000.0
           ; "tools", `List (List.map tool tools)
           ]))
;;

(* A Keeper with the service attached and its turn log begun. *)
let attach ws keeper =
  write_catalog ws keeper [ "get_ticket" ];
  ignore
    (append ws keeper (Turn_log.Log_started { id = log_id; at = ws.now -. 120.; mark }) : int)
;;

let trace keeper = "trace-" ^ keeper
let turn_ref keeper number = Ids.Turn_ref.make ~trace_id:(trace keeper) ~absolute_turn:number

let open_turn ws keeper ?(write = append ws keeper) ?(at = ws.now -. 60.)
    ?(task = Turn_log.No_task) ?(stimuli = []) number =
  write
    (Turn_log.Opened
       { at
       ; turn_ref = turn_ref keeper number
       ; runtime = "runtime-a"
       ; task
       ; stimuli
       ; baseline = mark
       })
;;

let close_turn_at ws keeper ?(write = append ws keeper) ?(outcome = Turn_log.Completed) ~opened at =
  ignore
    (write
       (Turn_log.Closed
          { turn = opened
          ; at
          ; outcome
          ; after = mark
          ; unattributed = []
          ; own = []
          })
     : int)
;;

(* A turn with a larger [closes] closes later. *)
let close_turn ws keeper ?outcome ~opened ~closes () =
  close_turn_at ws keeper ?outcome ~opened (ws.now +. 3600. +. float_of_int closes)
;;

type call =
  { tool : string
  ; input : (string * Yojson.Safe.t) list
  ; outcome : Tool_result.tool_call_outcome
  ; disposition : (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition option
  }

let ticket ?(outcome = Tool_result.Ok) ?disposition ?(arguments = []) key =
  { tool = "tracker_get_ticket"
  ; input = ("key", `String key) :: arguments
  ; outcome
  ; disposition
  }
;;

(* A call of the Keeper's own tool. Its argument is named as the service's is. *)
let own_call = { (ticket "T-9") with tool = "Read" }

let log_calls keeper number calls =
  List.iter
    (fun call ->
      Ledger.log_call ~keeper_name:keeper ~tool_name:call.tool
        ~input:(`Assoc call.input)
        ~output_text:"{}" ~duration_ms:1.0 ~wire_outcome:call.outcome
        ?disposition:call.disposition ~trace_id:(trace keeper) ~keeper_turn_id:number ())
    calls;
  Ledger.flush_now ()
;;

let text_block text =
  [ Events.Agent_core_content_block_start
      { index = 0; content_type = "text"; tool_call_id = None; tool_call_name = None }
  ; Events.Text_delta { text; response = Events.Server_text }
  ; Events.Agent_core_content_block_stop { index = 0 }
  ]
;;

let tool_call =
  [ Events.Tool_call_start
      { occurrence = { stream_scope = 0; provider_message_id = None; block_index = 1 }
      ; tool_call_id = Some "call-1"
      ; tool_call_name = "tracker_get_ticket"
      }
  ]
;;

let write_journal ws keeper number events =
  Journal.append_batch
    (Journal.open_turn_journal ~base_dir:ws.config.Workspace.base_path ~keeper_name:keeper
       ~turn_ref:(turn_ref keeper number) ())
    (List.mapi (fun seq event -> { Journal.seq; ts = ws.now; event }) events)
;;

let finished ws keeper ?task ?stimuli ?(calls = [ ticket "T-1" ]) ?(wrote = []) ~closes number =
  let opened = open_turn ws keeper ?task ?stimuli number in
  log_calls keeper number calls;
  if not (List.is_empty wrote) then write_journal ws keeper number wrote;
  close_turn ws keeper ~opened ~closes ()
;;

(* {1 Reading} *)

let read ws ?(now = ws.now) ?(first = 10) ?after keepers =
  Turns.read_page ~config:ws.config ~now ~keepers ~first ~after |> ok "a page"
;;

let turn_name (turn : Turns.turn) =
  Printf.sprintf "%s %d" turn.position.keeper_name (Ids.Turn_ref.absolute_turn turn.turn_ref)
;;

let names (page : Turns.page) = List.map turn_name page.turns
let check_names what expected page = Alcotest.(check (list string)) what expected (names page)

let check_unread what expected (page : Turns.page) =
  Alcotest.(check (list string)) what expected
    (List.map (fun (u : Turns.unread) -> u.keeper_name) page.unread)
;;

let the_turn what = function
  | [ (turn : Turns.turn) ] -> turn
  | turns -> Alcotest.failf "%s: %d turns instead of one" what (List.length turns)
;;

let find ws keeper number =
  Turns.find ~config:ws.config ~keeper_name:keeper ~turn_ref:(turn_ref keeper number)
  |> ok "find"
;;

let show_closing = function
  | Ok (Closing.Text text) -> "text: " ^ text
  | Ok Closing.Nothing_written -> "nothing written"
  | Ok Closing.No_journal -> "no journal"
  | Error (_ : string) -> "unreadable"
;;

let show_service (use : Turns.service_use) =
  Printf.sprintf "%s: %d calls, %d failed, %d held" use.label use.calls use.failed use.held
;;

let show_subject (s : Turns.subject) =
  Printf.sprintf "%s %s" s.subject.Keeper_call_subject.label s.subject.Keeper_call_subject.id
;;

(* {1 What a turn wrote last} *)

let test_the_closing_text_follows_the_last_tool_call () =
  with_workspace
  @@ fun ws ->
  let base_path = ws.config.Workspace.base_path in
  let closing number =
    show_closing
      (Closing.read ~base_path ~keeper_name:"alpha" ~turn_ref:(turn_ref "alpha" number))
  in
  let check what number events expected =
    write_journal ws "alpha" number (List.concat events);
    Alcotest.(check string) what expected (closing number)
  in
  check "what it wrote before the call is not it" 1
    [ text_block "Looking."; tool_call; text_block "Done." ]
    "text: Done.";
  check "the last of two texts" 2
    [ tool_call; text_block "First."; text_block "Second." ]
    "text: Second.";
  check "the call came last" 3 [ text_block "Looking."; tool_call ] "nothing written";
  check "only white space came after the call" 4
    [ text_block "Looking."; tool_call; text_block " \n" ]
    "nothing written";
  Alcotest.(check string) "no journal at the turn's path" "no journal" (closing 5);
  append_text
    (Journal.turn_journal_path ~base_dir:base_path ~keeper_name:"alpha"
       ~turn_ref:(turn_ref "alpha" 1))
    "not JSON\n";
  Alcotest.(check string) "a row that does not decode" "unreadable" (closing 1)
;;

(* {1 What woke a turn} *)

let insert_schedule ?(wakes = "alpha") ws ~schedule_id ~title =
  let operator : Schedule_domain.actor =
    { id = "op-1"; kind = Schedule_domain.Human_operator; display_name = None }
  in
  let title = Option.to_list (Option.map (fun title -> "title", `String title) title) in
  let request =
    Schedule_domain.create_request ~schedule_id ~requested_by:operator ~scheduled_by:operator
      ~requested_at:100.0 ~due_at:200.0
      ~payload:
        (`Assoc
            [ "kind", `String Schedule_supported_kinds.keeper_wake
            ; ( "body"
              , `Assoc
                  ([ "keeper_name", `String wakes; "message", `String "look around" ] @ title) )
            ])
      ~source:Schedule_domain.Operator_request ()
    |> ok "schedule request"
  in
  match Schedule_store.insert_request ws.config ~runner_tick_sec:1.0 request with
  | Ok _ -> ()
  | Error error -> Alcotest.failf "schedule: %s" (Schedule_store.store_error_to_string error)
;;

let held task_id =
  Turn_log.Task { task = ok "Task id" (Keeper_id.Task_id.of_string task_id); goals = None }
;;

let board post = Turn_log.Board { post; author = "someone"; event = Turn_log.Post_created }

let approved task =
  Turn_log.Completion_approved
    { task; verification = "vr-1"; judge = Turn_log.Human_operator { operator = "op-1" } }
;;

let answer_of keeper = Turn_log.Delegate { operation = "op-1"; keeper }
let by_schedule schedule = Turn_log.Schedule { schedule; occurrence = "occ-1" }

let show_cause = function
  | Turns.Schedule { schedule_id; title } ->
    Printf.sprintf "schedule %s (%s)" schedule_id (Option.value ~default:"no title" title)
  | Turns.Task { task_id } -> "Task " ^ task_id
  | Turns.Board_post { post_id } -> "post " ^ post_id
  | Turns.Other { kind = Turns.Not_recorded; from = None } -> "not recorded"
  | Turns.Other { kind = Turns.Keeper_answer; from = Some keeper } -> "answer of " ^ keeper
  | Turns.Other _ -> "another cause"
;;

let test_a_thread_is_named_by_what_woke_the_turn () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  insert_schedule ws ~schedule_id:"sched-1" ~title:(Some "Morning look");
  insert_schedule ws ~schedule_id:"sched-3" ~title:None;
  let cases =
    [ "a schedule goes before the Task the Keeper holds"
    , Some (held "task-1")
    , [ by_schedule "sched-1" ]
    , "schedule sched-1 (Morning look)"
    ; "a schedule that is gone has no title", None, [ by_schedule "sched-2" ]
    , "schedule sched-2 (no title)"
    ; "what a wake tells the Keeper is not its title", None, [ by_schedule "sched-3" ]
    , "schedule sched-3 (no title)"
    ; "a judged Task goes before the one the Keeper holds now"
    , Some (held "task-1")
    , [ approved "task-2" ]
    , "Task task-2"
    ; "the held Task goes before a post", Some (held "task-1"), [ board "p-1" ], "Task task-1"
    ; "a post goes before an answer", None, [ answer_of "beta"; board "p-1" ], "post p-1"
    ; "the first of what names no thread", None, [ answer_of "beta" ], "answer of beta"
    ; "nothing was taken from the queue", None, [], "not recorded"
    ]
  in
  List.iteri
    (fun number (_, task, stimuli, _) ->
      finished ws "alpha" ?task ~stimuli ~closes:number (number + 1))
    cases;
  let page = read ws [ "alpha" ] in
  Alcotest.(check int) "every turn is on the page" (List.length cases) (List.length page.turns);
  List.iter2
    (fun (what, _, _, expected) (turn : Turns.turn) ->
      Alcotest.(check string) what expected (show_cause turn.cause))
    cases (List.rev page.turns)
;;

(* {1 What a turn used} *)

let test_a_turn_says_which_services_it_used_and_on_what () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  finished ws "alpha" ~closes:1 1
    ~calls:[ ticket "T-2"; own_call; ticket ~outcome:Tool_result.Error "T-1"; ticket "T-1" ]
    ~wrote:(tool_call @ text_block "Done.");
  finished ws "alpha" ~closes:2 2 ~calls:[ own_call ];
  let page = read ws [ "alpha" ] in
  let turn = the_turn "only the turn that used the service" page.turns in
  Alcotest.(check string) "its name" "alpha 1" (turn_name turn);
  Alcotest.(check (list string)) "the service, and the calls that failed"
    [ "Tracker: 3 calls, 1 failed, 0 held" ]
    (List.map show_service turn.services);
  Alcotest.(check (list string)) "each thing once, in the order of the calls"
    [ "ticket T-2"; "ticket T-1" ]
    (List.map show_subject turn.subjects);
  Alcotest.(check string) "what it wrote last" "text: Done." (show_closing turn.closing);
  match find ws "alpha" 2 with
  | None -> Alcotest.fail "a turn without a service is still found by its reference"
  | Some turn ->
    Alcotest.(check (list string)) "it used none" [] (List.map show_service turn.services)
;;

let test_a_call_that_waits_for_an_approval_was_not_sent () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  finished ws "alpha" ~closes:1 1
    ~calls:[ ticket "T-1"; ticket ~disposition:(Tool_result.Deferred ()) "T-2" ];
  let turn = the_turn "the turn" (read ws [ "alpha" ]).turns in
  Alcotest.(check (list string)) "it is counted apart" [ "Tracker: 2 calls, 0 failed, 1 held" ]
    (List.map show_service turn.services);
  Alcotest.(check (list string)) "and what it asked to work on is still named"
    [ "ticket T-1"; "ticket T-2" ]
    (List.map show_subject turn.subjects)
;;

let test_a_call_whose_arguments_were_cut_is_reported () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  let long = "body", `String (String.make 100_000 'x') in
  finished ws "alpha" ~closes:1 1 ~calls:[ ticket ~arguments:[ long ] "T-7"; ticket "T-1" ];
  let page = read ws [ "alpha" ] in
  let turn = the_turn "the turn stays" page.turns in
  Alcotest.(check (list string)) "with both calls" [ "Tracker: 2 calls, 0 failed, 0 held" ]
    (List.map show_service turn.services);
  Alcotest.(check (list string)) "and the thing that can be read" [ "ticket T-1" ]
    (List.map show_subject turn.subjects);
  check_unread "the page says whose arguments were not whole" [ "alpha" ] page;
  Alcotest.(check bool) "the turn is still found by its reference" true
    (Option.is_some (find ws "alpha" 1))
;;

let test_a_turn_comes_when_it_ends () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  let opened = open_turn ws "alpha" 1 in
  log_calls "alpha" 1 [ ticket "T-1" ];
  check_names "while it runs" [] (read ws [ "alpha" ]);
  Alcotest.(check bool) "nor is it found" true (Option.is_none (find ws "alpha" 1));
  close_turn ws "alpha" ~opened ~closes:1 ();
  check_names "once it closed" [ "alpha 1" ] (read ws [ "alpha" ]);
  Alcotest.(check bool) "and it is found" true (Option.is_some (find ws "alpha" 1));
  Alcotest.(check bool) "a turn the log does not hold" true (Option.is_none (find ws "alpha" 7));
  let opened = open_turn ws "alpha" 2 in
  log_calls "alpha" 2 [ ticket "T-1" ];
  close_turn ws "alpha" ~outcome:Turn_log.Process_exited ~opened ~closes:2 ();
  check_names "a turn that ended with its process is there too" [ "alpha 2"; "alpha 1" ]
    (read ws [ "alpha" ])
;;

let test_records_when_the_clock_does_not_advance () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  let check_calls (turn : Turns.turn) =
    Alcotest.(check (list string)) "only the call at the opening instant"
      [ "ticket T-2" ] (List.map show_subject turn.subjects);
    Alcotest.(check (list int)) "one call" [ 1 ]
      (List.map (fun (service : Turns.service_use) -> service.calls) turn.services)
  in
  List.iteri
    (fun index closed_at ->
      let number = index + 1 in
      let opened = open_turn ws "alpha" ~at:ws.now number in
      let clock = Eio_mock.Clock.make () in
      let log at key =
        Eio_mock.Clock.set_time clock at;
        log_calls "alpha" number [ ticket key ]
      in
      Time_compat.set_clock (clock :> float Eio.Time.clock_ty Eio.Resource.t);
      Fun.protect ~finally:Time_compat.clear_clock (fun () ->
        log (Float.pred ws.now) "T-1";
        log ws.now "T-2";
        log (Float.succ ws.now) "T-3");
      close_turn_at ws "alpha" ~opened closed_at;
      match find ws "alpha" number with
      | None -> Alcotest.fail "the closed turn must still be readable"
      | Some turn ->
        check_calls turn;
        Alcotest.(check bool) "preserve the time the log recorded" true
          (Float.equal turn.position.closed_at closed_at);
        Alcotest.(check bool) "include the opening instant without admitting the next one" true
          (Float.equal turn.calls_until (Float.succ turn.opened_at)))
    [ Float.pred ws.now; ws.now ];
  let page = read ws [ "alpha" ] in
  check_names "both turns appear" [ "alpha 2"; "alpha 1" ] page;
  check_unread "the reader is told about the clock reversal" [ "alpha" ] page;
  List.iter check_calls page.turns;
  finished ws "alpha" ~closes:1 3 ~calls:[ own_call ];
  let page = read ws [ "alpha" ] in
  check_names "an adjacent turn adds no service call" [ "alpha 2"; "alpha 1" ] page;
  List.iter check_calls page.turns
;;

let recorded_at_opening ws keeper ?(at = ws.now) number ~closed_at calls =
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock at;
  let opened = open_turn ws keeper ~at number in
  Time_compat.set_clock (clock :> float Eio.Time.clock_ty Eio.Resource.t);
  Fun.protect ~finally:Time_compat.clear_clock (fun () -> log_calls keeper number calls);
  close_turn_at ws keeper ~opened closed_at
;;

let test_calls_are_selected_before_the_limit () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  let record = recorded_at_opening ws "alpha" in
  record 1 ~closed_at:(Float.pred ws.now) [ own_call; ticket "T-1" ];
  let page = read ws [ "alpha" ] in
  check_names "the oldest retained call is at opening" [ "alpha 1" ] page;
  check_unread "the early close is reported even at the ledger boundary" [ "alpha" ] page;
  record 2 ~closed_at:ws.now [ own_call; own_call; own_call; own_call; own_call; ticket "T-2"; own_call ];
  let lookup number limit =
    Turns.read_calls ~config:ws.config ~keeper_name:"alpha" ~turn_ref:(turn_ref "alpha" number) ~limit
    |> ok "the turn's records"
  in
  let check number limit expected ~truncated ~clock_reversed =
    match lookup number limit with
    | None -> Alcotest.fail "the first turn is still present"
    | Some records ->
      Alcotest.(check (list string)) "only this turn, oldest first" expected
        (List.map (fun row -> Yojson.Safe.Util.(row |> member "tool" |> to_string)) records.entries);
      Alcotest.(check bool) "only omitted matches count" truncated records.truncated;
      Alcotest.(check bool) "only a strictly earlier closing is a reversal"
        clock_reversed records.clock_reversed;
      Alcotest.(check bool) "the window comes from the original log" true
        (Float.equal records.from ws.now && Float.equal records.until (Float.succ ws.now))
  in
  check 1 1 [ "tracker_get_ticket" ] ~truncated:true ~clock_reversed:true;
  check 1 2 [ "Read"; "tracker_get_ticket" ] ~truncated:false ~clock_reversed:true;
  check 2 2 [ "tracker_get_ticket"; "Read" ] ~truncated:true ~clock_reversed:false;
  record 3 ~closed_at:ws.now [];
  check 3 1 [] ~truncated:false ~clock_reversed:false;
  record 4 ~closed_at:(Float.pred ws.now) [];
  check 4 1 [] ~truncated:false ~clock_reversed:true;
  Alcotest.(check bool) "a missing turn cannot select another one's records" true
    (Option.is_none (lookup 5 1))
;;

let test_failure_window () =
  with_workspace
  @@ fun ws ->
  List.iter (attach ws) [ "alpha"; "beta" ];
  let failed = ticket ~outcome:Tool_result.Error "T-1" in
  let from = ws.now and until = ws.now +. 2. in
  let record keeper number at calls =
    recorded_at_opening ws keeper ~at number ~closed_at:at calls
  in
  record "alpha" 1 from [ failed; ticket "T-1" ];
  record "beta" 1 from [ failed ];
  record "alpha" 2 from [ failed ];
  record "alpha" 3 (from +. 1.)
    ([ { failed with tool = own_call.tool }; { failed with tool = "tracker_unregistered" }
     ; ticket ~disposition:(Tool_result.Deferred ()) "T-2" ]
     @ List.init 440 (fun _ -> ticket "T-3"));
  record "alpha" 4 until [ failed ];
  let check from limit expected truncated =
    let page =
      Turns.read_failures ~config:ws.config ~keeper_name:"alpha" ~from ~until ~limit
      |> ok "failures in the period"
    in
    Alcotest.(check (list int)) "exact catalog, owner, outcome, time and insertion order"
      expected
      (List.map (fun json -> Yojson.Safe.Util.(json |> member "keeper_turn_id" |> to_int)) page.entries);
    Alcotest.(check bool) "only omitted failures count" truncated page.truncated
  in
  check from 1 [ 2 ] true;
  check from 2 [ 1; 2 ] false;
  check (from +. 1.) 1 [] false;
  check until 1 [] false;
  let calls limit =
    let page =
      Turns.read_attached_calls ~config:ws.config ~keeper_name:"alpha" ~from ~until:(from +. 1.) ~limit
      |> ok "calls in the period"
    in
    ( List.map (fun json -> Yojson.Safe.Util.(json |> member "keeper_turn_id" |> to_int)) page.entries
    , page.truncated )
  in
  Alcotest.(check (pair (list int) bool)) "every outcome of its own connected tools"
    ([ 1; 1; 2 ], false) (calls 3);
  Alcotest.(check (pair (list int) bool)) "the newest ones, and that more were left out"
    ([ 1; 2 ], true) (calls 2)
;;

let test_a_secret_is_neither_shown_nor_a_name () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  let secret = "the-fixture-secret-value" in
  Keeper_secret_projection.set_env_entry ~base_path:ws.config.Workspace.base_path
    ~keeper_name:"alpha" ~scope:Keeper_secret_projection.Keeper_secret ~name:"TRACKER_FIXTURE"
    ~value:secret
  |> ok "secret";
  insert_schedule ws ~schedule_id:"sched-1" ~title:(Some ("Look with " ^ secret));
  finished ws "alpha" ~closes:1 1 ~stimuli:[ by_schedule "sched-1" ]
    ~calls:[ ticket secret; ticket "T-1" ]
    ~wrote:(text_block ("The key is " ^ secret ^ "."));
  let turn = the_turn "the turn" (read ws [ "alpha" ]).turns in
  let hides_it what ~starts text =
    Alcotest.(check bool) (what ^ " is there") true (String.starts_with ~prefix:starts text);
    Alcotest.(check bool) (what ^ " is without the secret") false
      (Astring.String.is_infix ~affix:secret text)
  in
  hides_it "the schedule's title" ~starts:"schedule sched-1 (Look with " (show_cause turn.cause);
  Alcotest.(check (list string)) "the thing named by a secret is left out" [ "ticket T-1" ]
    (List.map show_subject turn.subjects);
  Alcotest.(check (list string)) "its call still counts" [ "Tracker: 2 calls, 0 failed, 0 held" ]
    (List.map show_service turn.services);
  hides_it "the closing text" ~starts:"text: The key is " (show_closing turn.closing)
;;

(* A page keeps what it read of a file while the file stays the same. *)
let test_the_next_read_sees_what_changed () =
  with_workspace
  @@ fun ws ->
  let base_path = ws.config.Workspace.base_path in
  let secret = "the-later-fixture-secret" in
  attach ws "alpha";
  finished ws "alpha" ~calls:[ own_call ] ~wrote:(text_block ("It says " ^ secret ^ "."))
    ~closes:1 1;
  check_names "a turn that called no service" [] (read ws [ "alpha" ]);
  (* The ledger writes in batches, so a call can reach it after its turn closed. *)
  log_calls "alpha" 1 [ ticket "T-1" ];
  let closing what = show_closing (the_turn what (read ws [ "alpha" ]).turns).closing in
  Alcotest.(check string) "a call that came late" ("text: It says " ^ secret ^ ".")
    (closing "a call that came late");
  Keeper_secret_projection.set_env_entry ~base_path ~keeper_name:"alpha"
    ~scope:Keeper_secret_projection.Keeper_secret ~name:"TRACKER_LATER" ~value:secret
  |> ok "secret";
  Alcotest.(check bool) "a value that became a secret is hidden" false
    (Astring.String.is_infix ~affix:secret (closing "a later secret"));
  Sys.remove
    (Journal.turn_journal_path ~base_dir:base_path ~keeper_name:"alpha"
       ~turn_ref:(turn_ref "alpha" 1));
  Alcotest.(check string) "a journal that is gone" "no journal" (closing "a journal that is gone");
  write_catalog ws "alpha" [ "close_ticket" ];
  check_names "a tool the service no longer has" [] (read ws [ "alpha" ]);
  write_catalog ws "alpha" [ "close_ticket"; "get_ticket" ];
  check_names "a tool the service has again" [ "alpha 1" ] (read ws [ "alpha" ])
;;

let test_a_journal_that_does_not_read_names_no_path () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  let base_path = ws.config.Workspace.base_path in
  mkdir_p
    (Journal.turn_journal_path ~base_dir:base_path ~keeper_name:"alpha"
       ~turn_ref:(turn_ref "alpha" 1));
  finished ws "alpha" ~closes:1 1;
  match (the_turn "the turn" (read ws [ "alpha" ]).turns).closing with
  | Error detail ->
    Alcotest.(check bool) "the reason holds no path of the server" false
      (Astring.String.is_infix ~affix:base_path detail)
  | Ok _ as closing -> Alcotest.failf "a folder read as a journal: %s" (show_closing closing)
;;

(* {1 Pages} *)

let test_pages_go_back_over_every_keeper () =
  with_workspace
  @@ fun ws ->
  List.iter (attach ws) [ "alpha"; "beta" ];
  finished ws "alpha" ~closes:1 1 ~calls:[ own_call ];
  finished ws "beta" ~closes:2 1;
  finished ws "alpha" ~closes:3 2;
  finished ws "beta" ~closes:4 2;
  finished ws "alpha" ~closes:5 3 ~calls:[ own_call ];
  finished ws "alpha" ~closes:6 4;
  let page ?after () = read ws ~first:2 ?after [ "alpha"; "beta" ] in
  let first = page () in
  check_names "the latest to close come first" [ "alpha 4"; "beta 2" ] first;
  Alcotest.(check bool) "older turns are left" true first.has_more;
  let second = page ?after:first.through () in
  check_names "the next page goes on from there" [ "alpha 2"; "beta 1" ] second;
  Alcotest.(check bool) "a turn is left to look at" true second.has_more;
  let third = page ?after:second.through () in
  check_names "it used no service" [] third;
  Alcotest.(check bool) "and it was the last" false third.has_more;
  Alcotest.(check (option int)) "the page says how far back it looked" (Some 1)
    (Option.map
       (fun (position : Turns.position) ->
         int_of_float (Float.round (position.closed_at -. ws.now -. 3600.)))
       third.through)
;;

let test_the_pages_end_where_the_ledger_does () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  let opened = open_turn ws "alpha" 1 in
  close_turn_at ws "alpha" ~opened (ws.now -. 30.);
  let check what expected =
    let page = read ws ~first:1 [ "alpha" ] in
    check_names what expected page;
    Alcotest.(check bool) (what ^ ": no older turn is offered") false page.has_more
  in
  check "a ledger with no call" [];
  finished ws "alpha" ~closes:1 2;
  check "a turn that closed before the oldest call" [ "alpha 2" ]
;;

(* Write the whole page in one durable append. Each close points back to
   the offset of its opening line in the same batch. *)
let append_page ws keeper fill =
  let path = log_path ws keeper in
  let at_end = log_end path in
  let next = ref at_end and lines = ref [] in
  let write line =
    let at = !next in
    lines := line :: !lines;
    next := at + String.length (Yojson.Safe.to_string (Keeper_turn_log_codec.to_json line)) + 1;
    at
  in
  fill write;
  match List.rev !lines with
  | [] -> Alcotest.fail "an empty page"
  | first :: rest ->
    (match Store.append ~path ~at_end (first, rest) with
     | Ok appended -> Alcotest.(check int) "the log ends at the predicted offset" !next appended.new_end
     | Error _ -> Alcotest.fail "the turn log refused a page")
;;

let test_an_idle_turn_after_a_clock_change () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  recorded_at_opening ws "alpha" 1 ~closed_at:(ws.now -. 7.) [ own_call; ticket "T-1" ];
  let idle ?write number =
    let opened = open_turn ws "alpha" ?write ~at:(ws.now -. 6.) number in
    close_turn_at ws "alpha" ?write ~opened (ws.now -. 5.)
  in
  idle 2;
  let page = read ws [ "alpha" ] in
  check_names "the earlier call is still retained" [ "alpha 1" ] page;
  check_unread "its early close is still reported" [ "alpha" ] page;
  Alcotest.(check bool) "no extra page for the idle turn" false page.has_more;
  let next = read ws ?after:page.through [ "alpha" ] in
  check_names "the post does not repeat" [] next;
  check_unread "neither does the warning" [] next;
  append_page ws "alpha" (fun write ->
    for number = 3 to Turns.turns_looked_at + 1 do
      idle ~write number
    done);
  let boundary = read ws [ "alpha" ] in
  check_names "keep a retained call in the last inspected turn" [ "alpha 1" ] boundary;
  check_unread "at the start of the log only the reversed clock is reported" [ "alpha" ] boundary;
  idle (Turns.turns_looked_at + 2);
  let limited = read ws [ "alpha" ] in
  check_names "idle turns count towards the scan limit" [] limited;
  check_unread "an unchecked part of the log is not silent" [ "alpha" ] limited;
  Alcotest.(check bool) "no false cursor" true (Option.is_none limited.through && not limited.has_more);
  (* Alpha now supplies a full page of candidates. Beta's last appended
     turn closes before them, but the one just before it closed later. *)
  attach ws "beta";
  recorded_at_opening ws "beta" ~at:(ws.now -. 10.) 1 ~closed_at:ws.now [ ticket "T-2" ];
  let opened = open_turn ws "beta" ~at:(ws.now -. 8.) 2 in
  close_turn_at ws "beta" ~opened (ws.now -. 6.);
  let combined = read ws ~first:1 [ "alpha"; "beta" ] in
  check_names "a full set from another Keeper cannot hide the newest post" [ "beta 1" ] combined;
  check_unread "the ledger boundary moved without changing alpha's log" [] combined;
  Alcotest.(check bool) "older candidates remain" true combined.has_more
;;

let test_scan_boundary_checks_finished_turn () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  append_page ws "alpha" (fun write ->
    let reset =
      Turn_log.Reset
        { at = ws.now -. 60.; cause = Unannounced; before = mark; after = mark; closed_before = [] }
    in
    ignore (write reset : int);
    for number = 1 to Turns.turns_looked_at + 1 do
      let at = ws.now -. 60. +. (float_of_int number /. float_of_int (Turns.turns_looked_at + 1)) in
      let opened = open_turn ws "alpha" ~write ~at number in
      close_turn_at ws "alpha" ~write ~opened at
    done);
  let newest = Turns.turns_looked_at + 2 in
  recorded_at_opening ws "alpha" newest ~closed_at:ws.now [ ticket "T-1" ];
  let page = read ws [ "alpha" ] in
  check_names "only the retained post" [ Printf.sprintf "alpha %d" newest ] page;
  check_unread "an ordered log can cross retention at the limit" [] page;
  let older = read ws ?after:page.through [ "alpha" ] in
  check_names "nothing retained after the cursor" [] older;
  check_unread "a reset before the window is not a missed turn" [] older;
  attach ws "beta";
  let first = open_turn ws "beta" ~at:(ws.now +. 1000.) 1 in
  close_turn_at ws "beta" ~opened:first (ws.now +. 1000.);
  append_page ws "beta" (fun write ->
    for number = 2 to newest do
      let at = ws.now +. float_of_int number in
      let opened = open_turn ws "beta" ~write ~at number in
      close_turn_at ws "beta" ~write ~opened at
    done);
  let page = read ws [ "beta" ] in
  check_unread "a retained turn outside the full window ranks before the cursor" [ "beta" ] page
;;

let test_the_next_page_can_still_reach_the_turn () =
  with_workspace
  @@ fun ws ->
  attach ws "alpha";
  (* The oldest turn in file order ranks just ahead of the lookahead
     turn but after the last turn consumed by the first page. *)
  recorded_at_opening ws "alpha" 1 ~closed_at:(ws.now +. 1.5) [ ticket "T-1" ];
  append_page ws "alpha" (fun write ->
    for i = 1 to Turns.turns_looked_at + 1 do
      let at = ws.now +. float_of_int i in
      let opened = open_turn ws "alpha" ~write ~at (i + 1) in
      close_turn_at ws "alpha" ~write ~opened at
    done);
  let page = read ws [ "alpha" ] in
  check_unread "the next turn can still appear below the cursor" [] page;
  Alcotest.(check bool) "next page available" true page.has_more;
  let next = read ws ?after:page.through [ "alpha" ] in
  check_names "only the next page includes it" [ "alpha 1" ] next;
  check_unread "no clock or coverage problem" [] next
;;

(* Turns [from] to [until] of a Keeper, each closing later than the one before
   it. Every fiftieth used the service. *)
let many_turns ws keeper ~from ~until =
  append_page ws keeper (fun write ->
    for number = from to until do
      let opened = open_turn ws keeper ~write number in
      close_turn_at ws keeper ~write ~opened (ws.now +. 3600. +. float_of_int number)
    done);
  List.init (until - from + 1) (fun n -> from + n)
  |> List.filter (fun number -> number mod 50 = 0)
  |> List.map (fun number ->
    log_calls keeper number [ ticket "T-1" ];
    Printf.sprintf "%s %d" keeper number)
;;

(* A page starts from the last turns of each log, which are kept in memory. The
   ones before those are in the file. *)
let test_every_post_is_on_one_page_when_the_logs_are_long () =
  with_workspace
  @@ fun ws ->
  List.iter (attach ws) [ "alpha"; "beta" ];
  let posts = many_turns ws "alpha" ~from:1 ~until:((2 * Turns.turns_looked_at) + 100) in
  finished ws "beta" ~closes:30 1;
  finished ws "beta" ~closes:(Turns.turns_looked_at + 20) 2;
  let rec pages ?after found =
    let page = read ws ~first:3 ?after [ "alpha"; "beta" ] in
    check_unread "nothing is skipped" [] page;
    let found = found @ names page in
    if page.has_more then pages ?after:page.through found else found
  in
  let found = pages [] in
  Alcotest.(check (list string)) "every post once" (List.sort compare ("beta 1" :: "beta 2" :: posts))
    (List.sort compare found);
  Alcotest.(check (option string)) "the oldest comes last" (Some "beta 1") (List.nth_opt (List.rev found) 0)
;;

let newer ws ?(now = ws.now) ?(last = 10) ~before keepers =
  Turns.read_newer ~config:ws.config ~now ~keepers ~last ~before |> ok "the turns above"
;;

let check_newer what ~all expected (page : Turns.newer) =
  Alcotest.(check (list string)) what expected (List.map turn_name page.newer);
  Alcotest.(check bool) (what ^ ": all of them") all page.all
;;

let test_the_posts_above_a_place () =
  with_workspace
  @@ fun ws ->
  let keepers = [ "alpha"; "beta" ] in
  List.iter (attach ws) keepers;
  finished ws "alpha" ~closes:1 1;
  let top = Option.get (read ws keepers).start in
  check_newer "nothing closed since" ~all:true [] (newer ws ~before:top keepers);
  finished ws "beta" ~closes:2 1;
  finished ws "alpha" ~closes:3 2 ~calls:[ own_call ];
  finished ws "beta" ~closes:4 2;
  finished ws "alpha" ~closes:5 3;
  check_newer "the newest first, without the turn that used no service" ~all:true
    [ "alpha 3"; "beta 2"; "beta 1" ] (newer ws ~before:top keepers);
  check_newer "one Keeper's" ~all:true [ "beta 2"; "beta 1" ] (newer ws ~before:top [ "beta" ]);
  let next = newer ws ~last:2 ~before:top keepers in
  check_newer "the ones next to the place when there are more" ~all:false [ "beta 2"; "beta 1" ] next;
  check_newer "and the rest above those" ~all:true [ "alpha 3" ]
    (newer ws ~last:2 ~before:(Option.get next.start) keepers);
  let (_ : string list) = many_turns ws "alpha" ~from:10 ~until:(Turns.turns_looked_at + 10) in
  check_newer "none when more turns closed than a page looks at" ~all:false [] (newer ws ~before:top keepers)
;;

(* The last calls of a turn are written down a moment after its end. A turn
   that ends in that moment must not hide it. *)
let test_a_turn_whose_calls_come_late_is_not_passed_over () =
  with_workspace
  @@ fun ws ->
  let keepers = [ "alpha"; "beta" ] in
  List.iter (attach ws) keepers;
  let closed_at after = ws.now +. 3600. +. after in
  finished ws "alpha" ~closes:1 1;
  (* Beta's turn is closed, and its call is not in the ledger yet. *)
  let opened = open_turn ws "beta" 1 in
  close_turn_at ws "beta" ~opened (closed_at 10.);
  let opened = open_turn ws "alpha" 2 in
  log_calls "alpha" 2 [ ticket "T-1" ];
  close_turn_at ws "alpha" ~opened (closed_at 10.2);
  let page = read ws ~now:(closed_at 10.3) keepers in
  check_names "what is written down" [ "alpha 2"; "alpha 1" ] page;
  log_calls "beta" 1 [ ticket "T-2" ];
  let start = Option.get page.start in
  let late = newer ws ~now:(closed_at 10.4) ~before:start keepers in
  check_newer "the late one, and the one above it again" ~all:true [ "alpha 2"; "beta 1" ] late;
  Alcotest.(check bool) "they may still change" true (Option.is_none late.start);
  let settled = newer ws ~now:(closed_at 12.) ~before:start keepers in
  check_newer "a second later" ~all:true [ "alpha 2"; "beta 1" ] settled;
  check_newer "and then no more" ~all:true []
    (newer ws ~now:(closed_at 12.) ~before:(Option.get settled.start) keepers)
;;

(* Makes the line that starts at [at] undecodable and moves no other line. *)
let spoil_line ws keeper ~at =
  let path = log_path ws keeper in
  let text = In_channel.with_open_bin path In_channel.input_all in
  let line_end = String.index_from text at '\n' in
  write_file path (String.mapi (fun i c -> if i >= at && i < line_end then 'x' else c) text)
;;

(* A row of the ledger that does not decode. *)
let log_bad_row ws keeper tool =
  match Ledger.current_log_path () with
  | None -> Alcotest.fail "no tool-call ledger"
  | Some ledger ->
    append_text ledger
      (Yojson.Safe.to_string
         (`Assoc
             [ "keeper", `String keeper
             ; "execution_id", `String ("bad-" ^ keeper)
             ; "ts", `Float ws.now
             ; "tool", `String tool
             ; "record_kind", `String "mystery"
             ])
       ^ "\n")
;;

let test_what_does_not_read_of_one_keeper_hides_no_other () =
  with_workspace
  @@ fun ws ->
  let keepers = [ "alpha"; "beta"; "gamma" ] in
  List.iter (attach ws) keepers;
  finished ws "alpha" ~closes:1 1;
  let opened = open_turn ws "beta" 1 in
  log_calls "beta" 1 [ ticket "T-1" ];
  close_turn ws "beta" ~opened ~closes:2 ();
  finished ws "beta" ~closes:3 2;
  check_names "both posts before the log changes" [ "beta 2"; "beta 1" ] (read ws [ "beta" ]);
  spoil_line ws "beta" ~at:opened;
  finished ws "gamma" ~closes:4 1;
  log_bad_row ws "gamma" "tracker_get_ticket";
  (* A tool of no service is not the feed's to read. *)
  log_bad_row ws "alpha" "read_file";
  let page = read ws keepers in
  check_names "every turn that reads, up to the bad line of its log" [ "beta 2"; "alpha 1" ] page;
  check_unread "and whose records did not" [ "beta"; "gamma" ] page
;;

(* A post that a record hid must still come once the record reads. *)
let test_a_record_that_does_not_read_holds_the_place () =
  with_workspace
  @@ fun ws ->
  let keepers = [ "alpha"; "beta" ] in
  List.iter (attach ws) keepers;
  let post keeper number ~closes =
    let opened = open_turn ws keeper number in
    log_calls keeper number [ ticket "T-1" ];
    close_turn ws keeper ~opened ~closes ();
    opened
  in
  let check_held what (page : Turns.newer) =
    check_newer what ~all:true [ "beta 1" ] page;
    Alcotest.(check (list string)) (what ^ ": it says whose") [ "alpha" ]
      (List.map (fun (u : Turns.unread) -> u.keeper_name) page.newer_unread);
    Alcotest.(check bool) (what ^ ": the place stays") true (Option.is_none page.start)
  in
  let first = post "alpha" 1 ~closes:1 in
  let top = Option.get (read ws keepers).start in
  let hidden = post "alpha" 2 ~closes:2 in
  ignore (post "beta" 1 ~closes:3 : int);
  write_file
    (Keeper_identity_tools.catalog_path ~base_path:ws.config.Workspace.base_path
       ~keeper_name:"alpha" ~provider_id:service ~account:Keeper_oauth_account.default)
    "not a catalog";
  check_held "a catalog that does not read" (newer ws ~before:top keepers);
  write_catalog ws "alpha" [ "get_ticket" ];
  let log = log_path ws "alpha" in
  let whole = In_channel.with_open_bin log In_channel.input_all in
  spoil_line ws "alpha" ~at:hidden;
  check_held "a log that does not read down to the place" (newer ws ~before:top keepers);
  write_file log whole;
  let recovered = newer ws ~before:top keepers in
  check_newer "the hidden post comes when they read again" ~all:true [ "beta 1"; "alpha 2" ] recovered;
  let place = Option.get recovered.start in
  spoil_line ws "alpha" ~at:first;
  ignore (post "beta" 2 ~closes:4 : int);
  let past = newer ws ~before:place keepers in
  check_newer "a bad line below the place hides nothing above it" ~all:true [ "beta 2" ] past;
  let place = Option.get past.start in
  write_file log whole;
  ignore (post "alpha" 3 ~closes:5 : int);
  ignore (post "beta" 3 ~closes:6 : int);
  log_bad_row ws "alpha" "tracker_get_ticket";
  let unread_row = newer ws ~before:place keepers in
  check_newer "a row of the ledger that does not decode" ~all:true [ "beta 3" ] unread_row;
  Alcotest.(check bool) "it holds the place too" true (Option.is_none unread_row.start)
;;

(* {1 GraphQL} *)

let member = Yojson.Safe.Util.member
let path keys json = List.fold_left (fun json key -> member key json) json keys

let query ws ?(reads_keeper = Fun.const true) ?(variables = []) text =
  let response =
    Masc_test_graphql.handle_query ~config:ws.config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper ~board_reader:Masc_board_handlers.Board_access.Operator
      ~variables_json:(`Assoc variables) ~query:text ()
  in
  Yojson.Safe.from_string response.body
;;

let errors json =
  match member "errors" json with
  | `Null -> []
  | errors -> Yojson.Safe.Util.to_list errors
;;

let answered what json =
  match errors json with
  | [] -> member "data" json
  | _ :: _ -> Alcotest.failf "%s: %s" what (Yojson.Safe.to_string json)
;;

let test_legacy_delegate_receipts () =
  with_workspace @@ fun ws ->
  List.iter (attach ws) ["alpha"; "beta"];
  let opened = open_turn ws "alpha" 1 in
  log_calls "alpha" 1 [own_call];
  let ledger = match Ledger.current_log_path () with
    | Some path -> path | None -> Alcotest.fail "no tool-call ledger" in
  let add id fields =
    let state = Keeper_chat_operation.state_to_string Queued in
    let output = Yojson.Safe.to_string
        (`Assoc ["operation_id", `String id; "state", `String state;
                 "queued_count", `Int 1; "existing", `Bool false]) in
    let json = `Assoc ([
        "keeper", `String "alpha"; "ts", `Float ws.now; "trace_id", `String (trace "alpha");
        "keeper_turn_id", `Int 1; "tool", `String "masc_keeper_delegate";
        "input", `Assoc ["target", `String "beta"]; "wire_outcome", `String "ok";
        "output", `String output] @ fields) in
    append_text ledger (Yojson.Safe.to_string json ^ "\n")
  in
  add "legacy" [];
  add "null-kind" ["record_kind", `Null];
  add "not-a-call" ["record_kind", `String "lifecycle_event"];
  add "unknown-cut" ["truncated_to", `Null];
  close_turn ws "alpha" ~opened ~closes:1 ();
  let observed =
    query ws {|{ keeperTurnCollaboration(keeperName: "alpha", turnRef: "trace-alpha#1") {
      branches { operationRef }
    } }|} |> answered "legacy admissions" |> path ["keeperTurnCollaboration"; "branches"]
    |> Yojson.Safe.Util.to_list
    |> List.map (fun row -> member "operationRef" row |> Yojson.Safe.Util.to_string)
  in
  Alcotest.(check (list string)) "old call rows still name exactly two admissions"
    (List.map Agent_core_sha256.hex ["legacy"; "null-kind"] |> List.sort String.compare)
    (List.sort String.compare observed)
;;

let test_approval_continuations () =
  with_workspace @@ fun ws ->
  let module Audit = Keeper_approval.Audit in
  let module Rules = Keeper_approval_queue_rules_types in
  let decision = "same-approval" in
  let submit keeper number stimuli =
    let opened = open_turn ws keeper ~stimuli number in
    close_turn_at ws keeper ~opened ws.now
  in
  List.iter (attach ws) [ "alpha"; "beta" ];
  submit "alpha" 1 [ Turn_log.Connector { attention = "input" } ];
  let operation_id = Keeper_operation_id.of_string "op-approval" |> Result.get_ok in
  let origin = Keeper_approval_origin.direct_operation ~operation_id ~turn_ref:(turn_ref "alpha" 1) in
  let record ?source_approval_id ?authorization_source ?(extra_fields = [])
      keeper_name event_type timestamp =
    ignore (Audit.record ~base_path:ws.config.base_path ~keeper_name ~event_type ~timestamp
        ~id:decision ~tool_name:"tool_execute" ?authorization_source ?source_approval_id ~extra_fields ()
      : Audit.receipt)
  in
  record "alpha" Audit.Pending (ws.now -. 4.)
    ~extra_fields:["origin", Keeper_approval_origin.to_yojson origin];
  ignore
    (Audit.record_resolved ~base_path:ws.config.base_path ~attempt:Audit.First_resolved_append
       ~resolved_at:ws.now ~id:decision ~keeper_name:"alpha" ~tool_name:"tool_execute"
       ~decision_source:Rules.Human_operator ~decision:Rules.Decision.Approve
       ~summary_status:Rules.Summary_not_requested ~exact_attempt:Rules.Exact_unbound
       ~extra_fields:[ "origin", Keeper_approval_origin.to_yojson origin ] ()
     : Audit.resolved_receipt);
  record "beta" Audit.Grant_closed_unused ws.now ~source_approval_id:decision;
  record "alpha" Audit.Grant_consumed ws.now ~source_approval_id:decision;
  record "alpha" Audit.Gate_allowed ws.now ~source_approval_id:decision ~authorization_source:Rules.One_shot_resolution;
  let taken = Turn_log.Hitl { approval = decision } in
  submit "alpha" 2 [ Turn_log.Connector { attention = decision } ];
  submit "alpha" 3 [ taken; Turn_log.Hitl { approval = "another" } ];
  submit "alpha" 4 [ Turn_log.Hitl { approval = "different" } ];
  submit "alpha" 5 [ taken ];
  submit "beta" 6 [ taken ];
  let lookup args =
    let read =
      Printf.sprintf {|{ dashboardGate%s {
        recentResolved { ... on DashboardGateRecentResolvedReady {
          items { approvalRef recentSteps { kind at } continuationHistory { attempts { turnRef } } }
        } }
      } }|} args
    in
    match query ws read |> answered "continuation"
          |> path [ "dashboardGate"; "recentResolved"; "items" ] with
    | `List [item] ->
        Alcotest.(check bool) "receipt key of the same decision" true
          (member "approvalRef" item = `String (Agent_core_sha256.hex decision));
        let steps = member "recentSteps" item in
        (if args = "" then Alcotest.(check bool) "no unscoped steps" true (steps = `Null)
         else
           Alcotest.(check (list string)) "one-shot steps only in this Keeper"
             ["REQUESTED"; "CONSUMED"; "ALLOWED"]
             (List.map (fun step -> member "kind" step |> Yojson.Safe.Util.to_string)
                (Yojson.Safe.Util.to_list steps)));
        member "continuationHistory" item
    | _ -> Alcotest.fail "missing decision"
  in
  Alcotest.(check bool) "the ordinary history opens no continuation" true (lookup "" = `Null);
  let history = lookup {|(forTurn: { keeperName: "alpha", turnRef: "trace-alpha#1" })|} in
  Alcotest.(check (list string)) "only this decision on this Keeper, in log order"
    [ "trace-alpha#3"; "trace-alpha#5" ]
    (member "attempts" history |> Yojson.Safe.Util.to_list
     |> List.map (fun row -> member "turnRef" row |> Yojson.Safe.Util.to_string))
;;

let test_approval_handoff ending () =
  with_workspace @@ fun ws ->
  let module O = Keeper_chat_operation in
  let module Db = Keeper_chat_operation_store in
  let module D = Keeper_chat_delivery_identity in
  let module Gate = Keeper_chat_gate_wait in
  let module Sem = Keeper_semantic_execution in
  let stored = function Ok value -> value | Error e -> Alcotest.fail (Db.error_to_string e) in
  let keeper_name = "alpha" and name = "waiting-request" in
  let base_dir = ws.config.base_path in
  let append ?(keeper = keeper_name) ?(outcome = Turn_log.Completed) number stimuli =
    let opened = open_turn ws keeper ~stimuli number in
    close_turn_at ws keeper ~outcome ~opened ws.now
  in
  List.iter (attach ws) [keeper_name; "beta"];
  let a = "private-first" and b = "private-second" and c = "private-third" in
  let intake approval = Turn_log.Hitl { approval } in
  append 1 [intake a];
  append 2 [];
  let graph reads_keeper =
    query ws ~reads_keeper
      {|{ keeperTurnCollaboration(keeperName: "alpha", turnRef: "trace-alpha#2") {
        branches { relation } approvalHandoff { turns { turnRef } pending }
      } }|} |> answered "handed-over approvals" |> member "keeperTurnCollaboration"
  in
  let read () =
    let view = graph (String.equal keeper_name) in
    Alcotest.(check bool) "no invented launch on the waiting turn" true
      (member "branches" view = `List []);
    member "approvalHandoff" view
  in
  let request id = D.Request_id.of_string id |> ok "delivery request" in
  let words id =
    Keeper_chat_store.append_assistant_message_once ~base_dir ~keeper_name
      ~delivery_key:(D.Operation_native { operation_id = request id; continuation_id = request "run" })
      ~turn_ref:(turn_ref keeper_name 2) ~content:"Waiting" () |> ok "waiting words" |> ignore
  in
  words name;
  Alcotest.(check bool) "a missing operation is not an empty handoff" true (read () = `Null);
  let check label pending refs =
    let handoff = read () in
    Alcotest.(check bool) label pending (member "pending" handoff |> Yojson.Safe.Util.to_bool);
    Alcotest.(check (list string)) label refs
      (member "turns" handoff |> Yojson.Safe.Util.to_list
       |> List.map (fun row -> member "turnRef" row |> Yojson.Safe.Util.to_string))
  in
  let path = Db.path_for_keeper ~keepers_runtime_dir:(Workspace.keepers_runtime_dir ws.config)
      ~keeper_name in
  let store = Db.open_or_create ~path |> stored in
  Fun.protect ~finally:(fun () -> Db.close store |> stored) (fun () ->
    let module Queue = Keeper_chat_operation_queue in
    let operation_id = O.Operation_id.of_string name |> ok "operation" in
    let input = O.canonical_json (`Assoc ["message", `String "delegate"]) |> Result.get_ok in
    Queue.submit store ~now:1. ~operation_id ~input ~source:(`Assoc ["kind", `String "dashboard"])
      |> stored |> ignore;
    let run now = Queue.claim_next store ~now |> stored |> Option.get in
    let operation = run 2. in
    let obligation approval_id =
      Sem.gate_obligation ~approval_id ~tool_name:"outside_text_auto"
        ~input_hash:(Agent_core_sha256.digest_string approval_id) |> ok "obligation"
    in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string (trace keeper_name) |> ok "trace")
        ~turn_count:2 ~sha256:(Agent_core_sha256.digest_string "saved") |> Result.get_ok in
    let first = obligation a in
    let waiting = Sem.gate_wait ~checkpoint ~obligations:[first; obligation b; obligation c]
        |> ok "approval wait" in
    Gate.defer_direct_gate store ~operation_id ~now:3.
      ~execution_digest:operation.execution_digest ~waiting |> stored |> ignore;
    append 3 [Turn_log.Connector { attention = a }; intake "unrelated"];
    append ~outcome:Turn_log.Cancelled 4 [intake a];
    append ~keeper:"beta" 5 [intake b];
    (* The same log must give different answers on either side of handover.
       Without a completed recipient an early lookup also yields [], true. *)
    append 6 [intake a; intake b];
    check "the queued request still owns its decisions despite a matching turn" true [];
    let module Settle = Keeper_chat_operation_settlement in
    let resume () =
      let resolution = { Sem.obligation = first; decision = Sem.Gate_approved } in
      Gate.resolve_direct_gate store ~operation_id ~now:4. ~resolution |> stored |> ignore;
      ignore (run 5.);
      check "the running request still owns its decisions despite a matching turn" true []
    in
    (match ending with
     | `Queued_cancel -> Settle.cancel_queued store ~operation_id ~now:4.
     | `Handover ->
         resume ();
         Settle.hand_over_running store ~operation_id ~now:6. ~outcome_ref:"unlogged"
     | `Failure kind ->
         resume ();
         Settle.fail_running store ~operation_id ~now:6.
           ~kind ~detail:"test settlement" ~outcome_ref:None)
    |> stored |> ignore);
  let cancelled = ending = `Queued_cancel || ending = `Failure O.Turn_cancelled in
  let check label pending refs =
    check label (pending && not cancelled) (if cancelled then [] else refs)
  in
  check "only the completed recipient of both approvals is visible after handover"
    true ["trace-alpha#6"];
  append_page ws keeper_name (fun write ->
    for number = 7 to 6 + Keeper_turn_log_finished.page_size do
      let opened = open_turn ws keeper_name ~write number in
      close_turn_at ws keeper_name ~write ~opened ws.now
    done);
  let later = 7 + Keeper_turn_log_finished.page_size in
  append later [intake c];
  check "the last decision can arrive beyond the timeline"
    false ["trace-alpha#6"; Ids.Turn_ref.to_string (turn_ref keeper_name later)];
  Alcotest.(check bool) "the caller became private" true (graph (String.equal "beta") = `Null);
  words "different-request";
  Alcotest.(check bool) "ambiguous native replies select no request" true (read () = `Null)
;;

let test_turn_collaboration_retention () =
  with_workspace @@ fun ws ->
  attach ws "alpha";
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root ws.config) Dated_jsonl.Store.Root.Tool_calls)
  in
  let opened = open_turn ws "alpha" ~at:1. 1 in
  close_turn_at ws "alpha" ~opened 2.;
  let read () =
    query ws ~reads_keeper:(String.equal "alpha")
      {|{ keeperTurnCollaboration(keeperName: "alpha", turnRef: "trace-alpha#1") {
        partial branches { relation }
      } }|} |> answered "coverage" |> member "keeperTurnCollaboration"
  in
  let check name expected =
    let result = read () in
    Alcotest.(check bool) name true
      (member "partial" result = `Bool expected && member "branches" result = `List [])
  in
  check "no ledger cannot exclude a dispatch" true;
  Dated_jsonl.append_at store ~ts:0.
    (`Assoc ["keeper", `String "alpha"; "tool", `String "Read"; "ts", `Float 0.]);
  log_calls "alpha" 2 [own_call];
  check "a retained window covers a turn without a dispatch" false;
  Alcotest.(check int) "expire only the old day" 1 (Dated_jsonl.prune store ~days:1);
  check "an older turn loses coverage when the day expires" true
;;

let test_turn_collaboration ~long () =
  with_workspace @@ fun ws ->
  List.iter (attach ws) ["alpha"; "beta"; "private"];
  let returned keeper operation = Turn_log.Delegate { operation; keeper } in
  let open_selected = open_turn ws "alpha" ~stimuli:[returned "beta" "previous"] 1 in
  let submit ?(number = 1) ?(existing = false) ?(long = false) ?acknowledged name target operation =
    let state = Keeper_chat_operation.state_to_string Queued in
    let fields = ["operation_id", `String operation; "state", `String state;
      "queued_count", `Int 1; "existing", `Bool existing] in
    let fields = match acknowledged with
      | Some peer -> ("target_keeper", `String peer) :: fields
      | None -> fields
    in
    let prompt = if long then String.concat "" (List.init 600 (Fun.const "위임 요청 ")) else "private" in
    Ledger.log_call ~keeper_name:"alpha" ~tool_name:name
      ~input:(`Assoc ["target", `String target; "prompt", `String prompt])
      ~output_text:(Yojson.Safe.to_string (`Assoc fields))
      ~duration_ms:1.0 ~wire_outcome:Tool_result.Ok ~disposition:(Tool_result.Completed ())
      ~trace_id:(trace "alpha") ~keeper_turn_id:number ()
  in
  submit ~long ?acknowledged:(if long then Some "beta" else None)
    "masc_keeper_delegate" "beta" "delegated";
  submit "masc_keeper_delegate" "private" "hidden";
  submit "masc_keeper_delegate_status" "beta" "unrelated";
  submit ~existing:true "masc_keeper_delegate" "beta" "previous";
  submit ~acknowledged:"beta" "masc_keeper_delegate" "private" "mismatched";
  if long then (
    for _index = 1 to Keeper_tool_call_view.default_limit + 1 do
      submit "masc_keeper_delegate_status" "beta" "lookup"
    done);
  Ledger.flush_now ();
  (* Ledger publication can lag closure. The selected turn's identity, not
     its time range, must still include the dispatch. *)
  if long then close_turn_at ws "alpha" ~opened:open_selected (ws.now -. 30.)
  else close_turn ws "alpha" ~opened:open_selected ~closes:1 ();
  let finish ?outcome number stimuli =
    let opened = open_turn ws "alpha" ~stimuli number in
    close_turn ws "alpha" ?outcome ~opened ~closes:number ()
  in
  let read ?(number = 1) reads_keeper =
    let turn = Ids.Turn_ref.to_string (turn_ref "alpha" number) in
    query ws ~reads_keeper ~variables:["turn", `String turn]
      {|query Inspect($turn:String!) {
        keeperTurnCollaboration(keeperName: "alpha", turnRef: $turn) {
          partial branches { relation peer operationRef state execution { turnRef }
            returns { turnRef } }
        }
      }|} |> answered "collaboration" |> member "keeperTurnCollaboration"
  in
  let visible keeper = not (String.equal keeper "private") in
  let branches data = member "branches" data |> Yojson.Safe.Util.to_list in
  let interrupted = open_turn ws "alpha" ~stimuli:[returned "beta" "delegated"] 2 in
  submit ~number:2 "masc_keeper_delegate" "beta" "sent-before-stop";
  Ledger.flush_now ();
  let outcome = if long then Turn_log.Process_exited else Turn_log.Cancelled in
  close_turn ws "alpha" ~outcome ~opened:interrupted ~closes:2 ();
  let pending = branches (read visible)
    |> List.find (fun row -> member "relation" row = `String "DISPATCHED") in
  Alcotest.(check bool) "interrupted intake cannot settle the caller's wait" true
    (member "returns" pending = `List []);
  Alcotest.(check (list (pair string string))) "interrupted turn keeps only its own dispatch"
    [ "DISPATCHED", Agent_core_sha256.hex "sent-before-stop" ]
    (branches (read ~number:2 visible)
     |> List.map (fun row ->
       member "relation" row |> Yojson.Safe.Util.to_string,
       member "operationRef" row |> Yojson.Safe.Util.to_string));
  finish 3 [returned "beta" "delegated"; returned "beta" "delegated"];
  finish 4 [Turn_log.Hitl {approval = "delegated"}; returned "beta" "another";
            returned "private" "delegated"];
  (* A later unsuccessful intake cannot add another confirmed return.
     Stale_save is also recorded for an error or exception during a turn. *)
  let other_attempts =
    [Turn_log.Errored; Turn_log.Save_failed; Turn_log.Stale_save;
     Turn_log.Close_missing; Turn_log.Rolled_over]
  in
  List.iteri (fun i outcome -> finish ~outcome (5 + i) [returned "beta" "delegated"])
    other_attempts;
  Alcotest.(check bool) "redelivery is confirmed only on the completed intake" true
    (match branches (read ~number:3 visible) with
     | [row] -> member "relation" row = `String "RECEIVED"
                && member "operationRef" row = `String (Agent_core_sha256.hex "delegated")
     | _ -> false);
  let window =
    Turns.tool_entries_for_turn ~config:ws.config ~keeper_name:"alpha" ~turn_ref:(turn_ref "alpha" 1)
      ~tool:"masc_keeper_delegate" |> ok "dispatches"
  in
  let rows = window.entries in
  Alcotest.(check int) "later lookups never displace the four delegation calls" 4 (List.length rows);
  let first = List.hd rows in
  (match long, member "input" first with
   | true, `String _ -> ()
   | false, `Assoc fields when List.assoc_opt "target" fields = Some (`String "beta") -> ()
   | _ -> Alcotest.fail "expected a bounded input preview or the original Keeper target");
  let observed = member "output" first |> Yojson.Safe.Util.to_string |> Yojson.Safe.from_string in
  Alcotest.(check string) "the accepted operation survived ledger serialization"
    "delegated" (member "operation_id" observed |> Yojson.Safe.Util.to_string);
  Alcotest.(check bool) "a fresh acceptance" false (member "existing" observed |> Yojson.Safe.Util.to_bool);
  Alcotest.(check bool) "no inspection of a hidden source" true (read (String.equal "beta") = `Null);
  let data = read visible in
  let picked = branches data in
  Alcotest.(check (list string)) "one visible dispatch and one earlier return"
    ["DISPATCHED"; "RECEIVED"]
    (List.map (fun row -> member "relation" row |> Yojson.Safe.Util.to_string) picked);
  let by_relation name = List.find (fun row -> member "relation" row = `String name) picked in
  let sent = by_relation "DISPATCHED" in
  let received = by_relation "RECEIVED" in
  Alcotest.(check bool) "same operation, caller, peer and stimulus class" true
    (member "peer" sent = `String "beta"
     && member "operationRef" sent = `String (Agent_core_sha256.hex "delegated")
     && member "returns" sent = `List [`Assoc ["turnRef", `String "trace-alpha#3"]]
     && member "operationRef" received = `String (Agent_core_sha256.hex "previous"));
  Alcotest.(check bool) "a return does not prove a successful execution" true
    (member "partial" data = `Bool true && member "execution" sent = `Null
     && member "state" sent = `String "UNKNOWN");
  (* Run one real Owner with an isolated executor. Its committed operation
     identifies a specific finished turn, even when a later one exists. *)
  Eio.Switch.run @@ fun sw ->
  let module Owner = Keeper_owner_registry in
  let settled, resolve = Eio.Promise.create () in
  let runner : Keeper_operation_runner.operation_runner =
    { ready = (fun ~keeper_name:_ -> true)
    ; execute = (fun ~sw:_ ~keeper_name:_ ~claim ->
        match claim () with
        | Ok (Some _) -> Keeper_operation_runner.Operation_succeeded { outcome_ref = "trace-beta#8" }
        | Ok None | Error _ -> Alcotest.fail "the isolated peer did not receive the operation")
    ; on_execution_settled = (fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution:_ ->
        Eio.Promise.resolve resolve ())
    ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ())
    ; on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())
    }
  in
  let command result = Result.map_error Owner.command_error_to_string result |> ok "operation" in
  let base_path = ws.config.base_path in
  Owner.install_from_store ~sw ~operation_runner:(Some runner) ws.config
  |> Result.map_error Owner.install_error_to_string |> ok "install" |> ignore;
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String "beta"]) |> ok "meta" in
  Owner.create_meta ~base_path meta |> command |> ignore;
  List.iter (fun n ->
      let opened = open_turn ws "beta" n in
      close_turn ws "beta" ~opened ~closes:n ()) [8; 9];
  let continuation_channel = Keeper_continuation_channel.keeper ~keeper_name:"alpha" |> ok "return" in
  let source = Keeper_chat_operation_payload.source_to_json ~submitted_by:"alpha"
      ~thread_id:"thread-beta" ~continuation_channel ~surface:Surface_ref.Agent ~channel:"agent"
      ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
      ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:(Keeper_identity.Keeper_id.of_string "alpha")
      ~user_row_origin:Keeper_chat_store.Needs_append |> ok "source" in
  let input = Keeper_chat_operation_payload.input_to_json ~message:"request"
      ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let operation_id = Keeper_chat_operation.Operation_id.of_string "delegated" |> ok "operation" in
  Owner.submit_operation ~base_path ~keeper_name:"beta" ~operation_id ~input ~source |> command |> ignore;
  Eio.Time.with_timeout_exn ws.clock 5. (fun () -> Eio.Promise.await settled);
  let result = read (fun keeper -> not (String.equal keeper "private")) in
  let dispatch = Yojson.Safe.Util.to_list (member "branches" result)
    |> List.find (fun row -> member "relation" row = `String "DISPATCHED") in
  Alcotest.(check bool) "the settled peer operation names the turn that actually did the work" true
    (member "state" dispatch = `String "SUCCEEDED"
     && path ["execution"; "turnRef"] dispatch = `String "trace-beta#8");
  let reply ?(peer = "beta") ?(raw = "delegated") ?(turn = "trace-beta#8") reads_keeper =
    query ws ~reads_keeper
      (Printf.sprintf
         {|{ keeperTurnCollaboration(keeperName: "alpha", turnRef: "trace-alpha#1") {
           reply(peer: "%s", operationRef: "%s", executionTurnRef: "%s") { status text }
         } }|} peer (Agent_core_sha256.hex raw) turn)
    |> answered "selected reply" |> member "keeperTurnCollaboration" |> member "reply"
  in
  let append id turn content =
    let module Delivery = Keeper_chat_delivery_identity in
    let request = Delivery.Request_id.of_string id |> ok "delivery id" in
    Keeper_chat_store.append_assistant_message_once ~base_dir:base_path ~keeper_name:"beta"
      ~delivery_key:(Delivery.Operation request) ~turn_ref:(turn_ref "beta" turn)
      ~content () |> ok "assistant delivery" |> ignore
  in
  let both k = String.equal k "alpha" || String.equal k "beta" in
  append "other" 8 "unrelated reply on the same turn";
  append "next" 9 "a more recent reply";
  let check_reply name expected text =
    let result = reply both in
    Alcotest.(check bool) name true
      (member "status" result = `String expected && member "text" result = text)
  in
  check_reply "no latest or same-turn substitute" "MISSING" `Null;
  append "delegated" 8 "the answer";
  check_reply "the exact terminal reply and only its text" "AVAILABLE" (`String "the answer");
  Alcotest.(check bool) "a different selection or lost access cannot read the reply" true
    (reply ~raw:"other" both = `Null && reply ~raw:"previous" both = `Null
     && reply ~turn:"trace-beta#9" both = `Null && reply ~peer:"alpha" both = `Null
     && reply (String.equal "alpha") = `Null);
  if long then (
    let page_after keeper after =
      append_page ws keeper (fun write ->
        for number = after + 1 to after + Keeper_turn_log_finished.page_size do
          let opened = open_turn ws keeper ~write number in
          close_turn_at ws keeper ~write ~opened ws.now
        done)
    in
    let last_attempt = 4 + List.length other_attempts in
    page_after "alpha" last_attempt;
    page_after "beta" 9;
    let later = last_attempt + Keeper_turn_log_finished.page_size + 1 in
    finish later [returned "beta" "delegated"; returned "beta" "another"];
    let after = read (fun keeper -> not (String.equal keeper "private")) in
    let sent = Yojson.Safe.Util.to_list (member "branches" after)
      |> List.find (fun row -> member "relation" row = `String "DISPATCHED") in
    Alcotest.(check bool) "the original execution outlives the peer's display window" true
      (member "execution" sent = member "execution" dispatch);
    check_reply "reply outlives both timeline pages" "AVAILABLE" (`String "the answer");
    Alcotest.(check (list string)) "every matching return in log order, once per receiving turn"
      ["trace-alpha#3"; Ids.Turn_ref.to_string (turn_ref "alpha" later)]
      (member "returns" sent |> Yojson.Safe.Util.to_list
       |> List.map (fun span -> member "turnRef" span |> Yojson.Safe.Util.to_string));
    (* A direct conversation can retain the launch while many autonomous
       turns run. The newer duplicate must not become the first notice. *)
    let module History = Keeper_delegation_history in
    let trace_id = Keeper_id.Trace_id.of_string (trace "alpha") |> ok "trace" in
    let conversation = Keeper_session_record.conversation ~trace_id
        (Keeper_session_record.place ~base_path ~keeper_name:"alpha") |> ok "conversation" in
    let launch = turn_ref "alpha" 1 and admission = History.of_row first in
    let notices = History.read_notices ~config:ws.config ~keeper_name:"alpha" ~conversation
        [launch, admission] in
    let notice turn =
      match History.with_notice notices ~turn admission with
      | Receipt { notice_turn; _ } -> Option.map Ids.Turn_ref.to_string notice_turn
      | No_receipt -> Alcotest.fail "lost the verified admission"
    in
    Alcotest.(check (option string)) "first completed intake beyond the page"
      (Some (Ids.Turn_ref.to_string (turn_ref "alpha" 3))) (notice launch);
    Alcotest.(check (option string)) "a different trace cannot claim the notice"
      None (notice (turn_ref "other" 1));
    let denied = read (String.equal "alpha") in
    Alcotest.(check bool) "access revoked on both previously readable branches" true
      (member "partial" denied = `Bool true && member "branches" denied = `List []))
  else (
    let file = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name:"beta" in
    let good = In_channel.with_open_bin file In_channel.input_all in
    let broken reference =
      Printf.sprintf {|{"id":"bad","turn_ref":"%s","content":42,"ts":1}|} reference ^ "\n"
    in
    write_file file (broken "trace-beta#7" ^ good);
    check_reply "an older, unrelated broken row does not hide the reply" "AVAILABLE" (`String "the answer");
    Alcotest.(check bool) "the full transcript reader remains strict" true
      (Result.is_error (Keeper_chat_store.load_turn_transcript_result ~base_dir:base_path
         ~keeper_name:"beta" ~turn_ref:(turn_ref "beta" 8)));
    let duplicate_body turn =
      Printf.sprintf {|{"id":"old","turn_ref":"%s","content":"a","content":"b","ts":1}|} turn
      ^ "\n" ^ good
    in
    write_file file (duplicate_body "trace-beta#7");
    check_reply "a duplicate body on another proven turn is immaterial" "AVAILABLE" (`String "the answer");
    Alcotest.(check bool) "the full reader rejects duplicate fields" true
      (Result.is_error (Keeper_chat_store.load_turn_transcript_result ~base_dir:base_path
         ~keeper_name:"beta" ~turn_ref:(turn_ref "beta" 8)));
    write_file file (duplicate_body "trace-beta#8");
    check_reply "a duplicate body on the target is unreadable" "UNREADABLE" `Null;
    write_file file ({|{"turn_ref":"trace-beta#7","turn_ref":"trace-beta#8"}|} ^ "\n" ^ good);
    check_reply "a conflicting identity cannot be discarded as unrelated" "UNREADABLE" `Null;
    write_file file (broken "trace-beta#07" ^ good);
    check_reply "a noncanonical identity cannot establish an unrelated turn" "UNREADABLE" `Null;
    write_file file (broken "trace-beta#8" ^ good);
    check_reply "damage in the same turn is not ignored" "UNREADABLE" `Null;
    write_file file ("not-json\n" ^ good);
    check_reply "damage of unknown identity is not ignored" "UNREADABLE" `Null;
    Alcotest.(check bool) "no storage diagnostic after access is lost" true
      (reply (String.equal "alpha") = `Null);
    write_file file (good ^ good);
    check_reply "duplicate terminals do not select an arbitrary reply" "AMBIGUOUS" `Null)
;;

let cable_input ~at : Patchbay_passage.t =
  let module F = Patchbay_first_class in
  let module P = Patchbay_passage in
  let ends : Patchbay_signal.cable_ends =
    { from_end = ok "from" (F.parse_out_jack "keeper:alpha.out.owner_mention")
    ; to_end = ok "to" (F.parse_in_jack "keeper:alpha.in.inbox")
    }
  in
  let envelope = Patchbay_connector_path.owner_mention_event ~keeper_name:"alpha"
      ~channel_id:"only-this-channel" ~event_id:"post-1" in
  { at; patch_id = "calls"; cable_id = "called"; ends; envelope;
      receiver = P.Keeper {name = "alpha"; wake = F.Wake_now};
      outcome = P.Delivered {row_id = Some "queue-row"};
      patch_revision = None;
      origin_turn_ref = None }
;;

let cable_page ws ~reads_keeper variables =
    query ws ~reads_keeper ~variables
      {|query CableTurns($readTurns: Boolean, $historyForEvent: String, $pinnedKeeper: String,
                         $earlier: PatchbayEarlierTurnsInput, $page: PatchbayPassagePageInput) {
        patchbayCablePassages(patchId: "calls", cableId: "called",
          fromJack: "keeper:alpha.out.owner_mention", toJack: "keeper:alpha.in.inbox", limit: 5,
          readTurns: $readTurns, historyForEvent: $historyForEvent, earlier: $earlier, page: $page) {
          ... on PatchbayCablePassageLines {
            pinnedKeeperReadable(keeperName: $pinnedKeeper)
            newest {
              subjectKey eventRef inQueue
              turnOpenedAt turnClosedAt turnRef turnOutcome turnCallsUntil turnLogUnreadable
              turnHistory {
                boundary waitCoverage before runningSince runningRef
                queueSample { observedAt current { turnRef startedAt wakeSource pendingTools } }
                overlaps { turn { turnRef } }
                attempts { turnRef openedAt closedAt callsUntil outcome }
              }
            }
          }
        }
      }|}
    |> answered "event" |> member "patchbayCablePassages"
;;

let test_cable_event_turn () =
  with_workspace @@ fun ws ->
  let module F = Patchbay_first_class in
  let module P = Patchbay_passage in
  let module T = Keeper_patchbay_turns in
  attach ws "alpha";
  let line = cable_input ~at:(Unix.gettimeofday ()) in
  let envelope, ends = line.envelope, line.ends in
  let same_subject = {line with envelope = {envelope with event_id = "different-event"}} in
  let append_line item =
    ok "passage" (Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir ws.config) item)
  in
  append_line line;
  append_line same_subject;
  let opened = open_turn ws "alpha" ~stimuli:[Turn_log.Connector {attention = envelope.event_id}] 1 in
  let read_page ~reads_keeper variables = cable_page ws ~reads_keeper variables in
  let read ~reads_keeper variables =
    read_page ~reads_keeper variables |> member "newest" |> Yojson.Safe.Util.to_list
  in
  let can_compare reads_keeper name =
    let page = read_page ~reads_keeper
        ["pinnedKeeper", `String name; "page", `Assoc ["search", `String "no-matching-passage"]] in
    Alcotest.(check bool) "the pinned recipient is not on the current page" true
      (member "newest" page = `List []);
    Yojson.Safe.Util.to_bool (member "pinnedKeeperReadable" page)
  in
  Alcotest.(check bool) "a prior page belongs to the same cable" true
    (can_compare (String.equal "alpha") "alpha");
  Alcotest.(check bool) "access to the new selection does not cover a revoked pin" false
    (can_compare (String.equal "other") "alpha");
  Alcotest.(check bool) "a readable Keeper outside this wiring cannot be named as a pin" false
    (can_compare (Fun.const true) "other");
  let reference (item : P.t) = Agent_core_sha256.digest_string item.envelope.event_id in
  let history ?(reads_keeper = String.equal "alpha") pending item =
    (T.for_lines ~selection:(T.For_event (reference item)) ~config:ws.config ~reads_keeper
      ~pending [line; same_subject; item] item).history
  in
  let lookup item =
    match history P.Row_map.empty item with
    | Some result -> result
    | None -> Alcotest.fail "selected delivery has no history"
  in
  let active number =
    let run = { T.running_ref = turn_ref "alpha" number; started_at = ws.now } in
    Some { T.observed_at = ws.now; state = Receiving {run; wake_source = Queued_input; pending_tools = 0} }
  in
  let held when_taken = P.Row_map.singleton ("alpha", envelope.event_id) when_taken in
  let waiting ~pending ~closed ~running =
    match history pending line with
    | Some {attempts; active; boundary = T.Log_start; _} ->
        Alcotest.(check bool) "keeps prior failures even when queued" true
          (List.map (fun (a : T.attempt) -> a.outcome) attempts = closed);
        Alcotest.(check bool) "only a genuinely open turn is running" true
          (Option.map (fun (turn : T.running) -> turn.started_at) active = running)
    | _ -> Alcotest.fail "the pending row hid turn evidence"
  in
  waiting ~pending:(held None) ~closed:[] ~running:None;
  waiting ~pending:(held (active 1)) ~closed:[] ~running:(Some ws.now);
  waiting ~pending:P.Row_map.empty ~closed:[] ~running:None;
  close_turn ws "alpha" ~outcome:Turn_log.Errored ~opened ~closes:1 ();
  let closed = [Turn_log.Errored] in
  waiting ~pending:(held None) ~closed ~running:None;
  waiting ~pending:(held (active 1)) ~closed ~running:None;
  waiting ~pending:(held (active 2)) ~closed ~running:(Some ws.now);
  let newer = open_turn ws "alpha" ~stimuli:[Turn_log.Patchbay_event {event = "other"}; by_schedule "digest"] 2 in
  close_turn ws "alpha" ~opened:newer ~closes:2 ();
  let tick occurrence_id =
    let envelope = Patchbay_producer.envelope (Schedule_due {
      schedule_id = "digest"; occurrence_id; keeper_name = "alpha"; message = "Review" }) in
    let ends = {ends with from_end = ok "schedule" (F.parse_out_jack "schedule:digest.out.tick")} in
    {line with envelope; ends}
  in
  let due, later = tick "occ-1", tick "occ-2" in
  (match (lookup due).attempts with
   | [{turn_ref = actual; _}] ->
       Alcotest.(check string) "the same schedule occurrence" (Ids.Turn_ref.to_string (turn_ref "alpha" 2))
         (Ids.Turn_ref.to_string actual)
   | _ -> Alcotest.fail "no turn for the scheduled wake");
  (match lookup later with
   | { attempts = []; active = None; _ } -> ()
   | _ -> Alcotest.fail "a later occurrence has no result");
  let hidden = history ~reads_keeper:(Fun.const false) (held (active 2)) line in
  Alcotest.(check bool) "private running turn and previous attempts withheld" true (hidden = None);
  let unselected = T.for_lines ~config:ws.config ~selection:T.Skip
      ~reads_keeper:(fun _ -> Alcotest.fail "list read asked for a turn") ~pending:P.Row_map.empty [line] in
  Alcotest.(check bool) "list read skips all turn lookups" true ((unselected line).history = None && (unselected line).latest = T.Unobserved);
  let without_turns why rows =
    Alcotest.(check int) (why ^ " keeps both deliveries") 2 (List.length rows);
    List.iter
      (fun row ->
        Alcotest.(check bool) (why ^ " keeps the event") true (member "eventRef" row <> `Null);
        Alcotest.(check bool) (why ^ " hides turns") true
          (List.for_all (fun key -> member key row = `Null)
             ["turnHistory"; "turnOpenedAt"; "turnClosedAt"; "turnRef"; "turnOutcome"; "turnCallsUntil"]
           && member "turnLogUnreadable" row = `Bool false))
      rows
  in
  let requested = ["historyForEvent", `String (Agent_core_sha256.to_hex (reference line))] in
  without_turns "private recipient" (read ~reads_keeper:(Fun.const false) requested);
  let allowed = read ~reads_keeper:(String.equal "alpha") in
  let batch = ["readTurns", `Bool true] in
  let by search outcome =
    allowed ["page", `Assoc ["search", `String search; "outcome", `String outcome]] in
  Alcotest.(check int) "matching channel, case insensitive" 2
    (List.length (by "ONLY-THIS" "DELIVERED"));
  Alcotest.(check int) "outcome filter precedes any turn read" 0
    (List.length (by "alpha" "UNDELIVERED"));
  Alcotest.(check int) "reference finds one of two deliveries sharing a subject" 1
    (List.length (by (Agent_core_sha256.to_hex (reference line)) "DELIVERED"));
  without_turns "private batch" (read ~reads_keeper:(Fun.const false) batch);
  without_turns "explicitly disabled" (allowed (("readTurns", `Bool false) :: requested));
  without_turns "no request" (allowed []);
  without_turns "null request" (allowed ["historyForEvent", `Null]);
  without_turns "unrelated event" (allowed ["historyForEvent", `String (Agent_core_sha256.hex "elsewhere")]);
  (match allowed requested with
   | [different; matching] ->
       Alcotest.(check bool) "same subject, distinct events" true
         (member "subjectKey" matching = member "subjectKey" different
          && member "eventRef" matching <> member "eventRef" different);
       let attempts row = member "turnHistory" row |> member "attempts" |> Yojson.Safe.Util.to_list in
       Alcotest.(check bool) "no inference from subject" true (member "turnHistory" different = `Null);
       (match attempts matching with
        | [attempt] ->
            Alcotest.(check string) "exact turn, not the latest" (Ids.Turn_ref.to_string (turn_ref "alpha" 1))
              (Yojson.Safe.Util.to_string (member "turnRef" attempt));
            Alcotest.(check string) "unsuccessful turn after delivery" "ERRORED"
              (Yojson.Safe.Util.to_string (member "outcome" attempt))
        | _ -> Alcotest.fail "expected one receiving turn")
   | _ -> Alcotest.fail "the two events did not come through");
  let duplicate = {line with outcome = P.Already_held {row_id = "queue-row"}} in
  Alcotest.(check bool) "duplicate did not start a turn" true (history P.Row_map.empty duplicate = None);
  (* An unmatched delivery must not walk a Keeper's entire history. Use
     the timeline's actual window, including turns with no cable input. *)
  append_page ws "alpha" (fun write ->
    for number = 3 to Turns.turns_looked_at do
      let opened = open_turn ws "alpha" ~write number in
      close_turn_at ws "alpha" ~write ~opened ws.now
    done);
  (match (lookup line).attempts with
   | [{outcome = Turn_log.Errored; _}] -> ()
   | _ -> Alcotest.fail "the oldest turn of this page was skipped");
  let opened = open_turn ws "alpha"
      ~stimuli:[Turn_log.Patchbay_event {event = same_subject.envelope.event_id}]
      (Turns.turns_looked_at + 1) in
  close_turn_at ws "alpha" ~opened ws.now;
  (match lookup line with
   | { attempts = []; active = None; boundary = T.Window_limit; _ } -> ()
   | _ -> Alcotest.fail "outside this page is unobserved");
  (match (lookup same_subject).attempts with
   | [{outcome = Turn_log.Completed; _}] -> ()
   | _ -> Alcotest.fail "a missing event hid the other event's result");
  let before = (lookup line).before |> Option.get in
  let earlier = "earlier", `Assoc ["before", `String before; "keeperName", `String "alpha"] in
  let older () = member "turnHistory" (List.nth (allowed (earlier :: requested)) 1) in
  without_turns "private earlier history"
    (read ~reads_keeper:(Fun.const false) (earlier :: requested));
  let other = ["historyForEvent", `String (Agent_core_sha256.to_hex (reference same_subject)); earlier] in
  Alcotest.(check bool) "cursor belongs to exactly one event" true
    (member "boundary" (member "turnHistory" (List.hd (allowed other))) = `String "READ_ERROR");
  let retry = Turn_log.Patchbay_event {event = envelope.event_id} in
  let failed = Turns.turns_looked_at + 2 in
  let first = open_turn ws "alpha" ~stimuli:[retry; retry] ~at:ws.now failed in
  close_turn_at ws "alpha" ~opened:first ~outcome:Turn_log.Errored (ws.now +. 1.);
  let resumed = open_turn ws "alpha" ~stimuli:[retry] ~at:(ws.now -. 1.) (failed + 1) in
  close_turn_at ws "alpha" ~opened:resumed ~outcome:Turn_log.Cancelled ws.now;
  let recovered = open_turn ws "alpha" ~stimuli:[retry] ~at:(ws.now +. 2.) (failed + 2) in
  close_turn_at ws "alpha" ~opened:recovered (ws.now +. 3.);
  let check_retries boundary =
    let matching = List.nth (allowed requested) 1 in
    let result = member "turnHistory" matching in
    let attempts = Yojson.Safe.Util.to_list (member "attempts" result) in
    let reference n = Ids.Turn_ref.to_string (turn_ref "alpha" n) in
    Alcotest.(check string) "the log reports where it stopped" boundary
      (Yojson.Safe.Util.to_string (member "boundary" result));
    if boundary = "READ_ERROR" then
      Alcotest.(check bool) "a failed scan never confirms the wait interval" true
        (member "waitCoverage" result = `String "NOT_MEASURED");
    Alcotest.(check (list (pair string string))) "one row per attempt in append order"
      [ reference failed, "ERRORED"; reference (failed + 1), "CANCELLED"; reference (failed + 2), "COMPLETED" ]
      (List.map (fun attempt ->
          Yojson.Safe.Util.to_string (member "turnRef" attempt),
          Yojson.Safe.Util.to_string (member "outcome" attempt)) attempts)
  in
  let check_latest () =
    let latest = List.nth (allowed batch) 1 in
    Alcotest.(check bool) "batch lookup gives the last match without collecting history" true
      (member "turnHistory" latest = `Null && member "turnLogUnreadable" latest = `Bool false
       && member "turnRef" latest = `String (Ids.Turn_ref.to_string (turn_ref "alpha" (failed + 2)))
       && member "turnOutcome" latest = `String "COMPLETED"
       && Yojson.Safe.Util.to_float (member "turnOpenedAt" latest) = ws.now +. 2.
       && Yojson.Safe.Util.to_float (member "turnClosedAt" latest) = ws.now +. 3.
       && Yojson.Safe.Util.to_float (member "turnCallsUntil" latest) > ws.now +. 3.)
  in
  check_latest ();
  check_retries "WINDOW_LIMIT";
  let earlier_page = older () in
  Alcotest.(check bool) "stable anchor after more retries, no newer turn repeated" true
    (member "boundary" earlier_page = `String "LOG_START"
     && member "before" earlier_page = `Null
     && List.map (member "turnRef") (Yojson.Safe.Util.to_list (member "attempts" earlier_page))
        = [`String (Ids.Turn_ref.to_string (turn_ref "alpha" 1))]);
  spoil_line ws "alpha" ~at:opened;
  check_retries "READ_ERROR";
  check_latest ();
  (* The queue is observed before the log. Simulate the registry still
     holding a closed turn, then the very next attempt of the same row. *)
  let base_path = ws.config.base_path in
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String "alpha"; "trace_id", `String (trace "alpha")]) |> ok "reviewer" in
  let _entry = Keeper_registry.For_testing.register ~base_path "alpha" meta in
  Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path "alpha") (fun () ->
    let channel = ok "channel" (Keeper_continuation_channel.dashboard ~thread_id:"mention") in
    let stimulus : Keeper_event_queue.stimulus =
      { post_id = envelope.event_id; urgency = Low; arrived_at = ws.now;
        payload = Connector_attention { event_id = envelope.event_id; channel } }
    in
    Keeper_registry_event_queue.enqueue_durable_result ~base_path "alpha" stimulus |> ok "queued wake";
    let during turn_id running =
      let observation_token = Keeper_turn_observation_token.fresh () in
      Keeper_registry.mark_turn_started ~observation_token ~base_path
        ~wake:(Woken [stimulus.payload]) ~turn_id "alpha";
      Fun.protect ~finally:(fun () -> Keeper_registry.mark_turn_finished ~observation_token ~base_path "alpha")
        (fun () ->
          let row = List.nth (allowed requested) 1 in
          Alcotest.(check bool) "the delivery is still held" true (member "inQueue" row = `Bool true);
          let history = member "turnHistory" row in
          Alcotest.(check bool) "the registry reference distinguishes a retry from a closed turn"
            running (member "runningSince" history <> `Null);
          Alcotest.(check (option string)) "approval lookup follows only the open attempt"
            (if running then Some (Ids.Turn_ref.to_string (turn_ref "alpha" turn_id)) else None)
            (Yojson.Safe.Util.to_string_option (member "runningRef" history)))
    in
    during (failed + 2) false;
    during (failed + 3) true);
  append_text (log_path ws "alpha") "not a turn record\n";
  match lookup line with
  | { attempts = []; boundary = T.Read_error; active = None; _ } -> ()
  | _ -> Alcotest.fail "do not skip unreadable log lines"
;;

let test_cable_queue_sample () =
  with_workspace @@ fun ws ->
  attach ws "alpha";
  let line = cable_input ~at:(ws.now -. 20.) in
  let event_id = line.envelope.event_id in
  let base_path = ws.config.base_path in
  ok "passage" (Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir ws.config) line);
  let prior = open_turn ws "alpha" ~at:(ws.now -. 25.) 1 in
  close_turn_at ws "alpha" ~opened:prior (ws.now -. 12.);
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String "alpha"; "trace_id", `String (trace "alpha")]) |> ok "meta" in
  let _entry = Keeper_registry.For_testing.register ~base_path "alpha" meta in
  Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path "alpha") @@ fun () ->
  let channel = ok "channel" (Keeper_continuation_channel.dashboard ~thread_id:"mention") in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = event_id; urgency = Low; arrived_at = line.at;
      payload = Connector_attention { event_id; channel } }
  in
  Keeper_registry_event_queue.enqueue_durable_result ~base_path "alpha" stimulus |> ok "queue";
  let history ?(reads_keeper = String.equal "alpha") () =
    cable_page ws ~reads_keeper ["historyForEvent", `String (Agent_core_sha256.hex event_id)]
    |> member "newest" |> Yojson.Safe.Util.to_list |> List.hd |> member "turnHistory"
  in
  let current = path ["queueSample"; "current"] in
  let queued = history () in
  Alcotest.(check bool) "before first receipt, the known wait includes already closed work" true
    (member "runningRef" queued = `Null && current queued = `Null
     && Yojson.Safe.Util.to_float (path ["queueSample"; "observedAt"] queued) >= ws.now
     && List.map (path ["turn"; "turnRef"]) (Yojson.Safe.Util.to_list (member "overlaps" queued))
        = [`String "trace-alpha#1"]);
  let during turn_id wake check =
    let observation_token = Keeper_turn_observation_token.fresh () in
    Keeper_registry.mark_turn_started ~observation_token ~base_path ~wake ~turn_id "alpha";
    Fun.protect ~finally:(fun () -> Keeper_registry.mark_turn_finished ~observation_token ~base_path "alpha")
      (fun () ->
        Keeper_registry.record_turn_tool_inflight ~observation_token ~base_path "alpha" ~count:(fun () -> 2);
        check (history ()))
  in
  during 1 Chat_request (fun h ->
    Alcotest.(check bool) "a closed neighbour supersedes its registry entry" true
      (member "queueSample" h = `Null));
  during 2 Chat_request (fun h ->
    Alcotest.(check bool) "the other turn does not become a recipient" true
      (member "runningRef" h = `Null && member "turnRef" (current h) = `String "trace-alpha#2"
       && member "pendingTools" (current h) = `Int 2 && member "wakeSource" (current h) = `String "DIRECT_REQUEST");
    Alcotest.(check bool) "withheld even while the other turn is using tools" true
      (history ~reads_keeper:(Fun.const false) () = `Null));
  let other = Keeper_event_queue.Connector_attention { event_id = "other"; channel } in
  during 3 (Woken [other]) (fun h ->
    Alcotest.(check bool) "same channel, different event stays separate" true
      (member "runningRef" h = `Null && member "wakeSource" (current h) = `String "QUEUED_INPUT"));
  during 4 (Woken [other; stimulus.payload]) (fun h ->
    Alcotest.(check bool) "exact member of the batch owns the tool count" true
      (member "runningRef" h = `String "trace-alpha#4"
       && member "runningSince" h = member "startedAt" (current h)
       && member "turnRef" (current h) = member "runningRef" h
       && member "pendingTools" (current h) = `Int 2);
    let opened = open_turn ws "alpha" ~at:ws.now ~stimuli:[Turn_log.Connector {attention = event_id}] 4 in
    close_turn_at ws "alpha" ~opened (Unix.gettimeofday ());
    let closed = history () in
    Alcotest.(check bool) "closing this delivery clears its progress even before acknowledgement" true
      (member "runningRef" closed = `Null && member "queueSample" closed = `Null
       && List.map (member "turnRef") (Yojson.Safe.Util.to_list (member "attempts" closed))
          = [`String "trace-alpha#4"]));
  append_text (log_path ws "alpha") "unreadable\n";
  during 5 Proactive_tick (fun h ->
    Alcotest.(check bool) "unreadable closes cannot support an ongoing overlap" true
      (member "boundary" h = `String "READ_ERROR" && member "queueSample" h = `Null))
;;

let test_cable_wait_overlap () =
  with_workspace @@ fun ws ->
  let module T = Keeper_patchbay_turns in
  attach ws "alpha";
  let envelope = Patchbay_connector_path.owner_mention_event ~keeper_name:"alpha"
      ~channel_id:"fixture" ~event_id:"arrival" in
  let ends : Patchbay_signal.cable_ends =
    { from_end = ok "from" (Patchbay_first_class.parse_out_jack "keeper:alpha.out.owner_mention")
    ; to_end = ok "to" (Patchbay_first_class.parse_in_jack "keeper:alpha.in.inbox") }
  in
  let line : Patchbay_passage.t =
    { at = ws.now; patch_id = "p"; cable_id = "c"; ends; envelope;
      receiver = Keeper {name = "alpha"; wake = Wake_now};
      outcome = Delivered {row_id = Some "arrival-row"};
      patch_revision = None;
      origin_turn_ref = None }
  in
  let write number from until stimuli =
    let opened = open_turn ws "alpha" ~at:(ws.now +. from) ~stimuli number in
    close_turn_at ws "alpha" ~opened (ws.now +. until)
  in
  let retry_event = "retained-retry" in
  let retry = Turn_log.Patchbay_event { event = retry_event } in
  write 1 (-10.) 0. [retry];
  write 2 (-1.) 4. [Turn_log.Tool_result {receipt = "private"}];
  write 3 4. 12. [by_schedule "private"];
  write 4 13. 14. [];
  write 5 15. 21. [Turn_log.Connector { attention = envelope.event_id }; retry];
  write 6 21. 24. [];
  let find reads_keeper =
    let selection = T.For_event (Agent_core_sha256.digest_string envelope.event_id) in
    (T.for_lines ~selection ~config:ws.config ~reads_keeper ~pending:Patchbay_passage.Row_map.empty [line] line).history
  in
  Alcotest.(check bool) "no private intervals" true (find (Fun.const false) = None);
  let history = Option.get (find (String.equal "alpha")) in
  Alcotest.(check bool) "only other turns intersecting this wait, in log order" true
    (List.map (fun (o : T.overlap) -> Ids.Turn_ref.absolute_turn o.turn.turn_ref, o.activity)
       history.overlaps = [2, T.Tool_result; 3, T.Scheduled; 4, T.No_stimulus]);
  Alcotest.(check int) "one exact attempt" 1 (List.length history.attempts);
  (* Put turn 5 at the beginning of the recent page. Turns 2..4
     overlap both the first receipt and a retry of a different event. *)
  append_page ws "alpha" (fun write ->
    for number = 7 to Turns.turns_looked_at + 4 do
      let opened = open_turn ws "alpha" ~write ~at:(ws.now +. 25.) number in
      close_turn_at ws "alpha" ~write ~opened (ws.now +. 26.)
    done);
  let across item count =
    let read selection =
      let observe = T.for_lines ~selection ~config:ws.config ~reads_keeper:(String.equal "alpha")
          ~pending:Patchbay_passage.Row_map.empty [item] in
      Option.get (observe item).history
    in
    let event = Agent_core_sha256.digest_string item.Patchbay_passage.envelope.event_id in
    let latest = read (T.For_event event) in
    let previous = read (T.Earlier {event; keeper = "alpha"; before = Option.get latest.before}) in
    Alcotest.(check int) "the earlier window has zero or one previous attempt"
      count (List.length previous.attempts);
    Alcotest.(check (list int)) "the overlapping work after any prior attempt survives paging"
      [2; 3; 4] (List.map (fun (o : T.overlap) -> Ids.Turn_ref.absolute_turn o.turn.turn_ref)
                    (previous.overlaps @ latest.overlaps))
  in
  across line 0;
  across { line with at = ws.now -. 11.; envelope = {envelope with event_id = retry_event} } 1
;;

let test_wait_coverage () =
  with_workspace @@ fun ws ->
  let module T = Keeper_patchbay_turns in
  attach ws "alpha";
  let ends : Patchbay_signal.cable_ends =
    { from_end = ok "from" (Patchbay_first_class.parse_out_jack "keeper:alpha.out.owner_mention")
    ; to_end = ok "to" (Patchbay_first_class.parse_in_jack "keeper:alpha.in.inbox") }
  in
  let delivery id at : Patchbay_passage.t =
    let envelope = Patchbay_connector_path.owner_mention_event ~keeper_name:"alpha"
        ~channel_id:"fixture" ~event_id:id in
    { at = ws.now +. at; patch_id = "p"; cable_id = "c"; ends; envelope;
      receiver = Keeper {name = "alpha"; wake = Wake_now};
      outcome = Delivered {row_id = Some id};
      patch_revision = None;
      origin_turn_ref = None }
  in
  let idle = delivery "idle" 2. and earlier = delivery "earlier" (-1.)
  and reversed = delivery "reversed" 7. and edge = delivery "edge" 0.25 in
  let take (item : Patchbay_passage.t) =
    Turn_log.Connector {attention = item.envelope.event_id}
  in
  append_page ws "alpha" (fun write ->
    let turn number from until stimuli =
      let opened = open_turn ws "alpha" ~write ~at:(ws.now +. from) ~stimuli number in
      close_turn_at ws "alpha" ~write ~opened (ws.now +. until)
    in
    (* Turn 2 is the oldest record in the recent page. The previous
       close is later than both its opening and the delivery at 0.25. *)
    turn 1 (-4.) 0.5 [];
    turn 2 0. 1. [];
    turn 3 3. 4. [by_schedule "private"];
    turn 4 5. 6. [take idle; take earlier; take edge];
    turn 5 9. 8. [];
    turn 6 11. 12. [take reversed];
    for number = 7 to Turns.turns_looked_at + 1 do
      let from = float_of_int (2 * number) in
      turn number from (from +. 1.) []
    done);
  let read ?before (item : Patchbay_passage.t) =
    let event = Agent_core_sha256.digest_string item.envelope.event_id in
    let selection = match before with
      | None -> T.For_event event
      | Some before -> T.Earlier {event; keeper = "alpha"; before}
    in
    let observe = T.for_lines ~selection ~config:ws.config ~reads_keeper:(String.equal "alpha")
        ~pending:Patchbay_passage.Row_map.empty [item] in
    Option.get (observe item).history
  in
  let boundary = read edge in
  Alcotest.(check bool) "a conflict at the edge is visible before requesting another page" true
    (boundary.wait_coverage = T.Clock_conflict && Option.is_some boundary.before
     && List.length boundary.attempts = 1 && List.length boundary.overlaps = 2);
  let gap = read idle in
  Alcotest.(check bool) "delivery in an idle gap is covered even with an older page" true
    (gap.wait_coverage = T.Reached_delivery && gap.boundary = T.Window_limit
     && Option.is_some gap.before && List.length gap.overlaps = 1);
  let partial = read earlier in
  Alcotest.(check bool) "having the exact receiving turn does not cover an earlier delivery" true
    (partial.wait_coverage = T.Earlier_needed && List.length partial.attempts = 1);
  let first = read ~before:(Option.get partial.before) earlier in
  Alcotest.(check bool) "a cross-page clock inversion survives reaching the start" true
    (first.wait_coverage = T.Clock_conflict && first.boundary = T.Log_start);
  let clock = read reversed in
  Alcotest.(check bool) "an inverted span cannot be silently filtered into an idle gap" true
    (clock.wait_coverage = T.Clock_conflict && clock.overlaps = [])
;;

let turn_fields =
  {|
  fragment turn on KeeperTurn {
    id keeperName turnRef closedAt callsUntil outcome
    keeper { name }
    cause {
      __typename
      ... on KeeperTurnScheduleCause { scheduleId title }
      ... on KeeperTurnTaskCause { taskId task { title } }
      ... on KeeperTurnBoardCause { postId post { title } }
      ... on KeeperTurnOtherCause { kind sender }
    }
    services { providerId label calls failed held }
    subjects { providerId label reference opaque url }
    closing {
      __typename
      ... on KeeperTurnClosingText { text }
      ... on KeeperTurnClosingAbsent { reason }
      ... on KeeperTurnClosingUnavailable { detail }
    }
  }
|}
;;

let page_query =
  {|
  query Page($first: Int!, $after: String, $keepers: [String!]) {
    connectorTurns(first: $first, after: $after, keepers: $keepers) {
      edges { cursor node { ...turn } }
      pageInfo { hasNextPage endCursor }
      lookedBackTo
      unread { keeperName detail }
      hiddenKeepers
    }
  }
|}
  ^ turn_fields
;;

let node_query = "query Node($id: ID!) { node(id: $id) { ...turn } }" ^ turn_fields

(* A Keeper the workspace knows, with the service attached. *)
let persisted ws keeper =
  Masc_test_deps.declare_fixture_keeper ~base_path:ws.config.Workspace.base_path
    ~sandbox_profile:(Some Keeper_types_profile.Docker) ~sandbox_image:"base" keeper;
  let meta =
    Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper ]) |> ok "Keeper"
  in
  Keeper_meta_store.replace_snapshot ws.config meta |> ok "Keeper snapshot";
  attach ws keeper
;;

let a_task ~id ~title : Masc_domain.task =
  { id
  ; title
  ; description = ""
  ; task_status = Masc_domain.Todo
  ; priority = 2
  ; files = []
  ; created_at = "2026-01-01T00:00:00Z"
  ; created_by = None
  ; predecessor_task_id = None
  ; contract = None
  ; execution_links = Masc_domain.no_execution_links
  ; handoff_context = None
  ; cycle_count = 0
  ; released_rejection_verification_id = None
  ; flaw_rejections = []
  }
;;

let nodes page =
  path [ "connectorTurns"; "edges" ] page
  |> Yojson.Safe.Util.to_list
  |> List.map (member "node")
;;

let text_of json = Yojson.Safe.Util.to_string json

let test_the_page_and_the_node_answer_one_turn () =
  with_workspace
  @@ fun ws ->
  persisted ws "alpha";
  let backlog = Workspace_backlog.read_backlog ws.config in
  Workspace_backlog.write_backlog ws.config
    { backlog with tasks = [ a_task ~id:"task-1" ~title:"Ship it" ] };
  finished ws "alpha" ~closes:1 1 ~task:(held "task-1") ~wrote:(text_block "Done.");
  let page = answered "the page" (query ws ~variables:[ "first", `Int 5 ] page_query) in
  let turn =
    match nodes page with
    | [ turn ] -> turn
    | turns -> Alcotest.failf "%d turns instead of one" (List.length turns)
  in
  let says what keys expected = Alcotest.(check string) what expected (text_of (path keys turn)) in
  let closed_at = Yojson.Safe.Util.to_number (member "closedAt" turn) in
  let until = Yojson.Safe.Util.to_number (member "callsUntil" turn) in
  Alcotest.(check bool) "records include the closing timestamp and stop before the next instant"
    true (Float.equal until (Float.succ closed_at));
  says "the Keeper" [ "keeper"; "name" ] "alpha";
  says "the kind of thread" [ "cause"; "__typename" ] "KeeperTurnTaskCause";
  says "the Task it is about" [ "cause"; "task"; "title" ] "Ship it";
  says "what it wrote last" [ "closing"; "text" ] "Done.";
  (match member "subjects" turn with
   | `List [ subject ] ->
     Alcotest.(check string) "the ticket's own page" "https://tracker.test/browse/T-1"
       (text_of (member "url" subject))
   | subjects -> Alcotest.failf "one ticket: %s" (Yojson.Safe.to_string subjects));
  let node =
    query ws ~variables:[ "id", member "id" turn ] node_query
    |> answered "the node"
    |> member "node"
  in
  Alcotest.(check string) "node(id:) answers what the page did" (Yojson.Safe.to_string turn)
    (Yojson.Safe.to_string node)
;;

let graphql_pool_jobs () =
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> Yojson.Safe.Util.to_list (path [ lane; "by_name" ] lanes))
  |> List.filter (fun job -> String.equal "Graphql_api.execute" (text_of (member "name" job)))
  |> List.fold_left (fun total job -> total + Yojson.Safe.Util.to_int (member "count" job)) 0
;;

(* The page is read, and the Keeper and the Task its turn points at are loaded,
   in one job on a worker. *)
let test_a_worker_answers_the_page () =
  with_workspace
  @@ fun ws ->
  persisted ws "alpha";
  let backlog = Workspace_backlog.read_backlog ws.config in
  Workspace_backlog.write_backlog ws.config
    { backlog with tasks = [ a_task ~id:"task-1" ~title:"Ship it" ] };
  finished ws "alpha" ~closes:1 1 ~task:(held "task-1") ~wrote:(text_block "Done.");
  let page () =
    query ws ~variables:[ "first", `Int 5 ] page_query
    |> answered "the page"
    |> Yojson.Safe.to_string
  in
  let expected = page () in
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 ws.domain_mgr);
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let jobs = graphql_pool_jobs () in
  Alcotest.(check string) "a worker gives the same page" expected (page ());
  Alcotest.(check int) "in one job" 1 (graphql_pool_jobs () - jobs)
;;

let test_a_cursor_goes_on_where_the_page_stopped () =
  with_workspace
  @@ fun ws ->
  persisted ws "alpha";
  List.iter (fun number -> finished ws "alpha" ~closes:number number) [ 1; 2; 3 ];
  let page after =
    answered "a page" (query ws ~variables:[ "first", `Int 2; "after", after ] page_query)
  in
  let turn_refs page = List.map (fun node -> text_of (member "turnRef" node)) (nodes page) in
  let first = page `Null in
  Alcotest.(check (list string)) "the latest two" [ "trace-alpha#3"; "trace-alpha#2" ]
    (turn_refs first);
  let info key = path [ "connectorTurns"; "pageInfo"; key ] in
  Alcotest.(check bool) "more is left" true (info "hasNextPage" first = `Bool true);
  let second = page (info "endCursor" first) in
  Alcotest.(check (list string)) "the rest" [ "trace-alpha#1" ] (turn_refs second);
  Alcotest.(check bool) "and no more" true (info "hasNextPage" second = `Bool false)
;;

let newer_query =
  {|
  query Newer($last: Int, $before: String, $first: Int, $after: String) {
    connectorTurns(last: $last, before: $before, first: $first, after: $after) {
      edges { cursor node { turnRef } }
      pageInfo { hasPreviousPage startCursor }
    }
  }
|}
;;

let test_the_start_of_a_page_leads_to_the_newer_ones () =
  with_workspace
  @@ fun ws ->
  persisted ws "alpha";
  finished ws "alpha" ~calls:[ own_call ] ~closes:1 1;
  let start json = path [ "connectorTurns"; "pageInfo"; "startCursor" ] json in
  let above before =
    answered "the turns above" (query ws ~variables:[ "last", `Int 2; "before", before ] newer_query)
  in
  let turn_refs page = List.map (fun node -> text_of (member "turnRef" node)) (nodes page) in
  let check what ~more expected page =
    Alcotest.(check (list string)) what expected (turn_refs page);
    Alcotest.(check bool) (what ^ ": more above") more
      (path [ "connectorTurns"; "pageInfo"; "hasPreviousPage" ] page = `Bool true)
  in
  let empty = answered "a page" (query ws ~variables:[ "first", `Int 2 ] newer_query) in
  check "the turn used no service" ~more:false [] empty;
  List.iter (fun number -> finished ws "alpha" ~closes:number number) [ 2; 3; 4 ];
  let next = above (start empty) in
  check "above a page that shows none" ~more:true [ "trace-alpha#3"; "trace-alpha#2" ] next;
  let newest = above (start next) in
  check "above those" ~more:false [ "trace-alpha#4" ] newest;
  let none = above (start newest) in
  check "above the newest" ~more:false [] none;
  Alcotest.(check bool) "the reader keeps its place" true (start none = `Null);
  List.iter
    (fun (what, variables) ->
      Alcotest.(check int) what 1 (List.length (errors (query ws ~variables newer_query))))
    [ "no count", []
    ; "the oldest ones there are", [ "last", `Int 2 ]
    ; "a place without a count", [ "before", start next ]
    ; "both ways", [ "first", `Int 2; "last", `Int 2; "before", start next ]
    ; "more than a page holds", [ "last", `Int (Turns.max_first + 1); "before", start next ]
    ; "a cursor of nothing", [ "last", `Int 2; "before", `String "somewhere" ]
    ]
;;

let test_a_page_that_cannot_be_read_as_asked_is_refused () =
  with_workspace
  @@ fun ws ->
  persisted ws "alpha";
  finished ws "alpha" ~closes:1 1;
  let first = query ws ~variables:[ "first", `Int 1 ] page_query |> answered "the first page" in
  let good =
    [ "first", `Int Turns.max_first
    ; "after", path [ "connectorTurns"; "pageInfo"; "endCursor" ] first
    ; "keepers", `List [ `String "alpha" ]
    ]
  in
  ignore (query ws ~variables:good page_query |> answered "every argument good" : Yojson.Safe.t);
  List.iter
    (fun (what, name, value) ->
      let variables = (name, value) :: List.remove_assoc name good in
      Alcotest.(check int) what 1 (List.length (errors (query ws ~variables page_query))))
    [ "no turn asked for", "first", `Int 0
    ; "more than a page holds", "first", `Int (Turns.max_first + 1)
    ; "a cursor of nothing", "after", `String "somewhere"
    ; "a name no Keeper can have", "keepers", `List [ `String "a/b" ]
    ]
;;

(* A page is refused whole by the dashboard when it holds an error, so what a
   turn points at must not become one when it is gone. *)
let test_a_thing_that_is_gone_leaves_the_page_whole () =
  with_workspace
  @@ fun ws ->
  Masc_test_deps.with_workspace ws.config.Workspace.base_path
  @@ fun () ->
  let drop () =
    Board.reset_global_for_test ();
    Board_dispatch.reset_for_test ()
  in
  drop ();
  Fun.protect ~finally:drop
  @@ fun () ->
  (match
     Board_dispatch.init_jsonl ~base_path:ws.config.Workspace.base_path
       ~recipient_lookup:Recipient_lookup.unavailable ()
   with
   | Ok () -> ()
   | Error _ -> Alcotest.fail "the Board refused the test's workspace");
  persisted ws "alpha";
  finished ws "alpha" ~closes:1 1 ~task:(held "task-gone");
  finished ws "alpha" ~closes:2 2 ~stimuli:[ board "p-gone" ];
  match nodes (answered "the page" (query ws ~variables:[ "first", `Int 5 ] page_query)) with
  | [ by_post; by_task ] ->
    Alcotest.(check string) "the post's id stays" "p-gone"
      (text_of (path [ "cause"; "postId" ] by_post));
    Alcotest.(check bool) "without the post" true (path [ "cause"; "post" ] by_post = `Null);
    Alcotest.(check string) "the Task's id stays" "task-gone"
      (text_of (path [ "cause"; "taskId" ] by_task));
    Alcotest.(check bool) "without the Task" true (path [ "cause"; "task" ] by_task = `Null)
  | turns -> Alcotest.failf "%d turns instead of two" (List.length turns)
;;

let test_a_reader_sees_only_the_keepers_it_may_read () =
  with_workspace
  @@ fun ws ->
  List.iter (persisted ws) [ "alpha"; "beta" ];
  finished ws "alpha" ~closes:1 1;
  finished ws "beta" ~closes:2 1;
  let reads_keeper keeper = not (String.equal keeper "beta") in
  let page =
    answered "the page" (query ws ~reads_keeper ~variables:[ "first", `Int 5 ] page_query)
  in
  let check what page ~expected ~hidden =
    Alcotest.(check (list string)) what expected
      (List.map (fun node -> text_of (member "keeperName" node)) (nodes page));
    Alcotest.(check int) (what ^ ": the hidden are counted") hidden
      (Yojson.Safe.Util.to_int (path [ "connectorTurns"; "hiddenKeepers" ] page))
  in
  check "only the Keeper it may read" page ~expected:[ "alpha" ] ~hidden:1;
  let of_beta =
    query ws ~reads_keeper
      ~variables:[ "first", `Int 5; "keepers", `List [ `String "beta" ] ]
      page_query
    |> answered "the other's page"
  in
  check "asking for the other by name" of_beta ~expected:[] ~hidden:1;
  let hidden =
    Graphql_node_ref.encode
      (Graphql_node_ref.Keeper_turn { keeper_name = "beta"; turn_ref = turn_ref "beta" 1 })
  in
  match errors (query ws ~reads_keeper ~variables:[ "id", `String hidden ] node_query) with
  | [ error ] ->
    Alcotest.(check string) "its turn is refused by id too" "FORBIDDEN"
      (text_of (path [ "extensions"; "code" ] error))
  | errors -> Alcotest.failf "%d errors instead of one" (List.length errors)
;;

(* A schedule can be pointed at another Keeper after it woke this one. Its
   title is then the other's, whom a reader of this turn may not read. *)
let test_a_schedule_is_titled_for_the_keeper_it_wakes_now () =
  with_workspace
  @@ fun ws ->
  List.iter (persisted ws) [ "alpha"; "beta" ];
  let title = "Count the herons at four" in
  insert_schedule ws ~schedule_id:"sched-1" ~wakes:"beta" ~title:(Some title);
  finished ws "alpha" ~closes:1 1 ~stimuli:[ by_schedule "sched-1" ];
  finished ws "beta" ~closes:2 1 ~stimuli:[ by_schedule "sched-1" ];
  List.iter
    (fun (keeper, expected) ->
      let page =
        query ws ~reads_keeper:(String.equal keeper) ~variables:[ "first", `Int 5 ] page_query
        |> answered (keeper ^ "'s page")
      in
      match nodes page with
      | [ turn ] ->
        Alcotest.(check string) (keeper ^ "'s turn names the schedule") "sched-1"
          (text_of (path [ "cause"; "scheduleId" ] turn));
        Alcotest.(check (option string)) (keeper ^ "'s turn and the title") expected
          (Yojson.Safe.Util.to_string_option (path [ "cause"; "title" ] turn));
        Alcotest.(check bool) (keeper ^ "'s page holds the title") (Option.is_some expected)
          (Astring.String.is_infix ~affix:title (Yojson.Safe.to_string page))
      | turns -> Alcotest.failf "%s: %d turns instead of one" keeper (List.length turns))
    [ "alpha", None; "beta", Some title ]
;;

let () =
  let case name test = Alcotest.test_case name `Quick test in
  Alcotest.run "connector_turns"
    [ ( "a turn"
      , [ case "the closing text follows the last tool call"
            test_the_closing_text_follows_the_last_tool_call
        ; case "a thread is named by what woke the turn"
            test_a_thread_is_named_by_what_woke_the_turn
        ; case "it says which services it used and on what"
            test_a_turn_says_which_services_it_used_and_on_what
        ; case "a call that waits for an approval was not sent"
            test_a_call_that_waits_for_an_approval_was_not_sent
        ; case "a call whose arguments were cut is reported"
            test_a_call_whose_arguments_were_cut_is_reported
        ; case "it comes when it ends" test_a_turn_comes_when_it_ends
        ; case "the clock stops or goes back" test_records_when_the_clock_does_not_advance
        ; case "the turn is selected before the limit" test_calls_are_selected_before_the_limit
        ; case "connector failures precede the period limit" test_failure_window
        ; case "a secret is neither shown nor a name" test_a_secret_is_neither_shown_nor_a_name
        ; case "the next read sees what changed" test_the_next_read_sees_what_changed
        ; case "a journal that does not read names no path"
            test_a_journal_that_does_not_read_names_no_path
        ] )
    ; ( "pages"
      , [ case "they go back over every Keeper" test_pages_go_back_over_every_keeper
        ; case "they end where the ledger does" test_the_pages_end_where_the_ledger_does
        ; case "an idle turn after a clock change" test_an_idle_turn_after_a_clock_change
        ; case "the scan boundary checks a finished turn" test_scan_boundary_checks_finished_turn
        ; case "the next page can still reach the turn" test_the_next_page_can_still_reach_the_turn
        ; case "every post is on one page when the logs are long"
            test_every_post_is_on_one_page_when_the_logs_are_long
        ; case "the posts above a place" test_the_posts_above_a_place
        ; case "a turn whose calls come late is not passed over"
            test_a_turn_whose_calls_come_late_is_not_passed_over
        ; case "what does not read of one Keeper hides no other"
            test_what_does_not_read_of_one_keeper_hides_no_other
        ; case "a record that does not read holds the place"
            test_a_record_that_does_not_read_holds_the_place
        ] )
    ; ( "GraphQL"
      , [ case "delegations join only their peer and operation" (test_turn_collaboration ~long:false)
        ; case "a pruned ledger cannot prove there was no dispatch" test_turn_collaboration_retention
        ; case "a long delegation and its returns outlive both timeline pages" (test_turn_collaboration ~long:true)
        ; case "a cable joins only its recipient's exact event" test_cable_event_turn
        ; case "sample queued, unrelated and receiving work without crossing recipients" test_cable_queue_sample
        ; case "intersect only this recipient's wait" test_cable_wait_overlap
        ; case "recognise delivery gaps and reversed clocks across pages" test_wait_coverage
        ; case "legacy receipts share the tool ledger's kind decoder" test_legacy_delegate_receipts
        ; case "a decision can wake a later turn" test_approval_continuations
        ; case "a waiting reply follows handed-over decisions" (test_approval_handoff `Handover)
        ; case "a failed request follows retained decisions"
            (test_approval_handoff (`Failure Keeper_chat_operation.Delivery_failed))
        ; case "a restart leaves retained decisions with the next turn"
            (test_approval_handoff (`Failure Keeper_chat_operation.Interrupted_by_restart))
        ; case "a cancelled request does not follow retained decisions"
            (test_approval_handoff (`Failure Keeper_chat_operation.Turn_cancelled))
        ; case "a request cancelled while queued keeps no follow-up"
            (test_approval_handoff `Queued_cancel)
        ; case "the page and the node answer one turn" test_the_page_and_the_node_answer_one_turn
        ; case "a worker answers the page" test_a_worker_answers_the_page
        ; case "a cursor goes on where the page stopped"
            test_a_cursor_goes_on_where_the_page_stopped
        ; case "the start of a page leads to the newer ones"
            test_the_start_of_a_page_leads_to_the_newer_ones
        ; case "a page that cannot be read as asked is refused"
            test_a_page_that_cannot_be_read_as_asked_is_refused
        ; case "a thing that is gone leaves the page whole"
            test_a_thing_that_is_gone_leaves_the_page_whole
        ; case "a reader sees only the Keepers it may read"
            test_a_reader_sees_only_the_keepers_it_may_read
        ; case "a schedule is titled for the Keeper it wakes now"
            test_a_schedule_is_titled_for_the_keeper_it_wakes_now
        ] )
    ]
;;
