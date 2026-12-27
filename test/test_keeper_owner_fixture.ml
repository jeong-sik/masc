open Alcotest
open Masc

module Reducer = Keeper_owner_reducer

module Chat_operation = Keeper_owner.Chat_operation

(* Prompts moved from code into config/prompts; load them so rendered rows show
   the intended text. Matches the other prompt-rendering tests. *)
let () =
  let prompt_dir =
    Filename.concat
      (match Sys.getenv_opt "DUNE_SOURCEROOT" with
       | Some root -> root
       | None -> Sys.getcwd ())
      "config/prompts"
  in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir

let json = testable Yojson.Safe.pretty_print Yojson.Safe.equal

let runtime_toml =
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

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "keeper_owner_runtime_" ".toml" in
  let channel = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr channel)
    (fun () -> output_string channel runtime_toml);
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error detail -> failf "Runtime.init_default failed: %s" detail
;;

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String name
        ; "trace_id", `String ("trace-" ^ name)
        ; "activation_mode", `String "manual"
        ])
  with
  | Ok meta -> meta
  | Error detail -> fail ("meta fixture failed: " ^ detail)
;;

let usage_delta ?(turns = 1) () : Reducer.usage_delta =
  { turns
  ; input_tokens = 2
  ; output_tokens = 3
  ; total_tokens = 5
  ; cost_usd = Result.get_ok (Keeper_cost_coverage.observe Keeper_cost_coverage.empty (Keeper_cost_coverage.Priced 0.25))
  ; last_turn_ts = 42.0
  ; last_input_tokens = 2
  ; last_output_tokens = 3
  ; last_total_tokens = 5
  ; last_usage_reported_at = Some 42.0
  ; last_latency_ms = 7
  }
;;

(* A turn commit that adds one usage delta and keeps every other runtime
   field. [meta] is the snapshot the owner holds, so the trace id matches and
   the identity check passes. *)
let usage_commit ?next_trace_id ?(usage = usage_delta ())
      ?(proactive_observation = Reducer.Unchanged) (meta : Keeper_meta_contract.keeper_meta)
  : Reducer.meta_command
  =
  Commit_turn_runtime
    { expected_trace_id = meta.runtime.trace_id
    ; usage
    ; counters = { proactive_count = 0; proactive_visible_count = 0 }
    ; next_keeper_id = meta.keeper_id
    ; next_trace_id = Option.value next_trace_id ~default:meta.runtime.trace_id
    ; proactive_observation
    ; usage_cursor = Unchanged
    ; last_usage_resolution = Unchanged
    ; message_scope_ack_id = Unchanged
    ; updated_at = meta.updated_at
    }
;;

let fixture_task_id =
  match Keeper_id.Task_id.of_string "task-owner-fixture" with
  | Ok task_id -> task_id
  | Error detail -> failwith detail
;;

(* A metadata mutation for the tests that only need some committed change. *)
let assign_task updated_at : Reducer.meta_command =
  Set_current_task { task_id = Some fixture_task_id; updated_at }
;;

let holds_fixture_task (meta : Keeper_meta_contract.keeper_meta) =
  Option.fold ~none:false ~some:(Keeper_id.Task_id.equal fixture_task_id) meta.current_task_id
;;

let owner_ok = function
  | Ok value -> value
  | Error error -> fail (Keeper_owner_error.error_to_string error)
;;

let noop_execution_settled ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution:_ =
  ()
;;

let noop_queued_operation_cancelled ~keeper_name:_ ~operations:_ = ()

let noop_interrupted_by_restart ~keeper_name:_ ~operations:_ = ()

let start_owner_with_executor_ready
      ?(now = fun () -> 42.0)
      ?(on_execution_settled = noop_execution_settled)
      ?(on_queued_operation_cancelled = noop_queued_operation_cancelled)
      ~operation_ready
      ~sw
      ~store
      ~operation_executor
      ~keeper_name
      ~initial_meta
      ()
  =
  let path = Filename.temp_file "keeper-owner-operations-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () ->
    if Sys.file_exists path then Unix.unlink path);
  Keeper_owner.start ~base_path:(Filename.dirname path)
    ~sw
    ~store
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
    ~now
    ~operation_runner:
      (Option.map
         (fun execute ->
            Keeper_operation_runner.{ ready = operation_ready; execute; on_execution_settled
                  ; on_queued_operation_cancelled
                  ; on_interrupted_by_restart = noop_interrupted_by_restart })
         operation_executor)
    ~keeper_name
    ~initial_meta
;;

let start_owner_with_executor
      ?on_execution_settled
      ~sw
      ~store
      ~operation_executor
      ~keeper_name
      ~initial_meta
      ()
  =
  start_owner_with_executor_ready
    ?on_execution_settled
    ~operation_ready:(fun ~keeper_name:_ -> true)
    ~sw
    ~store
    ~operation_executor
    ~keeper_name
    ~initial_meta
    ()
;;

let start_owner ~sw ~store ~keeper_name ~initial_meta =
  start_owner_with_executor
    ~sw
    ~store
    ~operation_executor:None
    ~keeper_name
    ~initial_meta
    ()
;;

let operation_id value =
  match Chat_operation.Operation_id.of_string value with
  | Ok operation_id -> operation_id
  | Error detail -> fail detail
;;

let operation_source = `Assoc [ "kind", `String "dashboard" ]

let operation_input text = `Assoc [ "message", `String text ]

let rec await_terminal owner operation_id remaining =
  if remaining = 0
  then fail "operation did not become terminal"
  else
    match owner_ok (Keeper_owner.exact_operation owner operation_id) with
    | Some operation when Chat_operation.is_terminal operation.state -> operation
    | Some _ | None ->
      Eio.Fiber.yield ();
      await_terminal owner operation_id (remaining - 1)
;;

(* An interrupt ends a turn that is waiting on an answer its own owner cannot
   give while the turn runs. [await_idle_after_shutdown] is such an answer: the
   owner parks its resolver until no child is active, and the child asking for
   it is that child. The ask used to run under [Eio.Cancel.protect], so failing
   the child switch left the child exactly where it was: the slot stayed taken,
   [turn_in_flight] stayed set, and the keeper answered every later request
   with "the previous turn has not settled". The budget below only decides how
   long a wedge takes to be reported; a turn that unwinds does so at once. *)
let turn_unwind_budget_s = 10.0

(* Fixture-only deadline, never runtime policy: a regression in admission
   shows as a red assertion instead of a fixture that never returns. Bounded by
   the clock rather than by a yield count, because the Owner's child start path
   crosses systhreads (store reads and writes) that a yield loop spins past;
   CI expired 1_000 yields before the second input had claimed. *)
let fixture_start_deadline_s = 5.0

let next_started ~clock stream =
  try Eio.Time.with_timeout_exn clock fixture_start_deadline_s (fun () -> Eio.Stream.take stream)
  with Eio.Time.Timeout -> fail "no queued input started within the fixture deadline"
;;

let observed_token owner =
  match Keeper_owner.turn_in_flight owner with
  | Some (turn : Keeper_turn_slot.turn_in_flight) -> turn.interrupt_token
  | None -> fail "no turn in flight to observe"
;;

let with_native_restart_store name f =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file ("keeper-owner-" ^ name ^ "-") ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) (fun () -> f path)
;;

let native_call ~name ~call_id (operation : Chat_operation.t) =
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string (name ^ "-trace") |> Result.get_ok)
    ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string (name ^ " seed")) |> Result.get_ok in
  let locator = Agent_core.Agent.execution_locator_of_yojson
    (`Assoc ["version", `Int 1; "run_id", `String ("execution-run-" ^ name)]) |> Result.get_ok in
  Keeper_native_call.create ~call_id ~runtime_id:"native.primary"
    ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
    ~seed_checkpoint:checkpoint ~locator |> Result.get_ok
;;

let change_native_call store (operation : Chat_operation.t) change =
  Keeper_chat_native_call.update_direct_native_call store ~now:12. ~operation_id:operation.operation_id
    ~execution_digest:operation.execution_digest change |> Result.get_ok
;;

(* Somebody stopped the call of the running operation, and the server ended
   before the request did. Such a request does not run again: the next start
   ends it. *)
let leave_a_stopped_call store (operation : Chat_operation.t) ~name ~call_id =
  let call = native_call ~name ~call_id operation in
  change_native_call store operation
    (Keeper_native_call.Bind {observed=Keeper_native_call.No_native_call; call});
  change_native_call store operation
    (Keeper_native_call.Terminal
       { call_id
       ; disposition =
           { Agent_core.Agent.outcome = Agent_core.Agent.Terminal_cancelled
           ; recovery = Agent_core.Agent.Retire
           }
       })
;;

(* A store file as a process that died inside a native call leaves it: one
   claimed operation holding an Active call. [requeued] also runs the restart
   settlement of an earlier start, which found no journal terminal and put the
   operation back in the queue with its call still Active. *)
let seed_active_native_call ~path ~name ~call_id ~requeued =
  let operation_id = operation_id ("kmsg-" ^ name) in
  let seed = Keeper_chat_operation_store.open_or_create ~path |> Result.get_ok in
  ignore (Keeper_chat_operation_queue.submit seed ~now:10. ~operation_id
    ~source:operation_source ~input:(operation_input "native input") |> Result.get_ok);
  let operation = Keeper_chat_operation_queue.claim_next seed ~now:11. |> Result.get_ok |> Option.get in
  let call = native_call ~name ~call_id operation in
  change_native_call seed operation
    (Keeper_native_call.Bind {observed=Keeper_native_call.No_native_call; call});
  if requeued then
    check int "the earlier restart interrupts nothing" 0
      (List.length (Keeper_chat_operation_settlement.settle_running_without_executor seed
         ~cause:Keeper_chat_operation_settlement.After_process_restart ~now:13. |> Result.get_ok));
  Keeper_chat_operation_store.close seed |> Result.get_ok;
  operation, call
;;

let start_restart_owner ~sw ~path ~name =
  Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
    ~now:(fun () -> 20.) ~operation_runner:None
    ~keeper_name:name ~initial_meta:(Some (make_meta name)) |> owner_ok
;;

let temp_dir () =
  let path = Filename.temp_file "keeper-owner-registry-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    let parent = Filename.dirname path in
    if not (String.equal parent path) then mkdir_p parent;
    Unix.mkdir path 0o755)
;;

let write_file path content =
  Out_channel.with_open_bin path (fun channel -> output_string channel content)
;;
