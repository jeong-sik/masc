open Alcotest
open Masc
open Test_keeper_checkpoint_stale_guard_fixture

(* Pool jobs whose name ends with [suffix], over every lane: [Pool_wait]
   records a job when a worker takes it, so work run in place is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
       match member lane json with
       | `Null -> acc
       | lane_json ->
         List.fold_left
           (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
           acc
           (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]
;;

(* A refused transcript ends the save before anything is encoded, so the one
   pool job such a save runs is the validation itself. *)
let test_transcript_is_validated_on_the_pool () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let suffix = "offload_checkpoint_save_cpu" in
  let jobs_before = pool_jobs_named suffix in
  (match
     Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
       ~history_retained:(history_retained ())
       ~session_dir
       (checkpoint_with_orphan_tool_result ~session_id:"structural-guard-pool")
   with
   | Ok _ -> fail "a structurally invalid checkpoint was saved"
   | Error _ -> ());
  check int "the refusal came from one pool job" 1 (pool_jobs_named suffix - jobs_before)
;;

let test_valid_save_runs_a_single_pool_job () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "single-pool-job-save" in
  let keeper_name = "single-pool-job-keeper" in
  let cpu_suffix = "offload_checkpoint_save_cpu" in
  let head_encode_suffix = "save_encoded_durable_atomic_from_with" in
  let history_list_suffix = "list_agent_core_history_files" in
  let save ~turn_count ~created_at ~marker =
    let ckpt =
      { (make_checkpoint ~session_id:sid ~turn_count ~marker) with created_at }
    in
    match
      Keeper_checkpoint_store.save_agent_core_for_keeper
        ~keeper_name
        ~session_dir
        ~history_retained:2
        ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ckpt
    with
    | Ok (Keeper_checkpoint_store.Saved _) -> ()
    | Ok (Keeper_checkpoint_store.Stale_noop _) -> fail "unexpected stale noop"
    | Error detail -> fail ("save failed: " ^ detail)
  in
  (* Warm the canonical summary first, then measure a steady-state save. *)
  save ~turn_count:1 ~created_at:1000.0 ~marker:"seed";
  let cpu_before = pool_jobs_named cpu_suffix in
  let head_encode_before = pool_jobs_named head_encode_suffix in
  let history_list_before = pool_jobs_named history_list_suffix in
  save ~turn_count:2 ~created_at:1001.0 ~marker:"second";
  check int "validate and plan_save share one CPU pool job"
    1 (pool_jobs_named cpu_suffix - cpu_before);
  check int "pre-encoded head bytes submit no extra CPU pool job"
    0 (pool_jobs_named head_encode_suffix - head_encode_before);
  check int "history archive and prune submit no Domain_pool IO job"
    0 (pool_jobs_named history_list_suffix - history_list_before)
;;

(* A head this process only parsed is checked object by object before the save
   that follows it. The check is a pool job of its own, and a head this process
   wrote needs none. *)
let test_an_unseen_head_is_checked_on_the_pool () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let session_id = "unseen-head-save" in
  let save ~turn_count ~marker =
    save_ok ~session_dir (make_checkpoint ~session_id ~turn_count ~marker) marker
  in
  let suffix = "absent_objects" in
  save ~turn_count:1 ~marker:"seed";
  let before = pool_jobs_named suffix in
  save ~turn_count:2 ~marker:"written here";
  check int "a head this process wrote is not checked" 0 (pool_jobs_named suffix - before);
  (* The same head in other bytes: the summary no longer names the file. *)
  let canonical_path = Filename.concat session_dir (session_id ^ ".json") in
  Fs_compat.load_file canonical_path
  |> Yojson.Safe.from_string
  |> Yojson.Safe.pretty_to_string
  |> Fs_compat.save_file canonical_path;
  save ~turn_count:3 ~marker:"parsed here";
  check int "a head this process only parsed is checked in one pool job"
    1 (pool_jobs_named suffix - before)
;;

let test_structurally_invalid_checkpoint_is_refused_at_the_store () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "structural-guard" in
  match
    Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      ~history_retained:(history_retained ())
      ~session_dir
      (checkpoint_with_orphan_tool_result ~session_id:sid)
  with
  | Ok _ -> fail "a checkpoint with an orphan tool result must not be saved"
  | Error message ->
    check
      bool
      "the refusal names the structural contract"
      true
      (let needle = "structurally invalid" in
       let n = String.length needle in
       let rec at i =
         i + n <= String.length message
         && (String.equal (String.sub message i n) needle || at (i + 1))
       in
       at 0);
    (* Nothing was written: a refused checkpoint must not leave a partial file
       the next load would read. *)
    let path =
      Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid
    in
    check bool "no checkpoint file was created" false (Sys.file_exists path)
;;

(* #31677: a provider-authored tool_use input with a duplicate object key
   survives parsing (Yojson keeps both entries) and then refuses canonical
   encoding at the sink. Before the recovery copy, that refusal repeated at
   the same stage of every later turn — one degenerate generation bricked
   the keeper until restart. *)
let checkpoint_with_unencodable_tool_use ~session_id =
  let messages =
    [ Agent_core.Types.
        { origin = Llm_provider.Types.Conversation;  role = User
        ; content = [ Text "run it" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
    ; Agent_core.Types.
        { origin = Llm_provider.Types.Conversation;  role = Assistant
        ; content =
            [ ToolUse
                { id = "call-1"
                ; name = "Execute"
                ; input = `Assoc [ ("cmd", `String "a"); ("cmd", `String "b") ]
                }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
    ]
  in
  { (make_checkpoint ~session_id ~turn_count:1 ~marker:"poisoned") with
    Agent_core.Checkpoint.messages
  }
;;

let test_unencodable_payload_is_recovered_at_the_sink () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "sink-recovery" in
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid in
  match
    Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      ~history_retained:(history_retained ())
      ~session_dir
      (checkpoint_with_unencodable_tool_use ~session_id:sid)
  with
  | Error message -> fail ("the sink should have stored the recovery copy: " ^ message)
  | Ok (Keeper_checkpoint_store.Stale_noop _) -> fail "a first save cannot be stale"
  | Ok (Keeper_checkpoint_store.Saved { checkpoint = stored; _ }) ->
    check bool "the recovery copy was written" true (Sys.file_exists path);
    let loaded = stored_value ~session_dir ~session_id:sid in
    check string "the outcome names the checkpoint the files hold"
      (Agent_core.Checkpoint.to_string loaded) (Agent_core.Checkpoint.to_string stored);
    (* The call itself survives; only the unencodable args became empty. *)
    match loaded.Agent_core.Checkpoint.messages with
    | _ :: { Agent_core.Types.content = [ ToolUse { id; input; _ } ]; _ } :: _ ->
      check string "the tool call id survives" "call-1" id;
      check bool "the duplicate-key input became an empty object" true
        (input = `Assoc [])
    | messages -> failf "expected the poisoned assistant message, got %d" (List.length messages)
;;

(* A save that needed no recovery stores the checkpoint it was given, and the
   outcome hands that same value back. *)
let test_saved_outcome_returns_the_checkpoint_it_stored () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "saved-outcome-checkpoint" in
  let ckpt = make_checkpoint ~session_id:sid ~turn_count:1 ~marker:"plain" in
  match
    Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      ~history_retained:(history_retained ())
      ~session_dir
      ckpt
  with
  | Error message -> fail message
  | Ok (Keeper_checkpoint_store.Stale_noop _) -> fail "a first save cannot be stale"
  | Ok (Keeper_checkpoint_store.Saved { checkpoint = stored; _ }) ->
    check bool "the outcome returns the checkpoint it was given" true (stored == ckpt);
    check string "and the files hold it"
      (Agent_core.Checkpoint.to_string (stored_value ~session_dir ~session_id:sid))
      (Agent_core.Checkpoint.to_string stored)
;;

(* 한 파일의 저장은 저장소가 그 파일에 둔 encoding memo 하나를 같이 쓴다. 저장마다
   같은 레코드 뒤에 메시지가 붙고, 마지막 저장은 복구가 필요한 payload 를 붙인다. 매번
   canonical 파일은 memo 없이 인코딩한 바이트와 같아야 한다. *)
let test_stage_saves_sharing_one_memo_write_canonical_bytes () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "stage-saves-memo" in
  let append (cp : Agent_core.Checkpoint.t) ~turn_count messages =
    { cp with Agent_core.Checkpoint.turn_count; messages = cp.messages @ messages }
  in
  let text role body : Agent_core.Types.message =
    { origin = Llm_provider.Types.Conversation;  role; content = [ Agent_core.Types.Text body ]; name = None; tool_call_id = None; metadata = [] }
  in
  let first = make_checkpoint ~session_id:sid ~turn_count:1 ~marker:"stage one" in
  let second = append first ~turn_count:2 [ text Agent_core.Types.User "stage two" ] in
  let third = append second ~turn_count:3 [ text Agent_core.Types.Assistant "stage three" ] in
  let poisoned =
    append
      third
      ~turn_count:4
      (checkpoint_with_unencodable_tool_use ~session_id:sid).Agent_core.Checkpoint.messages
  in
  let save label (cp : Agent_core.Checkpoint.t) expected =
    match
      Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ~history_retained:(history_retained ())
        ~session_dir
        cp
    with
    | Error message -> fail (label ^ ": " ^ message)
    | Ok _ ->
      check string label (Agent_core.Checkpoint.to_string expected)
        (Agent_core.Checkpoint.to_string (stored_value ~session_dir ~session_id:sid))
  in
  save "first stage" first first;
  save "second stage" second second;
  save "third stage" third third;
  match Agent_core.Checkpoint.drop_unencodable_json poisoned with
  | None -> fail "the poisoned checkpoint has a droppable payload"
  | Some recovered -> save "a save that needs the recovery copy" poisoned recovered
;;

(* A save hashes the candidate bytes and its source check hashes the file on
   disk. Both hashes run in the pool job that encodes or decodes the same
   bytes. This drives the store from a fiber through a real one-domain pool,
   so the pooled path is the one under test, and expects every reference to be
   the SHA-256 of the file on disk at that moment. The seed file is rewritten
   pretty-printed first, so a reference taken over re-encoded bytes instead of
   the bytes on disk would not match. *)
let test_pooled_saves_and_loads_derive_the_digest_of_the_file () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  Eio_guard.enable ();
  Fun.protect ~finally:Eio_guard.disable @@ fun () ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let session_id = "sess-pooled-digest" in
  let digest_on_disk () =
    Filename.concat session_dir (session_id ^ ".json")
    |> Fs_compat.load_file
    |> content_digest_of_head
  in
  save_ok ~session_dir
    (make_checkpoint ~session_id ~turn_count:3 ~marker:"seed")
    "pooled seed save";
  let canonical_path = Filename.concat session_dir (session_id ^ ".json") in
  Fs_compat.load_file canonical_path
  |> Yojson.Safe.from_string
  |> Yojson.Safe.pretty_to_string
  |> Fs_compat.save_file canonical_path;
  let source =
    match
      Keeper_checkpoint_store.load_agent_core_exact_snapshot ~session_dir ~session_id
    with
    | Ok snapshot -> Keeper_checkpoint_store.exact_snapshot_reference snapshot
    | Error _ -> fail "pooled exact snapshot load failed"
  in
  check content_digest "a pooled load derives the content digest of the head" (digest_on_disk ())
    source.Keeper_checkpoint_ref.sha256;
  (match
     Keeper_checkpoint_store.save_agent_core_if_source ~boundary:Agent_core.Checkpoint_objects.Turn_continues ~session_dir
       ~expected_source_ref:source
       (make_checkpoint ~session_id ~turn_count:4 ~marker:"next")
   with
   | Keeper_checkpoint_store.Installed installed ->
     check content_digest "the installed ref is the content digest of the head written"
       (digest_on_disk ()) installed.installed_ref.sha256
   | Keeper_checkpoint_store.Not_installed _ -> fail "pooled source-checked save was refused");
  match
    Keeper_checkpoint_store.save_agent_core_if_source ~boundary:Agent_core.Checkpoint_objects.Turn_continues ~session_dir
      ~expected_source_ref:source
      (make_checkpoint ~session_id ~turn_count:5 ~marker:"late")
  with
  | Keeper_checkpoint_store.Not_installed
      { cause = Keeper_checkpoint_store.Source_changed moved; _ } ->
    check content_digest "the refusal names the digest now on disk" (digest_on_disk ())
      moved.sha256
  | Keeper_checkpoint_store.Not_installed _ | Keeper_checkpoint_store.Installed _ ->
    fail "a save against a moved source was not refused as changed"

let suites =
  [ ( "encoding and validation"
    , [ test_case "pooled saves and loads derive the content digest of the head" `Quick
            test_pooled_saves_and_loads_derive_the_digest_of_the_file
      ; test_case "structurally invalid checkpoint is refused at the store" `Quick
            test_structurally_invalid_checkpoint_is_refused_at_the_store
      ; test_case "the transcript is validated on the pool" `Quick
            test_transcript_is_validated_on_the_pool
      ; test_case "a valid steady-state save uses one pool job" `Quick
            test_valid_save_runs_a_single_pool_job
      ; test_case "an unseen head is checked on the pool" `Quick
            test_an_unseen_head_is_checked_on_the_pool
      ; test_case "stage saves sharing the store's encoding memo write canonical bytes" `Quick
            test_stage_saves_sharing_one_memo_write_canonical_bytes
      ; test_case "an unencodable payload is recovered at the sink" `Quick
            test_unencodable_payload_is_recovered_at_the_sink
      ; test_case "a saved outcome returns the checkpoint it stored" `Quick
            test_saved_outcome_returns_the_checkpoint_it_stored
      ] )
  ]
