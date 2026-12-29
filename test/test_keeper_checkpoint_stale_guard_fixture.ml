open Alcotest
open Masc

(* What the operator's window currently says. The store takes the window as an
   argument -- it is reachable from a raw Domain, where reading a setting
   raises -- so every caller names it. These cases are not about the window and
   pass what production passes. *)
let history_retained () =
  File_setting.(read checkpoint_history_retained)

let () =
  Server_startup_state.mark_state_ready ()

let temp_dir () =
  let root = Filename.temp_file "test_ckpt_stale_guard_" "" in
  Unix.unlink root;
  Unix.mkdir root 0o755;
  let session_dir = Filename.concat root "session" in
  Unix.mkdir session_dir 0o755;
  session_dir

let ensure_fs env = Fs_compat.set_fs (Eio.Stdenv.fs env)

let cleanup_dir dir =
  try Fs_compat.remove_tree (Filename.dirname dir) with _ -> ()

let make_checkpoint ~session_id ~turn_count ~marker =
  let messages = [
    Agent_core.Types.{ origin = Llm_provider.Types.Conversation;  role = User; content = [Text "hello"]; name = None;
                      tool_call_id = None; metadata = [] };
    Agent_core.Types.{ origin = Llm_provider.Types.Conversation;  role = Assistant; content = [Text marker]; name = None;
                      tool_call_id = None; metadata = [] };
  ] in
  Agent_core.Checkpoint.{ provider_binding = None;
    version = checkpoint_version;
    session_id;
    agent_name = "test-agent";
    model = "test-model";
    system_prompt = None;
    messages;
    usage = Agent_core.Types.empty_usage;
    turn_count;
    created_at = 1000.0;
    tools = [];
    tool_choice = None;
    disable_parallel_tool_use = false;
    temperature = None;
    top_p = None;
    top_k = None;
    min_p = None;
    reasoning_effort = None;
    enable_thinking = None;
    preserve_thinking = None;
    response_format = Agent_core.Types.Off;
    cache_system_prompt = false;

    context = Agent_core.Context.create_sync ();
    pending_input = None;
    working_context = None;
  }

let content_digest =
  testable (fun ppf digest -> Format.pp_print_string ppf (Agent_core_sha256.to_hex digest))
    Agent_core_sha256.equal

(* A reference names the head's content digest. *)
let content_digest_of_head bytes =
  match Agent_core.Checkpoint_objects.head_of_string bytes with
  | Ok head -> Agent_core.Checkpoint_objects.head_content_digest head
  | Error error -> fail (Agent_core.Checkpoint_objects.load_error_to_string error)

(* What the head and its objects hold, read back through the store. *)
let stored_value ~session_dir ~session_id =
  match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id with
  | Ok checkpoint -> checkpoint
  | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)

(* The value the head at [path] and its objects hold, decoded here without
   the store. *)
let decode_head_files ~session_dir path =
  match Agent_core.Checkpoint_objects.head_of_string (Fs_compat.load_file path) with
  | Error error -> fail (Agent_core.Checkpoint_objects.load_error_to_string error)
  | Ok head ->
    (match
       Agent_core.Checkpoint_objects.load
         (Agent_core.Checkpoint_objects.create_memo ())
         ~read_object:(Masc.Keeper_checkpoint_object_store.read ~session_dir)
         head
     with
     | Ok checkpoint -> checkpoint
     | Error error -> fail (Agent_core.Checkpoint_objects.load_error_to_string error))

let save_ok ~session_dir ckpt label =
  match Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
    ~history_retained:(history_retained ()) ~session_dir ckpt with
  | Ok _ -> ()
  | Error e -> fail (label ^ " unexpectedly failed: " ^ e)

(* Three writers reach this store. Only one ran the structural check first --
   the mid-run sink and finalize assemble a checkpoint directly and called the
   store straight -- so a history with an orphan tool result was admitted by
   the two hottest paths and reloaded later (#25561). The check now lives at
   the boundary all three pass through. *)
let checkpoint_with_orphan_tool_result ~session_id =
  let messages =
    [ Agent_core.Types.
        { origin = Llm_provider.Types.Conversation;  role = User
        ; content = [ Text "hello" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      (* A result for a tool call that was never requested. *)
    ; Agent_core.Types.
        { origin = Llm_provider.Types.Conversation;  role = Tool
        ; content = [ ToolResult { tool_use_id = "tu-never-requested"; content = "x"; outcome = Tool_succeeded; json = None; content_blocks = None } ]
        ; name = None
        ; tool_call_id = Some "tu-never-requested"
        ; metadata = []
        }
    ]
  in
  { (make_checkpoint ~session_id ~turn_count:1 ~marker:"orphan") with
    Agent_core.Checkpoint.messages
  }
;;

(* A version bump leaves the old canonical on disk: the load refuses it and the
   keeper starts fresh, and nothing deletes the file. The save has to replace
   it, or every turn after the bump fails the same way and the keeper cannot
   checkpoint again until someone removes it by hand. A canonical from a
   *later* version is the opposite case and still refuses. *)
let with_canonical_at_version ~session_dir ~session_id ~version =
  let canonical_path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id
  in
  let json =
    make_checkpoint ~session_id ~turn_count:9 ~marker:"before-the-bump"
    |> Agent_core.Checkpoint.to_json
  in
  let rewritten =
    match json with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
             if String.equal key "version" then key, `Int version else key, value)
           fields)
    | other -> other
  in
  Fs_compat.save_file canonical_path (Yojson.Safe.to_string rewritten);
  canonical_path

(* The canonical's checkpoint beside the reference that names it, from one
   read. *)
let load_with_ref ~session_dir ~session_id =
  Keeper_checkpoint_store.load_agent_core_exact_snapshot ~session_dir ~session_id
  |> Result.map (fun snapshot ->
    ( Keeper_checkpoint_store.exact_snapshot_checkpoint snapshot
    , Keeper_checkpoint_store.exact_snapshot_reference snapshot ))
;;
