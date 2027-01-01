(** Which stored tool results the sweep deletes, and which ones stay. *)

module B = Tool_blob_store
module O = Tool_output
module S = Tool_blob_sweep
module Lane_addon_store = Masc.Lane_addon_store

let scope = Server_tool_blob_scope.scope

let with_temp_dir f =
  let dir = Filename.temp_file "masc_blob_sweep_test" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  let cleanup () =
    try Fs_compat.remove_tree dir with _ -> ()
  in
  let r = try Ok (f dir) with e -> Error e in
  cleanup ();
  match r with Ok v -> v | Error e -> raise e

let put store bytes =
  let (O.Stored reference) = B.put store ~bytes ~mime:"text/plain" in
  reference

let hex (reference : O.artifact_ref) = Agent_core_sha256.to_hex reference.sha256

let blob_path store reference =
  Filename.concat
    (Filename.concat (B.root_dir store) (String.sub (hex reference) 0 2))
    (hex reference)

let set_mtime store reference at = Unix.utimes (blob_path store reference) at at

(* One durable consumer: a Keeper session history line per reference. *)
let reference_in_history ~base_path references =
  let history =
    Filename.concat
      (Common.masc_dir_from_base_path ~base_path)
      "keepers/keeper-a/sessions/history.jsonl"
  in
  Fs_compat.mkdir_p (Filename.dirname history);
  Fs_compat.save_file
    history
    (String.concat
       ""
       (List.map
          (fun reference ->
             Yojson.Safe.to_string
               (`Assoc
                 [ "consumer", `String "Tool_bridge"
                 ; "output_ref", `String (O.encode_for_agent_core (O.Stored reference))
                 ])
             ^ "\n")
          references))

let unused_seconds = Masc_time_constants.day
let scan ~base_path = S.scan ~unused_seconds ~base_path ~scope

let delete_all unused =
  Seq.fold_left
    (fun total part -> S.add_deletion total (part ()))
    S.nothing_deleted
    (S.delete unused)

let scanned ~base_path =
  match scan ~base_path with
  | Ok scanned -> scanned
  | Error error -> Alcotest.failf "scan failed: %s" (S.error_to_string error)

let scan_ok ~base_path = fst (scanned ~base_path)

let sweep_ok ~base_path =
  let report, unused = scanned ~base_path in
  report, delete_all unused

let on_disk store reference = Sys.file_exists (blob_path store reference)

let names_no_stored_blob = function
  | Tool_blob_maintenance.Names_no_stored_blob _ -> true
  | Tool_blob_maintenance.Pinned_legacy_blob_ref _
  | Tool_blob_maintenance.Unpinnable_malformed_blob_ref _ -> false

let fetch_exists store (reference : O.artifact_ref) =
  match B.fetch store ~sha256:reference.sha256 with
  | Ok value -> Option.is_some value
  | Error error -> Alcotest.failf "fetch failed: %s" (B.fetch_error_to_string error)

(* The sweep keeps a result for the window and for the day by which its file's
   mtime may be older than its last use. *)
let kept_seconds = unused_seconds +. B.use_resolution_seconds
let long_ago () = Unix.gettimeofday () -. kept_seconds -. Masc_time_constants.day

let test_a_scan_counts_and_is_due_again_a_day_later () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let live = put store "a result history names" in
      let stale = put store "a result nothing names" in
      reference_in_history ~base_path [ live ];
      set_mtime store stale (long_ago ());
      (match S.schedule ~base_path ~now:(Unix.gettimeofday ()) with
       | Ok S.Due -> ()
       | Ok (S.Next_at _) -> Alcotest.fail "no scan has opened, so a scan is due"
       | Error error -> Alcotest.fail (S.error_to_string error));
      let report = scan_ok ~base_path in
      Alcotest.(check int) "one live digest" 1 report.live_digests;
      Alcotest.(check int) "two blobs" 2 report.blobs;
      Alcotest.(check int) "one unreferenced" 1 report.unreferenced;
      Alcotest.(check int) "it is unused" 1 report.unused;
      Alcotest.(check int) "its bytes" stale.bytes report.unused_bytes;
      Alcotest.(check bool) "the scan leaves it" true (on_disk store stale);
      let opened = report.scan_started_at in
      (match S.schedule ~base_path ~now:(opened +. 1.0) with
       | Ok (S.Next_at at) ->
         Alcotest.(check (float 0.001)) "next scan a day after this one opened"
           (opened +. Masc_time_constants.day) at
       | Ok S.Due -> Alcotest.fail "a scan opened a second ago"
       | Error error -> Alcotest.fail (S.error_to_string error));
      match S.schedule ~base_path ~now:(opened +. Masc_time_constants.day) with
      | Ok S.Due -> ()
      | Ok (S.Next_at _) -> Alcotest.fail "a day has passed since the scan opened"
      | Error error -> Alcotest.fail (S.error_to_string error))

let test_a_result_goes_when_no_record_names_it_and_nothing_used_it () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let result bytes = put store bytes in
      let named = result "old, named by history" in
      let gone = result "old, named by nothing" in
      let almost = result "an hour short of the time" in
      let read_again = result "old, read again" in
      let put_again = result "old, put again" in
      let published_again = result "old, published again" in
      reference_in_history ~base_path [ named ];
      List.iter
        (fun reference -> set_mtime store reference (long_ago ()))
        [ named; gone; read_again; put_again; published_again ];
      set_mtime store almost (Unix.gettimeofday () -. kept_seconds +. 3600.0);
      Alcotest.(check bool) "read" true (fetch_exists store read_again);
      ignore (put store "old, put again" : O.artifact_ref);
      ignore
        (B.put_durable_reuse store ~bytes:"old, published again" ~mime:"text/plain"
         : O.artifact_ref);
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "one deleted" 1 deletion.deleted;
      Alcotest.(check int) "its bytes" gone.bytes deletion.deleted_bytes;
      Alcotest.(check (list bool)) "only the unused one is gone"
        [ true; false; true; true; true; true ]
        (List.map (on_disk store)
           [ named; gone; almost; read_again; put_again; published_again ]);
      ignore (put store "old, named by nothing" : O.artifact_ref);
      Alcotest.(check bool) "a put brings a deleted result back" true (fetch_exists store gone))

let test_a_use_after_the_scan_keeps_the_result () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let gone = put store "left alone" in
      let read_since = put store "read after the scan" in
      let put_since = put store "put after the scan" in
      let all = [ gone; read_since; put_since ] in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) all;
      let report, unused = scanned ~base_path in
      Alcotest.(check int) "all three were unused" 3 report.unused;
      Alcotest.(check bool) "read" true (fetch_exists store read_since);
      ignore (put store "put after the scan" : O.artifact_ref);
      let deletion = delete_all unused in
      Alcotest.(check int) "one deleted" 1 deletion.deleted;
      Alcotest.(check int) "two kept" 2 deletion.kept;
      Alcotest.(check (list bool)) "the used ones stay readable" [ false; true; true ]
        (List.map (fetch_exists store) all))

(* However the two interleave, a put that returned leaves its file. *)
let test_a_put_beside_the_deletion_never_loses_its_file () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let reference = put store "put and deleted at once" in
      for _round = 1 to 200 do
        if not (on_disk store reference)
        then ignore (put store "put and deleted at once" : O.artifact_ref);
        set_mtime store reference (long_ago ());
        let writer =
          Domain.spawn (fun () ->
            ignore (put store "put and deleted at once" : O.artifact_ref))
        in
        let outcome =
          B.delete_unused store ~sha256:reference.sha256
            ~unused_since:(Unix.gettimeofday () -. kept_seconds)
        in
        Domain.join writer;
        (match outcome with
         | Ok (B.Deleted _ | B.Kept) -> ()
         | Error { B.reason; _ } -> Alcotest.failf "delete failed: %s" reason);
        Alcotest.(check bool) "the file is there" true (on_disk store reference)
      done)

(* More than one part of the deletion, and more than the 8,192 addresses a
   process once remembered. *)
let test_every_unused_result_of_a_busy_day_goes () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let count = 8_500 in
      let old = long_ago () in
      for n = 1 to count do
        let bytes = Printf.sprintf "result %d" n in
        let name = Agent_core_sha256.hex bytes in
        let shard = Filename.concat (B.root_dir store) (String.sub name 0 2) in
        Fs_compat.mkdir_p shard;
        let path = Filename.concat shard name in
        Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel bytes);
        Unix.utimes path old old
      done;
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "all of them" count deletion.deleted;
      Alcotest.(check int) "none is left" 0 (scan_ok ~base_path).blobs)

(* A process can end between setting a file aside and deleting it. *)
let test_a_file_left_aside_comes_back () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let named = put store "set aside, then named" in
      let written_again = put store "set aside, then written again" in
      let unused = put store "set aside, still unused" in
      let aside reference = blob_path store reference ^ ".deleting" in
      let all = [ named; written_again; unused ] in
      List.iter
        (fun reference ->
           set_mtime store reference (long_ago ());
           Unix.rename (blob_path store reference) (aside reference))
        all;
      ignore (put store "set aside, then written again" : O.artifact_ref);
      reference_in_history ~base_path [ named ];
      let report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "each counts once" 3 report.blobs;
      Alcotest.(check int) "the unused one is deleted" 1 deletion.deleted;
      Alcotest.(check (list bool)) "the others are back" [ true; true; false ]
        (List.map (on_disk store) all);
      Alcotest.(check (list bool)) "nothing is left aside" [ false; false; false ]
        (List.map (fun reference -> Sys.file_exists (aside reference)) all))

let put_manifest store ~naming =
  B.put_durable store
    ~mime:O.artifact_manifest_mime
    ~bytes:
      (O.artifact_manifest_to_json
         ~content:"a result with one artifact"
         ~structured_content:
           (`Assoc [ "output_artifact", O.normalized_artifact_ref_to_json naming ])
       |> Yojson.Safe.to_string)

(* The process ended while it deleted a manifest, and a record names that
   manifest since. *)
let test_a_manifest_left_aside_still_keeps_what_it_names () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let output = put store "output of the manifest left aside" in
      let manifest = put_manifest store ~naming:output in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) [ output; manifest ];
      let path = blob_path store manifest in
      Unix.rename path (path ^ ".deleting");
      reference_in_history ~base_path [ manifest ];
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "nothing is deleted" 0 deletion.deleted;
      Alcotest.(check (list bool)) "the manifest and its output are there" [ true; true ]
        (List.map (on_disk store) [ manifest; output ]))

(* An old conversation still shows the address, and someone copies it into a
   new record. *)
let test_naming_a_deleted_manifest_does_not_stop_the_deletion () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let output = put store "output of the deleted manifest" in
      let manifest = put_manifest store ~naming:output in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) [ output; manifest ];
      let _report, first = sweep_ok ~base_path in
      Alcotest.(check int) "the manifest and its output are deleted" 2 first.deleted;
      reference_in_history ~base_path [ manifest ];
      let stale = put store "a result nothing names" in
      set_mtime store stale (long_ago ());
      let _report, second = sweep_ok ~base_path in
      Alcotest.(check int) "the next one is deleted" 1 second.deleted;
      Alcotest.(check bool) "and gone" false (on_disk store stale))

(* An entry the scope does not name may hold references the scan never
   reads, so the scan names it and nothing is deleted. *)
let test_an_unclassified_entry_stops_the_deletion () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let stale = put store "output older than an unclassified entry" in
      set_mtime store stale (long_ago ());
      let unlisted = "a-store-the-scope-does-not-name" in
      let directory = Filename.concat (Common.masc_dir_from_base_path ~base_path) unlisted in
      Unix.mkdir directory 0o755;
      let report, deletion = sweep_ok ~base_path in
      Alcotest.(check (list string)) "the entry is named" [ unlisted ] report.unclassified;
      Alcotest.(check int) "the stale result is unused" 1 report.unused;
      Alcotest.(check int) "nothing deleted" 0 deletion.deleted;
      Alcotest.(check bool) "it stays" true (on_disk store stale);
      Unix.rmdir directory;
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "deleted once the entry is gone" 1 deletion.deleted)

let test_a_file_that_cannot_be_deleted_does_not_stop_the_rest () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let shard reference = Filename.dirname (blob_path store reference) in
      let first = put store "unused result A" in
      let rec in_another_shard n =
        let candidate = put store (Printf.sprintf "unused result B-%d" n) in
        if String.equal (shard candidate) (shard first)
        then (
          Sys.remove (blob_path store candidate);
          in_another_shard (n + 1))
        else candidate
      in
      let blocked = in_another_shard 0 in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) [ first; blocked ];
      if Unix.geteuid () <> 0
      then (
        Unix.chmod (shard blocked) 0o500;
        let _report, deletion =
          Fun.protect
            ~finally:(fun () -> Unix.chmod (shard blocked) 0o700)
            (fun () -> sweep_ok ~base_path)
        in
        Alcotest.(check int) "one deleted" 1 deletion.deleted;
        Alcotest.(check int) "one failed" 1 deletion.failures;
        (match deletion.first_failure with
         | Some { B.sha256; _ } ->
           Alcotest.(check bool) "the failure names it" true
             (Agent_core_sha256.equal sha256 blocked.sha256)
         | None -> Alcotest.fail "the failure is not reported");
        Alcotest.(check (list bool)) "it stays" [ false; true ]
          (List.map (on_disk store) [ first; blocked ])))

(* A finished MCP request stores the tool's answer. The result it names stays,
   and the folder does not keep an unrelated old result from being deletable. *)
let test_finished_mcp_request_keeps_only_what_it_names () =
  with_temp_dir (fun base_path ->
      let module T = Masc.Mcp_task_store in
      let store = B.create ~base_path in
      let named = put store "output a finished request names" in
      let stale = put store "output no record names" in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) [ named; stale ];
      let ok = function
        | Ok value -> value
        | Error error -> Alcotest.fail (T.error_to_string error)
      in
      Eio_main.run (fun _env ->
        Eio.Switch.run (fun sw ->
          let owner = { T.workspace = base_path; agent_name = "sweep-test" } in
          let record =
            ok (T.create ~sw ~base_path ~owner ~tool_name:"masc_status"
                  ~now:"2026-12-30T00:00:00Z")
          in
          let answer = `Assoc [ "text", `String (O.encode_for_agent_core (O.Stored named)) ] in
          ignore
            (ok (T.transition ~base_path ~task_id:record.T.task_id
                   ~now:"2026-12-30T00:00:01Z" (T.Completed answer)))));
      let report, deletion = sweep_ok ~base_path in
      Alcotest.(check (list string)) "the folder of the requests is classified" []
        report.unclassified;
      Alcotest.(check int) "one result is deleted" 1 deletion.deleted;
      Alcotest.(check (list bool)) "the unnamed one" [ true; false ]
        (List.map (on_disk store) [ named; stale ]))

(* People and models write addresses out by hand. 2026-12-31: chat lines with a
   shortened address, and evidence that quotes the form as an example. Each
   starts like a marker and is none. *)
let test_text_that_is_no_whole_marker_keeps_the_digests_it_holds () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let output = put store "output of a manifest a chat line names" in
      let manifest = put_manifest store ~naming:output in
      let stale = put store "output no record names" in
      List.iter
        (fun reference -> set_mtime store reference (long_ago ()))
        [ output; manifest; stale ];
      let write relative contents =
        let path = Filename.concat (Common.masc_dir_from_base_path ~base_path) relative in
        Fs_compat.mkdir_p (Filename.dirname path);
        Fs_compat.save_file path contents
      in
      let shortened = Printf.sprintf "%s%s] has the numbers" O.marker_prefix (hex manifest) in
      write "keeper_chat/keeper-a.jsonl"
        (Yojson.Safe.to_string (`Assoc [ "content", `String shortened ]) ^ "\n");
      write "lane-addons/evidence/packet.json"
        ("How to name a stored result:\n" ^ O.marker_prefix
         ^ "<64 hex digits> bytes=48213 mime=application/pdf preview=\"\"]\n");
      let report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "one result is deleted" 1 deletion.deleted;
      Alcotest.(check (list bool)) "the manifest and its output stay" [ true; true; false ]
        (List.map (on_disk store) [ manifest; output; stale ]);
      Alcotest.(check (list string)) "the kept digest is reported" [ hex manifest ]
        (List.filter_map
           (function
             | Tool_blob_maintenance.Pinned_legacy_blob_ref { pinned_sha256; _ } ->
               Option.map Agent_core_sha256.to_hex pinned_sha256
             | Tool_blob_maintenance.Names_no_stored_blob _ -> None
             | Tool_blob_maintenance.Unpinnable_malformed_blob_ref { detail; _ } ->
               Alcotest.failf "blocked by %s" detail)
           report.malformed_warnings);
      Alcotest.(check int) "so is the example of the form" 1
        (List.length (List.filter names_no_stored_blob report.malformed_warnings)))

module Inbox = Masc.Keeper_discord_passive_inbox

let inbox_keeper = "keeper-a"

(* Admitted through the inbox itself, so the row is the one its owner writes. *)
let admit_to_inbox ~base_path content =
  let guild_id = Some "100" in
  let channel_id = "300000000000000001" in
  match
    Inbox.retain_reaction ~base_path ~keeper_name:inbox_keeper
      ~current_owner:(fun () -> true)
      ~conversation_id:(Masc.Keeper_discord_conversation.id ~guild_id ~channel_id)
      ~message_id:"101"
      ~surface:
        (Masc.Surface_ref.Discord
           { guild_id; channel_id; channel_name = None; parent_channel_id = None
           ; thread_id = None })
      ~user_id:"900000000000000007" ~display_name:None ~emoji:"👍" ~content
  with
  | Ok Inbox.Retained -> ()
  | Ok Inbox.Already_pending -> Alcotest.fail "a new message was already pending"
  | Error detail -> Alcotest.failf "the inbox refused a message: %s" detail

(* 2026-12-31: the scan read the whole chat folder as JSON lines. The Discord
   inbox is a SQLite file in it, so no result was deleted while it existed. *)
let test_waiting_discord_message_keeps_what_it_names () =
  with_temp_dir (fun base_path ->
      Unix.chmod base_path 0o700;
      let store = B.create ~base_path in
      let named = put store "output a waiting Discord message names" in
      let stale = put store "output no record names" in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) [ named; stale ];
      admit_to_inbox ~base_path (O.encode_for_agent_core (O.Stored named));
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "one result is deleted" 1 deletion.deleted;
      Alcotest.(check (list bool)) "the unnamed one" [ true; false ]
        (List.map (on_disk store) [ named; stale ]);
      (match
         Inbox.purge ~base_path ~keeper_name:inbox_keeper
           ~remove_transcript:(fun () -> Ok ())
       with
       | Ok () -> ()
       | Error detail -> Alcotest.failf "purge failed: %s" detail);
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "it goes once the message is gone" 1 deletion.deleted;
      Alcotest.(check bool) "and is off the disk" false (on_disk store named))

(* What the scan cannot read may name a result, so it ends without a list of
   unused ones. *)
let test_unreadable_discord_inbox_stops_the_deletion () =
  with_temp_dir (fun base_path ->
      Unix.chmod base_path 0o700;
      let store = B.create ~base_path in
      let stale = put store "output older than an unreadable inbox" in
      set_mtime store stale (long_ago ());
      let database = Inbox.For_testing.path ~base_path in
      let journal = Filename.concat (Filename.dirname database) Inbox.journal_name in
      let refused label =
        (match scan ~base_path with
         | Error (S.Scan_failed _) -> ()
         | Error error -> Alcotest.failf "%s: %s" label (S.error_to_string error)
         | Ok _ -> Alcotest.failf "%s: the scan finished" label);
        Alcotest.(check bool) (label ^ ": the result stays") true (on_disk store stale)
      in
      Fs_compat.mkdir_p (Filename.dirname database);
      Fs_compat.save_file database "these bytes are no SQLite database";
      refused "a damaged inbox";
      Sys.remove database;
      Fs_compat.save_file journal "";
      refused "a journal without its database";
      admit_to_inbox ~base_path "a message that names no result";
      Fs_compat.save_file journal "";
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "deleted once the inbox can be read" 1 deletion.deleted)

(* A private JSONL store keeps a sibling lock that holds one ready marker
   byte. The gate journals are such stores, inside a store the scan reads. *)
let test_private_jsonl_lock_does_not_end_the_scan () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let kept = put store "output a gate journal row names" in
      let journal =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          "gate/late-approval.log.jsonl"
      in
      Fs_compat.mkdir_p (Filename.dirname journal);
      let row =
        Yojson.Safe.to_string
          (`Assoc [ "output_ref", `String (O.encode_for_agent_core (O.Stored kept)) ])
        ^ "\n"
      in
      (match Fs_compat.append_private_jsonl_durable_stable_result journal row with
       | Ok _ -> ()
       | Error error ->
         Alcotest.failf "append failed: %s"
           (Fs_compat.private_jsonl_transaction_error_to_string error));
      Alcotest.(check bool) "the journal has its lock" true
        (Sys.file_exists (Fs_compat.private_jsonl_lock_path journal));
      let first = scan_ok ~base_path in
      Alcotest.(check int) "the named blob is live" 0 first.unreferenced)

(* 2026-11-06: twelve Finder files sat inside keepers/, traces/ and
   skill-composition-evidence-v1/. The scope excluded one only as a direct
   entry, so the scan read the ones below a store as records. *)
let test_finder_file_below_a_store_does_not_end_the_scan () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let kept = put store "output a gate journal row names" in
      let gate = Filename.concat (Common.masc_dir_from_base_path ~base_path) "gate" in
      let journal = Filename.concat gate "late-approval.log.jsonl" in
      Fs_compat.mkdir_p gate;
      let row =
        Yojson.Safe.to_string
          (`Assoc [ "output_ref", `String (O.encode_for_agent_core (O.Stored kept)) ])
        ^ "\n"
      in
      (match Fs_compat.append_private_jsonl_durable_stable_result journal row with
       | Ok _ -> ()
       | Error error ->
         Alcotest.failf "append failed: %s"
           (Fs_compat.private_jsonl_transaction_error_to_string error));
      Out_channel.with_open_bin
        (Filename.concat gate Tool_blob_maintenance.finder_metadata_name)
        (fun channel -> Out_channel.output_string channel "\000\000\000\001Bud1");
      let first = scan_ok ~base_path in
      Alcotest.(check int) "the named blob is live" 0 first.unreferenced)

let test_keeper_receipts_leave_history_readable () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let in_history = put store "a history entry" in
      let in_other_file = put store "a same-named file under a session" in
      let elsewhere = put store "outside the queue receipt grammar" in
      let unused = put store "no durable reference" in
      reference_in_history ~base_path [in_history];
      let keeper = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) "keeper-a" in
      let save relative bytes =
        let path = Filename.concat keeper relative in
        Fs_compat.mkdir_p (Filename.dirname path);
        Fs_compat.save_file path bytes;
        path
      in
      let key = Agent_core_sha256.hex "operation" in
      let receipt prefix = prefix ^ "-" ^ key ^ ".sha256" in
      let signature = hex unused ^ "\n" in
      List.iter (fun prefix -> ignore (save (receipt prefix) signature))
        ["board-admission"; "fork-admission"; "task-verdict"; "task-verdict-return"];
      let login = save "github-cli/hosts.yml" "github.com:\n  user: fixture\n" in
      ignore (save "github-cli/config.yml" "version: 1\n");
      ignore (save "github-cli/gitconfig" "[credential]\n");
      let marker reference = O.encode_for_agent_core (O.Stored reference) in
      ignore (save ("sessions/" ^ receipt "board-admission") (marker in_other_file));
      ignore (save "board-admission-extra.sha256" (marker elsewhere));
      let report = scan_ok ~base_path in
      Alcotest.(check int) "history and ordinary files still hold their blobs" 3 report.live_digests;
      Alcotest.(check int) "a receipt digest does not point to a stored body" 1 report.unreferenced;
      Alcotest.(check bool) "observation keeps even that body" true (fetch_exists store unused);
      let malformed = save (receipt "board-admission") (signature ^ marker unused) in
      (match scan ~base_path with
       | Error (S.Scan_failed (Tool_blob_maintenance.Durable_source_parse_failed {path; _})) ->
         Alcotest.(check string) "the extra bytes block the scan" malformed path
       | _ -> Alcotest.fail "a bad receipt was not identified");
      Sys.remove malformed;
      Sys.remove login;
      Unix.symlink "config.yml" login;
      match scan ~base_path with
      | Error (S.Scan_failed (Tool_blob_maintenance.Durable_source_stat_failed {path; _})) ->
        Alcotest.(check string) "a symlink under a known name still blocks the scan" login path
      | _ -> Alcotest.fail "a symlink was treated as a regular login file")

let test_legacy_muse_home_beside_receipts () =
  with_temp_dir (fun base_path ->
      let module Outbox = Masc.Keeper_client_tool_outbox in
      let require = function Ok value -> value | Error detail -> Alcotest.fail detail in
      let keeper_name = "keeper-a" in
      let state = require (Keeper_official_client_paths.state_dir ~base_path ~keeper_name) in
      let store = B.create ~base_path in
      let marker bytes = O.encode_for_agent_core (O.Stored (put store bytes)) in
      let retain call_id =
        require (Outbox.retain ~base_path ~keeper_name
          ~origin:(Keeper_continuation_channel.unrouted "test receipt")
          { thread_id = "thread"; turn_id = "turn"; call_id; tool_name = "fixture"
          ; arguments = Outbox.Known `Null; response = `String (marker call_id) })
      in
      retain "consumed";
      require (Outbox.acknowledge
        (require (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only)));
      retain "pending";
      let save relative bytes =
        let path = Filename.concat state relative in
        Fs_compat.mkdir_p (Filename.dirname path);
        Fs_compat.save_file path bytes
      in
      save "muse-storage/data/muse/local-tracing/bootstrap/cli.log"
        "2026-01-01T00:00:00Z INFO client started\n";
      save "muse-storage/data/muse/session-index.db" "SQLite format 3\000";
      save "sessions/muse-storage/record" (marker "same name deeper");
      save "muse-storage-copy/record" (marker "same prefix");
      let report = scan_ok ~base_path in
      Alcotest.(check int) "pending, consumed and both lookalikes" 4 report.live_digests;
      Alcotest.(check int) "no result left unreferenced" 0 report.unreferenced;
      let home = Filename.concat state "muse-storage" in
      Fs_compat.remove_tree home;
      save "muse-storage" "not a directory";
      (match scan ~base_path with
       | Error (S.Scan_failed (Tool_blob_maintenance.Durable_source_parse_failed { path; _ })) ->
         Alcotest.(check string) "a same-named file is still a source" home path
       | _ -> Alcotest.fail "accepted an invalid record");
      Sys.remove home;
      Unix.symlink "sessions" home;
      match scan ~base_path with
      | Error (S.Scan_failed (Tool_blob_maintenance.Durable_source_stat_failed { path; _ })) ->
        Alcotest.(check string) "a link cannot claim a private directory" home path
      | _ -> Alcotest.fail "accepted a link in place of the client directory")

(* Write through the product's tool and journal paths. The tool's result
   exists in no chat history or tool-call ledger. *)
let write_journal ~sw ~env ~runtime directory marker =
  let module Core = Agent_core in
  let dir = Eio.Path.(Eio.Stdenv.fs env / directory) in
  Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
  let tool =
    Core.Tool.create ~name:"read_result" ~description:"Read a stored result" ~parameters:[]
      (fun _ -> Ok { Core.Types.content = marker; content_blocks = None; _meta = None })
  in
  let response content stop_reason : Core.Types.api_response =
    { id = "inventory-response"; model = "test-model"; content; unreadable_tool_uses = []
    ; stop_reason; usage = None; telemetry = None }
  in
  let responses = ref
      [ response [Llm_provider.Types.ToolUse
                    {id="call-one"; name="read_result"; input=`Assoc []}] Core.Types.StopToolUse
      ; response [Llm_provider.Types.Text "done"] Core.Types.EndTurn ]
  in
  let next () =
    match !responses with
    | item :: rest -> responses := rest; Ok item
    | [] -> Alcotest.fail "unexpected call to fixture provider"
  in
  let transport = Llm_provider.Llm_transport.custom
      { complete_sync = (fun _ -> {Llm_provider.Llm_transport.response=next (); latency_ms=None})
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> next ()) }
  in
  let provider = Llm_provider.Provider_config.make ~kind:OpenAI_compat ~provider_id:"test"
      ~base_url:"http://test.invalid" ~model_id:"test-model" ~request_path:"/v1/chat/completions" ()
  in
  let agent =
    Core.Agent.create ~media_store:(Core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env) ~tools:[tool]
      ~config:{(Core.Types.default_config ~model:"test-model") with name="journal-owner"}
      ~options:{Core.Agent.default_options with transport=Some transport; provider_config=Some provider} ()
  in
  let execution_store = Core.Agent.execution_store ~runtime ~dir () in
  match Core.Agent.run ~sw ~execution_store agent "read the result" with
  | Ok _ -> ()
  | Error error -> Alcotest.fail (Core.Error.to_string error)

let test_journals_hold_results () =
  with_temp_dir (fun base_path ->
      let module Inventory = Agent_core.Execution_journal_inventory in
      let store = B.create ~base_path in
      let root = Common.masc_dir_from_base_path ~base_path in
      let marker bytes = O.encode_for_agent_core (O.Stored (put store bytes)) in
      let keeper = Filename.concat root "keepers/keeper-a/request-executions/call-a/journal" in
      let trace = Filename.concat root "traces/trace-a/native-executions/call-b" in
      let reviewer = Filename.concat root
          "verifier-executions/review/.masc/keepers/reviewer/request-executions/call-c/journal" in
      let unused = put store "not referenced by any event" in
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          let runtime =
            match Agent_core.Agent.create_execution_runtime ~sw
                    ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~domain_count:1 with
            | Ok value -> value
            | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
          in
          List.iter (fun path -> write_journal ~sw ~env ~runtime path (marker path))
            [keeper; trace; reviewer]));
      let ordinary = Filename.concat root "keepers/keeper-a/events.v1.wal" in
      Fs_compat.save_file ordinary (Yojson.Safe.to_string (`String (marker "ordinary history")));
      let report = scan_ok ~base_path in
      Alcotest.(check int) "three actual results and a non-journal with the same name"
        4 report.live_digests;
      Alcotest.(check int) "only the unrelated result is unreferenced" 1 report.unreferenced;
      let authority dir = Filename.concat dir Inventory.authority_name in
      let wal = Filename.concat keeper Inventory.wal_name in
      let missing path =
        let bytes = In_channel.with_open_bin path In_channel.input_all in
        Sys.remove path;
        (match scan ~base_path with
         | Error (S.Scan_failed (Tool_blob_maintenance.Durable_source_read_failed error)) ->
           Alcotest.(check string) "the scan identifies the missing companion" path error.path
         | _ -> Alcotest.fail "an unpaired journal was counted as empty");
        Fs_compat.save_file path bytes;
        Alcotest.(check int) "the restored pair holds its result again"
          4 (scan_ok ~base_path).live_digests
      in
      missing wal;
      missing (authority keeper);
      let original = In_channel.with_open_bin (authority keeper) In_channel.input_all in
      Fs_compat.save_file (authority keeper)
        (In_channel.with_open_bin (authority trace) In_channel.input_all);
      (match scan ~base_path with
       | Error (S.Scan_failed (Tool_blob_maintenance.Durable_source_parse_failed {path; _})) ->
         Alcotest.(check string) "mismatched authority blocks this journal" wal path
       | _ -> Alcotest.fail "accepted another journal's authority");
      Fs_compat.save_file (authority keeper) original;
      Sys.remove (authority trace);
      Unix.symlink (authority keeper) (authority trace);
      (match scan ~base_path with
       | Error (S.Scan_failed _) -> ()
       | _ -> Alcotest.fail "followed a journal authority symlink");
      Alcotest.(check bool) "the failed scan removes nothing" true (fetch_exists store unused))

let test_empty_sqlite_and_lane_addon_stores_leave_sweep_classified () =
  with_temp_dir (fun base_path ->
      Unix.chmod base_path 0o700;
      let masc = Common.masc_dir_from_base_path ~base_path in
      Fs_compat.mkdir_p masc;
      Unix.chmod masc 0o700;
      let store = B.create ~base_path in
      let stale = put store "stale output alongside empty sqlite and lane-addons" in
      set_mtime store stale (long_ago ());
      let empty_db =
        Filename.concat masc "keepers/keeper-empty/chat-operations.sqlite3"
      in
      Fs_compat.mkdir_p (Filename.dirname empty_db);
      Unix.chmod (Filename.concat masc "keepers") 0o700;
      Unix.chmod (Filename.dirname empty_db) 0o700;
      Fs_compat.save_file empty_db "";
      Unix.chmod empty_db 0o600;
      List.iter
        (fun sub ->
           let dir = Filename.concat (Filename.concat masc "lane-addons") sub in
           Fs_compat.mkdir_p dir;
           Unix.chmod dir 0o700)
        [ "evidence"
        ; "sampling-evidence"
        ; "host-results"
        ; "sampling"
        ; "sampling-outcomes"
        ; "exact-requests"
        ; "tool-request-owners"
        ; "tool-request-bodies"
          (* A persistent host process keeps its state here; the sweep must not
             read the directory's first appearance as an unclassified store. *)
        ; Masc.Lane_addon_worker_state.native_state_directory
        ; Masc.Lane_addon_subscription.cursors_directory
        ; Lane_addon_store.preserved_directory
        ];
      let report = scan_ok ~base_path in
      Alcotest.(check (list string)) "all lane-addon subdirectories classified" []
        report.unclassified;
      Alcotest.(check int) "the stale blob is unused" 1 report.unused;
      let wal = empty_db ^ "-wal" in
      Fs_compat.save_file wal "uncheckpointed-or-corrupt-wal";
      Unix.chmod wal 0o600;
      (match scan ~base_path with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "0-byte sqlite with companion WAL must not bypass sqlite inspection"))

(* The folder of the persons of a multi-account installation is classified.
   Its files are not read. Bytes that are no JSON record end no scan, and a
   reference in them keeps no blob live, so the stale blob is unused. A scope that read the folder as records would stop at
   the first line, and one that read it as payloads would keep the blob. *)
let test_person_folder_leaves_sweep_classified () =
  with_temp_dir (fun base_path ->
      Unix.chmod base_path 0o700;
      let masc = Common.masc_dir_from_base_path ~base_path in
      Fs_compat.mkdir_p masc;
      Unix.chmod masc 0o700;
      let store = B.create ~base_path in
      let stale = put store "stale output beside the folder of the persons" in
      set_mtime store stale (long_ago ());
      let person =
        Filename.concat (Filename.concat masc Runtime_account_home_layout.accounts_dir) "person-a"
      in
      let client_file = Filename.concat person "official-clients/claude/state.bin" in
      Fs_compat.mkdir_p (Filename.dirname client_file);
      Fs_compat.save_file client_file
        ("\000not a JSON record\n" ^ O.encode_for_agent_core (O.Stored stale) ^ "\n");
      let report = scan_ok ~base_path in
      Alcotest.(check (list string)) "the folder of the persons is classified" []
        report.unclassified;
      Alcotest.(check int) "the stale blob is unused" 1 report.unused)

let test_review_removal_keeps_sweep_classified () =
  with_temp_dir (fun base_path ->
      let masc_dir = Common.masc_dir_from_base_path ~base_path in
      Fs_compat.mkdir_p masc_dir;
      let root = Lane_addon_store.directory ~masc_dir in
      let addons = Lane_addon_store.create ~root in
      let digest = Agent_core_sha256.hex "already removed review body" in
      (match Lane_addon_store.remove_tool_requests addons ~scope:"review-test"
               [[ "finished-review", digest ]] with
       | Ok { not_removed = []; _ } -> ()
       | Ok { not_removed; _ } -> Alcotest.fail (String.concat "; " not_removed)
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check bool) "the removal directory remains" true
        (Sys.is_directory
           (Filename.concat root Lane_addon_store.tool_request_removals_directory));
      let observed = scan_ok ~base_path in
      Alcotest.(check (list string)) "the removal directory is classified" []
        observed.unclassified)

let test_lane_addon_records_keep_embedded_tool_blobs_live () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let addon_root =
        Lane_addon_store.directory
          ~masc_dir:(Common.masc_dir_from_base_path ~base_path)
      in
      let directories =
        [ "evidence"
        ; "sampling-evidence"
        ; "host-results"
        ; "sampling"
        ; "sampling-outcomes"
        ; Lane_addon_store.exact_requests_directory
        ; Lane_addon_store.tool_request_owners_directory
        ; Lane_addon_store.tool_request_bodies_directory
        ]
      in
      let references =
        List.map
          (fun directory -> put store ("output retained only by " ^ directory))
          directories
      in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) references;
      let first = scan_ok ~base_path in
      Alcotest.(check int) "every blob initially unreferenced"
        (List.length references) first.unreferenced;
      List.iter2
        (fun directory reference ->
           let path = Filename.concat addon_root (directory ^ "/instance/retained.json") in
           Fs_compat.mkdir_p (Filename.dirname path);
           Fs_compat.save_file path
             (Yojson.Safe.to_string
                (`Assoc
                  [ "retained_input",
                    `Assoc
                      [ "output_ref",
                        `String (O.encode_for_agent_core (O.Stored reference))
                      ]
                  ])))
        directories references;
      let second = scan_ok ~base_path in
      Alcotest.(check (list string)) "all record namespaces classified" []
        second.unclassified;
      Alcotest.(check int) "each record namespace owns its embedded blob"
        (List.length references) second.live_digests;
      Alcotest.(check int) "no retained blob is unreferenced" 0 second.unreferenced)

(* A verification request record names the text bodies it stored whole by the
   blob store's own normalized reference, and the record directory is in the
   sweep's scope. A body a record still names is live; a body no record names
   is unused. The item is written
   by the store's serializer, so the pin holds for the shape requests really
   carry. The rest of the record is the producer's text: a string that begins
   like a marker and a reference-shaped object outside the evidence list are
   read as neither. *)
let test_request_records_keep_stored_text_bodies_live () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let masc_dir = Common.masc_dir_from_base_path ~base_path in
      let records =
        Filename.concat masc_dir Workspace_verification_store.verifications_dirname in
      (* Binary evidence bodies live in their own directory and reference no
         blob; the scope has to say so for both directories. *)
      Fs_compat.mkdir_p (Filename.concat masc_dir Workspace_verification_store.evidence_body_directory);
      let kept = put store "a long report kept by its request record" in
      let orphan = put store "a long report whose request record is gone" in
      List.iter (fun reference -> set_mtime store reference (long_ago ())) [ kept; orphan ];
      let first = scan_ok ~base_path in
      Alcotest.(check (list string)) "the record directory is classified" []
        first.unclassified;
      Alcotest.(check int) "no record names a body yet" 0 first.live_digests;
      Alcotest.(check int) "no record names either body" 2 first.unreferenced;
      let item =
        Workspace_verification_store.submitted_evidence_item_to_yojson
          (Workspace_verification_store.Evidence_artifact_body
             { reference = "artifact:report.txt"; blob = kept }) in
      let marker_like = "[masc:blob sha256=abc] text that begins like a marker" in
      let stray =
        `Assoc
          [ "_blob",
            `Assoc
              [ "sha256", `String (hex orphan)
              ; "bytes", `Int orphan.bytes
              ; "mime", `String "text/plain"
              ; "preview", `String ""
              ] ]
      in
      Fs_compat.mkdir_p records;
      Fs_compat.save_file (Filename.concat records "vrf-1.json")
        (Yojson.Safe.to_string
           (`Assoc
             [ "id", `String "vrf-1"
             ; "task_id", `String "task-1"
             ; "worker", `String "keeper"
             ; "created_at", `Float 1.0
             ; "criteria", `List [ `String marker_like ]
             ; "output",
               `Assoc
                 [ "evidence_refs", `List [ `String ("note:" ^ marker_like) ]
                 ; "task_title", `String marker_like
                 ; "submitted_evidence",
                   `List
                     [ `Assoc [ "kind", `String "note"; "content", `String marker_like ]
                     ; `Assoc
                         [ "kind", `String "artifact"
                         ; "reference", `String "artifact:log.txt"
                         ; "content", `String marker_like
                         ; "bytes", `Int (String.length marker_like)
                         ]
                     ; item
                     ]
                 ; "stray", stray
                 ]
             ] ));
      let second = scan_ok ~base_path in
      Alcotest.(check (list string)) "still fully classified" [] second.unclassified;
      Alcotest.(check int) "the record's body is live" 1 second.live_digests;
      Alcotest.(check int) "only the orphan is unreferenced" 1 second.unreferenced;
      Alcotest.(check int) "only the orphan is unused" 1 second.unused)

let test_lane_addon_raw_evidence_keeps_tool_blobs_live () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let addon_root =
        Lane_addon_store.directory
          ~masc_dir:(Common.masc_dir_from_base_path ~base_path)
      in
      let addons = Lane_addon_store.create ~root:addon_root in
      let direct = put store "retained raw evidence output" in
      let recovery = put store "retained sampling recovery output" in
      let structured = put store "retained JSONL evidence output" in
      List.iter (fun reference -> set_mtime store reference (long_ago ()))
        [ direct; recovery; structured ];
      let first = scan_ok ~base_path in
      Alcotest.(check int) "nothing names the raw payload blobs yet" 3 first.unreferenced;
      let retain label = function
        | Ok _ -> ()
        | Error detail -> Alcotest.failf "%s: %s" label detail
      in
      let direct_bytes =
        "raw packet\000\n" ^ O.encode_for_agent_core (O.Stored direct) ^ "\nbody"
      in
      retain "write raw packet" (Lane_addon_store.write_blob addons direct_bytes);
      let recovery_bytes =
        "sampling output\n" ^ O.encode_for_agent_core (O.Stored recovery)
      in
      (* A directory at the canonical immutable address makes the production
         sampling writer retain the same bytes in its recovery namespace. *)
      let recovery_hash = Agent_core_sha256.hex recovery_bytes in
      let blocked_path =
        Filename.concat addon_root
          ("evidence/" ^ String.sub recovery_hash 0 2 ^ "/" ^ recovery_hash ^ ".json")
      in
      Fs_compat.mkdir_p blocked_path;
      retain "write recovery payload"
        (Lane_addon_store.write_sampling_blob addons recovery_bytes);
      retain "write JSONL payload"
        (Lane_addon_store.write_blob addons
           (Yojson.Safe.to_string (O.normalized_artifact_ref_to_json structured)
            ^ "\n{\"other\":true}\n"));
      let second = scan_ok ~base_path in
      Alcotest.(check (list string)) "raw payload stores are classified" []
        second.unclassified;
      Alcotest.(check int) "raw and JSONL payloads retain all blobs" 3 second.live_digests;
      Alcotest.(check int) "no raw payload blob is unreferenced" 0 second.unreferenced;
      retain "write malformed reserved reference"
        (Lane_addon_store.write_blob addons
           ("raw packet\n" ^ O.marker_prefix ^ "sha256=garbage]"));
      let report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "a malformed marker leaves the three live" 3 report.live_digests;
      Alcotest.(check int) "the report counts it" 1
        (List.length (List.filter names_no_stored_blob report.malformed_warnings));
      Alcotest.(check int) "and nothing is deleted" 0 deletion.deleted;
      Alcotest.(check (list bool)) "all three stay" [ true; true; true ]
        (List.map (on_disk store) [ direct; recovery; structured ]))

(* .masc/activity-events holds truncated 200-byte observability previews and its
   _seq counter; classifying it as Truncated_copies lets the sweep examine
   stale blobs without reading truncated previews back as live owners. *)
let test_activity_events_leaves_sweep_classified () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let live = put store "live output owned by keeper history" in
      let stale = put store "stale output mentioned only in truncated activity preview" in
      reference_in_history ~base_path [ live ];
      set_mtime store stale (long_ago ());
      let activity_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) "activity-events" in
      let day_file = Filename.concat activity_dir "2026-11/2026-11-20.jsonl" in
      Fs_compat.mkdir_p (Filename.dirname day_file);
      Fs_compat.save_file (Filename.concat activity_dir "_seq") "1\n";
      Fs_compat.save_file day_file
        (Yojson.Safe.to_string
           (`Assoc
               [ "kind", `String "tool.called"
               ; "payload", `Assoc [ "tool_args_preview", `String (O.encode_for_agent_core (O.Stored stale) ^ "...(truncated)") ]
               ])
         ^ "\n");
      let report = scan_ok ~base_path in
      Alcotest.(check (list string)) "activity-events is classified" []
        report.unclassified;
      Alcotest.(check int) "only the stale blob is unreferenced" 1 report.unreferenced;
      Alcotest.(check int) "and it is unused" 1 report.unused)

(* .masc/official-clients holds operator and Keeper vendor CLI homes, including
   caches, arbitrary state files, and symlinks; classifying it as
   Vendor_client_home keeps sweep unblocked without reading vendor files. *)
let test_official_clients_leaves_sweep_classified () =
  with_temp_dir (fun base_path ->
      let masc = Common.masc_dir_from_base_path ~base_path in
      Fs_compat.mkdir_p masc;
      let store = B.create ~base_path in
      let stale = put store "stale output beside official-clients home" in
      set_mtime store stale (long_ago ());
      let clients_root = Filename.concat masc Runtime_account_home_layout.clients_dir in
      let codex_state = Filename.concat clients_root "codex/acct-1/state.bin" in
      let codex_link = Filename.concat clients_root "codex-workspaces/abc/link" in
      Fs_compat.mkdir_p (Filename.dirname codex_state);
      Fs_compat.mkdir_p (Filename.dirname codex_link);
      Fs_compat.save_file codex_state
        ("\000not a JSON record\n" ^ O.encode_for_agent_core (O.Stored stale) ^ "\n");
      Unix.symlink base_path codex_link;
      let report = scan_ok ~base_path in
      Alcotest.(check (list string)) "official-clients is classified" []
        report.unclassified;
      Alcotest.(check int) "the stale blob is unused" 1 report.unused)

let test_malformed_legacy_blob_pins_valid_sha256_and_allows_reclaim () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let pinned = put store "blob referenced by legacy malformed _blob wrapper" in
      let sibling_live = put store "blob referenced in sibling field beside _blob" in
      let dead_old = put store "genuinely unreferenced old blob" in
      let dead_fresh = put store "recently written unreferenced blob" in
      List.iter (fun r -> set_mtime store r (long_ago ())) [ pinned; sibling_live; dead_old ];
      let history =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          "keepers/keeper-legacy/sessions/history.jsonl"
      in
      Fs_compat.mkdir_p (Filename.dirname history);
      (* Legacy _blob missing preview/mime AND carrying a sibling field (live host failure shape). *)
      let legacy_line =
        Yojson.Safe.to_string
          (`Assoc
            [ "_blob", `Assoc [ "sha256", `String (hex pinned); "bytes", `Int pinned.bytes ]
            ; "extra_sibling", `String (O.encode_for_agent_core (O.Stored sibling_live))
            ])
        ^ "\n"
      in
      Fs_compat.save_file history legacy_line;
      let report, deletion = sweep_ok ~base_path in
      Alcotest.(check bool) "legacy malformed warning recorded" true (report.malformed_warnings <> []);
      Alcotest.(check int) "pinned and sibling live digests both kept" 2 report.live_digests;
      Alcotest.(check int) "two unreferenced blobs" 2 report.unreferenced;
      Alcotest.(check int) "only the aged unreferenced blob is deleted" 1 deletion.deleted;
      Alcotest.(check int) "no delete failures" 0 deletion.failures;
      Alcotest.(check bool) "aged dead blob removed from disk" false (fetch_exists store dead_old);
      Alcotest.(check bool) "fresh dead blob preserved by its age" true (fetch_exists store dead_fresh);
      Alcotest.(check bool) "pinned legacy _blob preserved" true (fetch_exists store pinned);
      Alcotest.(check bool) "sibling live blob preserved" true (fetch_exists store sibling_live))

(* People and models write such objects by hand: a schema of the form, a
   shortened address, an argument of a tool call. A blob has no name but its
   digest, so none of these can name one. *)
let test_malformed_blob_without_a_digest_names_nothing () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let named = put store "aged blob a _blob holding text names" in
      let dead_old = put store "aged blob next to malformed _blob objects" in
      List.iter (fun r -> set_mtime store r (long_ago ())) [ named; dead_old ];
      let history =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          "keepers/keeper-bad/sessions/history.jsonl"
      in
      Fs_compat.mkdir_p (Filename.dirname history);
      let reference_as_text = Yojson.Safe.to_string (O.normalized_artifact_ref_to_json named) in
      let row value = Yojson.Safe.to_string (`Assoc [ "input", value ]) ^ "\n" in
      Fs_compat.save_file history
        (row (`Assoc [ "_blob", `Assoc [ "sha256", `String "corrupt-not-64-hex" ] ])
         ^ row (`Assoc [ "_blob", `Assoc [ "type", `String "object" ] ])
         ^ row (`Assoc [ "_blob", `String reference_as_text ]));
      let report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "two objects name no blob" 2
        (List.length (List.filter names_no_stored_blob report.malformed_warnings));
      Alcotest.(check int) "one result is deleted" 1 deletion.deleted;
      Alcotest.(check (list bool)) "the one no digest names" [ true; false ]
        (List.map (on_disk store) [ named; dead_old ]))

(* The digest can stand anywhere in a reference that does not decode, and the
   result it names can be larger than any response the server gives. *)
let test_a_broken_reference_is_read_as_a_whole () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let beside = put store "named beside a _blob without a digest" in
      let in_envelope = put store "named in an envelope whose manifest is broken" in
      let large = put store (String.make (B.max_served_bytes + 1) 'x') in
      let dead_old = put store "aged blob no record names" in
      List.iter (fun r -> set_mtime store r (long_ago ()))
        [ beside; in_envelope; large; dead_old ];
      let row value = Yojson.Safe.to_string (`Assoc [ "input", value ]) ^ "\n" in
      let history =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          "keepers/keeper-hand/sessions/history.jsonl"
      in
      let envelope =
        Yojson.Safe.to_string
          (`Assoc
            [ "structured_content", `Assoc [ "out", O.normalized_artifact_ref_to_json in_envelope ]
            ; "artifact_manifest", `Assoc [ "_blob", `Assoc [ "sha256", `String "not-hex" ] ]
            ])
      in
      Fs_compat.mkdir_p (Filename.dirname history);
      Fs_compat.save_file history
        (row
           (`Assoc
             [ "_blob", `Assoc [ "type", `String "object" ]; "sha256", `String (hex beside) ])
         ^ row (`String envelope)
         ^ row (`String (O.marker_prefix ^ hex large ^ " bytes=many]")));
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "one result is deleted" 1 deletion.deleted;
      Alcotest.(check (list bool)) "the one no record names" [ true; true; true; false ]
        (List.map (on_disk store) [ beside; in_envelope; large; dead_old ]))

(* A completion review stores the results of its own tool calls in its folder:
   an image or plain text there is no record. *)
let test_a_reviews_own_results_are_not_records () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let evidence = put store "evidence a review was given" in
      let dead_old = put store "aged blob no record names" in
      List.iter (fun r -> set_mtime store r (long_ago ())) [ evidence; dead_old ];
      let review =
        List.fold_left Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          [ Masc.Verifier_review_execution.dirname; String.make 64 'a' ]
      in
      Fs_compat.mkdir_p review;
      let own_store = B.create ~base_path:review in
      let (O.Stored image) =
        B.put own_store ~bytes:"\137PNG\r\n\026\n" ~mime:"image/png"
      in
      let text = put own_store "plain text a tool of the review gave" in
      let session =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path:review)
          "keepers/reviewer/official-client-runtime/session.json"
      in
      Fs_compat.mkdir_p (Filename.dirname session);
      Fs_compat.save_file session
        (Yojson.Safe.to_string
           (`Assoc [ "evidence", O.normalized_artifact_ref_to_json evidence ]));
      let _report, deletion = sweep_ok ~base_path in
      Alcotest.(check int) "one result is deleted" 1 deletion.deleted;
      Alcotest.(check (list bool)) "what the review's record names stays" [ true; false ]
        (List.map (on_disk store) [ evidence; dead_old ]);
      Alcotest.(check (list bool)) "the review keeps its own results" [ true; true ]
        (List.map (on_disk own_store) [ image; text ]))

let test_stringified_malformed_blob_siblings_and_duplicate_blob_keys () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let blob_a = put store "stringified malformed primary blob A" in
      let blob_b = put store "stringified malformed sibling marker blob B" in
      let blob_c = put store "duplicate key first blob C" in
      let blob_d = put store "duplicate key second blob D" in
      let dead_old = put store "unrelated expired dead blob" in
      List.iter (fun r -> set_mtime store r (long_ago ()))
        [ blob_a; blob_b; blob_c; blob_d; dead_old ];
      let masc_root = Common.masc_dir_from_base_path ~base_path in
      let history =
        Filename.concat
          masc_root
          "keepers/keeper-dup/sessions/history.jsonl"
      in
      Fs_compat.mkdir_p (Filename.dirname history);
      (* Pre-lock .prep_atomic_*.tmp files (at root and inside a Tree store)
         must be classified as unpublished writes and skipped cleanly. *)
      Fs_compat.save_file (Filename.concat masc_root ".prep_atomic_root01.tmp") "{partial";
      Fs_compat.save_file
        (Filename.concat (Filename.dirname history) ".prep_atomic_tree02.tmp")
        "{partial";
      let marker_b = O.encode_for_agent_core (O.Stored blob_b) in
      let stringified_malformed =
        Yojson.Safe.to_string
          (`Assoc
             [ "_blob", `Assoc [ "sha256", `String (hex blob_a); "bytes", `Int blob_a.bytes ]
             ; "extra", `String marker_b
             ])
      in
      let line1 = Yojson.Safe.to_string (`Assoc [ "payload", `String stringified_malformed ]) in
      let line2 =
        Printf.sprintf
          "{\"_blob\":{\"sha256\":\"%s\",\"bytes\":%d,\"mime\":\"text/plain\",\"preview\":\"\"},\"_blob\":{\"sha256\":\"%s\",\"bytes\":%d,\"mime\":\"text/plain\",\"preview\":\"\"}}"
          (hex blob_c) blob_c.bytes (hex blob_d) blob_d.bytes
      in
      Fs_compat.save_file history (line1 ^ "\n" ^ line2 ^ "\n");
      let _report, second = sweep_ok ~base_path in
      Alcotest.(check int) "only unrelated dead blob reclaimed" 1 second.deleted;
      Alcotest.(check bool) "dead blob removed" false (Sys.file_exists (blob_path store dead_old));
      Alcotest.(check bool) "blob A pinned from stringified _blob" true
        (Sys.file_exists (blob_path store blob_a));
      Alcotest.(check bool) "sibling marker blob B preserved from stringified _blob" true
        (Sys.file_exists (blob_path store blob_b));
      Alcotest.(check bool) "duplicate _blob first key C preserved" true
        (Sys.file_exists (blob_path store blob_c));
      Alcotest.(check bool) "duplicate _blob second key D preserved" true
        (Sys.file_exists (blob_path store blob_d));
      (* A second _blob key without a digest adds no name to the first. *)
      let unnamed = put store "aged blob next to a duplicate _blob without a digest" in
      set_mtime store unnamed (long_ago ());
      let line3 =
        Printf.sprintf
          "{\"_blob\":{\"sha256\":\"%s\",\"bytes\":%d},\"_blob\":{\"sha256\":\"not-hex\"}}"
          (hex blob_c) blob_c.bytes
      in
      Fs_compat.save_file history (line1 ^ "\n" ^ line2 ^ "\n" ^ line3 ^ "\n");
      let _report, third = sweep_ok ~base_path in
      Alcotest.(check int) "one result is deleted" 1 third.deleted;
      Alcotest.(check (list bool)) "the unnamed one" [ true; true; true; true; false ]
        (List.map (on_disk store) [ blob_a; blob_b; blob_c; blob_d; unnamed ]))

let test_legacy_untyped_blob_manifest_expands_children_and_unreadable_fails_closed () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let child_stdout = put store "child stdout owned by untyped legacy manifest" in
      let child_stderr = put store "child stderr owned by untyped legacy manifest" in
      let child_bad_mime = put store "child owned by invalid-mime legacy manifest" in
      let child_empty_mime = put store "child owned by empty-mime legacy manifest" in
      let manifest_missing_mime =
        B.put_durable store
          ~mime:O.artifact_manifest_mime
          ~bytes:
            (O.artifact_manifest_to_json
               ~content:"legacy manifest without mime"
               ~structured_content:
                 (`Assoc
                    [ "stdout_artifact", O.normalized_artifact_ref_to_json child_stdout
                    ; "stderr_artifact", O.normalized_artifact_ref_to_json child_stderr
                    ])
             |> Yojson.Safe.to_string)
      in
      let manifest_invalid_mime =
        B.put_durable store
          ~mime:O.artifact_manifest_mime
          ~bytes:
            (O.artifact_manifest_to_json
               ~content:"legacy manifest with invalid mime"
               ~structured_content:
                 (`Assoc
                    [ "output_artifact", O.normalized_artifact_ref_to_json child_bad_mime ])
             |> Yojson.Safe.to_string)
      in
      let manifest_empty_mime =
        B.put_durable store
          ~mime:O.artifact_manifest_mime
          ~bytes:
            (O.artifact_manifest_to_json
               ~content:"legacy manifest with empty mime"
               ~structured_content:
                 (`Assoc
                    [ "output_artifact", O.normalized_artifact_ref_to_json child_empty_mime ])
             |> Yojson.Safe.to_string)
      in
      let dead_old = put store "unrelated aged dead blob beside legacy manifests" in
      List.iter (fun r -> set_mtime store r (long_ago ()))
        [ child_stdout
        ; child_stderr
        ; child_bad_mime
        ; child_empty_mime
        ; manifest_missing_mime
        ; manifest_invalid_mime
        ; manifest_empty_mime
        ; dead_old
        ];
      let history =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          "keepers/keeper-legacy-manifest/sessions/history.jsonl"
      in
      Fs_compat.mkdir_p (Filename.dirname history);
      let row_missing_mime =
        Yojson.Safe.to_string
          (`Assoc
             [ ( "_blob"
               , `Assoc
                   [ "sha256", `String (hex manifest_missing_mime)
                   ; "bytes", `Int manifest_missing_mime.bytes
                   ] )
             ])
      in
      let row_invalid_mime =
        Yojson.Safe.to_string
          (`Assoc
             [ ( "_blob"
               , `Assoc
                   [ "sha256", `String (hex manifest_invalid_mime)
                   ; "bytes", `Int manifest_invalid_mime.bytes
                   ; "mime", `Int 42
                   ] )
             ])
      in
      let row_empty_mime =
        Yojson.Safe.to_string
          (`Assoc
             [ ( "_blob"
               , `Assoc
                   [ "sha256", `String (hex manifest_empty_mime)
                   ; "bytes", `Int manifest_empty_mime.bytes
                   ; "mime", `String ""
                   ] )
             ])
      in
      Fs_compat.save_file history
        (row_missing_mime ^ "\n" ^ row_invalid_mime ^ "\n" ^ row_empty_mime ^ "\n");
      let _report, second = sweep_ok ~base_path in
      Alcotest.(check int) "only unrelated dead blob deleted" 1 second.deleted;
      Alcotest.(check bool) "dead blob deleted" false
        (Sys.file_exists (blob_path store dead_old));
      Alcotest.(check bool) "missing-mime manifest preserved" true
        (Sys.file_exists (blob_path store manifest_missing_mime));
      Alcotest.(check bool) "stdout child expanded and preserved" true
        (Sys.file_exists (blob_path store child_stdout));
      Alcotest.(check bool) "stderr child expanded and preserved" true
        (Sys.file_exists (blob_path store child_stderr));
      Alcotest.(check bool) "invalid-mime manifest preserved" true
        (Sys.file_exists (blob_path store manifest_invalid_mime));
      Alcotest.(check bool) "invalid-mime child expanded and preserved" true
        (Sys.file_exists (blob_path store child_bad_mime));
      Alcotest.(check bool) "empty-mime manifest preserved" true
        (Sys.file_exists (blob_path store manifest_empty_mime));
      Alcotest.(check bool) "empty-mime child expanded and preserved" true
        (Sys.file_exists (blob_path store child_empty_mime));
      (* The store holds nothing under this address, so it keeps nothing. *)
      let beside_absent = put store "aged blob beside absent untyped legacy _blob" in
      set_mtime store beside_absent (long_ago ());
      let absent_sha = String.make 64 'f' in
      let row_absent =
        Yojson.Safe.to_string
          (`Assoc [ "_blob", `Assoc [ "sha256", `String absent_sha; "bytes", `Int 10 ] ])
      in
      Fs_compat.save_file history (row_absent ^ "\n");
      let _report, _deletion = sweep_ok ~base_path in
      Alcotest.(check bool) "an absent untyped _blob does not stop the deletion" false
        (on_disk store beside_absent);
      let beside_corrupt = put store "aged blob beside corrupt untyped legacy _blob" in
      set_mtime store beside_corrupt (long_ago ());
      (* A corrupt/unreadable missing-mime legacy _blob also fails closed. *)
      let corrupt_blob = put store "valid before corruption" in
      Fs_compat.save_file (blob_path store corrupt_blob) "corrupted bytes breaking sha256";
      let row_corrupt =
        Yojson.Safe.to_string
          (`Assoc
             [ "_blob", `Assoc [ "sha256", `String (hex corrupt_blob); "bytes", `Int 10 ] ])
      in
      Fs_compat.save_file history (row_corrupt ^ "\n");
      let blocked_corrupt, kept_corrupt = sweep_ok ~base_path in
      Alcotest.(check bool) "corrupt untyped legacy _blob emits unpinnable warning" true
        (List.exists Tool_blob_maintenance.blocks_deletion blocked_corrupt.malformed_warnings);
      Alcotest.(check int) "corrupt untyped legacy _blob deletes nothing" 0
        kept_corrupt.deleted;
      Alcotest.(check bool) "dead blob preserved when untyped ref is corrupt" true
        (on_disk store beside_corrupt))

(* A person can save a capture beside the day files of a store. The scan knows
   no format for it, so the digests in it decide: the bodies it names stay,
   and so does what a named manifest owns. *)
let test_hand_saved_capture_keeps_the_bodies_it_names () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let named = put store "a provider body the capture names" in
      let child = put store "output of the manifest the capture names" in
      let manifest = put_manifest store ~naming:child in
      let dead = put store "a body nothing names" in
      List.iter (fun reference -> set_mtime store reference (long_ago ()))
        [ named; child; manifest; dead ];
      let month =
        Filename.concat (Common.masc_dir_from_base_path ~base_path) "wire-capture/2026-09"
      in
      let capture = Filename.concat month "manual.sse.txt" in
      Fs_compat.mkdir_p month;
      Fs_compat.save_file capture
        (Printf.sprintf
           "event: delta\ndata: {\"text\":\"\\u003c%s\\u003e\"}\n\ndata: [masc:blob sha256=%s cut"
           (hex named) (hex manifest));
      let report, second = sweep_ok ~base_path in
      Alcotest.(check (list string)) "the report names the capture" [ capture ]
        report.foreign_files;
      Alcotest.(check int) "only the body nothing names is deleted" 1 second.deleted;
      Alcotest.(check (list bool)) "the capture's bodies and the manifest's output stay"
        [ true; true; true; false ]
        (List.map
           (fun reference -> Sys.file_exists (blob_path store reference))
           [ named; manifest; child; dead ]);
      (* The bodies a compressed copy names cannot be read from it. *)
      let doubtful = put store "a body a compressed copy may name" in
      set_mtime store doubtful (long_ago ());
      let compressed = Filename.concat month "10.jsonl.gz" in
      Fs_compat.save_file compressed "\x1f\x8b\x08\x00compressed rows";
      let _report, blocked = sweep_ok ~base_path in
      Alcotest.(check int) "nothing is deleted beside it" 0 blocked.deleted;
      (match Tool_blob_maintenance.live_references ~base_path ~scope with
       | Error (Tool_blob_maintenance.Durable_source_parse_failed { path; _ }) ->
         Alcotest.(check string) "the strict scan stops at it" compressed path
       | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
       | Ok _ -> Alcotest.fail "the strict scan went past a file it cannot read");
      Alcotest.(check bool) "the doubtful body stays" true
        (Sys.file_exists (blob_path store doubtful)))

let test_duplicate_sha256_keys_in_malformed_blob_pin_all () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let blob_a = put store "duplicate sha256 first blob A" in
      let blob_b = put store "duplicate sha256 second blob B" in
      let media_c = put store "duplicate sha256 stored media C" in
      let media_d = put store "duplicate sha256 stored media D" in
      let dead_old = put store "unrelated aged dead blob beside duplicate sha256 keys" in
      List.iter (fun r -> set_mtime store r (long_ago ()))
        [ blob_a; blob_b; media_c; media_d; dead_old ];
      let history =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          "keepers/keeper-dup-sha/sessions/history.jsonl"
      in
      Fs_compat.mkdir_p (Filename.dirname history);
      let dup_blob_row =
        Printf.sprintf
          "{\"_blob\":{\"sha256\":\"%s\",\"sha256\":\"%s\",\"bytes\":10,\"mime\":\"text/plain\",\"preview\":\"\"}}"
          (hex blob_a) (hex blob_b)
      in
      let dup_media_row =
        Printf.sprintf
          "{\"type\":\"stored\",\"sha256\":\"%s\",\"sha256\":\"%s\",\"media_type\":123}"
          (hex media_c) (hex media_d)
      in
      Fs_compat.save_file history (dup_blob_row ^ "\n" ^ dup_media_row ^ "\n");
      let _report, second = sweep_ok ~base_path in
      Alcotest.(check int) "only unrelated dead blob deleted" 1 second.deleted;
      Alcotest.(check bool) "dead blob deleted" false
        (Sys.file_exists (blob_path store dead_old));
      Alcotest.(check bool) "first duplicate _blob sha256 preserved" true
        (Sys.file_exists (blob_path store blob_a));
      Alcotest.(check bool) "second duplicate _blob sha256 preserved" true
        (Sys.file_exists (blob_path store blob_b));
      Alcotest.(check bool) "first duplicate stored-media sha256 preserved" true
        (Sys.file_exists (blob_path store media_c));
      Alcotest.(check bool) "second duplicate stored-media sha256 preserved" true
        (Sys.file_exists (blob_path store media_d));
      (* An invalid second sha256 takes nothing from the valid first one. *)
      let unnamed = put store "aged blob beside valid and invalid duplicate sha256" in
      (* The sweep above read what the rows named, and a read counts as a use. *)
      List.iter (fun r -> set_mtime store r (long_ago ())) [ blob_b; media_d; unnamed ];
      let half_valid_blob_row =
        Printf.sprintf
          "{\"_blob\":{\"sha256\":\"%s\",\"sha256\":\"not-hex\",\"bytes\":10,\"mime\":\"text/plain\",\"preview\":\"\"}}"
          (hex blob_a)
      in
      let half_valid_media_row =
        Printf.sprintf
          "{\"type\":\"stored\",\"sha256\":\"%s\",\"sha256\":\"not-hex\",\"media_type\":123}"
          (hex media_c)
      in
      Fs_compat.save_file history (half_valid_blob_row ^ "\n" ^ half_valid_media_row ^ "\n");
      let _report, third = sweep_ok ~base_path in
      Alcotest.(check int) "three results are deleted" 3 third.deleted;
      Alcotest.(check (list bool)) "the ones no row names now"
        [ true; false; true; false; false ]
        (List.map (on_disk store) [ blob_a; blob_b; media_c; media_d; unnamed ]))

(* An owner moves a row out of its database into a record of the same store.
   The record sorts before the database here and is written while the database
   is read, so a scan that read the records first would miss the name in both. *)
let test_a_stores_database_is_read_before_its_records () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let moved = put store "output a row names while it moves" in
      let name = "rows-and-records" in
      let root = Filename.concat (Common.masc_dir_from_base_path ~base_path) name in
      Fs_compat.mkdir_p root;
      Fs_compat.save_file (Filename.concat root "a-record.jsonl") "{}\n";
      Fs_compat.save_file (Filename.concat root "rows.sqlite3") "";
      let row =
        Yojson.Safe.to_string
          (`Assoc [ "output", `String (O.encode_for_agent_core (O.Stored moved)) ])
        ^ "\n"
      in
      let move_the_row (_database : string) =
        Fs_compat.save_file (Filename.concat root "a-record.jsonl") row;
        Ok None
      in
      let policy =
        { Tool_blob_maintenance.databases =
            [ { Tool_blob_maintenance.database_name = "rows.sqlite3"
              ; journal_name = "rows.sqlite3-journal"
              ; decode = move_the_row
              }
            ]
        ; classify_file = (fun ~root:_ ~path:_ -> Tool_blob_maintenance.Record)
        ; exclude_directory = (fun ~root:_ ~path:_ -> None)
        }
      in
      let scope =
        { scope with
          Tool_blob_maintenance.workspace =
            [ Tool_blob_maintenance.Store
                { name
                ; classification =
                    Tool_blob_maintenance.In_scope
                      (Tool_blob_maintenance.Classified_tree policy)
                }
            ]
        }
      in
      match Tool_blob_maintenance.live_references ~base_path ~scope with
      | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
      | Ok live ->
        Alcotest.(check bool) "the scan sees the name where it went" true
          (Tool_blob_maintenance.fold_live_sha256 live ~init:false ~f:(fun found sha256 ->
             found || Agent_core_sha256.equal sha256 moved.sha256)))

(* Place the writer between readdir and the closing stat. A fresh tree and
   explicit mtimes keep the race deterministic even on a coarse clock. *)
let with_payload_scan f =
  with_temp_dir (fun base_path ->
      let root =
        Filename.concat
          (Common.masc_dir_from_base_path ~base_path)
          Masc.Exact_lane_run_registry.payload_dirname
      in
      Fs_compat.mkdir_p root;
      let scan change =
        Unix.utimes root 1. 1.;
        Tool_blob_maintenance.For_testing.live_references_resilient ~base_path ~scope
          ~after_missing:(fun _ _ -> ())
          ~after_readdir:(fun path -> if String.equal path root then change ())
      in
      f base_path root scan)

let test_payload_published_during_listing () =
  with_payload_scan (fun base_path root scan ->
      let store = B.create ~base_path in
      let named = put store "held only by the newly published payload" in
      let previous = Filename.concat root "retired" in
      Unix.mkdir previous 0o700;
      let publish () =
        if Sys.file_exists previous then (
          Unix.rmdir previous;
          let run = Filename.concat root "new-run" in
          Unix.mkdir run 0o700;
          Fs_compat.save_file (Filename.concat run "input.json")
            (Yojson.Safe.to_string
               (`Assoc [ "output_ref", `String (O.encode_for_agent_core (O.Stored named)) ]));
          Unix.utimes root 2. 2.)
      in
      match scan publish with
      | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
      | Ok (live, _) ->
        Alcotest.(check bool) "the new payload keeps its tool result" true
          (Tool_blob_maintenance.fold_live_sha256 live ~init:false ~f:(fun found sha256 ->
             found || Agent_core_sha256.equal sha256 named.sha256)))

let refuses_unstable_payloads changes =
  with_payload_scan (fun _ root scan ->
      let pending = ref changes in
      let change () =
        match !pending with
        | [] -> Alcotest.fail "read past a missing, replaced or still changing store"
        | action :: rest ->
          pending := rest;
          action root
      in
      match scan change with
      | Error (Tool_blob_maintenance.Durable_source_stat_failed { path; _ })
        when String.equal root path && List.is_empty !pending -> ()
      | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
      | Ok _ -> Alcotest.fail "admitted a list of references from an unstable store")

let test_unstable_payloads_stop_the_scan () =
  let update path = Unix.utimes path 2. 2. in
  let replace path =
    Unix.rename path (path ^ "-original");
    Unix.mkdir path 0o700
  in
  refuses_unstable_payloads [ replace ];
  refuses_unstable_payloads [ update; replace ];
  refuses_unstable_payloads [ update; Unix.rmdir ];
  refuses_unstable_payloads [ update; (fun path -> Unix.utimes path 3. 3.) ]

module Runs = Masc.Exact_lane_run_registry

(* Replay a full lane with inline values so only the two runs involved
   in the race need payload files or durable writes. Completing the older
   run then exercises the registry's ordinary eviction path. *)
let full_lane ~base_path =
  let root = Common.masc_dir_from_base_path ~base_path in
  let log = Filename.concat root Runs.storage_filename in
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_excl; Open_binary ] 0o600 log (fun out ->
    for i = 1 to Runs.max_completed_retained do
      let id = Printf.sprintf "filled-%d" i in
      Printf.fprintf out
        {|{"event":"register","id":%S,"started_at":%d.0,"registration":{"lane":%S,"actor":"writer","input":{"kind":"row","value":null}}}
{"event":"complete","id":%S,"completion":{"outcome":"succeeded","origin":"producer","elapsed_s":0.1,"output":{"kind":"row","value":null},"selected_slot":null,"usage":null}}
|}
        id (i + 1) (Runs.lane_id Runs.Librarian) id
    done);
  Runs.replay log

let test_only_the_registry_can_confirm_a_missing_run () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let named = put store "input retained beside an evicted run" in
      let root =
        Filename.concat (Common.masc_dir_from_base_path ~base_path) Runs.payload_dirname
      in
      let registry = full_lane ~base_path in
      let scope = Server_tool_blob_scope.for_registry registry in
      let register run_id value =
        Runs.register_running registry ~run_id ~lane:Runs.Librarian ~actor:"writer"
          ~started_at:1. ~input:(Runs.Exact_input value)
      in
      register "a-reader"
        (`Assoc [ "output_ref", `String (O.encode_for_agent_core (O.Stored named)) ]);
      let id = "z-old" in
      let old = Filename.concat root id in
      let evict () =
        match Runs.mark_completed registry ~run_id:id ~outcome:Runs.Succeeded
                ~elapsed_s:0.1 ~selected_slot:None ~output:`Null () with
        | Error error -> Alcotest.fail (Runs.completion_error_to_string error)
        | Ok () ->
          Alcotest.(check bool) "the registry removed the old directory" false
            (Sys.file_exists old)
      in
      let scan ?(after_missing = fun _ _ -> ()) change =
        (* The root list is stable and includes both runs. Change the
           second while the scanner is inside the first. *)
        let after_readdir path =
          if String.equal path (Filename.concat root "a-reader") then change ()
        in
        Tool_blob_maintenance.For_testing.live_references_resilient
          ~base_path ~scope ~after_readdir ~after_missing
      in
      let refuses_missing ?after_missing change =
        match scan ?after_missing change with
        | Error (Tool_blob_maintenance.Durable_source_stat_failed { path; _ })
          when String.equal path old -> ()
        | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
        | Ok _ -> Alcotest.fail "a disappearance without a current removal passed the scan"
      in
      let first change = function
        | Tool_blob_maintenance.For_testing.First -> change
        | Recheck -> ignore
      in
      register id `Null;
      (match scan evict with
       | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
       | Ok (live, _) ->
         Alcotest.(check bool) "a retained run still protects its input" true
           (Tool_blob_maintenance.fold_live_sha256 live ~init:false ~f:(fun found sha256 ->
              found || Agent_core_sha256.equal sha256 named.sha256)));
      (* Last scan's removal cannot account for this name any more. *)
      Unix.mkdir old 0o700;
      refuses_missing (fun () -> Unix.rmdir old);
      register id `Null;
      (* Reuse defeats the first removal even when the registry evicts
         the replacement too. Let the registry retire its durable
         directory lease with the second removal. *)
      refuses_missing ~after_missing:(first (fun _ ->
        register id (`String "new use of the same id");
        evict ())) evict;
      (* Freeze a writer between publishing the new input and appending
         its registration. Even if the only observation is the previous
         eviction, the second lookup must find this directory again. *)
      let previous = put store "old result named only by the new input" in
      let idle = put store "another old result that no input names" in
      set_mtime store previous (long_ago ());
      set_mtime store idle (long_ago ());
      let bytes =
        Yojson.Safe.to_string
          (`Assoc [ "output_ref", `String (O.encode_for_agent_core (O.Stored previous)) ])
      in
      let input = Filename.concat old ("input-" ^ Agent_core_sha256.hex bytes ^ ".json") in
      register id `Null;
      refuses_missing ~after_missing:(first (fun path ->
        if String.equal path old then (
          Unix.mkdir old 0o700;
          Fs_compat.save_file input bytes))) evict;
      Alcotest.(check bool) "the new input arrived in the gap" true (Sys.file_exists input);
      ignore (sweep_ok ~base_path);
      Alcotest.(check (list bool)) "the next scan keeps only the named old result"
        [ true; false ] (List.map (on_disk store) [ previous; idle ]);
      (* Both lookups see ENOENT. Register before the last root check.
         Only the still-open registry observation can catch this write. *)
      register id `Null;
      let after_missing lookup path =
        match lookup with
        | Tool_blob_maintenance.For_testing.First -> ()
        | Recheck ->
          if String.equal path old then register id (Yojson.Safe.from_string bytes)
      in
      refuses_missing ~after_missing evict;
      Alcotest.(check bool) "the registration finished after the second miss" true
        (Sys.file_exists old && Option.is_some (Runs.get registry ~run_id:id));
      let replace_root _ =
        Unix.rename root (root ^ "-moved");
        Unix.mkdir root 0o700
      in
      match scan ~after_missing:(first replace_root) evict with
      | Error (Tool_blob_maintenance.Durable_source_stat_failed { path; _ })
        when String.equal root path -> ()
      | Error error -> Alcotest.fail (Tool_blob_maintenance.error_to_string error)
      | Ok _ -> Alcotest.fail "used the previous root's evidence after replacement")

(* One pass of the server's own loop, with the days the configuration gives. *)
let test_the_server_deletes_unused_results () =
  with_temp_dir (fun base_path ->
      let store = B.create ~base_path in
      let days = Env_config_runtime_services.Maintenance.jsonl_retention_days () in
      let days_ago n = Unix.gettimeofday () -. (float_of_int n *. Masc_time_constants.day) in
      let gone = put store "server sweep unreferenced output" in
      let named = put store "server sweep output history names" in
      let recent = put store "server sweep output inside the window" in
      reference_in_history ~base_path [ named ];
      set_mtime store gone (days_ago (days + 2));
      set_mtime store named (days_ago (days + 2));
      set_mtime store recent (days_ago days);
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let rec await_deletion () =
          if on_disk store gone
          then (
            Eio.Time.sleep clock 0.01;
            await_deletion ())
        in
        try
          Eio.Switch.run (fun sw ->
            (* The sweep must stay in this directory whatever the environment says. *)
            let config = { (Masc.Workspace.default_config base_path) with base_path } in
            Server_tool_blob_sweep.start ~sw ~clock ~config;
            Eio.Time.with_timeout_exn clock 30.0 await_deletion;
            (* The switch returns after the sweep's thread has finished. *)
            Eio.Switch.fail sw Exit)
        with Exit -> ());
      Alcotest.(check (list bool)) "only the unused one is gone" [ false; true; true ]
        (List.map (on_disk store) [ gone; named; recent ]))

let () =
  Alcotest.run "tool_blob_sweep"
    [ ( "sweep"
      , [ Alcotest.test_case "a scan counts and is due again a day later" `Quick
            test_a_scan_counts_and_is_due_again_a_day_later
        ; Alcotest.test_case "a result goes when no record names it and nothing used it" `Quick
            test_a_result_goes_when_no_record_names_it_and_nothing_used_it
        ; Alcotest.test_case "a payload arriving during listing keeps its tool result" `Quick
            test_payload_published_during_listing
        ; Alcotest.test_case "missing, replaced or busy payload stores stop the scan" `Quick
            test_unstable_payloads_stop_the_scan
        ; Alcotest.test_case "only a current registry eviction explains a missing run" `Quick
            test_only_the_registry_can_confirm_a_missing_run
        ; Alcotest.test_case "a use after the scan keeps the result" `Quick
            test_a_use_after_the_scan_keeps_the_result
        ; Alcotest.test_case "a put beside the deletion never loses its file" `Quick
            test_a_put_beside_the_deletion_never_loses_its_file
        ; Alcotest.test_case "every unused result of a busy day goes" `Quick
            test_every_unused_result_of_a_busy_day_goes
        ; Alcotest.test_case "a file left aside comes back" `Quick
            test_a_file_left_aside_comes_back
        ; Alcotest.test_case "a manifest left aside still keeps what it names" `Quick
            test_a_manifest_left_aside_still_keeps_what_it_names
        ; Alcotest.test_case "naming a deleted manifest does not stop the deletion" `Quick
            test_naming_a_deleted_manifest_does_not_stop_the_deletion
        ; Alcotest.test_case "an unclassified entry stops the deletion" `Quick
            test_an_unclassified_entry_stops_the_deletion
        ; Alcotest.test_case "a file that cannot be deleted does not stop the rest" `Quick
            test_a_file_that_cannot_be_deleted_does_not_stop_the_rest
        ; Alcotest.test_case "the server deletes unused results" `Quick
            test_the_server_deletes_unused_results
        ; Alcotest.test_case "malformed legacy _blob pins valid sha256 and allows gated reclaim" `Quick
            test_malformed_legacy_blob_pins_valid_sha256_and_allows_reclaim
        ; Alcotest.test_case "a malformed _blob without a digest names nothing" `Quick
            test_malformed_blob_without_a_digest_names_nothing
        ; Alcotest.test_case "a broken reference is read as a whole" `Quick
            test_a_broken_reference_is_read_as_a_whole
        ; Alcotest.test_case "a review's own results are not records" `Quick
            test_a_reviews_own_results_are_not_records
        ; Alcotest.test_case "stringified malformed _blob siblings and duplicate _blob keys protect all blobs" `Quick
            test_stringified_malformed_blob_siblings_and_duplicate_blob_keys
        ; Alcotest.test_case "legacy untyped _blob manifest expands children and unreadable fails closed" `Quick
            test_legacy_untyped_blob_manifest_expands_children_and_unreadable_fails_closed
        ; Alcotest.test_case "a hand-saved capture keeps the bodies it names" `Quick
            test_hand_saved_capture_keeps_the_bodies_it_names
        ; Alcotest.test_case "duplicate sha256 keys in malformed _blob pin all" `Quick
            test_duplicate_sha256_keys_in_malformed_blob_pin_all
        ; Alcotest.test_case "a store's database is read before its records" `Quick
            test_a_stores_database_is_read_before_its_records
        ; Alcotest.test_case "a finished MCP request keeps only what it names" `Quick
            test_finished_mcp_request_keeps_only_what_it_names
        ; Alcotest.test_case "text that is no whole marker keeps the digests it holds" `Quick
            test_text_that_is_no_whole_marker_keeps_the_digests_it_holds
        ; Alcotest.test_case "a waiting Discord message keeps what it names" `Quick
            test_waiting_discord_message_keeps_what_it_names
        ; Alcotest.test_case "an unreadable Discord inbox stops the deletion" `Quick
            test_unreadable_discord_inbox_stops_the_deletion
        ; Alcotest.test_case "private JSONL lock does not end the scan" `Quick
            test_private_jsonl_lock_does_not_end_the_scan
        ; Alcotest.test_case "finder file below a store does not end the scan" `Quick
            test_finder_file_below_a_store_does_not_end_the_scan
        ; Alcotest.test_case "Keeper receipts, private configuration and adjacent records" `Quick
            test_keeper_receipts_leave_history_readable
        ; Alcotest.test_case "old Muse storage beside pending and consumed results" `Quick
            test_legacy_muse_home_beside_receipts
        ; Alcotest.test_case "Keeper, native and verification journal results" `Quick
            test_journals_hold_results
        ; Alcotest.test_case "empty sqlite and lane-addon stores leave sweep classified" `Quick
            test_empty_sqlite_and_lane_addon_stores_leave_sweep_classified
        ; Alcotest.test_case "the folder of the persons leaves the sweep classified" `Quick
            test_person_folder_leaves_sweep_classified
        ; Alcotest.test_case "activity-events leaves the sweep classified" `Quick
            test_activity_events_leaves_sweep_classified
        ; Alcotest.test_case "official-clients leaves the sweep classified" `Quick
            test_official_clients_leaves_sweep_classified
        ; Alcotest.test_case "review removal keeps sweep classified" `Quick
            test_review_removal_keeps_sweep_classified
        ; Alcotest.test_case "lane-addon records keep embedded tool blobs live" `Quick
            test_lane_addon_records_keep_embedded_tool_blobs_live
        ; Alcotest.test_case "request records keep stored text bodies live" `Quick
            test_request_records_keep_stored_text_bodies_live
        ; Alcotest.test_case "lane-addon raw evidence keeps tool blobs live" `Quick
            test_lane_addon_raw_evidence_keeps_tool_blobs_live
        ] )
    ]
