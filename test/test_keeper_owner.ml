open Alcotest
open Masc

module Reducer = Keeper_owner_reducer
module Owner = Keeper_owner
module Owner_registry = Keeper_owner_registry
module Chat_operation = Owner.Chat_operation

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
let usage_commit ?next_trace_id (meta : Keeper_meta_contract.keeper_meta)
  : Reducer.meta_command
  =
  Commit_turn_runtime
    { expected_trace_id = meta.runtime.trace_id
    ; usage = usage_delta ()
    ; counters = { proactive_count = 0; proactive_visible_count = 0 }
    ; next_keeper_id = meta.keeper_id
    ; next_trace_id = Option.value next_trace_id ~default:meta.runtime.trace_id
    ; proactive_observation = Unchanged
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

let reducer_ok = function
  | Ok transition -> transition.Reducer.state
  | Error error -> fail (Reducer.error_to_string error)
;;

let owner_ok = function
  | Ok value -> value
  | Error error -> fail (Owner.error_to_string error)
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
  Owner.start ~base_path:(Filename.dirname path)
    ~sw
    ~store
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
    ~now
    ~operation_runner:
      (Option.map
         (fun execute ->
            Owner.{ ready = operation_ready; execute; on_execution_settled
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

(* The Owner answers commands in mailbox order. A forked request reaches the
   mailbox before the forking fiber resumes, so once a read sent after it
   returns, the Owner holds the request behind the busy slot. *)
let await_request_kept owner =
  ignore (owner_ok (Owner.list_queued_operations owner ~after_sequence:None ~limit:1))
;;

let with_state_change_observer observer f =
  Owner.install_state_change_observer observer;
  Fun.protect
    ~finally:(fun () -> Owner.install_state_change_observer ignore)
    f
;;

let test_operation_payload_preserves_connector_route () =
  let continuation =
    match
      Keeper_continuation_channel.discord
        ~guild_id:(Some "guild-1")
        ~channel_id:"thread-7"
        ~parent_channel_id:(Some "channel-3")
        ~thread_id:(Some "thread-7")
        ~user_id:"user-9"
        ()
    with
    | Ok continuation -> continuation
    | Error detail -> fail detail
  in
  let surface =
    Surface_ref.Discord
      { guild_id = Some "guild-1"
      ; channel_id = "thread-7"
      ; channel_name = None
      ; parent_channel_id = Some "channel-3"
      ; thread_id = Some "thread-7"
      }
  in
  let encoded =
    match
      Keeper_chat_operation_payload.source_to_json
        ~submitted_by:"gate:discord:guild-1:user-9"
        ~thread_id:"keeper:route"
        ~continuation_channel:continuation
        ~surface
        ~channel:"discord"
        ~channel_user_id:"user-9"
        ~channel_user_name:"User"
        ~channel_workspace_id:"guild-1"
        ~conversation_id:(Some "discord:guild-1:channel:thread-7")
        ~external_message_id:(Some "message-1")
        ~workspace_id:(Some "guild-1")
        ~extra_mentions:[]
        ~sender_keeper:None
        ~user_row_origin:Keeper_chat_store.Needs_append
    with
    | Ok encoded -> encoded
    | Error detail -> fail detail
  in
  let decoded =
    match Keeper_chat_operation_payload.source_of_json encoded with
    | Ok decoded -> decoded
    | Error detail -> fail detail
  in
  check bool "surface round-trips exactly" true (Surface_ref.equal surface decoded.surface);
  check string "speaker round-trips" "user-9" decoded.channel_user_id;
  let mismatched =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (("channel_workspace_id", `String "wrong-guild")
         :: List.remove_assoc "channel_workspace_id" fields)
    | _ -> fail "source encoder returned a non-object"
  in
  check bool
    "mismatched route is rejected"
    true
    (Result.is_error (Keeper_chat_operation_payload.source_of_json mismatched));
  let unknown =
    match encoded with
    | `Assoc fields -> `Assoc (("obsolete_identity", `String "old-id") :: fields)
    | _ -> fail "source encoder returned a non-object"
  in
  check bool
    "unknown field is rejected"
    true
    (Result.is_error (Keeper_chat_operation_payload.source_of_json unknown));
  (* One source names one speaker: a connector person and a sender Keeper
     cannot both be on it. *)
  let keeper_id =
    match Keeper_identity.Keeper_id.of_string "masc-the-leader" with
    | Some keeper_id -> keeper_id
    | None -> fail "keeper id fixture"
  in
  check bool
    "a sender Keeper beside an external speaker is refused on write"
    true
    (Result.is_error
       (Keeper_chat_operation_payload.source_to_json
          ~submitted_by:"gate:discord:guild-1:user-9"
          ~thread_id:"keeper:route"
          ~continuation_channel:continuation
          ~surface
          ~channel:"discord"
          ~channel_user_id:"user-9"
          ~channel_user_name:"User"
          ~channel_workspace_id:"guild-1"
          ~conversation_id:(Some "discord:guild-1:channel:thread-7")
          ~external_message_id:(Some "message-1")
          ~workspace_id:(Some "guild-1")
          ~extra_mentions:[]
          ~sender_keeper:(Some keeper_id)
          ~user_row_origin:Keeper_chat_store.Needs_append));
  let claimed_keeper =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (("sender_keeper", `String "masc-the-leader")
         :: List.remove_assoc "sender_keeper" fields)
    | _ -> fail "source encoder returned a non-object"
  in
  check bool
    "a sender Keeper beside an external speaker is refused on read"
    true
    (Result.is_error (Keeper_chat_operation_payload.source_of_json claimed_keeper));
  let without_sender_field =
    match encoded with
    | `Assoc fields -> `Assoc (List.remove_assoc "sender_keeper" fields)
    | _ -> fail "source encoder returned a non-object"
  in
  check bool
    "a source without the sender_keeper field is refused"
    true
    (Result.is_error (Keeper_chat_operation_payload.source_of_json without_sender_field))
;;

let rec await_terminal owner operation_id remaining =
  if remaining = 0
  then fail "operation did not become terminal"
  else
    match owner_ok (Owner.exact_operation owner operation_id) with
    | Some operation when Chat_operation.is_terminal operation.state -> operation
    | Some _ | None ->
      Eio.Fiber.yield ();
      await_terminal owner operation_id (remaining - 1)
;;

let test_pure_reducer_adds_deltas_and_preserves_pause () =
  let initial = make_meta "pure" in
  let state =
    ref
      (match Reducer.create ~keeper_name:"pure" (Some initial) with
       | Ok state -> state
       | Error error -> fail (Reducer.error_to_string error))
  in
  for index = 1 to 1_000 do
    state := reducer_ok (Reducer.apply_meta !state (usage_commit initial));
    if index = 500
    then
      state :=
        reducer_ok
          (Reducer.apply_meta
             !state
             (Pause
                { reason =
                    Keeper_latched_reason.Operator_paused
                      { operator_actor = Keeper_latched_reason.Directive }
                ; updated_at = "paused-at-500"
                }))
  done;
  let projection = Reducer.projection !state in
  let meta = Option.get projection.meta in
  check int "all turn deltas retained" 1_000 meta.runtime.usage.total_turns;
  check int "all input deltas retained" 2_000 meta.runtime.usage.total_input_tokens;
  check int "all output deltas retained" 3_000 meta.runtime.usage.total_output_tokens;
  check int "all total deltas retained" 5_000 meta.runtime.usage.total_tokens;
  check (float 0.000_001) "all cost deltas retained" 250.0 meta.runtime.usage.total_cost_usd.known_cost_usd;
  check bool "pause bit retained" true meta.paused;
  check bool "pause latch retained" true (Option.is_some meta.latched_reason)
;;

(* #52839: a turn number is spent when it is handed out. Usage commits
   count completed turns and never move the number, so a turn that ends
   before its commit cannot give its number to the next turn. *)
let test_turn_numbers_are_spent_at_allocation () =
  let initial = make_meta "alloc" in
  let state =
    ref
      (match Reducer.create ~keeper_name:"alloc" (Some initial) with
       | Ok state -> state
       | Error error -> fail (Reducer.error_to_string error))
  in
  let allocate () =
    state := reducer_ok (Reducer.apply_meta !state (Allocate_turn { updated_at = "alloc" }));
    (Option.get (Reducer.projection !state).meta).runtime.last_turn_id
  in
  let first = allocate () in
  (* The first turn never commits; the next allocation must still move on. *)
  let second = allocate () in
  check int "the first number" 1 first;
  check int "an uncommitted turn still spends its number" 2 second;
  state := reducer_ok (Reducer.apply_meta !state (usage_commit initial));
  let meta = Option.get (Reducer.projection !state).meta in
  check int "a usage commit counts one completed turn" 1 meta.runtime.usage.total_turns;
  check int "a usage commit leaves the number where it was" 2 meta.runtime.last_turn_id;
  check int "the next number follows the last handed out" 3 (allocate ());
  match
    Reducer.apply_meta
      (match Reducer.create ~keeper_name:"absent" None with
       | Ok state -> state
       | Error error -> fail (Reducer.error_to_string error))
      (Allocate_turn { updated_at = "alloc" })
  with
  | Error Reducer.Meta_missing -> ()
  | Error error -> fail ("wrong refusal: " ^ Reducer.error_to_string error)
  | Ok _ -> fail "a keeper without metadata handed out a turn number"
;;

(* A microvm keeper's guest size travels with the rest of the profile, so an
   update that raises it reaches the owner's projection rather than being
   dropped where the reducer rebuilds the meta. *)
let profile_update_memory =
  match Keeper_microvm_guest_size.memory_of_string "8g" with
  | Ok memory -> Some memory
  | Error detail -> failwith detail
;;

let profile_update_cpus =
  match Keeper_microvm_guest_size.cpus_of_int 6 with
  | Ok cpus -> Some cpus
  | Error detail -> failwith detail
;;

let test_profile_update_preserves_owner_runtime_state () =
  let original = make_meta "profile" in
  let state =
    match Reducer.create ~keeper_name:original.name (Some original) with
    | Ok state -> reducer_ok (Reducer.apply_meta state (usage_commit original))
    | Error error -> fail (Reducer.error_to_string error)
  in
  let current = Option.get (Reducer.projection state).meta in
  let update : Reducer.profile_update =
    { instructions = "updated instructions"
    ; sandbox_profile = Keeper_types_profile_sandbox.Micro_vm
    ; sandbox_image = current.sandbox_image
    ; microvm_backend = Some Keeper_microvm_backend.Nerdctl_kata
    ; microvm_memory = profile_update_memory
    ; microvm_cpus = profile_update_cpus
    ; network_mode = current.network_mode
    ; mention_targets = [ "profile-target" ]
    ; board_interests = [ "MASC runtime" ]
    ; activation_mode = Masc.Keeper_activation_mode.Autonomous
    ; max_context_override = Some 32_000
    ; telemetry_feedback_enabled = Some true
    ; telemetry_feedback_window_hours = Some 24
    ; always_allow = Some false
    ; voice_always_allow = Some false
    ; masc_tools_enabled = Some false
    ; updated_at = "profile-updated"
    }
  in
  let state = reducer_ok (Reducer.apply_meta state (Update_profile update)) in
  let committed = Option.get (Reducer.projection state).meta in
  check string "profile instructions updated" update.instructions committed.instructions;
  check bool "profile backend reaches owner projection" true
    (committed.microvm_backend = Some Keeper_microvm_backend.Nerdctl_kata);
  check (option int) "profile guest memory reaches owner projection" (Some 8192)
    (Option.map Keeper_microvm_guest_size.memory_mib committed.microvm_memory);
  check (option int) "profile guest cpus reach owner projection" (Some 6)
    (Option.map Keeper_microvm_guest_size.cpus_count committed.microvm_cpus);
  check int
    "profile update preserves additive turns"
    current.runtime.usage.total_turns
    committed.runtime.usage.total_turns;
  check bool "profile update changes autoboot" true (Masc.Keeper_activation_mode.restore_owner committed.activation_mode);
  check (list string) "profile Board interests reach owner projection"
    update.board_interests committed.board_interests;
  check bool "profile update changes voice_always_allow" true (committed.voice_always_allow = Some false)
;;

let test_actor_concurrent_commands_are_exact () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let initial = make_meta "concurrent" in
  let owner =
    owner_ok
      (start_owner
      ~sw
      ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~keeper_name:"concurrent"
      ~initial_meta:(Some initial))
  in
  let commands =
    List.init 1_000 (fun _ () ->
      ignore (owner_ok (Owner.apply_meta owner (usage_commit initial))))
  in
  let pause () =
    ignore
      (owner_ok
         (Owner.apply_meta
            owner
            (Pause
               { reason =
                   Keeper_latched_reason.Operator_paused
                     { operator_actor = Keeper_latched_reason.Keeper_down }
               ; updated_at = "concurrent-pause"
               })))
  in
  Eio.Fiber.all (pause :: commands);
  let projection = owner_ok (Owner.exact_projection owner) in
  let meta = Option.get projection.meta in
  check int "concurrent deltas are exact" 1_000 meta.runtime.usage.total_turns;
  check bool "concurrent pause is preserved" true meta.paused
;;

let test_mailbox_backpressures_without_drop () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let replace_entered, resolve_replace_entered = Eio.Promise.create () in
  let release_replace, resolve_release_replace = Eio.Promise.create () in
  let first_replace = Atomic.make true in
  let store =
    { Owner.replace =
        (fun _ ->
           if Atomic.compare_and_set first_replace true false
           then (
             Eio.Promise.resolve resolve_replace_entered ();
             Eio.Promise.await release_replace);
           Ok ())
    ; remove = (fun _ -> Ok ())
    }
  in
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store
         ~keeper_name:"mailbox"
         ~initial_meta:(Some (make_meta "mailbox")))
  in
  let completed = Atomic.make 0 in
  let all_completed, resolve_all_completed = Eio.Promise.create () in
  let mark_completed () =
    if Atomic.fetch_and_add completed 1 = 129
    then Eio.Promise.resolve resolve_all_completed ()
  in
  let submit index () =
    ignore
      (owner_ok
         (Owner.apply_meta
            owner
            (Set_current_task
               { task_id = (if index mod 2 = 0 then Some fixture_task_id else None)
               ; updated_at = string_of_int index
               })));
    mark_completed ()
  in
  Eio.Fiber.fork ~sw (submit 0);
  Eio.Promise.await replace_entered;
  for index = 1 to 129 do
    Eio.Fiber.fork ~sw (submit index)
  done;
  for _ = 1 to 10 do
    Eio.Fiber.yield ()
  done;
  check int
    "bounded mailbox reaches its exact capacity"
    Owner.mailbox_capacity
    (Owner.For_testing.mailbox_depth owner);
  check int "no blocked command was dropped" 0 (Atomic.get completed);
  Eio.Promise.resolve resolve_release_replace ();
  Eio.Promise.await all_completed;
  check int "all producers completed after capacity released" 130 (Atomic.get completed);
  check int "mailbox drained" 0 (Owner.For_testing.mailbox_depth owner)
;;

(* A caller cancelled after it handed a command over stays until the owner has
   answered, when the owner answers that command in the step that takes it.
   [Keeper_owner_registry.apply_meta] holds the keeper's lifecycle key lock and
   reservation across this call; a caller that left early would release them
   while its write was still in the store, and the write would land under the
   next holder. The case cancels the caller while the owner is inside that
   write. With only the answer wait protected, the handover's own return let
   the caller leave here on every 0.35.18 release build. *)
let test_a_cancelled_caller_stays_until_its_command_is_answered () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let replace_entered, resolve_replace_entered = Eio.Promise.create () in
  let release_replace, resolve_release_replace = Eio.Promise.create () in
  let cancel_context, resolve_cancel_context = Eio.Promise.create () in
  let caller_done, resolve_caller_done = Eio.Promise.create () in
  let caller_unwound = Atomic.make false in
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:
           { replace =
               (fun _ ->
                  Eio.Promise.resolve resolve_replace_entered ();
                  Eio.Promise.await release_replace;
                  Ok ())
           ; remove = (fun _ -> Ok ())
           }
         ~keeper_name:"cancel-after-enqueue"
         ~initial_meta:(Some (make_meta "cancel-after-enqueue")))
  in
  Eio.Fiber.fork ~sw (fun () ->
    (try
       Eio.Cancel.sub (fun context ->
         Eio.Promise.resolve resolve_cancel_context context;
         ignore
           (Owner.apply_meta owner (assign_task "committed")))
     with
     | Eio.Cancel.Cancelled _ -> Atomic.set caller_unwound true);
    Eio.Promise.resolve resolve_caller_done ());
  let context = Eio.Promise.await cancel_context in
  (* The owner has taken the command off the mailbox and is inside the store
     write. *)
  Eio.Promise.await replace_entered;
  Eio.Cancel.cancel context (Failure "cancel while the owner writes");
  (* A caller that can leave does so within a few scheduler passes; the
     release builds saw it inside ten. *)
  for _ = 1 to 100 do
    Eio.Fiber.yield ()
  done;
  check
    bool
    "the cancelled caller is still waiting while the owner writes"
    false
    (Atomic.get caller_unwound);
  Eio.Promise.resolve resolve_release_replace ();
  Eio.Promise.await caller_done;
  check
    bool
    "the caller returned with the answer, not with its cancellation"
    false
    (Atomic.get caller_unwound);
  (* [apply_transition] publishes the projection before the owner answers, so
     reading it here says the write landed before the caller returned. *)
  check
    bool
    "the command committed before its caller returned"
    true
    (holds_fixture_task (Option.get (Owner.projection owner).meta))
;;

let test_store_failure_fences_mutations () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
      ~sw
      ~store:
        { replace = (fun _ -> Error "disk unavailable")
        ; remove = (fun _ -> Error "disk unavailable")
        }
      ~keeper_name:"store-failure"
      ~initial_meta:(Some (make_meta "store-failure")))
  in
  (match
     Owner.apply_meta
       owner
       (assign_task "must-not-publish")
   with
   | Error (Owner.Store_unavailable "disk unavailable") -> ()
   | Error error -> fail ("wrong store error: " ^ Owner.error_to_string error)
   | Ok _ -> fail "store failure was reported as success");
  check bool
    "failed persistence leaves projection unchanged"
    false
    (holds_fixture_task (Option.get (Owner.projection owner).meta));
  (match
     Owner.apply_meta
       owner
       (assign_task "must-remain-fenced")
   with
   | Error (Owner.Store_fenced "disk unavailable") -> ()
   | Error error -> fail ("wrong fenced store error: " ^ Owner.error_to_string error)
   | Ok _ -> fail "store-fenced owner accepted another mutation");
  (* The metadata persistence fault is its own slot now (#36203). A drain wake
     touches only the operation store, which is healthy here, so it returns Ok;
     the metadata fault does not clear on operation-store activity, proven by
     the next meta commit still being refused. *)
  (match Owner.wake_operation_drain owner with
   | Ok () -> ()
   | Error error ->
     fail ("operation drain was blocked by a metadata persistence fault: " ^ Owner.error_to_string error));
  (match
     Owner.apply_meta
       owner
       (assign_task "still-fenced-after-drain")
   with
   | Error (Owner.Store_fenced "disk unavailable") -> ()
   | Error error -> fail ("metadata fault was not preserved: " ^ Owner.error_to_string error)
   | Ok _ -> fail "operation drain cleared the metadata persistence fault");
  match Owner.exact_projection owner with
  | Ok projection ->
    check bool
      "store fence keeps exact projection readable"
      false
      (holds_fixture_task (Option.get projection.meta))
  | Error error -> fail ("store fence blocked exact projection: " ^ Owner.error_to_string error)
;;

let test_visible_post_publish_failure_is_not_durable_success () =
  let write_error : Keeper_fs.durable_write_error =
    { renamed = true
    ; stage = Parent_directory_fsync_after_rename
    ; failure = Operation_failed "injected parent directory fsync failure"
    }
  in
  (match
     Keeper_meta_store.For_testing.settle_durable_replace
       "/owned/keeper.json"
       (Error write_error)
   with
   | Error _ -> ()
   | Ok () -> fail "visible rename was mistaken for a durable metadata commit");
  let remove_error : Keeper_fs.durable_remove_error =
    { removed = true
    ; failure = Parent_directory_fsync, "injected parent directory fsync failure"
    }
  in
  match
    Keeper_meta_store.For_testing.settle_durable_remove
      "/owned/keeper.json"
      (Error remove_error)
  with
  | Error _ -> ()
  | Ok () -> fail "visible unlink was mistaken for a durable metadata removal"
;;

let test_identity_and_delete_guards () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let store = { Owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
  let empty =
    owner_ok (start_owner ~sw ~store ~keeper_name:"empty" ~initial_meta:None)
  in
  (match Owner.apply_meta empty (Create (make_meta "other")) with
   | Error (Owner.Reducer_rejected (Reducer.Keeper_identity_mismatch _)) -> ()
  | Error error -> fail ("wrong identity error: " ^ Owner.error_to_string error)
  | Ok _ -> fail "owner accepted metadata for another Keeper");
  ignore (owner_ok (Owner.apply_meta empty (Create (make_meta "empty"))));
  let stale_digest =
    Keeper_meta_json.Snapshot_digest.of_meta (Option.get (Owner.projection empty).meta)
  in
  ignore
    (owner_ok
       (Owner.apply_meta
          empty
          (assign_task "changed-before-delete")));
  (match Owner.apply_meta empty (Delete_if_snapshot stale_digest) with
   | Error (Owner.Reducer_rejected Reducer.Snapshot_changed) -> ()
   | Error error -> fail ("wrong stale delete error: " ^ Owner.error_to_string error)
   | Ok _ -> fail "stale snapshot authority deleted newer metadata");
  let expected_digest =
    Keeper_meta_json.Snapshot_digest.of_meta (Option.get (Owner.projection empty).meta)
  in
  ignore (owner_ok (Owner.apply_meta empty (Delete_if_snapshot expected_digest)));
  check bool "delete clears metadata" true (Option.is_none (Owner.projection empty).meta)
;;

(* A Keeper's memory health row measures the Librarian gap on the
   meta's trace and has none to measure without a meta. The Owner tells the
   row's readers when the meta is created, removed or moves to a new trace,
   and not for a change that keeps the trace. *)
let test_memory_health_hears_a_new_trace_or_meta () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let base_path = Unix.realpath (Filename.temp_dir "keeper-owner-memory-health-" "") in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  let runtime_keepers_dir = Common.keepers_runtime_dir_of_base ~base_path in
  Fs_compat.mkdir_p runtime_keepers_dir;
  let told = ref [] in
  Eio.Switch.on_release sw
    (Keeper_memory_health_input.subscribe
       (fun { Keeper_memory_health_input.keepers_dir; keeper_id } ->
          told := (keepers_dir, keeper_id) :: !told));
  let take () =
    let seen = List.rev !told in
    told := [];
    seen
  in
  let told_as = check (list (pair string string)) in
  let path = Filename.concat base_path "operations.sqlite3" in
  let owner =
    owner_ok
      (Owner.start ~base_path ~sw
         ~store:{ Owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_store_path:path ~session_root:(Filename.concat base_path "traces")
         ~now:(fun () -> 42.0) ~operation_runner:None
         ~keeper_name:"heard" ~initial_meta:None)
  in
  let current () = Option.get (Owner.projection owner).meta in
  ignore (owner_ok (Owner.apply_meta owner (Create (make_meta "heard"))));
  told_as "a created meta" [ runtime_keepers_dir, "heard" ] (take ());
  ignore (owner_ok (Owner.apply_meta owner (assign_task "same-trace")));
  ignore (owner_ok (Owner.apply_meta owner (usage_commit (current ()))));
  told_as "changes that keep the trace say nothing" [] (take ());
  let next_trace_id =
    match Keeper_id.Trace_id.of_string "trace-heard-next" with
    | Ok trace_id -> trace_id
    | Error detail -> fail detail
  in
  ignore (owner_ok (Owner.apply_meta owner (usage_commit ~next_trace_id (current ()))));
  told_as "a new trace" [ runtime_keepers_dir, "heard" ] (take ());
  ignore
    (owner_ok
       (Owner.apply_meta owner
          (Delete_if_snapshot (Keeper_meta_json.Snapshot_digest.of_meta (current ())))));
  told_as "a removed meta" [ runtime_keepers_dir, "heard" ] (take ())
;;

(* A full mailbox takes the command in the same scheduler pass the owner
   closes. The close's wake is queued ahead of the add's on purpose -- resolve
   [closed], then take from the mailbox, which hands the blocked add its slot
   -- so a race that kept whichever wake came first would report [`Closed]
   for a command the mailbox already holds. *)
let test_a_command_the_mailbox_took_as_the_owner_closed_is_enqueued () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let mailbox = Eio.Stream.create 1 in
  Eio.Stream.add mailbox "already queued";
  let closed, close = Eio.Promise.create () in
  let outcome =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Owner.For_testing.enqueue_unless_closed mailbox "handed over" ~closed)
  in
  Eio.Promise.resolve close ();
  check string "the command queued first leaves first" "already queued" (Eio.Stream.take mailbox);
  (match Eio.Promise.await_exn outcome with
   | `Enqueued -> ()
   | `Closed -> fail "a command the mailbox took as the owner closed was reported as refused");
  check string "the mailbox holds the command it took" "handed over" (Eio.Stream.take mailbox)
;;

(* The ordinary close: the mailbox stays full, and the close ends the wait. *)
let test_a_command_the_full_mailbox_never_took_is_closed () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let mailbox = Eio.Stream.create 1 in
  Eio.Stream.add mailbox "already queued";
  let closed, close = Eio.Promise.create () in
  let outcome =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Owner.For_testing.enqueue_unless_closed mailbox "never taken" ~closed)
  in
  Eio.Promise.resolve close ();
  (match Eio.Promise.await_exn outcome with
   | `Closed -> ()
   | `Enqueued -> fail "a command the full mailbox never took was reported as enqueued");
  check int "only the command queued first is in the mailbox" 1 (Eio.Stream.length mailbox)
;;

let test_shutdown_releases_full_mailbox_requests () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun test_sw ->
  let owner_ready, resolve_owner_ready = Eio.Promise.create () in
  let close_owner_scope, resolve_close_owner_scope = Eio.Promise.create () in
  let owner_scope_done, resolve_owner_scope_done = Eio.Promise.create () in
  let replace_entered, resolve_replace_entered = Eio.Promise.create () in
  let never_release, _resolve_never_release = Eio.Promise.create () in
  Eio.Fiber.fork ~sw:test_sw (fun () ->
    Eio.Switch.run (fun owner_sw ->
      let owner =
        owner_ok
          (start_owner
             ~sw:owner_sw
             ~store:
               { replace =
                   (fun _ ->
                      Eio.Promise.resolve resolve_replace_entered ();
                      Eio.Promise.await never_release;
                      Ok ())
               ; remove = (fun _ -> Ok ())
               }
             ~keeper_name:"shutdown-race"
             ~initial_meta:(Some (make_meta "shutdown-race")))
      in
      Eio.Promise.resolve resolve_owner_ready owner;
      Eio.Promise.await close_owner_scope);
    Eio.Promise.resolve resolve_owner_scope_done ());
  let owner = Eio.Promise.await owner_ready in
  let results = Eio.Stream.create max_int in
  let submit index () =
    let result =
      Owner.apply_meta
        owner
        (assign_task (string_of_int index))
    in
    Eio.Stream.add results result
  in
  Eio.Fiber.fork ~sw:test_sw (submit 0);
  Eio.Promise.await replace_entered;
  for index = 1 to 129 do
    Eio.Fiber.fork ~sw:test_sw (submit index)
  done;
  for _ = 1 to 10 do
    Eio.Fiber.yield ()
  done;
  check int
    "mailbox is full before shutdown"
    Owner.mailbox_capacity
    (Owner.For_testing.mailbox_depth owner);
  Eio.Promise.resolve resolve_close_owner_scope ();
  for _ = 1 to 130 do
    match Eio.Stream.take results with
    | Error Owner.Owner_closed -> ()
    | Error error -> fail ("wrong shutdown error: " ^ Owner.error_to_string error)
    | Ok _ -> fail "shutdown race reported an uncommitted command as successful"
  done;
  Eio.Promise.await owner_scope_done
;;

let test_stopping_rejects_new_commands () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
      ~sw
      ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~keeper_name:"stopping"
      ~initial_meta:(Some (make_meta "stopping")))
  in
  ignore (owner_ok (Owner.begin_stopping owner));
  (match
     Owner.apply_meta
       owner
       (assign_task "rejected")
   with
   | Error (Owner.Reducer_rejected Reducer.Owner_stopping) -> ()
   | Error error -> fail ("wrong stopping error: " ^ Owner.error_to_string error)
   | Ok _ -> fail "stopping owner accepted metadata mutation");
  match
    Owner.submit_operation
      owner
      ~operation_id:(operation_id "kmsg-stopping")
      ~source:operation_source
      ~input:(operation_input "rejected")
  with
  | Error Owner.Owner_stopping -> ()
  | Error error -> fail ("wrong operation stopping error: " ^ Owner.error_to_string error)
  | Ok _ -> fail "stopping owner accepted a chat operation"
;;

let test_stopping_cancels_and_joins_active_child () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let child_started, resolve_child_started = Eio.Promise.create () in
  let child_released, resolve_child_released = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let settled = ref None in
  let original_turn = Ids.Turn_ref.make ~trace_id:"stopping-active-original" ~absolute_turn:1 in
  let record_settled ~keeper_name ~claimed_operation_id ~operations:_ ~execution =
    settled := Some (keeper_name, claimed_operation_id, execution)
  in
  let operation_executor ~sw:child_sw ~keeper_name:_ ~claim =
    match claim () with
    | Error error -> fail (Owner.error_to_string error)
    | Ok None -> fail "active-child test did not claim its operation"
    | Ok (Some _) ->
      Keeper_turn_preview_owner.note_turn_ref original_turn;
      Eio.Switch.on_release child_sw (fun () ->
        Eio.Promise.resolve resolve_child_released ());
      Eio.Promise.resolve resolve_child_started ();
      Eio.Promise.await never;
      fail "stopped child resumed after its cancellation point"
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~on_execution_settled:record_settled
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"stopping-active-child"
         ~initial_meta:(Some (make_meta "stopping-active-child"))
         ())
  in
  let operation_id = operation_id "kmsg-stopping-active-child" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "cancel me")));
  Eio.Promise.await child_started;
  ignore (owner_ok (Owner.begin_stopping owner));
  Eio.Promise.await child_released;
  let operation = Option.get (owner_ok (Owner.exact_operation owner operation_id)) in
  (match operation.state with
   | Chat_operation.Failed { failure = { kind; outcome_ref; _ }; _ } ->
     check (option string) "cancelled operation retains the original producer turn"
       (Some (Ids.Turn_ref.to_string original_turn)) outcome_ref;
     check string
       "stopped active child is terminal"
       "Interrupted_by_restart"
       (Chat_operation.failure_kind_to_string kind)
   | state ->
     fail
       ("stopping returned before terminal persistence: "
        ^ Chat_operation.state_to_string state));
  match !settled with
  | Some (settled_keeper, Some claimed_id, Owner.Operation_failed { kind; detail; _ })
    ->
    check string "settle hook keeper" "stopping-active-child" settled_keeper;
    check
      string
      "settle hook operation id"
      (Chat_operation.Operation_id.to_string operation_id)
      (Chat_operation.Operation_id.to_string claimed_id);
    check
      string
      "settle hook failure kind"
      "Interrupted_by_restart"
      (Chat_operation.failure_kind_to_string kind);
    check
      string
      "settle hook detail"
      "Keeper owner stopped the active turn"
      detail
  | Some (_, None, _) -> fail "settle hook fired without a claimed operation id"
  | Some (_, _, Owner.Operation_succeeded _) -> fail "cancelled turn settled as success"
  | Some (_, _, Owner.Operation_deferred) -> fail "cancelled turn settled as deferred"
  | None -> fail "settle hook did not fire before stop completed"
;;

(* The runner had its result when the stop cancelled it. The operation keeps
   that result: the one who asked may already hold the answer. *)
let test_stopping_keeps_a_result_the_runner_returned () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let child_started, resolve_child_started = Eio.Promise.create () in
  let outcome_ref =
    Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id:"stopping-answered" ~absolute_turn:1)
  in
  let settled = ref None in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error -> fail (Owner.error_to_string error)
    | Ok None -> fail "answered-child test did not claim its operation"
    | Ok (Some _) ->
      Eio.Promise.resolve resolve_child_started ();
      (match Eio.Fiber.await_cancel () with
       | exception Eio.Cancel.Cancelled _ -> Owner.Operation_succeeded { outcome_ref }
       | _ -> fail "the child was never cancelled")
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~on_execution_settled:(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
           settled := Some execution)
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"stopping-answered-child"
         ~initial_meta:(Some (make_meta "stopping-answered-child"))
         ())
  in
  let operation_id = operation_id "kmsg-stopping-answered-child" in
  ignore
    (owner_ok
       (Owner.submit_operation owner ~operation_id ~source:operation_source
          ~input:(operation_input "answer me")));
  Eio.Promise.await child_started;
  ignore (owner_ok (Owner.begin_stopping owner));
  let operation = Option.get (owner_ok (Owner.exact_operation owner operation_id)) in
  (match operation.state with
   | Chat_operation.Succeeded { outcome_ref = recorded; _ } ->
     check string "the operation keeps the answered turn" outcome_ref recorded
   | state -> fail ("an answered operation was recorded as " ^ Chat_operation.state_to_string state));
  match !settled with
  | Some (Owner.Operation_succeeded _) -> ()
  | Some (Owner.Operation_failed _ | Owner.Operation_deferred) ->
    fail "the settle hook was told the answered operation did not succeed"
  | None -> fail "settle hook did not fire before stop completed"
;;

let test_stopping_cancels_and_joins_autonomous_child () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let child_started, resolve_child_started = Eio.Promise.create () in
  let caller_result = Eio.Stream.create 1 in
  let never, _resolve_never = Eio.Promise.create () in
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"stopping-autonomous-child"
         ~initial_meta:(Some (make_meta "stopping-autonomous-child")))
  in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      Owner.run_autonomous_turn owner (fun () ->
        Eio.Promise.resolve resolve_child_started ();
        Eio.Promise.await never)
    in
    Eio.Stream.add caller_result result);
  Eio.Promise.await child_started;
  ignore (owner_ok (Owner.begin_stopping owner));
  (match Eio.Stream.take caller_result with
   | Error Owner.Owner_stopping -> ()
   | Error error -> fail ("wrong stopped-child error: " ^ Owner.error_to_string error)
   | Ok (`Ran _) -> fail "stopped autonomous child reported success"
   | Ok `Interrupted -> fail "stopping was reported as an operator interrupt"
   | Ok (`Busy _) -> fail "admitted autonomous child became busy");
  check bool
    "stopping clears autonomous projection"
    true
    (Option.is_none (Owner.turn_in_flight owner))
;;

(* Cross-lane exclusion. The autonomous-vs-autonomous case is pinned above;
   this is the pair that actually occurs in production, where a chat operation
   holds the turn and the keepalive cycle finds it taken.

   What the exclusion protects is a single-writer invariant, not a preference:
   a turn drives the per-Keeper turn FSM through
   [Keeper_registry.set_turn_phase], which resolves each transition against the
   current phase and raises [Turn_phase_transition_violation] for a forbidden
   one. Two turns on one Keeper would each transition from whatever the other
   left behind, so interleaving does not corrupt state quietly — it raises.
   Measured over 2026-08-10..12 on the live fleet: 162,813 turn-phase
   transitions, 0 violations.

   An autonomous request made while the chat operation holds the turn waits
   for that turn to end and then runs on its own lane (RFC
   a-keeper-takes-every-waiting-message-in-one-turn 4.1-3). *)
let test_chat_lane_holder_blocks_autonomous_admission () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let chat_started, resolve_chat_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    (match claim () with
     | Error error -> fail (Owner.error_to_string error)
     | Ok None -> fail "chat runner did not find its FIFO head"
     | Ok (Some _) -> ());
    Eio.Promise.resolve resolve_chat_started ();
    Eio.Promise.await release;
    Owner.Operation_succeeded { outcome_ref = "turn:cross-lane" }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some execute)
         ~keeper_name:"cross-lane-exclusion"
         ~initial_meta:(Some (make_meta "cross-lane-exclusion"))
         ())
  in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id:(operation_id "kmsg-cross-lane")
          ~source:operation_source
          ~input:(operation_input "held")));
  Eio.Promise.await chat_started;
  (match Owner.turn_in_flight owner with
   | Some { lane = Owner.Chat_operation; _ } -> ()
   | Some { lane = _; _ } -> fail "chat operation did not take the turn lane"
   | None -> fail "no turn in flight while the chat runner was executing");
  let autonomous_ran = ref false in
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () ->
         (match Owner.turn_in_flight owner with
          | Some { lane = Owner.Autonomous; _ } -> ()
          | Some { lane = _; _ } | None ->
            fail "the autonomous child ran outside its own turn lane");
         autonomous_ran := true)));
  await_request_kept owner;
  check bool "the request waits while the chat operation holds the turn" false !autonomous_ran;
  (match Owner.turn_in_flight owner with
   | Some { lane = Owner.Chat_operation; _ } -> ()
   | Some { lane = _; _ } -> fail "the waiting request took the chat operation's lane"
   | None -> fail "the chat operation lost the turn while a request waited");
  Eio.Promise.resolve resolve_release ();
  match Eio.Stream.take autonomous with
  | Ok (`Ran ()) -> ()
  | Ok (`Busy block) ->
    fail ("the waiting request was sent away: " ^ Owner.autonomous_block_to_string block)
  | Ok `Interrupted -> fail "nothing interrupted the waiting request"
  | Error error -> fail ("the waiting request failed: " ^ Owner.error_to_string error)
;;

let test_operation_lifecycle_is_durable_and_projected () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"operation-lifecycle"
         ~initial_meta:(Some (make_meta "operation-lifecycle")))
  in
  let operation_id = operation_id "kmsg-operation-lifecycle" in
  let accepted =
    owner_ok
      (Owner.submit_operation
         owner
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "first"))
  in
  check bool "first submission is new" false accepted.existing;
  check int "acceptance includes exact queued count" 1 accepted.queued_count;
  let queued_projection = Owner.operation_projection owner in
  check int "queued projection publishes after commit" 1 queued_projection.queued_count;
  check bool "queued input is ready" true queued_projection.has_claimable_queued;
  check bool
    "queued projection has no running operation"
    true
    (Option.is_none queued_projection.running_operation_id);
  let exact = Option.get (owner_ok (Owner.exact_operation owner operation_id)) in
  (match exact.state with
   | Chat_operation.Queued -> ()
   | state -> fail ("wrong accepted state: " ^ Chat_operation.state_to_string state));
  let running = Option.get (owner_ok (Owner.claim_next_operation owner)) in
  (match running.state with
   | Chat_operation.Running _ -> ()
   | state -> fail ("wrong claimed state: " ^ Chat_operation.state_to_string state));
  check bool
    "only one operation can be running"
    true
    (Option.is_none (owner_ok (Owner.claim_next_operation owner)));
  let running_projection = Owner.operation_projection owner in
  check int "claim drains queued projection" 0 running_projection.queued_count;
  check bool "claimed input is no longer claimable" false running_projection.has_claimable_queued;
  check bool
    "claim publishes running identity"
    true
    (Option.fold
       ~none:false
       ~some:(Chat_operation.Operation_id.equal operation_id)
       running_projection.running_operation_id);
  let succeeded =
    owner_ok
      (Owner.succeed_running_operation owner ~operation_id ~outcome_ref:"turn:42")
  in
  (match succeeded.state with
   | Chat_operation.Succeeded { outcome_ref; _ } ->
     check string "outcome reference retained" "turn:42" outcome_ref
   | state -> fail ("wrong terminal state: " ^ Chat_operation.state_to_string state));
  check bool "terminal input is scrubbed" true (Option.is_none succeeded.input);
  let terminal_projection = Owner.operation_projection owner in
  check int "terminal projection is durable" 1 terminal_projection.terminal_count;
  check bool
    "terminal projection clears running identity"
    true
    (Option.is_none terminal_projection.running_operation_id);
  let replay =
    owner_ok
      (Owner.submit_operation
         owner
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "first"))
  in
  check bool "terminal idempotency replay is permanent" true replay.existing;
  match replay.operation.state with
  | Chat_operation.Succeeded _ -> ()
  | state -> fail ("terminal replay changed state: " ^ Chat_operation.state_to_string state)
;;

let health_meta_reading =
  Option.map (fun (meta : Keeper_meta_contract.keeper_meta) ->
    meta.paused, Keeper_activation_mode.to_string meta.activation_mode,
    Option.is_some meta.latched_reason, meta.updated_at)
;;

let test_health_observer_tracks_committed_metadata () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let stored = ref None in
  let store : Owner.store =
    { replace = (fun meta -> stored := Some meta; Ok ())
    ; remove = (fun _ -> stored := None; Ok ()) }
  in
  let owner = owner_ok (start_owner ~sw ~store ~keeper_name:"health-meta" ~initial_meta:None) in
  let readings = ref [] in
  let observe () =
    readings :=
      (health_meta_reading (Owner.projection owner).meta, health_meta_reading !stored)
      :: !readings
  in
  let apply command = ignore (owner_ok (Owner.apply_meta owner command)) in
  with_state_change_observer observe (fun () ->
    apply (Reducer.Create (make_meta "health-meta"));
    check int "creation notifies" 1 (List.length !readings);
    apply (assign_task "unpaused-task-update");
    check int "unpaused task changes do not notify fleet health" 1 (List.length !readings);
    let reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive } in
    apply (Reducer.Pause { reason; updated_at = "pause-one" });
    apply (Reducer.Pause { reason; updated_at = "pause-one" });
    check int "same pause observation does not notify twice" 2 (List.length !readings);
    apply (Reducer.Pause { reason; updated_at = "pause-two" });
    check int "changed pause age origin notifies" 3 (List.length !readings);
    apply (Reducer.Resume { updated_at = "resume" });
    let current = Option.get (Owner.projection owner).meta in
    let profile : Reducer.profile_update =
      { instructions = current.instructions
      ; sandbox_profile = current.sandbox_profile
      ; sandbox_image = current.sandbox_image
      ; microvm_backend = current.microvm_backend
      ; microvm_memory = current.microvm_memory
      ; microvm_cpus = current.microvm_cpus
      ; network_mode = current.network_mode
      ; mention_targets = current.mention_targets
      ; board_interests = current.board_interests
      ; max_context_override = current.max_context_override
      ; activation_mode = Keeper_activation_mode.Autonomous
      ; telemetry_feedback_enabled = current.telemetry_feedback_enabled
      ; telemetry_feedback_window_hours = current.telemetry_feedback_window_hours
      ; always_allow = current.always_allow
      ; voice_always_allow = current.voice_always_allow
      ; masc_tools_enabled = current.masc_tools_enabled
      ; updated_at = "profile-update"
      }
    in
    apply (Reducer.Update_profile profile);
    check int "resume and activation mode change notify" 5 (List.length !readings);
    let current = Option.get (Owner.projection owner).meta in
    let stale_digest = Keeper_meta_json.Snapshot_digest.of_meta current in
    apply (usage_commit current);
    (match Owner.apply_meta owner (Reducer.Delete_if_snapshot stale_digest) with
     | Error (Owner.Reducer_rejected Reducer.Snapshot_changed) -> ()
     | _ -> fail "stale delete was not rejected");
    check int "usage and rejected deletion do not notify" 5 (List.length !readings);
    let digest = Keeper_meta_json.Snapshot_digest.of_meta
        (Option.get (Owner.projection owner).meta) in
    apply (Reducer.Delete_if_snapshot digest);
    check int "committed deletion notifies" 6 (List.length !readings);
    check bool "observer sees the committed Owner and store projections" true
      (List.for_all (fun (owner, store) -> owner = store) !readings);
    check bool "the final observation is a deletion" true
      (List.hd !readings = (None, None)))
;;

let test_health_observer_wakes_for_uncertain_metadata_write () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let initial = make_meta "health-meta-failure" in
  let stored = ref (Some initial) in
  let store : Owner.store =
    { replace = (fun meta -> stored := Some meta; Error "sync unconfirmed")
    ; remove = (fun _ -> Error "sync unconfirmed") }
  in
  let owner = owner_ok
      (start_owner ~sw ~store ~keeper_name:initial.name ~initial_meta:(Some initial)) in
  let readings = ref [] in
  let observe () =
    readings :=
      (Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused)
         (Owner.projection owner).meta,
       Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused) !stored)
      :: !readings
  in
  with_state_change_observer observe (fun () ->
    let pause = Reducer.Pause
        { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }
        ; updated_at = "uncertain" } in
    (match Owner.apply_meta owner pause with
     | Error (Owner.Store_unavailable _) -> ()
     | _ -> fail "uncertain metadata write was accepted");
    check bool "uncertain file change is observed without publishing Owner metadata" true
      (!readings = [ Some false, Some true ]);
    (match Owner.apply_meta owner pause with
     | Error (Owner.Store_fenced _) -> ()
     | _ -> fail "fenced metadata store accepted another write");
    check int "the existing fence does not notify again" 1 (List.length !readings))
;;

let test_health_observer_tracks_pause_classification () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let initial = { (make_meta "health-pause-classification") with
    paused = true; latched_reason = None; updated_at = "same-time" } in
  let owner = owner_ok (start_owner ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~keeper_name:initial.name ~initial_meta:(Some initial)) in
  let calls = ref 0 in
  with_state_change_observer (fun () -> incr calls) (fun () ->
    ignore (owner_ok (Owner.apply_meta owner (Reducer.Pause
      { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }
      ; updated_at = "same-time" })));
    check int "classifying the same paused reading notifies" 1 !calls;
    check bool "the pause is classified" true
      (Option.is_some (Option.get (Owner.projection owner).meta).latched_reason))
;;

let test_health_observer_wakes_for_uncertain_metadata_removal () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let initial = make_meta "health-meta-remove-failure" in
  let stored = ref (Some initial) in
  let owner = owner_ok (start_owner ~sw
    ~store:{ replace = (fun meta -> stored := Some meta; Ok ())
           ; remove = (fun _ -> stored := None; Error "remove sync unconfirmed") }
    ~keeper_name:initial.name ~initial_meta:(Some initial)) in
  let readings = ref [] in
  with_state_change_observer
    (fun () -> readings :=
      (Option.is_some (Owner.projection owner).meta, Option.is_some !stored) :: !readings)
    (fun () ->
      let digest = Keeper_meta_json.Snapshot_digest.of_meta initial in
      (match Owner.apply_meta owner (Reducer.Delete_if_snapshot digest) with
       | Error (Owner.Store_unavailable _) -> ()
       | _ -> fail "uncertain metadata removal was accepted");
      check bool "uncertain removal wakes without deleting the Owner projection" true
        (!readings = [ true, false ]))
;;

let test_health_observer_wakes_after_persistence_exception () =
  Eio_main.run @@ fun _env ->
  let initial = make_meta "health-meta-exception" in
  let state = match Reducer.create ~keeper_name:initial.name (Some initial) with
    | Ok state -> state | Error error -> fail (Reducer.error_to_string error) in
  let transition command =
    match Reducer.apply_meta state command with
    | Ok transition -> transition | Error error -> fail (Reducer.error_to_string error)
  in
  let pause = transition (Reducer.Pause
    { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }
    ; updated_at = "exception" }) in
  let remove = transition (Reducer.Delete_if_snapshot
    (Keeper_meta_json.Snapshot_digest.of_meta initial)) in
  let stored = ref (Some initial) in
  let observations = ref [] in
  let cancel_observer = ref false in
  let observe () =
    observations := Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused)
      !stored :: !observations;
    if !cancel_observer then raise (Eio.Cancel.Cancelled Not_found)
  in
  with_state_change_observer observe (fun () ->
    let cancelled = Eio.Cancel.Cancelled Exit in
    let replace_store : Owner.store =
      { replace = (fun meta -> stored := Some meta; raise cancelled)
      ; remove = (fun _ -> fail "unexpected remove") }
    in
    (match Owner.For_testing.commit_metadata_transition
       ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:initial.name replace_store pause with
     | _ -> fail "replace exception did not propagate"
     | exception exn when exn == cancelled -> ()
     | exception exn -> fail ("unexpected replace exception: " ^ Printexc.to_string exn));
    check bool "replace effect was observed before its exception" true
      (!observations = [ Some true ]);
    let remove_error = Failure "uncertain removal" in
    let remove_store : Owner.store =
      { replace = (fun _ -> fail "unexpected replace")
      ; remove = (fun _ -> stored := None; raise remove_error) }
    in
    cancel_observer := true;
    (match Owner.For_testing.commit_metadata_transition
       ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:initial.name remove_store remove with
     | _ -> fail "remove exception did not propagate"
     | exception exn when exn == remove_error -> ()
     | exception exn -> fail ("unexpected remove exception: " ^ Printexc.to_string exn));
    check bool "remove effect was observed despite observer cancellation" true
      (!observations = [ None; Some true ]);
    cancel_observer := false;
    let error_store : Owner.store =
      { replace = (fun _ -> Error "returned error")
      ; remove = (fun _ -> fail "unexpected remove") }
    in
    (match Owner.For_testing.commit_metadata_transition
       ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:initial.name error_store pause with
     | Error (Owner.Store_unavailable _) -> ()
     | _ -> fail "returned error did not remain a store error");
    (match Owner.For_testing.commit_metadata_transition
       ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:initial.name error_store (Reducer.begin_stopping state) with
     | Ok _ -> ()
     | Error error -> fail (Owner.error_to_string error));
    check int "returned errors and no-persistence transitions do not notify here" 2
      (List.length !observations);
    let scope_cancel = Failure "owner scope cancelled during persistence" in
    let store_error = Failure "persistence already failed" in
    stored := Some initial;
    cancel_observer := true;
    (match Eio.Cancel.sub (fun context ->
       let store : Owner.store =
         { replace = (fun meta ->
             stored := Some meta;
             Eio.Cancel.cancel context scope_cancel;
             raise store_error)
         ; remove = (fun _ -> fail "unexpected remove") }
       in
       Owner.For_testing.commit_metadata_transition ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:initial.name store pause) with
     | _ -> fail "persistence exception was lost during scope cancellation"
     | exception exn when exn == store_error -> ()
     | exception exn -> fail ("unexpected scope exception: " ^ Printexc.to_string exn));
    check bool "the observer ran before preserving the persistence exception" true
      (!observations = [ Some true; None; Some true ]))
;;

(* Every metadata write the Owner attempts tells the roster
   readers of its own workspace to reread that Keeper's row. *)
let hearing_row_changes ~base_path ?(on_heard = fun _ -> ()) f =
  let id = Printf.sprintf "keeper-owner-row-changed-%d-%s" (Unix.getpid ())
    (Digest.to_hex (Digest.string base_path)) in
  let heard = ref [] in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Sse.external_event) ->
      match
        Json_util.assoc_string_opt "type" event.ext_payload,
        Json_util.assoc_string_opt "name" event.ext_payload
      with
      | Some kind, Some name when String.equal kind Keeper_row_broadcast.row_changed_event ->
        heard := name :: !heard;
        on_heard name
      | (Some _ | None), (Some _ | None) -> ())
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () -> f heard)
;;

let operator_pause updated_at =
  Reducer.Pause
    { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }
    ; updated_at }
;;

let start_owner_in ~sw ~base_path ~store (meta : Keeper_meta_contract.keeper_meta) =
  Owner.start ~sw ~base_path ~store
    ~operation_store_path:(Filename.concat base_path (meta.name ^ ".sqlite3"))
    ~session_root:(Filename.concat base_path "traces")
    ~now:(fun () -> 42.0) ~operation_runner:None
    ~keeper_name:meta.name ~initial_meta:(Some meta)
  |> owner_ok
;;

(* A chat control token rotation tells the turns readers to
   read again, after the new token is in place. *)
let test_a_token_rotation_announces_the_keeper_turns () =
  let base_path = Masc_test_deps.setup_test_workspace () in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) (fun () ->
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let accepting = { Owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
  let meta = make_meta "turn-announce" in
  let owner = start_owner_in ~sw ~base_path ~store:accepting meta in
  let before = Owner.chat_control_token owner in
  let tokens_when_heard = ref [] in
  let id = Printf.sprintf "keeper-owner-turn-changed-%d" (Unix.getpid ()) in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Sse.external_event) ->
      match
        Json_util.assoc_string_opt "type" event.ext_payload,
        Json_util.assoc_string_opt "name" event.ext_payload
      with
      | Some kind, Some name
        when String.equal kind Keeper_turn_broadcast.changed_event && String.equal name meta.name ->
        tokens_when_heard := Owner.chat_control_token owner :: !tokens_when_heard
      | (Some _ | None), (Some _ | None) -> ())
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
    ignore (owner_ok (Owner.apply_meta owner (operator_pause "turn-pause")));
    (match !tokens_when_heard with
     | [ heard ] ->
       check bool "the announcement follows the new token" true
         (not (String.equal heard before) && String.equal heard (Owner.chat_control_token owner))
     | heard -> failf "a pause announced %d turn changes" (List.length heard));
    ignore (owner_ok (Owner.apply_meta owner (operator_pause "turn-pause-again")));
    check int "a write that keeps the pause keeps the token and announces nothing" 1
      (List.length !tokens_when_heard)))
;;

let test_metadata_writes_announce_the_keeper_row () =
  let base_path = Masc_test_deps.setup_test_workspace () in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) (fun () ->
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let accepting = { Owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
  let initial = make_meta "row-announce" in
  let owner = start_owner_in ~sw ~base_path ~store:accepting initial in
  let removed = make_meta "row-announce-removed" in
  let removing = start_owner_in ~sw ~base_path ~store:accepting removed in
  let failing = make_meta "row-announce-fenced" in
  let fenced = start_owner_in ~sw ~base_path
    ~store:{ replace = (fun _ -> Error "unconfirmed"); remove = (fun _ -> Ok ()) } failing in
  let paused_when_heard = ref [] in
  let on_heard name =
    if String.equal name initial.name then
      paused_when_heard :=
        Option.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused)
          (Owner.projection owner).meta
        :: !paused_when_heard
  in
  hearing_row_changes ~base_path ~on_heard (fun heard ->
    ignore (owner_ok (Owner.apply_meta owner (operator_pause "row-pause")));
    check (list string) "a committed write announces its Keeper" [ initial.name ] !heard;
    ignore (owner_ok (Owner.apply_meta owner (Reducer.Resume { updated_at = "row-resume" })));
    check (list string) "each committed write announces" [ initial.name; initial.name ] !heard;
    check (list (option bool)) "each announcement follows the Owner's projection"
      [ Some true; Some false ] (List.rev !paused_when_heard);
    owner_ok (Owner.begin_stopping owner);
    check int "a transition that persists nothing announces nothing" 2 (List.length !heard);
    heard := [];
    let digest = Keeper_meta_json.Snapshot_digest.of_meta removed in
    ignore (owner_ok (Owner.apply_meta removing (Reducer.Delete_if_snapshot digest)));
    check (list string) "a removal announces its Keeper" [ removed.name ] !heard;
    heard := [];
    (match Owner.apply_meta fenced (operator_pause "row-fenced") with
     | Error (Owner.Store_unavailable _) -> ()
     | _ -> fail "a refused write was accepted");
    check (list string) "the failure that fences the store announces, since the file may have changed"
      [ failing.name ] !heard;
    (match Owner.apply_meta fenced (operator_pause "row-fenced-again") with
     | Error (Owner.Store_fenced _) -> ()
     | _ -> fail "a fenced store accepted a write");
    check (list string) "a fenced store announces nothing more" [ failing.name ] !heard))
;;

let test_raised_metadata_write_announces_the_keeper_row () =
  let base_path = Masc_test_deps.setup_test_workspace () in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) (fun () ->
  Eio_main.run @@ fun _env ->
  let initial = make_meta "row-announce-raised" in
  let state = match Reducer.create ~keeper_name:initial.name (Some initial) with
    | Ok state -> state | Error error -> fail (Reducer.error_to_string error) in
  let pause = match Reducer.apply_meta state (operator_pause "row-raised") with
    | Ok transition -> transition | Error error -> fail (Reducer.error_to_string error) in
  let raised = Failure "write outcome unknown" in
  let store : Owner.store =
    { replace = (fun _ -> raise raised); remove = (fun _ -> fail "unexpected remove") } in
  hearing_row_changes ~base_path (fun heard ->
    (match Owner.For_testing.commit_metadata_transition ~base_path ~keeper_name:initial.name
       store pause with
     | _ -> fail "the write exception did not propagate"
     | exception exn when exn == raised -> ());
    check (list string) "a write that raised announces its Keeper" [ initial.name ] !heard;
    (* The health observer re-raises a cancellation of the Owner's scope; the
       row is still announced. *)
    let scope_cancel = Failure "owner scope cancelled during persistence" in
    with_state_change_observer (fun () -> raise (Eio.Cancel.Cancelled Exit)) (fun () ->
      match Eio.Cancel.sub (fun context ->
        let store : Owner.store =
          { replace = (fun _ -> Eio.Cancel.cancel context scope_cancel; raise raised)
          ; remove = (fun _ -> fail "unexpected remove") } in
        Owner.For_testing.commit_metadata_transition ~base_path ~keeper_name:initial.name
          store pause) with
      | _ -> fail "the write exception was lost during scope cancellation"
      | exception exn when exn == raised -> ());
    check (list string) "a cancelled scope still announces the row"
      [ initial.name; initial.name ] !heard))
;;

(* The stored metas name the Keepers that the runtime document lists, so a
   commit that creates or removes the meta tells the roster readers. A write
   that only changes the meta does not. *)
let test_creating_or_removing_the_meta_announces_the_roster () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let heard = ref 0 in
  let id = Printf.sprintf "keeper-owner-roster-changed-%d" (Unix.getpid ()) in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Sse.external_event) ->
      match Json_util.assoc_string_opt "type" event.ext_payload with
      | Some kind when String.equal kind Keeper_row_broadcast.roster_changed_event -> incr heard
      | Some _ | None -> ())
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
    let accepting = { Owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
    let meta = make_meta "roster-announce" in
    let owner =
      owner_ok (start_owner ~sw ~store:accepting ~keeper_name:meta.name ~initial_meta:None) in
    ignore (owner_ok (Owner.apply_meta owner (Reducer.Create meta)));
    check int "creating the meta announces the roster" 1 !heard;
    ignore (owner_ok (Owner.apply_meta owner (operator_pause "roster-pause")));
    check int "changing the meta does not" 1 !heard;
    let stored = match (Owner.projection owner).meta with
      | Some stored -> stored | None -> fail "the created meta is gone" in
    let digest = Keeper_meta_json.Snapshot_digest.of_meta stored in
    ignore (owner_ok (Owner.apply_meta owner (Reducer.Delete_if_snapshot digest)));
    check int "removing the meta announces the roster" 2 !heard;
    let state = match Reducer.create ~keeper_name:meta.name None with
      | Ok state -> state | Error error -> fail (Reducer.error_to_string error) in
    let create = match Reducer.apply_meta state (Reducer.Create meta) with
      | Ok transition -> transition | Error error -> fail (Reducer.error_to_string error) in
    let raised = Failure "create outcome unknown" in
    let store : Owner.store =
      { replace = (fun _ -> raise raised); remove = (fun _ -> fail "unexpected remove") } in
    (match Owner.For_testing.commit_metadata_transition
       ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:meta.name store create with
     | _ -> fail "the create exception did not propagate"
     | exception exn when exn == raised -> ());
    check int "a create that raised announces the roster, since the file may exist" 3 !heard;
    let refused = make_meta "roster-announce-fenced" in
    let fenced = owner_ok (start_owner ~sw
      ~store:{ replace = (fun _ -> Error "unconfirmed"); remove = (fun _ -> Ok ()) }
      ~keeper_name:refused.name ~initial_meta:None) in
    (match Owner.apply_meta fenced (Reducer.Create refused) with
     | Error (Owner.Store_unavailable _) -> ()
     | _ -> fail "a refused create was accepted");
    check int "the failure that fences a create announces the roster" 4 !heard)
;;

let test_health_observer_callback_cancellation_is_isolated () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let initial = make_meta "health-observer-cancel" in
  let owner = owner_ok (start_owner ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~keeper_name:initial.name ~initial_meta:(Some initial)) in
  let failing = make_meta "health-observer-cancel-failure" in
  let fenced = owner_ok (start_owner ~sw
    ~store:{ replace = (fun _ -> Error "unconfirmed"); remove = (fun _ -> Ok ()) }
    ~keeper_name:failing.name ~initial_meta:(Some failing)) in
  let calls = ref 0 in
  with_state_change_observer
    (fun () -> incr calls; raise (Eio.Cancel.Cancelled Exit))
    (fun () ->
      let pause = Reducer.Pause
          { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }
          ; updated_at = "cancelled-callback" } in
      ignore (owner_ok (Owner.apply_meta owner pause));
      check bool "committed metadata remains visible" true
        (Option.get (owner_ok (Owner.exact_projection owner)).meta).paused;
      ignore (owner_ok (Owner.apply_meta owner (Reducer.Resume { updated_at = "resume" })));
      let operation_id = operation_id "kmsg-health-observer-cancel" in
      let accepted = owner_ok (Owner.submit_operation owner ~operation_id
        ~source:operation_source ~input:(operation_input "observer failure")) in
      check bool "operation remains accepted after observer cancellation" false accepted.existing;
      check bool "accepted operation remains readable" true
        (Option.is_some (owner_ok (Owner.exact_operation owner operation_id)));
      (match Owner.apply_meta fenced pause with
       | Error (Owner.Store_unavailable _) -> ()
       | _ -> fail "metadata failure lost its store error");
      (match Owner.apply_meta fenced pause with
       | Error (Owner.Store_fenced _) -> ()
       | _ -> fail "fenced owner did not remain available");
      check int "each changed observation called the observer" 4 !calls)
;;

let test_health_observer_propagates_owner_scope_cancellation () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let ready, resolve_ready = Eio.Promise.create () in
  let finished, resolve_finished = Eio.Promise.create () in
  let never, _ = Eio.Promise.create () in
  let stored = ref None in
  let scope_cancel = Failure "owner scope cancelled" in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      try
        Eio.Cancel.sub (fun context ->
          Eio.Switch.run (fun owner_sw ->
            let initial = make_meta "health-owner-scope-cancel" in
            stored := Some initial;
            let owner = owner_ok (start_owner ~sw:owner_sw
              ~store:{ replace = (fun meta -> stored := Some meta; Ok ()); remove = (fun _ -> Ok ()) }
              ~keeper_name:initial.name ~initial_meta:(Some initial)) in
            Eio.Promise.resolve resolve_ready (owner, context);
            Eio.Promise.await never));
        `Returned
      with
      | Eio.Cancel.Cancelled cause -> `Cancelled cause
      | exn -> `Raised exn
    in
    Eio.Promise.resolve resolve_finished outcome);
  let owner, context = Eio.Promise.await ready in
  with_state_change_observer
    (fun () ->
      Eio.Cancel.cancel context scope_cancel;
      raise (Eio.Cancel.Cancelled Exit))
    (fun () ->
      let pause = Reducer.Pause
          { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }
          ; updated_at = "scope-cancel" } in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10.0 (fun () ->
        (match Owner.apply_meta owner pause with
         | Error Owner.Owner_closed -> ()
         | _ -> fail "cancelled Owner did not close its unanswered mailbox");
        (match Eio.Promise.await finished with
         | `Cancelled cause when cause == scope_cancel -> ()
         | `Cancelled _ -> fail "observer cancellation replaced Owner scope cancellation"
         | `Returned -> fail "Owner scope cancellation did not propagate"
         | `Raised exn -> fail ("unexpected exception: " ^ Printexc.to_string exn));
        check bool "committed metadata remains an observation" true
          (Option.get !stored).paused;
        (match Owner.exact_projection owner with
         | Error Owner.Owner_closed -> ()
         | _ -> fail "cancelled Owner remained available")))
;;

let test_health_state_change_observer_tracks_owner_projections () =
  let notifications = ref 0 in
  with_state_change_observer
    (fun () -> incr notifications)
    (fun () ->
       Eio_main.run @@ fun _env ->
       Eio.Switch.run @@ fun sw ->
       let owner =
         owner_ok
           (start_owner
              ~sw
              ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
              ~keeper_name:"health-state-change"
              ~initial_meta:(Some (make_meta "health-state-change")))
       in
       let operation_id = operation_id "kmsg-health-state-change" in
       let accepted =
         owner_ok
           (Owner.submit_operation
              owner
              ~operation_id
              ~source:operation_source
              ~input:(operation_input "observe me"))
       in
       check bool "new submission is accepted" false accepted.existing;
       check int "queued projection notifies once" 1 !notifications;
       let replay =
         owner_ok
           (Owner.submit_operation
              owner
              ~operation_id
              ~source:operation_source
              ~input:(operation_input "observe me"))
       in
       check bool "same submission is an idempotent replay" true replay.existing;
       check int "idempotent replay does not notify" 1 !notifications;
       (match
          Owner.submit_operation
            owner
            ~operation_id
            ~source:operation_source
            ~input:(operation_input "different input")
        with
        | Error (Owner.Operation_rejected _) -> ()
        | Error error -> fail (Owner.error_to_string error)
        | Ok _ -> fail "conflicting submission was accepted");
       check int "rejected submission does not notify" 1 !notifications;
       ignore (Option.get (owner_ok (Owner.claim_next_operation owner)));
       check int "running projection notifies once" 2 !notifications;
       check bool
         "second claim is a no-op"
         true
         (Option.is_none (owner_ok (Owner.claim_next_operation owner)));
       check int "no-op claim does not notify" 2 !notifications;
       ignore
         (owner_ok
            (Owner.succeed_running_operation owner ~operation_id ~outcome_ref:"turn:health"));
       check int "terminal projection notifies once" 3 !notifications;
       let turn_result = Owner.run_autonomous_turn owner (fun () -> ()) in
       (match turn_result with
        | Ok (`Ran ()) -> ()
        | Ok `Interrupted -> fail "the turn was reported interrupted"
        | Ok (`Busy block) -> fail (Owner.autonomous_block_to_string block)
        | Error error -> fail (Owner.error_to_string error));
       check int "turn start and finish each notify" 5 !notifications;
       let first = Keeper_shutdown_types.Operation_id.generate () in
       let successor = Keeper_shutdown_types.Operation_id.generate () in
       ignore (owner_ok (Owner.begin_shutdown owner ~operation_id:first));
       check int "shutdown reservation notifies" 6 !notifications;
       ignore (owner_ok (Owner.begin_shutdown owner ~operation_id:first));
       check int "shutdown replay does not notify" 6 !notifications;
       ignore
         (owner_ok
            (Owner.transition_shutdown
               owner
               ~from_operation_id:first
               ~to_operation_id:(Some successor)));
       check int "shutdown successor notifies" 7 !notifications;
       ignore
         (owner_ok
            (Owner.transition_shutdown
               owner
               ~from_operation_id:first
               ~to_operation_id:(Some successor)));
       check int "shutdown transition replay does not notify" 7 !notifications;
       ignore
         (owner_ok
            (Owner.transition_shutdown
               owner
               ~from_operation_id:successor
               ~to_operation_id:None));
       check int "shutdown release notifies" 8 !notifications)
;;

let test_health_state_change_observer_failure_is_isolated () =
  with_state_change_observer
    (fun () -> failwith "observer fault")
    (fun () ->
       Eio_main.run @@ fun _env ->
       Eio.Switch.run @@ fun sw ->
       let owner =
         owner_ok
           (start_owner
              ~sw
              ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
              ~keeper_name:"health-observer-failure"
              ~initial_meta:(Some (make_meta "health-observer-failure")))
       in
       let operation_id = operation_id "kmsg-health-observer-failure" in
       let accepted =
         owner_ok
           (Owner.submit_operation
              owner
              ~operation_id
              ~source:operation_source
              ~input:(operation_input "observer must not alter result"))
       in
       check bool "observer failure preserves acceptance" false accepted.existing;
       ignore (Option.get (owner_ok (Owner.claim_next_operation owner)));
       let terminal =
         owner_ok
           (Owner.succeed_running_operation owner ~operation_id ~outcome_ref:"turn:ok")
       in
       match terminal.state with
       | Chat_operation.Succeeded _ -> ()
       | state ->
         fail
           ("observer failure altered terminal result: "
            ^ Chat_operation.state_to_string state))
;;

let test_gate_wait_releases_owner_without_repeated_children () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let owner_p, resolve_owner = Eio.Promise.create () in
  let waiting_p, resolve_waiting = Eio.Promise.create () in
  let finished_p, resolve_finished = Eio.Promise.create () in
  let attempts = ref 0 in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "gate-wait-trace" |> Result.get_ok)
    ~turn_count:2 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "original Gate checkpoint") |> Result.get_ok in
  let obligation = Keeper_semantic_execution.gate_obligation ~approval_id:"owner-gate-approval"
    ~tool_name:"tool_execute" ~input_hash:(String.make 64 'a') |> Result.get_ok in
  let waiting = Keeper_semantic_execution.gate_wait ~checkpoint ~obligations:[obligation] |> Result.get_ok in
  let operation_id = operation_id "kmsg-owner-gate-wait" in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    incr attempts;
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = match owner_ok (claim ()) with
      | Some value -> value | None -> fail "waiting operation was incorrectly scheduled" in
    check bool "same Gate operation" true (Chat_operation.Operation_id.equal operation_id operation.operation_id);
    match owner_ok (Owner.direct_gate_state owner ~operation_id) with
    | None ->
      Owner.defer_direct_gate owner ~operation_id ~execution_digest:operation.execution_digest ~waiting
        |> owner_ok |> ignore;
      Owner.Operation_deferred
    | Some {resolution=None; _} -> fail "unresolved wait re-entered its child"
    | Some {waiting; resolution=Some resolution} ->
      Owner.resume_direct_gate owner ~operation_id ~waiting ~resolution |> owner_ok;
      Owner.discharge_direct_gate owner ~operation_id ~obligation |> owner_ok;
      Owner.Operation_succeeded {outcome_ref="original-gate-complete"} in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution =
    match execution with
    | Owner.Operation_deferred -> Eio.Promise.resolve resolve_waiting ()
    | Owner.Operation_succeeded _ -> Eio.Promise.resolve resolve_finished ()
    | Owner.Operation_failed {detail; _} -> fail detail in
  let owner = start_owner_with_executor ~on_execution_settled ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_executor:(Some execute) ~keeper_name:"gate-wait-owner"
    ~initial_meta:(Some (make_meta "gate-wait-owner")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  Owner.submit_operation owner ~operation_id ~source:operation_source ~input:(operation_input "original Gate task")
    |> owner_ok |> ignore;
  Eio.Promise.await waiting_p;
  check int "waiting did not launch another child" 1 !attempts;
  let projection = Owner.operation_projection owner in
  check int "approval wait remains queued" 1 projection.queued_count;
  check bool "approval wait cannot request a yield" false projection.has_claimable_queued;
  (match owner_ok (Owner.run_autonomous_turn owner (fun () -> "independent work")) with
   | `Ran value -> check string "waiting released Owner" "independent work" value
   | `Interrupted -> fail "nothing interrupted the independent work"
   | `Busy _ -> fail "Gate waiting retained Owner slot");
  Owner.resolve_direct_gate owner ~operation_id
    ~resolution:{Keeper_semantic_execution.obligation; decision=Keeper_semantic_execution.Gate_approved}
    |> owner_ok |> ignore;
  Eio.Promise.await finished_p;
  check int "resolution resumes exactly one original child" 2 !attempts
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

let test_an_interrupt_ends_a_turn_waiting_on_its_own_owner () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let owner =
    start_owner_with_executor_ready
      ~operation_ready:(fun ~keeper_name:_ -> true)
      ~sw
      ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~operation_executor:None
      ~keeper_name:"interrupt-waiting-turn"
      ~initial_meta:(Some (make_meta "interrupt-waiting-turn"))
      ()
    |> owner_ok
  in
  let waiting, wait_started = Eio.Promise.create () in
  let turn = ref None in
  (match
     Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
       Eio.Fiber.both
         (fun () ->
            turn
            := Some
                 (Owner.run_autonomous_turn owner (fun () ->
                    Eio.Promise.resolve wait_started ();
                    ignore (Owner.await_idle_after_shutdown owner))))
         (fun () ->
            Eio.Promise.await waiting;
            match Owner.turn_in_flight owner with
            | None -> fail "the turn took the slot without publishing a token to aim at"
            | Some in_flight ->
              ignore
                (Owner.pause_and_interrupt
                   owner
                   (Owner.Observed_turn { interrupt_token = in_flight.interrupt_token })));
       Ok ())
   with
   | Ok () -> ()
   | Error `Timeout -> fail "the interrupt did not end a turn waiting on its own owner");
  (match !turn with
   | Some (Ok `Interrupted) -> ()
   | Some (Ok (`Ran ())) -> fail "the turn finished on its own; the wait under test did not happen"
   | Some (Ok (`Busy _)) -> fail "the owner never admitted the turn"
   | Some (Error _) -> fail "the owner refused the turn"
   | None -> fail "the turn produced no outcome");
  check bool "the slot is free again" true (Option.is_none (Owner.turn_in_flight owner))
;;

(* A cancelled caller leaves an answer that waits for the child, and not only
   for the command above. [begin_stopping] commits the stop, stops the running
   child and answers when that child ends. The child below ends only when the
   case releases it, so a caller held until the answer cannot leave first. The
   child is released before any verdict, so a held caller fails the case instead
   of hanging it. *)
let test_a_cancelled_caller_leaves_a_stop_that_waits_for_the_child () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"cancel-while-stopping"
         ~initial_meta:(Some (make_meta "cancel-while-stopping")))
  in
  let child_started, resolve_child_started = Eio.Promise.create () in
  let release_child, resolve_release_child = Eio.Promise.create () in
  let turn_done, resolve_turn_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Owner.run_autonomous_turn owner (fun () ->
         Eio.Promise.resolve resolve_child_started ();
         (* The stop fails the child switch; only the case ends this child. *)
         Eio.Cancel.protect (fun () -> Eio.Promise.await release_child)));
    Eio.Promise.resolve resolve_turn_done ());
  Eio.Promise.await child_started;
  let cancel_context, resolve_cancel_context = Eio.Promise.create () in
  let caller_left, resolve_caller_left = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    (try
       Eio.Cancel.sub (fun context ->
         Eio.Promise.resolve resolve_cancel_context context;
         ignore (Owner.begin_stopping owner))
     with
     | Eio.Cancel.Cancelled _ -> ());
    Eio.Promise.resolve resolve_caller_left ());
  let context = Eio.Promise.await cancel_context in
  let left =
    Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
      (* The owner commits the stop in the step that parks the answer. *)
      while not (Owner.projection owner).stopping do
        Eio.Time.sleep clock 0.001
      done;
      Eio.Cancel.cancel context (Failure "cancel while the stop waits for the child");
      Eio.Promise.await caller_left;
      Ok ())
  in
  Eio.Promise.resolve resolve_release_child ();
  (match left with
   | Ok () -> ()
   | Error `Timeout -> fail "a caller of a stop waiting for the child could not leave");
  Eio.Promise.await turn_done;
  check bool "the slot is free again" true (Option.is_none (Owner.turn_in_flight owner))
;;

let test_cooling_retry_readiness_refreshes_on_wake () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let now = ref 42.0 in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"cooling-readiness"
      ~initial_meta:(Some (make_meta "cooling-readiness")) () |> owner_ok in
  let operation_id = operation_id "kmsg-cooling-readiness" in
  Owner.submit_operation owner ~operation_id ~source:operation_source
    ~input:(operation_input "resume after provider backoff") |> owner_ok |> ignore;
  let operation = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "cooling-readiness" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "cooling checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.0)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  Owner.defer_direct_runtime_retry owner ~operation_id
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  let cooling = Owner.operation_projection owner in
  check int "cooling input is retained" 1 cooling.queued_count;
  check bool "cooling input is not ready" false cooling.has_claimable_queued;
  check bool "cooling input cannot be claimed" true
    (Option.is_none (Owner.claim_next_operation owner |> owner_ok));
  (match Owner.run_autonomous_turn owner (fun () ->
       Owner.wake_operation_drain owner |> owner_ok;
       check bool "early wake does not request a yield" false
         (Owner.operation_projection owner).has_claimable_queued;
       now := 100.0;
       Owner.wake_operation_drain owner |> owner_ok;
       check bool "due wake publishes readiness while autonomous slot is held" true
         (Owner.operation_projection owner).has_claimable_queued) |> owner_ok with
   | `Ran () -> ()
   | `Interrupted -> fail "nothing interrupted the cooling-retry turn"
   | `Busy _ -> fail "cooling retry prevented autonomous progress");
  let resumed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "wake preserves original execution identity" true
    (Chat_operation.Operation_id.equal operation_id resumed.operation_id)
;;

let test_claim_observes_extended_retry_before_timer ?(priority = `Normal) () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42. in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"retry-before-wake"
      ~initial_meta:(Some (make_meta "retry-before-wake")) () |> owner_ok in
  let submit id =
    Owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input "resume after provider backoff") |> owner_ok |> ignore
  in
  let original = operation_id "kmsg-extended-before-wake" in
  submit original;
  let claim () = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  let operation = claim () in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "retry-before-wake" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "saved work") |> Result.get_ok in
  let retry at = Keeper_semantic_execution.runtime_retry ~not_before:(Some at)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let continuation = retry 100. and replacement = retry 200. in
  let retry_wait ~now:_ ~observed:_ =
    Ok (Owner.Update_retry_wait {replacement; next_wait=(fun ~now:_ ~observed:_ -> Ok Owner.Keep_retry_wait)})
  in
  Owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id:original
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  (* A message can reach the owner before the retry timer does. *)
  now := 100.;
  let other = operation_id "kmsg-other-ready" in
  submit other;
  (match priority with
   | `Normal -> ()
   | `End -> ignore (Owner.move_queued_operation_to_end owner other |> owner_ok)
   | `Next -> ignore (Owner.run_next_operation owner ~operation_id:other ~observed:None |> owner_ok));
  check bool "the independent message is claimed first" true
    (Chat_operation.Operation_id.equal (claim ()).operation_id other);
  let pending = Owner.direct_runtime_retry owner ~operation_id:original |> owner_ok |> Option.get in
  check bool "the checkpoint survives the extended wait" true
    (Keeper_semantic_execution.equal_runtime_retry replacement pending);
  check (option (float 0.)) "next wake uses the later deadline" (Some 200.)
    (Owner.operation_projection owner).next_runtime_retry_wake;
  ignore (Owner.succeed_running_operation owner ~operation_id:other ~outcome_ref:"turn:ok" |> owner_ok);
  now := 200.;
  check bool "the original becomes claimable at the new deadline" true
    (Chat_operation.Operation_id.equal (claim ()).operation_id original)
;;

let test_mixed_retry_release_order () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42. in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"retry-mixed-order"
      ~initial_meta:(Some (make_meta "retry-mixed-order")) () |> owner_ok in
  let submit id =
    Owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input "shared deadline") |> owner_ok |> ignore in
  let take id =
    let claimed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
    check string "previous queue order" (Chat_operation.Operation_id.to_string id)
      (Chat_operation.Operation_id.to_string claimed.operation_id);
    claimed.execution_digest in
  let input = operation_id "kmsg-z-stall" in
  submit input;
  let restart = Keeper_semantic_execution.input_restart ~attempt:1 ~earliest_start:100.
    |> Result.get_ok in
  Owner.defer_direct_input_restart owner ~operation_id:input ~execution_digest:(take input)
    ~restart |> owner_ok |> ignore;
  let defer name =
    let id = operation_id name in
    submit id;
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "retry-mixed-order" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes name) |> Result.get_ok in
    let retry not_before = Keeper_semantic_execution.runtime_retry ~not_before
        ~checkpoint ~assignment_id:"lane" ~failed_runtime_id:"one"
        ~next_runtime_id:"two" ~later_runtime_ids:[] |> Result.get_ok in
    let rec retry_wait ~now ~observed:_ =
      if now < 100. then Ok Owner.Keep_retry_wait
      else Ok (Owner.Update_retry_wait {replacement=retry None; next_wait=retry_wait}) in
    Owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id:id
      ~execution_digest:(take id) ~continuation:(retry (Some 100.)) |> owner_ok |> ignore;
    id, retry None in
  let b, saved = defer "kmsg-b-older" in
  let a, _ = defer "kmsg-a-newer" in
  let fresh = operation_id "kmsg-fresh" in
  submit fresh;
  let finish id = ignore (Owner.succeed_running_operation owner ~operation_id:id
      ~outcome_ref:"ok" |> owner_ok) in
  now := 100.;
  ignore (take fresh); finish fresh;
  ignore (take input);
  ignore (Owner.begin_direct_input_restart owner ~operation_id:input |> owner_ok);
  finish input;
  ignore (take b);
  Owner.resume_direct_runtime_retry owner ~operation_id:b ~observed:saved |> owner_ok;
  finish b;
  ignore (take a)
;;

let test_batch_commit_recovery after_commit () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42. in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> true) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:None ~keeper_name:"retry-recovery"
      ~initial_meta:(Some (make_meta "retry-recovery")) () |> owner_ok in
  let defer id extend =
    Owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input "retry after an uncertain transaction") |> owner_ok |> ignore;
    let row = Owner.claim_next_operation owner |> owner_ok |> Option.get in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "retry-recovery" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes
          (Chat_operation.Operation_id.to_string id)) |> Result.get_ok in
    let retry not_before = Keeper_semantic_execution.runtime_retry ~not_before
        ~checkpoint ~assignment_id:"lane" ~failed_runtime_id:"one"
        ~next_runtime_id:"two" ~later_runtime_ids:[] |> Result.get_ok in
    let keep ~now:_ ~observed:_ = Ok Owner.Keep_retry_wait in
    let wait ~now ~observed:_ =
      if now < 100. then Ok Owner.Keep_retry_wait
      else
        let next_wait ~now ~observed:_ =
          if now < 200. then Ok Owner.Keep_retry_wait
          else Ok (Owner.Update_retry_wait {replacement=retry (Some 300.); next_wait=keep})
        in
        Ok (Owner.Update_retry_wait
          {replacement=retry (if extend then Some 200. else None); next_wait})
    in
    Owner.defer_direct_runtime_retry ~retry_wait:wait owner ~operation_id:id
      ~execution_digest:row.execution_digest ~continuation:(retry (Some 100.)) |> owner_ok |> ignore in
  let a = operation_id "kmsg-recover-a" and b = operation_id "kmsg-recover-b" in
  defer a true; defer b false;
  now := 100.;
  let module Fault = Keeper_chat_operation_store.For_testing in
  Fun.protect ~finally:Fault.clear_commit_fault (fun () ->
    Fault.fail_next_commit (if after_commit then Fail_after_commit else Fail_before_commit);
    match Owner.claim_next_operation owner with
    | Error _ -> ()
    | Ok _ -> fail "uncertain claim reported success");
  now := 101.;
  let claimed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "the released peer wins" true (Chat_operation.Operation_id.equal b claimed.operation_id);
  let observed = Owner.direct_runtime_retry owner ~operation_id:b |> owner_ok |> Option.get in
  Owner.resume_direct_runtime_retry owner ~operation_id:b ~observed |> owner_ok;
  ignore (Owner.succeed_running_operation owner ~operation_id:b ~outcome_ref:"peer" |> owner_ok);
  now := 200.;
  check bool "recovered callback extends the wait a second time" true
    (Owner.claim_next_operation owner |> owner_ok = None);
  check (option (float 0.)) "the second extension is durable" (Some 300.)
    (Owner.operation_projection owner).next_runtime_retry_wake;
  now := 300.;
  let resumed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "original runs after the second deadline" true
    (Chat_operation.Operation_id.equal resumed.operation_id a)
;;

let test_retry_read_failure_recovers_and_rearms_after_deadline () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  let now = ref 42.0 in
  let ready = ref false in
  let failed_at = ref None in
  let resumed, resolve_resumed = Eio.Promise.create () in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let executor ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation = claim () |> owner_ok |> Option.get in
    let observed = Owner.direct_runtime_retry owner
      ~operation_id:operation.Chat_operation.operation_id |> owner_ok |> Option.get in
    Owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id ~observed |> owner_ok;
    Eio.Promise.resolve resolve_resumed (operation.operation_id, Eio.Time.now env#clock);
    Owner.Operation_succeeded {outcome_ref="recovered-retry-completed"}
  in
  let owner = start_owner_with_executor_ready ~now:(fun () -> !now)
      ~operation_ready:(fun ~keeper_name:_ -> !ready) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some executor) ~keeper_name:"retry-read-recovery"
      ~initial_meta:(Some (make_meta "retry-read-recovery")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let operation_id = operation_id "kmsg-retry-read-recovery" in
  Owner.submit_operation owner ~operation_id ~source:operation_source
    ~input:(operation_input "resume after store recovery") |> owner_ok |> ignore;
  let operation = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "retry-read-recovery" |> Result.get_ok)
    ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "owned retry checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.) ~checkpoint
    ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
    ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let retry_wait ~now:_ ~observed:_ = Ok Owner.Keep_retry_wait in
  Owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  Owner.For_testing.observe_state_changes ~sw (fun () ->
    if (Owner.operation_projection owner).store_unavailable && Option.is_none !failed_at then (
      failed_at := Some (Eio.Time.now env#clock);
      (* The cached retry deadline expires during the failed observation.
         Recovery must still wait a positive interval instead of busy looping. *)
      now := 100.));
  Eio.Switch.on_release sw Keeper_chat_operation_store.For_testing.clear_runtime_retry_read_fault;
  ready := true;
  Keeper_chat_operation_store.For_testing.fail_next_runtime_retry_read ();
  let interval = (Env_config_keeper.KeeperKeepalive.sleep_chunk_sec ()) in
  let actual, resumed_at = Eio.Time.with_timeout_exn env#clock (4. *. interval +. 2.)
    (fun () -> Eio.Promise.await resumed) in
  check bool "same original operation resumes without an external wake" true
    (Chat_operation.Operation_id.equal operation_id actual);
  (match !failed_at with
   | None -> fail "the retry read failure was not observed"
   | Some failed_at -> check bool "failed observation rearms with a positive interval" true
       (resumed_at -. failed_at >= interval))
;;

let test_cooling_retry_rearms_earliest ~earlier_added_second () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let ready = ref false in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let resumed, resolve_resumed = Eio.Promise.create () in
  let executor ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation = claim () |> owner_ok |> Option.get in
    let observed = Owner.direct_runtime_retry owner
      ~operation_id:operation.Chat_operation.operation_id |> owner_ok |> Option.get in
    Owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id ~observed |> owner_ok;
    Eio.Promise.resolve resolve_resumed (operation.operation_id, Eio.Time.now clock);
    Owner.Operation_succeeded {outcome_ref="earliest-retry-completed"}
  in
  let owner = start_owner_with_executor_ready ~now:(fun () -> Eio.Time.now clock)
    ~operation_ready:(fun ~keeper_name:_ -> !ready) ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_executor:(Some executor) ~keeper_name:"earliest-retry"
    ~initial_meta:(Some (make_meta "earliest-retry")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let interval = Env_config_keeper.KeeperKeepalive.sleep_chunk_sec () in
  let earlier = interval /. 4. and later = interval *. 2. in
  let first = operation_id "kmsg-earliest-first" and second = operation_id "kmsg-earliest-second" in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string "earliest-retry" |> Result.get_ok)
    ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "earliest retry checkpoint") |> Result.get_ok in
  let defer operation_id deadline =
    Owner.submit_operation owner ~operation_id ~source:operation_source
      ~input:(operation_input "preserve this retry") |> owner_ok |> ignore;
    let claimed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
    check bool "fixture claims its own original input" true
      (Chat_operation.Operation_id.equal operation_id claimed.operation_id);
    let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some deadline)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
    Owner.defer_direct_runtime_retry owner ~operation_id
      ~execution_digest:claimed.execution_digest ~continuation |> owner_ok |> ignore
  in
  defer first (if earlier_added_second then later else earlier);
  defer second (if earlier_added_second then earlier else later);
  ready := true;
  Eio_mock.Clock.advance clock;
  let actual, at = Eio.Time.with_timeout_exn env#clock 2. (fun () -> Eio.Promise.await resumed) in
  let expected = if earlier_added_second then second else first in
  Printf.printf "retry_wake earlier_added_second=%b due=%.6f resumed=%.6f operation=%s\n%!"
    earlier_added_second earlier at (Chat_operation.Operation_id.to_string actual);
  check bool "earliest original input starts" true (Chat_operation.Operation_id.equal expected actual);
  check (float 0.) "wakes exactly at earliest deadline in controlled clock" earlier at
;;

let test_retry_deadline_crossing_automatically_wakes () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  let ready = ref false in
  let reads_before_deadline = ref None in
  let now () =
    match !reads_before_deadline with
    | None -> 42.0
    | Some remaining when remaining > 0 ->
      reads_before_deadline := Some (remaining - 1);
      42.0
    | Some _ -> 100.0
  in
  let resumed, resolve_resumed = Eio.Promise.create () in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let executor ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation = claim () |> owner_ok |> Option.get in
    let observed = Owner.direct_runtime_retry owner
        ~operation_id:operation.Chat_operation.operation_id |> owner_ok |> Option.get in
    Owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id
      ~observed |> owner_ok;
    Eio.Promise.resolve resolve_resumed operation.operation_id;
    Owner.Operation_succeeded { outcome_ref = "deadline-crossing-completed" }
  in
  let owner = start_owner_with_executor_ready ~now
      ~operation_ready:(fun ~keeper_name:_ -> !ready) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some executor) ~keeper_name:"deadline-crossing"
      ~initial_meta:(Some (make_meta "deadline-crossing")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let operation_id = operation_id "kmsg-deadline-crossing" in
  Owner.submit_operation owner ~operation_id ~source:operation_source
    ~input:(operation_input "resume when ready") |> owner_ok |> ignore;
  let operation = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "deadline-crossing" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "deadline checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.0)
      ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  ready := true;
  (* Defer writes at 42, then projects at 42. The clock crosses the deadline
     before re-arming. A second scan at 100 would lose this wake entirely. *)
  reads_before_deadline := Some 2;
  Owner.defer_direct_runtime_retry owner ~operation_id
    ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
  let actual = Eio.Time.with_timeout_exn env#clock 2.0 (fun () ->
      Eio.Promise.await resumed) in
  check bool "automatic wake claims the original operation" true
    (Chat_operation.Operation_id.equal operation_id actual)
;;

let test_runtime_deferred_child_keeps_same_operation_and_drains () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner_p, resolve_owner = Eio.Promise.create () in
  let settled, resolve_settled = Eio.Promise.create () in
  let replay, resolve_replay = Eio.Promise.create () in
  let attempts = ref [] in
  let source = `Assoc ["kind", `String "keeper"; "asked_by", `String "requester"] in
  let input = `Assoc ["message", `String "finish the original task";
    "task_id", `String "original-task"; "attachments", `List [`String "original-attachment"];
    "turn_instructions", `String "retain original context"] in
  let input = Keeper_chat_operation.canonical_json input |> Result.get_ok in
  let source = Keeper_chat_operation.canonical_json source |> Result.get_ok in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "trace-direct-resume" |> Result.get_ok)
      ~turn_count:3 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "owner fixture checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:None ~checkpoint
      ~assignment_id:"frozen-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "same-operation continuation disappeared" in
    check (option json) "original input survives each claim" (Some input) operation.input;
    check json "original channel survives each claim" source operation.source;
    attempts := operation.operation_id :: !attempts;
    match owner_ok (Owner.direct_runtime_retry owner ~operation_id:operation.operation_id) with
    | None ->
      ignore (owner_ok (Owner.defer_direct_runtime_retry owner
        ~operation_id:operation.operation_id ~execution_digest:operation.execution_digest ~continuation));
      Eio.Promise.resolve resolve_replay (claim ());
      Owner.Operation_deferred
    | Some observed ->
      check bool "frozen alternate runtime survives" true
        (Keeper_semantic_execution.equal_runtime_retry continuation observed);
      owner_ok (Owner.resume_direct_runtime_retry owner ~operation_id:operation.operation_id ~observed);
      Owner.Operation_succeeded {outcome_ref="alternate-runtime-completed"}
  in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution =
    match execution with
    | Owner.Operation_deferred -> ()
    | Owner.Operation_succeeded _ -> Eio.Promise.resolve resolve_settled ()
    | Owner.Operation_failed {detail; _} -> fail detail in
  let owner = start_owner_with_executor ~on_execution_settled ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:"direct-resume"
      ~initial_meta:(Some (make_meta "direct-resume")) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let id = operation_id "kmsg-direct-runtime-resume" in
  ignore (owner_ok (Owner.submit_operation owner ~operation_id:id ~source ~input));
  check bool "a deferred child cannot reclaim its own continuation" true
    (owner_ok (Eio.Promise.await replay) = None);
  Eio.Promise.await settled;
  check int "deferred and completed children" 2 (List.length !attempts);
  check bool "both children claim the same original operation" true
    (List.for_all (Chat_operation.Operation_id.equal id) !attempts);
  let operation = match owner_ok (Owner.exact_operation owner id) with
    | Some operation -> operation | None -> fail "completed operation disappeared" in
  match operation.state with
  | Chat_operation.Succeeded {outcome_ref; _} ->
    check string "alternate result owns completion" "alternate-runtime-completed" outcome_ref
  | Chat_operation.Queued | Chat_operation.Running _ | Chat_operation.Failed _ | Chat_operation.Cancelled _ ->
    fail "same direct operation did not complete"
;;

let test_only_current_chat_child_can_claim use_retired =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let old_claim = ref None in
  let started, start = Eio.Promise.create () in
  let release, resume = Eio.Promise.create () in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    (match !old_claim with
     | None -> old_claim := Some claim
     | Some _ -> Eio.Promise.resolve start (); Eio.Promise.await release);
    match claim () with
    | Ok (Some _) -> Owner.Operation_succeeded {outcome_ref="current-chat-child"}
    | Ok None | Error _ ->
      Owner.Operation_failed {kind=Chat_operation.No_queued_operation;
        detail="lost the selected row";issue = None; outcome_ref=None}
  in
  let name = if use_retired then "retired-chat-child" else "manual-chat-claim" in
  let owner =
    start_owner_with_executor ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok in
  let submit label =
    let id = operation_id label in
    Owner.submit_operation owner ~operation_id:id ~source:operation_source
      ~input:(operation_input label) |> owner_ok |> ignore;
    id in
  let first = submit "kmsg-owner-first-executor" in
  ignore (await_terminal owner first 1_000);
  let second = submit "kmsg-owner-second-executor" in
  Eio.Promise.await started;
  let outside = if use_retired then (Option.get !old_claim) ()
    else Owner.claim_next_operation owner in
  let before = Owner.operation_projection owner in
  Eio.Promise.resolve resume ();
  check bool "outside claim refused" true (owner_ok outside = None);
  check bool "no row left running for the wrong child" true
    (before.running_operation_id = None && before.has_claimable_queued);
  let settled = await_terminal owner second 1_000 in
  check bool "selected child completed the original" true
    (match settled.state with Chat_operation.Succeeded _ -> true | _ -> false)
;;

let test_operation_executor_claims_latest_input_and_drains_fifo () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let executor_started, resolve_executor_started = Eio.Promise.create () in
  let allow_first_claim, resolve_first_claim = Eio.Promise.create () in
  let seen_inputs = ref [] in
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    if !execution_count = 1
    then (
      Eio.Promise.resolve resolve_executor_started ();
      Eio.Promise.await allow_first_claim);
    match claim () with
    | Error error ->
      Owner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Owner.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None ->
      Owner.Operation_failed
        { kind = Chat_operation.No_queued_operation
        ; detail = "missing FIFO head"
        ; issue = None; outcome_ref = None
        }
    | Ok (Some (operation : Chat_operation.t)) ->
      seen_inputs := operation.input :: !seen_inputs;
      Owner.Operation_succeeded
        { outcome_ref =
            "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operation-executor"
         ~initial_meta:(Some (make_meta "operation-executor"))
         ())
  in
  let first_id = operation_id "kmsg-operation-executor-first" in
  let second_id = operation_id "kmsg-operation-executor-second" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id:first_id
          ~source:operation_source
          ~input:(operation_input "stale")));
  Eio.Promise.await executor_started;
  ignore
    (owner_ok
       (Owner.edit_queued_operation
          owner
          ~operation_id:first_id
          ~input:(operation_input "latest")));
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id:second_id
          ~source:operation_source
          ~input:(operation_input "second")));
  Eio.Promise.resolve resolve_first_claim ();
  let first = await_terminal owner first_id 1_000 in
  let second = await_terminal owner second_id 1_000 in
  (match first.state, second.state with
   | Chat_operation.Succeeded _, Chat_operation.Succeeded _ -> ()
   | _ -> fail "Owner executor did not terminalize both FIFO operations");
  check
    (list (option json))
    "claim observes edited input and then the next FIFO body"
    [ Some (operation_input "latest"); Some (operation_input "second") ]
    (List.rev !seen_inputs);
  check int "one child drains one operation at a time" 2 !execution_count
;;

let test_owner_coalesces_compatible_messages_and_preserves_other_conversations () =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let calls = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    if !calls = [] then (Eio.Promise.resolve resolve_started (); Eio.Promise.await release);
    match claim () with
    | Ok (Some operation) -> calls := operation :: !calls;
      Owner.Operation_succeeded { outcome_ref = "shared-turn" }
    | Ok None -> fail "no queued work"
    | Error error -> fail (Owner.error_to_string error) in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some execute) ~keeper_name:"batch-owner"
    ~initial_meta:(Some (make_meta "batch-owner")) ()) in
  let source actor thread =
    let continuation_channel = match Keeper_continuation_channel.dashboard ~thread_id:thread with
      | Ok channel -> channel | Error detail -> fail detail in
    match Keeper_chat_operation_payload.source_to_json ~submitted_by:actor ~thread_id:thread
      ~continuation_channel ~surface:Surface_ref.Agent ~channel:"" ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
      ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append with
    | Ok source -> source | Error detail -> fail detail in
  let payload message user_blocks = Keeper_chat_operation_payload.input_to_json
    ~message ~user_blocks ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let ids = List.map operation_id ["batch-one"; "batch-two"; "batch-other-actor"; "batch-other-thread"] in
  let submit index actor thread text blocks = ignore (owner_ok (Owner.submit_operation owner
    ~operation_id:(List.nth ids index) ~source:(source actor thread) ~input:(payload text blocks))) in
  let image = Keeper_multimodal_input.User_image (Url_ref {value="https://example.com/image.png"; mime_type=None}) in
  submit 0 "alice" "keeper:batch" "one" [image];
  Eio.Promise.await started;
  submit 1 "alice" "keeper:batch" "two" [];
  submit 2 "bob" "keeper:batch" "other actor" [];
  submit 3 "alice" "keeper:other" "other thread" [];
  Eio.Promise.resolve resolve_release ();
  List.iter (fun id -> ignore (await_terminal owner id 1_000)) ids;
  check int "one shared call plus separate actor and route" 3 (List.length !calls);
  let shared = List.hd (List.rev !calls) in
  let input = match shared.Chat_operation.input with
    | Some input -> (match Keeper_chat_operation_payload.input_of_json input with Ok input -> input | Error detail -> fail detail)
    | None -> fail "executor lost input" in
  check string "ordered text" "one\n\ntwo" input.message;
  check bool "mixed media and text preserve order" true (input.user_blocks = [User_text "one"; image; User_text "two"]);
  check int "each original request belongs to same execution" 2
    (List.length (owner_ok (Owner.batch_operations owner (List.nth ids 1))))
;;

let test_interactive_enter_preserves_queue_order_until_explicit_run_next () =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:None ~keeper_name:"interactive-fifo"
    ~initial_meta:(Some (make_meta "interactive-fifo")) ()) in
  let source actor =
    let thread_id = "keeper:interactive-fifo" in
    let continuation_channel = match Keeper_continuation_channel.dashboard ~thread_id with
      | Ok channel -> channel | Error detail -> fail detail in
    match Keeper_chat_operation_payload.source_to_json ~submitted_by:actor ~thread_id
      ~continuation_channel ~surface:Surface_ref.Agent ~channel:"" ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
      ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append with
    | Ok source -> source | Error detail -> fail detail in
  let older = operation_id "interactive-fifo-older" in
  let other = operation_id "interactive-fifo-other" in
  let newer = operation_id "interactive-fifo-newer" in
  let input message = Keeper_chat_operation_payload.input_to_json ~message
    ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let submit operation_id actor =
    ignore (owner_ok (Owner.submit_operation owner ~operation_id
      ~source:(source actor) ~input:(input "queued"))) in
  submit older "alice";
  submit other "bob";
  let _, receipt = owner_ok (Owner.submit_interactive_operation owner
    ~operation_id:newer ~source:(source "alice") ~input:(input "newer")
    ~intent:{control_token=Owner.chat_control_token owner; target=None}) in
  check bool "Enter is admitted without an interrupt" true
    (receipt.outcome = Owner.Applied && receipt.interrupt = None);
  let queue () =
    owner_ok (Owner.list_queued_operations owner ~after_sequence:None ~limit:10)
    |> List.map (fun (operation : Chat_operation.t) -> operation.operation_id)
  in
  check (list string) "new Enter stays behind every older producer"
    (List.map Chat_operation.Operation_id.to_string [older; other; newer])
    (List.map Chat_operation.Operation_id.to_string (queue ()));
  (match Owner.run_next_operation owner ~operation_id:newer ~observed:None with
   | Ok (Owner.Run_next_applied _) -> ()
   | Ok Owner.Run_next_paused | Error _ -> fail "explicit run-next was refused");
  check (list string) "explicit run-next moves only the selected message"
    (List.map Chat_operation.Operation_id.to_string [newer; older; other])
    (List.map Chat_operation.Operation_id.to_string (queue ()))
;;

let test_batch_member_interrupt_before_wire_binding ~interactive () =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let before_claim, mark_before_claim = Eio.Promise.create () in
  let release, release_claim = Eio.Promise.create () in
  let started = Eio.Stream.create 2 in
  let first_claim = ref true in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    if !first_claim then (first_claim := false; Eio.Promise.resolve mark_before_claim (); Eio.Promise.await release);
    let operation = match owner_ok (claim ()) with Some operation -> operation | None -> fail "no queued operation" in
    (* Deliberately publish no Run_started/Batch_bound wire event. The only
       authority available to interruption is the durable membership. *)
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Eio.Fiber.await_cancel () in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ())}
    ~operation_executor:(Some execute) ~keeper_name:"member-interrupt"
    ~initial_meta:(Some (make_meta "member-interrupt")) ()) in
  let thread_id = "keeper:member-interrupt" in
  let continuation_channel = match Keeper_continuation_channel.dashboard ~thread_id with
    | Ok channel -> channel | Error detail -> fail detail in
  let source = match Keeper_chat_operation_payload.source_to_json ~submitted_by:"alice" ~thread_id
      ~continuation_channel ~surface:Surface_ref.Agent ~channel:"" ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None ~external_message_id:None
      ~workspace_id:None ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append with
    | Ok source -> source | Error detail -> fail detail in
  let input message = Keeper_chat_operation_payload.input_to_json ~message ~user_blocks:[]
    ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let leader = operation_id "member-interrupt-leader" and follower = operation_id "member-interrupt-follower"
  and next = operation_id "member-interrupt-next" in
  ignore (owner_ok (Owner.submit_operation owner ~operation_id:leader ~source ~input:(input "first")));
  Eio.Promise.await before_claim;
  ignore (owner_ok (Owner.submit_operation owner ~operation_id:follower ~source ~input:(input "second")));
  Eio.Promise.resolve release_claim ();
  check bool "shared owner started" true (Chat_operation.Operation_id.equal leader (Eio.Stream.take started));
  if interactive then (
    let _, receipt = owner_ok (Owner.submit_interactive_operation owner ~operation_id:next ~source ~input:(input "next")
      ~intent:{control_token = Owner.chat_control_token owner; target = Some (Direct_operation follower)}) in
    check bool "interactive follower signal resolves durable owner" true
      (receipt.interrupt = Some Owner.Operation_interrupt_signalled))
  else (
    let receipt, _ = owner_ok (Owner.pause_and_interrupt owner (Direct_operation follower)) in
    (match receipt with Owner.Interrupt_result Operation_interrupt_signalled -> () | _ -> fail "follower Esc did not stop shared owner"));
  List.iter (fun id -> ignore (await_terminal owner id 1_000)) [leader; follower];
  if not interactive then (
    ignore (owner_ok (Owner.submit_operation owner ~operation_id:next ~source ~input:(input "next"))));
  check bool "independent successor started" true (Chat_operation.Operation_id.equal next (Eio.Stream.take started));
  let token = Owner.chat_control_token owner in
  let stale, after = owner_ok (Owner.pause_and_interrupt owner (Direct_operation follower)) in
  (match stale with Owner.Interrupt_result (Operation_not_current _) -> () | _ -> fail "settled member interrupted another execution");
  check string "stale member does not change control authority" token after;
  check bool "successor remains unpaused" false (Option.get (Owner.projection owner).meta).paused;
  ignore (owner_ok (Owner.pause_and_interrupt owner (Direct_operation next)));
  ignore (await_terminal owner next 1_000)
;;

let test_operation_executor_exception_is_terminal_and_next_runs () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    match claim () with
    | Error error ->
      Owner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Owner.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None -> failwith "missing FIFO head"
    | Ok (Some (operation : Chat_operation.t)) ->
      if !execution_count = 1
      then failwith "synthetic child exception"
      else
        Owner.Operation_succeeded
          { outcome_ref =
              "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
          }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operation-exception"
         ~initial_meta:(Some (make_meta "operation-exception"))
         ())
  in
  let first_id = operation_id "kmsg-operation-exception-first" in
  let second_id = operation_id "kmsg-operation-exception-second" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id:first_id
          ~source:operation_source
          ~input:(operation_input "first")));
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id:second_id
          ~source:operation_source
          ~input:(operation_input "second")));
  let first = await_terminal owner first_id 1_000 in
  let second = await_terminal owner second_id 1_000 in
  (match first.state with
   | Chat_operation.Failed { failure = { kind; detail; _ }; _ } ->
     check string
       "exception failure kind"
       "Turn_exception"
       (Chat_operation.failure_kind_to_string kind);
     check bool "exception detail is retained" true (String.length detail > 0)
   | _ -> fail "child exception did not fail the first operation");
  (match second.state with
   | Chat_operation.Succeeded _ -> ()
   | _ -> fail "child exception stopped the Owner FIFO drain");
  check int "child exception does not stop the actor" 2 !execution_count
;;

let test_operator_interrupt_settles_as_typed_cancel () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error ->
      Owner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Owner.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None -> failwith "missing FIFO head"
    | Ok (Some (_ : Chat_operation.t)) ->
      (* The interrupt route fails the turn switch with this exception; at
         the executor boundary it surfaces bare (#28810). It must settle as
         a typed operator cancellation, never as Turn_exception. *)
      raise Keeper_registry_types.Operator_interrupt
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operator-interrupt"
         ~initial_meta:(Some (make_meta "operator-interrupt"))
         ())
  in
  let operation_id = operation_id "kmsg-operator-interrupt" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "interrupt me")));
  let terminal = await_terminal owner operation_id 1_000 in
  match terminal.state with
  | Chat_operation.Failed { failure = { kind; detail; _ }; _ } ->
    check string
      "operator interrupt failure kind"
      "Turn_cancelled"
      (Chat_operation.failure_kind_to_string kind);
    check string
      "operator interrupt detail"
      Keeper_registry_types.operator_interrupt_detail
      detail
  | _ -> fail "operator interrupt did not settle the operation as failed"
;;

let test_exact_operation_interrupt_cannot_cancel_its_replacement () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 2 in
  let release_first, resolve_first = Eio.Promise.create () in
  let first_id = operation_id "kmsg-exact-interrupt-first" in
  let second_id = operation_id "kmsg-exact-interrupt-second" in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error -> fail (Owner.error_to_string error)
    | Ok None -> fail "exact-interrupt runner did not claim an operation"
    | Ok (Some operation) ->
        Eio.Stream.add started operation.Chat_operation.operation_id;
        if Chat_operation.Operation_id.equal operation.operation_id first_id
        then Eio.Promise.await release_first
        else Eio.Fiber.await_cancel ();
        Owner.Operation_succeeded { outcome_ref = "done" }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"exact-interrupt"
         ~initial_meta:(Some (make_meta "exact-interrupt"))
         ())
  in
  List.iter
    (fun operation_id ->
      ignore
        (owner_ok
           (Owner.submit_operation owner ~operation_id ~source:operation_source
              ~input:(operation_input "wait"))))
    [ first_id; second_id ];
  check bool "first operation started" true
    (Chat_operation.Operation_id.equal (Eio.Stream.take started) first_id);
  Eio.Promise.resolve resolve_first ();
  ignore (await_terminal owner first_id 1_000);
  check bool "replacement operation started" true
    (Chat_operation.Operation_id.equal (Eio.Stream.take started) second_id);
  let interrupt_operation operation_id =
    match fst (owner_ok (Owner.interrupt_turn owner (Owner.Direct_operation operation_id))) with
    | Owner.Interrupt_result result -> result
    | Owner.Pending_admission_paused -> fail "a running owner reported a paused pending admission"
  in
  (match interrupt_operation first_id with
   | Owner.Operation_not_current { running_operation_id = Some running } ->
       check bool "stale interrupt observes replacement identity" true
         (Chat_operation.Operation_id.equal running second_id)
   | Owner.Operation_interrupt_signalled ->
       fail "stale interrupt signalled the replacement operation"
   | Owner.Operation_not_current { running_operation_id = None } ->
       fail "replacement lost its running identity"
   | Owner.Operation_settling -> fail "a finished operation was reported as settling"
   | Owner.Operation_maintenance_running -> fail "a finished operation was reported as maintenance running"
   | Owner.Operation_slot_held_by_autonomous_turn -> fail "a finished operation was reported as held by an autonomous turn"
   | Owner.Operation_interrupt_failed detail -> fail detail);
  (match interrupt_operation second_id with
   | Owner.Operation_interrupt_signalled -> ()
   | Owner.Operation_not_current _ -> fail "exact replacement was not current"
   | Owner.Operation_settling -> fail "the running replacement was reported as settling"
   | Owner.Operation_maintenance_running -> fail "the running replacement was reported as maintenance running"
   | Owner.Operation_slot_held_by_autonomous_turn -> fail "the running replacement was reported as held by an autonomous turn"
   | Owner.Operation_interrupt_failed detail -> fail detail);
  let terminal = await_terminal owner second_id 1_000 in
  match terminal.state with
  | Chat_operation.Failed { failure = { kind; _ }; _ } ->
      check string "exact interrupt is a typed cancellation" "Turn_cancelled"
        (Chat_operation.failure_kind_to_string kind)
  | _ -> fail "exact interrupt did not settle the replacement as cancelled"
;;

(* Fixture-only deadline, never runtime policy: a regression in admission
   shows as a red assertion instead of a fixture that never returns. Bounded by
   the clock rather than by a yield count, because the Owner's child start path
   crosses systhreads (store reads and writes) that a yield loop spins past;
   CI expired 1_000 yields before the second input had claimed. *)
let fixture_start_deadline_s = 5.0
let slot_release_poll_s = 0.01

let next_started ~clock stream =
  try Eio.Time.with_timeout_exn clock fixture_start_deadline_s (fun () -> Eio.Stream.take stream)
  with Eio.Time.Timeout -> fail "no queued input started within the fixture deadline"
;;

let observed_token owner =
  match Owner.turn_in_flight owner with
  | Some (turn : Owner.turn_in_flight) -> turn.interrupt_token
  | None -> fail "no turn in flight to observe"
;;

let interrupt_turn ?expected_control_token owner target =
  match fst (owner_ok (Owner.interrupt_turn ?expected_control_token owner target)) with
  | Owner.Interrupt_result result -> result
  | Owner.Pending_admission_paused -> fail "expected interrupt result, got pending admission paused"
;;

(* The Owner loop releases the slot after a settle whose store commit runs in
   a systhread, so the wait has to let real time pass: a yield loop over an
   atomic spends its budget in microseconds, before that commit returns. *)
let await_slot_released ~clock owner =
  let rec loop () =
    if Option.is_some (Owner.turn_in_flight owner)
    then (
      Eio.Time.sleep clock slot_release_poll_s;
      loop ())
  in
  try Eio.Time.with_timeout_exn clock fixture_start_deadline_s loop with
  | Eio.Time.Timeout -> fail "the turn slot was not released within the fixture deadline"
;;

(* The autonomous lane's counterpart of [test_operator_interrupt_settles_as_typed_cancel]. The Owner
   interrupts by failing the child switch, so [Switch.run] raises after the
   body returns; before the translation in [run_autonomous_turn] that
   exception reached the keepalive fiber and the registry recorded a crash. *)
let test_autonomous_operator_interrupt_is_a_typed_outcome () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let child_started, resolve_child_started = Eio.Promise.create () in
  let caller_result = Eio.Stream.create 1 in
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"interrupted-autonomous-child"
         ~initial_meta:(Some (make_meta "interrupted-autonomous-child")))
  in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      Owner.run_autonomous_turn owner (fun () ->
        Eio.Promise.resolve resolve_child_started ();
        (* Mirrors the keepalive cycle: the body sees the interrupt at a
           cancellation point and returns normally anyway. *)
        try Eio.Fiber.await_cancel () with
        | exn when Keeper_registry_types.is_operator_interrupt exn -> ())
    in
    Eio.Stream.add caller_result result);
  Eio.Promise.await child_started;
  let token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Owner.Operation_interrupt_signalled -> ()
   | _ -> fail "interrupt was not signalled");
  (match Eio.Stream.take caller_result with
   | Ok `Interrupted -> ()
   | Ok (`Ran ()) -> fail "an interrupted autonomous turn reported success"
   | Ok (`Busy _) -> fail "an interrupted autonomous turn reported busy"
   | Error error -> fail ("interrupt surfaced as an error: " ^ Owner.error_to_string error));
  check bool "the interrupt releases the turn slot" true
    (Option.is_none (Owner.turn_in_flight owner));
  (match Owner.run_autonomous_turn owner (fun () -> 42) with
   | Ok (`Ran 42) -> ()
   | Ok (`Ran _) | Ok `Interrupted | Ok (`Busy _) | Error _ ->
     fail "the Owner did not admit the next autonomous turn")
;;

let test_chat_interrupt_cancels_the_turn_and_the_queue_continues () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 8 in
  let persisted = ref None in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Eio.Fiber.await_cancel ()
  in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun meta -> persisted := Some meta; Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some operation_executor) ~keeper_name:"chat-stop"
    ~initial_meta:(Some (make_meta "chat-stop")) ()) in
  let first = operation_id "stop-first" and second = operation_id "stop-second"
  and third = operation_id "stop-third" and fourth = operation_id "stop-fourth"
  and fifth = operation_id "stop-fifth" in
  List.iter (fun operation_id -> ignore (owner_ok (Owner.submit_operation owner
    ~operation_id ~source:operation_source ~input:(operation_input "wait"))))
    [first; second; third; fourth];
  check bool "first started" true
    (Chat_operation.Operation_id.equal first (next_started ~clock started));
  let first_token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = first_token }) with
   | Owner.Operation_interrupt_signalled -> () | _ -> fail "stop was not signalled");
  let terminal = await_terminal owner first 1_000 in
  (match terminal.state with
   | Chat_operation.Failed { failure = { kind; _ }; _ } ->
     check string "exact interrupt is a typed cancellation" "Turn_cancelled"
       (Chat_operation.failure_kind_to_string kind)
   | _ -> fail "exact interrupt did not settle the turn as cancelled");
  check bool "a chat stop writes no pause" false
    (Option.exists (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused) !persisted);
  check bool "the next queued input starts on its own" true
    (Chat_operation.Operation_id.equal second (next_started ~clock started));
  check bool "the successor carries its own token" false
    (Keeper_interrupt_token.equal first_token (observed_token owner));
  (match interrupt_turn owner (Observed_turn { interrupt_token = first_token }) with
   | Owner.Operation_not_current _ -> () | _ -> fail "a finished turn's token named its successor");
  (match interrupt_turn owner (Direct_operation first) with
   | Owner.Operation_not_current _ -> () | _ -> fail "settled execution was signalled");
  (* [third] is queued ahead of [fourth]; run-next puts [fourth] first and,
     given the observed turn's token, stops [second] in the same command. *)
  (match owner_ok (Owner.run_next_operation owner ~operation_id:fourth
                     ~observed:(Some (Observed_turn { interrupt_token = observed_token owner }))) with
   | Owner.Run_next_applied { signalled = true; interrupt_error = None } -> ()
   | Owner.Run_next_applied _ -> fail "run-next did not signal the observed turn"
   | Owner.Run_next_paused -> fail "run-next was refused without an operator pause");
  (match (await_terminal owner second 1_000).state with
   | Chat_operation.Failed { failure = { kind = Chat_operation.Turn_cancelled; _ }; _ } -> ()
   | _ -> fail "run-next did not settle the observed turn as cancelled");
  check bool "the prioritized input starts before the one queued ahead of it" true
    (Chat_operation.Operation_id.equal fourth (next_started ~clock started));
  (* Only an operator's explicit pause closes admission. *)
  ignore (owner_ok (Owner.apply_meta owner
    (Pause { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }; updated_at = "manual" })));
  (match Owner.run_autonomous_turn owner (fun () -> fail "paused autonomy ran") with
   | Ok (`Busy Owner.Admission_paused) -> () | _ -> fail "autonomy bypassed the operator pause");
  ignore (owner_ok (Owner.submit_operation owner
    ~operation_id:fifth ~source:operation_source ~input:(operation_input "wait")));
  (match Owner.run_next_operation owner ~operation_id:fifth ~observed:None with
   | Ok Owner.Run_next_paused -> () | _ -> fail "run-next bypassed the operator pause");
  (* Wind the fixture down. The fourth input still executes under the test
     switch, which cannot close around it; the operator pause keeps the third
     and fifth queued once it settles. *)
  (match interrupt_turn owner (Direct_operation fourth) with
   | Owner.Operation_interrupt_signalled -> () | _ -> fail "fourth stop was not signalled");
  ignore (await_terminal owner fourth 1_000);
  for _ = 1 to 10 do Eio.Fiber.yield () done;
  check bool "the operator pause keeps the queue closed after the stop" true
    (Option.is_none (Eio.Stream.take_nonblocking started))
;;

let test_interactive_admission_respects_stop_authority () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ())}
    ~operation_executor:None ~keeper_name:"interactive-admission"
    ~initial_meta:(Some (make_meta "interactive-admission")) ()) in
  let original_token = Owner.chat_control_token owner in
  let pause actor = ignore (owner_ok (Owner.apply_meta owner
    (Pause {reason = Keeper_latched_reason.Operator_paused {operator_actor = actor}; updated_at = "pause"}))) in
  let submit name token = owner_ok (Owner.submit_interactive_operation owner
    ~operation_id:(operation_id name) ~source:operation_source ~input:(operation_input name)
    ~intent:{control_token = token; target = None}) in
  let pending = operation_id "stop-target" in
  let _, stop_token = owner_ok (Owner.pause_and_interrupt ~expected_control_token:original_token owner (Direct_operation pending)) in
  check bool "accepted stop invalidates captured Enter" false (String.equal original_token stop_token);
  let admitted, stale = submit "interactive-before-stop" original_token in
  check bool "stale Enter is durably queued" false admitted.existing;
  check bool "stale Enter has no control effect" true (stale.outcome = Owner.Stale_control && not stale.resumed && stale.interrupt = None);
  check bool "stop does not pause admission" false (Option.get (Owner.projection owner).meta).paused;
  let _, applied = submit "interactive-after-stop" stop_token in
  check bool "new Enter applies with current authority" true (applied.outcome = Owner.Applied && not applied.resumed);
  check bool "admission preserves authority" true (String.equal stop_token applied.chat_control_token);
  let later_pending = operation_id "stop-later" in
  let _, later_stop = owner_ok (Owner.pause_and_interrupt ~expected_control_token:applied.chat_control_token owner (Direct_operation later_pending)) in
  let replay, receipt = submit "interactive-after-stop" later_stop in
  check bool "reconnect retains durable request" true replay.existing;
  check bool "reconnect preserves authority" true (receipt.outcome = Owner.Replayed && not receipt.resumed);
  check bool "replay preserves stop authority" true (String.equal later_stop (Owner.chat_control_token owner));
  pause Directive;
  let _, manual = submit "interactive-manual-pause" (Owner.chat_control_token owner) in
  check bool "Enter cannot release manual pause" true (manual.outcome = Owner.Paused && not manual.resumed);
  check bool "manual latch remains paused" true (Option.get (Owner.projection owner).meta).paused
;;

let test_stop_before_interactive_admission_retains_message () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let persisted = ref None in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun meta -> persisted := Some meta; Ok ()); remove = (fun _ -> Ok ())}
    ~operation_executor:None ~keeper_name:"stop-before-admission"
    ~initial_meta:(Some (make_meta "stop-before-admission")) ()) in
  let pending = operation_id "not-yet-admitted" in
  let captured = Owner.chat_control_token owner in
  let result, stopped = owner_ok (Owner.pause_and_interrupt ~expected_control_token:captured owner (Direct_operation pending)) in
  (match result with Owner.Pending_admission_paused -> () | _ -> fail "pending admission was not paused");
  check bool "pending stop does not write durable metadata" true (!persisted = None);
  check bool "pending stop invalidates earlier POST" false (String.equal captured stopped);
  check bool "stop does not invent a submitted operation" true (owner_ok (Owner.exact_operation owner pending) = None);
  let accepted, receipt = owner_ok (Owner.submit_interactive_operation owner ~operation_id:pending
    ~source:operation_source ~input:(operation_input "preserved input")
    ~intent:{control_token = captured; target = None}) in
  check bool "late POST is retained, not discarded" false accepted.existing;
  check bool "late POST cannot undo Esc" true (receipt.outcome = Owner.Stale_control && not receipt.resumed && receipt.interrupt = None);
  check bool "late POST stays queued" true (accepted.operation.state = Chat_operation.Queued);
  let refused, token = owner_ok (Owner.pause_and_interrupt ~expected_control_token:captured owner
    (Direct_operation (operation_id "other-pending"))) in
  (match refused with Owner.Interrupt_result (Operation_not_current _) -> () | _ -> fail "stale control paused another admission");
  check string "refused stop changes no authority" stopped token;
  let result, refreshed = owner_ok (Owner.pause_and_interrupt ~expected_control_token:stopped owner (Direct_operation pending)) in
  (match result with Owner.Pending_admission_paused -> () | _ -> fail "known queued request cannot be stopped");
  check bool "queued stop also advances authority" false (String.equal stopped refreshed)
;;

let test_pending_stop_cannot_pause_different_active_child () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun _ -> fail "pending stop mutated a different active turn"); remove = (fun _ -> Ok ())}
    ~operation_executor:(Some (fun ~sw:_ ~keeper_name:_ ~claim ->
      ignore (owner_ok (claim ())); Eio.Stream.add started (); Eio.Fiber.await_cancel ()))
    ~keeper_name:"different-active-admission" ~initial_meta:(Some (make_meta "different-active-admission")) ()) in
  ignore (owner_ok (Owner.submit_operation owner ~operation_id:(operation_id "active-other")
    ~source:operation_source ~input:(operation_input "working")));
  Eio.Stream.take started;
  let captured = Owner.chat_control_token owner in
  let result, token = owner_ok (Owner.pause_and_interrupt ~expected_control_token:captured owner
    (Direct_operation (operation_id "not-submitted"))) in
  (match result with Owner.Interrupt_result (Operation_not_current _) -> () | _ -> fail "unknown request affected active successor");
  check string "active successor keeps control token" captured token;
  check bool "active successor remains unpaused" false (Option.get (Owner.projection owner).meta).paused;
  (* The refusal deliberately leaves this child working. End only that fixture
     execution so the enclosing switch can finish after the assertions. *)
  ignore (interrupt_turn owner (Direct_operation (operation_id "active-other")));
  ignore (await_terminal owner (operation_id "active-other") 1_000)
;;

let test_stale_chat_interrupt_cannot_cancel_a_successor () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 4 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Eio.Fiber.await_cancel ()
  in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some operation_executor) ~keeper_name:"stale-chat-stop"
    ~initial_meta:(Some (make_meta "stale-chat-stop")) ()) in
  let first = operation_id "stale-first" and second = operation_id "stale-second" in
  List.iter (fun operation_id -> ignore (owner_ok (Owner.submit_operation owner
    ~operation_id ~source:operation_source ~input:(operation_input "wait")))) [first; second];
  check bool "first started" true
    (Chat_operation.Operation_id.equal first (next_started ~clock started));
  let stale = observed_token owner in
  (match interrupt_turn owner (Direct_operation first) with
   | Owner.Operation_interrupt_signalled -> () | _ -> fail "first stop was not signalled");
  ignore (await_terminal owner first 1_000);
  check bool "second started" true
    (Chat_operation.Operation_id.equal second (next_started ~clock started));
  (match interrupt_turn owner (Observed_turn { interrupt_token = stale }) with
   | Owner.Operation_not_current _ -> () | _ -> fail "stale token cancelled the successor");
  ignore (interrupt_turn owner (Direct_operation second));
  ignore (await_terminal owner second 1_000)
;;

(* Projection runs on the Owner after its durable commit. An interrupt queued
   while that callback is still running is processed after projection releases
   the actor and must not cancel the already accepted operation. *)
let test_chat_interrupt_during_settle_has_nothing_to_cancel () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let settling, mark_settling = Eio.Promise.create () in
  let release, allow_release = Eio.Promise.create () in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Owner.Operation_succeeded { outcome_ref = "ok" }
  in
  let runner =
    Owner.
      { ready = (fun ~keeper_name:_ -> true)
      ; execute = operation_executor
      ; on_execution_settled = (fun ~keeper_name:_ ~claimed_operation_id:_ ~operations ~execution:_ ->
          Eio.Promise.resolve mark_settling operations;
          Eio.Promise.await release)
      ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled
      }
  in
  let path = Filename.temp_file "keeper-owner-settle-stop-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () ->
    if Sys.file_exists path then Unix.unlink path);
  let owner = owner_ok (Owner.start ~base_path:(Filename.dirname path) ~sw
    ~keeper_name:"settle-stop"
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
    ~now:(fun () -> 42.0)
    ~operation_runner:(Some runner)
    ~initial_meta:(Some (make_meta "settle-stop"))) in
  let only = operation_id "settle-only" in
  ignore (owner_ok (Owner.submit_operation owner
    ~operation_id:only ~source:operation_source ~input:(operation_input "wait")));
  check bool "started" true
    (Chat_operation.Operation_id.equal only (next_started ~clock started));
  let token = observed_token owner in
  (match Eio.Promise.await settling with
   | [{ Chat_operation.state = Succeeded {outcome_ref="ok";_}; _ }] -> ()
   | _ -> fail "projection began before the accepted durable success");
  let interrupted, resolve_interrupted = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let observed = interrupt_turn owner (Observed_turn { interrupt_token = token }) in
    let direct = interrupt_turn owner (Direct_operation only) in
    Eio.Promise.resolve resolve_interrupted (observed, direct));
  Eio.Promise.resolve allow_release ();
  (match Eio.Promise.await interrupted with
   | Owner.Operation_not_current _, Owner.Operation_not_current _ -> ()
   | _ -> fail "an interrupt cancelled or retained the already settled execution");
  ignore (await_terminal owner only 1_000);
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Owner.Operation_not_current _ -> () | _ -> fail "a released slot reported settling");
  (match interrupt_turn owner (Direct_operation only) with
   | Owner.Operation_not_current _ -> () | _ -> fail "a settled operation reported settling")
;;

(* When the durable settle fails (a broken store), the slot is still released
   by the child's real teardown, even though the durable projection may still
   name the operation as running. A stop naming that operation id or the slot's
   former token must not report Operation_settling forever: both names are
   resolved against the slot itself, which is empty. *)
let test_chat_stop_after_a_failed_settle_names_nothing_current () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let owner_cell = ref None in
  let token_cell = ref None in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    (* The slot and its token are published before the child is forked, so
       the executor sees the token the client would have read. *)
    (match !owner_cell with
     | Some owner -> token_cell := Some (observed_token owner)
     | None -> fail "the executor ran before the owner was published");
    Eio.Stream.add started operation.Chat_operation.operation_id;
    (* The claim has committed; the next commit is this execution's settle. *)
    Keeper_chat_operation_store.For_testing.fail_next_commit
      Keeper_chat_operation_store.For_testing.Fail_before_commit;
    Owner.Operation_succeeded { outcome_ref = "never durable" }
  in
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
       let owner = owner_ok (start_owner_with_executor ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor) ~keeper_name:"failed-settle"
         ~initial_meta:(Some (make_meta "failed-settle")) ()) in
       owner_cell := Some owner;
       let only = operation_id "failed-settle-only" in
       ignore (owner_ok (Owner.submit_operation owner
         ~operation_id:only ~source:operation_source ~input:(operation_input "settle fails")));
       check bool "started" true
         (Chat_operation.Operation_id.equal only (next_started ~clock started));
       await_slot_released ~clock owner;
       let token = match !token_cell with
         | Some token -> token | None -> fail "the executor observed no token" in
       (match interrupt_turn owner (Direct_operation only) with
        | Owner.Operation_not_current { running_operation_id = Some running }
          when Chat_operation.Operation_id.equal running only -> ()
        | Owner.Operation_settling ->
          fail "a released slot was reported as settling from the durable projection alone"
        | _ -> fail "a failed settle's operation was not reported as not current");
       match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
       | Owner.Operation_not_current { running_operation_id = Some running }
         when Chat_operation.Operation_id.equal running only -> ()
       | _ -> fail "a released slot's token still named something")
;;

(* A maintenance run is an internal transaction (paused-work transfer,
   operator queue execute); its caller matches a value or a typed error, not
   an operator cancellation. The slot it holds carries a token like any other
   running turn, so the TUI offers Esc for it; the Owner answers and cancels
   nothing. *)
let test_background_maintenance_defers_to_queued_chat () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:None ~keeper_name:"maintenance-queued"
    ~initial_meta:(Some (make_meta "maintenance-queued")) ()) in
  ignore (owner_ok (Owner.submit_operation owner
    ~operation_id:(operation_id "maintenance-queued-op") ~source:operation_source
    ~input:(operation_input "user waiting")));
  (match Owner.run_maintenance_if_idle ~defer_to_chat:true owner
      (fun () -> fail "maintenance ran ahead of queued chat") with
   | Ok (`Busy _) -> ()
   | Ok (`Ran _) -> fail "background maintenance took the slot"
   | Error error -> fail (Owner.error_to_string error));
  (* Existing explicit maintenance remains usable for queue operations. *)
  match Owner.run_maintenance_if_idle owner (fun () -> 7) with
  | Ok (`Ran 7) -> ()
  | _ -> fail "explicit maintenance no longer admits its transaction"
;;

let test_chat_stop_leaves_a_maintenance_run_alone () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:None ~keeper_name:"maintenance-stop"
    ~initial_meta:(Some (make_meta "maintenance-stop")) ()) in
  let started, mark_started = Eio.Promise.create () in
  let release, allow_release = Eio.Promise.create () in
  let outcome = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add outcome
      (Owner.run_maintenance_if_idle owner (fun () ->
         Eio.Promise.resolve mark_started ();
         Eio.Promise.await release;
         "transaction committed")));
  Eio.Promise.await started;
  (match Owner.turn_in_flight owner with
   | Some { lane = Owner.Maintenance; _ } -> ()
   | _ -> fail "the maintenance run does not hold the slot");
  let token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Owner.Operation_maintenance_running -> ()
   | _ -> fail "a chat stop reached a maintenance run");
  (match interrupt_turn owner (Direct_operation (operation_id "maintenance-stop-op")) with
   | Owner.Operation_not_current _ -> ()
   | _ -> fail "an operation id named a maintenance slot");
  Eio.Promise.resolve allow_release ();
  (match Eio.Stream.take outcome with
   | Ok (`Ran "transaction committed") -> ()
   | Ok (`Ran _) | Ok (`Busy _) -> fail "the maintenance run did not complete as it would have"
   | Error error -> fail (Owner.error_to_string error));
  check bool "the slot is released after the run" true (Option.is_none (Owner.turn_in_flight owner))
;;

(* Esc pressed again while the first stop is still tearing the child down
   signals again: the handle is published until the execution returns, and
   failing an already failed switch is not an error. *)
let test_second_stop_during_teardown_still_signals () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let tearing_down, mark_tearing_down = Eio.Promise.create () in
  let release, allow_release = Eio.Promise.create () in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    (try Eio.Fiber.await_cancel () with
     | Eio.Cancel.Cancelled _ ->
       Eio.Cancel.protect (fun () ->
         Eio.Promise.resolve mark_tearing_down ();
         Eio.Promise.await release));
    Owner.Operation_failed
      { kind = Chat_operation.Turn_cancelled
      ; detail = Keeper_registry_types.operator_interrupt_detail
      ; issue = None; outcome_ref = None
      }
  in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some operation_executor) ~keeper_name:"second-stop"
    ~initial_meta:(Some (make_meta "second-stop")) ()) in
  let only = operation_id "second-stop-only" in
  ignore (owner_ok (Owner.submit_operation owner
    ~operation_id:only ~source:operation_source ~input:(operation_input "wait")));
  check bool "started" true (Chat_operation.Operation_id.equal only (next_started ~clock started));
  let token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Owner.Operation_interrupt_signalled -> () | _ -> fail "first stop was not signalled");
  Eio.Promise.await tearing_down;
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Owner.Operation_interrupt_signalled -> () | _ -> fail "second stop during teardown was refused");
  Eio.Promise.resolve allow_release ();
  (match (await_terminal owner only 1_000).state with
   | Chat_operation.Failed { failure = { kind = Chat_operation.Turn_cancelled; _ }; _ } -> ()
   | _ -> fail "the twice-stopped turn did not settle as cancelled")
;;

let run_observed_control_with_request_owned_stalled_http ~interactive =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun outer ->
  let socket = Eio.Net.listen env#net ~sw:outer ~reuse_addr:false ~backlog:1
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port | `Unix _ -> fail "expected TCP listener" in
  let release_server, unblock_server = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw:outer (fun () ->
    Eio.Switch.run (fun sw ->
      let flow, _ = Eio.Net.accept ~sw socket in
      let reader = Eio.Buf_read.of_flow ~max_size:8192 flow in
      let rec headers () = match Eio.Buf_read.line reader with
        | "" | "\r" -> () | _ -> headers () in
      headers ();
      Eio.Flow.copy_string
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n" flow;
      Eio.Promise.await release_server);
    `Stop_daemon);
  let body_started, mark_body_started = Eio.Promise.create () in
  let http_cancelled, mark_http_cancelled = Eio.Promise.create () in
  let turn_ready, mark_turn_ready = Eio.Promise.create () in
  let successor_started = ref false in
  let first = operation_id "observed-stop-http" in
  let queued = operation_id "observed-stop-queued" in
  let operation_executor ~sw ~keeper_name:_ ~claim =
    let operation : Chat_operation.t = match owner_ok (claim ()) with Some value -> value | None -> fail "no claim" in
    if not (Chat_operation.Operation_id.equal operation.operation_id first) then (
      check bool "only interactive Enter admits successor" true interactive;
      check bool "intended message consumed" true (Chat_operation.Operation_id.equal operation.operation_id queued);
      successor_started := true;
      Owner.Operation_succeeded {outcome_ref="new-answer"})
    else (
    (* This HTTP task belongs to the enclosing request, not the inner model
       switch. The fixture stalls on an actual body read, not a timer in f. *)
    Eio.Fiber.fork ~sw (fun () ->
      try
        ignore (Llm_provider.Http_client.with_post_stream ~net:env#net
          ~url:(Printf.sprintf "http://127.0.0.1:%d/stream" port)
          ~headers:[] ~body:"" ~f:(fun ~pre_header_elapsed_s:_ reader ->
            Eio.Promise.resolve mark_body_started ();
            ignore (Eio.Buf_read.line reader)) ())
      with Eio.Cancel.Cancelled _ as exn ->
        Eio.Promise.resolve mark_http_cancelled ();
        raise exn);
    (* The inner agent switch is not a stop handle; the Owner's token is. *)
    (try Eio.Switch.run (fun _inner ->
      Eio.Promise.resolve mark_turn_ready ();
      Eio.Fiber.await_cancel ())
     with exn when Keeper_registry_types.is_operator_interrupt exn -> ());
    (* Mirror execute_keeper_stream_tool_streaming: an inner interruption can
       become a returned failure while the outer request waits for children. *)
    Owner.Operation_failed {kind=Chat_operation.Turn_cancelled;
      detail=Keeper_registry_types.operator_interrupt_detail;issue = None; outcome_ref=None})
  in
  let owner = owner_ok (start_owner_with_executor ~sw:outer
    ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
    ~operation_executor:(Some operation_executor) ~keeper_name:"observed-http"
    ~initial_meta:(Some (make_meta "observed-http")) ()) in
  ignore (owner_ok (Owner.submit_operation owner
    ~operation_id:first ~source:operation_source ~input:(operation_input "wait")));
  Eio.Promise.await turn_ready;
  Eio.Promise.await body_started;
  if interactive then (
    let acceptance, receipt = owner_ok (Owner.submit_interactive_operation owner
      ~operation_id:queued ~source:operation_source ~input:(operation_input "new question")
      ~intent:{control_token=Owner.chat_control_token owner;
        target=Some (Observed_turn { interrupt_token = observed_token owner })}) in
    check bool "Enter persists a new operation" false acceptance.existing;
    check bool "Enter signals the exact running owner" true
      (receipt.outcome=Owner.Applied
       && receipt.interrupt = Some Owner.Operation_interrupt_signalled && not receipt.resumed);
    check bool "Enter leaves consumption open" false (Option.get (Owner.projection owner).meta).paused)
  else
    (match fst (owner_ok (Owner.pause_and_interrupt owner (Observed_turn { interrupt_token = observed_token owner }))) with
     | Owner.Interrupt_result Operation_interrupt_signalled -> () | _ -> fail "observed turn was not stopped");
  let cancelled = Eio.Fiber.first
    (fun () -> Eio.Promise.await http_cancelled; true)
    (fun () -> Eio.Time.sleep env#clock 2.0; false) in
  (* Always release the peer on regression, so a failed assertion cannot hang
     switch teardown. This deadline is fixture-only, never runtime policy. *)
  Eio.Promise.resolve unblock_server ();
  ignore (await_terminal owner first 1_000);
  check bool "observed control reaches request-owned HTTP read" true cancelled;
  if interactive then (
    let operation = await_terminal owner queued 1_000 in
    check bool "Enter consumes the new message without run-next" true !successor_started;
    match operation.Chat_operation.state with
    | Chat_operation.Succeeded _ -> ()
    | _ -> fail "interactive successor did not answer");
  check bool "real teardown releases owner slot" true (Owner.turn_in_flight owner = None);
  check int "queue is settled" 0 (Owner.operation_projection owner).queued_count
;;

let test_observed_stop_cancels_request_owned_stalled_http () =
  run_observed_control_with_request_owned_stalled_http ~interactive:false
;;

let test_interactive_enter_replaces_request_owned_stalled_http () =
  run_observed_control_with_request_owned_stalled_http ~interactive:true
;;

let test_is_operator_interrupt_unwraps_every_shape () =
  let interrupt = Keeper_registry_types.Operator_interrupt in
  let bt = Printexc.get_callstack 0 in
  let is = Keeper_registry_types.is_operator_interrupt in
  check bool "bare" true (is interrupt);
  check bool "cancelled-wrapped" true (is (Eio.Cancel.Cancelled interrupt));
  check bool "finally over cancelled" true
    (is (Stdlib.Fun.Finally_raised (Eio.Cancel.Cancelled interrupt)));
  check bool "multiple of interrupt shapes" true
    (is
       (Eio.Exn.Multiple
          [ (interrupt, bt); (Eio.Cancel.Cancelled interrupt, bt) ]));
  check bool "multiple with a real error keeps crash classification" false
    (is (Eio.Exn.Multiple [ (interrupt, bt); (Failure "real crash", bt) ]));
  check bool "empty multiple is not an interrupt" false
    (is (Eio.Exn.Multiple []));
  check bool "unrelated exception" false (is (Failure "boom"))
;;

let test_operator_interrupt_combined_shape_settles_as_typed_cancel () =
  (* #28868 review P1: Eio combines the switch failure with what cancelled
     fibers raise into [Multiple] (finalizers add [Finally_raised]). The
     wrapper ladder must classify the combined shape too. *)
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error ->
      Owner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Owner.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None -> failwith "missing FIFO head"
    | Ok (Some (_ : Chat_operation.t)) ->
      let bt = Printexc.get_callstack 0 in
      raise
        (Eio.Exn.Multiple
           [ (Eio.Cancel.Cancelled Keeper_registry_types.Operator_interrupt, bt)
           ; ( Stdlib.Fun.Finally_raised
                 (Eio.Cancel.Cancelled Keeper_registry_types.Operator_interrupt)
             , bt )
           ])
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operator-interrupt-combined"
         ~initial_meta:(Some (make_meta "operator-interrupt-combined"))
         ())
  in
  let operation_id = operation_id "kmsg-operator-interrupt-combined" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "interrupt me, combined")));
  let terminal = await_terminal owner operation_id 1_000 in
  match terminal.state with
  | Chat_operation.Failed { failure = { kind; detail; _ }; _ } ->
    check string
      "combined-shape failure kind"
      "Turn_cancelled"
      (Chat_operation.failure_kind_to_string kind);
    check string
      "combined-shape detail"
      Keeper_registry_types.operator_interrupt_detail
      detail
  | _ -> fail "combined-shape interrupt did not settle the operation as failed"
;;

let test_paused_owner_preserves_queue_until_resume () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    match claim () with
    | Error error -> fail (Owner.error_to_string error)
    | Ok None -> fail "resumed owner did not claim its queued operation"
    | Ok (Some (operation : Chat_operation.t)) ->
      Owner.Operation_succeeded
        { outcome_ref =
            "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"paused-operation"
         ~initial_meta:(Some (make_meta "paused-operation"))
         ())
  in
  ignore
    (owner_ok
       (Owner.apply_meta
          owner
          (Pause
             { reason =
                 Keeper_latched_reason.Operator_paused
                   { operator_actor = Keeper_latched_reason.Directive }
             ; updated_at = "paused"
             })));
  let operation_id = operation_id "kmsg-paused-operation" in
  let accepted =
    owner_ok
      (Owner.submit_operation
         owner
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "wait for resume"))
  in
  (match accepted.operation.state with
   | Chat_operation.Queued -> ()
   | state ->
     fail
       ("paused owner did not preserve Queued: "
        ^ Chat_operation.state_to_string state));
  Eio.Fiber.yield ();
  check int "paused owner starts no chat child" 0 !execution_count;
  ignore (owner_ok (Owner.apply_meta owner (Resume { updated_at = "resumed" })));
  let terminal = await_terminal owner operation_id 1_000 in
  (match terminal.state with
   | Chat_operation.Succeeded _ -> ()
   | state ->
     fail
       ("resume did not drain queued operation: "
        ^ Chat_operation.state_to_string state));
  check int "resume starts exactly one chat child" 1 !execution_count
;;

let test_pause_rechecks_pending_claim_admission () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let executor_started, resolve_executor_started = Eio.Promise.create () in
  let allow_claim, resolve_allow_claim = Eio.Promise.create () in
  let claim_returned, resolve_claim_returned = Eio.Promise.create () in
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    Eio.Promise.resolve resolve_executor_started ();
    Eio.Promise.await allow_claim;
    let result = claim () in
    Eio.Promise.resolve resolve_claim_returned ();
    match result with
    | Ok None ->
      Owner.Operation_failed
        { kind = Chat_operation.No_queued_operation
        ; detail = "pause closed chat-operation admission"
        ; issue = None; outcome_ref = None
        }
    | Ok (Some (operation : Chat_operation.t)) ->
      Owner.Operation_failed
        { kind = Chat_operation.Turn_exception
        ; detail =
            "paused owner incorrectly claimed "
            ^ Chat_operation.Operation_id.to_string operation.operation_id
        ; issue = None; outcome_ref = None
        }
    | Error error ->
      Owner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Owner.error_to_string error
        ; issue = None; outcome_ref = None
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"pause-pending-claim"
         ~initial_meta:(Some (make_meta "pause-pending-claim"))
         ())
  in
  let operation_id = operation_id "kmsg-pause-pending-claim" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "must remain queued")));
  Eio.Promise.await executor_started;
  ignore
    (owner_ok
       (Owner.apply_meta
          owner
          (Pause
             { reason =
                 Keeper_latched_reason.Operator_paused
                   { operator_actor = Keeper_latched_reason.Directive }
             ; updated_at = "paused-before-claim"
             })));
  Eio.Promise.resolve resolve_allow_claim ();
  Eio.Promise.await claim_returned;
  let observed = Option.get (owner_ok (Owner.exact_operation owner operation_id)) in
  (match observed.state with
   | Chat_operation.Queued -> ()
   | state ->
     fail
       ("pause allowed a pending child to claim: "
        ^ Chat_operation.state_to_string state));
  check int "pending child was admitted once before pause" 1 !execution_count
;;

let test_startup_requeues_exact_native_call () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-native-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) (fun () ->
    let operation_id = operation_id "kmsg-native-restart" in
    let seed = Keeper_chat_operation_store.open_or_create ~path |> Result.get_ok in
    ignore (Keeper_chat_operation_store.submit seed ~now:10. ~operation_id
      ~source:operation_source ~input:(operation_input "retain original native input") |> Result.get_ok);
    let operation = Keeper_chat_operation_store.claim_next seed ~now:11. |> Result.get_ok |> Option.get in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "native-owner-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "exact owner seed") |> Result.get_ok in
    let locator = Agent_core.Agent.execution_locator_of_yojson
      (`Assoc ["version", `Int 1; "run_id", `String "execution-run-native-owner"]) |> Result.get_ok in
    let call = Keeper_native_call.create
      ~call_id:"019a0010-1000-7000-8000-000000000010" ~runtime_id:"native.primary"
      ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
      ~seed_checkpoint:checkpoint ~locator |> Result.get_ok in
    Keeper_chat_operation_store.update_direct_native_call seed ~now:12. ~operation_id
      ~execution_digest:operation.execution_digest
      (Keeper_native_call.Bind {observed=Keeper_native_call.No_native_call; call}) |> Result.get_ok;
    Keeper_chat_operation_store.close seed |> Result.get_ok;
    Eio.Switch.run @@ fun sw ->
    let owner = Owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces") ~now:(fun () -> 20.) ~operation_runner:None
      ~keeper_name:"native-restart"
      ~initial_meta:(Some (make_meta "native-restart")) |> owner_ok in
    check int "witnessed native operation not interrupted" 0 (List.length (Owner.failed_operations_at_start owner));
    let writer label expected =
      match Owner.native_call_writer owner ~call_id:call.call_id |> owner_ok, expected with
      | Owner.Writer_exited, Owner.Writer_exited | Owner.Writer_unproven, Owner.Writer_unproven -> ()
      | Owner.Writer_exited, Owner.Writer_unproven | Owner.Writer_unproven, Owner.Writer_exited ->
        fail label in
    writer "a call settlement has not requeued is not proven exited" Owner.Writer_unproven;
    (* The Owner keeps an Active call Running until its journal has been read.
       A journal that holds no terminal puts the operation back in the queue. *)
    check int "a journal without a terminal interrupts nothing" 0
      (List.length (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_exited
         ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
    let resumed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
    check bool "Owner claims original operation" true (Chat_operation.Operation_id.equal operation_id resumed.operation_id);
    check bool "Owner preserves input" true (operation.input = resumed.input);
    let observed = Owner.direct_native_call owner ~operation_id |> owner_ok in
    check bool "Owner restores exact native witness" true
      (Keeper_native_call.equal_state observed (Keeper_native_call.Active call));
    writer "a call requeued after its writers exited answers Writer_exited" Owner.Writer_exited;
    Owner.bind_direct_native_call owner ~operation_id ~execution_digest:operation.execution_digest
      ~observed ~call |> owner_ok;
    writer "binding the resumed call makes this process its writer" Owner.Writer_unproven;
    let advanced_checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:checkpoint.trace_id ~turn_count:2
      ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "native progress after restart") |> Result.get_ok in
    Owner.checkpoint_direct_native_call owner ~operation_id ~execution_digest:operation.execution_digest
      ~call_id:call.call_id ~observed:checkpoint ~checkpoint:advanced_checkpoint |> owner_ok;
    (match Owner.checkpoint_direct_native_call owner ~operation_id
       ~execution_digest:operation.execution_digest ~call_id:call.call_id
       ~observed:checkpoint ~checkpoint:advanced_checkpoint with
     | Error (Owner.Operation_rejected (Keeper_chat_operation_store.Invalid_input _)) -> ()
     | Error error -> fail ("stale callback fenced Owner: " ^ Owner.error_to_string error)
     | Ok () -> fail "stale callback was accepted");
    (match Owner.direct_native_call owner ~operation_id |> owner_ok with
     | Keeper_native_call.Active current ->
       check bool "stale callback keeps committed checkpoint" true
         (Keeper_checkpoint_ref.equal current.checkpoint advanced_checkpoint)
     | _ -> fail "stale callback changed active native state");
    Owner.terminal_direct_native_call owner ~operation_id ~execution_digest:operation.execution_digest
      ~call_id:call.call_id ~disposition:{Agent_core.Agent.outcome=Agent_core.Agent.Terminal_succeeded;
        recovery=Agent_core.Agent.Retire} |> owner_ok;
    ignore (Owner.succeed_running_operation owner ~operation_id ~outcome_ref:"native-owner-receipt" |> owner_ok);
    check bool "Owner receipt retires native witness" true
      (Keeper_native_call.equal_state Keeper_native_call.No_native_call (Owner.direct_native_call owner ~operation_id |> owner_ok)))
;;

let test_startup_settlement_with_unproven_writers_keeps_calls_unproven () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-native-unproven-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) (fun () ->
    let operation_id = operation_id "kmsg-native-restart-unproven" in
    let seed = Keeper_chat_operation_store.open_or_create ~path |> Result.get_ok in
    ignore (Keeper_chat_operation_store.submit seed ~now:10. ~operation_id
      ~source:operation_source ~input:(operation_input "native input") |> Result.get_ok);
    let operation = Keeper_chat_operation_store.claim_next seed ~now:11. |> Result.get_ok |> Option.get in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "native-owner-unproven-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "unproven seed") |> Result.get_ok in
    let locator = Agent_core.Agent.execution_locator_of_yojson
      (`Assoc ["version", `Int 1; "run_id", `String "execution-run-native-unproven"]) |> Result.get_ok in
    let call = Keeper_native_call.create
      ~call_id:"019a0010-1000-7000-8000-000000000011" ~runtime_id:"native.primary"
      ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
      ~seed_checkpoint:checkpoint ~locator |> Result.get_ok in
    Keeper_chat_operation_store.update_direct_native_call seed ~now:12. ~operation_id
      ~execution_digest:operation.execution_digest
      (Keeper_native_call.Bind {observed=Keeper_native_call.No_native_call; call}) |> Result.get_ok;
    Keeper_chat_operation_store.close seed |> Result.get_ok;
    Eio.Switch.run @@ fun sw ->
    let owner = Owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 20.) ~operation_runner:None
      ~keeper_name:"native-restart-unproven"
      ~initial_meta:(Some (make_meta "native-restart-unproven")) |> owner_ok in
    check int "the call is requeued, not interrupted" 0
      (List.length (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_unproven
         ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
    let resumed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
    check bool "Owner claims the requeued operation" true
      (Chat_operation.Operation_id.equal operation_id resumed.operation_id);
    match Owner.native_call_writer owner ~call_id:call.call_id |> owner_ok with
    | Owner.Writer_unproven -> ()
    | Owner.Writer_exited -> fail "a pool that may share this process with the writer proved it exited")
;;

let with_native_restart_store name f =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file ("keeper-owner-" ^ name ^ "-") ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) (fun () -> f path)
;;

(* A store file as a process that died inside a native call leaves it: one
   claimed operation holding an Active call. [requeued] also runs the restart
   settlement of an earlier start, which found no journal terminal and put the
   operation back in the queue with its call still Active. *)
let seed_active_native_call ~path ~name ~call_id ~requeued =
  let operation_id = operation_id ("kmsg-" ^ name) in
  let seed = Keeper_chat_operation_store.open_or_create ~path |> Result.get_ok in
  ignore (Keeper_chat_operation_store.submit seed ~now:10. ~operation_id
    ~source:operation_source ~input:(operation_input "native input") |> Result.get_ok);
  let operation = Keeper_chat_operation_store.claim_next seed ~now:11. |> Result.get_ok |> Option.get in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
    ~trace_id:(Keeper_id.Trace_id.of_string (name ^ "-trace") |> Result.get_ok)
    ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes (name ^ " seed")) |> Result.get_ok in
  let locator = Agent_core.Agent.execution_locator_of_yojson
    (`Assoc ["version", `Int 1; "run_id", `String ("execution-run-" ^ name)]) |> Result.get_ok in
  let call = Keeper_native_call.create ~call_id ~runtime_id:"native.primary"
    ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
    ~seed_checkpoint:checkpoint ~locator |> Result.get_ok in
  Keeper_chat_operation_store.update_direct_native_call seed ~now:12. ~operation_id
    ~execution_digest:operation.execution_digest
    (Keeper_native_call.Bind {observed=Keeper_native_call.No_native_call; call}) |> Result.get_ok;
  if requeued then
    check int "the earlier restart interrupts nothing" 0
      (List.length (Keeper_chat_operation_store.settle_running_without_executor seed
         ~cause:Keeper_chat_operation_store.After_process_restart ~now:13. |> Result.get_ok));
  Keeper_chat_operation_store.close seed |> Result.get_ok;
  operation, call
;;

let start_restart_owner ~sw ~path ~name =
  Owner.start ~base_path:(Filename.dirname path) ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
    ~now:(fun () -> 20.) ~operation_runner:None
    ~keeper_name:name ~initial_meta:(Some (make_meta name)) |> owner_ok
;;

let check_native_call_writer owner (call : Keeper_native_call.t) label expected =
  match Owner.native_call_writer owner ~call_id:call.call_id |> owner_ok, expected with
  | Owner.Writer_exited, Owner.Writer_exited | Owner.Writer_unproven, Owner.Writer_unproven -> ()
  | Owner.Writer_exited, Owner.Writer_unproven | Owner.Writer_unproven, Owner.Writer_exited ->
    fail label
;;

(* Two restarts in a row. The first requeued the call and the server went down
   again before any claim, so the second start finds the operation Queued and
   its settlement has no Running row to read a journal for. *)
let test_startup_proves_the_writers_of_a_call_an_earlier_restart_requeued () =
  with_native_restart_store "requeued-twice" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"requeued-twice"
      ~call_id:"019a0010-1000-7000-8000-000000000012" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"requeued-twice" in
  check_native_call_writer owner call
    "an inherited call was proven before settlement" Owner.Writer_unproven;
  let journal_reads = ref 0 in
  check int "nothing was Running, so nothing is interrupted" 0
    (List.length (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> incr journal_reads; Ok None) |> owner_ok));
  check int "the journal of a Queued operation is not read again" 0 !journal_reads;
  check_native_call_writer owner call
    "a call still queued from an earlier restart was not proven exited" Owner.Writer_exited;
  let resumed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "Owner claims the requeued operation" true
    (Chat_operation.Operation_id.equal operation.operation_id resumed.operation_id);
  let observed = Owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok in
  Owner.bind_direct_native_call owner ~operation_id:operation.operation_id
    ~execution_digest:operation.execution_digest ~observed ~call |> owner_ok;
  check_native_call_writer owner call
    "binding the resumed call left it proven exited" Owner.Writer_unproven
;;

let test_startup_keeps_an_earlier_requeued_call_unproven_without_writer_evidence () =
  with_native_restart_store "requeued-unproven" @@ fun path ->
  let _operation, call = seed_active_native_call ~path ~name:"requeued-unproven"
      ~call_id:"019a0010-1000-7000-8000-000000000013" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"requeued-unproven" in
  check int "nothing is interrupted" 0
    (List.length (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_unproven
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  check_native_call_writer owner call
    "a pool that may share this process with the writer proved it exited" Owner.Writer_unproven
;;

(* The evidence covers calls no claim in this process has bound. A claim that
   binds an inherited call before the settlement completes keeps it unproven,
   whichever order the composition runs the two in. *)
let test_a_call_bound_before_settlement_stays_unproven () =
  with_native_restart_store "bound-before-settlement" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"bound-before-settlement"
      ~call_id:"019a0010-1000-7000-8000-000000000014" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"bound-before-settlement" in
  let resumed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "Owner claims the requeued operation" true
    (Chat_operation.Operation_id.equal operation.operation_id resumed.operation_id);
  let observed = Owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok in
  Owner.bind_direct_native_call owner ~operation_id:operation.operation_id
    ~execution_digest:operation.execution_digest ~observed ~call |> owner_ok;
  check int "the settlement has nothing to interrupt" 0
    (List.length (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  check_native_call_writer owner call
    "a call this process bound before settlement was admitted as exited" Owner.Writer_unproven
;;

(* The operator cancels an operation restart settlement put back in the queue.
   Its call is still Active and no child holds it. *)
let test_cancel_ends_an_operation_restart_settlement_requeued () =
  with_native_restart_store "cancel-requeued" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"cancel-requeued"
      ~call_id:"019a0010-1000-7000-8000-000000000015" ~requeued:false in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"cancel-requeued" in
  check int "a journal without a terminal interrupts nothing" 0
    (List.length (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  (match Owner.cancel_queued_operation owner operation.operation_id |> owner_ok with
   | { Chat_operation.state = Chat_operation.Cancelled _; _ } -> ()
   | cancelled ->
     fail ("the requeued operation is " ^ Chat_operation.state_to_string cancelled.state));
  (match Owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok with
   | Keeper_native_call.Terminal_unacknowledged (closed, disposition) ->
     check bool "the receipt names the cut-off call" true (Keeper_native_call.equal closed call);
     check bool "the call is closed as an unknown effect" true
       (disposition = Keeper_native_call.unknown_effect_disposition)
   | Keeper_native_call.No_native_call | Keeper_native_call.Active _ ->
     fail "the cancel left the call open or dropped its receipt");
  check bool "the cancelled operation is never claimed" true
    (Option.is_none (Owner.claim_next_operation owner |> owner_ok))
;;

(* The journal of an inherited call cannot be read. The operation ends there
   and the Keeper's next operation runs. *)
let test_restart_settlement_ends_an_operation_whose_journal_is_unreadable () =
  with_native_restart_store "unreadable-journal" @@ fun path ->
  let operation, call = seed_active_native_call ~path ~name:"unreadable-journal"
      ~call_id:"019a0010-1000-7000-8000-000000000016" ~requeued:false in
  Eio.Switch.run @@ fun sw ->
  let owner = start_restart_owner ~sw ~path ~name:"unreadable-journal" in
  let next = operation_id "kmsg-unreadable-journal-next" in
  ignore (owner_ok (Owner.submit_operation owner ~operation_id:next ~source:operation_source
    ~input:(operation_input "runs after the unread call")));
  (match Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_exited
           ~journal_terminal:(fun _ -> Error "journal unreadable") |> owner_ok with
   | [failed] ->
     check bool "the failed operation is the one whose journal was unreadable" true
       (Chat_operation.Operation_id.equal failed.operation_id operation.operation_id)
   | [] | _ :: _ :: _ -> fail "the settlement did not fail exactly the unread operation");
  (match (Option.get (owner_ok (Owner.exact_operation owner operation.operation_id))).state with
   | Chat_operation.Failed {failure={kind=Chat_operation.Interrupted_by_restart; _}; _} -> ()
   | state -> fail ("the unread operation is " ^ Chat_operation.state_to_string state));
  (match Owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok with
   | Keeper_native_call.Terminal_unacknowledged (closed, disposition) ->
     check bool "the receipt names the unread call" true (Keeper_native_call.equal closed call);
     check bool "the call is closed as an unknown effect" true
       (disposition = Keeper_native_call.unknown_effect_disposition)
   | Keeper_native_call.No_native_call | Keeper_native_call.Active _ ->
     fail "the unread call was left open");
  check_native_call_writer owner call
    "a closed call was admitted as resumable" Owner.Writer_unproven;
  let claimed = Owner.claim_next_operation owner |> owner_ok |> Option.get in
  check bool "the Keeper's next operation is claimed" true
    (Chat_operation.Operation_id.equal next claimed.operation_id)
;;

(* The claim of an operation a restart requeued fails before it binds the
   inherited call, as when that call's journal cannot be read. No restart is
   coming to resume the call in this process, so the Owner closes it as an
   unknown effect and ends the operation with the claim's own failure. The
   Keeper's next operation runs. *)
let test_a_failed_claim_closes_the_inherited_call_and_the_next_operation_runs () =
  Eio_main.run @@ fun env ->
  let path = Filename.temp_file "keeper-owner-failed-claim-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path) @@ fun () ->
  let operation, call = seed_active_native_call ~path ~name:"failed-claim"
      ~call_id:"019a0010-1000-7000-8000-000000000019" ~requeued:true in
  Eio.Switch.run @@ fun sw ->
  let owner_cell = ref None in
  let ready = ref false in
  let claims = Eio.Stream.create 2 in
  let writer_at_claim = ref None in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    match claim (), !owner_cell with
    | Ok (Some (claimed : Chat_operation.t)), Some owner ->
      Eio.Stream.add claims claimed.operation_id;
      if Chat_operation.Operation_id.equal claimed.operation_id operation.operation_id
      then (
        writer_at_claim := Some (Owner.native_call_writer owner ~call_id:call.call_id);
        Owner.Operation_failed
          { kind = Chat_operation.Turn_exception
          ; detail = "the inherited call's journal could not be read"
          ; issue = None; outcome_ref = None })
      else Owner.Operation_succeeded { outcome_ref = "next" }
    | Ok (Some _), None | Ok None, _ | Error _, _ ->
      Owner.Operation_failed
        { kind = Chat_operation.Store_unavailable; detail = "claim did not yield an operation"
        ; issue = None; outcome_ref = None }
  in
  let owner =
    Owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 20.)
      ~operation_runner:(Some Owner.{ ready = (fun ~keeper_name:_ -> !ready); execute
                                    ; on_execution_settled = noop_execution_settled
                                    ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled })
      ~keeper_name:"failed-claim"
      ~initial_meta:(Some (make_meta "failed-claim")) |> owner_ok in
  owner_cell := Some owner;
  check int "nothing was Running, so nothing is interrupted" 0
    (List.length (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_exited
       ~journal_terminal:(fun _ -> Ok None) |> owner_ok));
  let next = operation_id "kmsg-failed-claim-next" in
  ready := true;
  ignore (owner_ok (Owner.submit_operation owner ~operation_id:next ~source:operation_source
    ~input:(operation_input "runs after the failed claim")));
  let take what =
    try Eio.Time.with_timeout_exn env#clock fixture_start_deadline_s (fun () ->
      Eio.Stream.take claims)
    with Eio.Time.Timeout -> fail ("timed out waiting for " ^ what)
  in
  check bool "the requeued operation is claimed first" true
    (Chat_operation.Operation_id.equal operation.operation_id (take "the requeued claim"));
  check bool "the Keeper's next operation is claimed" true
    (Chat_operation.Operation_id.equal next (take "the next claim"));
  (match !writer_at_claim with
   | Some (Ok Owner.Writer_exited) -> ()
   | Some (Ok Owner.Writer_unproven) ->
     fail "the claim did not see the inherited call's writers as exited"
   | Some (Error error) -> fail (Owner.error_to_string error)
   | None -> fail "the claim did not ask for the inherited call's writer");
  (match (Option.get (owner_ok (Owner.exact_operation owner operation.operation_id))).state with
   | Chat_operation.Failed {failure={kind=Chat_operation.Turn_exception; _}; _} -> ()
   | state -> fail ("the failed claim left its operation " ^ Chat_operation.state_to_string state));
  (match Owner.direct_native_call owner ~operation_id:operation.operation_id |> owner_ok with
   | Keeper_native_call.Terminal_unacknowledged (closed, disposition) ->
     check bool "the receipt names the inherited call" true (Keeper_native_call.equal closed call);
     check bool "the call is closed as an unknown effect" true
       (disposition = Keeper_native_call.unknown_effect_disposition)
   | Keeper_native_call.No_native_call | Keeper_native_call.Active _ ->
     fail "the failed claim left the inherited call open")
;;

(* A durable Running row can have no child in this process: a restart keeps an
   inherited row Running until its journal is read, and a refused settle keeps
   one Running after the slot is released. An autonomous cycle may then hold
   the slot while the operation id still reads as running. The operation-id
   stop must not cancel that cycle; the observed-turn stop, which names the
   slot's own occupant, still does. *)
let test_operation_id_interrupt_leaves_an_autonomous_slot_holder_alone () =
  with_native_restart_store "autonomous-slot-holder" @@ fun path ->
  let operation, _call = seed_active_native_call ~path ~name:"autonomous-slot-holder"
      ~call_id:"019a0010-1000-7000-8000-000000000020" ~requeued:false in
  let stuck_id = operation.operation_id in
  Eio.Switch.run @@ fun sw ->
  (* No settlement reads the journal here, so the inherited row stays Running
     and no child of this process holds it. *)
  let owner = start_restart_owner ~sw ~path ~name:"autonomous-slot-holder" in
  (match (Owner.operation_projection owner).running_operation_id with
   | Some running ->
     check bool "the inherited row is running" true
       (Chat_operation.Operation_id.equal running stuck_id)
   | None -> fail "the inherited row is not running");
  check bool "no child holds the slot" true (Option.is_none (Owner.turn_in_flight owner));
  let autonomous_started, resolve_autonomous_started = Eio.Promise.create () in
  let release_autonomous, resolve_release_autonomous = Eio.Promise.create () in
  let autonomous_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add autonomous_result
      (Owner.run_autonomous_turn owner (fun () ->
         Eio.Promise.resolve resolve_autonomous_started ();
         try Eio.Promise.await release_autonomous; `Completed with
         | exn when Keeper_registry_types.is_operator_interrupt exn -> `Cancelled)));
  Eio.Promise.await autonomous_started;
  (match Owner.turn_in_flight owner with
   | Some { lane = Owner.Autonomous; _ } -> ()
   | Some { lane = Owner.Chat_operation | Owner.Maintenance; _ } | None ->
     fail "the autonomous cycle does not hold the slot");
  (match interrupt_turn owner (Owner.Direct_operation stuck_id) with
   | Owner.Operation_slot_held_by_autonomous_turn -> ()
   | Owner.Operation_interrupt_signalled -> fail "the operation id cancelled the autonomous cycle"
   | Owner.Operation_not_current _ | Owner.Operation_settling | Owner.Operation_maintenance_running
   | Owner.Operation_interrupt_failed _ ->
     fail "the operation id stop did not report the autonomous slot holder");
  check bool "the autonomous cycle keeps the slot" true
    (Option.is_some (Owner.turn_in_flight owner));
  (match fst (owner_ok (Owner.interrupt_turn owner
     (Owner.Observed_turn { interrupt_token = observed_token owner }))) with
   | Owner.Interrupt_result Owner.Operation_interrupt_signalled -> ()
   | Owner.Interrupt_result _ | Owner.Pending_admission_paused ->
     fail "the observed-turn stop no longer reaches the autonomous cycle");
  (match Eio.Stream.take autonomous_result with
   | Ok (`Ran `Cancelled) | Ok `Interrupted -> ()
   | Ok (`Ran `Completed) -> fail "the observed-turn stop did not cancel the cycle"
   | Ok (`Busy _) -> fail "the autonomous cycle was refused the slot"
   | Error error -> fail ("autonomous cycle failed: " ^ Owner.error_to_string error));
  Eio.Promise.resolve resolve_release_autonomous ()
;;

let restart_settlement_observations ~keeper_name ~since_seq =
  Log.Ring.recent ~since_seq ~module_filter:"Keeper" ()
  |> List.filter_map (fun (entry : Log.Ring.entry) ->
    match entry.keeper_name, entry.details with
    | Some name, `Assoc fields
      when String.equal name keeper_name
           && List.assoc_opt "event_kind" fields = Some (`String "keeper_restart_settlement") ->
      Some (entry.level, fields)
    | (Some _ | None), _ -> None)
;;

(* What a restart settlement did reaches the operator log as data: which
   operations went back to the queue, which ended, and how many journals could
   not be read. Routine entries stay below the level the log file keeps. *)
let test_restart_settlement_reports_what_it_did () =
  let observe ~name ~call_id ~journal_terminal =
    with_native_restart_store name @@ fun path ->
    let operation, _call = seed_active_native_call ~path ~name ~call_id ~requeued:false in
    Eio.Switch.run @@ fun sw ->
    let owner = start_restart_owner ~sw ~path ~name in
    let since_seq = (Log.Ring.bounds ()).total - 1 in
    ignore (Owner.complete_restart_settlement owner ~prior_writers:Owner.Prior_writers_exited
              ~journal_terminal |> owner_ok : Chat_operation.t list);
    match restart_settlement_observations ~keeper_name:name ~since_seq with
    | [level, fields] ->
      check bool "the observation is an Info entry" true (level = Log.Info);
      `String (Chat_operation.Operation_id.to_string operation.operation_id), fields
    | [] -> fail "the restart settlement left no observation"
    | _ :: _ :: _ -> fail "the restart settlement reported more than once"
  in
  let id, fields = observe ~name:"observe-requeued"
      ~call_id:"019a0010-1000-7000-8000-000000000017" ~journal_terminal:(fun _ -> Ok None) in
  check bool "a journal without a terminal is reported as requeued" true
    (List.assoc_opt "requeued" fields = Some (`List [id])
     && List.assoc_opt "failed" fields = Some (`List [])
     && List.assoc_opt "unreadable_journals" fields = Some (`Int 0));
  let id, fields = observe ~name:"observe-unreadable"
      ~call_id:"019a0010-1000-7000-8000-000000000018"
      ~journal_terminal:(fun _ -> Error "journal unreadable") in
  check bool "an unreadable journal is reported as failed and counted" true
    (List.assoc_opt "requeued" fields = Some (`List [])
     && List.assoc_opt "failed" fields = Some (`List [id])
     && List.assoc_opt "unreadable_journals" fields = Some (`Int 1))
;;

let test_startup_interrupts_running_without_requeue () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-restart-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path)
    (fun () ->
       let operation_id = operation_id "kmsg-interrupted-restart" in
       let seed =
         Keeper_chat_operation_store.open_or_create ~path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       Keeper_chat_operation_store.submit
         seed
         ~now:10.0
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "running at crash")
       |> Result.get_ok
       |> ignore;
       Keeper_chat_operation_store.claim_next seed ~now:11.0
       |> Result.get_ok
       |> ignore;
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       Eio.Switch.run @@ fun sw ->
       let owner =
         owner_ok
           (Owner.start ~base_path:(Filename.dirname path)
              ~sw
              ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
              ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
              ~now:(fun () -> 20.0)
              ~operation_runner:None
              ~keeper_name:"interrupted-restart"
              ~initial_meta:(Some (make_meta "interrupted-restart")))
       in
       let settled = Option.get (owner_ok (Owner.exact_operation owner operation_id)) in
       (match settled.state with
        | Chat_operation.Failed { failure = { kind; _ }; _ } ->
          check string
            "restart failure kind"
            "Interrupted_by_restart"
            (Chat_operation.failure_kind_to_string kind)
        | state -> fail ("restart did not interrupt Running: " ^ Chat_operation.state_to_string state));
       check bool "interrupted input is scrubbed" true (Option.is_none settled.input);
       (match Owner.failed_operations_at_start owner with
        | [ interrupted ] ->
          check bool "the owner names the operation the restart cut off" true
            (Chat_operation.Operation_id.equal interrupted.operation_id operation_id)
        | interrupted ->
          failf "expected one restart-interrupted operation, got %d" (List.length interrupted));
       check bool
         "restart never requeues Running"
         true
         (Option.is_none (owner_ok (Owner.claim_next_operation owner))))
;;

(* A restart hands the runner only the turns it cut off. An older Failed row
   stays in [failed_operations_at_start] and never reaches the hook: a runner
   that calls out once per row would repeat it on every start. *)
let test_startup_hands_the_runner_only_what_it_interrupted () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-restart-hook-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path)
    (fun () ->
       let older = operation_id "kmsg-failed-before-restart" in
       let cut_off = operation_id "kmsg-running-at-restart" in
       let store_ok = function
         | Ok value -> value
         | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
       in
       let seed = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
       ignore
         (store_ok
            (Keeper_chat_operation_store.submit seed ~now:1.0 ~operation_id:older
               ~source:operation_source ~input:(operation_input "failed earlier")));
       ignore (store_ok (Keeper_chat_operation_store.claim_next seed ~now:2.0));
       ignore
         (store_ok
            (Keeper_chat_operation_store.fail_running seed ~now:3.0 ~operation_id:older
               ~kind:Chat_operation.Turn_exception ~detail:"earlier failure" ~outcome_ref:None));
       ignore
         (store_ok
            (Keeper_chat_operation_store.submit seed ~now:10.0 ~operation_id:cut_off
               ~source:operation_source ~input:(operation_input "running at crash")));
       ignore (store_ok (Keeper_chat_operation_store.claim_next seed ~now:11.0));
       store_ok (Keeper_chat_operation_store.close seed);
       let handed = ref [] in
       let runner : Owner.operation_runner =
         { ready = (fun ~keeper_name:_ -> false)
         ; execute = (fun ~sw:_ ~keeper_name:_ ~claim:_ -> fail "a restart runs no turn")
         ; on_execution_settled = noop_execution_settled
         ; on_queued_operation_cancelled = noop_queued_operation_cancelled
         ; on_interrupted_by_restart =
             (fun ~keeper_name ~operations -> handed := (keeper_name, operations) :: !handed)
         }
       in
       Eio.Switch.run @@ fun sw ->
       let owner =
         owner_ok
           (Owner.start ~base_path:(Filename.dirname path)
              ~sw
              ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
              ~operation_store_path:path
              ~session_root:(Filename.concat (Filename.dirname path) "traces")
              ~now:(fun () -> 20.0)
              ~operation_runner:(Some runner)
              ~keeper_name:"restart-hook"
              ~initial_meta:(Some (make_meta "restart-hook")))
       in
       check int "both Failed rows stay for the restart projection" 2
         (List.length (Owner.failed_operations_at_start owner));
       match !handed with
       | [ (keeper_name, [ (operation : Chat_operation.t) ]) ] ->
         check string "hook keeper" "restart-hook" keeper_name;
         check bool "the hook gets the operation the restart cut off" true
           (Chat_operation.Operation_id.equal operation.operation_id cut_off);
         (match operation.state with
          | Chat_operation.Failed
              { failure = { kind = Chat_operation.Interrupted_by_restart; _ }; _ } -> ()
          | state ->
            fail ("the hook did not see the settled row: " ^ Chat_operation.state_to_string state))
       | handed ->
         failf "expected one hook call with one operation, got %d calls" (List.length handed))
;;

let rec remove_tree path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

let test_registry_start_leaves_a_failure_row_for_a_restart_interrupted_request () =
  (* The stream that persists a request's failure row dies with the process,
     so a request the restart cut off used to vanish from the transcript with
     no answer (msx-retro-mania, three requests on 2026-09-14). The registry
     now leaves the same [Transport_failure] row the stream would have. *)
  let base_path = Filename.temp_dir "keeper-owner-restart-row" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let keeper_name = "restart-row-owner" in
       (match Keeper_meta_store.replace_snapshot config (make_meta keeper_name) with
        | Ok () -> ()
        | Error detail -> fail ("persist keeper meta: " ^ detail));
       let member_id = operation_id "kmsg-restart-row-member" in
       let operation_id = operation_id "kmsg-restart-row" in
       let source =
         Keeper_chat_operation_payload.source_to_json
           ~submitted_by:"masc-tui"
           ~thread_id:("keeper:" ^ keeper_name)
           ~continuation_channel:
             (Keeper_continuation_channel.dashboard ~thread_id:("keeper:" ^ keeper_name)
              |> Result.get_ok)
           ~surface:(Surface_ref.Dashboard { session_id = None })
           ~channel:""
           ~channel_user_id:""
           ~channel_user_name:""
           ~channel_workspace_id:""
           ~conversation_id:None
           ~external_message_id:None
           ~workspace_id:None
           ~extra_mentions:[]
           ~sender_keeper:None
           ~user_row_origin:Keeper_chat_store.Needs_append
         |> Result.get_ok
       in
       let store_path =
         Keeper_chat_operation_store.path_for_keeper
           ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_name
       in
       (try Unix.mkdir (Filename.dirname store_path) 0o755 with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       let seed =
         Keeper_chat_operation_store.open_or_create ~path:store_path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       Keeper_chat_operation_store.submit
         seed
         ~now:10.0
         ~operation_id
         ~source
         ~input:(operation_input "running at crash")
       |> Result.get_ok
       |> ignore;
       Keeper_chat_operation_store.submit seed ~now:10.5 ~operation_id:member_id
         ~source ~input:(operation_input "second input at crash")
       |> Result.get_ok |> ignore;
       let batch _ candidates =
         Ok (Some { Keeper_chat_operation_store.members =
           List.map (fun (op : Chat_operation.t) -> op.operation_id) candidates;
           input = operation_input "combined request" }) in
       Keeper_chat_operation_store.claim_next ~batch seed ~now:11.0 |> Result.get_ok |> ignore;
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       (* The run the crash cut off had journaled its start and nothing after. *)
       let journal =
         Keeper_chat_event_log.open_journal
           ~base_dir:base_path
           ~keeper_name
           ~operation_id:(Chat_operation.Operation_id.to_string operation_id)
           ()
       in
       (match
          Keeper_chat_event_log.append_result journal ~seq:0 ~ts:10.0
            (Keeper_chat_events.Run_started
               { run_id = "restart-row-run"; thread_id = "keeper:" ^ keeper_name })
        with
        | Ok () -> ()
        | Error detail -> fail ("seed journal: " ^ detail));
       (* The next member resumed after an earlier segment error, then the
          process died while writing its next row. Neither that error nor the
          incomplete bytes acknowledge the newly interrupted segment. *)
       let member_operation_id = Chat_operation.Operation_id.to_string member_id in
       let member_journal = Keeper_chat_event_log.open_journal ~base_dir:base_path
           ~keeper_name ~operation_id:member_operation_id () in
       (match Keeper_chat_event_log.append_result member_journal ~seq:0 ~ts:9.0
           (Keeper_chat_events.event_error "previous segment failure") with
        | Ok () -> () | Error detail -> fail detail);
       let member_path = Keeper_chat_event_log.journal_path ~base_dir:base_path
           ~keeper_name ~operation_id:member_operation_id in
       let torn = open_out_gen [Open_wronly; Open_append; Open_binary] 0o600 member_path in
       output_string torn "{\"incomplete\":";
       close_out torn;
       let start_and_check journals = Eio.Switch.run (fun sw ->
       (match
          Owner_registry.install_from_store
            ~sw
            ~operation_runner:None
            config
        with
        | Ok count -> check int "one owner installed" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (* A subscriber that reopens the operation replays this journal, so a
          journal that stops at [Run_started] leaves it waiting on a terminal
          the settled operation will never send. *)
       List.iter (fun journal ->
       (match Keeper_chat_event_log.read_journal journal with
        | Ok entries ->
          (match List.rev entries with
           | { Keeper_chat_event_log.event =
                 Keeper_chat_events.Event_error { message; _ }
             ; _ } :: _ ->
             check string "the journal ends with the restart cause"
               "the server restarted before this request finished." message;
             check int "one terminal was appended after the run start" 2
               (List.length entries)
           | _ -> fail "the restart-interrupted journal does not end with a terminal error")
        | Error _ -> fail "the restart-interrupted journal could not be read");
       (match Keeper_chat_event_log.next_sequence journal with
        | Ok seq -> check int "restart terminal follows complete rows with no torn tail" 2 seq
        | Error _ -> fail "restart left a torn or corrupt journal")) journals;
       let rows = Keeper_chat_store.load ~base_dir:base_path ~keeper_name in
       let failure_rows =
         List.filter
           (fun (row : Keeper_chat_store.chat_message) ->
              Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
           rows
       in
       check int "each batch member has a failure row" 2 (List.length failure_rows);
       List.iter (fun (row : Keeper_chat_store.chat_message) ->
         check string "the row says what happened"
           "Keeper request failed: the server restarted before this request finished."
           row.content) failure_rows) in
       (* Fail one member's journal after the operation store commits Failed.
          The leader succeeds; a later startup must retry the missing member
          without duplicating the leader's already appended terminal. *)
       let held_path = member_path ^ ".held" in
       Unix.rename member_path held_path;
       Unix.mkdir member_path 0o700;
       start_and_check [journal];
       Unix.rmdir member_path;
       Unix.rename held_path member_path;
       start_and_check [journal;member_journal];
       (* There is no separate recovery acknowledgment to lose: the terminal's
          durable settlement identity itself makes another startup a no-op. *)
       start_and_check [journal;member_journal])
;;

(* A failed operation retains its accepted source. If that source cannot
   supply a route, recovery still preserves the failed request once, without
   inventing a surface or conversation coordinate. *)
let test_registry_start_preserves_failure_without_an_undecodable_route () =
  let base_path = Filename.temp_dir "keeper-owner-restart-old-source" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let keeper_name = "restart-old-source-owner" in
       (match Keeper_meta_store.replace_snapshot config (make_meta keeper_name) with
        | Ok () -> ()
        | Error detail -> fail ("persist keeper meta: " ^ detail));
       let operation_id = operation_id "kmsg-restart-old-source" in
       let source =
         match
           Keeper_chat_operation_payload.source_to_json
             ~submitted_by:"masc-tui"
             ~thread_id:("keeper:" ^ keeper_name)
             ~continuation_channel:
               (Keeper_continuation_channel.dashboard ~thread_id:("keeper:" ^ keeper_name)
                |> Result.get_ok)
             ~surface:(Surface_ref.Dashboard { session_id = None })
             ~channel:""
             ~channel_user_id:""
             ~channel_user_name:""
             ~channel_workspace_id:""
             ~conversation_id:(Some "old-source-conversation")
             ~external_message_id:None
             ~workspace_id:None
             ~extra_mentions:[]
             ~sender_keeper:None
             ~user_row_origin:Keeper_chat_store.Needs_append
           |> Result.get_ok
         with
         | `Assoc fields -> `Assoc (List.remove_assoc "sender_keeper" fields)
         | _ -> fail "an operation source encodes as a JSON object"
       in
       check bool "the stored source cannot supply a route" true
         (Result.is_error (Keeper_chat_operation_payload.source_of_json source));
       let store_path =
         Keeper_chat_operation_store.path_for_keeper
           ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_name
       in
       (try Unix.mkdir (Filename.dirname store_path) 0o755 with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       let seed =
         Keeper_chat_operation_store.open_or_create ~path:store_path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       Keeper_chat_operation_store.submit seed ~now:10.0 ~operation_id ~source
         ~input:(operation_input "running at crash")
       |> Result.get_ok
       |> ignore;
       Keeper_chat_operation_store.claim_next seed ~now:11.0 |> Result.get_ok |> ignore;
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       let start () =
         Eio.Switch.run (fun sw ->
           match
             Owner_registry.install_from_store
               ~sw
               ~operation_runner:None
               config
           with
           | Ok count -> check int "one owner installed" 1 count
           | Error error -> fail (Owner_registry.install_error_to_string error))
       in
       let failure_rows () =
         Keeper_chat_store.load ~base_dir:base_path ~keeper_name
         |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
              Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
       in
       start ();
       (match failure_rows () with
        | [ row ] ->
          check bool "the row carries no surface" true (Option.is_none row.surface);
          check (option string) "the row carries no conversation" None row.conversation_id
        | rows -> failf "expected one failure row, got %d" (List.length rows));
       start ();
       check int "the later start writes no second row" 1 (List.length (failure_rows ())))
;;

let test_registry_replays_all_failed_facts_without_erasing_output () =
  let base_path = Filename.temp_dir "keeper-owner-failed-projection" "" in
  Fun.protect ~finally:(fun () ->
    Keeper_registry.For_testing.clear ();
    remove_tree base_path) @@ fun () ->
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let module Store = Keeper_chat_operation_store in
  let module Journal = Keeper_chat_event_log in
  let module Identity = Keeper_chat_delivery_identity in
  let keeper_name = "failed-projection-owner" in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  Keeper_meta_store.replace_snapshot config (make_meta keeper_name) |> Result.get_ok;
  let source = Keeper_chat_operation_payload.source_to_json
    ~submitted_by:"masc-tui" ~thread_id:("keeper:" ^ keeper_name)
    ~continuation_channel:(Keeper_continuation_channel.dashboard
      ~thread_id:("keeper:" ^ keeper_name) |> Result.get_ok)
    ~surface:(Surface_ref.Dashboard {session_id=None})
    ~channel:"" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
    ~conversation_id:None ~external_message_id:None ~workspace_id:None
    ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
    |> Result.get_ok in
  let path = Store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name in
  (try Unix.mkdir (Filename.dirname path) 0o755 with
   | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let store_ok = function Ok value -> value | Error error -> fail (Store.error_to_string error) in
  let seed = store_ok (Store.open_or_create ~path) in
  let facts = Fun.protect ~finally:(fun () -> ignore (Store.close seed)) @@ fun () ->
    List.mapi (fun index kind ->
      let operation_id = operation_id ("kmsg-failed-" ^ Chat_operation.failure_kind_to_string kind) in
      ignore (store_ok (Store.submit seed ~now:1. ~operation_id ~source
        ~input:(operation_input "retain this accepted request")));
      ignore (store_ok (Store.claim_next seed ~now:2.));
      store_ok (Store.fail_running seed ~now:(10. +. float_of_int index)
        ~operation_id ~kind ~detail:"private producer diagnostic" ~outcome_ref:None))
      Chat_operation.all_failure_kinds in
  let cancelled = List.find (fun (operation : Chat_operation.t) -> match operation.state with
    | Failed {failure={kind=Turn_cancelled;_};_} -> true | _ -> false) facts in
  let raw_id operation = Chat_operation.Operation_id.to_string operation.Chat_operation.operation_id in
  let key operation = Identity.Operation (Identity.Request_id.of_string (raw_id operation) |> Result.get_ok) in
  let answer = "An answer delivered before the host rejected completion." in
  Keeper_chat_store.append_assistant_message_once ~base_dir:base_path ~keeper_name
    ~delivery_key:(key cancelled) ~content:answer () |> Result.get_ok |> ignore;
  let journal operation = Journal.open_journal ~base_dir:base_path ~keeper_name
    ~operation_id:(raw_id operation) () in
  ignore (journal cancelled);
  let blocked_path = Journal.journal_path ~base_dir:base_path ~keeper_name
    ~operation_id:(raw_id cancelled) in
  Unix.mkdir blocked_path 0o700;
  let start () = Eio.Switch.run @@ fun sw ->
    Owner_registry.install_from_store ~sw ~operation_runner:None
      config
    |> Result.map_error Owner_registry.install_error_to_string |> Result.get_ok |> ignore in
  let rows_for operation slot =
    Keeper_chat_store.load ~base_dir:base_path ~keeper_name
    |> List.filter (fun (row : Keeper_chat_store.chat_message) -> match row.delivery_provenance with
      | Some provenance -> Identity.delivery_key_equal provenance.delivery_key (key operation)
          && Identity.transcript_slot_equal provenance.transcript_slot slot
      | None -> false) in
  let check_transcripts () =
    List.iter (fun operation -> match rows_for operation Identity.Settled_failure with
      | [row] -> check bool "every failed verdict has its own server-owned row" true
          (Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)
      | _ -> fail "retained failed operation lost or duplicated its transcript projection") facts;
    match rows_for cancelled Identity.Terminal_result with
    | [row] ->
        check string "the earlier assistant output survives failure projection" answer row.content;
        check bool "the earlier terminal keeps the assistant role" true
          (Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Assistant)
    | _ -> fail "failure projection replaced or duplicated the delivered assistant result" in
  start ();
  check_transcripts ();
  check bool "the journal append really failed" true (Sys.is_directory blocked_path);
  Unix.rmdir blocked_path;
  let check_recovered () =
    start ();
    check_transcripts ();
    let store = store_ok (Store.open_or_create ~path) in
    Fun.protect ~finally:(fun () -> ignore (Store.close store)) @@ fun () ->
    List.iter (fun (original : Chat_operation.t) ->
      let persisted = Option.get (store_ok (Store.get store original.operation_id)) in
      check bool "startup does not rewrite an immutable failure or its clock" true
        (Yojson.Safe.equal (Chat_operation.to_json original) (Chat_operation.to_json persisted));
      let completed_at = match persisted.state with
        | Failed {completed_at;_} -> completed_at
        | _ -> fail "startup changed the durable failed state" in
      let journal = journal original in
      (match Journal.find_operation_terminal journal
          ~settlement:{operation_id=original.operation_id;completed_at} with
       | Ok (Some (Journal.Existing_terminal_error {seq=0;ts;_})) ->
           check (float 0.) "recovery retains the original completed_at" completed_at ts
       | _ -> fail "startup did not project the exact original failed settlement");
      (match Journal.read_journal journal with
       | Ok [{event=Keeper_chat_events.Event_error _;_}] -> ()
       | _ -> fail "failure replay appended a duplicate or omitted its terminal")) facts in
  check_recovered ();
  check_recovered ()
;;

(* A shared chat batch runs once and journals to every member. The restart
   settles the whole batch, so every member's journal needs the terminal, not
   only the execution leader's. *)
let test_registry_start_ends_every_batch_member_journal_after_a_restart () =
  let base_path = Filename.temp_dir "keeper-owner-restart-batch" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let keeper_name = "restart-batch-owner" in
       (match Keeper_meta_store.replace_snapshot config (make_meta keeper_name) with
        | Ok () -> ()
        | Error detail -> fail ("persist keeper meta: " ^ detail));
       let leader = operation_id "kmsg-restart-batch-leader" in
       let follower = operation_id "kmsg-restart-batch-follower" in
       let source =
         Keeper_chat_operation_payload.source_to_json
           ~submitted_by:"masc-tui"
           ~thread_id:("keeper:" ^ keeper_name)
           ~continuation_channel:
             (Keeper_continuation_channel.dashboard ~thread_id:("keeper:" ^ keeper_name)
              |> Result.get_ok)
           ~surface:(Surface_ref.Dashboard { session_id = None })
           ~channel:""
           ~channel_user_id:""
           ~channel_user_name:""
           ~channel_workspace_id:""
           ~conversation_id:None
           ~external_message_id:None
           ~workspace_id:None
           ~extra_mentions:[]
           ~sender_keeper:None
           ~user_row_origin:Keeper_chat_store.Needs_append
         |> Result.get_ok
       in
       let store_path =
         Keeper_chat_operation_store.path_for_keeper
           ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
           ~keeper_name
       in
       (try Unix.mkdir (Filename.dirname store_path) 0o755 with
        | Unix.Unix_error (Unix.EEXIST, _, _) -> ());
       let seed =
         Keeper_chat_operation_store.open_or_create ~path:store_path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       List.iter
         (fun (operation_id, text) ->
            Keeper_chat_operation_store.submit
              seed
              ~now:10.0
              ~operation_id
              ~source
              ~input:(operation_input text)
            |> Result.get_ok
            |> ignore)
         [ leader, "first of the batch"; follower, "second of the batch" ];
       let batch _head _candidates =
         Ok
           (Some
              { Keeper_chat_operation_store.members = [ leader; follower ]
              ; input = operation_input "shared batch"
              })
       in
       Keeper_chat_operation_store.claim_next ~batch seed ~now:11.0
       |> Result.get_ok
       |> ignore;
       check int "the batch has two members" 2
         (List.length
            (Keeper_chat_operation_store.batch_operations seed ~operation_id:leader
             |> Result.get_ok));
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       let journal_of operation_id =
         Keeper_chat_event_log.open_journal
           ~base_dir:base_path
           ~keeper_name
           ~operation_id:(Chat_operation.Operation_id.to_string operation_id)
           ()
       in
       List.iter
         (fun operation_id ->
            match
              Keeper_chat_event_log.append_result (journal_of operation_id) ~seq:0 ~ts:10.0
                (Keeper_chat_events.Run_started
                   { run_id = "restart-batch-run"; thread_id = "keeper:" ^ keeper_name })
            with
            | Ok () -> ()
            | Error detail -> fail ("seed journal: " ^ detail))
         [ leader; follower ];
       Eio.Switch.run @@ fun sw ->
       (match
          Owner_registry.install_from_store
            ~sw
            ~operation_runner:None
            config
        with
        | Ok count -> check int "one owner installed" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       List.iter
         (fun (label, operation_id) ->
            match Keeper_chat_event_log.read_journal (journal_of operation_id) with
            | Ok entries ->
              (match List.rev entries with
               | { Keeper_chat_event_log.event = Keeper_chat_events.Event_error _; _ } :: _ -> ()
               | _ -> failf "the %s journal does not end with a terminal error" label)
            | Error _ -> failf "the %s journal could not be read" label)
         [ "leader", leader; "follower", follower ])
;;

let test_startup_queued_waits_for_runner_readiness () =
  Eio_main.run @@ fun _env ->
  let path = Filename.temp_file "keeper-owner-ready-" ".sqlite3" in
  Unix.unlink path;
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Unix.unlink path)
    (fun () ->
       let first_id = operation_id "kmsg-ready-first" in
       let second_id = operation_id "kmsg-ready-second" in
       let seed =
         Keeper_chat_operation_store.open_or_create ~path
         |> Result.map_error Keeper_chat_operation_store.error_to_string
         |> Result.get_ok
       in
       List.iter
         (fun (operation_id, input) ->
            Keeper_chat_operation_store.submit
              seed
              ~now:10.0
              ~operation_id
              ~source:operation_source
              ~input
            |> Result.get_ok
            |> ignore)
         [ first_id, operation_input "first"
         ; second_id, operation_input "second"
         ];
       Keeper_chat_operation_store.close seed |> Result.get_ok;
       let ready = ref false in
       let executed = ref [] in
       let execute ~sw:_ ~keeper_name:_ ~claim =
         match claim () with
         | Error error -> fail (Owner.error_to_string error)
         | Ok None -> fail "ready operation runner did not find its FIFO head"
         | Ok (Some (operation : Chat_operation.t)) ->
           executed := operation.operation_id :: !executed;
           Owner.Operation_succeeded
             { outcome_ref =
                 "turn:"
                 ^ Chat_operation.Operation_id.to_string operation.operation_id
             }
       in
       Eio.Switch.run @@ fun sw ->
       let owner =
         owner_ok
           (Owner.start ~base_path:(Filename.dirname path)
              ~sw
              ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
              ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
              ~now:(fun () -> 20.0)
              ~operation_runner:
                (Some
                   Owner.
                     { ready = (fun ~keeper_name:_ -> !ready)
                     ; execute
                     ; on_execution_settled = noop_execution_settled
                     ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled
                     })
              ~keeper_name:"ready-after-registration"
              ~initial_meta:(Some (make_meta "ready-after-registration")))
       in
       let first_before =
         Option.get (owner_ok (Owner.exact_operation owner first_id))
       in
       let second_before =
         Option.get (owner_ok (Owner.exact_operation owner second_id))
       in
       (match first_before.state, second_before.state with
        | Chat_operation.Queued, Chat_operation.Queued -> ()
        | _ -> fail "startup claimed Queued operations before runner readiness");
       check int "executor did not run before readiness" 0 (List.length !executed);
       ready := true;
       ignore (owner_ok (Owner.wake_operation_drain owner));
       let first = await_terminal owner first_id 1_000 in
       let second = await_terminal owner second_id 1_000 in
       (match first.state, second.state with
        | Chat_operation.Succeeded _, Chat_operation.Succeeded _ -> ()
        | _ -> fail "ready wake did not drain both Queued operations");
       check
         (list string)
         "registration wake preserves FIFO"
         [ Chat_operation.Operation_id.to_string first_id
         ; Chat_operation.Operation_id.to_string second_id
         ]
         (List.rev_map Chat_operation.Operation_id.to_string !executed))
;;

(* A reopen closes the handle before it opens a new one, so a reopen that
   fails leaves the Owner holding a closed database. The reads that run while
   the fence is up -- a dashboard poll, a TUI refresh -- used to be what
   discovered that, and "database handle is closed" then replaced the reason
   the reopen failed. The cause has to survive its own consequence. *)
let test_a_read_under_a_failed_reopen_keeps_the_cause () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let path = Filename.temp_file "keeper-owner-reopen-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () ->
    if Sys.file_exists path then Unix.unlink path);
  let owner =
    owner_ok
      (Owner.start ~base_path:(Filename.dirname path)
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
         ~now:(fun () -> 42.0)
         ~operation_runner:None
         ~keeper_name:"reopen-failure"
         ~initial_meta:(Some (make_meta "reopen-failure")))
  in
  let fenced = operation_id "kmsg-reopen-failure" in
  (* The submit whose commit fails is [Store_unavailable]: it may have
     landed. Everything after it meets the fence before touching the store,
     so it is [Store_fenced]: nothing was written (#36205). *)
  let detail_of label = function
    | Error (Owner.Store_unavailable detail) -> detail
    | Error error -> fail (label ^ ": wrong error: " ^ Owner.error_to_string error)
    | Ok _ -> fail (label ^ ": the fenced store answered")
  in
  let fence_of label = function
    | Error (Owner.Store_fenced detail) -> detail
    | Error error -> fail (label ^ ": wrong error: " ^ Owner.error_to_string error)
    | Ok _ -> fail (label ^ ": the fenced store answered")
  in
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
       Keeper_chat_operation_store.For_testing.fail_next_commit
         Keeper_chat_operation_store.For_testing.Fail_before_commit;
       ignore
         (detail_of "fencing submit"
            (Owner.submit_operation owner ~operation_id:fenced ~source:operation_source
               ~input:(operation_input "fences the store"))
          : string);
       (* The file goes while the fence is up, so the next mutation's reopen
          closes the handle and then has nothing to open. *)
       Unix.unlink path;
       let reopen_failure =
         fence_of "reopen"
           (Owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-unlink")
              ~source:operation_source ~input:(operation_input "attempts the reopen"))
       in
       check bool "the reopen failure names something other than the closure" true
         (reopen_failure <> "database handle is closed");
       let read = fence_of "read" (Owner.exact_operation owner fenced) in
       check string "a read under the closed handle repeats the cause"
         reopen_failure read;
       (* The sharper half: the read must not have replaced the recorded
          fault with its own symptom. *)
       let after_read =
         fence_of "submit after read"
           (Owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-read")
              ~source:operation_source ~input:(operation_input "reads the fault back"))
       in
       check string "the cause survives the read" reopen_failure after_read)
;;

let test_operation_store_failure_is_retried_at_the_next_mutation () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"operation-store-failure"
         ~initial_meta:(Some (make_meta "operation-store-failure")))
  in
  let rolled_back = operation_id "kmsg-operation-store-failure" in
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
       Keeper_chat_operation_store.For_testing.fail_next_commit
         Keeper_chat_operation_store.For_testing.Fail_before_commit;
       (match
          Owner.submit_operation
            owner
            ~operation_id:rolled_back
            ~source:operation_source
            ~input:(operation_input "must rollback")
        with
        | Error (Owner.Store_unavailable _) -> ()
        | Error error -> fail ("wrong operation store error: " ^ Owner.error_to_string error)
        | Ok _ -> fail "operation commit failure was acknowledged");
       check bool
         "pre-commit failure leaves no operation"
         true
         (Option.is_none (owner_ok (Owner.exact_operation owner rolled_back)));
       check bool "the failure is published as an unavailable store" true
         (Owner.operation_projection owner).Owner.store_unavailable;
       (* The store itself is healthy again -- the injected failure rolled
          back -- and no child holds the handle, so the next mutation is the
          moment the Owner reopens and proceeds. No wake is needed: none
          would come until the next keepalive start. *)
       (match
          Owner.apply_meta
            owner
            (assign_task "recovers-on-use")
        with
        | Ok _ -> ()
        | Error error ->
          fail ("metadata mutation did not recover the operation store: " ^ Owner.error_to_string error));
       check bool "recovery clears the unavailable flag" false
         (Owner.operation_projection owner).Owner.store_unavailable;
       match
         Owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-recovery")
           ~source:operation_source ~input:(operation_input "admitted after recovery")
       with
       | Ok _ -> ()
       | Error error ->
         fail ("submission after recovery was refused: " ^ Owner.error_to_string error))
;;

let expect_store_unavailable = function
  | Error (Owner.Store_unavailable _) -> ()
  | Error error -> fail ("unexpected Owner error: " ^ Owner.error_to_string error)
  | Ok _ -> fail "unavailable store unexpectedly admitted work"
;;

(* A command the fence refuses before it touches the store wrote nothing. *)
let expect_store_fenced = function
  | Error (Owner.Store_fenced _) -> ()
  | Error error -> fail ("unexpected Owner error: " ^ Owner.error_to_string error)
  | Ok _ -> fail "fenced store unexpectedly admitted work"
;;

let inject_operation_failure owner id =
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
      Keeper_chat_operation_store.For_testing.fail_next_commit
        Keeper_chat_operation_store.For_testing.Fail_before_commit;
      Owner.submit_operation owner ~operation_id:id ~source:operation_source
        ~input:(operation_input "rolled back input")
      |> expect_store_unavailable)
;;

let test_idle_wake_recovers_store_and_answers_queued_chat () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let ready = ref false in
  let executed = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let operation = Option.get (owner_ok (claim ())) in
    executed := operation.Chat_operation.operation_id :: !executed;
    Owner.Operation_succeeded { outcome_ref = "answer:recovered-queue" }
  in
  let owner = owner_ok (start_owner_with_executor_ready ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_ready:(fun ~keeper_name:_ -> !ready)
    ~operation_executor:(Some execute) ~keeper_name:"recovered-queue"
    ~initial_meta:(Some (make_meta "recovered-queue")) ()) in
  let queued = operation_id "kmsg-recovery-queued" in
  let failed = operation_id "kmsg-recovery-rolled-back" in
  ignore (owner_ok (Owner.submit_operation owner ~operation_id:queued
    ~source:operation_source ~input:(operation_input "please answer")));
  inject_operation_failure owner failed;
  ready := true;
  ignore (owner_ok (Owner.wake_operation_drain owner));
  let answered = await_terminal owner queued 1_000 in
  (match answered.state with
   | Chat_operation.Succeeded {outcome_ref; _} ->
     check string "queued chat reaches its answer" "answer:recovered-queue" outcome_ref
   | _ -> fail "recovered queued chat did not succeed");
  check (list string) "only durable input executed, exactly once"
    [Chat_operation.Operation_id.to_string queued]
    (List.map Chat_operation.Operation_id.to_string !executed);
  check bool "failed submission was not replayed" true
    (Option.is_none (owner_ok (Owner.exact_operation owner failed)));
  ignore (owner_ok (Owner.wake_operation_drain owner));
  check int "healthy wake does not rerun a terminal operation" 1 (List.length !executed)
;;

let with_recovery_store ~sw ~keeper_name ~runner f =
  let path = Filename.temp_file "keeper-owner-recovery-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () -> if Sys.file_exists path then Unix.unlink path);
  let owner = owner_ok (Owner.start ~base_path:(Filename.dirname path) ~sw
    ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces") ~now:(fun () -> 42.)
    ~operation_runner:runner ~keeper_name
    ~initial_meta:(Some (make_meta keeper_name))) in
  f owner path
;;

let test_recovery_keeps_integrity_failure_fenced () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  with_recovery_store ~sw ~keeper_name:"recovery-integrity" ~runner:None
    (fun owner path ->
      inject_operation_failure owner (operation_id "kmsg-integrity-rollback");
      let db = Sqlite3.db_open ~mode:`NO_CREATE path in
      Eio.Switch.on_release sw (fun () -> ignore (Sqlite3.db_close db : bool));
      let execute sql =
        match Sqlite3.exec db sql with
        | Sqlite3.Rc.OK -> ()
        | rc -> fail (Sqlite3.Rc.to_string rc) in
      execute "CREATE TABLE foreign_contract (value TEXT)";
      Owner.wake_operation_drain owner |> expect_store_fenced;
      execute "DROP TABLE foreign_contract";
      (* Even after the bytes have been repaired, a detected integrity failure
         needs explicit lifecycle reconciliation, not availability retry. *)
      Owner.wake_operation_drain owner |> expect_store_fenced;
      Owner.submit_operation owner ~operation_id:(operation_id "kmsg-after-integrity")
        ~source:operation_source ~input:(operation_input "must remain fenced")
      |> expect_store_fenced;
      (* The metadata store is healthy, so a metadata commit lands even while
         the operation store is fenced for integrity reconciliation (#36203).
         The two fault slots are independent: the commit does not clear the
         operation fault, and operation commands stay refused. *)
      (match
         Owner.apply_meta owner (assign_task "meta-commits-through-op-fence")
       with
       | Ok _ -> ()
       | Error error ->
         fail
           ("metadata commit was blocked by an operation integrity fault: "
            ^ Owner.error_to_string error));
      check bool "the operation store stays fenced after the meta commit" true
        (Owner.operation_projection owner).Owner.store_unavailable;
      Owner.submit_operation owner ~operation_id:(operation_id "kmsg-still-fenced")
        ~source:operation_source ~input:(operation_input "operation path stays fenced")
      |> expect_store_fenced)
;;

(* #36205: a client holding a request whose acceptance is unknown waits for
   the Keeper's waiting inventory to move and sends no command. The Owner
   must lift an availability fence on its own wake once the store heals and
   announce the lift, or the request stays held until a restart. *)
let test_owner_lifts_an_availability_fence_without_a_command () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio_mock.Clock.make () in
  Eio_context.with_test_env ~sw ~net:env#net
    ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ~mono_clock:env#mono_clock @@ fun () ->
  let keeper_name = "self-recovery" in
  with_recovery_store ~sw ~keeper_name ~runner:None
    (fun owner path ->
      let subscriber = Printf.sprintf "owner-self-recovery-%d" (Unix.getpid ()) in
      let heard = ref 0 in
      Sse.subscribe_external ~may_read:(fun _ -> true)
        ~id:subscriber
        ~callback:(fun (event : Sse.external_event) ->
          match
            Json_util.assoc_string_opt "type" event.ext_payload,
            Json_util.assoc_string_opt "keeper_name" event.ext_payload
          with
          | Some "keeper_waiting_inventory_changed", Some name
            when String.equal name keeper_name -> incr heard
          | (Some _ | None), (Some _ | None) -> ())
        ();
      Eio.Switch.on_release sw (fun () -> Sse.unsubscribe_external subscriber);
      let away = path ^ ".away" in
      Eio.Switch.on_release sw (fun () -> if Sys.file_exists away then Unix.unlink away);
      inject_operation_failure owner (operation_id "kmsg-self-recovery-rollback");
      (* The store file is gone, so the recovery this submission runs fails
         and leaves the fence up. *)
      Unix.rename path away;
      Owner.submit_operation owner ~operation_id:(operation_id "kmsg-self-recovery-refused")
        ~source:operation_source ~input:(operation_input "refused while fenced")
      |> expect_store_fenced;
      check bool "the failed recovery leaves the fence up" true
        (Owner.operation_projection owner).Owner.store_unavailable;
      (* The store heals. No client command follows. *)
      Unix.rename away path;
      heard := 0;
      Eio.Time.sleep env#clock 0.05;
      check bool "the fence stays up until the Owner's own wake is due" true
        (Owner.operation_projection owner).Owner.store_unavailable;
      Eio_mock.Clock.advance clock;
      Eio.Time.with_timeout_exn env#clock 2.0 (fun () ->
        while (Owner.operation_projection owner).Owner.store_unavailable do
          Eio.Time.sleep env#clock 0.01
        done);
      check bool "the lift is announced to waiting-inventory readers" true (!heard > 0);
      ignore
        (owner_ok
           (Owner.submit_operation owner ~operation_id:(operation_id "kmsg-self-recovery-after")
              ~source:operation_source ~input:(operation_input "accepted after the lift"))))
;;

(* The Owner clears its child slot in the same mailbox turn that settles the
   child, so an empty slot is the observable end of the child even when that
   settlement was refused by a fenced store. *)
let rec await_child_slot_empty owner remaining =
  if remaining = 0
  then fail "child slot did not empty"
  else
    match Owner.turn_in_flight owner with
    | None -> ()
    | Some _ ->
      Eio.Fiber.yield ();
      await_child_slot_empty owner (remaining - 1)
;;

(* The child's effect may already be done when the store refuses its terminal
   commit, so recovery neither runs it again nor records a success it cannot
   prove. With no child in flight the Owner knows what boot knows: nothing will
   ever commit that row. The wake that reopens the store fails it as
   [Store_unavailable], projects the failure through the runner, and the next
   request is accepted. *)
let test_recovery_settles_an_orphaned_child_row_without_replay () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let executed = ref [] in
  let settled = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let operation = Option.get (owner_ok (claim ())) in
    executed := operation.Chat_operation.operation_id :: !executed;
    ignore (Eio.Promise.try_resolve resolve_started () : bool);
    Eio.Promise.await release;
    Owner.Operation_succeeded {outcome_ref="external-effect-already-completed"} in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution =
    settled := (claimed_operation_id, execution) :: !settled in
  with_recovery_store ~sw ~keeper_name:"recovery-active"
    ~runner:(Some Owner.{ready=(fun ~keeper_name:_ -> true); execute; on_execution_settled
      ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled})
    (fun owner _path ->
      let original = operation_id "kmsg-recovery-active" in
      ignore (owner_ok (Owner.submit_operation owner ~operation_id:original
        ~source:operation_source ~input:(operation_input "run once")));
      Eio.Promise.await started;
      inject_operation_failure owner (operation_id "kmsg-active-rollback");
      let active_wake = Owner.wake_operation_drain owner in
      Eio.Promise.resolve resolve_release ();
      active_wake |> expect_store_fenced;
      await_child_slot_empty owner 1_000;
      check int "the refused settlement projected nothing" 0 (List.length !settled);
      ignore (owner_ok (Owner.wake_operation_drain owner));
      check bool "the store is available again in the same wake" false
        (Owner.operation_projection owner).Owner.store_unavailable;
      let durable = Option.get (owner_ok (Owner.exact_operation owner original)) in
      (match durable.state with
       | Chat_operation.Failed
           { failure = { Chat_operation.kind = Chat_operation.Store_unavailable; _ }; _ } -> ()
       | _ -> fail "the orphaned row did not fail as Store_unavailable");
      (match !settled with
       | [ (Some id, Owner.Operation_failed { kind = Chat_operation.Store_unavailable; _ }) ]
         when Chat_operation.Operation_id.equal id original -> ()
       | _ -> fail "the recovered failure was not projected once through the runner");
      let next = operation_id "kmsg-after-orphan" in
      ignore (owner_ok (Owner.submit_operation owner ~operation_id:next
        ~source:operation_source ~input:(operation_input "new work")));
      ignore (await_terminal owner next 1_000 : Chat_operation.t);
      check (list string) "the orphaned child ran once, then only the new request"
        (List.map Chat_operation.Operation_id.to_string [next; original])
        (List.map Chat_operation.Operation_id.to_string !executed))
;;

(* The child bound a native call, ran, and reported success. Closing that call
   is the commit the outage refused, so the row is Running with the call still
   Active. A restart would resume it from its checkpoint; this process already
   ran it, so recovery closes it as an unknown effect and fails the row, and
   the call is not run a second time. *)
let test_recovery_closes_an_active_native_call_instead_of_running_it () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner_ref = ref None in
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let executed = ref [] in
  let settled = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let operation = Option.get (owner_ok (claim ())) in
    executed := operation.Chat_operation.operation_id :: !executed;
    let owner = Option.get !owner_ref in
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "recovery-native-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "recovery native seed")
      |> Result.get_ok in
    let locator = Agent_core.Agent.execution_locator_of_yojson
      (`Assoc ["version", `Int 1; "run_id", `String "execution-run-recovery-native"]) |> Result.get_ok in
    let call = Keeper_native_call.create
      ~call_id:"019a0010-1000-7000-8000-000000000030" ~runtime_id:"native.primary"
      ~operation_digest:operation.execution_digest ~api:(Keeper_native_call.New_input {seed_message_count=0})
      ~seed_checkpoint:checkpoint ~locator |> Result.get_ok in
    Owner.bind_direct_native_call owner ~operation_id:operation.operation_id
      ~execution_digest:operation.execution_digest ~observed:Keeper_native_call.No_native_call ~call
    |> owner_ok;
    ignore (Eio.Promise.try_resolve resolve_started () : bool);
    Eio.Promise.await release;
    Owner.Operation_succeeded {outcome_ref="native-call-effect-already-completed"} in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution =
    settled := (claimed_operation_id, execution) :: !settled in
  with_recovery_store ~sw ~keeper_name:"recovery-native-call"
    ~runner:(Some Owner.{ready=(fun ~keeper_name:_ -> true); execute; on_execution_settled
      ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled})
    (fun owner _path ->
      owner_ref := Some owner;
      let original = operation_id "kmsg-recovery-native-call" in
      ignore (owner_ok (Owner.submit_operation owner ~operation_id:original
        ~source:operation_source ~input:(operation_input "run the native call once")));
      Eio.Promise.await started;
      inject_operation_failure owner (operation_id "kmsg-native-call-rollback");
      let active_wake = Owner.wake_operation_drain owner in
      Eio.Promise.resolve resolve_release ();
      active_wake |> expect_store_fenced;
      await_child_slot_empty owner 1_000;
      ignore (owner_ok (Owner.wake_operation_drain owner));
      let durable = Option.get (owner_ok (Owner.exact_operation owner original)) in
      (match durable.state with
       | Chat_operation.Failed
           { failure = { Chat_operation.kind = Chat_operation.Store_unavailable; _ }; _ } -> ()
       | _ -> fail "the row with an active native call did not fail as Store_unavailable");
      (match owner_ok (Owner.direct_native_call owner ~operation_id:original) with
       | Keeper_native_call.Terminal_unacknowledged
           (_, { Agent_core.Agent.recovery =
                   Agent_core.Agent.Operator_repair_required Agent_core.Agent.Effect_outcome_unknown
               ; _ }) -> ()
       | Keeper_native_call.Terminal_unacknowledged
           (_, { Agent_core.Agent.recovery = Agent_core.Agent.Retire; _ })
       | Keeper_native_call.Active _ | Keeper_native_call.No_native_call ->
         fail "the active native call was not closed as an unknown effect");
      (match !settled with
       | [ (Some id, Owner.Operation_failed { kind = Chat_operation.Store_unavailable; _ }) ]
         when Chat_operation.Operation_id.equal id original -> ()
       | _ -> fail "the recovered failure was not projected once through the runner");
      let next = operation_id "kmsg-after-native-call" in
      ignore (owner_ok (Owner.submit_operation owner ~operation_id:next
        ~source:operation_source ~input:(operation_input "new work")));
      ignore (await_terminal owner next 1_000 : Chat_operation.t);
      check (list string) "the native call ran once, then only the new request"
        (List.map Chat_operation.Operation_id.to_string [next; original])
        (List.map Chat_operation.Operation_id.to_string !executed))
;;

(* msx-retro-mania, 2026-09-14 16:45 KST: an operation-store fault landed while
   the autonomous lane held the turn, and the any-child recovery guard refused
   to reopen for the 25 minutes that lane ran without pause. Every meta commit
   in that window was refused as [store_unavailable] and the keeper marched to
   failing. The lane guard reopens because no Chat_operation child holds the
   handle, so both the drain and the cycle's own meta commit recover. *)
let test_availability_recovers_under_an_autonomous_child () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let started, resolve_started = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  with_recovery_store ~sw ~keeper_name:"recovery-autonomous" ~runner:None
    (fun owner _path ->
      let autonomous_result = Eio.Stream.create 1 in
      Eio.Fiber.fork ~sw (fun () ->
        let result =
          Owner.run_autonomous_turn owner (fun () ->
            Eio.Promise.resolve resolve_started ();
            Eio.Promise.await release)
        in
        Eio.Stream.add autonomous_result result);
      Eio.Promise.await started;
      (match Owner.turn_in_flight owner with
       | Some { lane = Owner.Autonomous; _ } -> ()
       | Some _ -> fail "the fenced turn is not the autonomous lane"
       | None -> fail "the autonomous child was not in flight");
      inject_operation_failure owner (operation_id "kmsg-autonomous-rollback");
      check bool "the fault fenced the operation store" true
        (Owner.operation_projection owner).Owner.store_unavailable;
      (match Owner.wake_operation_drain owner with
       | Ok () -> ()
       | Error error ->
         fail
           ("availability recovery was refused under an autonomous child: "
            ^ Owner.error_to_string error));
      check bool "the drain reopened the store under the autonomous child" false
        (Owner.operation_projection owner).Owner.store_unavailable;
      (match
         Owner.apply_meta owner (assign_task "recovered-under-autonomous")
       with
       | Ok _ -> ()
       | Error error ->
         fail
           ("the autonomous cycle's meta commit was still fenced after recovery: "
            ^ Owner.error_to_string error));
      Eio.Promise.resolve resolve_release ();
      match Eio.Stream.take autonomous_result with
      | Ok (`Ran ()) -> ()
      | Ok (`Busy _) -> fail "the autonomous child reported itself busy"
      | Ok `Interrupted -> fail "nothing interrupted the autonomous child"
      | Error error -> fail (Owner.error_to_string error))
;;

let test_keeper_owners_do_not_cross_block () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let blocked, resolve_blocked = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let first =
    owner_ok
      (start_owner
         ~sw
         ~store:
           { replace =
               (fun _ ->
                  Eio.Promise.resolve resolve_blocked ();
                  Eio.Promise.await release;
                  Ok ())
           ; remove = (fun _ -> Ok ())
           }
         ~keeper_name:"independent-first"
         ~initial_meta:(Some (make_meta "independent-first")))
  in
  let second =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"independent-second"
         ~initial_meta:(Some (make_meta "independent-second")))
  in
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Owner.apply_meta
         first
         (assign_task "blocked")));
  Eio.Promise.await blocked;
  let accepted =
    owner_ok
      (Owner.submit_operation
         second
         ~operation_id:(operation_id "kmsg-independent-second")
         ~source:operation_source
         ~input:(operation_input "must not cross-block"))
  in
  check bool "second Keeper accepts while first is blocked" false accepted.existing;
  Eio.Promise.resolve resolve_release ()
;;

let test_owner_linearizes_autonomous_and_chat_children () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let autonomous_started, resolve_autonomous_started = Eio.Promise.create () in
  let release_autonomous, resolve_release_autonomous = Eio.Promise.create () in
  let operation_started, resolve_operation_started = Eio.Promise.create () in
  let second_ran = ref false in
  let second_ran_before_chat = ref None in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error -> fail (Owner.error_to_string error)
    | Ok None -> fail "chat operation disappeared before Owner claim"
    | Ok (Some (operation : Chat_operation.t)) ->
      second_ran_before_chat := Some !second_ran;
      Eio.Promise.resolve resolve_operation_started ();
      Owner.Operation_succeeded
        { outcome_ref =
            "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"single-turn-owner"
         ~initial_meta:(Some (make_meta "single-turn-owner"))
         ())
  in
  let autonomous_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      Owner.run_autonomous_turn owner (fun () ->
        Eio.Promise.resolve resolve_autonomous_started ();
        Eio.Promise.await release_autonomous;
        42)
    in
    Eio.Stream.add autonomous_result result);
  Eio.Promise.await autonomous_started;
  (match Owner.turn_in_flight owner with
   | Some { lane = Owner.Autonomous; _ } -> ()
   | Some _ -> fail "Owner projected the wrong active turn lane"
   | None -> fail "Owner did not project the autonomous child");
  let operation_id = operation_id "kmsg-single-turn-owner" in
  let accepted =
    owner_ok
      (Owner.submit_operation
         owner
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "wait behind autonomous"))
  in
  (match accepted.operation.state with
   | Chat_operation.Queued -> ()
   | state ->
     fail
       ("chat operation started beside autonomous child: "
        ^ Chat_operation.state_to_string state));
  (* A second request waits for the line's next turn; the Owner keeps one
     waiting request, so a third is answered busy. *)
  let second_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      second_result
      (Owner.run_autonomous_turn owner (fun () ->
         second_ran := true;
         43)));
  await_request_kept owner;
  check bool "the second request waits behind the running child" false !second_ran;
  (match Owner.run_autonomous_turn owner (fun () -> fail "busy child ran") with
   | Ok (`Busy (Owner.Turn_busy (Some { lane = Owner.Autonomous; _ }))) -> ()
   | Ok (`Busy _) -> fail "busy result projected the wrong lane"
   | Ok (`Ran _) -> fail "Owner admitted two autonomous children"
   | Ok `Interrupted -> fail "nothing interrupted the refused autonomous lane"
   | Error error -> fail (Owner.error_to_string error));
  (match Owner.run_maintenance_if_idle owner (fun () -> fail "busy maintenance ran") with
   | Ok (`Busy (Owner.Turn_busy (Some { lane = Owner.Autonomous; _ }))) -> ()
   | Ok (`Busy _) -> fail "maintenance busy result projected the wrong lane"
   | Ok (`Ran _) -> fail "Owner admitted maintenance beside autonomous"
   | Error error -> fail (Owner.error_to_string error));
  Eio.Promise.resolve resolve_release_autonomous ();
  (match Eio.Stream.take autonomous_result with
   | Ok (`Ran 42) -> ()
   | Ok (`Ran value) -> failf "wrong autonomous result: %d" value
   | Ok (`Busy _) -> fail "first autonomous child was reported busy"
   | Ok `Interrupted -> fail "first autonomous child was reported interrupted"
   | Error error -> fail (Owner.error_to_string error));
  Eio.Promise.await operation_started;
  let terminal = await_terminal owner operation_id 1_000 in
  (match terminal.state with
   | Chat_operation.Succeeded _ -> ()
   | state ->
     fail
       ("queued operation did not run after autonomous release: "
        ^ Chat_operation.state_to_string state));
  check (option bool) "the queued chat runs before the waiting request" (Some false)
    !second_ran_before_chat;
  (match Eio.Stream.take second_result with
   | Ok (`Ran 43) -> ()
   | Ok (`Ran value) -> failf "wrong second autonomous result: %d" value
   | Ok (`Busy block) ->
     fail ("the waiting request was sent away: " ^ Owner.autonomous_block_to_string block)
   | Ok `Interrupted -> fail "nothing interrupted the waiting request"
   | Error error -> fail (Owner.error_to_string error));
  check bool "Owner clears active turn projection" true (Option.is_none (Owner.turn_in_flight owner))
;;

let test_unready_chat_queue_does_not_block_autonomous () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let operation_executor ~sw:_ ~keeper_name:_ ~claim:_ =
    fail "unready operation runner must not start"
  in
  let owner =
    owner_ok
      (start_owner_with_executor_ready
         ~operation_ready:(fun ~keeper_name:_ -> false)
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"unready-chat-owner"
         ~initial_meta:(Some (make_meta "unready-chat-owner"))
         ())
  in
  let operation_id = operation_id "kmsg-unready-chat-owner" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "remain queued")));
  (match Owner.run_autonomous_turn owner (fun () -> 7) with
   | Ok (`Ran value) -> check int "autonomous callback ran" 7 value
   | Ok `Interrupted -> fail "nothing interrupted the autonomous callback"
   | Ok (`Busy block) ->
     fail
       ("unclaimable chat queue blocked autonomous work: "
        ^ Owner.autonomous_block_to_string block)
   | Error error -> fail (Owner.error_to_string error));
  let observed = Option.get (owner_ok (Owner.exact_operation owner operation_id)) in
  match observed.state with
  | Chat_operation.Queued -> ()
  | state ->
    fail
      ("autonomous work mutated the unready chat operation: "
       ^ Chat_operation.state_to_string state)
;;

(* A queue cancel runs no child, so the settle hook never sees it. The
   runner's cancel hook gets the batch as the cancel committed it, before the
   cancel answers. A cancel that commits nothing calls no hook. *)
let test_queue_cancel_hands_the_committed_batch_to_the_runner () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let keeper_name = "queue-cancel-hook" in
  let hooked = ref [] in
  let on_queued_operation_cancelled ~keeper_name:hooked_keeper ~operations =
    check string "the hook names the Owner's Keeper" keeper_name hooked_keeper;
    hooked := operations :: !hooked
  in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim:_ =
    fail "an unready runner must not start"
  in
  let owner =
    owner_ok
      (start_owner_with_executor_ready
         ~on_queued_operation_cancelled
         ~operation_ready:(fun ~keeper_name:_ -> false)
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name
         ~initial_meta:(Some (make_meta keeper_name))
         ())
  in
  let operation_id = operation_id "kmsg-queue-cancel-hook" in
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "cancel before it runs")));
  check int "a queued operation calls no hook" 0 (List.length !hooked);
  let cancelled = owner_ok (Owner.cancel_queued_operation owner operation_id) in
  (match !hooked with
   | [ [ (operation : Chat_operation.t) ] ] ->
     check bool "the hook got the cancelled operation" true
       (Chat_operation.Operation_id.equal operation.operation_id operation_id);
     (match operation.state, cancelled.state with
      | Chat_operation.Cancelled { completed_at }, Chat_operation.Cancelled answered ->
        check (float 0.) "the hook saw the record the cancel answered with"
          answered.completed_at completed_at
      | state, _ -> fail ("the hook saw " ^ Chat_operation.state_to_string state))
   | batches ->
     failf "one batch of one operation by the time the cancel answered, got %d batches"
       (List.length batches));
  (match Owner.cancel_queued_operation owner operation_id with
   | Ok _ -> fail "a cancelled operation was cancelled again"
   | Error _ -> ());
  check int "a cancel that commits nothing calls no hook" 1 (List.length !hooked)
;;

let test_queue_cancel_waits_for_the_publishing_child () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let owner_p, resolve_owner = Eio.Promise.create () in
  let deferred, resolve_deferred = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let cancel_context, resolve_cancel_context = Eio.Promise.create () in
  let caller_left, resolve_caller_left = Eio.Promise.create () in
  let projected, resolve_projected = Eio.Promise.create () in
  let last_frame_published = ref false in
  let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "cancel-deferred-child" |> Result.get_ok)
      ~turn_count:1
      ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "cancel checkpoint") |> Result.get_ok in
  let continuation = Keeper_semantic_execution.runtime_retry ~not_before:(Some 100.0)
      ~checkpoint ~assignment_id:"frozen-lane" ~failed_runtime_id:"primary.test_model"
      ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> Result.get_ok in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = owner_ok (claim ()) |> Option.get in
    Owner.defer_direct_runtime_retry owner ~operation_id:operation.operation_id
      ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
    Eio.Promise.resolve resolve_deferred ();
    Eio.Promise.await release;
    last_frame_published := true;
    Owner.Operation_deferred
  in
  let on_queued_operation_cancelled ~keeper_name:_ ~operations =
    check bool "child publishes before the run end" true !last_frame_published;
    Eio.Promise.resolve resolve_projected operations
  in
  let keeper_name = "queue-cancel-deferred-child" in
  let owner = start_owner_with_executor_ready ~operation_ready:(fun ~keeper_name:_ -> true)
      ~on_queued_operation_cancelled ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name
      ~initial_meta:(Some (make_meta keeper_name)) () |> owner_ok in
  Eio.Promise.resolve resolve_owner owner;
  let id = operation_id "kmsg-cancel-deferred-child" in
  Owner.submit_operation owner ~operation_id:id ~source:operation_source
    ~input:(operation_input "defer once") |> owner_ok |> ignore;
  Eio.Promise.await deferred;
  Eio.Fiber.fork ~sw (fun () ->
    let cancelled =
      match Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve resolve_cancel_context context;
        Owner.cancel_queued_operation owner id)
      with
      | Ok _ | Error _ -> false
      | exception Eio.Cancel.Cancelled _ -> true
    in
    Eio.Promise.resolve resolve_caller_left cancelled);
  let context = Eio.Promise.await cancel_context in
  let still_queued = Owner.exact_operation owner id |> owner_ok |> Option.get in
  check bool "no terminal record while the child still publishes" true
    (Chat_operation.state_name still_queued.state = Chat_operation.State_name.Queued);
  Eio.Cancel.cancel context (Failure "cancel while waiting for the publishing child");
  let left = Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
    Ok (Eio.Promise.await caller_left))
  in
  Eio.Promise.resolve resolve_release ();
  (match left with
   | Ok true -> ()
   | Ok false -> fail "cancellation was answered before the child finished"
   | Error `Timeout -> fail "the cancelled caller could not leave before the child finished");
  (match Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
     Ok (Eio.Promise.await projected)) with
   | Ok [ (operation : Chat_operation.t) ] ->
     check bool "the committed cancellation was projected" true
       (Chat_operation.state_name operation.state = Chat_operation.State_name.Cancelled)
   | Ok operations -> failf "expected one projected operation, got %d" (List.length operations)
   | Error `Timeout -> fail "the Owner did not finish the command after the caller left");
  let cancelled = Owner.exact_operation owner id |> owner_ok |> Option.get in
  check bool "the cancellation stayed committed" true
    (Chat_operation.state_name cancelled.state = Chat_operation.State_name.Cancelled)
;;

let test_owner_shutdown_linearizes_and_awaits_child () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"shutdown-owner"
         ~initial_meta:(Some (make_meta "shutdown-owner")))
  in
  let child_started, resolve_child_started = Eio.Promise.create () in
  let release_child, resolve_release_child = Eio.Promise.create () in
  let child_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      child_result
      (Owner.run_autonomous_turn owner (fun () ->
         Eio.Promise.resolve resolve_child_started ();
         Eio.Promise.await release_child)));
  Eio.Promise.await child_started;
  let shutdown_id = Keeper_shutdown_types.Operation_id.generate () in
  (match owner_ok (Owner.begin_shutdown owner ~operation_id:shutdown_id) with
   | Owner.Shutdown_reserved
       { operation_id = reserved
       ; in_flight = Some { lane = Owner.Autonomous; _ }
       } ->
     check bool
       "shutdown reserves the requested operation"
       true
       (Keeper_shutdown_types.Operation_id.equal reserved shutdown_id)
   | Owner.Shutdown_reserved _ -> fail "shutdown lost the active Owner child"
   | Owner.Shutdown_already_reserved _ -> fail "fresh Owner was already reserved");
  check bool
    "shutdown projection publishes the reservation"
    true
    (Option.exists
       (Keeper_shutdown_types.Operation_id.equal shutdown_id)
       (Owner.shutdown_operation_id owner));
  (match Owner.run_maintenance_if_idle owner (fun () -> fail "shutdown admitted turn") with
   | Ok (`Busy (Owner.Shutdown_requested reserved)) ->
     check bool
       "new turn sees typed shutdown owner"
       true
       (Keeper_shutdown_types.Operation_id.equal reserved shutdown_id)
   | Ok (`Busy (Owner.Turn_busy _ | Owner.Admission_paused)) -> fail "shutdown was reported as ordinary busy"
   | Ok (`Ran _) -> fail "shutdown admitted a new turn"
   | Error error -> fail (Owner.error_to_string error));
  (match
     Owner.submit_operation
       owner
       ~operation_id:(operation_id "kmsg-shutdown-rejected")
       ~source:operation_source
       ~input:(operation_input "must reject")
   with
   | Error Owner.Owner_stopping -> ()
   | Error error -> fail (Owner.error_to_string error)
   | Ok _ -> fail "shutdown accepted a new operation");
  let idle_joined = Atomic.make false in
  Eio.Fiber.fork ~sw (fun () ->
    owner_ok (Owner.await_idle_after_shutdown owner);
    Atomic.set idle_joined true);
  Eio.Fiber.yield ();
  check bool "shutdown join waits for the preceding child" false (Atomic.get idle_joined);
  Eio.Promise.resolve resolve_release_child ();
  (match Eio.Stream.take child_result with
   | Ok (`Ran ()) -> ()
   | Ok `Interrupted -> fail "admitted child was reported interrupted"
   | Ok (`Busy _) -> fail "admitted child became busy"
   | Error error -> fail (Owner.error_to_string error));
  while not (Atomic.get idle_joined) do
    Eio.Fiber.yield ()
  done;
  (match owner_ok (Owner.rollback_shutdown owner ~operation_id:shutdown_id) with
   | Owner.Shutdown_rolled_back -> ()
   | Owner.Shutdown_not_reserved -> fail "shutdown reservation disappeared"
   | Owner.Shutdown_reserved_by_other _ -> fail "shutdown owner changed");
  match Owner.run_maintenance_if_idle owner (fun () -> 7) with
  | Ok (`Ran 7) -> ()
  | Ok (`Ran _) -> fail "wrong post-rollback value"
  | Ok (`Busy _) -> fail "rollback did not reopen Owner turns"
  | Error error -> fail (Owner.error_to_string error)
;;

let test_owner_shutdown_restore_and_transition_are_typed () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"shutdown-restore-owner"
         ~initial_meta:(Some (make_meta "shutdown-restore-owner")))
  in
  let first = Keeper_shutdown_types.Operation_id.generate () in
  let successor = Keeper_shutdown_types.Operation_id.generate () in
  (match owner_ok (Owner.restore_shutdown owner ~operation_id:first) with
   | Owner.Shutdown_restored -> ()
   | Owner.Shutdown_already_restored | Owner.Shutdown_restore_conflict _ ->
     fail "fresh shutdown restore failed");
  (match owner_ok (Owner.restore_shutdown owner ~operation_id:successor) with
   | Owner.Shutdown_restore_conflict existing ->
     check bool
       "restore conflict preserves existing owner"
       true
       (Keeper_shutdown_types.Operation_id.equal existing first)
   | Owner.Shutdown_restored | Owner.Shutdown_already_restored ->
     fail "restore overwrote a different shutdown owner");
  (match
     owner_ok
       (Owner.transition_shutdown
          owner
          ~from_operation_id:first
          ~to_operation_id:(Some successor))
   with
   | Owner.Shutdown_transition_applied -> ()
   | Owner.Shutdown_transition_already_applied
   | Owner.Shutdown_transition_reserved_by_other _ ->
     fail "shutdown successor transition failed");
  (match
     owner_ok
       (Owner.transition_shutdown
          owner
          ~from_operation_id:first
          ~to_operation_id:(Some successor))
   with
   | Owner.Shutdown_transition_already_applied -> ()
   | Owner.Shutdown_transition_applied
   | Owner.Shutdown_transition_reserved_by_other _ ->
     fail "shutdown successor replay was not idempotent");
  match
    owner_ok
      (Owner.transition_shutdown
         owner
         ~from_operation_id:successor
         ~to_operation_id:None)
  with
  | Owner.Shutdown_transition_applied ->
    check bool
      "terminal transition clears shutdown projection"
      true
      (Option.is_none (Owner.shutdown_operation_id owner))
  | Owner.Shutdown_transition_already_applied
  | Owner.Shutdown_transition_reserved_by_other _ ->
    fail "terminal shutdown transition failed"
;;

let test_autonomous_children_of_distinct_owners_do_not_cross_block () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let first_started, resolve_first_started = Eio.Promise.create () in
  let release_first, resolve_release_first = Eio.Promise.create () in
  let start keeper_name =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name
         ~initial_meta:(Some (make_meta keeper_name)))
  in
  let first = start "turn-owner-first" in
  let second = start "turn-owner-second" in
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Owner.run_autonomous_turn first (fun () ->
         Eio.Promise.resolve resolve_first_started ();
         Eio.Promise.await release_first)));
  Eio.Promise.await first_started;
  (match Owner.run_autonomous_turn second (fun () -> 7) with
   | Ok (`Ran 7) -> ()
   | Ok (`Ran value) -> failf "wrong second Owner result: %d" value
   | Ok `Interrupted -> fail "nothing interrupted the second Keeper's autonomous child"
   | Ok (`Busy _) -> fail "one Keeper blocked another Keeper's autonomous child"
   | Error error -> fail (Owner.error_to_string error));
  Eio.Promise.resolve resolve_release_first ()
;;

let temp_dir () =
  let path = Filename.temp_file "keeper-owner-registry-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let rec remove_tree path =
  if Sys.file_exists path
  then if Sys.is_directory path
    then (
      Array.iter
        (fun child -> remove_tree (Filename.concat path child))
        (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path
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

let latest_log_seq () =
  match Log.Ring.recent ~limit:1 () with
  | (entry : Log.Ring.entry) :: _ -> entry.seq
  | [] -> -1
;;

let test_same_process_recreate_reopens_purged_operation_store () =
  Eio_main.run @@ fun _env ->
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let keeper_name = "same-process-recreate" in
       let keeper_dir = Filename.concat base_path keeper_name in
       mkdir_p keeper_dir;
       let operation_store_path =
         Filename.concat keeper_dir Keeper_chat_operation_store.database_file
       in
       let persisted = ref None in
       let store : Owner.store =
         { replace = (fun meta -> persisted := Some meta; Ok ())
         ; remove = (fun _meta -> persisted := None; Ok ())
         }
       in
       let meta = make_meta keeper_name in
       let owner =
         owner_ok
           (Owner.start ~base_path:(Filename.dirname operation_store_path)
              ~sw
              ~store
              ~operation_store_path
              ~session_root:(Filename.concat (Filename.dirname operation_store_path) "traces")
              ~now:(fun () -> 42.0)
              ~operation_runner:None
              ~keeper_name
              ~initial_meta:(Some meta))
       in
       let digest = Keeper_meta_json.Snapshot_digest.of_meta meta in
       (match
          owner_ok
            (Owner.apply_meta owner (Reducer.Delete_if_snapshot digest))
        with
        | None -> ()
        | Some _ -> fail "purge fixture retained Keeper metadata");
       remove_tree keeper_dir;
       (match owner_ok (Owner.apply_meta owner (Reducer.Create meta)) with
        | Some recreated -> check string "recreated Keeper" keeper_name recreated.name
        | None -> fail "same-process recreation did not restore Keeper metadata");
       let operation_id = operation_id "kmsg-same-process-recreate" in
       ignore
         (owner_ok
            (Owner.submit_operation
               owner
               ~operation_id
               ~source:operation_source
               ~input:(operation_input "fresh request")));
       check bool
         "recreated operation store exists"
         true
         (Sys.file_exists operation_store_path);
       check bool
         "fresh operation is readable"
         true
         (Option.is_some (owner_ok (Owner.exact_operation owner operation_id))))
;;

(* #52839: the number is durable before [allocate_turn] returns, so an Owner
   started again after a turn died mid-way (no usage commit) hands out the
   next number, never the dead turn's. *)
let test_turn_number_survives_an_owner_restart_without_commit () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-test"));
       let meta = make_meta "alloc-restart" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed owner meta: " ^ detail));
       let with_owner f =
         Eio.Switch.run @@ fun sw ->
         (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
          | Ok _ -> ()
          | Error error -> fail (Owner_registry.install_error_to_string error));
         f ()
       in
       let allocate () =
         match Owner_registry.allocate_turn ~base_path ~keeper_name:meta.name with
         | Ok turn_id -> turn_id
         | Error error -> fail (Owner_registry.command_error_to_string error)
       in
       let persisted () =
         match Keeper_meta_store.read_meta config meta.name with
         | Ok (Some stored) -> stored.runtime
         | Ok None -> fail "allocation removed the keeper meta"
         | Error detail -> fail detail
       in
       let first = with_owner allocate in
       check int "the first turn number" 1 first;
       check int "the number is on disk before the turn runs" 1 (persisted ()).last_turn_id;
       check int "no usage was committed" 0 (persisted ()).usage.total_turns;
       let second = with_owner allocate in
       check int "the restarted Owner hands out a fresh number" 2 second)
;;

(* #52839: a turn for a name with no Keeper is the caller naming something
   absent, so the allocation says so in its type; only an Owner that exists
   and still fails is a refusal. *)
let test_turn_allocation_types_an_absent_keeper () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-test"));
       let meta = make_meta "alloc-present" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed owner meta: " ^ detail));
       Eio.Switch.run @@ fun sw ->
       (match
          Owner_registry.install_from_store
            ~sw ~operation_runner:None config
        with
        | Ok _ -> ()
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (match Keeper_turn_allocation.allocate ~config ~keeper_name:meta.name with
        | Ok turn_id -> check int "a present Keeper gets its first number" 1 turn_id
        | Error (Keeper_turn_allocation.Keeper_absent error)
        | Error (Keeper_turn_allocation.Owner_refused error) ->
          fail (Owner_registry.command_error_to_string error));
       match Keeper_turn_allocation.allocate ~config ~keeper_name:"alloc-absent" with
       | Error (Keeper_turn_allocation.Keeper_absent _) -> ()
       | Error (Keeper_turn_allocation.Owner_refused error) ->
         fail ("an absent Keeper read as an Owner failure: "
               ^ Owner_registry.command_error_to_string error)
       | Ok turn_id ->
         fail (Printf.sprintf "an absent Keeper got turn number %d" turn_id))
;;

let test_root_inventory_loads_and_extends_exactly_once () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-test"));
       let first = make_meta "inventory-first" in
       (match Keeper_meta_store.replace_snapshot config first with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed owner meta: " ^ detail));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "strict startup owner count" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let loaded =
         match Owner_registry.get ~base_path ~keeper_name:first.name with
         | Ok owner -> owner
         | Error error -> fail (Owner_registry.lookup_error_to_string error)
       in
       check bool
         "installed owner owns the v1 operation database"
         true
         (Sys.file_exists
            (Filename.concat
               (Filename.concat (Workspace.keepers_runtime_dir config) first.name)
               Keeper_chat_operation_store.database_file));
       let second = make_meta "inventory-second" in
       (match Owner_registry.create_meta ~base_path second with
        | Ok (Some committed) -> check string "dynamic owner identity" second.name committed.name
        | Ok None -> fail "dynamic owner create removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       let ensured =
         match Owner_registry.get ~base_path ~keeper_name:second.name with
         | Ok owner -> owner
         | Error error -> fail (Owner_registry.lookup_error_to_string error)
       in
       check bool
         "dynamically created owner owns the v1 operation database"
         true
         (Sys.file_exists
            (Filename.concat
               (Filename.concat (Workspace.keepers_runtime_dir config) second.name)
               Keeper_chat_operation_store.database_file));
       let loaded_again =
         match Owner_registry.get ~base_path ~keeper_name:first.name with
         | Ok owner -> owner
         | Error error -> fail (Owner_registry.lookup_error_to_string error)
       in
       check bool "lookup preserves the existing actor" true (loaded == loaded_again);
       check bool "different keeper receives a different actor" false (loaded == ensured);
       (match Owner_registry.create_meta ~base_path first with
        | Error
            (Owner_registry.Command_rejected
              (Owner.Reducer_rejected Reducer.Meta_already_exists)) ->
          ()
        | Error error -> fail ("wrong duplicate create error: " ^ Owner_registry.command_error_to_string error)
        | Ok _ -> fail "duplicate create replaced existing owner metadata");
       check int
         "dynamic owner extends inventory once"
         2
         (Owner_registry.For_testing.installed_owner_count ~base_path);
       (match Owner_registry.all_projections ~base_path with
        | Ok projections -> check int "fleet projection count" 2 (List.length projections)
       | Error error -> fail (Owner_registry.lookup_error_to_string error)))
;;

let test_agent_delegate_submits_owner_operation_without_waiting ?(with_artifact=false) ?(completed_reply=false) ?(media_only=false) ?(with_reply_pool=false) () =
  init_runtime_default_for_tests ();
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let reply_pool = if with_reply_pool then
         Some (Eio.Executor_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env))
         else None in
       Executor_pool_ref.For_testing.with_pool_option reply_pool @@ fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-tool-test"));
       (* Delegate preflight reads the keeper's declared lane from its TOML;
          since #32078 a keeper without one is refused ("sandbox_profile is
          required"), so the fixture declares the lane the way an operator's
          keeper TOML does. *)
       let config_dir = Filename.concat base_path ".masc/config" in
       mkdir_p (Filename.concat config_dir "keepers");
       Masc_test_deps.with_workspace base_path @@ fun () ->
       let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
       write_file
         (Filename.concat keepers_dir "agent-operation-target.toml")
         "[keeper]\nname = \"agent-operation-target\"\ninstructions = \"test keeper\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n";
       let meta = make_meta "agent-operation-target" in
       Keeper_meta_store.replace_snapshot config meta |> Result.get_ok;
       ignore
         (Keeper_registry.For_testing.register
            ~base_path
            meta.name
            meta);
       Owner_registry.install_from_store ~sw ~operation_runner:None config
       |> Result.get_ok
       |> ignore;
       let ctx : _ Keeper_tool_surface.context =
         { config
         ; agent_name = "agent-operation-caller"
         ; sw
         ; clock = Eio.Stdenv.clock env
         ; proc_mgr = None
         ; net = None
         ; publication_recovery_provider =
             Keeper_publication_recovery_availability.non_runtime_provider
         }
       in
       let invocation_ref =
         let request_id =
           Mcp_transport_protocol.request_id_of_yojson (`String "delegate-1")
           |> Result.get_ok
         in
         Tool_invocation_ref.external_mcp
           ~request_id
           ~session_id:"owner-tool-session"
         |> Result.get_ok
       in
       let artifact = if with_artifact then (
         let bytes = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
         let blob = Tool_blob_store.put_durable (Tool_blob_store.create ~base_path) ~bytes ~mime:"image/png" in
         Some (blob, Keeper_peer_artifact_ref.of_blob blob)
       ) else None in
       let args =
         `Assoc
           [ "target", `String meta.name
           ; "prompt", `String "inspect owner state"
           ]
       in
       let args = match artifact, args with
         | Some (_, artifact), `Assoc fields -> `Assoc (("artifacts", `List [Keeper_peer_artifact_ref.to_json artifact]) :: fields)
         | None, args -> args
         | Some _, _ -> fail "invalid test arguments" in
       (* A well-formed sha256 the store does not hold names nothing to hand
          over, so the current state refuses it before anything is queued. *)
       (match artifact with
        | None -> ()
        | Some _ ->
          let absent =
            `Assoc
              [ "target", `String meta.name
              ; "prompt", `String "inspect owner state"
              ; "artifacts", `List [ `String (String.make 64 '0') ]
              ]
          in
          let refused =
            Keeper_tool_surface_ops.handle_keeper_delegate
              ~submitter:(Keeper_tool_surface_ops.Named_caller "agent-operation-caller") ctx absent
          in
          check bool "an absent artifact is a workflow rejection" true
            (Tool_result.failure_class refused = Some Tool_result.Workflow_rejection);
          check bool "the refusal names the absent sha256" true
            (String_util.contains_substring (Tool_result.message refused) (String.make 64 '0'));
          (* A blob the store holds with other bytes is the store's fault. *)
          let store = Tool_blob_store.create ~base_path in
          let damaged : Tool_output.artifact_ref =
            Tool_blob_store.put_durable store ~bytes:"damaged export"
              ~mime:"application/octet-stream"
          in
          let file =
            Filename.concat
              (Filename.concat (Tool_blob_store.root_dir store) (String.sub damaged.sha256 0 2))
              damaged.sha256
          in
          Unix.unlink file;
          Out_channel.with_open_bin file (fun channel ->
            Out_channel.output_string channel "other bytes");
          let unreadable =
            `Assoc
              [ "target", `String meta.name
              ; "prompt", `String "inspect owner state"
              ; "artifacts", `List [ Keeper_peer_artifact_ref.(to_json (of_blob damaged)) ]
              ]
          in
          check bool "a damaged artifact is a runtime failure" true
            (Tool_result.failure_class
               (Keeper_tool_surface_ops.handle_keeper_delegate
                  ~submitter:(Keeper_tool_surface_ops.Named_caller "agent-operation-caller") ctx unreadable)
             = Some Tool_result.Runtime_failure));
       let result =
         Keeper_tool_surface_ops.handle_keeper_delegate
           ~invocation_ref
           ~submitter:(Keeper_tool_surface_ops.Named_caller "agent-operation-caller")
           ctx
           args
       in
       check bool "agent submit returns acceptance" true (Tool_result.is_success result);
       (* The queued message names the artifact by sha256 alone, which the blob
          GC does not count; the delegate's own ledger row has to keep it. *)
       check (list string) "the delegate result retains each named blob for its ledger row"
         (match artifact with None -> [] | Some (_, artifact) -> [ (artifact :> string) ])
         (List.map (fun (blob : Tool_output.artifact_ref) -> blob.sha256)
            (Tool_result.retained_artifacts result));
       let data = Tool_result.data result in
       let operation_id_raw =
         Yojson.Safe.Util.(data |> member "operation_id" |> to_string)
       in
       check string "agent operation is queued" "queued"
         Yojson.Safe.Util.(data |> member "state" |> to_string);
       check bool "first agent operation is new" false
         Yojson.Safe.Util.(data |> member "existing" |> to_bool);
       let repeated =
         Keeper_tool_surface_ops.handle_keeper_delegate
           ~invocation_ref
           ~submitter:(Keeper_tool_surface_ops.Named_caller "agent-operation-caller")
           ctx
           args
       in
       check bool "agent retry is accepted" true (Tool_result.is_success repeated);
       let repeated_data = Tool_result.data repeated in
       check string "agent retry reuses operation id" operation_id_raw
         Yojson.Safe.Util.(repeated_data |> member "operation_id" |> to_string);
       check bool "agent retry returns existing operation" true
         Yojson.Safe.Util.(repeated_data |> member "existing" |> to_bool);
       let operation_id = operation_id operation_id_raw in
       let target = `String meta.name in
       let reference =
         `Assoc
           [ "target", target
           ; "operation_id", `String operation_id_raw
           ]
       in
       let check_cancel_refused expected_state =
         let read () =
           let result = Keeper_tool_surface_ops.keeper_delegate_status_body
             ~config ~caller:"agent-operation-caller" reference in
           check bool "operation remains readable" true (Tool_result.is_success result);
           Tool_result.data result
         in
         let before = read () in
         check string "cancellation precondition" expected_state
           Yojson.Safe.Util.(before |> member "state" |> to_string);
         let result = Keeper_tool_surface_ops.keeper_delegate_cancel_body
           ~config ~caller:"agent-operation-caller" reference in
         (match result with
          | Tool_result.Failed failure ->
            check bool "nonqueued cancellation is a workflow refusal" true
              (failure.class_ = Tool_result.Workflow_rejection);
            check bool "owner error retains its conservative effect boundary" true
              (failure.effect_disposition = Tool_result.Effect_outcome_unknown)
          | Tool_result.Completed _ | Tool_result.Deferred _ ->
            fail "nonqueued cancellation must fail");
         check string "state refusal keeps its public error" "not_queued"
           Yojson.Safe.Util.(Tool_result.data result |> member "error" |> to_string);
         check string "refused cancellation preserves the exact operation"
           (Yojson.Safe.to_string before) (Yojson.Safe.to_string (read ()))
       in
       let status =
         Keeper_tool_surface_ops.keeper_delegate_status_body
           ~config
           ~caller:"agent-operation-caller"
           reference
       in
       check bool "agent status reads operation" true (Tool_result.is_success status);
       check string "agent status is queued" "Queued"
         Yojson.Safe.Util.(Tool_result.data status |> member "state" |> to_string);
       let field_names result =
         match Tool_result.data result with
         | `Assoc fields -> List.map fst fields
         | _ -> []
       in
       List.iter
         (fun field ->
            check bool ("agent status omits the submitted " ^ field) false
              (List.mem field (field_names status)))
         [ "input"; "source" ];
       check bool "a caller watching a screen is not told it will be woken" false
         (List.mem "on_completion" (field_names status));
       (* Several operations in one call: each entry is what the one-operation
          tool returned, an operation that is not found answers with its own
          error without stopping the others, and a malformed element rejects
          the call and names its position. *)
       let missing =
         `Assoc [ "target", target; "operation_id", `String "op-never-submitted" ]
       in
       let many =
         Keeper_tool_surface_ops.keeper_delegate_status_many_body
           ~config
           ~caller:"agent-operation-caller"
           (`Assoc [ "operations", `List [ reference; missing; reference ] ])
       in
       check bool "reading several operations succeeds" true (Tool_result.is_success many);
       (match Tool_result.data many with
        | `Assoc [ ("results", `List [ first; absent; last ]) ] ->
          let data entry = Yojson.Safe.to_string (Yojson.Safe.Util.member "data" entry) in
          check string "the first entry is the one-operation read"
            (Yojson.Safe.to_string (Tool_result.data status)) (data first);
          check int "the entries keep the order given" 2
            Yojson.Safe.Util.(last |> member "index" |> to_int);
          check string "an operation that is not found says so" "unknown_operation"
            Yojson.Safe.Util.(absent |> member "error" |> member "error" |> to_string);
          check bool "the entry that failed carries no data" true
            (Yojson.Safe.Util.member "data" absent = `Null);
          check string "the entry after it is still read" (data first) (data last)
        | other -> fail ("unexpected results: " ^ Yojson.Safe.to_string other));
       let malformed =
         Keeper_tool_surface_ops.keeper_delegate_status_many_body
           ~config
           ~caller:"agent-operation-caller"
           (`Assoc [ "operations", `List [ reference; `String "op" ] ])
       in
       check bool "a malformed element rejects the call" false
         (Tool_result.is_success malformed);
       check bool "the rejection names the element" true
         (String_util.contains_substring
            (Yojson.Safe.to_string (Tool_result.data malformed)) "operations[1]");
       check bool "an empty list rejects the call" false
         (Tool_result.is_success
            (Keeper_tool_surface_ops.keeper_delegate_status_many_body
               ~config
               ~caller:"agent-operation-caller"
               (`Assoc [ "operations", `List [] ])));
       (* A caller that has not submitted yet reads the queue first, and a
          name the inventory does not hold answers with a reason, not facts. *)
       let read_targets extra =
         let args = `Assoc
           (("names", `List [ target; `String "keeper-nobody-installed" ]) :: extra) in
         match Keeper_tool_surface.dispatch ctx ~name:"masc_keeper_delegate_targets" ~args with
         | None -> fail "delegate targets did not dispatch"
         | Some result -> result
       in
       let targets = read_targets [] in
       check bool "targets reads the queue" true (Tool_result.is_success targets);
       (match Tool_result.data targets with
        | `Assoc [ ("targets", `List [ `Assoc queued; `Assoc absent ]) ] ->
          check bool "the ordinary queue read omits the roster" false
            (List.mem_assoc "roster" queued);
          check int "the accepted operation is the one waiting" 1
            Yojson.Safe.Util.(`Assoc queued |> member "queued_count" |> to_int);
          check bool "the queue reports how long its oldest operation has waited" true
            (List.mem_assoc "oldest_queued_age_s" queued);
          check string "a name the inventory lacks says why" "unknown_keeper"
            Yojson.Safe.Util.(`Assoc absent |> member "unavailable" |> to_string)
        | other -> fail ("unexpected targets body: " ^ Yojson.Safe.to_string other));
       let with_roster = read_targets [ "include_roster", `Bool true ] in
       (match Tool_result.data with_roster with
        | `Assoc [ ("targets", `List [ `Assoc queued; `Assoc absent ]) ] ->
          let expected = Keeper_tool_surface_ops.keeper_list_row_json_of_shape
              ~shape:Roster_row ~runtime_class:"keeper" config meta.name in
          check bool "the registered target has a short reading" true (Option.is_some expected);
          check (option json) "the same short status accompanies the queue" expected
            (List.assoc_opt "roster" queued);
          check int "the same operation still waits" 1
            Yojson.Safe.Util.(`Assoc queued |> member "queued_count" |> to_int);
          check bool "an unknown name has no roster" false (List.mem_assoc "roster" absent)
        | other -> fail ("unexpected roster body: " ^ Yojson.Safe.to_string other));
       let operation =
         match
           Owner_registry.exact_operation
             ~base_path
             ~keeper_name:meta.name
             operation_id
         with
         | Ok (Some operation) -> operation
         | Ok None -> fail "accepted agent operation is missing"
         | Error error -> fail (Owner_registry.command_error_to_string error)
       in
       let source =
         match Keeper_chat_operation_payload.source_of_json operation.source with
         | Ok source -> source
         | Error detail -> fail detail
       in
       check bool "agent operation keeps agent surface" true
         (match source.surface with Surface_ref.Agent -> true | _ -> false);
       let input =
         match operation.input with
         | None -> fail "queued agent operation lost its input"
         | Some input ->
           (match Keeper_chat_operation_payload.input_of_json input with
            | Ok input -> input
            | Error detail -> fail detail)
       in
       (match artifact with
        | None -> check string "agent operation keeps prompt" "inspect owner state" input.message
        | Some (blob, artifact) ->
          let encoded = List.hd (List.rev (String.split_on_char '\n' input.message)) in
          let observed = match Yojson.Safe.from_string encoded with
            | `List [item] -> Keeper_peer_artifact_ref.of_json item |> Result.get_ok
            | _ -> fail "queued operation lost its artifact reference" in
          check string "queued artifact SHA" (artifact :> string) (observed :> string);
          let fetched = Keeper_peer_artifact.fetch ~config observed |> Result.get_ok in
          check int "queued artifact bytes" blob.Tool_output.bytes
            (String.length fetched.Keeper_peer_artifact.content));
       if completed_reply then begin
         let turn_ref = Ids.Turn_ref.make ~trace_id:"owned-delegate" ~absolute_turn:7 in
         let full_reply = if media_only then "" else "REVIEW-BEGIN\n" ^ String.make 900 'x' ^ "\nREVIEW-END" in
         Keeper_chat_store.append_turn ~base_dir:base_path ~keeper_name:meta.name
           ~user_content:"PRIVATE-USER-INPUT" ~user_attachments:[]
           ~tool_calls:[{Keeper_chat_store.call_id="private-tool"; execution_id=None;
             call_name="Read"; args="PRIVATE-TOOL-INPUT"}]
           ~turn_ref ~assistant_content:"INTERMEDIATE-UNPROVENANCED-ASSISTANT" ();
         let delivery_key = Keeper_chat_delivery_identity.Operation
           (Keeper_chat_delivery_identity.Request_id.of_string operation_id_raw |> Result.get_ok) in
         Keeper_chat_store.append_assistant_message_once ~base_dir:base_path
           ~keeper_name:meta.name ~delivery_key ~turn_ref ~content:full_reply
           ~blocks:[Keeper_chat_blocks.Image {src="https://example.invalid/delegated.png";cap=None;mime_type=None}] ()
         |> Result.get_ok |> ignore;
         Keeper_chat_store.append_request_failure_once ~base_dir:base_path
           ~keeper_name:meta.name ~turn_ref
           ~delivery_key:(Keeper_chat_delivery_identity.Operation
             (Keeper_chat_delivery_identity.Request_id.of_string "separate-failed-operation" |> Result.get_ok))
           ~content:"TRANSPORT-FAILURE-MUST-NOT-BECOME-REPLY" () |> Result.get_ok |> ignore;
         Keeper_chat_store.append_assistant_message_result ~base_dir:base_path
           ~keeper_name:meta.name
           ~turn_ref:(Ids.Turn_ref.make ~trace_id:"owned-delegate" ~absolute_turn:8)
           ~content:"OTHER-TURN-REPLY" () |> Result.get_ok |> ignore;
         let other_key = Keeper_chat_delivery_identity.Operation
           (Keeper_chat_delivery_identity.Request_id.of_string "different-owned-operation" |> Result.get_ok) in
         Keeper_chat_store.append_assistant_message_once ~base_dir:base_path
           ~keeper_name:meta.name ~delivery_key:other_key ~turn_ref
           ~content:"SAME-TURN-WRONG-OPERATION" () |> Result.get_ok |> ignore;
         let owner = Owner_registry.get ~base_path ~keeper_name:meta.name |> Result.get_ok in
         ignore (owner_ok (Owner.claim_next_operation owner));
         check_cancel_refused "Running";
         ignore (owner_ok (Owner.succeed_running_operation owner ~operation_id
           ~outcome_ref:(Ids.Turn_ref.to_string turn_ref)));
         check_cancel_refused "Succeeded";
         let read caller = Keeper_tool_surface_ops.keeper_delegate_status_body
           ~config ~caller reference in
         let status = read "agent-operation-caller" in
         check bool "completed owned operation is readable" true (Tool_result.is_success status);
         let reply = Yojson.Safe.Util.member "completed_reply" (Tool_result.data status) in
         check string "reply is available" "available"
           Yojson.Safe.Util.(reply |> member "status" |> to_string);
         check string "exact terminal turn retained" (Ids.Turn_ref.to_string turn_ref)
           Yojson.Safe.Util.(reply |> member "turn_ref" |> to_string);
         let replies = Yojson.Safe.Util.(reply |> member "replies" |> to_list) in
         check int "only exact utterance returned" 1 (List.length replies);
         check string "full review survives preview boundary" full_reply
           Yojson.Safe.Util.(List.hd replies |> member "text" |> to_string);
         check bool "persisted media survives completed reply projection" true
           (Yojson.Safe.Util.member "blocks" (List.hd replies) = Keeper_chat_blocks.blocks_to_yojson
             [Keeper_chat_blocks.Image {src="https://example.invalid/delegated.png";cap=None;mime_type=None}]);
         let denied = read "different-agent" in
         check bool "other caller cannot read completed body" false (Tool_result.is_success denied);
         check bool "denial does not expose full reply" false
           (String_util.contains_substring (Yojson.Safe.to_string (Tool_result.data denied)) "REVIEW-BEGIN");
         let check_unavailable label expected outcome_ref =
           let reply = Keeper_tool_surface_ops.completed_delegate_reply
             ~base_dir:base_path ~keeper_name:meta.name ~delivery_key ~outcome_ref in
           check string (label ^ " is unavailable") "unavailable"
             Yojson.Safe.Util.(reply |> member "status" |> to_string);
           check string (label ^ " preserves cause") expected
             Yojson.Safe.Util.(reply |> member "reason" |> to_string)
         in
         check_unavailable "invalid turn reference" "invalid_outcome_ref" "not-a-turn";
         check_unavailable "missing exact reply" "reply_not_found"
           (Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id:"owned-delegate" ~absolute_turn:999));
         let chat_path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name:meta.name in
         let original = In_channel.with_open_bin chat_path In_channel.input_all in
         write_file chat_path (original ^ "{torn-chat-row\n");
         check_unavailable "unreadable chat authority" "chat_store_unavailable"
           (Ids.Turn_ref.to_string turn_ref)
       end else begin
       let cancelled =
         Keeper_tool_surface_ops.keeper_delegate_cancel_body
           ~config
           ~caller:"agent-operation-caller"
           reference
       in
       check bool "agent cancel settles queued operation" true
         (Tool_result.is_success cancelled);
       check string "agent cancel is terminal" "Cancelled"
         Yojson.Safe.Util.(Tool_result.data cancelled |> member "state" |> to_string);
       check_cancel_refused "Cancelled";
       (* A Keeper that delegates is answered on its own event queue and woken
          for it, so a still-pending answer says so in the result it reads.
          The caller above watches a screen and is not told it. *)
       let asker_meta = make_meta "agent-operation-asker" in
       Keeper_meta_store.replace_snapshot config asker_meta |> Result.get_ok;
       ignore
         (Keeper_registry.For_testing.register ~base_path asker_meta.name asker_meta);
       let asker_invocation_ref =
         let request_id =
           Mcp_transport_protocol.request_id_of_yojson (`String "delegate-asker")
           |> Result.get_ok
         in
         Tool_invocation_ref.external_mcp
           ~request_id
           ~session_id:"owner-tool-session"
         |> Result.get_ok
       in
       let submitted =
         Keeper_tool_surface_ops.handle_keeper_delegate
           ~invocation_ref:asker_invocation_ref
           ~submitter:
             (Keeper_tool_surface_ops.Own_turn
                (Keeper_dispatch_ref.Turn_caller.of_running_turn asker_meta))
           ctx
           args
       in
       check bool "a Keeper's delegate is accepted" true (Tool_result.is_success submitted);
       let asker_reference =
         `Assoc
           [ "target", target
           ; "operation_id"
           , Yojson.Safe.Util.member "operation_id" (Tool_result.data submitted)
           ]
       in
       let asker_read () =
         Keeper_tool_surface_ops.keeper_delegate_status_body
           ~config
           ~caller:asker_meta.name
           asker_reference
         |> Tool_result.data
       in
       let check_woken_notice state data =
         check string ("the Keeper's operation is " ^ state) state
           Yojson.Safe.Util.(data |> member "state" |> to_string);
         check string
           ("a " ^ state ^ " answer to a Keeper says it will be woken")
           Keeper_tool_surface_ops.keeper_completion_wake_notice
           Yojson.Safe.Util.(data |> member "on_completion" |> to_string)
       in
       check_woken_notice "Queued" (asker_read ());
       let owner = Owner_registry.get ~base_path ~keeper_name:meta.name |> Result.get_ok in
       ignore (owner_ok (Owner.claim_next_operation owner));
       check_woken_notice "Running" (asker_read ());
       (* An MCP client or an HTTP route names itself with a string. Giving the
          registered asker's name does not make its delegate the asker's: the
          stored operation names no sender Keeper, so its line is an agent
          session's under that name, and the turn it starts gets the tool
          approval gate. The asker's own turn above is Keeper work and gets
          none. Both read the stored source, as the turn does. *)
       let speaker_of submission =
         let operation_id =
           match
             Chat_operation.Operation_id.of_string
               Yojson.Safe.Util.(
                 Tool_result.data submission |> member "operation_id" |> to_string)
           with
           | Ok operation_id -> operation_id
           | Error detail -> fail detail
         in
         let operation =
           match
             Owner_registry.exact_operation ~base_path ~keeper_name:meta.name operation_id
           with
           | Ok (Some operation) -> operation
           | Ok None -> fail "submitted delegate operation is missing"
           | Error error -> fail (Owner_registry.command_error_to_string error)
         in
         let source =
           match Keeper_chat_operation_payload.source_of_json operation.source with
           | Ok source -> source
           | Error detail -> fail detail
         in
         let request =
           match
             Server_routes_http_keeper_stream.For_testing.parse_request
               ~media_store:(Agent_core.History.Memory_store.create ())
               {|{"request_id":"req-approval-gate","name":"agent-operation-target","message":"run it"}|}
           with
           | Ok request -> request
           | Error detail -> fail detail
         in
         let request =
           { request with
             Server_routes_http_keeper_stream.channel = source.channel
           ; sender = Server_routes_http_keeper_stream.request_sender_of_source source
           }
         in
         Server_routes_http_keeper_stream.For_testing.chat_speaker_of_request request
       in
       let gets_approval_gate submission =
         Server_routes_http_keeper_stream.For_testing.approval_gate_for_speaker
           (speaker_of submission)
           ~create:(fun () -> ())
         |> Option.is_some
       in
       let named_after_the_asker =
         Keeper_tool_surface_ops.handle_keeper_delegate
           ~submitter:(Keeper_tool_surface_ops.Named_caller asker_meta.name)
           ctx
           args
       in
       check bool "a caller naming a registered Keeper is accepted" true
         (Tool_result.is_success named_after_the_asker);
       let named_speaker = speaker_of named_after_the_asker in
       check string "a caller naming a registered Keeper speaks as an agent session"
         "agent_session"
         (Keeper_chat_store.authority_label named_speaker.speaker_authority);
       check (option string) "the agent session keeps the name it gave"
         (Some asker_meta.name) named_speaker.speaker_id;
       check string "the Keeper's own delegate speaks as that Keeper" "keeper"
         (Keeper_chat_store.authority_label (speaker_of submitted).speaker_authority);
       check bool "a caller naming a registered Keeper keeps the approval gate" true
         (gets_approval_gate named_after_the_asker);
       check bool "the Keeper's own delegate runs without the approval gate" false
         (gets_approval_gate submitted)
       end)
;;

(* An id padded to the length of the ids the delegate tool issues: "kmsg-" and
   32 hex digits. *)
let delegate_length_id head = head ^ String.make (37 - String.length head) '0'

(* The operations are submitted to the Owner with chosen ids and submitters, so
   which of them begin alike is part of the fixture. *)
let test_delegate_refusal_names_only_the_callers_own_operation () =
  init_runtime_default_for_tests ();
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-tool-test"));
       let config_dir = Filename.concat base_path ".masc/config" in
       mkdir_p (Filename.concat config_dir "keepers");
       Masc_test_deps.with_workspace base_path @@ fun () ->
       let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
       write_file
         (Filename.concat keepers_dir "delegate-lookup-target.toml")
         "[keeper]\nname = \"delegate-lookup-target\"\ninstructions = \"test keeper\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n";
       let meta = make_meta "delegate-lookup-target" in
       Keeper_meta_store.replace_snapshot config meta |> Result.get_ok;
       ignore (Keeper_registry.For_testing.register ~base_path meta.name meta);
       Owner_registry.install_from_store ~sw ~operation_runner:None config
       |> Result.get_ok
       |> ignore;
       let submit id source =
         match
           Owner_registry.submit_operation
             ~base_path
             ~keeper_name:meta.name
             ~operation_id:(operation_id id)
             ~source
             ~input:
               (Keeper_chat_operation_payload.input_to_json
                  ~message:"inspect owner state" ~user_blocks:[]
                  ~turn_instructions:None ~surface_context:None ~attachments:[])
         with
         | Ok _ -> ()
         | Error error -> fail (Owner_registry.command_error_to_string error)
       in
       let submitted_by actor =
         let thread_id = "keeper:delegate-lookup-target" in
         let continuation_channel =
           match Keeper_continuation_channel.dashboard ~thread_id with
           | Ok channel -> channel
           | Error detail -> fail detail
         in
         match
           Keeper_chat_operation_payload.source_to_json ~submitted_by:actor ~thread_id
             ~continuation_channel ~surface:Surface_ref.Agent ~channel:""
             ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
             ~conversation_id:None ~external_message_id:None ~workspace_id:None
             ~extra_mentions:[] ~sender_keeper:None
             ~user_row_origin:Keeper_chat_store.Needs_append
         with
         | Ok source -> source
         | Error detail -> fail detail
       in
       let a_one = delegate_length_id "kmsg-0a1b2c3d" in
       let a_long = delegate_length_id "kmsg-77" in
       let a_two1 = delegate_length_id "kmsg-9999aaaa" in
       let a_two2 = delegate_length_id "kmsg-9999bbbb" in
       (* The same first twelve characters as [a_one]. *)
       let b_near = delegate_length_id "kmsg-0a1b2c3e" in
       (* Another caller's whole id that [a_long] begins with. *)
       let b_short = "kmsg-77" in
       (* A row whose source cannot be read, beginning like [a_one]. *)
       let x_raw = delegate_length_id "kmsg-0a1b2c3f" in
       let a_one_head = String.sub a_one 0 13 in
       let a_two1_head = String.sub a_two1 0 13 in
       let reference given =
         `Assoc [ "target", `String meta.name; "operation_id", `String given ]
       in
       let status ~caller given =
         Keeper_tool_surface_ops.keeper_delegate_status_body
           ~config ~caller (reference given)
       in
       let cancel ~caller given =
         Keeper_tool_surface_ops.keeper_delegate_cancel_body
           ~config ~caller (reference given)
       in
       let field_names result =
         match Tool_result.data result with
         | `Assoc fields -> List.map fst fields |> List.sort String.compare
         | other -> fail ("not an object: " ^ Yojson.Safe.to_string other)
       in
       let string_field name result =
         Yojson.Safe.Util.(Tool_result.data result |> member name |> to_string)
       in
       let optional_field name result =
         Yojson.Safe.Util.(Tool_result.data result |> member name |> to_string_option)
       in
       let one_of_yours = Some "operation_id_begins_one_of_yours" in
       let several_of_yours = Some "operation_id_begins_several_of_yours" in
       (* Another caller's operations do not change any answer: the same
          questions are asked before and after they exist. *)
       List.iter (fun id -> submit id (submitted_by "caller-a"))
         [ a_one; a_long; a_two1; a_two2 ];
       let questions =
         [ b_near, (None, None)
         ; String.sub b_near 0 13, (None, None)
         ; "kmsg-0a1b2c3", (one_of_yours, Some a_one)
         ; b_short, (one_of_yours, Some a_long)
         ; "kmsg-", (several_of_yours, None)
         ]
       in
       let ask () =
         List.map (fun (given, _) -> status ~caller:"caller-a" given) questions
       in
       let before = ask () in
       List.iter2
         (fun (given, expected) answer ->
            check (pair (option string) (option string))
              ("answer for " ^ given)
              expected
              (optional_field "error_kind" answer, optional_field "operation_id" answer))
         questions before;
       submit b_near (submitted_by "caller-b");
       submit b_short (submitted_by "caller-b");
       submit x_raw operation_source;
       List.iter2
         (fun (given, _) (before, after) ->
            check json ("another caller leaves the answer for " ^ given)
              (Tool_result.data before) (Tool_result.data after);
            check bool ("refused as a workflow rejection: " ^ given) true
              (Tool_result.failure_class before = Some Tool_result.Workflow_rejection
               && Tool_result.failure_class after = Some Tool_result.Workflow_rejection))
         questions
         (List.combine before (ask ()));
       (* The typed answer. *)
       let describe = function
         | Ok (Keeper_delegate_own_operation.Own operation) ->
           "own " ^ Chat_operation.Operation_id.to_string operation.operation_id
         | Ok (Keeper_delegate_own_operation.Not_own No_counted_operation) ->
           "not own, none"
         | Ok (Keeper_delegate_own_operation.Not_own (One_counted_operation id)) ->
           "not own, one " ^ Chat_operation.Operation_id.to_string id
         | Ok (Keeper_delegate_own_operation.Not_own Several_counted_operations) ->
           "not own, several"
         | Error (Keeper_delegate_own_operation.Owner_command_failed error) ->
           "owner command failed: " ^ Owner_registry.command_error_to_string error
         | Error (Keeper_delegate_own_operation.Source_unreadable _) ->
           "source unreadable"
       in
       let check_found ~caller given expected =
         check string (caller ^ " names " ^ given) expected
           (describe
              (Keeper_delegate_own_operation.find
                 ~base_path ~caller ~keeper_name:meta.name (operation_id given)))
       in
       check_found ~caller:"caller-a" a_one ("own " ^ a_one);
       check_found ~caller:"caller-a" a_one_head ("not own, one " ^ a_one);
       check_found ~caller:"caller-a" "kmsg-0a1b2c3" ("not own, one " ^ a_one);
       check_found ~caller:"caller-a" b_near "not own, none";
       check_found ~caller:"caller-a" b_short ("not own, one " ^ a_long);
       check_found ~caller:"caller-a" "kmsg-9999" "not own, several";
       check_found ~caller:"caller-a" "kmsg-ffff" "not own, none";
       check_found ~caller:"caller-a" x_raw "source unreadable";
       check_found ~caller:"caller-b" a_one_head "not own, none";
       (* The refusal's fields. *)
       let refused = status ~caller:"caller-a" a_one_head in
       check bool "a beginning is not read as an id" false
         (Tool_result.is_success refused);
       check bool "the refusal is a workflow rejection" true
         (Tool_result.failure_class refused = Some Tool_result.Workflow_rejection);
       check string "the public error is unchanged" "unknown_operation"
         (string_field "error" refused);
       check (option string) "one of the caller's begins with it" one_of_yours
         (optional_field "error_kind" refused);
       check string "the given text" a_one_head (string_field "given" refused);
       check string "the whole id" a_one (string_field "operation_id" refused);
       check string "the target" meta.name (string_field "target" refused);
       let read = status ~caller:"caller-a" (string_field "operation_id" refused) in
       check bool "the named id is readable" true (Tool_result.is_success read);
       check string "the named operation is queued" "Queued" (string_field "state" read);
       let several = status ~caller:"caller-a" "kmsg-9999" in
       check (option string) "several of the caller's begin with it" several_of_yours
         (optional_field "error_kind" several);
       check bool "several name no id" false
         (List.mem "operation_id" (field_names several));
       check (list string) "nothing of the caller's begins with it"
         [ "error"; "message" ]
         (field_names (status ~caller:"caller-a" "kmsg-ffff"));
       check (list string) "another caller is told nothing"
         [ "error"; "message" ]
         (field_names (status ~caller:"caller-b" a_one_head));
       (* Cancel acts on a whole id only. *)
       let cancel_refused = cancel ~caller:"caller-a" a_one_head in
       check bool "a beginning cancels nothing" false
         (Tool_result.is_success cancel_refused);
       check json "cancel and status refuse alike"
         (Tool_result.data refused) (Tool_result.data cancel_refused);
       check string "the operation is still queued" "Queued"
         (string_field "state" (status ~caller:"caller-a" a_one));
       let cancelled = cancel ~caller:"caller-a" a_one in
       check bool "the whole id cancels" true (Tool_result.is_success cancelled);
       check string "cancelled" "Cancelled" (string_field "state" cancelled);
       check string "a finished operation is still named" a_one
         (string_field "operation_id" (status ~caller:"caller-a" a_one_head));
       (* Several lookups in one call. *)
       let many =
         Keeper_tool_surface_ops.keeper_delegate_status_many_body
           ~config
           ~caller:"caller-a"
           (`Assoc [ "operations", `List [ reference a_long; reference a_two1_head ] ])
       in
       match Tool_result.data many with
       | `Assoc [ ("results", `List [ first; second ]) ] ->
         check bool "the whole id is read" true
           (Yojson.Safe.Util.member "data" first <> `Null);
         check json "an entry refuses as the one-operation tool does"
           (Tool_result.data (status ~caller:"caller-a" a_two1_head))
           (Yojson.Safe.Util.member "error" second)
       | other -> fail ("unexpected results: " ^ Yojson.Safe.to_string other))
;;

let test_connector_submit_uses_owner_operation_idempotency () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let clock = Eio.Stdenv.clock env in
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "connector-owner-test"));
       let meta = make_meta "connector-owner" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok 1 -> ()
        | Ok count -> failf "unexpected owner count %d" count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let continuation =
         match
           Keeper_continuation_channel.discord
             ~guild_id:(Some "guild-1")
             ~channel_id:"channel-1"
             ~parent_channel_id:None
             ~thread_id:None
             ~user_id:"user-1"
             ()
         with
         | Ok continuation -> continuation
         | Error detail -> fail detail
       in
       let delivery : Gate_keeper_backend.connector_delivery =
         { continuation_channel = continuation
         ; fork_candidate = None
         ; mention_source = Gate_keeper_backend.Recorded_mentions
             (Keeper_lane_mentions.mention_ids_of_content "hello @teammate")
         ; surface =
             Surface_ref.Discord
               { guild_id = Some "guild-1"
               ; channel_id = "channel-1"
               ; channel_name = None
               ; parent_channel_id = None
               ; thread_id = None
               }
         ; conversation_id = Some "discord:guild-1:channel:channel-1"
         ; external_message_id = Some "message-1"
         ; attachments = []
         ; workspace_id = Some "guild-1"
         }
       in
       let submit ?(delivery = delivery) ?(key = "discord-msg-message-1") content =
         Gate_keeper_backend.accept_connector
           ~delivery
           ~clock
           ~config
           ~channel:"discord"
           ~channel_user_id:"user-1"
           ~channel_user_name:"User One"
           ~channel_workspace_id:"guild-1"
           ~keeper_name:meta.name
           ~idempotency_key:key
           ~metadata:[ "mentions_bound_keeper", "true" ]
           ~content
       in
       let accepted_request_id = function
         | Gate_protocol.Reply { message_request = Some request; _ } -> request.request_id
         | Gate_protocol.Reply { message_request = None; _ } -> fail "missing operation ACK"
         | Keeper_error_result detail -> fail detail
         | Unavailable_result -> fail "owner unexpectedly unavailable"
       in
       let display = "hello @teammate\n\n@caption" in
       check string
         "connector request id is operation id"
         "discord-msg-message-1"
         (accepted_request_id (submit display));
       check string
         "same connector retry deduplicates"
         "discord-msg-message-1"
         (accepted_request_id (submit display));
       (match submit "different" with
        | Gate_protocol.Keeper_error_result _ -> ()
        | Reply _ | Unavailable_result -> fail "different payload reused operation id");
       let module Payload = Keeper_chat_operation_payload in
       let queued_source key =
         match Owner_registry.exact_operation ~base_path ~keeper_name:meta.name (operation_id key) with
         | Ok (Some operation) ->
           check bool "connector operation remains queued" true
             (match operation.state with Chat_operation.Queued -> true | _ -> false);
           (match Payload.source_of_json operation.source with
            | Error detail -> fail detail
            | Ok source -> source)
         | Ok None -> fail "connector operation disappeared"
         | Error error -> fail (Owner_registry.command_error_to_string error)
       in
       let key = "discord-msg-message-1" in
       let source = queued_source key in
       let names = List.map Keeper_identity.Keeper_id.to_string in
       let expected = [ "connector-owner"; "teammate" ] in
       check (list string) "queue carries authored and structured mentions" expected
         (names source.extra_mentions);
       let module Identity = Keeper_chat_delivery_identity in
       let request = Identity.Request_id.of_string key |> Result.get_ok in
       (match Keeper_chat_store.append_user_message_once ~base_dir:base_path ~keeper_name:meta.name
                ~delivery_key:(Identity.Operation request) ~surface:source.surface ~content:display
                ~mention_policy:(Payload.mention_policy source.surface) ~extra_mentions:source.extra_mentions () with
        | Error detail -> fail detail
        | Ok _ -> ());
       (match Keeper_chat_store.load ~base_dir:base_path ~keeper_name:meta.name with
        | [stored] ->
          check string "queued rich content stays intact" display stored.content;
          check (list string) "reading the row adds no caption mention" expected (names stored.mentions)
        | _ -> fail "expected one persisted Discord message");
       let key = "discord-msg-message-2" in
       let delivery = { delivery with mention_source = Gate_keeper_backend.Message_body; external_message_id = Some "message-2" } in
       check string "plain connector delivery accepted" key
         (accepted_request_id (submit ~delivery ~key "hello @colleague"));
       check (list string) "plain content still contributes mentions when no enrichment was provided"
         [ "colleague"; "connector-owner" ] (names (queued_source key).extra_mentions))
;;

let test_gate_dispatch_accepts_external_speaker_as_durable_operation () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let clock = Eio.Stdenv.clock env in
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "gate-dispatch-test"));
       let meta = make_meta "gate-dispatch-owner" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match
          Owner_registry.install_from_store
            ~sw
            ~operation_runner:None
            config
        with
        | Ok 1 -> ()
        | Ok count -> failf "unexpected owner count %d" count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let dispatch = Gate_keeper_backend.dispatch ~clock ~config in
       let msg : Channel_gate.inbound_message =
         { channel = "discord"
         ; channel_user_id = "123456789"
         ; channel_user_name = "user#1234"
         ; channel_workspace_id = "987654321"
         ; keeper_name = meta.name
         ; content = "What is the project status?"
         ; idempotency_key = "gate-msg-1"
         ; metadata = []
         }
       in
       (match Channel_gate.handle_inbound ~dispatch msg with
        | Error gate_err -> fail (Channel_gate.gate_error_to_string gate_err)
        | Ok out ->
          (match out.message_request with
           | Some request ->
             check string "request_id is operation id" "gate-msg-1" request.request_id;
             check string "status is queued" "queued"
               (Gate_protocol.message_request_status_to_string request.status)
           | None -> fail "expected message_request on gate acceptance"));
       let op_id = operation_id "gate-msg-1" in
       (match Owner_registry.exact_operation ~base_path ~keeper_name:meta.name op_id with
        | Ok (Some operation) ->
          (match Keeper_chat_operation_payload.source_of_json operation.source with
           | Error detail -> fail ("persisted gate source failed decode: " ^ detail)
           | Ok source ->
             check string "external speaker retained" "123456789" source.channel_user_id;
             (match source.continuation_channel with
              | Keeper_continuation_channel.Gate
                  { channel = "discord"
                  ; workspace_id = Some "987654321"
                  ; conversation_id = Some "gate:discord:workspace:987654321"
                  ; user_id = "123456789"
                  } -> ()
              | _ -> fail "expected Gate continuation channel"))
        | Ok None -> fail "accepted gate operation missing from owner store"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       let dm_msg =
         { msg with
           channel = ""
         ; channel_workspace_id = ""
         ; idempotency_key = "gate-msg-dm-1"
         }
       in
       (match Channel_gate.handle_inbound ~dispatch dm_msg with
        | Error gate_err -> fail (Channel_gate.gate_error_to_string gate_err)
        | Ok _ -> ());
       (match
          Channel_gate.handle_inbound
            ~dispatch
            { msg with keeper_name = "missing-keeper"; idempotency_key = "gate-msg-missing" }
        with
        | Error Channel_gate.Dispatch_unavailable -> ()
        | Error other -> fail ("expected Dispatch_unavailable, got " ^ Channel_gate.gate_error_to_string other)
        | Ok _ -> fail "missing keeper must not succeed");
       match
         Channel_gate.handle_inbound
           ~dispatch
           { msg with content = "different content" }
       with
       | Error (Channel_gate.Keeper_error _) -> ()
       | Error other -> fail ("expected Keeper_error, got " ^ Channel_gate.gate_error_to_string other)
       | Ok _ -> fail "idempotency conflict must not return Reply")
;;

let test_telegram_poll_receipt_is_persisted_owner_operation () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path=temp_dir () in
  Fun.protect ~finally:(fun()->remove_tree base_path) (fun()->
    Eio.Switch.run @@ fun sw ->
    let clock=Eio.Stdenv.clock env in
    let config=Workspace.default_config base_path in
    ignore(Workspace.init config ~agent_name:(Some "telegram-owner-test"));
    let meta=make_meta "telegram-owner" in
    (match Keeper_meta_store.replace_snapshot config meta with Ok () -> () | Error detail -> fail detail);
    (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
     | Ok 1 -> () | Ok _ -> fail "owner count" | Error error -> fail(Owner_registry.install_error_to_string error));
    let post ~url ~body =
      match Filename.basename(Uri.path(Uri.of_string url)) with
      | "getMe" -> Ok(200,{|{"ok":true,"result":{"id":777,"is_bot":true,"first_name":"Bot"}}|})
      | "getUpdates" when Yojson.Safe.Util.member "offset" (Yojson.Safe.from_string body)=`Null ->
        Ok(200,{|{"ok":true,"result":[{"update_id":99,"message":{"message_id":8,"chat":{"id":-1005},"message_thread_id":7,"from":{"id":123,"is_bot":false,"first_name":"Ada"},"text":"original"}}]}|})
      | "getUpdates" -> Ok(200,{|{"ok":true,"result":[]}|})
      | _ -> fail "unexpected API request" in
    let client=match Telegram_rest_client.create ~token:"fixture" with Ok v->v | Error _->fail "client" in
    let custody=match Telegram_poll_custody.open_cursor ~post ~clock ~client
      ~path:(fun ~bot_user_id:_ -> Filename.concat base_path "telegram-cursor.json") () with
      | Ok v->v | Error error -> fail(Format.asprintf "%a" Telegram_poll_custody.pp_error error) in
    let seen_id=ref None in
    let accept ~operation_id update =
      seen_id:=Some operation_id;
      Server_telegram_in_process_gateway.For_testing.accept_update
        ~claim_root:(Filename.concat base_path "telegram-claims") ~bot_user_id:777L ~operation_id
        ~resolve:(fun ~channel_id:_ -> Ok(Some meta.name))
        ~dispatch_for_delivery:(fun delivery->Gate_keeper_backend.accept_connector ~delivery ~clock ~config) update in
    let step ()=match Telegram_poll_custody.step ~post ~clock custody ~now:(fun()->Eio.Time.now clock)
      ~poll_timeout_sec:0 ~accept () with Ok v->v | Error error->fail(Format.asprintf "%a" Telegram_poll_custody.pp_error error) in
    let first=step () in check int "actual owner receipt advances cursor" 1 first.accepted;
    let second=step () in check int "confirmed frontier prevents reaccept" 0 second.accepted;
    let operation_id=Option.get !seen_id in
    let path=Keeper_chat_operation_store.path_for_keeper
      ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name:meta.name in
    match Keeper_chat_operation_store.inspect_durable_records ~path with
    | Ok(Stored_durable_records {chat_operations=[operation];_}) ->
      check string "SQLite stores original event operation" operation_id (Chat_operation.Operation_id.to_string operation.operation_id);
      let source=match Keeper_chat_operation_payload.source_of_json operation.source with Ok v->v | Error detail->fail detail in
      (match source.continuation_channel with
       | Keeper_continuation_channel.Telegram {bot_user_id=777L;chat_id= -1005L;message_thread_id=Some 7;reply_to_message_id=Some 8;user_id=123L;direct_messages_topic_id=None} -> ()
       | _ -> fail "durable route differs from original Telegram event");
      check bool "owner remains queued without running a model" true (match operation.state with Chat_operation.Queued->true | _->false)
    | Ok _ -> fail "missing/duplicate durable operation"
    | Error error -> fail(Keeper_chat_operation_store.error_to_string error))
;;

let test_telegram_claim_pins_owner_across_cursor_failure () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path=temp_dir () in
  Fun.protect ~finally:(fun()->remove_tree base_path) (fun()->
    let config=Workspace.default_config base_path in
    ignore(Workspace.init config ~agent_name:(Some "telegram-claim-owner-test"));
    let a=make_meta "telegram-owner-a" and b=make_meta "telegram-owner-b" in
    List.iter(fun meta->match Keeper_meta_store.replace_snapshot config meta with
      | Ok ()->() | Error detail->fail detail) [a;b];
    let bind keeper_name=match Channel_gate_telegram_state.bind ~channel_id:"-1005"
      ~keeper_name ~actor_name:"fixture" with Ok _->() | Error _->fail "binding persistence" in
    bind a.name;
    let clock=Eio.Stdenv.clock env in
    let post ~url ~body = match Filename.basename(Uri.path(Uri.of_string url)) with
      | "getMe" -> Ok(200,{|{"ok":true,"result":{"id":777,"is_bot":true,"first_name":"Bot"}}|})
      | "getUpdates" when Yojson.Safe.Util.member "offset" (Yojson.Safe.from_string body)=`Null ->
        Ok(200,{|{"ok":true,"result":[{"update_id":99,"message":{"message_id":8,"chat":{"id":-1005},"message_thread_id":7,"from":{"id":123,"is_bot":false,"first_name":"Ada"},"text":"original"}}]}|})
      | "getUpdates" -> Ok(200,{|{"ok":true,"result":[]}|})
      | _ -> fail "unexpected API request" in
    let client=match Telegram_rest_client.create ~token:"fixture" with Ok v->v | Error _->fail "client" in
    let custody ()=match Telegram_poll_custody.open_cursor ~post ~clock ~client
      ~path:(fun ~bot_user_id:_ -> Filename.concat base_path "cursor.json") () with
      | Ok value->value | Error error->fail(Format.asprintf "%a" Telegram_poll_custody.pp_error error) in
    let dispatches=ref [] in
    let accept ~operation_id update =
      Server_telegram_in_process_gateway.For_testing.accept_update
        ~claim_root:(Filename.concat base_path "claims") ~bot_user_id:777L ~operation_id
        ~resolve:(fun ~channel_id -> Channel_gate_telegram_state.resolve_keeper_for_channel_result ~channel_id
          |> Result.map_error Channel_gate_binding_store.binding_store_error_to_string)
        ~dispatch_for_delivery:(fun delivery ->
          let dispatch=Gate_keeper_backend.accept_connector ~delivery ~clock ~config in
          fun ~channel ~channel_user_id ~channel_user_name ~channel_workspace_id ~keeper_name ~idempotency_key ~metadata ~content ->
            dispatches:=keeper_name::!dispatches;
            dispatch ~channel ~channel_user_id ~channel_user_name ~channel_workspace_id ~keeper_name ~idempotency_key ~metadata ~content)
        update in
    let install sw=match Owner_registry.install_from_store ~sw ~operation_runner:None config with
      | Ok 2->() | Ok _->fail "two owners expected" | Error error->fail(Owner_registry.install_error_to_string error) in
    let count keeper_name=
      let path=Keeper_chat_operation_store.path_for_keeper
        ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name in
      match Keeper_chat_operation_store.inspect_durable_records ~path with
      | Ok(Stored_durable_records {chat_operations;_})->List.length chat_operations
      | Ok Missing_durable_store->0
      | Error error->fail(Keeper_chat_operation_store.error_to_string error) in
    Eio.Switch.run (fun sw ->
      install sw;
      let write_cursor path body =
        if Yojson.Safe.Util.member "next_offset" (Yojson.Safe.from_string body)=`Null
        then Fs_compat.save_file_atomic_strict path body
        else Error "injected successor cursor failure after actual Owner acceptance" in
      let first=Telegram_poll_custody.For_testing.step_with_cursor_writer ~write_cursor ~post ~clock (custody ())
        ~now:(fun()->Eio.Time.now clock) ~poll_timeout_sec:0 ~accept () in
      check bool "first Owner acceptance outlives failed cursor publication" true
        (match first with Error(Telegram_poll_custody.Storage_failed _)->true
         | Error(Telegram_poll_custody.Api _ | Cursor_refused _ | Acceptance_refused _) | Ok _->false);
      check int "A has the actual queued operation" 1 (count a.name);
      check int "B has no operation" 0 (count b.name));
    (* The real registry/Owner stores have closed. Reopen both against the same
       cursor and claim files, after changing the actual binding store. *)
    bind b.name;
    Eio.Switch.run (fun sw ->
      install sw;
      let step ()=Telegram_poll_custody.step ~post ~clock (custody ())
        ~now:(fun()->Eio.Time.now clock) ~poll_timeout_sec:0 ~accept () in
      check bool "B cannot take the same persisted update after reopen" true
        (match step () with Error(Telegram_poll_custody.Acceptance_refused _)->true
         | Error(Telegram_poll_custody.Api _ | Cursor_refused _ | Storage_failed _) | Ok _->false);
      check (list string) "conflict never reached B's Gate admission" [a.name] !dispatches;
      check int "A still owns exactly one operation" 1 (count a.name);
      check int "B remains empty" 0 (count b.name);
      bind a.name;
      (match step () with
       | Ok report->check int "exact original-owner retry confirms custody" 1 report.accepted
       | Error error->fail(Format.asprintf "%a" Telegram_poll_custody.pp_error error)));
    check int "closed and reopened A store still has one operation" 1 (count a.name);
    check int "closed and reopened B store still has zero" 0 (count b.name))
;;

let test_root_inventory_isolates_invalid_owner_snapshots () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-isolation-test"));
       let valid = make_meta "inventory-valid" in
       Keeper_meta_store.replace_snapshot config valid |> Result.get_ok;
       let keepers_dir = Workspace.keepers_runtime_dir config in
       let operation_corrupt = make_meta "inventory-operation-corrupt" in
       Keeper_meta_store.replace_snapshot config operation_corrupt |> Result.get_ok;
       let operation_corrupt_dir =
         Filename.concat keepers_dir operation_corrupt.name
       in
       Unix.mkdir operation_corrupt_dir 0o755;
       Unix.mkdir
         (Filename.concat
            operation_corrupt_dir
            Keeper_chat_operation_store.database_file)
         0o755;
       (* Decodes to nothing: the store reads it as absent (#29610). *)
       Yojson.Safe.to_file
         (Filename.concat keepers_dir "inventory-corrupt.json")
         (`Assoc []);
       (* Cannot be read at all: a directory where the file should be. *)
       let unreadable_path = Filename.concat keepers_dir "inventory-unreadable.json" in
       Unix.mkdir unreadable_path 0o755;
       Yojson.Safe.to_file
         (Filename.concat keepers_dir "inventory-path-name.json")
         (Keeper_meta_json.meta_to_json (make_meta "inventory-payload-name"));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "only valid owner starts" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (match Owner_registry.get ~base_path ~keeper_name:valid.name with
        | Ok _ -> ()
        | Error error -> fail (Owner_registry.lookup_error_to_string error));
       List.iter
         (fun keeper_name ->
            match Owner_registry.get ~base_path ~keeper_name with
            | Error (Owner_registry.Owner_unavailable _) -> ()
            | Error error -> fail (Owner_registry.lookup_error_to_string error)
            | Ok _ -> fail ("invalid owner started: " ^ keeper_name))
         [ "inventory-unreadable"
         ; "inventory-path-name"
         ; "inventory-operation-corrupt"
         ];
       List.iter
         (fun keeper_name ->
            match Owner_registry.get ~base_path ~keeper_name with
            | Error (Owner_registry.Owner_not_found _) -> ()
            | Error error ->
              fail
                ("absent name was fenced: "
                 ^ Owner_registry.lookup_error_to_string error)
            | Ok _ -> fail ("absent name gained an owner: " ^ keeper_name))
         [ "inventory-corrupt"; "inventory-payload-name" ];
       (match
          Owner_registry.create_meta
            ~base_path
            (make_meta "inventory-unreadable")
        with
        | Error
            (Owner_registry.Command_lookup_failed
              (Owner_registry.Owner_unavailable _)) ->
          ()
        | Error error -> fail (Owner_registry.command_error_to_string error)
        | Ok _ -> fail "unreadable durable owner was overwritten as a new Keeper");
       check bool
         "the unreadable path is left as it was"
         true
         (Sys.is_directory unreadable_path);
       (match
          Owner_registry.create_meta
            ~base_path
            (make_meta "inventory-corrupt")
        with
        | Ok (Some committed) ->
          check string "absent name is created in place" "inventory-corrupt" committed.name
        | Ok None -> fail "create of an absent name removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       (match Keeper_meta_store.read_meta config "inventory-corrupt" with
        | Ok (Some persisted) ->
          check string
            "the undecodable file is replaced by the created snapshot"
            "inventory-corrupt"
            persisted.name
        | Ok None -> fail "created snapshot was not persisted"
        | Error detail -> fail detail);
       check int
         "invalid snapshots do not split owner identity"
         2
         (Owner_registry.For_testing.installed_owner_count ~base_path))
;;

(* #29708: the inventory is installed before declared keepers are
   materialised. A persisted meta this binary cannot decode reads as absent
   (#29610); fencing that name made [create_meta] refuse the materialisation
   with [Owner_unavailable] until the file was stripped by hand and the
   process restarted. *)
let test_root_inventory_reads_undecodable_meta_as_absent_and_boot_rematerializes () =
  init_runtime_default_for_tests ();
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  let name = "inventory-undecodable-declared" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Keeper_runtime.reset_test_state base_path;
      remove_tree base_path)
    (fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-boot-test"));
       let config_dir = Filename.concat base_path ".masc/config" in
       mkdir_p (Filename.concat config_dir "keepers");
       Masc_test_deps.with_workspace base_path @@ fun () ->
       (* Boot refuses a sandbox_image with nothing promoted on this host. *)
       Masc_test_deps.write_sandbox_image_catalog ~base_path
         [ "base", Masc_test_deps.live_sandbox_image_tag ];
       let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
       write_file
         (Filename.concat keepers_dir (name ^ ".toml"))
         (Printf.sprintf
            "[keeper]\nname = \"%s\"\ninstructions = \"test keeper\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n"
            name);
       Keeper_meta_store.replace_snapshot config (make_meta name) |> Result.get_ok;
       let meta_path = Keeper_types_profile.keeper_meta_path config name in
       let undecodable =
         `Assoc
           (Yojson.Safe.Util.to_assoc (Yojson.Safe.from_file meta_path)
            @ [ "last_compaction_check_ts", `Float 0. ])
       in
       Yojson.Safe.to_file meta_path undecodable;
       let expected_warn =
         Printf.sprintf
           "keeper meta unreadable at %s, treating as absent (accumulated \
            counters in it are lost; the declaration re-materialises the \
            keeper): invalid current keeper meta: fields outside the current \
            schema: last_compaction_check_ts; runtime reset required"
           meta_path
       in
       let baseline = latest_log_seq () in
       Eio.Switch.run @@ fun sw ->
       Masc_test_deps.with_server_root_switch ~sw @@ fun () ->
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "an undecodable meta installs no owner" 0 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       (match Owner_registry.get ~base_path ~keeper_name:name with
        | Error (Owner_registry.Owner_not_found _) -> ()
        | Error error ->
          fail
            ("undecodable meta was fenced: "
             ^ Owner_registry.lookup_error_to_string error)
        | Ok _ -> fail "undecodable meta started an owner");
       let ctx : _ Keeper_types_profile.context =
         { config
         ; agent_name = "owner-boot-test"
         ; sw
         ; clock = Eio.Stdenv.clock env
         ; proc_mgr = None
         ; net = None
         ; publication_recovery_provider =
             Masc_test_deps.non_runtime_publication_recovery_provider
         }
       in
       Fun.protect
         ~finally:(fun () -> Keeper_runtime.stop_keepalive ~base_path name)
         (fun () ->
            (match Keeper_runtime.load_or_materialize_boot_meta ctx name with
             | Error detail
               when String_util.string_contains_substring
                      ~needle:"docker_preflight_failed"
                      detail ->
               (* No docker daemon here (the release-evidence bundle runs no
                  daemon): the declarative meta still re-materialises -- the
                  bootstrap log shows it -- and only the sandbox runtime
                  preflight fails, which this test does not exercise. The
                  runtime-materialisation checks below need a live sandbox, so
                  skip them rather than fail on the absent daemon. *)
               ()
             | Error detail ->
               fail ("boot did not re-materialise the declared keeper: " ^ detail)
             | Ok resolution ->
               check bool
                 "declared keeper is re-materialised at boot"
                 true
                 resolution.Keeper_runtime.materialized;
               check string
                 "the re-materialised keeper is the declared one"
                 name
                 resolution.Keeper_runtime.meta.name;
               (match Owner_registry.get ~base_path ~keeper_name:name with
                | Ok _ -> ()
                | Error error ->
                  fail
                    ("re-materialised keeper has no owner: "
                     ^ Owner_registry.lookup_error_to_string error));
               let warns =
                 Log.Ring.recent
                   ~limit:1000
                   ~module_filter:"Keeper"
                   ~since_seq:baseline
                   ~order:`Oldest_first
                   ()
                 |> List.filter (fun (entry : Log.Ring.entry) ->
                      entry.level = Log.Warn
                      && String.equal entry.message expected_warn)
               in
               check int
                 "the loss is named once, in the store's WARN"
                 1
                 (List.length warns);
               (match Keeper_meta_store.read_meta config name with
                | Ok (Some persisted) ->
                  check bool
                    "the re-materialised snapshot replaced the undecodable file"
                    false
                    (Keeper_id.Trace_id.equal
                       persisted.runtime.trace_id
                       (make_meta name).runtime.trace_id)
                | Ok None -> fail "re-materialised meta was not persisted"
                | Error detail -> fail detail);
               check bool
                 "no boot failure is recorded"
                 true
                 (Option.is_none
                    (Keeper_runtime.boot_meta_failure_for ~base_path ~name)))))
;;

let test_owner_projection_replacement_and_root_isolation () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
    Eio.Switch.run @@ fun sw ->
    let other_root = Filename.concat base_path "other-root" in
    Unix.mkdir other_root 0o755;
    let initial = make_meta "projection-replacement" in
    let store = { Owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
    let first =
      owner_ok (start_owner ~sw ~store ~keeper_name:initial.name ~initial_meta:(Some initial))
    in
    let second =
      owner_ok (start_owner ~sw ~store ~keeper_name:initial.name ~initial_meta:(Some initial))
    in
    let install root owner =
      Keeper_owner_projection.install ~base_path:root ~keeper_name:initial.name owner
    in
    let remove root owner =
      Keeper_owner_projection.remove ~base_path:root ~keeper_name:initial.name owner
    in
    let meta_at root =
      match Keeper_owner_projection.lookup ~base_path:root ~keeper_name:initial.name with
      | Owner_absent -> fail "projection owner disappeared"
      | Owner_projection { meta = None; _ } -> fail "projection metadata disappeared"
      | Owner_projection { meta = Some meta; _ } -> meta
    in
    Fun.protect
      ~finally:(fun () ->
        List.iter (fun root -> remove root first; remove root second) [base_path; other_root])
      (fun () ->
        install base_path first;
        install other_root first;
        check bool "replacement has a distinct Owner handle" false (first == second);
        install (base_path ^ "/./") second;
        remove base_path first;
        check int "late cleanup preserves the initially identical replacement" 0
          (meta_at base_path).runtime.usage.total_turns;
        ignore (owner_ok (Owner.apply_meta second (usage_commit initial)));
        check int "lookup reads the Owner's latest projection" 1
          (meta_at (base_path ^ "/./")).runtime.usage.total_turns;
        check int "same name in another root retains its own Owner" 0
          (meta_at other_root).runtime.usage.total_turns;
        let digest = Keeper_meta_json.Snapshot_digest.of_meta (meta_at base_path) in
        ignore (owner_ok (Owner.apply_meta second (Reducer.Delete_if_snapshot digest)));
        (match Keeper_owner_projection.lookup ~base_path ~keeper_name:initial.name with
         | Owner_projection { meta = None; _ } -> ()
         | Owner_projection { meta = Some _; _ } -> fail "lookup retained deleted metadata"
         | Owner_absent -> fail "metadata deletion lost the installed Owner handle");
        remove base_path second;
        (match Keeper_owner_projection.lookup ~base_path ~keeper_name:initial.name with
         | Owner_absent -> ()
         | Owner_projection _ -> fail "removed Owner remains in the projection index");
        remove other_root second;
        check int "removal preserves a different root and Owner" 0
          (meta_at other_root).runtime.usage.total_turns))
;;

let test_owner_projection_concurrent_writers_preserve_other_keys () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
    Eio.Switch.run @@ fun sw ->
    let store = { Owner.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
    let start name updated_at =
      let initial = { (make_meta name) with updated_at } in
      owner_ok (start_owner ~sw ~store ~keeper_name:name ~initial_meta:(Some initial))
    in
    let first_name = "projection-writer-first" in
    let second_name = "projection-writer-second" in
    let first_odd = start first_name "odd-generation" in
    let first_even = start first_name "even-generation" in
    let second_odd = start second_name "odd-generation" in
    let second_even = start second_name "even-generation" in
    let install name owner =
      Keeper_owner_projection.install ~base_path ~keeper_name:name owner
    in
    let remove name owner =
      Keeper_owner_projection.remove ~base_path ~keeper_name:name owner
    in
    let check_name name updated_at =
      match Keeper_owner_projection.lookup ~base_path ~keeper_name:name with
      | Owner_absent -> fail "concurrent writer lost a projection key"
      | Owner_projection { meta = None; _ } -> fail "concurrent lookup lost metadata"
      | Owner_projection { meta = Some meta; _ } ->
          check string "concurrent lookup retains the named Owner" name meta.name;
          check string "concurrent lookup retains this round's replacement"
            updated_at meta.updated_at
    in
    let stopped = Atomic.make false in
    let requested_round = Atomic.make 0 in
    let completed_rounds = Atomic.make 0 in
    let rec await_round round =
      if Atomic.get stopped then false
      else if Atomic.get requested_round >= round then true
      else (Domain.cpu_relax (); await_round round)
    in
    let rec await_completed round =
      if Atomic.get completed_rounds = 2 * round then ()
      else if Atomic.get stopped then fail "projection writer stopped before completing its round"
      else (Domain.cpu_relax (); await_completed round)
    in
    let writer name odd even =
      Domain.spawn (fun () ->
        let finished_normally = ref false in
        Fun.protect
          ~finally:(fun () ->
            if not !finished_normally then Atomic.set stopped true)
          (fun () ->
            let current = ref None in
            for round = 1 to 300 do
              if await_round round then (
                Option.iter (remove name) !current;
                let replacement = if round mod 2 = 1 then odd else even in
                install name replacement;
                current := Some replacement;
                Atomic.incr completed_rounds)
            done;
            finished_normally := true))
    in
    let stop_and_join writer =
      Atomic.set stopped true;
      Domain.join writer
    in
    Fun.protect
      ~finally:(fun () ->
        List.iter (remove first_name) [first_odd; first_even];
        List.iter (remove second_name) [second_odd; second_even])
      (fun () ->
        let first_writer = writer first_name first_odd first_even in
        Fun.protect ~finally:(fun () -> stop_and_join first_writer) (fun () ->
          let second_writer = writer second_name second_odd second_even in
          Fun.protect ~finally:(fun () -> stop_and_join second_writer) (fun () ->
            for round = 1 to 300 do
              Atomic.set requested_round round;
              await_completed round;
              let updated_at = if round mod 2 = 1 then "odd-generation" else "even-generation" in
              check_name first_name updated_at;
              check_name second_name updated_at
            done))))
;;

let test_registry_reads_owner_atomic_projection () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-projection-test"));
       let initial = make_meta "atomic-projection" in
       Keeper_meta_store.replace_snapshot config initial |> Result.get_ok;
       Owner_registry.install_from_store ~sw ~operation_runner:None config
       |> Result.get_ok
       |> ignore;
       let stale_entry =
         Keeper_registry.For_testing.register ~base_path initial.name initial
       in
       (match
          Owner_registry.apply_meta
            ~base_path
            ~keeper_name:initial.name
            (usage_commit initial)
        with
        | Ok (Some _) -> ()
        | Ok None -> fail "owner usage commit removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       Keeper_registry.For_testing.unsafe_put_entry
         ~base_path
         initial.name
         stale_entry;
       match Keeper_registry.get ~base_path initial.name with
       | Some entry ->
         check
           int
           "registry read overlays owner Atomic projection"
           1
           entry.meta.runtime.usage.total_turns
       | None -> fail "owner-backed registry entry disappeared")
;;

let test_lifecycle_reservation_remains_owner_admission_authority () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-reservation-test"));
       let meta = make_meta "inventory-reserved" in
       (match Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail ("failed to seed reserved owner meta: " ^ detail));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "reserved owner count" 1 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let token =
         match
           Keeper_lifecycle_reservation.acquire
             ~base_path
             ~keeper_name:meta.name
             ~purpose:Keeper_lifecycle_reservation.Paused_work_disposition
         with
         | Ok token -> token
         | Error _ -> fail "failed to acquire lifecycle reservation"
       in
       let command =
         assign_task "reserved-command"
       in
       (match Owner_registry.apply_meta ~base_path ~keeper_name:meta.name command with
        | Error (Owner_registry.Command_lifecycle_reserved _) -> ()
        | Error error ->
          fail
            ("wrong reservation rejection: "
             ^ Owner_registry.command_error_to_string error)
        | Ok _ -> fail "unowned command crossed lifecycle reservation");
       (match
          Owner_registry.apply_meta
            ~lifecycle_token:token
            ~base_path
            ~keeper_name:meta.name
            command
        with
        | Ok (Some updated) -> check bool "reservation owner committed" true (holds_fixture_task updated)
        | Ok None -> fail "reservation owner removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       match Keeper_lifecycle_reservation.release token with
       | Keeper_lifecycle_reservation.Released -> ()
       | outcome ->
         fail
           ("failed to release lifecycle reservation: "
            ^ Keeper_lifecycle_reservation.release_outcome_to_string outcome))
;;

let test_create_waits_for_lifecycle_admission_before_installing_owner () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
       Eio.Switch.run @@ fun sw ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "owner-create-reservation-test"));
       (match Owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> check int "empty owner inventory" 0 count
        | Error error -> fail (Owner_registry.install_error_to_string error));
       let meta = make_meta "create-reserved" in
       let token =
         match
           Keeper_lifecycle_reservation.acquire
             ~base_path
             ~keeper_name:meta.name
             ~purpose:Keeper_lifecycle_reservation.Paused_work_disposition
         with
         | Ok token -> token
         | Error _ -> fail "failed to reserve create identity"
       in
       (match Owner_registry.create_meta ~base_path meta with
        | Error (Owner_registry.Command_lifecycle_reserved _) -> ()
        | Error error -> fail (Owner_registry.command_error_to_string error)
        | Ok _ -> fail "create crossed lifecycle reservation");
       check int
         "rejected create installs no empty owner"
         0
         (Owner_registry.For_testing.installed_owner_count ~base_path);
       (match Keeper_lifecycle_reservation.release token with
        | Keeper_lifecycle_reservation.Released -> ()
        | outcome ->
          fail
            ("failed to release create reservation: "
             ^ Keeper_lifecycle_reservation.release_outcome_to_string outcome));
       (match Owner_registry.create_meta ~base_path meta with
        | Ok (Some committed) -> check string "admitted create" meta.name committed.name
        | Ok None -> fail "admitted create removed metadata"
        | Error error -> fail (Owner_registry.command_error_to_string error));
       check int
         "admitted create installs one owner"
         1
         (Owner_registry.For_testing.installed_owner_count ~base_path))
;;

(* A chat runner for the alternation tests. Each claimed operation records
   itself in [order], reports its id on [started] and runs until [release]
   hands it a value. *)
let blocking_chat_runner ~order ~started ~release ~sw:_ ~keeper_name:_ ~claim =
  let operation = Option.get (owner_ok (claim ())) in
  let id = Chat_operation.Operation_id.to_string operation.Chat_operation.operation_id in
  order := ("chat:" ^ id) :: !order;
  Eio.Stream.add started id;
  Eio.Stream.take release;
  Owner.Operation_succeeded { outcome_ref = "turn:" ^ id }
;;


let within ~clock label f =
  try Eio.Time.with_timeout_exn clock fixture_start_deadline_s f with
  | Eio.Time.Timeout -> fail (label ^ " did not happen within the fixture deadline")
;;

let expect_autonomous_ran label = function
  | Ok (`Ran ()) -> ()
  | Ok (`Busy block) -> fail (label ^ " was sent away: " ^ Owner.autonomous_block_to_string block)
  | Ok `Interrupted -> fail (label ^ " was reported interrupted")
  | Error error -> fail (label ^ " failed: " ^ Owner.error_to_string error)
;;

let start_alternation_owner ~sw ~order ~started ~release name =
  owner_ok
    (start_owner_with_executor
       ~sw
       ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
       ~operation_executor:(Some (blocking_chat_runner ~order ~started ~release))
       ~keeper_name:name
       ~initial_meta:(Some (make_meta name))
       ())
;;

let submit_message owner id =
  ignore
    (owner_ok
       (Owner.submit_operation
          owner
          ~operation_id:(operation_id id)
          ~source:operation_source
          ~input:(operation_input id)))
;;

(* #46120. A freed slot went to chat first, so an autonomous turn with input
   waited behind every message that arrived while a chat turn ran; over
   2026-11-20..27, 101 of 8,106 reservations waited more than 30 minutes.
   The lines now alternate: an autonomous turn offered while a chat turn
   holds the slot stays with the Owner and takes the slot when that turn
   ends, ahead of a message queued in the meantime. The same scenario,
   written against main's busy answer and re-offer, failed on main
   (evidence commit 8bb051fda7510, Test run 46029100359). *)
let test_waiting_autonomous_turn_takes_the_slot_after_one_chat_turn () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-alternation" in
  submit_message owner "kmsg-first";
  check string "the first message takes the free slot" "kmsg-first" (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () ->
         order := "autonomous" :: !order)));
  await_request_kept owner;
  submit_message owner "kmsg-second";
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the waiting autonomous turn"
    (within ~clock "the waiting autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the queued message runs after the autonomous turn" "kmsg-second"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-second") 1_000);
  check (list string) "the lines alternate"
    [ "chat:kmsg-first"; "autonomous"; "chat:kmsg-second" ]
    (List.rev !order)
;;

(* A maintenance run belongs to neither line, so it leaves the last line as
   it was. After a chat turn and a maintenance run, a message and an
   autonomous request that both wait give the slot to the autonomous line.
   Starting from chat tells this apart from a maintenance run that forgets
   the last line: with no last line, chat would go first. *)
let test_maintenance_keeps_the_last_line () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-maintenance" in
  submit_message owner "kmsg-first";
  check string "the first message takes the free slot" "kmsg-first" (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-first") 1_000);
  let maintenance_started, resolve_maintenance_started = Eio.Promise.create () in
  let release_maintenance, resolve_release_maintenance = Eio.Promise.create () in
  let maintenance = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      maintenance
      (Owner.run_maintenance_if_idle owner (fun () ->
         Eio.Promise.resolve resolve_maintenance_started ();
         Eio.Promise.await release_maintenance)));
  within ~clock "the maintenance run" (fun () -> Eio.Promise.await maintenance_started);
  submit_message owner "kmsg-second";
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () -> order := "autonomous" :: !order)));
  await_request_kept owner;
  Eio.Promise.resolve resolve_release_maintenance ();
  (match within ~clock "the maintenance result" (fun () -> Eio.Stream.take maintenance) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy block) -> fail ("maintenance was sent away: " ^ Owner.autonomous_block_to_string block)
   | Error error -> fail (Owner.error_to_string error));
  expect_autonomous_ran
    "the waiting autonomous turn"
    (within ~clock "the waiting autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the message runs after the autonomous turn" "kmsg-second"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-second") 1_000);
  check (list string) "maintenance did not reset whose turn it is"
    [ "chat:kmsg-first"; "autonomous"; "chat:kmsg-second" ]
    (List.rev !order)
;;

(* An autonomous turn that admits nothing is still its line's turn. After a
   chat turn and such an autonomous turn, a message and a second autonomous
   request that both wait give the slot to chat. Starting from chat tells
   this apart from an empty turn left uncounted: chat would stay the last
   line and the second request would go first. *)
let test_autonomous_turn_that_admits_nothing_is_still_its_lines_turn () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-empty-turn" in
  submit_message owner "kmsg-first";
  check string "the first message takes the free slot" "kmsg-first" (next_started ~clock started);
  let empty_started, resolve_empty_started = Eio.Promise.create () in
  let release_empty, resolve_release_empty = Eio.Promise.create () in
  let empty = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      empty
      (Owner.run_autonomous_turn owner (fun () ->
         order := "autonomous:empty" :: !order;
         Eio.Promise.resolve resolve_empty_started ();
         Eio.Promise.await release_empty)));
  await_request_kept owner;
  Eio.Stream.add release ();
  within ~clock "the autonomous turn with nothing to admit" (fun () ->
    Eio.Promise.await empty_started);
  submit_message owner "kmsg-second";
  let second = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      second
      (Owner.run_autonomous_turn owner (fun () -> order := "autonomous:second" :: !order)));
  await_request_kept owner;
  Eio.Promise.resolve resolve_release_empty ();
  expect_autonomous_ran
    "the autonomous turn with nothing to admit"
    (within ~clock "the empty turn's result" (fun () -> Eio.Stream.take empty));
  check string "the message takes the slot after the empty autonomous turn" "kmsg-second"
    (next_started ~clock started);
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the second autonomous turn"
    (within ~clock "the second autonomous turn" (fun () -> Eio.Stream.take second));
  check (list string) "neither line takes two turns in a row"
    [ "chat:kmsg-first"; "autonomous:empty"; "chat:kmsg-second"; "autonomous:second" ]
    (List.rev !order)
;;

(* The Owner holds a waiting offer, so it also answers it: a shutdown
   reservation reaches the offer at once instead of after the running turn. *)
let test_held_autonomous_offer_hears_a_shutdown_reservation () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-shutdown" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () ->
         fail "an autonomous turn started under a shutdown reservation")));
  await_request_kept owner;
  let shutdown_id = Keeper_shutdown_types.Operation_id.generate () in
  ignore (owner_ok (Owner.begin_shutdown owner ~operation_id:shutdown_id));
  (match within ~clock "the offer's answer" (fun () -> Eio.Stream.take autonomous) with
   | Ok (`Busy (Owner.Shutdown_requested reserved)) ->
     check bool "the offer names the reservation" true
       (Keeper_shutdown_types.Operation_id.equal reserved shutdown_id)
   | Ok (`Busy block) -> fail ("the offer heard the wrong block: " ^ Owner.autonomous_block_to_string block)
   | Ok (`Ran ()) -> fail "the offer ran under a shutdown reservation"
   | Ok `Interrupted -> fail "nothing interrupted the offer"
   | Error error -> fail (Owner.error_to_string error));
  (match Owner.turn_in_flight owner with
   | Some { lane = Owner.Chat_operation; _ } -> ()
   | Some _ | None -> fail "the reservation ended the running chat turn");
  Eio.Stream.add release ()
;;

(* A cancelled caller withdraws its offer: the Owner does not start a turn
   that nobody waits for, and the slot goes to the next message. *)
let test_cancelled_autonomous_offer_never_starts () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-withdrawn" in
  submit_message owner "kmsg-first";
  ignore (next_started ~clock started);
  (try
     Eio.Switch.run (fun offer_sw ->
       Eio.Fiber.fork ~sw:offer_sw (fun () ->
         ignore
           (Owner.run_autonomous_turn owner (fun () ->
              order := "autonomous" :: !order)));
       await_request_kept owner;
       Eio.Switch.fail offer_sw Exit)
   with
   | Exit -> ());
  submit_message owner "kmsg-second";
  Eio.Stream.add release ();
  check string "the next message takes the slot" "kmsg-second" (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-second") 1_000);
  check (list string) "the withdrawn turn never ran"
    [ "chat:kmsg-first"; "chat:kmsg-second" ]
    (List.rev !order)
;;

(* #46120. An operator who runs a message next chooses the next turn. With an
   autonomous offer parked behind the running chat turn, the lines alternate
   and the freed slot would go to the autonomous turn. A run-next, or a
   message that interrupts the running turn, gives it to chat instead. The
   choice lasts one chat turn: the parked turn takes the slot after it, ahead
   of a message queued in the meantime. *)
let operator_next_turn_goes_to_chat name run_next =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release name in
  submit_message owner "kmsg-running";
  check string "the first message takes the free slot" "kmsg-running"
    (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () ->
         order := "autonomous" :: !order)));
  await_request_kept owner;
  run_next owner (Owner.Observed_turn { interrupt_token = observed_token owner });
  check string "the operator's message takes the next turn" "kmsg-operator"
    (next_started ~clock started);
  check (list string) "the parked autonomous turn has not run yet"
    [ "chat:kmsg-running"; "chat:kmsg-operator" ]
    (List.rev !order);
  submit_message owner "kmsg-after";
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the parked autonomous turn"
    (within ~clock "the parked autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the message queued meanwhile runs after the parked turn" "kmsg-after"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner (operation_id "kmsg-after") 1_000);
  check (list string) "the lines alternate again after the operator's turn"
    [ "chat:kmsg-running"; "chat:kmsg-operator"; "autonomous"; "chat:kmsg-after" ]
    (List.rev !order)
;;

let test_run_next_revokes_an_unspent_claim () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let started, start = Eio.Promise.create () in
  let after_interrupt, resume = Eio.Promise.create () in
  let attempted, record_attempt = Eio.Promise.create () in
  let first = ref true and order = ref [] in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    if !first then (
      first := false;
      Eio.Cancel.protect (fun () ->
        Eio.Promise.resolve start ();
        Eio.Promise.await after_interrupt;
        Eio.Promise.resolve record_attempt (claim ()));
      Owner.Operation_failed {kind=Chat_operation.Turn_cancelled;
        detail="interrupted before claim";issue = None; outcome_ref=None})
    else (
      let row : Chat_operation.t = Option.get (owner_ok (claim ())) in
      order := Chat_operation.Operation_id.to_string row.operation_id :: !order;
      Owner.Operation_succeeded {outcome_ref="live-chat-child"})
  in
  let name = "slot-revoke" in
  let owner = start_owner_with_executor ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok in
  submit_message owner "kmsg-previous";
  within ~clock "first child starts" (fun () -> Eio.Promise.await started);
  let observed = Owner.Observed_turn {interrupt_token=observed_token owner} in
  submit_message owner "kmsg-promoted";
  (match owner_ok (Owner.run_next_operation owner
                    ~operation_id:(operation_id "kmsg-promoted") ~observed:(Some observed)) with
   | Owner.Run_next_applied {signalled=true;interrupt_error=None} -> ()
   | Owner.Run_next_applied _ | Owner.Run_next_paused -> fail "run-next failed to signal");
  Eio.Promise.resolve resume ();
  let retired = within ~clock "protected request answered" (fun () -> Eio.Promise.await attempted) in
  check bool "a signalled executor cannot take the promoted operation" true
    (owner_ok retired = None);
  ignore (await_terminal owner (operation_id "kmsg-previous") 1_000);
  check (list string) "live children receive the priority and the original"
    ["kmsg-promoted";"kmsg-previous"] (List.rev !order)
;;

(* The first executor has returned, but its adapter is still releasing.
   A second ordinary chat must wait for that switch to finish. *)
let test_next_chat_waits_for_child_release () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let releasing, mark_releasing = Eio.Promise.create () in
  let finish, allow_finish = Eio.Promise.create () in
  let settled, mark_settled = Eio.Promise.create () in
  let released = ref false and second_started = ref None in
  let first = "kmsg-release-first" and second = "kmsg-release-second" in
  let execute ~sw:child_sw ~keeper_name:_ ~claim =
    let after_release = !released in
    let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
    let id = Chat_operation.Operation_id.to_string operation.operation_id in
    if String.equal id first then
      Eio.Switch.on_release child_sw (fun () ->
        Eio.Promise.resolve mark_releasing ();
        Eio.Promise.await finish;
        released := true)
    else second_started := Some after_release;
    Owner.Operation_succeeded { outcome_ref = id }
  in
  let on_execution_settled ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution =
    if Option.equal Chat_operation.Operation_id.equal claimed_operation_id (Some (operation_id second))
    then Eio.Promise.resolve mark_settled execution
  in
  let name = "chat-release" in
  let owner =
    start_owner_with_executor ~sw ~on_execution_settled
      ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok
  in
  submit_message owner first;
  Fun.protect ~finally:(fun () -> Eio.Promise.resolve allow_finish ()) (fun () ->
    Eio.Promise.await releasing;
    submit_message owner second;
    let state id =
      let row = Owner.exact_operation owner (operation_id id) |> owner_ok |> Option.get in
      row.Chat_operation.state
    in
    match state first, state second with
    | Chat_operation.Running _, Chat_operation.Queued -> ()
    | _ -> fail "the second chat must remain queued while the first adapter releases");
  (match Eio.Promise.await settled with
   | Owner.Operation_succeeded { outcome_ref } -> check string "the next chat runs" second outcome_ref
   | _ -> fail "the next chat did not finish successfully");
  check (option bool) "child release precedes entry to the next executor" (Some true) !second_started
;;


let test_teardown_cannot_claim_work () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let attempted, record_attempt = Eio.Promise.create () in
  let first = ref true in
  let execute ~sw ~keeper_name:_ ~claim =
    if !first then (
      first := false;
      Eio.Switch.on_release sw (fun () -> Eio.Promise.resolve record_attempt (claim ()));
      Owner.Operation_succeeded {outcome_ref="unclaimed"})
    else (
      ignore (Option.get (owner_ok (claim ())));
      Owner.Operation_succeeded {outcome_ref="claimed"})
  in
  let name = "teardown-claim" in
  let owner = start_owner_with_executor ~sw
      ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
      ~operation_executor:(Some execute) ~keeper_name:name
      ~initial_meta:(Some (make_meta name)) () |> owner_ok in
  submit_message owner "kmsg-teardown";
  let result = within ~clock:env#clock "release hook" (fun () -> Eio.Promise.await attempted) in
  check bool "returning without a claim closes it before release" true (owner_ok result = None);
  match (await_terminal owner (operation_id "kmsg-teardown") 1_000).state with
  | Chat_operation.Succeeded {outcome_ref;_} -> check string "live execution" "claimed" outcome_ref
  | Chat_operation.Queued | Running _ | Failed _ | Cancelled _ -> fail "live executor did not finish"
;;

let test_run_next_gives_chat_the_next_turn () =
  operator_next_turn_goes_to_chat "slot-run-next" (fun owner target ->
    submit_message owner "kmsg-operator";
    match
      owner_ok
        (Owner.run_next_operation
           owner
           ~operation_id:(operation_id "kmsg-operator")
           ~observed:(Some target))
    with
    | Owner.Run_next_applied { signalled = true; interrupt_error = None } -> ()
    | Owner.Run_next_applied _ -> fail "run-next did not interrupt the running turn"
    | Owner.Run_next_paused -> fail "run-next was refused without an operator pause")
;;

let test_interrupting_message_gives_chat_the_next_turn () =
  operator_next_turn_goes_to_chat "slot-interrupting-message" (fun owner target ->
    let _, receipt =
      owner_ok
        (Owner.submit_interactive_operation
           owner
           ~operation_id:(operation_id "kmsg-operator")
           ~source:operation_source
           ~input:(operation_input "kmsg-operator")
           ~intent:{ control_token = Owner.chat_control_token owner; target = Some target })
    in
    check bool "the message is applied and interrupts the running turn" true
      (receipt.outcome = Owner.Applied
       && receipt.interrupt = Some Owner.Operation_interrupt_signalled))
;;

(* A message that interrupts nothing only joins the queue, so the lines keep
   alternating: the parked autonomous turn takes the slot when the running
   chat turn ends, and the message runs after it. [target_of] is the message's
   interrupt target: none (Enter), or the queued message itself, as the
   dashboard's Steer sends it. *)
let message_that_interrupts_nothing_keeps_alternation name target_of =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release name in
  submit_message owner "kmsg-running";
  check string "the first message takes the free slot" "kmsg-running"
    (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () ->
         order := "autonomous" :: !order)));
  await_request_kept owner;
  let queued = operation_id "kmsg-queued" in
  let _, receipt =
    owner_ok
      (Owner.submit_interactive_operation
         owner
         ~operation_id:queued
         ~source:operation_source
         ~input:(operation_input "kmsg-queued")
         ~intent:{ control_token = Owner.chat_control_token owner; target = target_of queued })
  in
  (* A named target that is not the running turn comes back as skipped,
     so the client can say why nothing was cut; no target, no report. *)
  let named = Option.is_some (target_of queued) in
  check bool "the message is applied without interrupting" true
    (receipt.outcome = Owner.Applied
     && (match receipt.interrupt with
         | None -> not named
         | Some (Owner.Operation_not_current _) -> named
         | Some
             ( Owner.Operation_interrupt_signalled | Owner.Operation_settling
             | Owner.Operation_maintenance_running
             | Owner.Operation_slot_held_by_autonomous_turn
             | Owner.Operation_interrupt_failed _ ) -> false));
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the parked autonomous turn"
    (within ~clock "the parked autonomous turn" (fun () -> Eio.Stream.take autonomous));
  check string "the message runs after the parked turn" "kmsg-queued"
    (next_started ~clock started);
  Eio.Stream.add release ();
  ignore (await_terminal owner queued 1_000);
  check (list string) "the lines keep alternating"
    [ "chat:kmsg-running"; "autonomous"; "chat:kmsg-queued" ]
    (List.rev !order)
;;

let test_message_without_target_keeps_alternation () =
  message_that_interrupts_nothing_keeps_alternation "slot-enter" (fun _ -> None)
;;

let test_message_naming_itself_keeps_alternation () =
  message_that_interrupts_nothing_keeps_alternation "slot-self-steer" (fun queued ->
    Some (Owner.Direct_operation queued))
;;

(* A request the Owner keeps behind a busy slot hears an operator pause at
   once, while the running chat turn goes on. *)
let test_kept_request_hears_an_operator_pause () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-pause" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () ->
         fail "an autonomous turn started under an operator pause")));
  await_request_kept owner;
  ignore (owner_ok (Owner.apply_meta owner
    (Pause { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }; updated_at = "manual" })));
  (match within ~clock "the request's answer" (fun () -> Eio.Stream.take autonomous) with
   | Ok (`Busy Owner.Admission_paused) -> ()
   | Ok (`Busy block) -> fail ("the request heard the wrong block: " ^ Owner.autonomous_block_to_string block)
   | Ok (`Ran ()) -> fail "the request ran under an operator pause"
   | Ok `Interrupted -> fail "nothing interrupted the request"
   | Error error -> fail (Owner.error_to_string error));
  (match Owner.turn_in_flight owner with
   | Some { lane = Owner.Chat_operation; _ } -> ()
   | Some _ | None -> fail "the pause ended the running chat turn");
  Eio.Stream.add release ()
;;

(* A kept request hears that the Owner is stopping as soon as the stop
   begins, before the running turn has ended. *)
let test_kept_request_hears_the_owner_stopping () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "slot-stopping" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let autonomous = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      autonomous
      (Owner.run_autonomous_turn owner (fun () ->
         fail "an autonomous turn started on a stopping Owner")));
  await_request_kept owner;
  let stopped = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () -> Eio.Stream.add stopped (Owner.begin_stopping owner));
  (match within ~clock "the request's answer" (fun () -> Eio.Stream.take autonomous) with
   | Error Owner.Owner_stopping -> ()
   | Error error -> fail ("the request heard the wrong error: " ^ Owner.error_to_string error)
   | Ok (`Busy block) -> fail ("the request heard a block: " ^ Owner.autonomous_block_to_string block)
   | Ok (`Ran ()) -> fail "the request ran on a stopping Owner"
   | Ok `Interrupted -> fail "nothing interrupted the request");
  match within ~clock "the stop" (fun () -> Eio.Stream.take stopped) with
  | Ok () -> ()
  | Error error -> fail ("the stop failed: " ^ Owner.error_to_string error)
;;

(* RFC a-keeper-takes-every-waiting-message-in-one-turn 4.1-3: the chores
   clock keeps its rounds while the event line requester waits for its
   turn, and stops with the requester. *)
let test_chores_clock_runs_while_the_request_waits () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let order = ref [] in
  let started = Eio.Stream.create 4 and release = Eio.Stream.create 4 in
  let owner = start_alternation_owner ~sw ~order ~started ~release "chores-clock" in
  submit_message owner "kmsg-held";
  ignore (next_started ~clock started);
  let rounds = ref 0 in
  let three_rounds, resolve_three_rounds = Eio.Promise.create () in
  let chores () =
    incr rounds;
    if !rounds = 3 then Eio.Promise.resolve resolve_three_rounds ()
  in
  let requested = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add
      requested
      (Keeper_heartbeat_chores_clock.alongside
         ~clock
         ~interval_sec:(fun () -> 0.001)
         ~stop:(Atomic.make false)
         ~chores
         (fun () ->
            Owner.run_autonomous_turn owner (fun () -> order := "autonomous" :: !order))));
  within ~clock "three chores rounds while the request waits" (fun () ->
    Eio.Promise.await three_rounds);
  check (list string) "the request is still waiting" [ "chat:kmsg-held" ] (List.rev !order);
  Eio.Stream.add release ();
  expect_autonomous_ran
    "the waiting request"
    (within ~clock "the waiting request" (fun () -> Eio.Stream.take requested));
  let rounds_at_return = !rounds in
  Eio.Time.sleep clock 0.01;
  check int "the chores clock stops with the requester" rounds_at_return !rounds
;;

(* Either fiber of the pair ends the other: an exception the chores do not
   recover from ends the requester, and a crash the requester raises stops
   the chores clock. Both reach the lane. *)
let test_chores_clock_and_requester_end_together () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let never, _ = Eio.Promise.create () in
  (match
     Keeper_heartbeat_chores_clock.alongside
       ~clock
       ~interval_sec:(fun () -> 0.001)
       ~stop:(Atomic.make false)
       ~chores:(fun () -> failwith "chores broke")
       (fun () -> Eio.Promise.await never)
   with
   | () -> fail "the requester outlived a broken chores clock"
   | exception Failure message -> check string "the chores exception reaches the lane" "chores broke" message);
  let rounds = ref 0 in
  (match
     Keeper_heartbeat_chores_clock.alongside
       ~clock
       ~interval_sec:(fun () -> 0.001)
       ~stop:(Atomic.make false)
       ~chores:(fun () -> incr rounds)
       (fun () ->
          Eio.Time.sleep clock 0.005;
          raise Keeper_registry.Keeper_fiber_crash)
   with
   | () -> fail "the requester's crash did not reach the lane"
   | exception Keeper_registry.Keeper_fiber_crash -> ());
  let rounds_at_crash = !rounds in
  Eio.Time.sleep clock 0.01;
  check int "the crash stops the chores clock" rounds_at_crash !rounds
;;

let test_input_writer_is_bound_to_child_and_predecessor () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let meta = make_meta "input-writer" in
  let owner = start_owner ~sw
      ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
      ~keeper_name:meta.name ~initial_meta:(Some meta) |> owner_ok in
  let trace_id = meta.runtime.trace_id in
  let checkpoint bytes = Keeper_checkpoint_ref.of_persisted ~trace_id ~turn_count:0
      ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes bytes) |> function
    | Ok reference -> reference | Error _ -> fail "checkpoint identity" in
  let refused label = function
    | Error (Owner.Operation_rejected (Keeper_chat_operation_store.Invalid_input _)) -> ()
    | Ok _ | Error _ -> fail label in
  refused "idle caller captured a writer" (Owner.begin_input_checkpoint owner ~trace_id);
  let started, start = Eio.Promise.create () in
  let release, release_child = Eio.Promise.create () in
  let finished, finish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let result = Owner.run_autonomous_turn owner (fun () ->
      Eio.Promise.resolve start ();
      Eio.Promise.await release) in
    Eio.Promise.resolve finish result);
  Eio.Promise.await started;
  refused "outside fiber borrowed the active child's writer"
    (Owner.begin_input_checkpoint owner ~trace_id);
  Eio.Promise.resolve release_child ();
  (match Eio.Promise.await finished with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "isolated child did not finish");
  let leaked = ref None in
  (match Owner.run_autonomous_turn owner (fun () ->
     let writer = Owner.begin_input_checkpoint owner ~trace_id |> owner_ok in
     let stale = Owner.begin_input_checkpoint owner ~trace_id |> owner_ok in
     let writer = Owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "wait") |> owner_ok in
     leaked := Some writer;
     refused "same child reused an old predecessor"
       (Owner.advance_autonomous_input_checkpoint owner ~writer:stale ~checkpoint:(checkpoint "stale"));
     refused "autonomous writer borrowed direct lane authority"
       (Owner.advance_direct_input_checkpoint owner ~writer ~operation_id:(operation_id "unowned")
         ~execution_digest:"unowned" ~call_id:"unowned" ~observed:(checkpoint "wait") ~checkpoint:(checkpoint "wrong lane"));
     ignore (Owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "consumed") |> owner_ok)) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "autonomous writer did not execute");
  let writer = Option.get !leaked in
  refused "outside caller reused a former child"
    (Owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "after child"));
  (match Owner.run_autonomous_turn owner (fun () ->
     refused "new child borrowed an old token"
       (Owner.advance_autonomous_input_checkpoint owner ~writer ~checkpoint:(checkpoint "new child"));
     let current = Owner.begin_input_checkpoint owner ~trace_id |> owner_ok in
     check bool "new child observes consumed evidence" true
       (Option.equal Keeper_checkpoint_ref.equal (Some (checkpoint "consumed"))
         (Owner.input_checkpoint_reference current))) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _ | `Interrupted) | Error _ -> fail "second child did not execute");
  (match Owner.run_maintenance_if_idle owner (fun () ->
     refused "maintenance captured an input writer" (Owner.begin_input_checkpoint owner ~trace_id)) with
   | Ok (`Ran ()) -> ()
   | Ok (`Busy _) | Error _ -> fail "maintenance did not execute");
  ignore (Owner.begin_stopping owner |> owner_ok)
;;

let test_owner_preparation_wait_and_explicit_retry ?(generic_failure=false)
    ?(retry_readback_failure=false) ?retry_fault fault () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let id = operation_id "kmsg-preparation-owner" in
  let other = operation_id "kmsg-preparation-independent" in
  let queued = operation_id "kmsg-preparation-queued-during-wait" in
  let input = operation_input "Original request with original authority" in
  let owner_p, owner_resolver = Eio.Promise.create () in
  let blocked, blocked_resolver = Eio.Promise.create () in
  let independent, independent_resolver = Eio.Promise.create () in
  let independent_started, independent_started_resolver = Eio.Promise.create () in
  let release_independent, release_independent_resolver = Eio.Promise.create () in
  let queued_finished, queued_finished_resolver = Eio.Promise.create () in
  let finished, finished_resolver = Eio.Promise.create () in
  let attempts = ref 0 in
  let scope = Keeper_execution_scope_id.direct_operation id in
  let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh scope) |> Result.get_ok in
  let checkpoint = Keeper_semantic_execution.Official_client
      {client_kind=Codex;runtime_id="codex.owner";session_id="owned-session";turn_id="owned-turn";
       tool_surface_sha256=Keeper_checkpoint_ref.sha256_of_canonical_bytes "owned tools";frame} in
  let failure = Keeper_internal_error.guidance_preparation_unavailable
      ~field:"keeper.test_guidance" "missing managed asset" in
  let check_original owner =
    let current = Owner.exact_operation owner id |> owner_ok |> Option.get in
    check bool "Owner retains exact original input" true (current.input=Some input);
    check bool "Owner retains exact checkpoint" true
      (Option.equal Keeper_semantic_execution.equal_gate_checkpoint (Some checkpoint)
        (Owner.direct_checkpoint owner ~operation_id:id |> owner_ok)) in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
    if Chat_operation.Operation_id.equal id operation.operation_id then (
      incr attempts;
      match !attempts with
      | 1 ->
        Owner.defer_direct_checkpoint owner ~operation_id:id ~execution_digest:operation.execution_digest
          ~checkpoint |> owner_ok |> ignore;
        Owner.Operation_deferred
      | 2 ->
        check_original owner;
        Owner.resume_direct_checkpoint owner ~operation_id:id ~observed:checkpoint |> owner_ok;
        let generic_config = Agent_core.Error.Config
            (Agent_core.Error.InvalidConfig {field="unrelated";detail="not a preparation witness"}) in
        (match Owner.wait_direct_preparation owner ~operation_id:id
            ~execution_digest:operation.execution_digest ~observed:checkpoint ~failure:generic_config with
         | Error _ -> () | Ok _ -> fail "generic Config error gained preparation retry authority");
        if generic_failure then
          Owner.Operation_failed {kind=Chat_operation.Turn_exception;
            detail=Agent_core.Error.to_string generic_config;issue = None; outcome_ref=None}
        else (
        Option.iter Keeper_chat_operation_store.For_testing.fail_next_commit fault;
        let retained = Owner.wait_direct_preparation owner ~operation_id:id
            ~execution_digest:operation.execution_digest ~observed:checkpoint ~failure in
        (match fault,retained with
         | Some Keeper_chat_operation_store.For_testing.Fail_before_commit, Error _ -> ()
         | _,result -> result |> owner_ok |> ignore);
        let operation_state () =
          Owner.exact_operation owner id |> Result.map_error Owner.error_to_string
          |> fun result -> Result.bind result (function Some operation -> Ok operation.Chat_operation.state
            | None -> Error "original operation disappeared") in
        let pending_continuation () =
          Owner.direct_checkpoint owner ~operation_id:id |> Result.map_error Owner.error_to_string
          |> Result.map (Option.map (function
              | Keeper_semantic_execution.Official_client checkpoint -> Keeper_direct_gate_continuation.Bound_official_client checkpoint
              | Agent_core checkpoint -> Bound_checkpoint checkpoint)) in
        (* This is the real stream projection that used to turn the rolled-back
           preparation wait into Owner.Operation_failed and erase original input. *)
        Server_routes_http_keeper_stream.For_testing.operation_execution_of_outcome
          ~failure_issue:None
          ~operation_state ~pending_continuation
          ~outcome:(Some (Server_routes_http_keeper_stream.Failed
            {kind=Turn_failed;detail="typed preparation could not commit its wait"}))
          ~delivery:(Error "preparation failed"))
      | 3 ->
        let preceding = Owner.exact_operation owner queued |> owner_ok |> Option.get in
        check bool "waiting input completes before the preparation retry" true
          (match preceding.state with
           | Chat_operation.Succeeded _ -> true
           | Chat_operation.Queued | Chat_operation.Running _ | Chat_operation.Failed _ | Chat_operation.Cancelled _ -> false);
        check_original owner;
        Owner.resume_direct_checkpoint owner ~operation_id:id ~observed:checkpoint |> owner_ok;
        Owner.enter_direct_preparation owner ~operation_id:id ~execution_digest:operation.execution_digest |> owner_ok;
        Owner.Operation_succeeded {outcome_ref="original resumed once"}
      | _ -> fail "preparation wait automatically retried")
    else if Chat_operation.Operation_id.equal other operation.operation_id then (
      check_original owner;
      Eio.Promise.resolve independent_started_resolver ();
      Eio.Promise.await release_independent;
      Owner.Operation_succeeded {outcome_ref="independent finished"})
    else (
      check bool "input admitted during preparation wait claims first" true
        (Chat_operation.Operation_id.equal queued operation.operation_id);
      check int "preparation retry has not overtaken waiting input" 2 !attempts;
      check_original owner;
      Owner.Operation_succeeded {outcome_ref="queued input finished"}) in
  let path = Filename.temp_file "keeper-owner-preparation-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () ->
    Keeper_chat_operation_store.For_testing.clear_preparation_retry_read_fault ();
    if Sys.file_exists path then Unix.unlink path);
  let owner = Owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 42.) ~keeper_name:"preparation-owner"
      ~initial_meta:(Some (make_meta "preparation-owner"))
      ~operation_runner:(Some Owner.{ready=(fun ~keeper_name:_ -> true);execute;
        on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution:_ ->
          match claimed_operation_id with
          | Some current when Chat_operation.Operation_id.equal current id ->
            if !attempts=2 then Eio.Promise.resolve blocked_resolver ()
            else if !attempts=3 then Eio.Promise.resolve finished_resolver ()
          | Some current when Chat_operation.Operation_id.equal current other -> Eio.Promise.resolve independent_resolver ()
          | Some current when Chat_operation.Operation_id.equal current queued -> Eio.Promise.resolve queued_finished_resolver ()
          | Some _ | None -> ()); on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled}) |> owner_ok in
  Eio.Promise.resolve owner_resolver owner;
  Owner.submit_operation owner ~operation_id:id ~source:operation_source ~input |> owner_ok |> ignore;
  Eio.Promise.await blocked;
  if generic_failure then (
    check bool "generic Config settlement has no preparation wait" true
      (Option.is_none (Owner.direct_preparation_wait owner ~operation_id:id |> owner_ok));
    let terminal = Owner.exact_operation owner id |> owner_ok |> Option.get in
    check string "generic failure follows its terminal path" "failed" (Chat_operation.state_to_string terminal.state);
    check bool "terminal generic failure releases original input" true (Option.is_none terminal.input);
    (match Owner.retry_direct_preparation owner ~operation_id:id
        ~expected_revision:0L ~execution_digest:terminal.execution_digest with
     | Error _ -> () | Ok _ -> fail "generic failure acquired preparation retry authority");
    check int "generic failure was never automatically dispatched again" 2 !attempts;
    Owner.begin_stopping owner |> owner_ok |> ignore)
  else (
  let waiting = Owner.direct_preparation_wait owner ~operation_id:id |> owner_ok |> Option.get in
  check int "no automatic retry after child settlement" 2 !attempts;
  check_original owner;
  Owner.submit_operation owner ~operation_id:other ~source:operation_source
    ~input:(operation_input "Independent steering") |> owner_ok |> ignore;
  Eio.Promise.await independent_started;
  Owner.submit_operation owner ~operation_id:queued ~source:operation_source
    ~input:(operation_input "Input admitted before preparation retry") |> owner_ok |> ignore;
  check int "new admission does not retry blocked operation" 2 !attempts;
  (* An injected retry fault fences the Owner store, and the Owner reopens it
     only while no chat child runs (Keeper_owner.chat_child_in_flight). A
     fault variant therefore frees the slot before it fails the retry. A
     variant without a fault holds the slot, so the retried operation and the
     waiting input become claimable together and the order is observable. *)
  let holds_slot_through_retry = Option.is_none retry_fault in
  if not holds_slot_through_retry then (
    Eio.Promise.resolve release_independent_resolver ();
    Eio.Promise.await independent;
    Eio.Promise.await queued_finished);
  (match Owner.retry_direct_preparation owner ~operation_id:id
      ~expected_revision:(Int64.pred waiting.revision) ~execution_digest:waiting.execution_digest with
   | Error _ -> () | Ok _ -> fail "stale retry was admitted");
  Option.iter Keeper_chat_operation_store.For_testing.fail_next_commit retry_fault;
  if retry_readback_failure then Keeper_chat_operation_store.For_testing.fail_next_preparation_retry_read ();
  let retried = Owner.retry_direct_preparation owner ~operation_id:id
      ~expected_revision:waiting.revision ~execution_digest:waiting.execution_digest in
  (match retry_fault,retry_readback_failure,retried with
   | Some Keeper_chat_operation_store.For_testing.Fail_before_commit, _, Error _ ->
     check bool "retry rollback keeps exact wait" true
       (Owner.direct_preparation_wait owner ~operation_id:id |> owner_ok = Some waiting);
     Owner.wake_operation_drain owner |> owner_ok;
     check_original owner;
     check int "retry rollback cannot dispatch" 2 !attempts;
     Owner.retry_direct_preparation owner ~operation_id:id
       ~expected_revision:waiting.revision ~execution_digest:waiting.execution_digest |> owner_ok |> ignore
   | Some Keeper_chat_operation_store.For_testing.Fail_after_commit, true, Error (Owner.Store_unavailable _ as error) ->
     check bool "public store failure preserves unknown acceptance" true
       (Keeper_chat_public_error.pre_acceptance
         (Keeper_chat_public_error.of_command_error (Owner_registry.Command_rejected error))
        = Keeper_chat_public_error.Acceptance_unknown);
     check int "unconfirmed response did not start another child" 2 !attempts;
     check_original owner;
     check bool "the committed retry exposes no second preparation wait" true
       (Option.is_none (Owner.direct_preparation_wait owner ~operation_id:id |> owner_ok));
     (match Owner.retry_direct_preparation owner ~operation_id:id
         ~expected_revision:waiting.revision ~execution_digest:waiting.execution_digest with
      | Error _ -> () | Ok _ -> fail "uncertainty authorized a fresh stale retry");
     Owner.wake_operation_drain owner |> owner_ok
   | _,_,result -> result |> owner_ok |> ignore);
  if holds_slot_through_retry then Eio.Promise.resolve release_independent_resolver ();
  Eio.Promise.await independent;
  Eio.Promise.await queued_finished;
  Eio.Promise.await finished;
  check int "explicit retry runs original operation exactly once" 3 !attempts;
  let terminal = Owner.exact_operation owner id |> owner_ok |> Option.get in
  check bool "successful continuation releases original input" true (Option.is_none terminal.input);
  check string "original operation completes" "succeeded" (Chat_operation.state_to_string terminal.state);
  Owner.begin_stopping owner |> owner_ok |> ignore)
;;

(* A task that ended its turn on a background request is not claimed until the
   request's receipt arrives, even after the slot frees and the drain wakes. A
   notice for another request changes nothing. The notice for its own request
   makes it claimable and the Owner starts that claim. *)
let test_owner_receipt_wait_holds_the_claim_until_the_receipt_arrives () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let id = operation_id "kmsg-receipt-wait" in
  let other = operation_id "kmsg-receipt-independent" in
  let input = operation_input "Wait for a background request" in
  let request_id = "request-awaited" in
  let owner_p, owner_resolver = Eio.Promise.create () in
  let deferred, deferred_resolver = Eio.Promise.create () in
  let independent, independent_resolver = Eio.Promise.create () in
  let finished, finished_resolver = Eio.Promise.create () in
  let attempts = ref 0 in
  let scope = Keeper_execution_scope_id.direct_operation id in
  let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh scope) |> Result.get_ok in
  let checkpoint = Keeper_semantic_execution.Official_client
      {client_kind=Codex;runtime_id="codex.owner";session_id="receipt-session";turn_id="receipt-turn";
       tool_surface_sha256=Keeper_checkpoint_ref.sha256_of_canonical_bytes "receipt tools";frame} in
  let wait = Keeper_semantic_execution.receipt_obligation ~request_id
      ~state:Keeper_semantic_execution.Pending |> Result.get_ok in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let owner = Eio.Promise.await owner_p in
    let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
    if Chat_operation.Operation_id.equal id operation.operation_id then (
      incr attempts;
      match !attempts with
      | 1 ->
        Owner.defer_direct_checkpoint ~receipt_waits:[wait] owner ~operation_id:id
          ~execution_digest:operation.execution_digest ~checkpoint |> owner_ok |> ignore;
        Eio.Promise.resolve deferred_resolver ();
        Owner.Operation_deferred
      | 2 ->
        Owner.resume_direct_checkpoint owner ~operation_id:id ~observed:checkpoint |> owner_ok;
        Owner.enter_direct_preparation owner ~operation_id:id
          ~execution_digest:operation.execution_digest |> owner_ok;
        Owner.Operation_succeeded {outcome_ref="resumed after its receipt"}
      | _ -> fail "the waiting task was claimed again")
    else Owner.Operation_succeeded {outcome_ref="independent finished"} in
  let path = Filename.temp_file "keeper-owner-receipt-wait-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () -> if Sys.file_exists path then Unix.unlink path);
  let owner = Owner.start ~base_path:(Filename.dirname path) ~sw
      ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
      ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
      ~now:(fun () -> 42.) ~keeper_name:"receipt-wait-owner"
      ~initial_meta:(Some (make_meta "receipt-wait-owner"))
      ~operation_runner:(Some Owner.{ready=(fun ~keeper_name:_ -> true);execute;
        on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution:_ ->
          match claimed_operation_id with
          | Some current when Chat_operation.Operation_id.equal current id ->
            if !attempts=2 then Eio.Promise.resolve finished_resolver ()
          | Some current when Chat_operation.Operation_id.equal current other ->
            Eio.Promise.resolve independent_resolver ()
          | Some _ | None -> ()); on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled}) |> owner_ok in
  Eio.Promise.resolve owner_resolver owner;
  Owner.submit_operation owner ~operation_id:id ~source:operation_source ~input |> owner_ok |> ignore;
  Eio.Promise.await deferred;
  Owner.wake_operation_drain owner |> owner_ok;
  Owner.submit_operation owner ~operation_id:other ~source:operation_source
    ~input:(operation_input "Independent steering") |> owner_ok |> ignore;
  Eio.Promise.await independent;
  check int "the slot freed and the drain woke, but the waiting task was not claimed" 1 !attempts;
  let unrelated = Owner.receipt_arrived owner ~request_id:"request-unrelated"
      ~resolution:Keeper_semantic_execution.Receipt_in_outbox |> owner_ok in
  check bool "a notice for another request finds no owner" true
    (unrelated = Keeper_chat_operation_store.Receipt_without_owner);
  Owner.wake_operation_drain owner |> owner_ok;
  check int "and starts nothing" 1 !attempts;
  let arrived = Owner.receipt_arrived owner ~request_id
      ~resolution:Keeper_semantic_execution.Receipt_in_outbox |> owner_ok in
  check bool "the notice for its request resolves the entry" true
    (arrived = Keeper_chat_operation_store.Receipt_resolved);
  Eio.Promise.await finished;
  check int "the Owner claimed the task once after the receipt arrived" 2 !attempts;
  let terminal = Owner.exact_operation owner id |> owner_ok |> Option.get in
  check string "the task completes" "succeeded" (Chat_operation.state_to_string terminal.state);
  let late = Owner.receipt_arrived owner ~request_id
      ~resolution:Keeper_semantic_execution.Receipt_in_outbox |> owner_ok in
  check bool "a notice after the task ended finds no owner" true
    (late = Keeper_chat_operation_store.Receipt_without_owner);
  Owner.begin_stopping owner |> owner_ok |> ignore
;;

(* #53995: An uncaught exception inside one Keeper's owner or turn child fiber
   must be contained inside that Keeper's own [Eio.Switch.t] bulkhead. It must
   notify [on_bulkhead_fault] and close only that Keeper, never failing the
   shared pool switch or disrupting sibling Keepers. *)
let test_per_keeper_bulkhead_isolates_uncaught_fault () =
  Eio_main.run @@ fun _env ->
  let temp_dir = Filename.temp_dir "keeper-bulkhead-" "" in
  let faulty_faulted, mark_faulted = Eio.Promise.create () in
  let exception Simulated_keeper_crash in
  Eio.Switch.run (fun pool_sw ->
    let faulty =
      owner_ok
        (Owner.start_supervised
           ~on_bulkhead_fault:(fun owner exn ->
             Eio.Promise.resolve mark_faulted (owner, exn))
           ~sw:pool_sw
           ~base_path:temp_dir
           ~store:
             { replace = (fun _ -> raise Simulated_keeper_crash)
             ; remove = (fun _ -> Ok ())
             }
           ~operation_store_path:(Filename.concat temp_dir "faulty.sqlite3")
           ~session_root:(Filename.concat temp_dir "traces")
           ~now:(fun () -> 42.0)
           ~operation_runner:None
           ~keeper_name:"faulty-keeper"
           ~initial_meta:(Some (make_meta "faulty-keeper")))
    in
    let sibling =
      owner_ok
        (Owner.start_supervised
           ~on_bulkhead_fault:(fun _owner exn ->
             failf "sibling bulkhead unexpectedly faulted: %s" (Printexc.to_string exn))
           ~sw:pool_sw
           ~base_path:temp_dir
           ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
           ~operation_store_path:(Filename.concat temp_dir "sibling.sqlite3")
           ~session_root:(Filename.concat temp_dir "traces")
           ~now:(fun () -> 42.0)
           ~operation_runner:None
           ~keeper_name:"sibling-keeper"
           ~initial_meta:(Some (make_meta "sibling-keeper")))
    in
    (match Owner.apply_meta faulty (assign_task "trigger-crash") with
     | Error Owner.Owner_closed -> ()
     | Error other -> failf "expected Owner_closed after bulkhead fault, got %s" (Owner.error_to_string other)
     | Ok _ -> fail "faulty keeper unexpectedly succeeded");
    let faulted_owner, caught = Eio.Promise.await faulty_faulted in
    check bool "bulkhead observer received the exact faulted owner" true
      (faulted_owner == faulty);
    check bool "bulkhead observer saw the exact uncaught exception" true
      (caught = Simulated_keeper_crash);
    let sibling_meta =
      owner_ok (Owner.apply_meta sibling (assign_task "sibling-survives"))
    in
    check bool "sibling keeper remains healthy on the same pool switch" true
      (holds_fixture_task (Option.get sibling_meta));
    Owner.begin_stopping sibling |> owner_ok |> ignore)
;;

(* Registry-level bulkhead quarantine: quarantining a faulted owner removes only
   that exact owner, leaves sibling Keepers alive, and symmetrically blocks
   re-entry through both [ensure_in_pool] and [create_meta] with
   [Owner_unavailable] instead of looping restart<->quarantine. A stale owner
   handle cannot quarantine a healthy replacement owner. *)
let test_registry_quarantine_fences_faulted_owner_and_blocks_reentry () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "registry-quarantine-test"));
  let faulty_meta = make_meta "registry-faulty" in
  let sibling_meta = make_meta "registry-sibling" in
  Keeper_meta_store.replace_snapshot config faulty_meta |> Result.get_ok;
  Keeper_meta_store.replace_snapshot config sibling_meta |> Result.get_ok;
  Eio.Switch.run (fun sw ->
    (match
       Owner_registry.install_from_store
         ~sw
         ~operation_runner:None
         config
     with
     | Ok count -> check int "both owners installed" 2 count
     | Error err -> fail (Owner_registry.install_error_to_string err));
    let faulty_owner =
      match Owner_registry.get ~base_path ~keeper_name:faulty_meta.name with
      | Ok owner -> owner
      | Error err -> fail (Owner_registry.lookup_error_to_string err)
    in
    let sibling_owner =
      match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
      | Ok owner -> owner
      | Error err -> fail (Owner_registry.lookup_error_to_string err)
    in
    let exception Simulated_registry_fault in
    (* Wrong handle identity must NOT quarantine the sibling. *)
    Owner_registry.For_testing.quarantine_faulted_owner
      ~base_path
      ~keeper_name:sibling_meta.name
      faulty_owner
      Simulated_registry_fault;
    Eio.Fiber.yield ();
    Eio.Fiber.yield ();
    (match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
     | Ok current -> check bool "mismatched handle left sibling untouched" true (current == sibling_owner)
     | Error err -> fail (Owner_registry.lookup_error_to_string err));
    (* Exact handle identity quarantines ONLY faulty_owner. *)
    Owner_registry.For_testing.quarantine_faulted_owner
      ~base_path
      ~keeper_name:faulty_meta.name
      faulty_owner
      Simulated_registry_fault;
    Eio.Fiber.yield ();
    Eio.Fiber.yield ();
    (match Owner_registry.get ~base_path ~keeper_name:faulty_meta.name with
     | Error (Owner_registry.Owner_unavailable name) ->
       check string "faulted keeper is unavailable" faulty_meta.name name
     | Error err -> fail (Owner_registry.lookup_error_to_string err)
     | Ok _ -> fail "faulted keeper remained live in registry");
    (match Owner_registry.For_testing.ensure_in_pool ~base_path faulty_meta with
     | Error (Owner_registry.Owner_unavailable name) ->
       check string "ensure_in_pool refuses quarantined keeper symmetrically" faulty_meta.name name
     | Error err -> fail (Owner_registry.lookup_error_to_string err)
     | Ok _ -> fail "ensure_in_pool restarted a quarantined keeper");
    (match Owner_registry.create_meta ~base_path faulty_meta with
     | Error
         (Owner_registry.Command_lookup_failed
            (Owner_registry.Owner_unavailable name)) ->
       check string "create_meta refuses quarantined keeper symmetrically" faulty_meta.name name
     | Error err -> fail (Owner_registry.command_error_to_string err)
     | Ok _ -> fail "create_meta overwrote a quarantined keeper");
    (match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
     | Ok current -> check bool "sibling remains live after faulty quarantine" true (current == sibling_owner)
     | Error err -> fail (Owner_registry.lookup_error_to_string err));
    ignore (Owner_registry.begin_stopping_all ~base_path)))
;;

(* Red-Team P0-8: owner startup failure or bulkhead quarantine must NEVER
   poison [pool.owners_mu] for sibling Keepers, and [clear_unavailable] must
   unfence a quarantined keeper cleanly without restarting the server. *)
let test_registry_startup_failure_never_poisons_mutex_and_unavailable_recovers () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      ignore (Workspace.init config ~agent_name:(Some "registry-p08-test"));
      let sibling_meta = make_meta "p08-sibling" in
      let blocked_meta = make_meta "p08-blocked" in
      let recover_meta = make_meta "p08-recover" in
      Keeper_meta_store.replace_snapshot config sibling_meta |> Result.get_ok;
      Keeper_meta_store.replace_snapshot config recover_meta |> Result.get_ok;
      (* Block [p08-blocked]'s operation store directory with a regular file so
         [start_owner] fails during [ensure_in_pool]. *)
      let keepers_rt = Workspace.keepers_runtime_dir config in
      Fs_compat.mkdir_p keepers_rt;
      Fs_compat.save_file (Filename.concat keepers_rt blocked_meta.name) "not-a-dir";
      Eio.Switch.run (fun sw ->
        (match
           Owner_registry.install_from_store
             ~sw
             ~operation_runner:None
             config
         with
         | Ok count -> check int "two healthy owners installed" 2 count
         | Error err -> fail (Owner_registry.install_error_to_string err));
        let sibling_owner =
          match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
          | Ok owner -> owner
          | Error err -> fail (Owner_registry.lookup_error_to_string err)
        in
        let recover_owner =
          match Owner_registry.get ~base_path ~keeper_name:recover_meta.name with
          | Ok owner -> owner
          | Error err -> fail (Owner_registry.lookup_error_to_string err)
        in
        (* Failed startup for [p08-blocked] must return typed Error and leave
           [pool.owners_mu] unpoisoned for sibling lookups. *)
        (match Owner_registry.For_testing.ensure_in_pool ~base_path blocked_meta with
         | Error (Owner_registry.Owner_initialization_failed _) -> ()
         | Error err -> fail (Owner_registry.lookup_error_to_string err)
         | Ok _ -> fail "expected Owner_initialization_failed for file-blocked dir");
        (match Owner_registry.get ~base_path ~keeper_name:sibling_meta.name with
         | Ok current ->
           check bool "sibling lookup succeeds (owners_mu not poisoned)" true
             (current == sibling_owner)
         | Error err -> fail (Owner_registry.lookup_error_to_string err));
        (* Quarantine [p08-recover], verify unavailable, then clear_unavailable
           and verify it cleanly restarts without server restart! *)
        let exception Simulated_p08_fault in
        Owner_registry.For_testing.quarantine_faulted_owner
          ~base_path
          ~keeper_name:recover_meta.name
          recover_owner
          Simulated_p08_fault;
        Eio.Fiber.yield ();
        Eio.Fiber.yield ();
        (match Owner_registry.get ~base_path ~keeper_name:recover_meta.name with
         | Error (Owner_registry.Owner_unavailable _) -> ()
         | Error err -> fail (Owner_registry.lookup_error_to_string err)
         | Ok _ -> fail "expected Owner_unavailable after quarantine");
        (match Owner_registry.clear_unavailable ~base_path ~keeper_name:recover_meta.name with
         | Ok cleared -> check bool "unavailable fence cleared" true cleared
         | Error err -> fail (Owner_registry.lookup_error_to_string err));
        (match Owner_registry.clear_unavailable ~base_path ~keeper_name:recover_meta.name with
         | Ok cleared -> check bool "second clear is idempotent false" false cleared
         | Error err -> fail (Owner_registry.lookup_error_to_string err));
        (match Owner_registry.For_testing.ensure_in_pool ~base_path recover_meta with
         | Ok restarted ->
           check bool "restarted owner is a fresh handle" true (restarted != recover_owner)
         | Error err ->
           fail ("ensure_in_pool failed after clear_unavailable: "
                 ^ Owner_registry.lookup_error_to_string err));
        (* Cancelled starter with concurrent waiter must NEVER deadlock pool.starting
           or leave resolver unresolved, and a subsequent ensure_in_pool must succeed. *)
        let race_meta = make_meta "p08-cancel-race" in
        Keeper_meta_store.replace_snapshot config race_meta |> Result.get_ok;
        let waiter_result = ref None in
        let waiter_done = Eio.Promise.create () in
        Eio.Fiber.fork ~sw (fun () ->
          let res = Owner_registry.For_testing.ensure_in_pool ~base_path race_meta in
          waiter_result := Some res;
          Eio.Promise.resolve (snd waiter_done) ());
        (try
           Eio.Fiber.first
             (fun () ->
                ignore
                  (Owner_registry.For_testing.ensure_in_pool ~base_path race_meta
                   : (Keeper_owner.t, Owner_registry.lookup_error) result))
             (fun () -> Eio.Fiber.yield ())
         with
         | Eio.Cancel.Cancelled _ -> ());
        Eio.Promise.await (fst waiter_done);
        check bool "concurrent waiter resolved without deadlocking" true
          (Option.is_some !waiter_result);
        (match Owner_registry.For_testing.ensure_in_pool ~base_path race_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after starter cancellation race: "
                 ^ Owner_registry.lookup_error_to_string err));
        (* Explicit sub-switch failure cancelling starter with a concurrent waiter
           on the outer switch must still clean pool.starting and resolve the
           waiter cleanly, even if rollback encounters cancellation. *)
        let abort_meta = make_meta "p08-starter-abort" in
        Keeper_meta_store.replace_snapshot config abort_meta |> Result.get_ok;
        let abort_waiter_done = Eio.Promise.create () in
        let abort_waiter_res = ref None in
        Eio.Fiber.fork ~sw (fun () ->
          let res = Owner_registry.For_testing.ensure_in_pool ~base_path abort_meta in
          abort_waiter_res := Some res;
          Eio.Promise.resolve (snd abort_waiter_done) ());
        (let exception Abort_starter in
         try
           Eio.Switch.run (fun starter_sw ->
             Eio.Fiber.fork ~sw:starter_sw (fun () ->
               ignore
                 (Owner_registry.For_testing.ensure_in_pool ~base_path abort_meta
                  : (Keeper_owner.t, Owner_registry.lookup_error) result));
             Eio.Switch.fail starter_sw Abort_starter)
         with
         | Abort_starter -> ());
        Eio.Promise.await (fst abort_waiter_done);
        check bool "waiter wakes cleanly after starter sub-switch abort" true
          (Option.is_some !abort_waiter_res);
        (match Owner_registry.For_testing.ensure_in_pool ~base_path abort_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after starter sub-switch abort: "
                 ^ Owner_registry.lookup_error_to_string err));
        (* Red-Team Round 4 P2-1: if [record_failed_operations] raises an
           exception or encounters cancellation inside [start_owner], the newly
           started [Keeper_owner.t] MUST be stopped immediately (zero ghost
           actor left on [pool.sw]) and subsequent startup must succeed. *)
        let rec_fail_meta = make_meta "p08-record-fail" in
        Keeper_meta_store.replace_snapshot config rec_fail_meta |> Result.get_ok;
        let captured_exn_owner = ref None in
        let exception Simulated_record_failed_ops in
        (match
           Owner_registry.For_testing.with_record_failed_operations_hook
             (fun ~keeper_name owner ->
                if String.equal keeper_name rec_fail_meta.name
                then (
                  captured_exn_owner := Some owner;
                  raise Simulated_record_failed_ops))
             (fun () -> Owner_registry.For_testing.ensure_in_pool ~base_path rec_fail_meta)
         with
         | Error (Owner_registry.Owner_initialization_failed _) -> ()
         | Error err ->
           fail ("expected Owner_initialization_failed, got "
                 ^ Owner_registry.lookup_error_to_string err)
         | Ok _ -> fail "expected ensure_in_pool to fail when record_failed_operations raises");
        (match !captured_exn_owner with
         | None -> fail "record_failed_operations hook did not run"
         | Some ghost ->
           check bool "started owner marked stopping after record_failed_operations exn" true
             (Owner.projection ghost).Keeper_owner_reducer.stopping;
           (match Owner.run_autonomous_turn ghost (fun () -> ()) with
            | Error Owner.Owner_stopping -> ()
            | Error err ->
              fail ("expected Owner_stopping after record_failed_operations exn, got "
                    ^ Owner.error_to_string err)
            | Ok _ -> fail "started owner leaked alive on pool.sw after exception"));
        (match Owner_registry.For_testing.ensure_in_pool ~base_path rec_fail_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after record_failed_operations exn cleanup: "
                 ^ Owner_registry.lookup_error_to_string err));
        let rec_cancel_meta = make_meta "p08-record-cancel" in
        Keeper_meta_store.replace_snapshot config rec_cancel_meta |> Result.get_ok;
        let captured_cancel_owner = ref None in
        let exception Simulated_record_cancel in
        (try
           Eio.Switch.run (fun cancel_sw ->
             Owner_registry.For_testing.with_record_failed_operations_hook
               (fun ~keeper_name owner ->
                  if String.equal keeper_name rec_cancel_meta.name
                  then (
                    captured_cancel_owner := Some owner;
                    Eio.Switch.fail cancel_sw Simulated_record_cancel;
                    Eio.Fiber.yield ()))
               (fun () ->
                  ignore
                    (Owner_registry.For_testing.ensure_in_pool ~base_path rec_cancel_meta
                     : (Keeper_owner.t, Owner_registry.lookup_error) result)))
         with
         | Simulated_record_cancel -> ());
        (match !captured_cancel_owner with
         | None -> fail "record_failed_operations cancel hook did not run"
         | Some ghost ->
           check bool "started owner marked stopping after record_failed_operations cancel" true
             (Owner.projection ghost).Keeper_owner_reducer.stopping;
           (match Owner.run_autonomous_turn ghost (fun () -> ()) with
            | Error Owner.Owner_stopping -> ()
            | Error err ->
              fail ("expected Owner_stopping after record_failed_operations cancel, got "
                    ^ Owner.error_to_string err)
            | Ok _ -> fail "started owner leaked alive on pool.sw after cancellation"));
        (match Owner_registry.For_testing.ensure_in_pool ~base_path rec_cancel_meta with
         | Ok _ -> ()
         | Error err ->
           fail ("ensure_in_pool failed after record_failed_operations cancel cleanup: "
                 ^ Owner_registry.lookup_error_to_string err));
        ignore (Owner_registry.begin_stopping_all ~base_path)))
;;

let () =
  run
    "keeper owner"
    [ ( "bulkhead isolation", [
        test_case "uncaught keeper fault stays inside its own switch and spares siblings" `Quick
          test_per_keeper_bulkhead_isolates_uncaught_fault;
        test_case "registry quarantine fences only exact faulted owner and blocks re-entry" `Quick
          test_registry_quarantine_fences_faulted_owner_and_blocks_reentry;
        test_case "startup failure never poisons owners_mu and clear_unavailable recovers" `Quick
          test_registry_startup_failure_never_poisons_mutex_and_unavailable_recovers ] )
    ; ( "receipt wait", [
        test_case "a task waiting for a receipt is claimed only after it arrives" `Quick
          test_owner_receipt_wait_holds_the_claim_until_the_receipt_arrives ] )
    ; ( "preparation wait", [
        test_case "generic Config settlement cannot gain preparation retry authority" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~generic_failure:true None);
        test_case "exact retained operation retries only explicitly" `Quick
          (test_owner_preparation_wait_and_explicit_retry None);
        test_case "real stream failure after wait rollback retains exact operation" `Quick
          (test_owner_preparation_wait_and_explicit_retry (Some Keeper_chat_operation_store.For_testing.Fail_before_commit));
        test_case "wait uncertainty confirms exact committed continuation" `Quick
          (test_owner_preparation_wait_and_explicit_retry (Some Keeper_chat_operation_store.For_testing.Fail_after_commit));
        test_case "retry rollback keeps the operation blocked" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~retry_fault:Keeper_chat_operation_store.For_testing.Fail_before_commit None);
        test_case "retry commit acknowledgement loss starts the confirmed child once" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~retry_fault:Keeper_chat_operation_store.For_testing.Fail_after_commit None);
        test_case "retry acknowledgement and confirmation loss recover the same authorized child" `Quick
          (test_owner_preparation_wait_and_explicit_retry ~retry_readback_failure:true
            ~retry_fault:Keeper_chat_operation_store.For_testing.Fail_after_commit None) ] )
    ; ( "input ownership", [test_case "writer binds child, lane and exact predecessor" `Quick
          test_input_writer_is_bound_to_child_and_predecessor] )
    ; ( "retry_deadline_rearm",
        [ test_case "earlier deadline replaces an armed later wake" `Quick
            (test_cooling_retry_rearms_earliest ~earlier_added_second:true)
        ; test_case "later deadline preserves an armed earlier wake" `Quick
            (test_cooling_retry_rearms_earliest ~earlier_added_second:false) ] )
    ; ( "reducer"
      , [ test_case
            "additive usage and pause are exact"
            `Quick
            test_pure_reducer_adds_deltas_and_preserves_pause
        ; test_case
            "turn numbers are spent at allocation"
            `Quick
            test_turn_numbers_are_spent_at_allocation
        ; test_case
            "profile update preserves runtime state"
            `Quick
            test_profile_update_preserves_owner_runtime_state
        ] )
    ; ( "payload"
      , [ test_case
            "connector route is exact and strict"
            `Quick
            test_operation_payload_preserves_connector_route
        ] )
    ; ( "actor"
      , [ test_case
            "concurrent commands are exact"
            `Quick
            test_actor_concurrent_commands_are_exact
        ; test_case
            "mailbox backpressures without drop"
            `Quick
            test_mailbox_backpressures_without_drop
        ; test_case
            "a cancelled caller stays until its command is answered"
            `Quick
            test_a_cancelled_caller_stays_until_its_command_is_answered
        ; test_case
            "a command the mailbox took as the owner closed is enqueued"
            `Quick
            test_a_command_the_mailbox_took_as_the_owner_closed_is_enqueued
        ; test_case
            "a command the full mailbox never took is closed"
            `Quick
            test_a_command_the_full_mailbox_never_took_is_closed
        ; test_case
            "store failure fences mutations"
            `Quick
            test_store_failure_fences_mutations
        ; test_case
            "visible publication is not durable success"
            `Quick
            test_visible_post_publish_failure_is_not_durable_success
        ; test_case
            "identity and delete guards"
            `Quick
            test_identity_and_delete_guards
        ; test_case
            "memory health hears a new trace or meta"
            `Quick
            test_memory_health_hears_a_new_trace_or_meta
        ; test_case
            "shutdown releases full mailbox requests"
            `Quick
            test_shutdown_releases_full_mailbox_requests
        ; test_case
            "stopping rejects new commands"
            `Quick
            test_stopping_rejects_new_commands
        ; test_case
            "stopping cancels and joins active child"
            `Quick
            test_stopping_cancels_and_joins_active_child
        ; test_case
            "stopping keeps a result the runner returned"
            `Quick
            test_stopping_keeps_a_result_the_runner_returned
        ; test_case
            "stopping cancels and joins autonomous child"
            `Quick
            test_stopping_cancels_and_joins_autonomous_child
        ; test_case
            "chat lane holder blocks autonomous admission"
            `Quick
            test_chat_lane_holder_blocks_autonomous_admission
        ; test_case
            "waiting autonomous turn takes the slot after one chat turn"
            `Quick
            test_waiting_autonomous_turn_takes_the_slot_after_one_chat_turn
        ; test_case
            "autonomous turn that admits nothing is still its line's turn"
            `Quick
            test_autonomous_turn_that_admits_nothing_is_still_its_lines_turn
        ; test_case
            "maintenance keeps the last line"
            `Quick
            test_maintenance_keeps_the_last_line
        ; test_case
            "kept request hears an operator pause"
            `Quick
            test_kept_request_hears_an_operator_pause
        ; test_case
            "kept request hears the owner stopping"
            `Quick
            test_kept_request_hears_the_owner_stopping
        ; test_case
            "chores clock runs while the request waits"
            `Quick
            test_chores_clock_runs_while_the_request_waits
        ; test_case
            "chores clock and requester end together"
            `Quick
            test_chores_clock_and_requester_end_together
        ; test_case
            "held autonomous offer hears a shutdown reservation"
            `Quick
            test_held_autonomous_offer_hears_a_shutdown_reservation
        ; test_case
            "cancelled autonomous offer never starts"
            `Quick
            test_cancelled_autonomous_offer_never_starts
        ; test_case
            "run-next gives chat the next turn"
            `Quick
            test_run_next_gives_chat_the_next_turn
        ; test_case "run-next revokes a protected claim before signaling" `Quick
            test_run_next_revokes_an_unspent_claim
        ; test_case "a second chat waits for the first child switch to release" `Quick
            test_next_chat_waits_for_child_release
        ; test_case "switch teardown cannot claim an operation" `Quick
            test_teardown_cannot_claim_work
        ; test_case
            "interrupting message gives chat the next turn"
            `Quick
            test_interrupting_message_gives_chat_the_next_turn
        ; test_case
            "message without a target keeps alternation"
            `Quick
            test_message_without_target_keeps_alternation
        ; test_case
            "message naming itself keeps alternation"
            `Quick
            test_message_naming_itself_keeps_alternation
        ; test_case
            "operation lifecycle is durable and projected"
            `Quick
            test_operation_lifecycle_is_durable_and_projected
        ; test_case
            "health observer tracks Owner projection mutations"
            `Quick
            test_health_state_change_observer_tracks_owner_projections
        ; test_case
            "health observer tracks committed metadata"
            `Quick
            test_health_observer_tracks_committed_metadata
        ; test_case
            "health observer wakes for uncertain metadata write"
            `Quick
            test_health_observer_wakes_for_uncertain_metadata_write
        ; test_case
            "health observer tracks pause classification"
            `Quick
            test_health_observer_tracks_pause_classification
        ; test_case
            "health observer wakes for uncertain metadata removal"
            `Quick
            test_health_observer_wakes_for_uncertain_metadata_removal
        ; test_case
            "health observer wakes after persistence exceptions"
            `Quick
            test_health_observer_wakes_after_persistence_exception
        ; test_case
            "metadata writes announce the Keeper row"
            `Quick
            test_metadata_writes_announce_the_keeper_row
        ; test_case
            "a token rotation announces the Keeper turns"
            `Quick
            test_a_token_rotation_announces_the_keeper_turns
        ; test_case
            "a raised metadata write announces the Keeper row"
            `Quick
            test_raised_metadata_write_announces_the_keeper_row
        ; test_case
            "creating or removing the meta announces the roster"
            `Quick
            test_creating_or_removing_the_meta_announces_the_roster
        ; test_case
            "health observer isolates callback cancellation"
            `Quick
            test_health_observer_callback_cancellation_is_isolated
        ; test_case
            "health observer propagates Owner scope cancellation"
            `Quick
            test_health_observer_propagates_owner_scope_cancellation
        ; test_case
            "health observer failure is isolated"
            `Quick
            test_health_state_change_observer_failure_is_isolated
        ; test_case "a retired chat child cannot claim a later slot" `Quick
            (fun () -> test_only_current_chat_child_can_claim true)
        ; test_case "a manual claim cannot bypass a selected chat child" `Quick
            (fun () -> test_only_current_chat_child_can_claim false)
        ; test_case
            "operation executor claims latest input and drains FIFO"
            `Quick
            test_operation_executor_claims_latest_input_and_drains_fifo
        ; test_case
            "operation executor exception is terminal and next runs"
            `Quick
            test_operation_executor_exception_is_terminal_and_next_runs
        ; test_case
            "operator interrupt settles as typed cancel"
            `Quick
            test_operator_interrupt_settles_as_typed_cancel
        ; test_case
            "stale exact interrupt cannot cancel replacement"
            `Quick
            test_exact_operation_interrupt_cannot_cancel_its_replacement
        ; test_case "chat stop cancels the turn and the queue continues" `Quick
            test_chat_interrupt_cancels_the_turn_and_the_queue_continues
        ; test_case "stale chat stop cannot cancel a successor" `Quick
            test_stale_chat_interrupt_cannot_cancel_a_successor
        ; test_case "chat stop during the settle has nothing to cancel" `Quick
            test_chat_interrupt_during_settle_has_nothing_to_cancel
        ; test_case "background maintenance yields to queued chat" `Quick
            test_background_maintenance_defers_to_queued_chat
        ; test_case "chat stop leaves a maintenance run alone" `Quick
            test_chat_stop_leaves_a_maintenance_run_alone
        ; test_case "chat stop after a failed settle names nothing current" `Quick
            test_chat_stop_after_a_failed_settle_names_nothing_current
        ; test_case "second stop during teardown still signals" `Quick
            test_second_stop_during_teardown_still_signals
        ; test_case "observed Esc cancels request-owned stalled HTTP" `Quick
            test_observed_stop_cancels_request_owned_stalled_http
        ; test_case "interactive Enter consumes input after cancelling stalled HTTP" `Quick
            test_interactive_enter_replaces_request_owned_stalled_http
        ; test_case "interactive admission honors stop and replay authority" `Quick test_interactive_admission_respects_stop_authority
        ; test_case "Esc before interactive POST retains paused admission" `Quick test_stop_before_interactive_admission_retains_message
        ; test_case "pending admission stop cannot pause another active child" `Quick test_pending_stop_cannot_pause_different_active_child
        ; test_case
            "is_operator_interrupt unwraps every shape"
            `Quick
            test_is_operator_interrupt_unwraps_every_shape
        ; test_case
            "combined-shape operator interrupt settles as typed cancel"
            `Quick
            test_operator_interrupt_combined_shape_settles_as_typed_cancel
        ; test_case
            "paused owner preserves queue until resume"
            `Quick
            test_paused_owner_preserves_queue_until_resume
        ; test_case
            "pause rechecks pending claim admission"
            `Quick
            test_pause_rechecks_pending_claim_admission
        ; test_case
            "startup interrupts Running without requeue"
            `Quick
            test_startup_interrupts_running_without_requeue
        ; test_case "startup hands the runner only what it interrupted" `Quick
            test_startup_hands_the_runner_only_what_it_interrupted
        ; test_case "native restart and stale callback preserve Owner progress" `Quick test_startup_requeues_exact_native_call
        ; test_case "restart settlement with unproven writers keeps calls unproven" `Quick
            test_startup_settlement_with_unproven_writers_keeps_calls_unproven
        ; test_case "a call an earlier restart requeued is proven after the next restart" `Quick
            test_startup_proves_the_writers_of_a_call_an_earlier_restart_requeued
        ; test_case "an earlier requeued call stays unproven without writer evidence" `Quick
            test_startup_keeps_an_earlier_requeued_call_unproven_without_writer_evidence
        ; test_case "a call bound before restart settlement stays unproven" `Quick
            test_a_call_bound_before_settlement_stays_unproven
        ; test_case "cancel ends an operation restart settlement requeued" `Quick
            test_cancel_ends_an_operation_restart_settlement_requeued
        ; test_case "restart settlement ends an operation whose journal is unreadable" `Quick
            test_restart_settlement_ends_an_operation_whose_journal_is_unreadable
        ; test_case "a failed claim closes the inherited call and the next operation runs" `Quick
            test_a_failed_claim_closes_the_inherited_call_and_the_next_operation_runs
        ; test_case "restart settlement reports what it did" `Quick
            test_restart_settlement_reports_what_it_did
        ; test_case "operation id stop leaves an autonomous slot holder alone" `Quick
            test_operation_id_interrupt_leaves_an_autonomous_slot_holder_alone
        ; test_case
            "registry start leaves a failure row for a restart-interrupted request"
            `Quick
            test_registry_start_leaves_a_failure_row_for_a_restart_interrupted_request
        ; test_case
            "registry start preserves failure when the source cannot supply a route"
            `Quick
            test_registry_start_preserves_failure_without_an_undecodable_route
        ; test_case "registry replays every failed fact and preserves earlier output" `Quick
            test_registry_replays_all_failed_facts_without_erasing_output
        ; test_case
            "registry start ends every batch member journal after a restart"
            `Quick
            test_registry_start_ends_every_batch_member_journal_after_a_restart
        ; test_case
            "startup Queued waits for runner readiness"
            `Quick
            test_startup_queued_waits_for_runner_readiness
        ; test_case "Gate waiting releases Owner without repeated children" `Quick
            test_gate_wait_releases_owner_without_repeated_children
        ; test_case "compatible direct messages share an execution" `Quick
            test_owner_coalesces_compatible_messages_and_preserves_other_conversations
        ; test_case "interactive Enter keeps FIFO until explicit run-next" `Quick
            test_interactive_enter_preserves_queue_order_until_explicit_run_next
        ; test_case "Esc resolves batch member before wire binding" `Quick (test_batch_member_interrupt_before_wire_binding ~interactive:false)
        ; test_case "interactive Enter resolves batch member before wire binding" `Quick (test_batch_member_interrupt_before_wire_binding ~interactive:true)
        ; test_case "cooling retry publishes readiness on wake" `Quick
            test_cooling_retry_readiness_refreshes_on_wake
        ; test_case "claim respects a later retry before the timer fires" `Quick
            (test_claim_observes_extended_retry_before_timer ~priority:`Normal)
        ; test_case "retry observers survive rollback" `Quick (test_batch_commit_recovery false)
        ; test_case "retry observers survive lost acknowledgement" `Quick (test_batch_commit_recovery true)
        ; test_case "mixed owner releases keep original order" `Quick
            test_mixed_retry_release_order
        ; test_case "move to end observes a retry extension" `Quick
            (test_claim_observes_extended_retry_before_timer ~priority:`End)
        ; test_case "run next observes a retry extension" `Quick
            (test_claim_observes_extended_retry_before_timer ~priority:`Next)
        ; test_case
            "an interrupt ends a turn waiting on its own owner"
            `Quick
            test_an_interrupt_ends_a_turn_waiting_on_its_own_owner
        ; test_case
            "a cancelled caller leaves a stop that waits for the child"
            `Quick
            test_a_cancelled_caller_leaves_a_stop_that_waits_for_the_child
        ; test_case "retry read failure recovers past deadline without external wake" `Quick
            test_retry_read_failure_recovers_and_rearms_after_deadline
        ; test_case "retry deadline crossing automatically wakes" `Quick
            test_retry_deadline_crossing_automatically_wakes
        ; test_case "runtime-deferred child drains the same original operation" `Quick
            test_runtime_deferred_child_keeps_same_operation_and_drains
        ; test_case
            "operation store failure is retried at the next mutation"
            `Quick
            test_operation_store_failure_is_retried_at_the_next_mutation
        ; test_case
            "a read under a failed reopen keeps the cause"
            `Quick
            test_a_read_under_a_failed_reopen_keeps_the_cause
        ; test_case "autonomous operator interrupt is a typed outcome" `Quick
            test_autonomous_operator_interrupt_is_a_typed_outcome
        ; test_case "idle wake recovers storage and answers queued chat" `Quick
            test_idle_wake_recovers_store_and_answers_queued_chat
        ; test_case "recovery keeps integrity failures fenced" `Quick
            test_recovery_keeps_integrity_failure_fenced
        ; test_case "the Owner lifts an availability fence without a command" `Quick
            test_owner_lifts_an_availability_fence_without_a_command
        ; test_case "recovery settles an orphaned child row without replay" `Quick
            test_recovery_settles_an_orphaned_child_row_without_replay
        ; test_case "recovery closes an active native call instead of running it" `Quick
            test_recovery_closes_an_active_native_call_instead_of_running_it
        ; test_case "availability recovers under an autonomous child" `Quick
            test_availability_recovers_under_an_autonomous_child
        ; test_case
            "Keeper owners do not cross-block"
            `Quick
            test_keeper_owners_do_not_cross_block
        ; test_case
            "Owner linearizes autonomous and chat children"
            `Quick
            test_owner_linearizes_autonomous_and_chat_children
        ; test_case
            "unready chat queue does not block autonomous"
            `Quick
            test_unready_chat_queue_does_not_block_autonomous
        ; test_case
            "queue cancel hands the committed batch to the runner"
            `Quick
            test_queue_cancel_hands_the_committed_batch_to_the_runner
        ; test_case
            "queue cancellation waits for the publishing child"
            `Quick
            test_queue_cancel_waits_for_the_publishing_child
        ; test_case
            "Owner shutdown linearizes and awaits child"
            `Quick
            test_owner_shutdown_linearizes_and_awaits_child
        ; test_case
            "Owner shutdown restore and transition are typed"
            `Quick
            test_owner_shutdown_restore_and_transition_are_typed
        ; test_case
            "distinct Owner autonomous children do not cross-block"
            `Quick
            test_autonomous_children_of_distinct_owners_do_not_cross_block
        ; test_case
            "root inventory loads and extends exactly once"
            `Quick
            test_root_inventory_loads_and_extends_exactly_once
        ; test_case
            "turn number survives an owner restart without commit"
            `Quick
            test_turn_number_survives_an_owner_restart_without_commit
        ; test_case
            "turn allocation types an absent keeper"
            `Quick
            test_turn_allocation_types_an_absent_keeper
        ; test_case
            "same-process recreate reopens purged operation store"
            `Quick
            test_same_process_recreate_reopens_purged_operation_store
        ; test_case
            "agent delegate submits owner operation without waiting"
            `Quick
            (test_agent_delegate_submits_owner_operation_without_waiting ~with_artifact:false)
        ; test_case "completed delegate returns full owned exact-turn reply" `Quick
            (fun () ->
              test_agent_delegate_submits_owner_operation_without_waiting ~completed_reply:true ();
              test_agent_delegate_submits_owner_operation_without_waiting ~completed_reply:true ~media_only:true ();
              test_agent_delegate_submits_owner_operation_without_waiting ~completed_reply:true ~with_reply_pool:true ();
              test_agent_delegate_submits_owner_operation_without_waiting ~completed_reply:true ~media_only:true ~with_reply_pool:true ())
        ; test_case "peer artifacts reach the recipient Owner queue" `Quick
            (test_agent_delegate_submits_owner_operation_without_waiting ~with_artifact:true)
        ; test_case "delegate refusal names only the caller's own operation" `Quick
            test_delegate_refusal_names_only_the_callers_own_operation
        ; test_case
            "connector submit is owner-idempotent"
            `Quick
            test_connector_submit_uses_owner_operation_idempotency
        ; test_case
            "HTTP Gate dispatch accepts external speaker"
            `Quick
            test_gate_dispatch_accepts_external_speaker_as_durable_operation
        ; test_case "Telegram poll receipt is a durable owner operation" `Quick test_telegram_poll_receipt_is_persisted_owner_operation
        ; test_case "Telegram claim pins Owner across cursor failure" `Quick test_telegram_claim_pins_owner_across_cursor_failure
        ; test_case
            "root inventory isolates invalid owner snapshots"
            `Quick
            test_root_inventory_isolates_invalid_owner_snapshots
        ; test_case
            "root inventory reads an undecodable meta as absent and boot re-materialises it"
            `Quick
            test_root_inventory_reads_undecodable_meta_as_absent_and_boot_rematerializes
        ; test_case
            "projection replacement preserves identity and root isolation"
            `Quick
            test_owner_projection_replacement_and_root_isolation
        ; test_case
            "projection concurrent writers preserve other keys"
            `Quick
            test_owner_projection_concurrent_writers_preserve_other_keys
        ; test_case
            "registry reads owner Atomic projection"
            `Quick
            test_registry_reads_owner_atomic_projection
        ; test_case
            "lifecycle reservation gates owner commands"
            `Quick
            test_lifecycle_reservation_remains_owner_admission_authority
        ; test_case
            "create authorizes before owner installation"
            `Quick
            test_create_waits_for_lifecycle_admission_before_installing_owner
        ] )
    ]
;;
