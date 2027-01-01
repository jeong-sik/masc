(* The row each Keeper's Memory writer shows the operator, and the Librarian
   section of the full health answer (RFC librarian-call-only-proposes
   §12.1, §12.3): read from the writer this process runs, with closed
   tokens and numbers. *)

open Alcotest
module Health = Masc.Keeper_memory_writer_health
module Writers = Masc.Librarian_writers
module Writer = Masc.Librarian_writer
module Deps = Masc_test_deps

let cli_binding = Agent_core.Checkpoint_objects.digest_of_bytes "fixture client"

let keeper = "health-keeper"

let in_workspace case () =
  Eio_main.run (fun (_ : Eio_unix.Stdenv.base) ->
    Eio.Switch.run (fun sw ->
      let config = Masc.Workspace.default_config (Filename.temp_dir "writer-health" "") in
      case ~sw config))
;;

(* The same, with what the Librarian's own ask needs. *)
let in_workspace_with_ask case () =
  Eio_main.run (fun stdenv ->
    Eio.Switch.run (fun sw ->
      let config = Masc.Workspace.default_config (Filename.temp_dir "writer-health" "") in
      let env : Masc.Librarian_ask.env =
        { net = Eio.Stdenv.net stdenv
        ; clock = Eio.Stdenv.clock stdenv
        ; base_dir = config.base_path
        }
      in
      case ~sw ~env config))
;;

let member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some value -> value
     | None -> failf "no %s in the row" key)
  | json -> failf "not an object: %s" (Yojson.Safe.to_string json)
;;

let text key json =
  match member key json with
  | `String value -> value
  | other -> failf "%s is not a string: %s" key (Yojson.Safe.to_string other)
;;

let alarms row =
  match member "alarms" row with
  | `List alarms ->
    List.map
      (function
        | `String alarm -> alarm
        | other -> failf "an alarm is not a string: %s" (Yojson.Safe.to_string other))
      alarms
  | other -> failf "alarms is not a list: %s" (Yojson.Safe.to_string other)
;;

let string_list key row =
  match member key row with
  | `List xs ->
    List.map
      (function
        | `String s -> s
        | other -> failf "%s item is not a string: %s" key (Yojson.Safe.to_string other))
      xs
  | other -> failf "%s is not a list: %s" key (Yojson.Safe.to_string other)
;;

let writers config =
  match Masc.Keeper_memory_writers.find ~base_path:config.Masc.Workspace.base_path with
  | Some writers -> writers
  | None -> fail "the workspace has no Memory writers"
;;

(* A write waits for the writer's boot, and a store that did not open
   refuses it. *)
let refused_by_a_stopped_store config =
  match
    Writers.write (writers config) keeper ~by:Masc.Librarian_effects.Keeper ~trace:"turn"
      (Masc.Librarian_direct.Remember
         { claim = "the port is 8935"
         ; category = Masc.Keeper_memory_os_types.Constraint
         ; basis = Masc.Keeper_memory_os_types.Observed Masc.Keeper_memory_os_types.Transcript
         })
  with
  | Unavailable (Store_stopped (_ : Masc.Librarian_store.stop)) -> ()
  | Unavailable (Writers_closed | Keeper_retired) -> fail "the Keeper has no writer"
  | Written _ | Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _ | Recovery_required _ ->
    fail "the store opened"
;;

(* The Keeper's row as the section carries it. *)
let row_of config =
  match member "keepers" (Health.section_json ~config) with
  | `List entries ->
    (match
       List.find_opt (fun entry -> String.equal (text "keeper" entry) keeper) entries
     with
     | Some entry -> member "row" entry
     | None -> fail "the section has no row for the Keeper")
  | other -> failf "keepers is not a list: %s" (Yojson.Safe.to_string other)
;;

let writer_of (config : Masc.Workspace.config) name =
  let binding = Masc.Keeper_memory_writers.binding ~base_path:config.base_path in
  Health.keeper_writer ~config binding name
;;

(* Asked for alone, the Keeper's writer is the one the section lists. *)
let check_listed_as_asked label config =
  match Health.section ~visible:(Fun.const true) ~config with
  | Section_none_in_process -> fail "the process runs no Memory writers"
  | Section_running { keepers; _ } ->
    let row = List.assoc_opt keeper keepers in
    check bool "the section lists the Keeper" true (Option.is_some row);
    check bool label true (Health.keeper_writer_row (writer_of config keeper) = row)
;;

let test_a_process_without_writers () =
  let config = Masc.Workspace.default_config (Filename.temp_dir "writer-health" "") in
  check bool "a Keeper's writer says the process runs none" true
    (writer_of config keeper = Health.Keeper_writer_none_in_process);
  check string "the section says so" "none_in_process"
    (text "writers" (Health.section_json ~config));
  check string "no writer to grade" "idle" (text "status" (Health.section_json ~config));
  check bool "and it lists no Keeper" true
    (match Health.section_json ~config with
     | `Assoc fields -> not (List.mem_assoc "keepers" fields)
     | other -> failf "the section is not an object: %s" (Yojson.Safe.to_string other))
;;

(* A registered Keeper's writer is made by its first turn or the first
   pulse. Before that the section shows the Keeper as booting, and reading
   the section makes no writer. *)
let test_a_keeper_before_its_writer () =
  in_workspace (fun ~sw config ->
    Deps.ensure_memory_writer ~sw ~config keeper;
    let row = row_of config in
    check string "its state" "booting" (text "state" row);
    check (list string) "W1" [ "W1" ] (alarms row);
    check string "a warning" "warn" (text "level" row);
    check bool "the section counts it" true (member "warn" (Health.section_json ~config) = `Int 1);
    check bool "boot needs no operator" true
      (member "operator_action_required" (Health.section_json ~config) = `Bool false);
    check_listed_as_asked "the Keeper's writer is booting too" config;
    check bool "and a Keeper outside the registry has no writer" true
      (writer_of config "outside-the-registry" = Health.Keeper_writer_none);
    check int "and the table still holds no writer" 0 (List.length (Writers.held (writers config))))
    ()
;;

let turns_path config =
  Masc.Keeper_turn_log_store.path_for_keepers_dir
    ~keepers_dir:(Masc.Workspace.keepers_runtime_dir config)
    ~keeper_id:keeper
;;

let turn_log_start config =
  match Masc.Keeper_turn_log_store.read_start (turns_path config) with
  | Ok (Some start) -> start
  | Ok None -> fail "the turn log has no first line"
  | Error (_ : Masc.Keeper_turn_log_store.read_error) -> fail "the turn log was not read"
;;

let turn_log_id config = Masc.Keeper_turn_log.Log_id.to_string (turn_log_start config).id

(* A writer with no lane value and nothing unread is open and has no alarm. *)
let test_an_open_writer () =
  in_workspace (fun ~sw config ->
    let (_ : Writer.view) = Deps.booted_memory_writer_view ~sw ~config keeper in
    let row = row_of config in
    check string "its state" "idle" (text "state" row);
    check string "its level" "ok" (text "level" row);
    check (list string) "no alarm" [] (alarms row);
    check (list string) "idle writer has no recovery acts" [] (string_list "available_acts" row);
    check bool "idle writer has no pending molt" true (member "pending_molt" row = `Null);
    check (list string) "idle writer has no pending molt categories" []
      (string_list "pending_molt_categories" row);
    check bool "no lane value" true (member "lane" row = `Bool false);
    check bool "nothing unread" true (member "unread" row = `Bool false);
    check string "reading stands at the log's start" "started" (text "last_line" row);
    check string "of the turn log the Keeper has" (turn_log_id config) (text "turn_log" row);
    check bool "no ask has ended" true (member "last_read" row = `Null);
    check bool "Memory holds no fact" true (member "facts" (member "memory" row) = `Int 0);
    check_listed_as_asked "the Keeper's writer is the same open one" config;
    let section = Health.section_json ~config in
    check string "the section runs" "running" (text "writers" section);
    check bool "with none at error" true (member "error" section = `Int 0);
    check bool "and none at warn" true (member "warn" section = `Int 0);
    match member "keepers" section with
    | `List [ entry ] -> check string "one row, by Keeper" keeper (text "keeper" entry)
    | other -> failf "expected one row: %s" (Yojson.Safe.to_string other))
    ()
;;

(* A commit log whose last line does not decode stops the store at boot. The
   row says why in the words the Memory tools use, and names the snapshot
   file as it is on disk: here there is none. *)
let test_a_stopped_writer () =
  in_workspace (fun ~sw config ->
    Deps.ensure_memory_writer ~sw ~config keeper;
    let log_path =
      Masc.Librarian_log_store.path_for_keepers_dir
        ~keepers_dir:
          (Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
        ~keeper_id:keeper
    in
    Fs_compat.mkdir_p (Filename.dirname log_path);
    Out_channel.with_open_bin log_path (fun channel -> output_string channel "not json\n");
    refused_by_a_stopped_store config;
    let row = row_of config in
    check string "its state" "stopped" (text "state" row);
    check (list string) "E1" [ "E1" ] (alarms row);
    check string "an error" "error" (text "level" row);
    check string "why" "store_stopped_log_unreadable" (text "stop" row);
    check string "the snapshot file" "absent" (text "fault" (member "snapshot_file" row));
    let stopped_acts = string_list "available_acts" row in
    check bool "stopped writer offers adopt" true (List.mem "adopt" stopped_acts);
    check bool "stopped writer offers resume" true (List.mem "resume" stopped_acts);
    check_listed_as_asked "the Keeper's writer has the same stopped store" config;
    let section = Health.section_json ~config in
    check bool "the section counts it" true (member "error" section = `Int 1);
    check string "graded stop" "error" (text "status" section);
    check (list string) "the current stop identifies the writer" [keeper ^ ".E1.store_stopped_log_unreadable"]
      (string_list "operator_action_reasons" section);
    let path =
      Masc.Keeper_memory_os_current_layout.path_for_keepers_dir
        ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
        ~keeper_id:keeper
    in
    let observe bytes =
      Out_channel.with_open_bin path (fun oc -> output_string oc bytes);
      let row = Executor_pool_ref.with_worker_context (fun () -> row_of config) in
      check string "adoption names the current snapshot"
        (Agent_core.Checkpoint_objects.digest_of_bytes bytes :> string)
        (text "sha" (member "snapshot_file" row))
    in
    observe "first";
    observe "other")
    ()
;;

let slot_id = "claude_code.fast"

(* Health cases hold an ask or supply its result without running a client. *)
let cli_slot id : Masc.Librarian_memory_lane.slot_key =
  { id
  ; target = Cli { runtime_id = id; api_name = "claude-sonnet-5"; binding = cli_binding }
  ; window = 200_000
  }
;;

let declared : Masc.Librarian_machine.declared =
  { value =
      { question =
          { prompt = "memory prompt"
          ; answer_schemas = Masc.Librarian_answer.schemas
          ; max_output_tokens = 4096
          }
      ; slots = [ cli_slot slot_id ]
      ; unadmitted = []
      }
  ; resolved = { Runtime_exact_output_registry.slots = [] }
  }
;;

(* How long the case waits for the writer's ask to end, and how often it
   looks: the bounds the writer's ask cases use. *)
let wait_s = 30.0
let poll_s = 0.001

(* Waits until the writer's machine is what [reached] says. *)
let held_as ~clock writers ~what reached =
  let deadline = Eio.Time.now clock +. wait_s in
  let rec look () =
    match List.assoc_opt keeper (Writers.held writers) with
    | Some (Writer.Held machine) when reached machine -> ()
    | Some (Writer.Held (_ : Masc.Librarian_machine.t) | Writer.Held_booting | Writer.Held_retired)
    | None ->
      if Eio.Time.now clock > deadline then failf "the writer did not %s in %.0f s" what wait_s;
      Eio.Time.sleep clock poll_s;
      look ()
  in
  look ()
;;

let rested ~clock writers =
  held_as ~clock writers ~what:"rest" (fun (machine : Masc.Librarian_machine.t) ->
    match machine.state with
    | Resting (_ : Masc.Librarian_store.t) -> true
    | Idle _ | Asking _ | Refused_at_bottom _ | Stopped _ -> false)
;;

(* §12.4: a line that does not decode, with nothing to read before it, ends
   the Librarian's own ask as an input fault. The row names the fault in the
   commit log's words, with the line's offset the operator's [Skip_line]
   sends. *)
let test_a_writer_resting_on_an_input_fault () =
  in_workspace_with_ask (fun ~sw ~env config ->
    let (_ : Writers.t) =
      Masc.Keeper_memory_writers.start ~sw ~ask:(Masc.Librarian_ask.run env)
        ~ask_room:Deps.never_makes_room
        ~start_turn_log:(Masc.Keeper_turn_log_store_start.run config) ~config
    in
    let (_ : Writer.view) = Deps.booted_memory_writer_view ~sw ~config keeper in
    let offset = Int64.to_int (In_channel.with_open_bin (turns_path config) In_channel.length) in
    Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 (turns_path config) (fun channel ->
      output_string channel "not json\n");
    Writers.declaration_changed (writers config) (Some declared);
    rested ~clock:env.clock (writers config);
    let row = row_of config in
    check string "its state" "resting" (text "state" row);
    check (list string) "E3" [ "E3" ] (alarms row);
    check (list string) "unreadable input needs inspection" [keeper ^ ".E3.input_fault"]
      (string_list "operator_action_reasons" (Health.section_json ~config));
    let e3_acts = string_list "available_acts" row in
    check bool "input fault offers resume" true (List.mem "resume" e3_acts);
    check bool "input fault offers skip_line" true (List.mem "skip_line" e3_acts);
    let read = member "last_read" row in
    check string "the ask ended on an input fault" "input_fault" (text "ended" read);
    let fault = member "fault" read in
    check string "the line does not decode" "line_unreadable" (text "kind" fault);
    check bool "at the offset the operator sends" true (member "offset" fault = `Int offset);
    check_listed_as_asked "the Keeper's writer offers the same acts" config)
    ()
;;

(* One completed turn whose chat grew by a byte: a unit with an item, past
   where the writer has read. *)
let close_a_turn_with_an_item ?after_first config =
  let path = turns_path config in
  let start : Masc.Keeper_turn_log.mark = (turn_log_start config).mark in
  let absolute_turn, mark, closed_messages =
    match after_first with
    | None -> 1, start, start.closed_messages
    | Some (first : Deps.turn_log_closing) ->
        2, { start with closed_messages = first.closed_messages }, first.closed_messages + 1
  in
  let opened_at = Int64.to_int (In_channel.with_open_bin path In_channel.length) in
  match
    Masc.Keeper_turn_log_store.append ~path ~at_end:opened_at
      ( Masc.Keeper_turn_log.Opened
          { at = 2.0
          ; turn_ref = Ids.Turn_ref.make ~trace_id:mark.trace ~absolute_turn
          ; runtime = "fixture"
          ; task = Masc.Keeper_turn_log.No_task
          ; stimuli = []
          ; baseline = mark
          }
      , [ Masc.Keeper_turn_log.Closed
            { turn = opened_at
            ; at = 3.0
            ; outcome = Masc.Keeper_turn_log.Completed
            ; after = { mark with closed_messages; chat_bytes = mark.chat_bytes + 1 }
            ; unattributed = []
            ; own = []
            }
        ] )
  with
  | Ok (_ : Masc.Keeper_turn_log_store.appended) -> ()
  | Error (_ : Masc.Keeper_turn_log_store.append_error) -> fail "the turn was not appended"
;;

(* The same writer can have W2 and no pending work. A reader may see
   this distinction only for a Keeper they are allowed to read. *)
let dashboard_writers ~config ~reads_keeper =
  let query =
    "{ worldMemory { writers { warnCount keepers { keeper state level alarms backlog hasLane } } } }"
  in
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(Deps.operator_caller ()) ~reads_keeper
      ~allow_mutations:false ~query ()
  in
  let json = Yojson.Safe.from_string response.body in
  if response.status <> `OK || Yojson.Safe.Util.member "errors" json <> `Null
  then failf "writer query failed: %s" response.body;
  json |> member "data" |> member "worldMemory" |> member "writers"
;;

let only_row visible =
  match member "keepers" visible with
  | `List [ entry ] when String.equal keeper (text "keeper" entry) -> entry
  | _ -> fail "expected the Keeper's own writer"
;;

let writer_status config =
  only_row (dashboard_writers ~config ~reads_keeper:(String.equal keeper))
;;

let test_paused_reading () =
  let key = Env_config.KeeperMemoryOs.librarian_env_key in
  Deps.with_file_owned_values [ key, "false" ] @@ fun () ->
  in_workspace (fun ~sw config ->
    let (_ : Writer.view) = Deps.booted_memory_writer_view ~sw ~config keeper in
    close_a_turn_with_an_item config;
    let paused = row_of config in
    check bool "the unread turn stays visible" true (member "unread" paused = `Bool true);
    check (list string) "no model is expected" [] (alarms paused);
    check string "known work, paused" "PAUSED" (text "backlog" (writer_status config));
    Deps.with_saved_value key "true" (fun () ->
      check (list string) "a missing model still warns" [ "W1" ] (alarms (row_of config));
      let visible = writer_status config in
      check bool "the writer has no lane" true (member "hasLane" visible = `Bool false);
      check string "known work, no longer paused" "PENDING" (text "backlog" visible);
      check (list string) "missing lane" [ "W1" ] (alarms visible)))
    ()
;;

let test_paused_reading_with_a_broken_log () =
  Deps.with_file_owned_values [ Env_config.KeeperMemoryOs.librarian_env_key, "false" ] @@ fun () ->
  in_workspace (fun ~sw config ->
    let (_ : Writer.view) = Deps.booted_memory_writer_view ~sw ~config keeper in
    Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 (turns_path config) (fun channel ->
      output_string channel "not json\n");
    check (list string) "an unreadable log still warns" [ "W1" ] (alarms (row_of config));
    check string "no evidence that work is waiting" "CHECK_FAILED"
      (text "backlog" (writer_status config)))
    ()
;;

let test_pausing_keeps_the_last_read_and_reports_request_gaps () =
  let module Start = Masc.Keeper_request_start in
  Deps.with_file_owned_values [ Env_config.KeeperMemoryOs.librarian_env_key, "false" ] @@ fun () ->
  in_workspace (fun ~sw config ->
    let keepers_dir = Masc.Workspace.keepers_runtime_dir config in
    let trace_id = "trace-" ^ keeper in
    let first =
      match Deps.write_closed_turn_log ~keepers_dir ~keeper_name:keeper ~trace_id [ 1 ] with
      | [ first ] -> first
      | _ -> fail "expected one completed turn"
    in
    let summary = "The first turn asked for a draft." in
    Deps.commit_memory_read ~config ~keeper_name:keeper ~trace_id
      ~working_state:(Masc.Librarian_answer.Set summary) first;
    let view = Deps.booted_memory_writer_view ~sw ~config keeper in
    check (option string) "the existing summary remains available" (Some summary) view.working_state;
    (* A closed message count alone contributes no item for the writer. *)
    close_a_turn_with_an_item ~after_first:first config;
    Eio.Switch.on_release sw (fun () -> Start.forget ~config ~keeper_name:keeper);
    let observe message =
      Start.of_request ~config ~keeper_name:keeper ~trace_id
        ~sends_from:(Start.From_message { message; rows_before = None })
      |> Start.record ~config ~keeper_name:keeper;
      row_of config
    in
    let skipped = observe 2 in
    check string "the request skipped the second message" "behind"
      (text "kind" (member "request" skipped));
    check (list string) "only the request gap warns" [ "W2" ] (alarms skipped);
    let covered = observe 1 in
    check (list string) "covering the second message removes the gap" [] (alarms covered);
    List.iter (fun row ->
      check bool "the new chat item is still unread" true (member "unread" row = `Bool true);
      check int "neither request advances the reader" first.closed_messages
        (member "request" row |> member "read_end" |> Yojson.Safe.Util.to_int))
      [ skipped; covered ])
    ()
;;

let test_worker_reads_the_current_writer_and_request () =
  Deps.with_file_owned_values [ Env_config.KeeperMemoryOs.librarian_env_key, "true" ] @@ fun () ->
  let module Start = Masc.Keeper_request_start in
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let config = Masc.Workspace.default_config (Filename.temp_dir "health-worker" "") in
      let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
      let keepers_dir = Masc.Workspace.keepers_runtime_dir config in
      let trace_id = "trace-" ^ keeper in
      let unit =
        match Deps.write_closed_turn_log ~keepers_dir ~keeper_name:keeper ~trace_id [ 1 ] with
        | [ unit ] -> unit
        | _ -> fail "expected a single completed turn"
      in
      Deps.commit_memory_read ~config ~keeper_name:keeper ~trace_id ~working_state:Keep unit;
      let (_ : Writer.view) = Deps.booted_memory_writer_view ~sw ~config keeper in
      Eio.Switch.on_release sw (fun () -> Start.forget ~config ~keeper_name:keeper);
      let record message =
        Start.of_request ~config ~keeper_name:keeper ~trace_id
          ~sends_from:(Start.From_message { message; rows_before = None })
        |> Start.record ~config ~keeper_name:keeper
      in
      let refresh () = Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () -> row_of config) in
      record 2;
      let row = refresh () in
      check bool "the read end is current" true (member "unread" row = `Bool false);
      check bool "the request omits an unread message" true (List.mem "W2" (alarms row));
      let dashboard () = dashboard_writers ~config ~reads_keeper:(String.equal keeper) in
      let visible = dashboard () in
      let shown = only_row visible in
      check bool "one warning, even without pending work" true (member "warnCount" visible = `Int 1);
      check string "the writer is idle" "IDLE" (text "state" shown);
      check string "the row has the observed level" "WARN" (text "level" shown);
      check (list string) "same request warning as health" (alarms row) (alarms shown);
      check string "no backlog" "CAUGHT_UP" (text "backlog" shown);
      let hidden = dashboard_writers ~config ~reads_keeper:(Fun.const false) in
      check bool "no hidden rows" true (member "keepers" hidden = `List []);
      check bool "no hidden warnings" true (member "warnCount" hidden = `Int 0);
      record 1;
      close_a_turn_with_an_item ~after_first:unit config;
      let row = refresh () in
      check bool "a new item is unread" true (member "unread" row = `Bool true);
      check bool "the latest request covers the gap" false (List.mem "W2" (alarms row));
      check string "both views use the new request" "not_behind" (text "kind" (member "request" row));
      let shown = only_row (dashboard ()) in
      check string "new work arrived" "PENDING" (text "backlog" shown);
      check (list string) "no stale W2" (alarms row) (alarms shown);
      check bool "the same observation as on the calling fiber" true
        (Yojson.Safe.equal (row_of config) row);
      Unix.truncate (turns_path config) unit.line;
      let row = refresh () in
      check string "a lost unit cannot validate the request" "not_comparable"
        (text "kind" (member "request" row));
      check bool "a failed read remains unread" true (member "unread" row = `Bool true);
      check string "do not report a failed check as confirmed work" "CHECK_FAILED"
        (text "backlog" (writer_status config))))
;;

let question_id =
  match
    Masc.Librarian_question_id.of_halves ~front:(String.make 32 'c') ~back:(String.make 32 'd')
  with
  | Some id -> id
  | None -> fail "the test question halves are not 32 hexadecimal characters"
;;

(* Keep one real writer in Asking. A slot-only change should update
   its next declaration without replacing the outstanding ticket. *)
let test_pending_declaration () =
  in_workspace_with_ask (fun ~sw ~env config ->
    let entered, start = Eio.Promise.create () in
    let ask (input : Masc.Librarian_ask.input) =
      Eio.Promise.resolve start (List.length input.lane.slots);
      Eio.Fiber.await_cancel ()
    in
    let fleet =
      Masc.Keeper_memory_writers.start ~sw ~ask ~ask_room:Deps.never_makes_room
        ~start_turn_log:(Masc.Keeper_turn_log_store_start.run config) ~config
    in
    let (_ : Writer.view) = Deps.booted_memory_writer_view ~sw ~config keeper in
    close_a_turn_with_an_item config;
    Writers.declaration_changed fleet (Some declared);
    let initial =
      match Eio.Time.with_timeout env.clock wait_s (fun () -> Ok (Eio.Promise.await entered)) with
      | Ok count -> count
      | Error `Timeout -> fail "the writer did not ask"
    in
    let active () = member "asking" (row_of config) in
    let ticket = member "ask" (active ()) |> Yojson.Safe.Util.to_int in
    let observe lane ~same =
      Writers.declaration_changed fleet (Some lane);
      held_as ~clock:env.clock fleet ~what:"hold the new declaration" (fun machine ->
        Masc.Librarian_level.lane_value_held_now machine lane.value);
      let asking = active () in
      let count key = Yojson.Safe.Util.to_int (member key asking) in
      check int "same outstanding ask" ticket (count "ask");
      check int "candidates the ask received" initial (count "admitted_at_start");
      check int "candidates held now" (List.length lane.value.slots) (count "admitted_now");
      check bool "same declaration" same (member "about_lane_now" asking |> Yojson.Safe.Util.to_bool)
    in
    let other = cli_slot "claude_code.other" in
    let with_slots slots = { declared with value = { declared.value with slots } } in
    observe (with_slots [ other ]) ~same:false;
    observe (with_slots (other :: declared.value.slots)) ~same:false;
    observe declared ~same:true;
    Writers.declaration_changed fleet None;
    held_as ~clock:env.clock fleet ~what:"release the lane"
      (fun machine -> Option.is_none machine.lane);
    check bool "no current ask after withdrawal" true (member "asking" (row_of config) = `Null))
    ()
;;

(* An ask no model answers. Each slot returns the specified outcome on
   the first unread item, against the writer's actual snapshot. *)
let unanswered_with outcome config (input : Masc.Librarian_ask.input)
  : Masc.Librarian_read_result.t
  =
  let tail =
    match input.tail () with
    | Some tail -> tail
    | None -> fail "the writer that asked is not open"
  in
  let span =
    match
      Masc.Librarian_unread.read ~turns_path:(turns_path config) ~until:(First_with_items 1) tail
    with
    | Ok { spans; stop = (_ : Masc.Librarian_unread.stop); bytes = (_ : int) } ->
      (match List.rev spans with
       | last :: _ -> last
       | [] -> fail "nothing is unread")
    | Error (_ : Masc.Librarian_unread.read_error) -> fail "the turn log was not read"
  in
  No_answer
    { question =
        { id = question_id
        ; shown = Range { memory = []; shared = []; units = [ "u1", span.line ] }
        ; basis = Masc.Librarian_log.snapshot_after tail
        ; reach = Masc.Librarian_unread.reach ~passed:[] span Whole
        ; trace = span.through.trace
        ; missing = []
        ; offered = { units = 1; head_items = 1 }
        ; shown_memory = None
        ; personal_sources = []
        }
    ; slots = List.map (fun slot -> slot, outcome) input.lane.slots
    }
;;

let with_unanswered outcome observe =
  in_workspace_with_ask (fun ~sw ~env config ->
    let (_ : Writers.t) =
      Masc.Keeper_memory_writers.start ~sw ~ask:(unanswered_with outcome config)
        ~ask_room:Deps.never_makes_room
        ~start_turn_log:(Masc.Keeper_turn_log_store_start.run config) ~config
    in
    let (_ : Writer.view) = Deps.booted_memory_writer_view ~sw ~config keeper in
    close_a_turn_with_an_item config;
    Writers.declaration_changed (writers config) (Some declared);
    rested ~clock:env.clock (writers config);
    observe ~clock:env.clock config)
    ()
;;

let test_unusable_answer () =
  let check_rejected why expected =
    with_unanswered (Masc.Librarian_slot_outcome.Silent (Unusable why)) (fun ~clock:_ config ->
      let row = row_of config in
      check bool "the unaccepted item remains unread" true (member "unread" row = `Bool true);
      let last = member "last_read" row in
      check string "no answer" "lane" (text "ended" last);
      match member "slots" last with
      | `List [ slot ] ->
        check string "stable outcome" "unusable" (text "outcome" slot);
        check string "what the decoder rejected" expected (text "answer_rejection" slot);
        check bool "no decoder details outside the public fields" true
          (Yojson.Safe.equal slot
             (`Assoc [ "slot", `String slot_id; "outcome", `String "unusable"
                     ; "answer_rejection", `String expected ]))
      | _ -> fail "missing slot")
  in
  check_rejected Echo_mismatch "echo_mismatch";
  check_rejected (Schema_violation { path = []; reason = Unknown_token "private-value" })
    "schema_violation"
;;

(* §12.2 E4: every slot the lane declares refused one item, and not every one
   gave a size. The row names that end by its own word and says whether the
   lane value the refusals were read against is the one declared now, so a
   lane value that is gone shows on the row and E4 is off. *)
let test_a_writer_every_slot_refused () =
  with_unanswered (Masc.Librarian_slot_outcome.Refused Unsized) (fun ~clock config ->
    let wire ~about_lane_now : Yojson.Safe.t =
      `Assoc
        [ "ended", `String "refused_not_all_sized"
        ; "about_memory_now", `Bool true
        ; "about_lane_now", `Bool about_lane_now
        ; "slots", `List [ `Assoc [ "slot", `String slot_id; "outcome", `String "refused" ] ]
        ]
    in
    let row = row_of config in
    check string "its state" "resting" (text "state" row);
    check (list string) "E4, and W1 for what is still unread" [ "E4"; "W1" ] (alarms row);
    let section = Health.section_json ~config in
    check string "current refusal affects the grade" "degraded" (text "status" section);
    check bool "no manual action for the refusal alone" true
      (member "operator_action_required" section = `Bool false);
    let e4_acts = string_list "available_acts" row in
    check bool "E4 offers resume" true (List.mem "resume" e4_acts);
    check bool "E4 offers skip_item" true (List.mem "skip_item" e4_acts);
    check string "the refusal has its own end, about the lane value declared now"
      (Yojson.Safe.to_string (wire ~about_lane_now:true))
      (Yojson.Safe.to_string (member "last_read" row));
    check_listed_as_asked "the Keeper's writer offers the same acts" config;
    Writers.declaration_changed (writers config) None;
    held_as ~clock (writers config) ~what:"let the lane value go"
      (fun (machine : Masc.Librarian_machine.t) -> Option.is_none machine.lane);
    let row = row_of config in
    check (list string) "with the lane value gone E4 is off" [ "W1" ] (alarms row);
    check string "the prior refusal no longer grades the new lane" "ok"
      (text "status" (Health.section_json ~config));
    check string "and the refusal is about a lane value that is not declared now"
      (Yojson.Safe.to_string (wire ~about_lane_now:false))
      (Yojson.Safe.to_string (member "last_read" row)))
;;

let () =
  run "keeper_memory_writer_health"
    [ ( "row"
      , [ test_case "a process without writers" `Quick test_a_process_without_writers
        ; test_case "a registered Keeper before its writer" `Quick test_a_keeper_before_its_writer
        ; test_case "an open writer" `Quick test_an_open_writer
        ; test_case "paused reading keeps unread turns visible" `Quick test_paused_reading
        ; test_case "paused reading reports a broken log" `Quick test_paused_reading_with_a_broken_log
        ; test_case "a paused reader still reports gaps in the request" `Quick
            test_pausing_keeps_the_last_read_and_reports_request_gaps
        ; test_case "worker reads the current writer and request" `Quick
            test_worker_reads_the_current_writer_and_request
        ; test_case "a stopped writer" `Quick test_a_stopped_writer
        ; test_case "a writer resting on an input fault" `Quick test_a_writer_resting_on_an_input_fault
        ; test_case "a writer every slot refused without a size" `Quick
            test_a_writer_every_slot_refused
        ; test_case "a pending ask keeps its original candidates" `Quick test_pending_declaration
        ; test_case "an unusable answer discloses only the kind" `Quick test_unusable_answer
        ] )
    ]
;;
