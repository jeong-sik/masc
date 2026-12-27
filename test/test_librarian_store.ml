(* One Keeper's Memory on disk (RFC librarian-call-only-proposes §8.2 steps
   2 to 5, §8.6): each row of the boot table, the chain of commits, an answer
   and a skip that move reading, and a snapshot that is one line behind its
   log. *)

open Alcotest
module Store = Masc.Librarian_store
module Envelope = Masc.Librarian_envelope
module Log = Masc.Librarian_log
module Log_codec = Masc.Librarian_log_codec
module Log_store = Masc.Librarian_log_store
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Answer = Masc.Librarian_answer
module Plan = Masc.Librarian_plan
module Read_result = Masc.Librarian_read_result
module Current = Masc.Keeper_memory_os_current_types
module Snapshot_codec = Masc.Keeper_memory_os_snapshot_codec
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Digest = Agent_core.Checkpoint_objects

let keeper_id = "keeper-a"

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let mark : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages = 4
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

type place =
  { memory_dir : string
  ; turns_dir : string
  }

let new_place () =
  { memory_dir = Filename.temp_dir "memory" ""; turns_dir = Filename.temp_dir "turns" "" }
;;

let snapshot_path place =
  Masc.Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir:place.memory_dir
    ~keeper_id
;;

let log_path place = Log_store.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id

let turn_log_path place =
  Turn_store.path_for_keepers_dir ~keepers_dir:place.turns_dir ~keeper_id
;;

let start_turn_log place =
  match
    Turn_store.append ~path:(turn_log_path place) ~at_end:0
      (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
  with
  | Ok (_ : Turn_store.appended) -> ()
  | Error (_ : Turn_store.append_error) -> fail "the turn log of the fixture was not written"
;;

(* A place whose Keeper has a turn log and nothing else. *)
let started_place () =
  let place = new_place () in
  start_turn_log place;
  place
;;

let hex (digest : Digest.digest) = (digest :> string)
let file_bytes path = In_channel.with_open_bin path In_channel.input_all
let digest_of_file path = Digest.digest_of_bytes (file_bytes path)

let write_file path text =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let append_raw path text =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path (fun channel ->
    Out_channel.output_string channel text)
;;

let encoded line = Yojson.Safe.to_string (Log_codec.to_json line)
let claims (memory : Current.t) = List.map (fun (fact : Types.fact) -> fact.claim) memory.facts

let stop_text : Store.stop -> string = function
  | Log_diverged { expected; observed } ->
    Printf.sprintf "diverged: the log names %s and the file is %s" (hex expected) (hex observed)
  | Memory_unreadable -> "memory unreadable"
  | Log_unreadable -> "log unreadable"
  | Store_unwritable -> "store unwritable"
  | Raised { detail } -> "raised: " ^ detail
;;

let boot ?(at = 100.0) place =
  Store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at
;;

let booted ?at place =
  match boot ?at place with
  | Ok store -> store
  | Error stop -> fail ("boot: " ^ stop_text stop)
;;

let boot_text ?at place =
  match boot ?at place with
  | Ok (_ : Store.t) -> "booted"
  | Error stop -> stop_text stop
;;

let remember claim =
  Direct.Remember
    { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript }
;;

let plan store ~at write =
  match Direct.plan ~by:Effects.Keeper ~at ~trace_id:"turn" (Store.memory store).facts write with
  | Writes { effects; facts = (_ : Types.fact list) } -> effects
  | Already_held | Already_done | Already_absent | Refused _ ->
    fail "the write of the fixture does not write"
;;

let commit store ~at write effects =
  Store.commit_direct store ~at ~by:Effects.Keeper ~trace:"turn" write effects
;;

let committed store ~at write =
  match commit store ~at write (plan store ~at write) with
  | Committed { store; line } -> store, line
  | Recovery_required _ -> fail "the commit needs recovery"
  | Stopped stop -> fail ("commit: " ^ stop_text stop)
  | Not_a_snapshot (_ : Envelope.refusal) -> fail "the effects do not make a snapshot"
;;

let port = "the port is 8935"
let owner = "the owner is the release team"

let test_personal_evidence_survives_replay () =
  let module Attention = Masc.Keeper_external_attention in
  let module Reader = Masc.Keeper_memory_os_current in
  let place = started_place () in
  let claim = "please summarize in Korean" in
  let item actor_id channel_id message_id : Attention.item =
    let account = Option.get (Masc.Connector_account_ref.discord_user actor_id) in
    let surface : Attention.surface_ref =
      Discord
        { guild_id = Some "100"
        ; channel_id
        ; channel_name = None
        ; parent_channel_id = None
        ; thread_id = None
        }
    in
    { event_id = message_id
    ; dedupe_key = message_id
    ; keeper_name = keeper_id
    ; conversation = { conversation_id = channel_id; surface }
    ; external_message = Some { surface; message_id; reply_to_message_id = None }
    ; source_label = "discord"
    ; actor =
        { actor_id = Some actor_id
        ; display_name = Some "same nickname"
        ; authority = External
        ; account = Some (Account_of_original_message account)
        }
    ; urgency = Mention
    ; content_preview = claim
    ; content_ref = None
    ; received_at = 100.
    ; metadata = []
    ; attachments = None
    }
  in
  let write source = Direct.remember_personal ~claim ~category:Types.Constraint source in
  let first_item = item "200" "300" "400" in
  let other_person = item "201" "300" "401" in
  let other_channel = item "200" "301" "402" in
  let next = item "200" "300" "403" in
  check bool "no proof, no personal write" true
    (Option.is_none (write { first_item with actor = { first_item.actor with account = None } }));
  let store, _ = committed (booted place) ~at:110. (remember claim) in
  let store, _ = committed store ~at:120. (Option.get (write first_item)) in
  let store, _ = committed store ~at:130. (Option.get (write other_person)) in
  let store, _ = committed store ~at:140. (Option.get (write other_channel)) in
  let previous_snapshot = file_bytes (snapshot_path place) in
  let _store, _ = committed store ~at:150. (Option.get (write next)) in
  let latest_snapshot = file_bytes (snapshot_path place) in
  write_file (snapshot_path place) previous_snapshot;
  let module Trend = Masc.Keeper_memory_journal_outcome in
  let pending = Trend.read ~keepers_dir:place.memory_dir ~keeper_id in
  check (list int) "replay uses personal bytes but reports only the one ordinary fact" [1]
    (List.map (fun (p : Trend.facts_at_hour) -> p.facts) pending.facts_by_hour);
  check (list (float 0.)) "personal replay contributes its own commit time" [150.]
    (List.map (fun (p : Trend.facts_at_hour) -> p.recorded_at) pending.facts_by_hour);
  check string "observation never publishes the pending snapshot" previous_snapshot
    (file_bytes (snapshot_path place));
  let reopened = booted ~at:160. place in
  check string "replay restores the exact snapshot" latest_snapshot (file_bytes (snapshot_path place));
  let module Recall = Masc.Keeper_connector_memory_recall in
  let connector actor channel message : Keeper_event_queue.stimulus * Keeper_continuation_channel.t =
    let route =
      Result.get_ok (Keeper_continuation_channel.discord ~guild_id:(Some "100")
        ~channel_id:channel ~parent_channel_id:None ~thread_id:None
        ~reply_to_message_id:message ~user_id:actor ())
    in
    { post_id = message; arrived_at = 100.; urgency = Low;
      payload = Connector_attention { event_id = message; channel = route } }, route
  in
  let first_wake, first_route = connector "200" "300" "400" in
  let same_author, latest_route = connector "200" "300" "403" in
  let another_author, another_route = connector "201" "300" "401" in
  let recorded = [ "400", first_item; "401", other_person; "403", next ] in
  let select ~route stimuli = Recall.select ~keeper_id ~route ~stimuli ~recorded in
  let confirmed =
    match select ~route:latest_route [ first_wake; same_author ] with
    | Some request -> request
    | None -> fail "the verified same-scope batch was refused"
  in
  let recalled = Recall.render ~keepers_dir:place.memory_dir ~keeper_id confirmed in
  (match recalled with
   | Ok (Some text) ->
     check bool "the actual FTS projection contains the selected claim"
       true (List.mem (Yojson.Safe.to_string (`String claim)) (String.split_on_char '\n' text));
     check int "one claim is emitted for the matching scope" 1
       (List.length (List.filter (String.starts_with ~prefix:"\"") (String.split_on_char '\n' text)))
   | Ok None | Error _ -> fail "scoped search did not recall the stored fact");
  check bool "different user in the same channel withholds the whole recall" true
    (Option.is_none (select ~route:another_route [ first_wake; another_author ]));
  check bool "a stale reply route cannot read memory" true
    (Option.is_none (select ~route:first_route [ first_wake; same_author ]));
  let base_path = Filename.temp_dir "discord-mention-recall" "" in
  let module Payload = Masc.Keeper_chat_operation_payload in
  let conversation = first_item.conversation in
  let dedupe_key = Attention.discord_message_dedupe_key
      ~conversation_id:conversation.conversation_id ~message_id:"400" in
  let item = { first_item with dedupe_key; event_id = Attention.event_id_of_dedupe_key dedupe_key } in
  (match Attention.record_original ~base_path item with
   | Ok (`Recorded _) -> ()
   | Ok (`Duplicate _) -> fail "original ingress was already recorded"
   | Error detail -> fail detail);
  let source =
    let open Result.Syntax in
    let* json = Payload.source_to_json ~submitted_by:"discord:200"
        ~thread_id:("keeper:" ^ keeper_id) ~continuation_channel:first_route
        ~surface:conversation.surface ~channel:"discord" ~channel_user_id:"200"
        ~channel_user_name:"same nickname" ~channel_workspace_id:"100"
        ~conversation_id:(Some conversation.conversation_id)
        ~external_message_id:(Some "400") ~workspace_id:(Some "100")
        ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Needs_append in
    Payload.source_of_json json
  in
  let source = match source with Ok source -> source | Error error -> fail error in
  let direct ~route ~message =
    Recall.select_direct_operation ~base_path ~keeper_id ~route ~source ~message
  in
  (match direct ~route:first_route ~message:claim with
   | Ok (Some request) ->
     check (result (option string) string) "the durable direct route recalls the same claim" recalled
       (Recall.render ~keepers_dir:place.memory_dir ~keeper_id request)
   | Ok None -> fail "the verified direct operation received no scope"
   | Error error -> fail error);
  check bool "a direct operation with different bytes receives no scope" true
    (direct ~route:first_route ~message:"other message" = Ok None);
  check bool "a different reply route receives no direct scope" true
    (direct ~route:latest_route ~message:claim = Ok None);
  let filler_dedupe_key = Attention.discord_message_dedupe_key
      ~conversation_id:conversation.conversation_id ~message_id:"404" in
  let filler =
    { item with
      dedupe_key = filler_dedupe_key
    ; event_id = Attention.event_id_of_dedupe_key filler_dedupe_key
    ; external_message =
        Option.map
          (fun (msg : Attention.external_message_ref) -> { msg with message_id = "404" })
          item.external_message
    ; content_preview = String.make (Attention.dedup_window_bytes + 1) 'x'
    }
  in
  (match Attention.record_original ~base_path filler with
   | Ok (`Recorded _) -> ()
   | Ok (`Duplicate _) -> fail "filler ingress was already recorded"
   | Error detail -> fail detail);
  (match direct ~route:first_route ~message:claim with
   | Ok (Some request) ->
     check (result (option string) string)
       "direct recall still finds the original past the 64 KB tail window" recalled
       (Recall.render ~keepers_dir:place.memory_dir ~keeper_id request)
   | Ok None -> fail "direct recall dropped original past 64 KB tail window"
   | Error error -> fail error);
  let attention_path = Attention.attention_path ~base_path ~keeper_name:keeper_id in
  write_file attention_path (file_bytes attention_path ^ "{\"event\":");
  check bool "incomplete final attention row propagates Error instead of silent Ok None" true
    (Result.is_error (direct ~route:first_route ~message:claim));
  let read source =
    let scope = Option.get (Attention.original_message_scope source) in
    match Reader.read_personal_facts ~keepers_dir:place.memory_dir ~keeper_id ~scope with
    | Ok [ fact ] -> fact
    | Ok _ | Error _ -> fail "expected one fact in this account and channel"
  in
  let first = read first_item in
  let other_person = read other_person in
  let other_channel = read other_channel in
  let ordinary =
    match Reader.read_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id with
    | Ok (Some { facts = [ fact ]; _ }) -> fact
    | Ok _ | Error _ -> fail "expected only the ordinary fact in generic Memory"
  in
  (match Reader.read_classified_with_fingerprint ~keepers_dir:place.memory_dir ~keeper_id with
   | Readable { facts = [ fact ]; _ }, Some (bytes, digest) ->
     check string "classified view is ordinary" (Types.memory_id ordinary) (Types.memory_id fact);
     check int "byte count includes stored personal facts" (String.length latest_snapshot) bytes;
     check string "digest identifies the actual stored bytes"
       (hex (Digest.digest_of_bytes latest_snapshot)) digest
   | _ -> fail "expected an ordinary snapshot with a fingerprint");
  check int "four distinct IDs for the same claim" 4
    (List.length (List.sort_uniq String.compare
      (List.map Types.memory_id [ first; other_person; other_channel; ordinary ])));
  check string "ordinary ID remains the hash of exact claim bytes"
    ("sha256:" ^ hex (Digest.digest_of_bytes claim)) (Types.memory_id ordinary);
  check (float 0.) "first observation is preserved" 120. first.first_seen;
  check (float 0.) "last observation is refreshed" 150. first.last_seen;
  (match first.basis with
   | Observed (Personal evidence) ->
     check (list string) "both source messages are retained" [ "400"; "403" ] evidence.message_ids
   | Observed (Transcript | Board _) | Derived _ -> fail "expected personal evidence");
  (* The persistent FTS5 index has no account or conversation scope: syncing
     the full stored snapshot indexes only the ordinary fact, and a search for
     the shared claim never returns a personal ID. *)
  let module Search_idx = Masc.Keeper_memory_search_index in
  (match Search_idx.sync_snapshot ~keepers_dir:place.memory_dir ~keeper_id (Store.memory reopened) with
   | Ok indexed -> check int "only the ordinary fact is indexed" 1 indexed
   | Error e -> fail (Search_idx.error_to_string e));
  (match
     Search_idx.search_persistent ~keepers_dir:place.memory_dir ~keeper_id ~query:"summarize"
       ~limit:10
   with
   | Ok hits ->
     check (list string) "persistent search returns only the ordinary ID"
       [ Types.memory_id ordinary ]
       (List.map (fun (hit : Search_idx.persistent_hit) -> hit.memory_id) hits)
   | Error e -> fail (Search_idx.error_to_string e));
  let retract = Direct.Retract { id = Types.memory_id first; reason = "unscoped" } in
  check bool "unscoped retraction cannot remove personal Memory" true
    (Direct.plan ~by:Effects.Keeper ~at:170. ~trace_id:"turn" (Store.memory reopened).facts retract
     = Already_absent)
;;

let test_first_boot_without_a_snapshot () =
  let place = started_place () in
  let store = booted place in
  let empty = Envelope.empty ~at:100.0 ~turn_log in
  check string "the Keeper gets the empty snapshot"
    (Snapshot_codec.snapshot_bytes empty)
    (file_bytes (snapshot_path place));
  check (list string) "Memory holds nothing" [] (claims (Store.memory store));
  (match Store.tail store with
   | Started { at; turn_log = named; snapshot; revision; turn_log_offset; covered } ->
     check (float 0.0) "written at boot" 100.0 at;
     check string "names the turn log"
       (Turn_log.Log_id.to_string turn_log)
       (Turn_log.Log_id.to_string named);
     check string "names the snapshot" (hex (Envelope.digest empty)) (hex snapshot);
     check int "and its revision" 1 revision;
     check int "reading starts where the turn log starts" 0 turn_log_offset;
     check int "at the mark the turn log started with" 4 covered.closed_messages
   | Committed (_ : Log.commit) -> fail "the first line is a commit");
  check string "the log is that one line"
    (encoded (Store.tail store) ^ "\n")
    (file_bytes (log_path place))
;;

let test_first_boot_with_a_snapshot () =
  let place = started_place () in
  (* A snapshot left by another store: one fact at revision 2. *)
  let scratch = started_place () in
  let (_ : Store.t), (_ : Log.commit) = committed (booted scratch) ~at:60.0 (remember port) in
  let left = file_bytes (snapshot_path scratch) in
  write_file (snapshot_path place) left;
  let store = booted place in
  check string "the file is not rewritten" left (file_bytes (snapshot_path place));
  check (list string) "Memory is what the file holds" [ port ] (claims (Store.memory store));
  match Store.tail store with
  | Started { snapshot; revision; _ } ->
    check string "the line names the bytes the file holds"
      (hex (Digest.digest_of_bytes left))
      (hex snapshot);
    check int "and their revision" 2 revision
  | Committed (_ : Log.commit) -> fail "the first line is a commit"
;;

let test_first_boot_that_cannot_start () =
  let unreadable = started_place () in
  write_file (snapshot_path unreadable) "not a snapshot";
  check string "a snapshot that is not one" "memory unreadable" (boot_text unreadable);
  check bool "no line is written" false (Sys.file_exists (log_path unreadable));
  let negative = started_place () in
  check string "negative initial time" "store unwritable" (boot_text ~at:(-1.) negative);
  check bool "no invalid snapshot" false (Sys.file_exists (snapshot_path negative));
  check bool "no journal for an invalid snapshot" false (Sys.file_exists (log_path negative));
  let dangling = started_place () in
  let missing = snapshot_path dangling ^ ".missing" in
  Unix.symlink missing (snapshot_path dangling);
  check string "a dangling snapshot cannot authorize creation" "store unwritable" (boot_text dangling);
  check string "operator binding survives" missing (Unix.readlink (snapshot_path dangling));
  check bool "no journal for a dangling snapshot" false (Sys.file_exists (log_path dangling));
  let no_turn_log = new_place () in
  check string "no turn log" "store unwritable" (boot_text no_turn_log);
  check bool "no snapshot is written" false (Sys.file_exists (snapshot_path no_turn_log));
  check bool "and no line" false (Sys.file_exists (log_path no_turn_log));
  let headless = new_place () in
  Unix.mkdir (Filename.dirname (turn_log_path headless)) 0o700;
  write_file (turn_log_path headless) "not json\n";
  check string "a turn log that does not start with its start" "store unwritable"
    (boot_text headless);
  check bool "no snapshot is written for it either" false
    (Sys.file_exists (snapshot_path headless))
;;

let test_boot_twice () =
  let place = started_place () in
  let first = booted ~at:100.0 place in
  let log = file_bytes (log_path place) in
  let snapshot = file_bytes (snapshot_path place) in
  let second = booted ~at:300.0 place in
  check string "the second boot appends nothing" log (file_bytes (log_path place));
  check string "and rewrites nothing" snapshot (file_bytes (snapshot_path place));
  check string "it reads the line the first one wrote"
    (encoded (Store.tail first))
    (encoded (Store.tail second))
;;

let test_commits_chain () =
  let place = started_place () in
  let store = booted place in
  let started_on = digest_of_file (snapshot_path place) in
  let store, first = committed store ~at:201.0 (remember port) in
  check int "the first commit" 1 first.seq;
  check string "is committed on the snapshot the log started with" (hex started_on)
    (hex first.basis);
  check string "names the snapshot the file now holds"
    (hex (digest_of_file (snapshot_path place)))
    (hex first.after);
  check int "and its revision" 2 first.revision;
  check int "what was read has not moved" 0 first.turn_log_offset;
  check bool "nothing is read yet" true
    (match first.covers_through with
     | Before_first -> true
     | Through _ -> false);
  check (option string) "no working state yet" None first.working_state;
  check (list string) "Memory" [ port ] (claims (Store.memory store));
  let store, second = committed store ~at:202.0 (remember owner) in
  check int "the next commit" 2 second.seq;
  check string "is committed on the snapshot of the one before" (hex first.after)
    (hex second.basis);
  check int "one revision on" 3 second.revision;
  check (list string) "Memory" [ port; owner ] (claims (Store.memory store));
  check string "the log is the three lines"
    (String.concat ""
       (List.map
          (fun line -> encoded line ^ "\n")
          [ Log.Started
              { at = 100.0
              ; turn_log
              ; snapshot = started_on
              ; revision = 1
              ; turn_log_offset = 0
              ; covered = mark
              }
          ; Committed first
          ; Committed second
          ]))
    (file_bytes (log_path place));
  let again = booted place in
  check string "boot reads the last line" (encoded (Store.tail store)) (encoded (Store.tail again));
  check (list string) "and its Memory" [ port; owner ] (claims (Store.memory again))
;;

(* The line was appended and the process ended before the snapshot was
   written. *)
let test_snapshot_one_line_behind () =
  let place = started_place () in
  let store, (_ : Log.commit) = committed (booted place) ~at:201.0 (remember port) in
  let behind = file_bytes (snapshot_path place) in
  let (_ : Store.t), (_ : Log.commit) = committed store ~at:202.0 (remember owner) in
  let written = file_bytes (snapshot_path place) in
  let log = file_bytes (log_path place) in
  write_file (snapshot_path place) behind;
  let recovered = booted place in
  check string "boot writes the snapshot again from the line" written
    (file_bytes (snapshot_path place));
  check string "and appends nothing" log (file_bytes (log_path place));
  check (list string) "Memory is the line's" [ port; owner ] (claims (Store.memory recovered));
  let (_ : Store.t) = booted place in
  check string "a second recovery changes nothing" written (file_bytes (snapshot_path place))
;;

let test_a_matching_hash_also_needs_the_named_revision () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let opened = booted place in
  let initial = file_bytes (log_path place) in
  let reject changed =
    let bytes = file_bytes (snapshot_path place) in
    write_file (log_path place) changed;
    check string "a conflicting revision cannot become an open store" "log unreadable" (boot_text place);
    check string "no publication" bytes (file_bytes (snapshot_path place));
    check string "no fresh start" changed (file_bytes (log_path place))
  in
  (match Store.tail opened with
   | Started line -> reject (encoded (Log.Started { line with revision = 8 }) ^ "\n")
   | Committed _ -> fail "expected a first boot");
  write_file (log_path place) initial;
  let _, last = committed opened ~at:201. (remember port) in
  reject (initial ^ encoded (Log.Committed { last with revision = last.revision + 1 }) ^ "\n");
  write_file (log_path place) (initial ^ encoded (Log.Committed last) ^ "\n");
  check string "the repaired tail reopens" "booted" (boot_text place)
;;

let test_snapshot_changed_from_outside () =
  let place = started_place () in
  let store, line = committed (booted place) ~at:201.0 (remember port) in
  let other = Snapshot_codec.snapshot_bytes (Envelope.empty ~at:999.0 ~turn_log) in
  write_file (snapshot_path place) other;
  let diverged =
    stop_text (Log_diverged { expected = line.after; observed = Digest.digest_of_bytes other })
  in
  let log = file_bytes (log_path place) in
  let write = remember owner in
  (match commit store ~at:202.0 write (plan store ~at:202.0 write) with
   | Stopped stop -> check string "a commit stops" diverged (stop_text stop)
   | Committed _ | Recovery_required _ | Not_a_snapshot _ ->
     fail "a commit went on over a snapshot it did not write");
  check string "and appends nothing" log (file_bytes (log_path place));
  check string "boot stops the same way" diverged (boot_text place);
  check string "and leaves the file" other (file_bytes (snapshot_path place))
;;

(* The last line was committed on the snapshot the file holds, and applying
   it does not give the snapshot it names. *)
let test_a_line_that_does_not_make_its_snapshot () =
  let place = started_place () in
  let store = booted place in
  let held = file_bytes (snapshot_path place) in
  let basis = Digest.digest_of_bytes held in
  let named = Digest.digest_of_bytes "another snapshot" in
  let line =
    Log.Committed
      { seq = 1
      ; at = 201.0
      ; basis
      ; after = named
      ; revision = 2
      ; cause = Direct { by = Keeper; trace = "turn"; write = remember port }
      ; effects = Effects.empty
      ; turn_log
      ; turn_log_offset = 0
      ; covers_through = Before_first
      ; covered = mark
      ; working_state = None
      }
  in
  append_raw (log_path place) (encoded line ^ "\n");
  check string "boot does not write bytes the line does not name"
    (stop_text (Log_diverged { expected = named; observed = basis }))
    (boot_text place);
  check string "the file is as it was" held (file_bytes (snapshot_path place));
  check (list string) "the store that was open held nothing" [] (claims (Store.memory store))
;;

let test_undecodable_snapshot_is_never_committed () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let store = booted place in
  let bytes = file_bytes (snapshot_path place) in
  let journal = file_bytes (log_path place) in
  let write = remember port in
  let invalid : Current.t =
    { (Store.memory store) with revision = 2; updated_at = -1.
    ; source = { kind = Explicit_write; trace_id = "turn" } }
  in
  let bad_bytes = Snapshot_codec.snapshot_bytes invalid in
  let after = Digest.digest_of_bytes bad_bytes in
  let bad = Log.Committed
    { seq = 1; at = -1.; basis = Digest.digest_of_bytes bytes; after; revision = 2
    ; cause = Direct { by = Keeper; trace = "turn"; write }
    ; effects = Effects.empty; turn_log; turn_log_offset = 0; covers_through = Before_first
    ; covered = mark; working_state = None }
  in
  (match commit store ~at:(-1.) write Effects.empty with
   | Not_a_snapshot (Not_encodable _) -> ()
   | _ -> fail "negative time was not refused before append");
  (match Store.commit_direct store ~at:201. ~by:Keeper ~trace:" " write Effects.empty with
   | Not_a_snapshot (Not_encodable _) -> ()
   | _ -> fail "blank trace was not refused before append");
  check string "no append" journal (file_bytes (log_path place));
  append_raw (log_path place) (encoded bad ^ "\n");
  let broken = file_bytes (log_path place) in
  (match boot place with
   | Error (Log_diverged _) -> ()
   | _ -> fail "replay must not install an unreadable snapshot even at its exact digest");
  check string "no publication" bytes (file_bytes (snapshot_path place));
  write_file (snapshot_path place) bad_bytes;
  (match Store.adopt ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id
           ~at:202. ~by:"operator" ~observed:after with
   | Error Snapshot_unreadable -> ()
   | _ -> fail "operator digest is insufficient for undecodable bytes");
  check string "no journal mutation" broken (file_bytes (log_path place))
;;

let test_files_that_cannot_be_read () =
  let no_tail = started_place () in
  let (_ : Store.t) = booted no_tail in
  append_raw (log_path no_tail) "not json\n";
  check string "a last line that does not decode" "log unreadable" (boot_text no_tail);
  let no_snapshot = started_place () in
  let (_ : Store.t) = booted no_snapshot in
  Sys.remove (snapshot_path no_snapshot);
  check string "a log without its snapshot" "memory unreadable" (boot_text no_snapshot);
  check bool "the snapshot is not made again" false (Sys.file_exists (snapshot_path no_snapshot));
  let garbage = started_place () in
  let store = booted garbage in
  write_file (snapshot_path garbage) "not a snapshot";
  check string "a snapshot that is not one" "memory unreadable" (boot_text garbage);
  Sys.remove (snapshot_path garbage);
  let write = remember port in
  match commit store ~at:201.0 write (plan store ~at:201.0 write) with
  | Stopped stop ->
    check string "a commit without the snapshot file" "memory unreadable" (stop_text stop)
  | Committed _ | Recovery_required _ | Not_a_snapshot _ ->
    fail "a commit went on without the snapshot file"
;;

(* Another line was appended after the one the store read. *)
let test_log_moved_under_the_store () =
  let place = started_place () in
  let store = booted place in
  let held = digest_of_file (snapshot_path place) in
  let foreign =
    Log.Committed
      { seq = 1
      ; at = 150.0
      ; basis = held
      ; after = held
      ; revision = 1
      ; cause = Adopt { by = "operator-1"; observed = held }
      ; effects = Effects.empty
      ; turn_log
      ; turn_log_offset = 0
      ; covers_through = Before_first
      ; covered = mark
      ; working_state = None
      }
  in
  append_raw (log_path place) (encoded foreign ^ "\n");
  let log = file_bytes (log_path place) in
  let snapshot = file_bytes (snapshot_path place) in
  let write = remember port in
  (match commit store ~at:201.0 write (plan store ~at:201.0 write) with
   | Recovery_required (Append_unconfirmed stop) ->
     check string "the commit stops"
       (stop_text (Log_diverged { expected = held; observed = held }))
       (stop_text stop)
   | Committed _ | Recovery_required (Snapshot_pending _) | Stopped _ | Not_a_snapshot _ ->
     fail "a commit went on after a line it did not read");
  check string "and appends nothing" log (file_bytes (log_path place));
  check string "and leaves the snapshot" snapshot (file_bytes (snapshot_path place))
;;

let test_a_replaced_predecessor_refuses_an_append () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let store = booted place in
  let original = file_bytes (log_path place) in
  let snapshot = file_bytes (snapshot_path place) in
  let other = match Store.tail store with
    | Started line ->
      Log.Started { line with turn_log = Turn_log.Log_id.fresh () }
    | Committed _ -> fail "expected Started"
  in
  let swapped = encoded other ^ "\n" in
  check int "the replacement fits the same slot" (String.length original) (String.length swapped);
  let write = remember port in
  List.iter (fun fragment ->
    write_file (log_path place) (swapped ^ fragment);
    (match commit store ~at:201. write (plan store ~at:201. write) with
     | Recovery_required (Append_unconfirmed (Log_diverged _)) -> ()
     | _ -> fail "a same-length journal replacement was accepted");
    (match Store.compact_log store ~at:201. with
     | Error Store_unwritable -> ()
     | _ -> fail "a same-length replacement reached compaction");
    check bool "no stale archive" false
      (Sys.file_exists (Log_store.archive_path_of_log_path (log_path place)));
    check string "leave even the fragment alone" (swapped ^ fragment) (file_bytes (log_path place));
    check string "no publication" snapshot (file_bytes (snapshot_path place)))
    [""; "partial"];
  (* A valid legacy line might not be in the canonical encoding. *)
  let legacy = "  " ^ original in
  write_file (log_path place) legacy;
  let store = booted place in
  let reformatted = " \t" ^ original ^ "fragment" in
  write_file (log_path place) reformatted;
  (match commit store ~at:202. write (plan store ~at:202. write) with
   | Recovery_required (Append_unconfirmed Store_unwritable) -> ()
   | _ -> fail "same decoded row, different bytes: require a fresh boot");
  check string "no cut on re-encoding" reformatted (file_bytes (log_path place));
  check string "no snapshot on re-encoding" snapshot (file_bytes (snapshot_path place));
  write_file (log_path place) (legacy ^ "fragment");
  let store = booted place in
  let _, line = committed store ~at:202. write in
  check string "verified exact old bytes before cutting the fragment"
    (legacy ^ encoded (Log.Committed line) ^ "\n") (file_bytes (log_path place))
;;

let test_effects_that_make_no_snapshot () =
  let place = started_place () in
  let store, (_ : Log.commit) = committed (booted place) ~at:201.0 (remember port) in
  let log = file_bytes (log_path place) in
  let held = List.hd (Store.memory store).facts in
  match
    commit store ~at:202.0 (remember port) { Effects.empty with added = [ held ] }
  with
  | Not_a_snapshot (Facts_inconsistent (_ : string)) ->
    check string "nothing is appended" log (file_bytes (log_path place))
  | Not_a_snapshot (Revision_exhausted | Revision_not_next _ | Not_encodable _) -> fail "refused for another reason"
  | Committed _ | Recovery_required _ | Stopped _ ->
    fail "effects that hold one fact twice were committed"
;;

let question_id =
  match
    Masc.Librarian_question_id.of_halves ~front:(String.make 32 'c') ~back:(String.make 32 'd')
  with
  | Some id -> id
  | None -> fail "the test question halves are not 32 hexadecimal characters"
;;

(* Past a unit whose line starts at 40, with the next read at 120. The store
   does not read the turn log again, so these need not be its lines. *)
let reach : Read_result.reach =
  { line = 40
  ; within = Whole
  ; covered = { mark with chat_bytes = 64 }
  ; turn_log_offset = 120
  ; conversation = Goes_on
  }
;;

let question : Read_result.question =
  { id = question_id
  ; shown = Range { memory = []; units = [ "u1", reach.line ] }
  ; shown_memory = None
  ; personal_sources = []
  ; basis = Agent_core.Checkpoint_objects.digest_of_bytes "the snapshot the question saw"
  ; reach
  ; trace = "trace-2"
  ; missing = []
  ; offered = { units = 1; head_items = 1 }
  }
;;

let answer_plan store ~at ~working_state ops =
  Plan.of_answer ~keeper:keeper_id ~shown:(Read question.shown) ~facts:(Store.memory store).facts
    ~removed_since:[] ~at ~trace_id:question.trace
    { question = question_id; ops; working_state }
;;

let fast = "claude_code.fast"

let read_committed store ~at plan =
  match Store.commit_read store ~at ~question ~slot:fast plan with
  | Committed { store; line } -> store, line
  | Recovery_required _ -> fail "the commit needs recovery"
  | Stopped stop -> fail ("commit: " ^ stop_text stop)
  | Not_a_snapshot (_ : Envelope.refusal) -> fail "the effects do not make a snapshot"
;;

let position_text : Log.position -> string = function
  | Before_first -> "before the first"
  | Through { line; within = Whole } -> Printf.sprintf "through %d, whole" line
  | Through { line; within = Item { at; _ } | Bound_item ({ at; _ }, _) } ->
    Printf.sprintf "through %d, item at %d" line at
;;

let cause_text : Log.cause -> string = function
  | Direct _ -> "a direct write"
  | Adopt _ -> "an adoption"
  | Read { question = id; shown; slot; trace; missing } ->
    Printf.sprintf "read %s by %s on %s, memory %s, %d missing"
      (if Masc.Librarian_question_id.equal id question_id then "the question" else "another")
      slot trace
      (match shown with
       | With_memory -> "shown"
       | Item_alone Untouched -> "not shown"
       | Item_alone Not_valid_alone -> "not shown, working state kept")
      (List.length missing)
  | Skip { hole = Content_missing missing } ->
    Printf.sprintf "skip: content missing at %s"
      (String.concat ", "
         (List.map
            (fun ({ line; _ } : Masc.Librarian_unit.missing_at) -> string_of_int line)
            missing))
  | Skip { hole = Unknown_span _ } -> "skip: an unknown span"
  | Skip { hole = Item_exceeds_window (_ : Masc.Librarian_unit.missing_at list) } ->
    "skip: the item fits no slot"
  | Skip { hole = Turn_log_replaced _ } -> "skip: another turn log"
  | Skip { hole = Position_lost { offset; length } } ->
    Printf.sprintf "skip: offset %d of a file of %d bytes" offset length
  | Skip { hole = Line_unreadable { offset; sha = (_ : Digest.digest) } } ->
    Printf.sprintf "skip: the line at %d" offset
  | Skip { hole = Operator_skipped { by; missing } } ->
    Printf.sprintf "skip by %s, %d units missing parts" by (List.length missing)
  | Make_room { question = id; slot; trace } ->
    Printf.sprintf "made room for %s by %s on %s"
      (if Masc.Librarian_question_id.equal id question_id then "the question" else "another")
      slot trace
  | Molt_and_synthesize { slot; trace; _ } -> Printf.sprintf "molt by %s on %s" slot trace
  | Checkpoint { compacted_lines; archived_entries; formation_segment = _ } ->
    Printf.sprintf "checkpoint compacted=%d archived=%d" compacted_lines archived_entries
;;

let source_text ({ kind; trace_id } : Current.source) =
  (match kind with
   | Librarian -> "librarian"
   | Explicit_write -> "explicit write"
   | Explicit_retract -> "explicit retract")
  ^ " on " ^ trace_id
;;

let test_an_answer_moves_reading () =
  let place = started_place () in
  let store, first = committed (booted place) ~at:201.0 (remember port) in
  let plan =
    answer_plan store ~at:202.0 ~working_state:(Set "reading the release notes")
      [ Add
          { claim = owner
          ; category = Types.Fact
          ; basis = Types.Observed Types.Transcript
          ; from_units = [ "u1" ]
          }
      ]
  in
  let store, line = read_committed store ~at:202.0 plan in
  check int "the next commit" (first.seq + 1) line.seq;
  check string "is committed on the snapshot of the one before" (hex first.after)
    (hex line.basis);
  check string "names the snapshot the file now holds"
    (hex (digest_of_file (snapshot_path place)))
    (hex line.after);
  check int "one revision on" (first.revision + 1) line.revision;
  check int "the next read starts where the reach says" reach.turn_log_offset line.turn_log_offset;
  check string "reading stands through the unit" "through 40, whole"
    (position_text line.covers_through);
  check int "covered where the reach says" 64 line.covered.chat_bytes;
  check (option string) "the working state is the answer's" (Some "reading the release notes")
    line.working_state;
  check string "the cause"
    "read the question by claude_code.fast on trace-2, memory shown, 0 missing"
    (cause_text line.cause);
  check (list string) "Memory" [ port; owner ] (claims (Store.memory store));
  check string "the snapshot is the Librarian's" "librarian on trace-2"
    (source_text (Store.memory store).source);
  check string "boot reads the line" (encoded (Store.tail store))
    (encoded (Store.tail (booted place)))
;;

let test_an_answer_that_changes_no_fact () =
  let place = started_place () in
  let store, first = committed (booted place) ~at:201.0 (remember port) in
  let snapshot = file_bytes (snapshot_path place) in
  let store, line =
    read_committed store ~at:202.0 (answer_plan store ~at:202.0 ~working_state:(Set "") [])
  in
  check string "the line names the snapshot it was committed on" (hex line.basis) (hex line.after);
  check int "at the same revision" first.revision line.revision;
  check string "the file is as it was" snapshot (file_bytes (snapshot_path place));
  check int "reading moves all the same" reach.turn_log_offset line.turn_log_offset;
  check (option string) "a cleared working state is the empty text" (Some "") line.working_state;
  check (list string) "Memory" [ port ] (claims (Store.memory store))
;;

(* The skip passes part of a unit: reading stands on the unit's line, and
   [covered] is where the unit starts (D3). *)
let test_a_skip_moves_reading_only () =
  let place = started_place () in
  let store, (_ : Log.commit) = committed (booted place) ~at:201.0 (remember port) in
  let store, read =
    read_committed store ~at:202.0
      (answer_plan store ~at:202.0 ~working_state:(Set "checking the port") [])
  in
  let snapshot = file_bytes (snapshot_path place) in
  let inside : Read_result.reach =
    { line = 200
    ; within = Item { store = Chat; at = 64 }
    ; covered = { mark with chat_bytes = 64 }
    ; turn_log_offset = 200
    ; conversation = Goes_on
    }
  in
  let hole : Log.hole =
    Content_missing [ { line = 200; parts = [ Chat_bytes { from = 64; until = 128 } ] } ]
  in
  let before = file_bytes (log_path place) in
  (match Store.commit_skip store ~at:1e18 ~hole inside with
   | Error Store_unwritable -> ()
   | _ -> fail "a skip consumed an unreadable time");
  check string "skip did not move the journal" before (file_bytes (log_path place));
  match Store.commit_skip store ~at:203.0 ~hole inside with
  | Ok { store; line } ->
    check int "the next commit" (read.seq + 1) line.seq;
    check string "leaves the snapshot" (hex line.basis) (hex line.after);
    check string "the file is as it was" snapshot (file_bytes (snapshot_path place));
    check int "the next read starts on the unit's line" 200 line.turn_log_offset;
    check string "reading stands inside the unit" "through 200, item at 64"
      (position_text line.covers_through);
    check int "covered where the unit starts" 64 line.covered.chat_bytes;
    check (option string) "the working state is kept" (Some "checking the port")
      line.working_state;
    check bool "no effects" true (line.effects = Effects.empty);
    check string "the cause" "skip: content missing at 200" (cause_text line.cause);
    check (list string) "Memory" [ port ] (claims (Store.memory store))
  | Error (_ : Store.stop) -> fail "the skip was not committed"
;;

(* §5.6: the working state is about one conversation. A read or a skip that
   passes a history clear keeps none of the one the clear ended. *)
let test_a_clear_ends_the_working_state () =
  let old = "the cleared conversation" and own = "the conversation after it" in
  let past conversation : Read_result.reach =
    { reach with line = 120; turn_log_offset = 240; conversation }
  in
  let reading () =
    let store = booted (started_place ()) in
    fst (read_committed store ~at:202.0 (answer_plan store ~at:202.0 ~working_state:(Set old) []))
  in
  let read label conversation ~says expected =
    let store = reading () in
    let reach = past conversation in
    let question =
      { question with reach; shown = Range { memory = []; units = [ "u1", reach.line ] } }
    in
    match
      Store.commit_read store ~at:203.0 ~question ~slot:fast
        (answer_plan store ~at:203.0 ~working_state:says [])
    with
    | Committed { store = (_ : Store.t); line } ->
      check (option string) label expected line.working_state
    | Recovery_required _ | Stopped (_ : Store.stop) | Not_a_snapshot (_ : Envelope.refusal) ->
      fail (label ^ ": the answer was not committed")
  in
  read "no clear, unchanged" Goes_on ~says:Keep (Some old);
  read "no clear, rewritten" Goes_on ~says:(Set own) (Some own);
  read "after a clear, nothing to carry" Starts_over ~says:Keep None;
  read "after a clear, written" Starts_over ~says:(Set own) (Some own);
  read "up to a clear, unchanged" Ended ~says:Keep None;
  read "up to a clear, rewritten from it" Ended ~says:(Set own) None;
  List.iter
    (fun (label, conversation, expected) ->
       match
         Store.commit_skip (reading ()) ~at:203.0 ~hole:(Content_missing []) (past conversation)
       with
       | Ok { store = (_ : Store.t); line } ->
         check (option string) label expected line.working_state
       | Error (_ : Store.stop) -> fail (label ^ ": the skip was not committed"))
    [ "a skip", Masc.Librarian_delivery_laws.Goes_on, Some old
    ; "a skip past a clear", Starts_over, None
    ; "a skip up to a clear", Ended, None
    ]
;;

(* §12.4: a restart names the file the operator saw and reads it from its
   first line, as a first boot does. Memory and the snapshot stay. The
   working state goes: the old file may have held a history clear that
   reading had not met. *)
let test_a_restart_reads_the_new_file_from_its_first_line () =
  let place = started_place () in
  let store, (_ : Log.commit) = committed (booted place) ~at:201.0 (remember port) in
  let store, read =
    read_committed store ~at:202.0
      (answer_plan store ~at:202.0 ~working_state:(Set "checking the port") [])
  in
  let snapshot = file_bytes (snapshot_path place) in
  let other =
    match Turn_log.Log_id.of_string (String.make 32 'b') with
    | Some id -> id
    | None -> fail "the other log id is not 32 hexadecimal characters"
  in
  let start : Turn_store.start = { id = other; at = 202.5; mark = { mark with chat_bytes = 512 } } in
  let before = file_bytes (log_path place) in
  (match Store.commit_restart store ~at:(-1.) ~start
           ~hole:(Turn_log_replaced { from = turn_log; to_ = other }) with
   | Error Store_unwritable -> ()
   | _ -> fail "a restart consumed an unreadable time");
  check string "restart did not move the journal" before (file_bytes (log_path place));
  match
    Store.commit_restart store ~at:203.0
      ~hole:(Turn_log_replaced { from = turn_log; to_ = other })
      ~start
  with
  | Ok { store; line } ->
    check int "the next commit" (read.seq + 1) line.seq;
    check bool "names the new file" true (Turn_log.Log_id.equal other line.turn_log);
    check int "from its first line" 0 line.turn_log_offset;
    check string "before its first unit" "before the first" (position_text line.covers_through);
    check int "covered where the file starts" 512 line.covered.chat_bytes;
    check (option string) "no working state of the last reading" None line.working_state;
    check string "leaves the snapshot" (hex line.basis) (hex line.after);
    check string "the file is as it was" snapshot (file_bytes (snapshot_path place));
    check (list string) "Memory" [ port ] (claims (Store.memory store))
  | Error (_ : Store.stop) -> fail "the restart was not committed"
;;

let adoption_text : (Store.t, Store.adoption_refusal) result -> string = function
  | Ok (_ : Store.t) -> "adopted"
  | Error Snapshot_mismatch -> "snapshot mismatch"
  | Error Snapshot_unreadable -> "snapshot unreadable"
  | Error (Not_adopted stop) -> "not adopted: " ^ stop_text stop
;;

let adopt ?(at = 400.0) place observed =
  Store.adopt ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at
    ~by:"operator-1" ~observed
  |> Result.map fst
;;

(* A store with one commit whose snapshot was then replaced from outside by
   another snapshot. *)
let diverged_place () =
  let place = started_place () in
  let (_ : Store.t), line = committed (booted place) ~at:201.0 (remember port) in
  let other = Snapshot_codec.snapshot_bytes (Envelope.empty ~at:999.0 ~turn_log) in
  write_file (snapshot_path place) other;
  place, line, other
;;

let test_adopt_a_diverged_snapshot () =
  let place, before, other = diverged_place () in
  let observed = Digest.digest_of_bytes other in
  let store =
    match adopt place observed with
    | Ok store -> store
    | Error (_ : Store.adoption_refusal) as refused -> fail (adoption_text refused)
  in
  check string "the file is not written" other (file_bytes (snapshot_path place));
  check (list string) "Memory is what the file holds" [] (claims (Store.memory store));
  (match Store.tail store with
   | Committed line ->
     check int "the commit after the last one" (before.seq + 1) line.seq;
     check string "committed on the snapshot the last line named" (hex before.after)
       (hex line.basis);
     check string "it names the bytes the operator named" (hex observed) (hex line.after);
     check int "and their revision" 1 line.revision;
     check int "reading goes on where it was" before.turn_log_offset line.turn_log_offset;
     check string "the cause is the adoption" "operator-1"
       (match line.cause with
        | Adopt { by; observed = (_ : Digest.digest) } -> by
        | Direct _ | Read _ | Make_room _ | Skip _ | Molt_and_synthesize _ | Checkpoint _ -> "another cause")
   | Started _ -> fail "a log whose last line decodes was started over");
  check string "boot now opens the store" "booted" (boot_text place);
  let (_ : Store.t), next = committed store ~at:401.0 (remember owner) in
  check int "the next commit follows the adoption" (before.seq + 2) next.seq;
  check string "and is committed on the adopted bytes" (hex observed) (hex next.basis)
;;

(* A neighbouring revision does not make an operator's external
   snapshot reconstructible. There are no adoption effects to replay. *)
let test_old_basis_after_adoption () =
  let place = started_place () and source = started_place () in
  Fun.protect ~finally:(fun () ->
    List.iter (fun p ->
      Fs_compat.remove_tree p.memory_dir; Fs_compat.remove_tree p.turns_dir) [place; source])
  @@ fun () ->
  let original = booted place in
  let prior = file_bytes (snapshot_path place) in
  let external_store, _ = committed (booted source) ~at:201.0 (remember port) in
  check int "exactly the next revision" ((Store.memory original).revision + 1)
    (Store.memory external_store).revision;
  let newer = file_bytes (snapshot_path source) in
  let observed = Digest.digest_of_bytes newer in
  write_file (snapshot_path place) newer;
  (match boot place with
   | Error (Log_diverged _) -> ()
   | _ -> fail "the imported bytes must require adoption");
  check string "adoption succeeds" "adopted" (adoption_text (adopt place observed));
  let journal = file_bytes (log_path place) in
  write_file (snapshot_path place) prior;
  check string "an adoption cannot replay"
    (stop_text (Log_diverged { expected = observed; observed = Digest.digest_of_bytes prior }))
    (boot_text place);
  check string "no snapshot replacement" prior (file_bytes (snapshot_path place));
  check string "no new journal line" journal (file_bytes (log_path place))
;;

let test_missing_while_live () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let live = booted place in
  let snapshot = file_bytes (snapshot_path place) in
  Sys.remove (log_path place);
  let write = remember owner in
  (match commit live ~at:202. write (plan live ~at:202. write) with
   | Recovery_required (Append_unconfirmed (Log_diverged _)) -> ()
   | _ -> fail "the live handle cannot start the journal over");
  check string "no change" snapshot (file_bytes (snapshot_path place));
  (match Log_store.read_tail (log_path place) with
   | Ok Nothing_written -> ()
   | _ -> fail "the live handle wrote a line into the gap");
  let restored = match adopt place (Digest.digest_of_bytes snapshot) with
    | Ok store -> store
    | Error _ -> fail "the confirmed snapshot should be adoptable"
  in
  match Store.tail restored with
  | Started { turn_log_offset = 0; _ } -> ()
  | _ -> fail "the absent journal has no position to continue"
;;

let test_adopt_live_replacement () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let live = booted place in
  let held = digest_of_file (snapshot_path place) in
  let log = log_path place and fresh = Turn_log.Log_id.fresh () in
  let old = file_bytes log in
  let replacement = match Store.tail live with
    | Started s -> Log.Started { s with turn_log = fresh }
    | Committed _ -> fail "expected a first boot"
  in
  let bytes = encoded replacement ^ "\n" in
  check int "same journal end" (String.length old) (String.length bytes);
  write_file log bytes;
  let write = remember owner in
  (match commit live ~at:202. write (plan live ~at:202. write) with
   | Recovery_required (Append_unconfirmed (Log_diverged { expected; observed })) ->
     check bool "the snapshot did not change" true (expected = held && observed = held)
   | _ -> fail "the first owner has lost its journal position");
  let changed = " " ^ file_bytes (snapshot_path place) in
  write_file (snapshot_path place) changed;
  check string "the old digest no longer authorizes adoption" "snapshot mismatch"
    (adoption_text (adopt place held));
  check string "no line for the stale request" bytes (file_bytes log);
  let fresh_digest = Digest.digest_of_bytes changed in
  let next = match adopt place fresh_digest with
    | Ok store -> store
    | Error _ -> fail "the replacement can be read"
  in
  match Store.tail next with
  | Committed ({ cause = Adopt _; _ } as c) ->
    check bool "re-read the digest" true (c.basis = held && c.after = fresh_digest);
    check bool "take the replacement position" true (Turn_log.Log_id.equal fresh c.turn_log);
    check string "the new row follows that position" (bytes ^ encoded (Store.tail next) ^ "\n")
      (file_bytes log);
    check string "the new segment can be opened" "booted" (boot_text place)
  | _ -> fail "adoption must preserve the replacement position"
;;

let test_adopt_refuses () =
  let place, (_ : Log.commit), other = diverged_place () in
  let log = file_bytes (log_path place) in
  check string "bytes the file does not hold" "snapshot mismatch"
    (adoption_text (adopt place (Digest.digest_of_bytes "another snapshot")));
  write_file (snapshot_path place) "not a snapshot";
  check string "bytes that are not a snapshot" "snapshot unreadable"
    (adoption_text (adopt place (Digest.digest_of_bytes "not a snapshot")));
  Sys.remove (snapshot_path place);
  check string "no file" "snapshot mismatch"
    (adoption_text (adopt place (Digest.digest_of_bytes other)));
  check string "nothing was appended" log (file_bytes (log_path place))
;;

(* A link to itself where the snapshot belongs: opening it fails for every
   user, and that is not "no snapshot". *)
let link_to_itself path =
  if Sys.file_exists path then Sys.remove path;
  Unix.symlink (Filename.basename path) path
;;

let test_a_snapshot_whose_read_fails () =
  let at_first_boot = started_place () in
  link_to_itself (snapshot_path at_first_boot);
  check string "the first boot" "store unwritable" (boot_text at_first_boot);
  check bool "no commit log was started" false (Sys.file_exists (log_path at_first_boot));
  let later = started_place () in
  let store = booted later in
  link_to_itself (snapshot_path later);
  check string "a later boot" "store unwritable" (boot_text later);
  let write = remember port in
  (match commit store ~at:201.0 write (plan store ~at:201.0 write) with
   | Stopped stop -> check string "a commit" "store unwritable" (stop_text stop)
   | Committed _ | Recovery_required _ | Not_a_snapshot _ ->
     fail "a commit went on without reading the snapshot");
  let log = file_bytes (log_path later) in
  check string "an adoption" "not adopted: store unwritable"
    (adoption_text (adopt later (Digest.digest_of_bytes "any bytes")));
  check string "nothing was appended" log (file_bytes (log_path later))
;;

(* The last line does not decode, so where reading had reached is lost. *)
let test_adopt_after_an_unreadable_tail () =
  let place = started_place () in
  let (_ : Store.t), (_ : Log.commit) = committed (booted place) ~at:201.0 (remember port) in
  append_raw (log_path place) "not json\n";
  let log = file_bytes (log_path place) in
  let held = file_bytes (snapshot_path place) in
  let observed = Digest.digest_of_bytes held in
  let store =
    match adopt place observed with
    | Ok store -> store
    | Error (_ : Store.adoption_refusal) as refused -> fail (adoption_text refused)
  in
  (match Store.tail store with
   | Started { at; snapshot; revision; turn_log_offset; covered; turn_log = (_ : Turn_log.Log_id.t) }
     ->
     check (float 0.0) "written when adopted" 400.0 at;
     check string "it names the bytes the operator named" (hex observed) (hex snapshot);
     check int "and their revision" 2 revision;
     check int "reading starts over" 0 turn_log_offset;
     check int "at the mark the turn log started with" 4 covered.closed_messages
   | Committed (_ : Log.commit) -> fail "reading went on from a line that was not read");
  check string "the line follows the one that does not decode"
    (log ^ encoded (Store.tail store) ^ "\n")
    (file_bytes (log_path place));
  check (list string) "Memory is what the file holds" [ port ] (claims (Store.memory store));
  check string "boot now opens the store" "booted" (boot_text place);
  let (_ : Store.t), next = committed store ~at:401.0 (remember owner) in
  check int "commits count from the new start" 1 next.seq;
  let history = Result.get_ok (Masc.Librarian_archive.history (log_path place)) in
  let receipt claim = Masc.Keeper_memory_id_history.of_history
      ~memory_id:(Types.memory_id_of_claim claim) history in
  check int "new sequence one counts despite old sequence one" 1 (receipt owner).inserted;
  check int "the prior start cannot certify current insertions" 0 (receipt port).inserted;
  check bool "the adopted generation has no verified prefix" true (receipt owner).lower_bound;
  check bool "keep the damaged prefix for recovery" true (history.unreadable > 0);
  check int "reused numbering is not damage" 1 (receipt owner).unreadable;
  let left, journal = Result.get_ok (Masc.Librarian_archive.read_with_journal (log_path place) ~current:[]) in
  check int "historical search reports the same damage" (receipt owner).unreadable left.unreadable;
  check bool "search does not certify the lost prefix" false journal.continuous;
  let no_turn_log = started_place () in
  let (_ : Store.t) = booted no_turn_log in
  append_raw (log_path no_turn_log) "not json\n";
  Sys.remove (turn_log_path no_turn_log);
  let log = file_bytes (log_path no_turn_log) in
  check string "without a turn log there is nothing to start over from"
    "not adopted: store unwritable"
    (adoption_text (adopt no_turn_log (digest_of_file (snapshot_path no_turn_log))));
  check string "and nothing is appended" log (file_bytes (log_path no_turn_log))
;;

(* Boot's accepted quarantine: the operator gives up a snapshot this build
   cannot read. *)
let rejected = "the snapshot of another build"
let kept_path place = snapshot_path place ^ ".rejected-400"

(* What the operator is told beforehand is what happens. *)
let give_up place expected =
  let outcome : Store.after_quarantine -> string = function
    | Reads_on -> "reads on"
    | Reads_again -> "reads again"
    | Stays_stopped -> "stays stopped"
  in
  write_file (snapshot_path place) rejected;
  let foretold =
    Store.after_quarantine ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id
  in
  match
    Store.quarantine ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at:400.0
      ~by:"operator-1" ~rejected_path:(kept_path place)
  with
  | Error detail -> fail ("quarantine: " ^ detail)
  | Ok after ->
    check string "the rejected bytes are kept" rejected (file_bytes (kept_path place));
    check string "the operator is told" expected (outcome foretold);
    check string "and it is so" expected (outcome after)
;;

let opened_empty place =
  let store = booted ~at:401.0 place in
  check (list string) "the Keeper starts with no Memory" [] (claims (Store.memory store));
  store
;;

let test_quarantine_keeps_the_journal () =
  let place = started_place () in
  let (_ : Store.t), before = committed (booted place) ~at:201.0 (remember port) in
  give_up place "reads on";
  let store = opened_empty place in
  check int "the revision does not go back" (before.revision + 1) (Store.memory store).revision;
  (match Store.tail store with
   | Committed line -> check int "the journal goes on" (before.seq + 1) line.seq
   | Started _ -> fail "a journal whose last line decodes was started over");
  let (_ : Store.t), (_ : Log.commit) = committed store ~at:402.0 (remember owner) in
  check (list string) "a later boot holds what was written since" [ owner ]
    (claims (Store.memory (booted ~at:403.0 place)))
;;

let test_quarantine_after_an_unreadable_tail () =
  let place = started_place () in
  let (_ : Store.t), (_ : Log.commit) = committed (booted place) ~at:201.0 (remember port) in
  append_raw (log_path place) "not json\n";
  give_up place "reads again";
  match Store.tail (opened_empty place) with
  | Started { turn_log_offset; _ } -> check int "reading starts over" 0 turn_log_offset
  | Committed (_ : Log.commit) -> fail "reading went on from a line that was not read"
;;

(* No journal says what the Keeper held. The first line may not say that it
   held nothing. *)
let test_quarantine_before_the_first_boot () =
  let place = started_place () in
  give_up place "reads again";
  let (_ : Store.t) = opened_empty place in
  let (_ : Masc.Librarian_archive.t), journal =
    Result.get_ok (Masc.Librarian_archive.read_with_journal (log_path place) ~current:[])
  in
  check bool "the journal does not certify an empty past" false journal.continuous
;;

(* Boot died after the journal took the line: the file is still the rejected
   one. *)
let test_quarantine_cut_short_is_done_again () =
  let place = started_place () in
  let (_ : Store.t), (_ : Log.commit) = committed (booted place) ~at:201.0 (remember port) in
  give_up place "reads on";
  Sys.rename (kept_path place) (snapshot_path place);
  check string "the store does not open" "memory unreadable" (boot_text place);
  give_up place "reads on";
  let (_ : Store.t) = opened_empty place in
  ()
;;

(* A journal that takes no line stops this Memory alone. The snapshot decodes,
   so the server starts, and the operator adopts it once the journal can be
   written. *)
let test_quarantine_leaves_a_snapshot_to_adopt () =
  let adopted place =
    check string "the operator adopts it" "adopted"
      (adoption_text (adopt place (digest_of_file (snapshot_path place))));
    let (_ : Store.t) = opened_empty place in
    ()
  in
  let unread = started_place () in
  let (_ : Store.t) = booted unread in
  let journal = log_path unread in
  let aside = journal ^ ".aside" in
  Sys.rename journal aside;
  link_to_itself journal;
  give_up unread "stays stopped";
  check string "a journal that cannot be read" "store unwritable" (boot_text unread);
  Sys.remove journal;
  Sys.rename aside journal;
  adopted unread;
  let unstarted = started_place () in
  let (_ : Store.t) = booted unstarted in
  append_raw (log_path unstarted) "not json\n";
  (* Nothing says where to read from. *)
  Sys.remove (turn_log_path unstarted);
  give_up unstarted "stays stopped";
  check string "the last line does not decode" "log unreadable" (boot_text unstarted);
  start_turn_log unstarted;
  adopted unstarted
;;

let test_dangling_journal_is_not_absence () =
  let place = started_place () in
  let missing = log_path place ^ ".missing" in
  Unix.symlink missing (log_path place);
  check string "unknown journal owner" "store unwritable" (boot_text place);
  check bool "no initial snapshot" false (Sys.file_exists (snapshot_path place));
  check bool "no journal target" false (Sys.file_exists missing)
;;

let test_visible_commit_requires_confirmation () =
  let place = started_place () in
  let initial = booted place in
  let path = log_path place in
  let old = file_bytes path in
  let before = file_bytes (snapshot_path place) in
  let write = remember port in
  let retry () = commit initial ~at:201.0 write (plan initial ~at:201.0 write) in
  (match retry () with Committed _ -> () | _ -> fail "no reference row");
  let written = file_bytes path in
  let expected = file_bytes (snapshot_path place) in
  let suffix = String.sub written (String.length old) (String.length written - String.length old) in
  write_file path old;
  write_file (snapshot_path place) before;
  let fail_io op = raise (Unix.Unix_error (Unix.EIO, op, "uncertain commit")) in
  let append_io : Fs_compat.durable_append_io_for_testing =
    { write = Unix.write; fsync = (fun _ -> fail_io "fsync")
    ; ftruncate = (fun _ _ -> fail_io "ftruncate") }
  in
  (match Fs_compat.reconcile_private_file_durable_locked_with_append_io_for_testing
           ~append_io path (fun _ -> Fs_compat.Append_confirmed (suffix, ())) with
   | Private_file_failed { rollback_failures = [ _; _ ]; _ } -> ()
   | _ -> fail "expected append fsync and both rollback operations to fail");
  check string "visible without a successful fsync" written (file_bytes path);
  let start = match Store.tail initial with
    | Started line -> Log.Started { line with turn_log = Turn_log.Log_id.fresh () }
    | Committed _ -> fail "expected Started"
  in
  let replaced = encoded start ^ "\n" ^ suffix in
  check int "candidate has the right offset" (String.length written) (String.length replaced);
  write_file path replaced;
  (match retry () with
   | Recovery_required (Append_unconfirmed _) -> ()
   | _ -> fail "a commit on another log was acknowledged");
  check string "no snapshot from an unbound commit" before (file_bytes (snapshot_path place));
  write_file path written;
  let alias = path ^ ".other" in
  Unix.link path alias;
  Fun.protect ~finally:(fun () -> Sys.remove alias) (fun () ->
    (match retry () with
     | Recovery_required (Append_unconfirmed Store_unwritable) -> ()
     | _ -> fail "a readable but unconfirmed line was acknowledged");
    check string "boot cannot replay from an unconfirmed journal" "store unwritable" (boot_text place);
    check string "snapshot is untouched" before (file_bytes (snapshot_path place)));
  check string "confirmation now succeeds" "booted" (boot_text place);
  check string "replay writes the right snapshot" expected (file_bytes (snapshot_path place));
  check string "no duplicate" written (file_bytes path)
;;

(* The two physical interruptions in Ledger.lost_receipts. A complete
   row exists without an acknowledgement and the file replacement
   becomes visible just before its directory sync fails. *)
let test_two_interrupted_publications () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let initial = booted place in
  let journal = log_path place and snapshot = snapshot_path place in
  let before = file_bytes snapshot in
  let old_log = file_bytes journal in
  let _, first = committed initial ~at:201. (remember port) in
  let after = file_bytes snapshot in
  let row = encoded (Log.Committed first) ^ "\n" in
  let fail_sync _ = raise (Unix.Unix_error (Unix.EIO, "fsync", "not confirmed")) in
  let append_io : Fs_compat.durable_append_io_for_testing =
    { write = Unix.write; fsync = fail_sync; ftruncate = (fun fd _ -> fail_sync fd) }
  in
  write_file snapshot before;
  write_file journal old_log;
  (match Fs_compat.reconcile_private_file_durable_locked_with_append_io_for_testing
           ~append_io journal (fun _ -> Fs_compat.Append_confirmed (row, ())) with
   | Private_file_failed { rollback_failures = [ _; _ ]; _ } -> ()
   | _ -> fail "lost receipt was not reproduced");
  let recovered, replay = match Log_store.confirmed_tail journal with
    | Ok (Written { last = Committed c; _ }) ->
      (match Envelope.after ~previous:(Store.memory initial) c with
       | Ok (Rewritten { snapshot; bytes }) -> snapshot, bytes
       | _ -> fail "unable to replay the confirmed line")
    | _ -> fail "expected one confirmed commit"
  in
  check int "a single revision" first.revision recovered.revision;
  check string "deterministic replay" after replay;
  (match Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
           ~sync_parent:fail_sync snapshot replay with
   | Error { stage = After_rename; _ } -> ()
   | _ -> fail "parent sync did not fail after replacement");
  let opened = booted place in
  check (list string) "the fact was published once" [port] (claims (Store.memory opened));
  check string "no second journal entry" (old_log ^ row) (file_bytes journal);
  let _, second = committed opened ~at:202. (remember owner) in
  check int "next serial" (first.seq + 1) second.seq;
  check string "basis after both interruptions" (hex first.after) (hex second.basis)
;;

let test_uncertain_append_belongs_to_one_slot () =
  let place = started_place () in
  let initial = booted place in
  let retry () = Store.commit_skip initial ~at:201.0 ~hole:(Content_missing []) reach in
  let line =
    match retry () with
    | Ok { line; _ } -> line
    | Error _ -> fail "initial append failed"
  in
  let once = file_bytes (log_path place) in
  (match retry () with
   | Ok { line = again; _ } ->
     check int "the same line landed" line.seq again.seq
   | Error _ -> fail "failed to recognise an ambiguous but durable append");
  check string "no second write" once (file_bytes (log_path place));
  let first = String.index once '\n' + 1 in
  let other = match Store.tail initial with
    | Started line -> Log.Started { line with turn_log = Turn_log.Log_id.fresh () }
    | Committed _ -> fail "expected Started"
  in
  let swapped = encoded other ^ "\n" ^ String.sub once first (String.length once - first) in
  check int "same slot" (String.length once) (String.length swapped);
  write_file (log_path place) swapped;
  (match retry () with
   | Error _ -> ()
   | Ok _ -> fail "a row confirmed on a replaced predecessor was acknowledged");
  check string "unchanged after refusal" swapped (file_bytes (log_path place));
  write_file (log_path place) once;
  append_raw (log_path place) (encoded (Log.Committed line) ^ "
");
  let twice = file_bytes (log_path place) in
  (match retry () with
   | Error (Log_diverged _) -> ()
   | _ -> fail "another slot cannot acknowledge this append");
  check string "the moved journal was left alone" twice (file_bytes (log_path place))
;;

let test_checkpoint_lost_acknowledgement () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let store, _ = committed (booted place) ~at:201. (remember port) in
  let path = log_path place in
  let before = file_bytes path in
  let compacted = match Store.compact_log store ~at:202. with
    | Ok (store, _) -> store
    | Error _ -> fail "no reference checkpoint"
  in
  let tail = Store.tail compacted in
  let row = file_bytes path in
  let confirm () = Log_store.confirm_checkpoint ~path tail in
  write_file path before;
  check bool "pre-rename failure can continue" true (Result.is_ok (Store.confirm store));
  check bool "not installed yet" true (Option.is_none (confirm ()));
  let sync_parent _ = raise (Unix.Unix_error (Unix.EIO, "fsync", "parent")) in
  (match Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged ~sync_parent path row with
   | Error { stage = After_rename; _ } -> ()
   | Ok () | Error _ -> fail "expected a published checkpoint with uncertain durability");
  check bool "old store is stale" true (Result.is_error (Store.confirm store));
  let alias = path ^ ".alias" in
  Unix.link path alias;
  check bool "unconfirmed checkpoint refused" true (Option.is_none (confirm ()));
  Sys.remove alias;
  (match confirm () with
   | Some { new_end; at = 0; _ } -> check int "installed checkpoint" (String.length row) new_end
   | _ -> fail "the exact checkpoint was not recovered");
  let store = booted place in
  let _, next = committed store ~at:203. (remember owner) in
  check string "continue after the checkpoint once"
    (row ^ encoded (Log.Committed next) ^ "\n") (file_bytes path);
  write_file path (before ^ row);
  check bool "the same line at another offset" true (Option.is_none (confirm ()));
  let other = match tail with
    | Committed c -> Log.Committed { c with at = c.at +. 1. }
    | Started _ -> fail "expected checkpoint"
  in
  let swapped = encoded other ^ "\n" in
  check int "same length" (String.length row) (String.length swapped);
  write_file path swapped;
  check bool "different checkpoint" true (Option.is_none (confirm ()));
  check bool "reject changed store" true (Result.is_error (Store.confirm compacted));
  Sys.remove path;
  check bool "no live journal" true (Result.is_error (Store.confirm compacted));
  check bool "reconfirmation is not first boot" false (Sys.file_exists path)
;;

let test_inconsistent_row () =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let path = log_path place in
  (match Store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir
           ~keeper_id ~at:Float.nan with
   | Error Store_unwritable -> ()
   | _ -> fail "cannot encode a nonfinite first boot");
  check bool "no undecodable snapshot" false (Sys.file_exists (snapshot_path place));
  check bool "no undecodable journal" false (Sys.file_exists path);
  let initial = booted place in
  let prefix = file_bytes path in
  let reject label line =
    let bytes = prefix ^ encoded line ^ "\n" in
    write_file path bytes;
    check string label "log unreadable" (boot_text place);
    check bool "no tail" true (Result.is_error (Log_store.read_tail path));
    check string "journal unchanged" bytes (file_bytes path)
  in
  (match Store.tail initial with
   | Started row ->
     reject "Started at the end" (Started { row with turn_log_offset = 42 });
     write_file path prefix;
     (match Log_store.append ~path ~at_end:(String.length prefix) (Started { row with revision = -1 }) with
      | Error (Invalid_line _) -> ()
      | _ -> fail "negative revision passed admission");
     check string "wire refusal precedes I/O" prefix (file_bytes path)
   | Committed _ -> fail "expected Started");
  write_file path prefix;
  let _, first = committed initial ~at:201. (remember port) in
  let no_effect = { first with basis = first.after; effects = Effects.empty } in
  let adopted = Log.Adopt { by = "operator-1"; observed = first.after } in
  let skip = Log.Skip { hole = Content_missing [] } in
  let past = Log.Through { line = 30; within = Whole } in
  let checkpoint = Log.Checkpoint { compacted_lines = 1; archived_entries = 0; formation_segment = None } in
  let answer = Log.Read { question = question_id; shown = With_memory; slot = fast;
                          trace = "trace"; missing = [] } in
  let inside = Log.Through { line = 30; within = Item { store = Chat; at = 4 } } in
  List.iter (fun (label, line) -> reject label (Log.Committed line))
    [ "a zero sequence", { first with seq = 0 }
    ; "a nonzero offset before the first unit", { first with turn_log_offset = 31 }
    ; "the turn-log header is not a complete unit",
      { first with covers_through = Through { line = 0; within = Whole }; turn_log_offset = 1 }
    ; "the turn-log header has no items",
      { first with covers_through = Through { line = 0; within = Item { store = Chat; at = 0 } }
                 ; turn_log_offset = 0 }
    ; "a complete unit still pending", { first with covers_through = past; turn_log_offset = 30 }
    ; "a partial unit already passed", { first with covers_through = inside; turn_log_offset = 31 }
    ; "a direct write must replace the snapshot", { first with basis = first.after }
    ; "an adoption cannot add facts", { first with cause = adopted }
    ; "an adoption of other bytes", { no_effect with cause = Adopt { by = "a"; observed = first.basis } }
    ; "a checkpoint cannot add facts", { first with cause = checkpoint }
    ; "a checkpoint cannot replace the snapshot", { no_effect with cause = checkpoint; basis = first.basis }
    ; "a read without a unit", { first with cause = answer }
    ; "read effects need new bytes", { first with basis = first.after; cause = answer;
                                            covers_through = past; turn_log_offset = 50 }
    ; "empty read cannot change bytes",
      { first with effects = Effects.empty; cause = answer; covers_through = past; turn_log_offset = 50 }
    ; "a skip without a unit", { no_effect with cause = skip }
    ; "a skip cannot add facts", { first with cause = skip; covers_through = past; turn_log_offset = 50 }
    ; "wrong unreadable line",
      { no_effect with cause = Skip { hole = Line_unreadable { offset = 25; sha = first.basis } }
                     ; covers_through = past; turn_log_offset = 50 }
    ; "a reset cannot skip half a unit",
      { no_effect with cause = Skip { hole = Unknown_span { before = mark; after = mark } }
                     ; covers_through = inside; turn_log_offset = 30 }
    ; "replacement must change files",
      { no_effect with cause = Skip { hole = Turn_log_replaced { from = turn_log; to_ = turn_log } } }
    ; "restart cannot preserve a position",
      { no_effect with cause = Skip { hole = Position_lost { offset = 30; length = 2 } }
                     ; covers_through = past; turn_log_offset = 50 }
    ];
  write_file path prefix;
  (match Log_store.append ~path ~at_end:(String.length prefix) (Committed { first with seq = 0 }) with
   | Error _ -> ()
   | Ok _ -> fail "wrote an invalid sequence");
  check string "rejection before writing" prefix (file_bytes path);
  write_file path (prefix ^ encoded (Log.Committed first) ^ "\n");
  let live = booted place in
  let journal = file_bytes path in
  let broken : Read_result.reach =
    { reach with within = Item { store = Chat; at = -1 }; turn_log_offset = reach.line }
  in
  (match Store.commit_skip live ~at:202. ~hole:(Content_missing []) broken with
   | Error Store_unwritable -> ()
   | _ -> fail "a negative item would prevent the next boot");
  check string "invalid item refused without mutation" journal (file_bytes path);
  check string "can reopen" "booted" (boot_text place);
  write_file path prefix;
  append_raw path (encoded (Log.Committed { first with cause = checkpoint }) ^ "\n");
  let history = Result.get_ok (Masc.Librarian_archive.history path) in
  check int "full history reports damage" 1 history.unreadable;
  check bool "no manufactured change" true (List.is_empty history.changes);
  let module Window = Masc.Librarian_history_window in
  let window = Result.get_ok (Window.read ~range:(Revisions (1, 2))
      ~max_bytes:(String.length (file_bytes path)) path) in
  check int "bounded history reports the same damage" 1 window.unreadable;
  check bool "bounded history excludes the row" true (List.is_empty window.changes)
;;

let with_clock_store f =
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir;
      Fs_compat.remove_tree place.turns_dir)
    (fun () -> f place)
;;

let bad_times = [ 1e18; 253402300800.; -0.5; Float.nan; Float.infinity; Float.neg_infinity ]

let with_balance_store run =
  let base_path = Filename.temp_dir "memory-balance" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let config = Masc.Workspace.default_config base_path in
  let memory_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let place = { memory_dir; turns_dir = Filename.concat base_path "turns" } in
  Fs_compat.mkdir_p memory_dir;
  Fs_compat.mkdir_p place.turns_dir;
  start_turn_log place;
  let read ?(now = 400.) range =
    let module Route = Server_dashboard_http_memory_v2 in
    match
      Route.diff_json ~now ~reads_keeper:(Fun.const true) ~config
        ~scope:(Scope_keeper keeper_id) ~range ()
    with
    | Error (_, json) -> fail (Yojson.Safe.to_string json)
    | Ok json -> Yojson.Safe.Util.member "data" json
  in
  run place read
;;

let revisions a b : Masc.Memory_diff_projection.diff_range =
  Range_revs { from_rev = a; to_rev = Some b }
;;

let check_total name expected data =
  let open Yojson.Safe.Util in
  let range = member "range" data in
  check bool "explicit endpoint status" true (List.mem_assoc "end_total" (to_assoc range));
  check (option int) name expected (range |> member "end_total" |> to_int_option)
;;

let test_window_end () =
  let open Yojson.Safe.Util in
  with_balance_store @@ fun place read ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let two, r2 = committed one ~at:202. (remember owner) in
  let three, r3 = committed two ~at:203. (remember "the build is ready") in
  let first_two = revisions r1.revision r2.revision in
  let data = read first_two in
  check int "current inventory stays separate" 3
    (data |> member "counts" |> member "total_facts_now" |> to_int);
  check_total "undo a later addition" (Some 2) data;
  check_total "past time window" (Some 2) (read ~now:202.5 (Range_window Window_24h));
  check_total "current window" (Some 3) (read (revisions r2.revision r3.revision));
  check_total "no changes" None (read (revisions 0 0));
  check_total "unobserved endpoint" None (read (revisions r1.revision (r3.revision + 1)));
  check_total "open upper bound is the observed revision" (Some 3)
    (read (Range_revs {from_rev = r1.revision; to_rev = None}));
  let compacted = Result.get_ok (Store.compact_log three ~at:204.) |> fst in
  check_total "one compaction" (Some 2) (read first_two);
  let four, _ = committed compacted ~at:205. (remember "the test is green") in
  let compacted_again, _ = Result.get_ok (Store.compact_log four ~at:206.) in
  check_total "two linked segments" (Some 2) (read first_two);
  let dir = Masc.Librarian_formation_archive.directory_for_keepers_dir
      ~keepers_dir:place.memory_dir ~keeper_id in
  let names = Sys.readdir dir in
  check int "two referenced segments" 2 (Array.length names);
  let module Formation = Masc.Librarian_formation_archive in
  let head = Option.get (Formation.previous_segment (Store.tail compacted_again)) in
  let bytes = Array.fold_left (fun n name ->
      n + String.length (file_bytes (Filename.concat dir name))) 0 names in
  let bounded max_bytes max_rows =
    Formation.read_suffix ~log_path:(log_path place) ~predecessor:0 ~max_bytes ~max_rows head
  in
  let rows = Result.get_ok (bounded bytes Int.max_int) |> List.length in
  check bool "exact limits" true (Result.is_ok (bounded bytes rows));
  check bool "aggregate bytes, not per segment" true (Result.is_error (bounded (bytes - 1) rows));
  check bool "aggregate rows, not per segment" true (Result.is_error (bounded bytes (rows - 1)));
  write_file (Filename.concat dir names.(0)) "[]";
  let missing = read first_two in
  check_total "broken segment prevents a balance" None missing;
  check int "the recorded changes remain" 2 (List.length (missing |> member "revisions" |> to_list))
;;

let test_unchanged_tail mode () =
  with_balance_store @@ fun place read ->
  let path = log_path place in
  let store = booted place in
  let replace at =
    let external_image = { (Envelope.empty ~at:99. ~turn_log) with revision = 5 } in
    write_file (snapshot_path place) (Snapshot_codec.snapshot_bytes external_image);
    Result.get_ok (adopt ~at place (digest_of_file (snapshot_path place)))
  in
  let store = if mode = `After_adoption then replace 100. else store in
  let opening = file_bytes path in
  let one, write = committed store ~at:100000. (remember port) in
  let through = file_bytes path in
  let base = match mode with
    | `Repeated_image ->
      Result.get_ok (adopt ~at:100002. place (digest_of_file (snapshot_path place)))
    | `New_image -> replace 100002.
    | `After_adoption | `Live | `Checkpoint -> one
  in
  let plan = answer_plan base ~at:150000. ~working_state:Keep [] in
  let _, tail = read_committed base ~at:150000. plan in
  check bool "stable answer" true (tail.basis = tail.after);
  let recent () = read ~now:200000. (Range_window Window_24h) in
  let total = if mode = `New_image then 0 else 1 in
  check_total "a stationary tail has an endpoint" (Some total) (recent ());
  let bytes = file_bytes path in
  let n = String.length through in
  let suffix = String.sub bytes n (String.length bytes - n) in
  write_file path (opening ^ encoded (Committed {write with at = 100001.}) ^ "\n" ^ suffix);
  if mode = `Checkpoint then (
    let _ = Result.get_ok (Store.compact_log (booted place) ~at:150001.) in ());
  check_total "validate the rewrite before the first selected event"
    (if mode = `New_image then Some 0 else None) (recent ());
  if mode = `Live then
    check_total "the wider window sees the same contradiction" None
      (read (revisions write.revision tail.revision));
  if mode <> `Checkpoint then (
    write_file path bytes;
    check_total "restoring the journal restores the endpoint" (Some total) (recent ()))
;;

let test_window_prefix () =
  with_balance_store @@ fun place read ->
  let one, _ = committed (booted place) ~at:86700. (remember port) in
  let two, _ = committed one ~at:50. (remember owner) in
  let three, _ = committed two ~at:150. (remember "confirmed") in
  let range : Masc.Memory_diff_projection.diff_range = Range_window Window_24h in
  let data () = read ~now:86500. range in
  check_total "future change before a selected change" None (data ());
  let _ = Result.get_ok (Store.compact_log three ~at:160.) in
  let path = Log_store.archive_path_of_log_path (log_path place) in
  let rewrite line =
    let module Change = Masc.Librarian_memory_change in
    match Change.of_json (Yojson.Safe.from_string line) with
    | Ok c when c.seq = 1 -> Change.to_json { c with at = 40. } |> Yojson.Safe.to_string
    | Ok _ | Error _ -> line
  in
  let lines = In_channel.with_open_bin path In_channel.input_lines in
  write_file path (String.concat "\n" (List.map rewrite lines) ^ "\n");
  let revised = data () in
  let open Yojson.Safe.Util in
  check string "diff still contains a contiguous sequence" "complete"
    (revised |> member "coverage" |> member "status" |> to_string);
  check_total "the selected segment contradicts the archive prefix" None revised
;;

let test_window_inconsistent_effects () =
  with_balance_store @@ fun place read ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let two, r2 = committed one ~at:202. (remember owner) in
  let prefix = file_bytes (log_path place) in
  let start = List.hd (String.split_on_char '\n' prefix) in
  let range = revisions r1.revision r1.revision in
  let check_missing label entries =
    let rows = List.map (fun c -> encoded (Log.Committed c)) entries in
    write_file (log_path place) (String.concat "\n" (start :: rows) ^ "\n");
    check_total label None (read range);
    write_file (log_path place) prefix
  in
  let lost = { r2 with effects = { r2.effects with added = [] } } in
  check_missing "latest addition missing from effects" [r1; lost];
  let touched = { lost with effects = {lost.effects with touched = [Types.memory_id (List.hd r1.effects.added)]} } in
  check_missing "a touch cannot replace a new snapshot ID" [r1; touched];
  let _, r3 = committed two ~at:203. (remember "third") in
  check_missing "intermediate addition after known empty start" [r1; touched; r3]
;;

let test_answer_window_effects compact () =
  with_balance_store @@ fun place read ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let one = if compact then Result.get_ok (Store.compact_log one ~at:201.5) |> fst else one in
  let prefix = file_bytes (log_path place) in
  let plan =
    answer_plan one ~at:202. ~working_state:Keep
      [Add {claim = owner; category = Types.Fact; basis = Types.Observed Types.Transcript;
            from_units = ["u1"]}]
  in
  let two, r2 = read_committed one ~at:202. plan in
  let range = revisions r1.revision r1.revision in
  check_total "verified answer" (Some 1) (read range);
  let touched = [Types.memory_id (List.hd r1.effects.added)] in
  let changed = { r2 with effects = {Effects.empty with touched} } in
  let original = file_bytes (log_path place) in
  let alter ?(replacement = changed) later =
    let rows = List.map (fun row -> encoded (Log.Committed row) ^ "\n") (replacement :: later) in
    write_file (log_path place) (prefix ^ String.concat "" rows)
  in
  let ghost = Types.observed ~claim:"not in this Keeper" ~category:Fact ~now:202.
      ~origin:{kind = Authored; trace_id = "never"} in
  let wrong_touch = { r2 with effects = { r2.effects with touched = [Types.memory_id ghost] } } in
  alter ~replacement:wrong_touch [];
  check_total "a missing reobservation cannot support an earlier count" None (read range);
  check_total "the current period cannot contain an impossible touch" None
    (read (revisions r1.revision r2.revision));
  alter [];
  check_total "answer contradicts the last snapshot change" None (read range);
  write_file (log_path place) original;
  let _, r3 = committed two ~at:203. (remember "third") in
  check_total "earlier stock survives two later writes" (Some 1) (read range);
  alter [r3];
  check_total "an empty origin cannot contain a leftover ID" None (read range);
  check_total "a wrong middle change cannot validate the whole range" None
    (read (revisions r1.revision r3.revision))
;;

let test_imported_window () =
  with_balance_store @@ fun place read ->
  let imported = with_clock_store (fun scratch ->
      let _, _ = committed (booted scratch) ~at:151. (remember "imported") in
      file_bytes (snapshot_path scratch)) in
  write_file (snapshot_path place) imported;
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let two, r2 = committed one ~at:202. (remember owner) in
  let _, r3 = committed two ~at:203. (remember "third") in
  check_total "the reconstructed prior includes the imported fact" (Some 2)
    (read (revisions r1.revision r1.revision));
  check_total "latest view after import" (Some 4) (read (revisions r2.revision r3.revision))
;;

let test_window_footer () =
  with_balance_store @@ fun place read ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let two, r2 = committed one ~at:202. (remember owner) in
  let range = revisions r1.revision r2.revision in
  let live = file_bytes (log_path place) in
  let compacted = Result.get_ok (Store.compact_log two ~at:203.) |> fst in
  let checkpoint = file_bytes (log_path place) in
  let path = Log_store.archive_path_of_log_path (log_path place) in
  let lines = In_channel.with_open_bin path In_channel.input_lines in
  let rec extend = function
    | `List [`String "librarian.coverage.v1" as kind; n; m; time; bad; damage; conflicts; `Int seq; folded] ->
      `List [kind; n; m; time; bad; damage; conflicts; `Int (seq + 3); folded]
    | `List [`String "librarian.coverage.v2" as kind; since; n; digest; base] ->
      `List [kind; since; n; digest; extend base]
    | _ -> fail "missing coverage"
  in
  let footer = List.hd (List.rev lines) in
  let prefix = List.rev (List.tl (List.rev lines)) in
  let rewrite rows = write_file path (String.concat "\n" rows ^ "\n") in
  rewrite (prefix @ [Yojson.Safe.to_string (extend (Yojson.Safe.from_string footer))]);
  let partial label =
    let open Yojson.Safe.Util in
    let response = read range in
    check_total label None response;
    check string "limited coverage" "partial"
      (response |> member "coverage" |> member "status" |> to_string);
    check int "both additions remain alongside the checkpoint" 2
      (response |> member "revisions" |> to_list
       |> List.fold_left (fun n row -> n + (row |> member "added" |> to_int)) 0)
  in
  partial "unwitnessed archive head";
  rewrite (footer :: lines);
  partial "two coverage rows";
  rewrite lines;
  check_total "one matching footer" (Some 2) (read range);
  write_file (log_path place) live;
  check_total "archive published before live rename" (Some 2) (read range);
  write_file (log_path place) checkpoint;
  let _ = committed compacted ~at:204. (remember "further change") in
  check_total "live can be ahead of cold" (Some 2) (read range)
;;

let test_window_undo_removal () =
  with_balance_store @@ fun place read ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let id = Types.memory_id (List.hd (Store.memory one).facts) in
  let _, r2 = committed one ~at:202. (Direct.Retract {id; reason = "no longer active"}) in
  check_total "add back a later withdrawal" (Some 1) (read (revisions r1.revision r1.revision));
  check_total "confirmed empty balance" (Some 0) (read (revisions r2.revision r2.revision))
;;

let test_compaction_preserves_contradiction () =
  with_balance_store @@ fun place read ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let _, r2 = committed one ~at:202. (remember owner) in
  let start = List.hd (String.split_on_char '\n' (file_bytes (log_path place))) in
  let wrong = { r2 with cause = r1.cause } in
  write_file (log_path place)
    (String.concat "\n" [start; encoded (Committed r1); encoded (Committed wrong); ""]);
  let range = revisions r1.revision r2.revision in
  check_total "direct command contradicts effects" None (read range);
  let compacted, _ = Result.get_ok (Store.compact_log (booted place) ~at:203.) in
  check_total "a compacted projection must not restore a rejected balance" None (read range);
  check bool "no invalid replay segment" true
    (Option.is_none (Masc.Librarian_formation_archive.previous_segment (Store.tail compacted)))
;;

let test_first_projection_row () =
  with_balance_store @@ fun place _ ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let two, r2 = committed one ~at:202. (remember owner) in
  (* Compaction may reject a headerless journal before reaching capture.
     Exercise capture itself against the exact on-disk rows. *)
  let capture first =
    let content = String.concat "\n" [encoded (Committed first); encoded (Committed r2); ""] in
    write_file (log_path place) content;
    match Masc.Librarian_formation_archive.capture ~current:(Store.memory two)
            ~log_path:(log_path place) ~expected_rows_end:(String.length content)
            ~expected_tail:(Log.Committed r2) with
    | Ok receipt -> Option.is_some receipt
    | Error detail -> fail detail
  in
  check bool "first command can be projected without a header" true (capture r1);
  check bool "check the first command in a headerless segment" false
    (capture { r1 with cause = r2.cause })
;;

let test_latest_answer variant () =
  with_balance_store @@ fun place read ->
  let path = log_path place in
  let one, first = committed (booted place) ~at:201. (remember port) in
  let prefix = file_bytes path in
  let add claim : Masc.Librarian_answer.op =
    Add {claim; category = Fact; basis = Observed Transcript; from_units = ["u1"]} in
  let plan = answer_plan one ~at:202. ~working_state:Keep [add owner; add "second addition"] in
  let _, latest = read_committed one ~at:202. plan in
  check int "two additions" 2 (List.length latest.effects.added);
  let range = revisions first.revision latest.revision in
  check_total "the original answer agrees" (Some 3) (read range);
  let wrong = match variant, latest.cause with
    | `Trace, Read details -> {latest with cause = Read {details with trace = "another request"}}
    | `Order, _ ->
      {latest with effects = {latest.effects with added = List.rev latest.effects.added}}
    | `Trace, _ -> fail "expected a read"
  in
  write_file path (prefix ^ encoded (Committed wrong) ^ "\n");
  check_total "compare the full answer with its image" None (read range);
  let checkpoint, _ = Result.get_ok (Store.compact_log (booted place) ~at:203.) in
  check bool "a contradicted projection cannot be retained" true
    (Option.is_none (Masc.Librarian_formation_archive.previous_segment (Store.tail checkpoint)))
;;

let test_trace_and_replacements later () =
  with_balance_store @@ fun place read ->
  let store = booted place in
  let opening = file_bytes (log_path place) in
  let trace = "  imported trace  " in
  let effects =
    match Direct.plan ~by:Effects.Keeper ~at:201. ~trace_id:trace
            (Store.memory store).facts (remember port) with
    | Writes plan -> plan.effects
    | _ -> fail "expected a write with an untrimmed trace"
  in
  let first, r1 =
    match Store.commit_direct store ~at:201. ~by:Effects.Keeper ~trace (remember port) effects with
    | Committed {store; line} -> store, line
    | _ -> fail "expected the untrimmed source to commit"
  in
  let prefix = file_bytes (log_path place) in
  let initial () = read (revisions r1.revision r1.revision) in
  let check_public_trace () =
    let module Diff = Masc.Librarian_history_diff in
    let store = booted place in
    let current = Store.memory store in
    let history = Result.get_ok (Masc.Librarian_archive.history (log_path place)) in
    let diff = Diff.project ~range:(Revisions (r1.revision, r1.revision))
        ~current:current.facts ~revision:current.revision history in
    let original (tick : Masc.Librarian_memory_change.t) = tick.seq = r1.seq in
    match diff.events, List.find_opt original diff.ticks with
    | [({source = Some origin; _}, _)], Some tick ->
      check string "event retains the public trace" (String.trim trace) origin.trace_id;
      check string "the replay input remains exact" trace tick.source.trace_id
    | _ -> fail "expected the original fact and tick"
  in
  check_public_trace ();
  check_total "original source" (Some 1) (initial ());
  let base = if later then first else (
    let base, _ = Result.get_ok (Store.compact_log first ~at:201.5) in
    check_total "archived source retains the exact trace" (Some 1) (initial ());
    base)
  in
  let two, r2 = committed base ~at:202. (remember owner) in
  let replace old claim =
    Direct.Supersede {old = Types.memory_id_of_claim old; claim; category = Constraint;
                      basis = Observed Transcript} in
  let three, _ = committed two ~at:203. (replace port "the port changed") in
  let four, last = committed three ~at:204. (replace "the port changed" owner) in
  let range = revisions r2.revision last.revision in
  check_total "replacement with a gain followed by one with a touch" (Some 1) (read range);
  if later then (
    check_total "replay uses the exact source before compaction" (Some 1) (initial ());
    let bytes = file_bytes (log_path place) in
    let n = String.length prefix in
    let suffix = String.sub bytes n (String.length bytes - n) in
    let changed = match r1.cause with
      | Direct fields -> {r1 with cause = Direct {fields with trace = String.trim trace}}
      | _ -> fail "expected a direct write"
    in
    write_file (log_path place) (opening ^ encoded (Committed changed) ^ "\n" ^ suffix);
    check_total "a differing live trace cannot use a trimmed replay" None (initial ());
    write_file (log_path place) bytes);
  let _ = Result.get_ok (Store.compact_log four ~at:205.) in
  check_total "both replacement shapes remain usable" (Some 1) (read range);
  check_total "the archived source witnesses the original request" (Some 1) (initial ());
  check_public_trace ()
;;

let test_source_across_capture kind () =
  with_balance_store @@ fun place read ->
  let path = log_path place in
  let store = booted place in
  let store = match kind with
    | `Gain -> store
    | `Touch | `Real_touch -> fst (committed store ~at:200.25 (remember port))
  in
  let prefix = file_bytes path in
  let trace = if kind = `Touch then "turn" else "  turn  " in
  let write = remember port in
  let effects = match Direct.plan ~by:Effects.Keeper ~at:201. ~trace_id:trace (Store.memory store).facts write with
    | Writes plan -> plan.effects
    | _ -> fail "expected an edit"
  in
  let first, row = match Store.commit_direct store ~at:201. ~by:Effects.Keeper ~trace write effects with
    | Committed {store; line} -> store, line
    | _ -> fail "commit"
  in
  let through = String.length (file_bytes path) in
  let two, _ = committed first ~at:202. (remember owner) in
  let _, _ = committed two ~at:203. (remember "later addition") in
  let range = revisions row.revision row.revision in
  check_total "exact original replay" (Some 1) (read range);
  if kind <> `Real_touch then (
    let bytes = file_bytes path in
    let suffix = String.sub bytes through (String.length bytes - through) in
    let changed = match row.cause with
      | Direct fields ->
        let trace = if kind = `Gain then " turn   " else " turn " in
        {row with cause = Direct {fields with trace}}
      | _ -> fail "expected the direct cause"
    in
    write_file path (prefix ^ encoded (Committed changed) ^ "\n" ^ suffix));
  let expected = if kind = `Real_touch then Some 1 else None in
  check_total "the original bytes are authoritative" expected (read range);
  let _ = Result.get_ok (Store.compact_log (booted place) ~at:204.) in
  check_total "compaction does not change the verdict" expected (read range)
;;

let test_archived_edits variant () =
  with_balance_store @@ fun place read ->
  let module Change = Masc.Librarian_memory_change in
  let one, first = committed (booted place) ~at:201. (remember port) in
  let id = Types.memory_id_of_claim port in
  let basis = Types.Derived [{rule_id = "route"; premise_ids = [id]}] in
  let two, _ = committed one ~at:202. (Direct.Remember {claim = "routing"; category = Lesson; basis}) in
  let three, lost = committed two ~at:203. (Direct.Retract {id; reason = "gone"}) in
  let latest, final = committed three ~at:204. (remember owner) in
  let _ = Result.get_ok (Store.compact_log latest ~at:205.) in
  let full = revisions first.revision final.revision and narrow = revisions final.revision final.revision in
  check_total "valid cold history" (Some 1) (read full);
  check_total "valid cold prefix" (Some 1) (read narrow);
  let path = Log_store.archive_path_of_log_path (log_path place) in
  let lines = In_channel.with_open_bin path In_channel.input_lines in
  let alter_loss (fact, reason) =
    match variant, (reason : Effects.removal) with
    | `Missing, Support_lost _ ->
      fact, Effects.Support_lost {missing = [Types.memory_id_of_claim "unrelated"]}
    | `Body, Support_lost _ -> {fact with Types.category = Constraint}, reason
    | `Primary, Retracted _ -> fact, Effects.Dropped {reason = "gone"}
    | (`Missing | `Body | `Primary | `Source | `Added | `Origin),
      (Support_lost _ | Dropped _ | Retracted _ | Molted _ | Merged_into _
      | Revised_into _ | Superseded_by _) -> fact, reason
  in
  let rewrite line =
    let encode c = Change.to_json c |> Yojson.Safe.to_string in
    match Change.of_json (Yojson.Safe.from_string line) with
    | Ok c when c.seq = first.seq && variant = `Origin ->
      encode {c with source = {c.source with trace_id = "another request"}}
    | Ok c when c.seq = first.seq && variant = `Added ->
      encode {c with added = List.map (fun (f : Types.fact) -> {f with category = Lesson}) c.added}
    | Ok c when c.seq = lost.seq && variant = `Source ->
      encode {c with source = {c.source with kind = Explicit_write}}
    | Ok c when c.seq = lost.seq -> encode {c with removed = List.map alter_loss c.removed}
    | Ok _ | Error _ -> line
  in
  let write lines = write_file path (String.concat "\n" lines ^ "\n") in
  write (List.map rewrite lines);
  let data = read full in
  let open Yojson.Safe.Util in
  check string "edits are still readable" "complete"
    (data |> member "coverage" |> member "status" |> to_string);
  check_total "a cold edit disagrees with the formation record" None data;
  check_total "a narrower request cannot hide the contradiction" None (read narrow);
  write lines;
  check_total "restored records" (Some 1) (read full)
;;

let test_support_evidence forged () =
  with_balance_store @@ fun place read ->
  let id = Types.memory_id_of_claim port in
  let one, first = committed (booted place) ~at:201. (remember port) in
  let basis = Types.Derived [{rule_id = "route"; premise_ids = [id]}] in
  let two, _ = committed one ~at:202. (Direct.Remember {claim = "routing"; category = Lesson; basis}) in
  let prefix = file_bytes (log_path place) in
  let empty, lost = committed two ~at:203. (Direct.Retract {id; reason = "gone"}) in
  let _, final = committed empty ~at:204. (remember owner) in
  let range = revisions first.revision final.revision in
  if forged then (
    let removed = List.map (function
      | fact, Effects.Support_lost _ ->
        fact, Effects.Support_lost {missing = [Types.memory_id_of_claim "unrelated"]}
      | other -> other) lost.effects.removed in
    let wrong = { lost with effects = {lost.effects with removed} } in
    write_file (log_path place)
      (prefix ^ encoded (Committed wrong) ^ "\n" ^ encoded (Committed final) ^ "\n"));
  let expected = if forged then None else Some 1 in
  check_total "live support witness" expected (read range);
  let compacted, _ = Result.get_ok (Store.compact_log (booted place) ~at:205.) in
  check bool "only validated support is retained" (not forged)
    (Option.is_some (Masc.Librarian_formation_archive.previous_segment (Store.tail compacted)));
  check_total "archived support witness" expected (read range)
;;

let test_inventory_before_adoption variant () =
  with_balance_store @@ fun place read ->
  let p = Types.memory_id_of_claim port and d = Types.memory_id_of_claim "routing" in
  let add claim premise =
    let basis = Types.Derived [{rule_id = "original"; premise_ids = [premise]}] in
    Direct.Remember {claim; category = Lesson; basis}
  in
  let base, _ = Result.get_ok (Store.compact_log (booted place) ~at:200.5) in
  let one, first = committed base ~at:201. (remember port) in
  let head = file_bytes (log_path place) in
  let two, again = committed one ~at:202. (remember port) in
  let modified = match variant with
    | `Duplicate | `Observation ->
      let row = if variant = `Duplicate then {again with effects = first.effects} else again in
      head ^ encoded (Committed row) ^ "\n"
    | `Real | `Omission | `Basis ->
      let three, _ = committed two ~at:203. (add "routing" p) in
      let four, _ = committed three ~at:204. (add "dependent" d) in
      let before = file_bytes (log_path place) in
      let _, gone = committed four ~at:205. (Direct.Retract {id = p; reason = "gone"}) in
      let alter ((f : Types.fact), r) =
        if variant = `Omission && f.claim = "dependent" then None
        else if variant = `Basis && Types.memory_id f = d then
          let absent = Types.memory_id_of_claim "never recorded" in
          let basis = Types.Derived [{rule_id = "original"; premise_ids = [p]};
                                     {rule_id = "invented"; premise_ids = [absent]}] in
          Some ({f with basis}, Effects.Support_lost {missing = List.sort String.compare [p; absent]})
        else Some (f, r)
      in
      let removed = List.filter_map alter gone.effects.removed in
      before ^ encoded (Committed {gone with effects = {gone.effects with removed}}) ^ "\n"
  in
  let changes = file_bytes (log_path place) in
  let external_image = { (Envelope.empty ~at:206. ~turn_log) with revision = 7 } in
  write_file (snapshot_path place) (Snapshot_codec.snapshot_bytes external_image);
  let adopted = Result.get_ok (adopt ~at:207. place (digest_of_file (snapshot_path place))) in
  let _, entry = committed adopted ~at:208. (remember owner) in
  let suffix from bytes =
    String.sub bytes (String.length from) (String.length bytes - String.length from) in
  let resume = suffix changes (file_bytes (log_path place)) in
  let range = revisions entry.revision entry.revision in
  write_file (log_path place) (modified ^ resume);
  let consistent = variant = `Real || variant = `Observation in
  let expected = if consistent then Some 1 else None in
  check_total "prior edits must be possible in sequence" expected (read range);
  let compacted, _ = Result.get_ok (Store.compact_log (booted place) ~at:209.) in
  check bool "only a consistent inventory is published" consistent
    (Option.is_some (Masc.Librarian_formation_archive.previous_segment (Store.tail compacted)));
  check_total "the checkpoint keeps the same evidence" expected (read range)
;;

let test_exact_pre_touch () =
  with_balance_store @@ fun place read ->
  let path = log_path place in
  let base, _ = Result.get_ok (Store.compact_log (booted place) ~at:200.5) in
  let prefix = file_bytes path in
  let one, first = committed base ~at:201. (remember port) in
  let _, again = committed one ~at:202. (remember port) in
  let range = revisions first.revision again.revision in
  check_total "matching prior fact" (Some 1) (read range);
  let fact = List.hd first.effects.added in
  let added = [{fact with last_seen = 201.25}] in
  let wrong = {first with effects = {first.effects with added}} in
  write_file path (prefix ^ encoded (Committed wrong) ^ "\n" ^ encoded (Committed again) ^ "\n");
  check_total "exact fact before reobservation" None (read range);
  let checkpoint, _ = Result.get_ok (Store.compact_log (booted place) ~at:203.) in
  check bool "preserve the contradiction" true
    (Option.is_none (Masc.Librarian_formation_archive.previous_segment (Store.tail checkpoint)));
  check_total "withhold the count after compaction" None (read range)
;;

let test_imported_support variant () =
  with_balance_store @@ fun place read ->
  let p = Types.memory_id_of_claim port in
  let d = Types.memory_id_of_claim "routing" in
  let e = Types.memory_id_of_claim "dependent" in
  let never = Types.memory_id_of_claim "not in this inventory" in
  let add fact rules =
    let rule i premise_ids : Types.derivation =
      {rule_id = "option-" ^ string_of_int i; premise_ids} in
    Direct.Remember {claim = fact; category = Lesson; basis = Derived (List.mapi rule rules)}
  in
  let three =
    match variant with
    | `Derived ->
      let b = Types.memory_id_of_claim "other observation" in
      let one, _ = committed (booted place) ~at:201. (remember "other observation") in
      let two, _ = committed one ~at:202. (add port [[d]; [b]]) in
      fst (committed two ~at:202.25 (add "routing" [[p]]))
    | `Real | `Missing | `Extra | `Circular | `Primary | `Late ->
      let one, _ = committed (booted place) ~at:201. (remember port) in
      let two, _ = committed one ~at:202. (add "routing" [[d]; [e]; [never]; [p]]) in
      fst (committed two ~at:202.25 (add "dependent" [[d]]))
  in
  let base, _ = Result.get_ok (Store.compact_log three ~at:202.5) in
  let prefix = file_bytes (log_path place) in
  let after, lost = committed base ~at:203. (Direct.Retract {id = p; reason = "gone"}) in
  let offset = String.length (file_bytes (log_path place)) in
  (* The earlier inventory could not already have held this later gain. *)
  let _, _ = committed after ~at:203.5 (remember "not in this inventory") in
  let external_image = { (Envelope.empty ~at:204. ~turn_log) with revision = 7 } in
  write_file (snapshot_path place) (Snapshot_codec.snapshot_bytes external_image);
  let adopted = Result.get_ok (adopt ~at:205. place (digest_of_file (snapshot_path place))) in
  let _, entry = committed adopted ~at:206. (remember owner) in
  let change ((fact : Types.fact), reason) =
    if Types.memory_id fact <> d then fact, reason
    else
      let loss missing = Effects.Support_lost {missing = List.sort String.compare missing} in
      let only premises = Types.Derived [{rule_id = "only"; premise_ids = premises}] in
      match variant with
      | `Real | `Derived -> fact, reason
      | `Late -> fact, loss [p; d; e]
      | `Missing -> fact, loss [p; d; never]
      | `Extra -> fact, loss [p; d; never; e; Types.memory_id_of_claim owner]
      | `Circular -> {fact with basis = only [e]}, loss [e]
      | `Primary ->
        {fact with basis = only [p]}, loss [p]
  in
  let removed = List.map change lost.effects.removed in
  let removed = match variant with
    | `Primary ->
      List.map (fun ((f : Types.fact), r) ->
        if Types.memory_id f = p then
          {f with basis = Derived [{rule_id = "loop"; premise_ids = [d]}]}, r
        else f, r) removed
    | `Real | `Derived | `Late | `Missing | `Extra | `Circular -> removed
  in
  let row = {lost with effects = {lost.effects with removed}} in
  let bytes = file_bytes (log_path place) in
  let suffix = String.sub bytes offset (String.length bytes - offset) in
  let consistent = variant = `Real || variant = `Derived in
  if not consistent then
    write_file (log_path place) (prefix ^ encoded (Committed row) ^ "\n" ^ suffix);
  let range = revisions entry.revision entry.revision in
  let expected = if consistent then Some 1 else None in
  check_total "prior evidence after a checkpoint and adoption" expected (read range);
  let compacted, _ = Result.get_ok (Store.compact_log (booted place) ~at:207.) in
  check bool "preserve only a consistent imported projection" consistent
    (Option.is_some (Masc.Librarian_formation_archive.previous_segment (Store.tail compacted)));
  check_total "prior evidence after a second compaction" expected (read range)
;;

let test_post_adoption_window () =
  with_balance_store @@ fun place read ->
  let id = Types.memory_id_of_claim port in
  let one, _ = committed (booted place) ~at:201. (remember port) in
  let basis = Types.Derived [{rule_id = "route"; premise_ids = [id]}] in
  let two, _ = committed one ~at:202. (Direct.Remember {claim = "routing"; category = Lesson; basis}) in
  let _, _ = committed two ~at:203. (Direct.Retract {id; reason = "gone"}) in
  let external_image = { (Envelope.empty ~at:204. ~turn_log) with revision = 5 } in
  write_file (snapshot_path place) (Snapshot_codec.snapshot_bytes external_image);
  let adopted = Result.get_ok (adopt ~at:205. place (digest_of_file (snapshot_path place))) in
  let latest, entry = committed adopted ~at:206. (remember owner) in
  let range = revisions entry.revision entry.revision in
  check_total "a prior loss cannot obscure a new inventory" (Some 1) (read range);
  check_total "the adoption itself still cuts the history" None
    (read (revisions 5 entry.revision));
  let checkpoint, _ = Result.get_ok (Store.compact_log latest ~at:207.) in
  check bool "the independent post-adoption segment is available" true
    (Option.is_some (Masc.Librarian_formation_archive.previous_segment (Store.tail checkpoint)));
  check_total "the new inventory survives compaction" (Some 1) (read range)
;;

let test_window_rejects_mismatch () =
  with_balance_store @@ fun place read ->
  let one, r1 = committed (booted place) ~at:201. (remember port) in
  let _, r2 = committed one ~at:202. (remember owner) in
  let range = revisions r1.revision r2.revision in
  let snap = file_bytes (snapshot_path place) and log = file_bytes (log_path place) in
  write_file (snapshot_path place) (" " ^ snap);
  check_total "matching revision with different bytes" None (read range);
  write_file (snapshot_path place) snap;
  let start = List.hd (String.split_on_char '\n' log) in
  let replace (entry : Log.commit) =
    write_file (log_path place)
      (String.concat "\n" [start; encoded (Committed r1); encoded (Committed entry); ""])
  in
  replace {r2 with seq = 3};
  check_total "later gap" None (read (revisions r1.revision r1.revision));
  replace {r2 with basis = r1.basis};
  check_total "unlinked predecessor" None (read range);
  replace {r2 with at = 200.};
  check_total "reversed clock" None (read range);
  write_file (log_path place) log;
  check_total "restored evidence" (Some 2) (read range);
  let _ = Result.get_ok (adopt ~at:203. place (digest_of_file (snapshot_path place))) in
  check_total "an adoption is not a witnessed delta" None (read range)
;;

let test_start_time () =
  with_clock_store @@ fun place ->
  let denied at =
    check string "clock refused" "store unwritable" (boot_text ~at place);
    check bool "no start row" false (Sys.file_exists (log_path place))
  in
  List.iter denied bad_times;
  check bool "no empty snapshot" false (Sys.file_exists (snapshot_path place));
  let held = Snapshot_codec.snapshot_bytes (Envelope.empty ~at:0. ~turn_log) in
  write_file (snapshot_path place) held;
  List.iter denied bad_times;
  check string "import intact" held (file_bytes (snapshot_path place));
  let store = booted ~at:0. place in
  let before = file_bytes (log_path place) in
  List.iter (fun at ->
    let restored = booted ~at place in
    check bool "restoring does not use the clock" true
      (Store.equal_tip (Store.tip store) (Store.tip restored))) bad_times;
  check string "no duplicate start" before (file_bytes (log_path place))
;;

let test_write_times () =
  with_clock_store @@ fun place ->
  let store = booted place in
  let before = file_bytes (log_path place) in
  let snapshot = file_bytes (snapshot_path place) in
  let write = remember port in
  let effects = plan store ~at:200.25 write in
  let fact = List.hd effects.added in
  let denied = function
    | Store.Not_a_snapshot (Not_encodable _) -> ()
    | _ -> fail "unexpected outcome for a timestamp outside the supported range"
  in
  let unchanged = answer_plan store ~at:201. ~working_state:Keep [] in
  List.iter (fun at ->
    denied (commit store ~at write effects);
    denied (Store.commit_read store ~at ~question ~slot:fast unchanged);
    let second = List.hd (plan store ~at:200.25 (remember owner)).added in
    let reject bad =
      denied (commit store ~at:201. write { effects with added = [ fact; bad ] })
    in
    reject { second with first_seen = at };
    reject { second with last_seen = at })
    bad_times;
  check string "no row or cursor movement" before (file_bytes (log_path place));
  check string "same snapshot" snapshot (file_bytes (snapshot_path place));
  let _, line = committed store ~at:253402300799.75 write in
  check int "first valid retry" 1 line.seq;
  let restarted = booted place in
  check (float 0.) "fraction preserved" 253402300799.75 (Store.memory restarted).updated_at
;;

let test_compact_and_adopt_times () =
  with_clock_store @@ fun place ->
  let store, _ = committed (booted place) ~at:202. (remember port) in
  let before = file_bytes (log_path place) in
  let observed = digest_of_file (snapshot_path place) in
  let archive = Log_store.archive_path_of_log_path (log_path place) in
  let segments = Masc.Librarian_formation_archive.directory_for_keepers_dir
      ~keepers_dir:place.memory_dir ~keeper_id in
  List.iter (fun at ->
    (match Store.compact_log store ~at with
     | Error Store_unwritable -> ()
     | _ -> fail "published an undated checkpoint");
    check bool "no archive" false (Sys.file_exists archive);
    check bool "no segment" false (Sys.file_exists segments);
    (match adopt ~at place observed with
     | Error (Not_adopted Store_unwritable) -> ()
     | _ -> fail "wrote an invalid adoption");
    check string "journal intact" before (file_bytes (log_path place))) bad_times;
  let compacted = Result.get_ok (Store.compact_log store ~at:203.) |> fst in
  let accepted = Result.get_ok (adopt ~at:204. place observed) in
  check bool "valid adoption advances the compacted journal" true
    (Store.log_end accepted > Store.log_end compacted)
;;

let test_strict_publish_legacy_replay () =
  with_clock_store @@ fun place ->
  let store = booted place in
  let bytes = file_bytes (snapshot_path place) in
  let before = file_bytes (log_path place) in
  let at = 1e18 in
  let write = remember port in
  let effects = plan store ~at write in
  let cause = Log.Direct { by = Keeper; trace = "turn"; write } in
  let expected =
    match Envelope.next ~previous:(Store.memory store) ~at cause effects with
    | Ok (Rewritten { bytes; _ }) -> bytes
    | _ -> fail "legacy replay bytes lost"
  in
  let line = Log.Committed
    { seq = 1; at; basis = Digest.digest_of_bytes bytes; after = Digest.digest_of_bytes expected
    ; revision = 2; cause; effects; turn_log; turn_log_offset = 0; covers_through = Before_first
    ; covered = mark; working_state = None }
  in
  let refused = function
    | Error (Log_store.Invalid_line _) -> ()
    | _ -> fail "direct journal publication accepted an unrenderable row"
  in
  let path = log_path place and at_end = String.length before in
  refused (Log_store.append ~path ~at_end line);
  refused (Log_store.rewrite_compacted ~path ~at_end line);
  check string "no raw mutation" before (file_bytes path);
  append_raw path (encoded line ^ "\n");
  let restored = booted place in
  check string "historic bytes replay identically" expected (file_bytes (snapshot_path place));
  check (list string) "historic fact accessible" [ port ] (claims (Store.memory restored));
  let _, next = committed restored ~at:202. (remember owner) in
  check int "old facts do not poison new writes" 2 next.seq
;;

let with_old_observations f =
  with_clock_store @@ fun place ->
  let old claim first_seen last_seen =
    let origin : Types.origin = { kind = Authored; trace_id = "before" } in
    { (Types.observed ~claim ~category:Types.Constraint ~now:100. ~origin) with first_seen; last_seen }
  in
  let facts = [ old port (-50.) (-45.); old owner (-30.) (-10.) ] in
  let snapshot =
    { (Envelope.empty ~at:100. ~turn_log) with facts
    ; change = { added = facts; removed = []; retained = 0; invalidated = [] } }
  in
  let bytes = Snapshot_codec.snapshot_bytes snapshot in
  write_file (snapshot_path place) bytes;
  let store = booted place in
  let line = f place store in
  let expected = file_bytes (snapshot_path place) in
  write_file (snapshot_path place) bytes;
  let restored = booted place in
  check string "inherited times replay exactly" expected (file_bytes (snapshot_path place));
  check int "replayed revision" (line : Log.commit).revision (Store.memory restored).revision
;;

let test_supersede_inherits_only_from_snapshot () =
  with_old_observations @@ fun place store ->
  let at = 201. in
  let old = Types.memory_id_of_claim port in
  let write = Direct.Supersede
      { old; claim = "the port changed"; category = Constraint; basis = Observed Transcript } in
  let effects = plan store ~at write in
  let before = file_bytes (log_path place) in
  let successor = List.hd effects.added in
  let original, why = List.hd effects.removed in
  let refused effects =
    match commit store ~at write effects with
    | Not_a_snapshot (Not_encodable _) -> ()
    | _ -> fail "invalid successor time was accepted"
  in
  refused { effects with added = [ { successor with last_seen = original.last_seen } ] };
  refused { effects with
    added = [ { successor with first_seen = -15. } ]
  ; removed = [ { original with first_seen = -15. }, why ] };
  refused { effects with removed = [original, Superseded_by old] };
  let same = Direct.Supersede
      { old; claim = original.claim; category = Constraint; basis = Observed Transcript } in
  (match commit store ~at same
           { effects with added = [{ successor with claim = original.claim }]
           ; removed = [original, Superseded_by old] } with
   | Not_a_snapshot (Not_encodable _) -> ()
   | _ -> fail "an observation was inherited from the successor itself");
  check string "no journal side effect" before (file_bytes (log_path place));
  let _, line = committed store ~at write in
  let successor = List.hd line.effects.added in
  check (float 0.) "old first observation" (-50.) successor.first_seen;
  check (float 0.) "fresh last observation" at successor.last_seen;
  let raw = Filename.concat place.memory_dir "other.jsonl" in
  (match Log_store.append ~path:raw ~at_end:0 (Committed line) with
   | Error (Invalid_line _) -> ()
   | _ -> fail "an unsupported inheritance needs the held facts");
  line
;;

let test_answer_inherits_the_right_span () =
  let replacement from_units : Answer.new_fact =
    { claim = "new statement"; category = Constraint; basis = Observed Transcript; from_units }
  in
  let exercise op first last =
    with_old_observations @@ fun place store ->
    let at = 202. in
    let facts = (Store.memory store).facts in
    let memory = List.mapi (fun i fact -> "m" ^ string_of_int (i + 1), Types.memory_id fact) facts in
    let question = { question with shown = Range { memory; units = ["u1", reach.line] } } in
    let plan = Plan.of_answer ~keeper:keeper_id ~shown:(Read question.shown) ~facts
        ~removed_since:[] ~at ~trace_id:question.trace { question = question.id; ops = [op]; working_state = Keep } in
    let added = List.hd plan.effects.added in
    let try_effects effects =
      Store.commit_read store ~at ~question ~slot:fast { plan with effects }
    in
    let reject effects =
      match try_effects effects with
      | Not_a_snapshot (Not_encodable _) -> ()
      | _ -> fail "a different observation entered the journal"
    in
    let before = file_bytes (log_path place) in
    reject { plan.effects with added = [{ added with first_seen = -30. }] };
    reject { plan.effects with added = [{ added with last_seen = -45. }];
      sources = [ Types.memory_id added, [ reach.line ] ] };
    let alone = { question with shown = Item_alone { units = ["u1", reach.line] } } in
    (match Store.commit_read store ~at ~question:alone ~slot:fast plan with
     | Not_a_snapshot (Facts_inconsistent _) -> ()
     | _ -> fail "the read hid memory but the plan saw it");
    let alone_plan = { plan with working_state = Alone Untouched } in
    (match Store.commit_read store ~at ~question ~slot:fast alone_plan with
     | Not_a_snapshot (Facts_inconsistent _) -> ()
     | _ -> fail "the read showed memory but the plan hid it");
    (match Store.commit_read store ~at ~question:alone ~slot:fast alone_plan with
     | Not_a_snapshot (Not_encodable _) -> ()
     | _ -> fail "an item alone cannot inherit a hidden observation");
    check string "no move for an unproven time" before (file_bytes (log_path place));
    match try_effects plan.effects with
    | Committed { line; _ } ->
      let successor = List.hd line.effects.added in
      check (float 0.) "earliest" first successor.first_seen;
      check (float 0.) "last observation" last successor.last_seen;
      line
    | _ -> fail "a historical revision was refused"
  in
  exercise (Merge { refs = ["m2";"m1"]; into = replacement [] }) (-50.) (-10.);
  exercise (Merge { refs = ["m1";"m2"]; into = replacement ["u1"] }) (-50.) 202.;
  exercise (Revise { ref_ = "m1"; into = replacement [] }) (-50.) (-45.)
;;

let test_no_revision_wrap () =
  let place = started_place () in
  let empty = Envelope.empty ~at:10.0 ~turn_log in
  let prior = { empty with revision = Int.max_int - 1 } in
  write_file (snapshot_path place) (Snapshot_codec.snapshot_bytes prior);
  let _, line = committed (booted place) ~at:201.0 (remember port) in
  check int "last representable revision" Int.max_int line.revision;
  (* Exercise replay of the highest revision before the next write. *)
  write_file (snapshot_path place) (Snapshot_codec.snapshot_bytes prior);
  let store = booted place in
  let snapshot = file_bytes (snapshot_path place) in
  check int "replayed" Int.max_int (Store.memory store).revision;
  let log = file_bytes (log_path place) in
  let write = remember owner in
  (match commit store ~at:202.0 write (plan store ~at:202.0 write) with
   | Not_a_snapshot Revision_exhausted -> ()
   | _ -> fail "wrapped a revision on disk");
  check string "no broken line" log (file_bytes (log_path place));
  let _, same =
    read_committed store ~at:203.0 (answer_plan store ~at:203.0 ~working_state:Keep [])
  in
  check int "a read can still move" reach.turn_log_offset same.turn_log_offset;
  check int "same revision" Int.max_int same.revision;
  check string "same snapshot" snapshot (file_bytes (snapshot_path place));
  check string "boot after a refused write" "booted" (boot_text place)
;;

let test_no_sequence_wrap () =
  let place = started_place () in
  let _, first = committed (booted place) ~at:201.0 (remember port) in
  append_raw (log_path place) (encoded (Log.Committed { first with seq = Int.max_int - 1 }) ^ "
");
  let store, last = committed (booted place) ~at:202.0 (remember owner) in
  check int "last representable commit" Int.max_int last.seq;
  let log = file_bytes (log_path place) in
  let snapshot = file_bytes (snapshot_path place) in
  let write = remember "read the changelog" in
  (match commit store ~at:203.0 write (plan store ~at:203.0 write) with
   | Stopped Store_unwritable -> ()
   | _ -> fail "wrapped a commit number on disk");
  check string "no extra line" log (file_bytes (log_path place));
  check string "the snapshot was not rewritten" snapshot (file_bytes (snapshot_path place));
  check string "the last commit remains usable" "booted" (boot_text place)
;;

let test_accepted_cursor_cannot_pass_twice () =
  let place = started_place () in
  let initial = booted place in
  let plan store = answer_plan store ~at:201.0 ~working_state:Keep [] in
  let store, _ = read_committed initial ~at:201.0 (plan initial) in
  let log = file_bytes (log_path place) in
  (match Store.commit_read store ~at:202.0 ~question ~slot:fast (plan store) with
   | Stopped Store_unwritable -> ()
   | _ -> fail "passed the same complete row twice");
  let reject hole reach =
    match Store.commit_skip store ~at:203.0 ~hole reach with
    | Error Store_unwritable -> ()
    | _ -> fail "accepted a hole unrelated to this movement"
  in
  reject (Content_missing []) reach;
  let next = { reach with line = 120; turn_log_offset = 240 } in
  reject (Line_unreadable { offset = 121; sha = Digest.digest_of_bytes "bad" }) next;
  reject (Unknown_span { before = mark; after = mark }) next;
  reject (Position_lost { offset = 120; length = 0 }) next;
  let start : Turn_store.start = { id = turn_log; at = 203.0; mark } in
  (match Store.commit_restart store ~at:204.0 ~hole:(Content_missing []) ~start with
   | Error Store_unwritable -> ()
   | _ -> fail "a content hole is no reason to start over");
  check string "all refusals leave the journal alone" log (file_bytes (log_path place));
  let item = { next with within = Item { store = Chat; at = 64 }; turn_log_offset = 120 } in
  let pass store reach =
    match Store.commit_skip store ~at:205.0 ~hole:(Operator_skipped { by = "keeper"; missing = [] }) reach with
    | Ok { store; _ } -> store
    | Error _ -> fail "a genuinely new endpoint was refused"
  in
  let store = pass store item in
  (match Store.commit_skip store ~at:206.0 ~hole:(Content_missing []) item with
   | Error Store_unwritable -> ()
   | _ -> fail "passed the same item twice");
  let store = pass store { item with within = Item { store = Chat; at = 72 } } in
  let finished = pass store next in
  check string "the final cursor survives reboot" (encoded (Store.tail finished))
    (encoded (Store.tail (booted place)))
;;

let () =
  run "librarian_store"
    [ ( "first boot"
      , [ test_case "a Keeper without a snapshot" `Quick test_first_boot_without_a_snapshot
        ; test_case "a Keeper with a snapshot" `Quick test_first_boot_with_a_snapshot
        ; test_case "what cannot start" `Quick test_first_boot_that_cannot_start
        ; test_case "twice" `Quick test_boot_twice
        ] )
    ; ( "commit"
      , [ test_case "commits chain" `Quick test_commits_chain
        ; test_case "dangling journal" `Quick test_dangling_journal_is_not_absence
        ; test_case "a visible commit needs sync" `Quick test_visible_commit_requires_confirmation
        ; test_case "an ambiguous append" `Quick test_uncertain_append_belongs_to_one_slot
        ; test_case "lost append and snapshot confirmations" `Quick test_two_interrupted_publications
        ; test_case "an uncertain checkpoint" `Quick test_checkpoint_lost_acknowledgement
        ; test_case "inconsistent row" `Quick test_inconsistent_row
        ; test_case "invalid snapshots cannot commit" `Quick test_undecodable_snapshot_is_never_committed
        ; test_case "start time and restore" `Quick test_start_time
        ; test_case "row and each addition" `Quick test_write_times
        ; test_case "clock before checkpoint or adoption" `Quick test_compact_and_adopt_times
        ; test_case "strict publication and legacy replay" `Quick test_strict_publish_legacy_replay
        ; test_case "only the held fact can transfer its insertion time" `Quick
            test_supersede_inherits_only_from_snapshot
        ; test_case "answer inherits exact first and last observations" `Quick
            test_answer_inherits_the_right_span
        ; test_case "no revision wrap" `Quick test_no_revision_wrap
        ; test_case "no sequence wrap" `Quick test_no_sequence_wrap
        ; test_case "a cursor cannot pass twice" `Quick test_accepted_cursor_cannot_pass_twice
        ; test_case "personal evidence survives replay" `Quick test_personal_evidence_survives_replay
        ; test_case "effects that make no snapshot" `Quick test_effects_that_make_no_snapshot
        ; test_case "same-length predecessor replacement" `Quick test_a_replaced_predecessor_refuses_an_append
        ; test_case "the log moved under the store" `Quick test_log_moved_under_the_store
        ] )
    ; ( "reading"
      , [ test_case "an answer moves reading" `Quick test_an_answer_moves_reading
        ; test_case "an answer that changes no fact" `Quick test_an_answer_that_changes_no_fact
        ; test_case "a skip moves reading only" `Quick test_a_skip_moves_reading_only
        ; test_case "a history clear ends the working state" `Quick
            test_a_clear_ends_the_working_state
        ; test_case "a restart reads the new file from its first line" `Quick
            test_a_restart_reads_the_new_file_from_its_first_line
        ] )
    ; ( "recovery"
      , [ test_case "a snapshot one line behind" `Quick test_snapshot_one_line_behind
        ; test_case "a matching hash also needs the named revision" `Quick
            test_a_matching_hash_also_needs_the_named_revision
        ; test_case "a snapshot changed from outside" `Quick test_snapshot_changed_from_outside
        ; test_case "a line that does not make its snapshot" `Quick
            test_a_line_that_does_not_make_its_snapshot
        ; test_case "files that cannot be read" `Quick test_files_that_cannot_be_read
        ] )
    ; ( "window"
      , [ test_case "recorded endpoint across compaction" `Quick test_window_end
        ; test_case "rewrite before a stable tail" `Quick (test_unchanged_tail `Live)
        ; test_case "rewrite behind a checkpoint" `Quick (test_unchanged_tail `Checkpoint)
        ; test_case "rewrite after adoption" `Quick (test_unchanged_tail `After_adoption)
        ; test_case "same image preserves evidence" `Quick (test_unchanged_tail `Repeated_image)
        ; test_case "different image starts fresh" `Quick (test_unchanged_tail `New_image)
        ; test_case "prefix timestamps before the selected range" `Quick test_window_prefix
        ; test_case "snapshot disagrees with effects" `Quick test_window_inconsistent_effects
        ; test_case "answer effects need independent evidence" `Quick (test_answer_window_effects false)
        ; test_case "same evidence after compaction" `Quick (test_answer_window_effects true)
        ; test_case "an imported initial snapshot" `Quick test_imported_window
        ; test_case "archive footer is part of the evidence" `Quick test_window_footer
        ; test_case "past withdrawals and an empty count" `Quick test_window_undo_removal
        ; test_case "rejected effects stay rejected after compaction" `Quick
            test_compaction_preserves_contradiction
        ; test_case "the first direct command matters" `Quick test_first_projection_row
        ; test_case "support evidence survives compaction" `Quick (test_support_evidence false)
        ; test_case "a false missing premise cannot be archived" `Quick (test_support_evidence true)
        ; test_case "cold missing premise" `Quick (test_archived_edits `Missing)
        ; test_case "stored trace and two kinds of supersession" `Quick (test_trace_and_replacements false)
        ; test_case "untrimmed source at a past boundary" `Quick (test_trace_and_replacements true)
        ; test_case "altered gain trace across capture" `Quick (test_source_across_capture `Gain)
        ; test_case "altered touch trace across capture" `Quick (test_source_across_capture `Touch)
        ; test_case "original touch trace across capture" `Quick (test_source_across_capture `Real_touch)
        ; test_case "answer order in the image" `Quick (test_latest_answer `Order)
        ; test_case "answer trace in the image" `Quick (test_latest_answer `Trace)
        ; test_case "cold withdrawal payload" `Quick (test_archived_edits `Body)
        ; test_case "cold retraction reason" `Quick (test_archived_edits `Primary)
        ; test_case "cold source kind" `Quick (test_archived_edits `Source)
        ; test_case "cold addition payload" `Quick (test_archived_edits `Added)
        ; test_case "cold source conflicts with origin" `Quick (test_archived_edits `Origin)
        ; test_case "support loss before a new inventory" `Quick test_post_adoption_window
        ; test_case "latest image witnesses the old fact" `Quick test_exact_pre_touch
        ; test_case "ordinary edits before adoption" `Quick (test_inventory_before_adoption `Real)
        ; test_case "ordinary reobservation before adoption" `Quick (test_inventory_before_adoption `Observation)
        ; test_case "duplicate gains before adoption" `Quick (test_inventory_before_adoption `Duplicate)
        ; test_case "missing transitive withdrawal" `Quick (test_inventory_before_adoption `Omission)
        ; test_case "changed derivation on withdrawal" `Quick (test_inventory_before_adoption `Basis)
        ; test_case "grounded pre-adoption cycles" `Quick (test_imported_support `Real)
        ; test_case "explicitly withdrawn derivative" `Quick (test_imported_support `Derived)
        ; test_case "later gain cannot ground a prior loss" `Quick (test_imported_support `Late)
        ; test_case "omitted pre-adoption premise" `Quick (test_imported_support `Missing)
        ; test_case "unrelated pre-adoption premise" `Quick (test_imported_support `Extra)
        ; test_case "pre-adoption cycle" `Quick (test_imported_support `Circular)
        ; test_case "cycle through an explicit retraction" `Quick (test_imported_support `Primary)
        ; test_case "inconsistent snapshot or successor" `Quick test_window_rejects_mismatch
        ] )
    ; ( "adopt"
      , [ test_case "a diverged snapshot" `Quick test_adopt_a_diverged_snapshot
        ; test_case "restoring the old basis cannot replay an adoption" `Quick test_old_basis_after_adoption
        ; test_case "the visible journal changed" `Quick test_adopt_live_replacement
        ; test_case "journal disappeared while ready" `Quick test_missing_while_live
        ; test_case "what is refused" `Quick test_adopt_refuses
        ; test_case "a snapshot whose read fails" `Quick test_a_snapshot_whose_read_fails
        ; test_case "after a last line that does not decode" `Quick
            test_adopt_after_an_unreadable_tail
        ] )
    ; ( "quarantine"
      , [ test_case "the journal goes on with no Memory" `Quick test_quarantine_keeps_the_journal
        ; test_case "after a last line that does not decode" `Quick
            test_quarantine_after_an_unreadable_tail
        ; test_case "before the first boot" `Quick test_quarantine_before_the_first_boot
        ; test_case "cut short, it is done again" `Quick test_quarantine_cut_short_is_done_again
        ; test_case "a journal that takes no line stops this Memory alone" `Quick
            test_quarantine_leaves_a_snapshot_to_adopt
        ] )
    ]
;;
