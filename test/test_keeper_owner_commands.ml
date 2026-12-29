open Alcotest
open Masc
open Test_keeper_owner_fixture

module Reducer = Keeper_owner_reducer

module Chat_operation = Keeper_owner.Chat_operation

let reducer_ok = function
  | Ok transition -> transition.Reducer.state
  | Error error -> fail (Reducer.error_to_string error)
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
    ; docker_limits = Keeper_docker_limits.inherited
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
  let docker_limits =
    match Keeper_docker_limits.memory_of_string "512m" with
    | Ok memory -> { Keeper_docker_limits.inherited with memory = Some memory }
    | Error detail -> fail detail
  in
  let docker =
    { update with sandbox_profile = Keeper_types_profile_sandbox.Docker
    ; microvm_backend = None; microvm_memory = None; microvm_cpus = None
    ; docker_limits; updated_at = "docker-updated" }
  in
  let state = reducer_ok (Reducer.apply_meta state (Update_profile docker)) in
  let selected = Option.get (Reducer.projection state).meta in
  check string "the running owner sees the Docker override" "512m"
    (Keeper_docker_limits.resolve selected.docker_limits).memory_arg;
  let state = reducer_ok (Reducer.apply_meta state (Update_profile update)) in
  let committed = Option.get (Reducer.projection state).meta in
  check bool "switching to a microVM clears the Docker override" true
    (committed.docker_limits = Keeper_docker_limits.inherited);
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
      ignore (owner_ok (Keeper_owner.apply_meta owner (usage_commit initial))))
  in
  let pause () =
    ignore
      (owner_ok
         (Keeper_owner.apply_meta
            owner
            (Pause
               { reason =
                   Keeper_latched_reason.Operator_paused
                     { operator_actor = Keeper_latched_reason.Keeper_down }
               ; updated_at = "concurrent-pause"
               })))
  in
  Eio.Fiber.all (pause :: commands);
  let projection = owner_ok (Keeper_owner.exact_projection owner) in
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
    { Keeper_meta_commit.replace =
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
         (Keeper_owner.apply_meta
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
    Keeper_owner.mailbox_capacity
    (Keeper_owner.For_testing.mailbox_depth owner);
  check int "no blocked command was dropped" 0 (Atomic.get completed);
  Eio.Promise.resolve resolve_release_replace ();
  Eio.Promise.await all_completed;
  check int "all producers completed after capacity released" 130 (Atomic.get completed);
  check int "mailbox drained" 0 (Keeper_owner.For_testing.mailbox_depth owner)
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
           (Keeper_owner.apply_meta owner (assign_task "committed")))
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
    (holds_fixture_task (Option.get (Keeper_owner.projection owner).meta))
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
     Keeper_owner.apply_meta
       owner
       (assign_task "must-not-publish")
   with
   | Error (Keeper_owner_error.Store_unavailable "disk unavailable") -> ()
   | Error error -> fail ("wrong store error: " ^ Keeper_owner_error.error_to_string error)
   | Ok _ -> fail "store failure was reported as success");
  check bool
    "failed persistence leaves projection unchanged"
    false
    (holds_fixture_task (Option.get (Keeper_owner.projection owner).meta));
  (match
     Keeper_owner.apply_meta
       owner
       (assign_task "must-remain-fenced")
   with
   | Error (Keeper_owner_error.Store_fenced "disk unavailable") -> ()
   | Error error -> fail ("wrong fenced store error: " ^ Keeper_owner_error.error_to_string error)
   | Ok _ -> fail "store-fenced owner accepted another mutation");
  (* The metadata persistence fault is its own slot now (#36203). A drain wake
     touches only the operation store, which is healthy here, so it returns Ok;
     the metadata fault does not clear on operation-store activity, proven by
     the next meta commit still being refused. *)
  (match Keeper_owner.wake_operation_drain owner with
   | Ok () -> ()
   | Error error ->
     fail ("operation drain was blocked by a metadata persistence fault: " ^ Keeper_owner_error.error_to_string error));
  (match
     Keeper_owner.apply_meta
       owner
       (assign_task "still-fenced-after-drain")
   with
   | Error (Keeper_owner_error.Store_fenced "disk unavailable") -> ()
   | Error error -> fail ("metadata fault was not preserved: " ^ Keeper_owner_error.error_to_string error)
   | Ok _ -> fail "operation drain cleared the metadata persistence fault");
  match Keeper_owner.exact_projection owner with
  | Ok projection ->
    check bool
      "store fence keeps exact projection readable"
      false
      (holds_fixture_task (Option.get projection.meta))
  | Error error -> fail ("store fence blocked exact projection: " ^ Keeper_owner_error.error_to_string error)
;;

(* The reader treats a file it cannot decode as no meta, so such a meta is
   refused before the store is asked. Nothing was written, so nothing is fenced:
   the next command commits. *)
let test_meta_that_would_not_read_back_fails_only_its_command () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let written = ref [] in
  let store =
    { Keeper_meta_commit.replace = (fun meta -> written := meta :: !written; Ok ())
    ; remove = (fun _ -> Ok ())
    }
  in
  let meta = make_meta "refused-write" in
  let owner =
    owner_ok (start_owner ~sw ~store ~keeper_name:meta.name ~initial_meta:(Some meta))
  in
  (* The usage of a turn is checked before the meta is built; this time is not. *)
  let not_a_number =
    usage_commit
      ~proactive_observation:
        (Reducer.Changed { meta.runtime.proactive_rt with last_ts = Float.nan })
      meta
  in
  (match Keeper_owner.apply_meta owner not_a_number with
   | Error (Keeper_owner_error.Reducer_rejected (Reducer.Meta_would_not_read_back detail)) ->
     check bool "the refusal names the value" true
       (Astring.String.is_infix ~affix:"last_proactive_ts must be finite" detail)
   | Error error -> fail ("wrong refusal: " ^ Keeper_owner_error.error_to_string error)
   | Ok _ -> fail "a timestamp that is no number was accepted");
  check int "the store was not asked" 0 (List.length !written);
  ignore
    (owner_ok
       (Keeper_owner.apply_meta
          owner
          (Pause
             { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }
             ; updated_at = "after-refusal"
             })));
  check (list bool) "the next command is written" [ true ]
    (List.map (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused) !written)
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
  let store = { Keeper_meta_commit.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
  let empty =
    owner_ok (start_owner ~sw ~store ~keeper_name:"empty" ~initial_meta:None)
  in
  (match Keeper_owner.apply_meta empty (Create (make_meta "other")) with
   | Error (Keeper_owner_error.Reducer_rejected (Reducer.Keeper_identity_mismatch _)) -> ()
  | Error error -> fail ("wrong identity error: " ^ Keeper_owner_error.error_to_string error)
  | Ok _ -> fail "owner accepted metadata for another Keeper");
  ignore (owner_ok (Keeper_owner.apply_meta empty (Create (make_meta "empty"))));
  let stale_digest =
    Keeper_meta_json.Snapshot_digest.of_meta (Option.get (Keeper_owner.projection empty).meta)
  in
  ignore
    (owner_ok
       (Keeper_owner.apply_meta
          empty
          (assign_task "changed-before-delete")));
  (match Keeper_owner.apply_meta empty (Delete_if_snapshot stale_digest) with
   | Error (Keeper_owner_error.Reducer_rejected Reducer.Snapshot_changed) -> ()
   | Error error -> fail ("wrong stale delete error: " ^ Keeper_owner_error.error_to_string error)
   | Ok _ -> fail "stale snapshot authority deleted newer metadata");
  let expected_digest =
    Keeper_meta_json.Snapshot_digest.of_meta (Option.get (Keeper_owner.projection empty).meta)
  in
  ignore (owner_ok (Keeper_owner.apply_meta empty (Delete_if_snapshot expected_digest)));
  check bool "delete clears metadata" true (Option.is_none (Keeper_owner.projection empty).meta)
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
       (fun { Keeper_memory_health_input.keepers_dir; keeper_id; impact } ->
          told := ((keepers_dir, keeper_id), impact = Inventory) :: !told));
  let take () =
    let seen = List.rev !told in
    told := [];
    seen
  in
  let told_as = check (list (pair (pair string string) bool)) in
  let path = Filename.concat base_path "operations.sqlite3" in
  let owner =
    owner_ok
      (Keeper_owner.start ~base_path ~sw
         ~store:{ Keeper_meta_commit.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_store_path:path ~session_root:(Filename.concat base_path "traces")
         ~now:(fun () -> 42.0) ~operation_runner:None
         ~keeper_name:"heard" ~initial_meta:None)
  in
  let current () = Option.get (Keeper_owner.projection owner).meta in
  ignore (owner_ok (Keeper_owner.apply_meta owner (Create (make_meta "heard"))));
  told_as "a created meta adds a Keeper" [ (runtime_keepers_dir, "heard"), true ] (take ());
  ignore (owner_ok (Keeper_owner.apply_meta owner (assign_task "same-trace")));
  ignore (owner_ok (Keeper_owner.apply_meta owner (usage_commit (current ()))));
  told_as "changes that keep the trace say nothing" [] (take ());
  let next_trace_id =
    match Keeper_id.Trace_id.of_string "trace-heard-next" with
    | Ok trace_id -> trace_id
    | Error detail -> fail detail
  in
  ignore (owner_ok (Keeper_owner.apply_meta owner (usage_commit ~next_trace_id (current ()))));
  told_as "a new trace changes only health" [ (runtime_keepers_dir, "heard"), false ] (take ());
  ignore
    (owner_ok
       (Keeper_owner.apply_meta owner
          (Delete_if_snapshot (Keeper_meta_json.Snapshot_digest.of_meta (current ())))));
  told_as "a removed meta drops a Keeper" [ (runtime_keepers_dir, "heard"), true ] (take ())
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
      Keeper_owner.For_testing.enqueue_unless_closed mailbox "handed over" ~closed)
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
      Keeper_owner.For_testing.enqueue_unless_closed mailbox "never taken" ~closed)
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
      Keeper_owner.apply_meta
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
    Keeper_owner.mailbox_capacity
    (Keeper_owner.For_testing.mailbox_depth owner);
  Eio.Promise.resolve resolve_close_owner_scope ();
  for _ = 1 to 130 do
    match Eio.Stream.take results with
    | Error Keeper_owner_error.Owner_closed -> ()
    | Error error -> fail ("wrong shutdown error: " ^ Keeper_owner_error.error_to_string error)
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
  ignore (owner_ok (Keeper_owner.begin_stopping owner));
  (match
     Keeper_owner.apply_meta
       owner
       (assign_task "rejected")
   with
   | Error (Keeper_owner_error.Reducer_rejected Reducer.Owner_stopping) -> ()
   | Error error -> fail ("wrong stopping error: " ^ Keeper_owner_error.error_to_string error)
   | Ok _ -> fail "stopping owner accepted metadata mutation");
  match
    Keeper_owner.submit_operation
      owner
      ~operation_id:(operation_id "kmsg-stopping")
      ~source:operation_source
      ~input:(operation_input "rejected")
  with
  | Error Keeper_owner_error.Owner_stopping -> ()
  | Error error -> fail ("wrong operation stopping error: " ^ Keeper_owner_error.error_to_string error)
  | Ok _ -> fail "stopping owner accepted a chat operation"
;;

(* Who stops the running turn. *)
type stopped_by =
  | The_server
  | A_person

(* Both stops cancel the turn and wait for what it holds. A person's stop ends
   the request. The server's ends the run, so the request keeps its input for
   the next start, and nobody is told that it failed. *)
let test_a_stop_cancels_and_joins_the_active_child stopped_by () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let child_started, resolve_child_started = Eio.Promise.create () in
  let child_released, resolve_child_released = Eio.Promise.create () in
  let never, _resolve_never = Eio.Promise.create () in
  let settled = ref None in
  let original_turn = Ids.Turn_ref.make ~trace_id:"stopping-active-original" ~absolute_turn:1 in
  let named_when_stopped = ref None in
  let record_settled ~keeper_name ~claimed_operation_id ~operations:_ ~execution =
    settled := Some (keeper_name, claimed_operation_id, execution)
  in
  let operation_executor ~sw:child_sw ~keeper_name:_ ~claim =
    match claim () with
    | Error error -> fail (Keeper_owner_error.error_to_string error)
    | Ok None -> fail "active-child test did not claim its operation"
    | Ok (Some _) ->
      Eio.Switch.on_release child_sw (fun () ->
        Eio.Promise.resolve resolve_child_released ());
      (* The server runs the turn in a fiber it forks here, and that fiber
         stores the turn's tool rows when the stop reaches it. *)
      Eio.Fiber.fork ~sw:child_sw (fun () ->
        Keeper_turn_preview_owner.note_turn_ref original_turn;
        try Eio.Promise.await never with
        | Eio.Cancel.Cancelled _ as exn ->
          named_when_stopped := Keeper_turn_preview_owner.current_turn_ref ();
          raise exn);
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
       (Keeper_owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "cancel me")));
  Eio.Promise.await child_started;
  (match stopped_by with
   | The_server -> ignore (owner_ok (Keeper_owner.begin_stopping owner))
   | A_person ->
     (match fst (owner_ok (Keeper_owner.interrupt_turn owner (Keeper_turn_slot.Direct_operation operation_id))) with
      | Keeper_turn_slot.Interrupt_result Keeper_turn_slot.Operation_interrupt_signalled ->
        ignore (await_terminal owner operation_id 1_000)
      | Keeper_turn_slot.Interrupt_result
          ( Keeper_turn_slot.Operation_not_current _
          | Keeper_turn_slot.Operation_settling
          | Keeper_turn_slot.Operation_maintenance_running
          | Keeper_turn_slot.Operation_slot_held_by_autonomous_turn
          | Keeper_turn_slot.Operation_interrupt_failed _ )
      | Keeper_turn_slot.Pending_admission_paused -> fail "the person's stop did not reach the turn"));
  Eio.Promise.await child_released;
  check (option string) "the stopped turn can still name itself on its rows"
    (Some (Ids.Turn_ref.to_string original_turn))
    (Option.map Ids.Turn_ref.to_string !named_when_stopped);
  let operation = Option.get (owner_ok (Keeper_owner.exact_operation owner operation_id)) in
  match stopped_by, operation.state, !settled with
  | The_server, Chat_operation.Running _, None ->
    check bool "the request keeps its input for the next start" true (Option.is_some operation.input)
  | ( A_person
    , Chat_operation.Failed { failure; _ }
    , Some (settled_keeper, Some claimed_id, Keeper_operation_runner.Operation_failed reported) ) ->
    check (option string) "cancelled operation retains the original producer turn"
      (Some (Ids.Turn_ref.to_string original_turn)) failure.outcome_ref;
    check string "settle hook keeper" "stopping-active-child" settled_keeper;
    check
      string
      "settle hook operation id"
      (Chat_operation.Operation_id.to_string operation_id)
      (Chat_operation.Operation_id.to_string claimed_id);
    List.iter (fun (who, kind) ->
        check string who
          (Chat_operation.failure_kind_to_string Chat_operation.Turn_cancelled)
          (Chat_operation.failure_kind_to_string kind))
      [ "the request ends as the person's cancel", failure.kind
      ; "settle hook failure kind", reported.kind
      ]
  | (The_server | A_person), state, settled ->
    fail
      (Printf.sprintf
         "the stop left the request %s and %s the settle hook"
         (Chat_operation.state_to_string state)
         (if Option.is_some settled then "called" else "did not call"))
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
    | Error error -> fail (Keeper_owner_error.error_to_string error)
    | Ok None -> fail "answered-child test did not claim its operation"
    | Ok (Some _) ->
      Eio.Promise.resolve resolve_child_started ();
      (match Eio.Fiber.await_cancel () with
       | exception Eio.Cancel.Cancelled _ -> Keeper_operation_runner.Operation_succeeded { outcome_ref }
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
       (Keeper_owner.submit_operation owner ~operation_id ~source:operation_source
          ~input:(operation_input "answer me")));
  Eio.Promise.await child_started;
  ignore (owner_ok (Keeper_owner.begin_stopping owner));
  let operation = Option.get (owner_ok (Keeper_owner.exact_operation owner operation_id)) in
  (match operation.state with
   | Chat_operation.Succeeded { outcome_ref = recorded; _ } ->
     check string "the operation keeps the answered turn" outcome_ref recorded
   | state -> fail ("an answered operation was recorded as " ^ Chat_operation.state_to_string state));
  match !settled with
  | Some (Keeper_operation_runner.Operation_succeeded _) -> ()
  | Some (Keeper_operation_runner.Operation_failed _ | Keeper_operation_runner.Operation_handed_over _
         | Keeper_operation_runner.Operation_deferred) ->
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
      Keeper_owner.run_autonomous_turn owner (fun () ->
        Eio.Promise.resolve resolve_child_started ();
        Eio.Promise.await never)
    in
    Eio.Stream.add caller_result result);
  Eio.Promise.await child_started;
  ignore (owner_ok (Keeper_owner.begin_stopping owner));
  (match Eio.Stream.take caller_result with
   | Error Keeper_owner_error.Owner_stopping -> ()
   | Error error -> fail ("wrong stopped-child error: " ^ Keeper_owner_error.error_to_string error)
   | Ok (`Ran _) -> fail "stopped autonomous child reported success"
   | Ok `Interrupted -> fail "stopping was reported as an operator interrupt"
   | Ok (`Busy _) -> fail "admitted autonomous child became busy");
  check bool
    "stopping clears autonomous projection"
    true
    (Option.is_none (Keeper_owner.turn_in_flight owner))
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
      (Keeper_owner.submit_operation
         owner
         ~operation_id
         ~source:operation_source
         ~input:(operation_input "first"))
  in
  check bool "first submission is new" false accepted.existing;
  check int "acceptance includes exact queued count" 1 accepted.queued_count;
  let queued_projection = Keeper_owner.operation_projection owner in
  check int "queued projection publishes after commit" 1 queued_projection.queued_count;
  check bool "queued input is ready" true queued_projection.has_claimable_queued;
  check bool
    "queued projection has no running operation"
    true
    (Option.is_none queued_projection.running_operation_id);
  let exact = Option.get (owner_ok (Keeper_owner.exact_operation owner operation_id)) in
  (match exact.state with
   | Chat_operation.Queued -> ()
   | state -> fail ("wrong accepted state: " ^ Chat_operation.state_to_string state));
  let running = Option.get (owner_ok (Keeper_owner.claim_next_operation owner)) in
  (match running.state with
   | Chat_operation.Running _ -> ()
   | state -> fail ("wrong claimed state: " ^ Chat_operation.state_to_string state));
  check bool
    "only one operation can be running"
    true
    (Option.is_none (owner_ok (Keeper_owner.claim_next_operation owner)));
  let running_projection = Keeper_owner.operation_projection owner in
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
      (Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"turn:42")
  in
  (match succeeded.state with
   | Chat_operation.Succeeded { outcome_ref; _ } ->
     check string "outcome reference retained" "turn:42" outcome_ref
   | state -> fail ("wrong terminal state: " ^ Chat_operation.state_to_string state));
  check bool "terminal input is scrubbed" true (Option.is_none succeeded.input);
  let terminal_projection = Keeper_owner.operation_projection owner in
  check int "terminal projection is durable" 1 terminal_projection.terminal_count;
  check bool
    "terminal projection clears running identity"
    true
    (Option.is_none terminal_projection.running_operation_id);
  let replay =
    owner_ok
      (Keeper_owner.submit_operation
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
  Keeper_owner.start ~sw ~base_path ~store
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
  let accepting = { Keeper_meta_commit.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
  let meta = make_meta "turn-announce" in
  let owner = start_owner_in ~sw ~base_path ~store:accepting meta in
  let before = Keeper_owner.chat_control_token owner in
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
        tokens_when_heard := Keeper_owner.chat_control_token owner :: !tokens_when_heard
      | (Some _ | None), (Some _ | None) -> ())
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
    ignore (owner_ok (Keeper_owner.apply_meta owner (operator_pause "turn-pause")));
    (match !tokens_when_heard with
     | [ heard ] ->
       check bool "the announcement follows the new token" true
         (not (String.equal heard before) && String.equal heard (Keeper_owner.chat_control_token owner))
     | heard -> failf "a pause announced %d turn changes" (List.length heard));
    ignore (owner_ok (Keeper_owner.apply_meta owner (operator_pause "turn-pause-again")));
    check int "a write that keeps the pause keeps the token and announces nothing" 1
      (List.length !tokens_when_heard)))
;;

let test_metadata_writes_announce_the_keeper_row () =
  let base_path = Masc_test_deps.setup_test_workspace () in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) (fun () ->
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let accepting = { Keeper_meta_commit.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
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
          (Keeper_owner.projection owner).meta
        :: !paused_when_heard
  in
  hearing_row_changes ~base_path ~on_heard (fun heard ->
    ignore (owner_ok (Keeper_owner.apply_meta owner (operator_pause "row-pause")));
    check (list string) "a committed write announces its Keeper" [ initial.name ] !heard;
    ignore (owner_ok (Keeper_owner.apply_meta owner (Reducer.Resume { updated_at = "row-resume" })));
    check (list string) "each committed write announces" [ initial.name; initial.name ] !heard;
    check (list (option bool)) "each announcement follows the Owner's projection"
      [ Some true; Some false ] (List.rev !paused_when_heard);
    owner_ok (Keeper_owner.begin_stopping owner);
    check int "a transition that persists nothing announces nothing" 2 (List.length !heard);
    heard := [];
    let digest = Keeper_meta_json.Snapshot_digest.of_meta removed in
    ignore (owner_ok (Keeper_owner.apply_meta removing (Reducer.Delete_if_snapshot digest)));
    check (list string) "a removal announces its Keeper" [ removed.name ] !heard;
    heard := [];
    (match Keeper_owner.apply_meta fenced (operator_pause "row-fenced") with
     | Error (Keeper_owner_error.Store_unavailable _) -> ()
     | _ -> fail "a refused write was accepted");
    check (list string) "the failure that fences the store announces, since the file may have changed"
      [ failing.name ] !heard;
    (match Keeper_owner.apply_meta fenced (operator_pause "row-fenced-again") with
     | Error (Keeper_owner_error.Store_fenced _) -> ()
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
  let store : Keeper_meta_commit.store =
    { replace = (fun _ -> raise raised); remove = (fun _ -> fail "unexpected remove") } in
  hearing_row_changes ~base_path (fun heard ->
    (match Keeper_owner.For_testing.commit_metadata_transition ~base_path ~keeper_name:initial.name
       store pause with
     | _ -> fail "the write exception did not propagate"
     | exception exn when exn == raised -> ());
    check (list string) "a write that raised announces its Keeper" [ initial.name ] !heard;
    let scope_cancel = Failure "owner scope cancelled during persistence" in
    (match Eio.Cancel.sub (fun context ->
       let store : Keeper_meta_commit.store =
         { replace = (fun _ -> Eio.Cancel.cancel context scope_cancel; raise raised)
         ; remove = (fun _ -> fail "unexpected remove") } in
       Keeper_owner.For_testing.commit_metadata_transition ~base_path ~keeper_name:initial.name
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
    let accepting = { Keeper_meta_commit.replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) } in
    let meta = make_meta "roster-announce" in
    let owner =
      owner_ok (start_owner ~sw ~store:accepting ~keeper_name:meta.name ~initial_meta:None) in
    ignore (owner_ok (Keeper_owner.apply_meta owner (Reducer.Create meta)));
    check int "creating the meta announces the roster" 1 !heard;
    ignore (owner_ok (Keeper_owner.apply_meta owner (operator_pause "roster-pause")));
    check int "changing the meta does not" 1 !heard;
    let stored = match (Keeper_owner.projection owner).meta with
      | Some stored -> stored | None -> fail "the created meta is gone" in
    let digest = Keeper_meta_json.Snapshot_digest.of_meta stored in
    ignore (owner_ok (Keeper_owner.apply_meta owner (Reducer.Delete_if_snapshot digest)));
    check int "removing the meta announces the roster" 2 !heard;
    let state = match Reducer.create ~keeper_name:meta.name None with
      | Ok state -> state | Error error -> fail (Reducer.error_to_string error) in
    let create = match Reducer.apply_meta state (Reducer.Create meta) with
      | Ok transition -> transition | Error error -> fail (Reducer.error_to_string error) in
    let raised = Failure "create outcome unknown" in
    let store : Keeper_meta_commit.store =
      { replace = (fun _ -> raise raised); remove = (fun _ -> fail "unexpected remove") } in
    (match Keeper_owner.For_testing.commit_metadata_transition
       ~base_path:(Filename.get_temp_dir_name ()) ~keeper_name:meta.name store create with
     | _ -> fail "the create exception did not propagate"
     | exception exn when exn == raised -> ());
    check int "a create that raised announces the roster, since the file may exist" 3 !heard;
    let refused = make_meta "roster-announce-fenced" in
    let fenced = owner_ok (start_owner ~sw
      ~store:{ replace = (fun _ -> Error "unconfirmed"); remove = (fun _ -> Ok ()) }
      ~keeper_name:refused.name ~initial_meta:None) in
    (match Keeper_owner.apply_meta fenced (Reducer.Create refused) with
     | Error (Keeper_owner_error.Store_unavailable _) -> ()
     | _ -> fail "a refused create was accepted");
    check int "the failure that fences a create announces the roster" 4 !heard)
;;

let suites =
  [ ( "reducer"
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
  ; ( "commands and metadata"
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
            "a meta that would not read back fails only its command"
            `Quick
            test_meta_that_would_not_read_back_fails_only_its_command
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
            "stopping cancels and joins active child, and leaves its request"
            `Quick
            (test_a_stop_cancels_and_joins_the_active_child The_server)
      ; test_case
            "a person's stop cancels and joins active child, and ends its request"
            `Quick
            (test_a_stop_cancels_and_joins_the_active_child A_person)
      ; test_case
            "stopping keeps a result the runner returned"
            `Quick
            test_stopping_keeps_a_result_the_runner_returned
      ; test_case
            "stopping cancels and joins autonomous child"
            `Quick
            test_stopping_cancels_and_joins_autonomous_child
      ; test_case
            "operation lifecycle is durable and projected"
            `Quick
            test_operation_lifecycle_is_durable_and_projected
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
      ] )
  ]
