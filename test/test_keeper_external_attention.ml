module A = Masc.Keeper_external_attention

let record ~base_path item =
  A.For_testing.record_with_clock ~now:(fun () -> item.A.received_at) ~base_path item


let rec remove_tree path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path
    end
    else Sys.remove path

let temp_base_path prefix =
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let discord_surface ?thread_id ?parent_channel_id channel_id =
  A.Discord
    {
      guild_id = Some "guild-1";
      channel_id;
      channel_name = None;
      parent_channel_id;
      thread_id;
    }

let conversation ?(surface = discord_surface "chan-1") id =
  { A.conversation_id = id; surface }

let external_message ?(surface = discord_surface "chan-1") message_id =
  { A.surface = surface; message_id; reply_to_message_id = None }

let item ?(dedupe_key = "discord:chan-1:msg-1") ?(keeper_name = "alpha")
    ?(conversation = conversation "discord:guild-1:chan-1")
    ?external_message ?(urgency = A.Mention) ?(received_at = 10.0)
    ?(preview = "@alpha check this") () =
  {
    A.event_id = A.event_id_of_dedupe_key dedupe_key;
    dedupe_key;
    keeper_name;
    conversation;
    external_message;
    source_label = "discord";
    actor =
      {
        actor_id = Some "user-1";
        display_name = Some "Alex";
        authority = Masc.Keeper_chat_store.External;
        account = None;
      };
    urgency;
    content_preview = preview;
    content_ref = None;
    received_at;
    metadata = [ ("fixture", "yes") ];
    attachments = None;
  }

let check_roundtrip name encode decode value =
  match decode (encode value) with
  | Ok decoded -> Alcotest.(check bool) name true (decoded = value)
  | Error detail -> Alcotest.failf "%s decode failed: %s" name detail

let test_json_roundtrip () =
  let thread_surface =
    discord_surface ~thread_id:"thread-1" ~parent_channel_id:"chan-parent"
      "thread-1"
  in
  let conv = conversation ~surface:thread_surface "discord:guild-1:thread-1" in
  let msg = external_message ~surface:thread_surface "msg-1" in
  let att = item ~conversation:conv ~external_message:msg () in
  check_roundtrip "surface" A.surface_ref_to_json A.surface_ref_of_json
    thread_surface;
  check_roundtrip "conversation" A.conversation_ref_to_json
    A.conversation_ref_of_json conv;
  check_roundtrip "external message" A.external_message_ref_to_json
    A.external_message_ref_of_json msg;
  check_roundtrip "item" A.item_to_json A.item_of_json att;
  check_roundtrip "recorded event" A.event_to_json A.event_of_json
    (A.Recorded att)

(* The files of a message keep their own shape: an item from before they were
   listed reads as not listing them, not as a message without files. *)
let test_attachments_roundtrip () =
  let files =
    { (item ()) with
      A.attachments =
        Some
          [ A.attachment ~name:(Some "cat.png") ~media_type:(Some "image/png") ~bytes:(Some 68)
            |> A.with_file_id "123";
            A.attachment ~name:None ~media_type:None ~bytes:None ] }
  in
  Alcotest.(check (option int)) "a size below zero is unknown" None
    (A.attachment ~name:None ~media_type:None ~bytes:(Some (-1))).A.bytes;
  check_roundtrip "listed files" A.item_to_json A.item_of_json files;
  check_roundtrip "no files" A.item_to_json A.item_of_json
    { (item ()) with A.attachments = Some [] };
  let without_field =
    match A.item_to_json (item ()) with
    | `Assoc fields -> `Assoc (List.remove_assoc "attachments" fields)
    | json -> json
  in
  Alcotest.(check bool) "an older item lists no files" true
    (Result.map (fun (decoded : A.item) -> decoded.attachments) (A.item_of_json without_field)
     = Ok None);
  let with_attachments value =
    match A.item_to_json (item ()) with
    | `Assoc fields -> `Assoc (("attachments", value) :: List.remove_assoc "attachments" fields)
    | json -> json
  in
  List.iter
    (fun (label, value) ->
      Alcotest.(check bool) label true (Result.is_error (A.item_of_json (with_attachments value))))
    [ ("a list is required", `String "cat.png");
      ("an object per file", `List [ `String "cat.png" ]);
      ("a name is a string", `List [ `Assoc [ ("name", `Int 1) ] ]);
      ("a size is not negative", `List [ `Assoc [ ("bytes", `Int (-1)) ] ]) ]

let with_temp_base name f =
  let base_path = temp_base_path name in
  Fun.protect
    ~finally:(fun () -> try remove_tree base_path with _ -> ())
    (fun () -> f base_path)

let test_mentions_are_admitted_once () =
  with_temp_base "attention-authored-" @@ fun base_path ->
  let message = item ~preview:"안녕 @alpha\n\n@caption\n[file] @filename" () in
  let names item = List.map Masc.Keeper_identity.Keeper_id.to_string (A.authored_mentions item) in
  Alcotest.(check (list string)) "no inference from a legacy display body" [] (names message);
  let invalid = { message with metadata = [ "authored_mentions", {|["alpha",false]|} ] } in
  Alcotest.(check (list string)) "invalid records cannot supply a partial address" [] (names invalid);
  let first =
    { message with metadata = ("authored_mentions", "[\"intruder\"]") :: message.metadata }
  in
  let ambiguous = { first with metadata = first.metadata @ first.metadata } in
  Alcotest.(check (list string)) "ambiguous mention records" [] (names ambiguous);
  Alcotest.(check bool) "record authored and visible text together" true
    (A.record ~base_path ~authored_text:"안녕 @alpha @alpha" first = `Recorded);
  (match A.record ~base_path ~authored_text:"@someone_else" message with
   | `Duplicate _ -> ()
   | `Recorded | `Error _ -> Alcotest.fail "expected duplicate acknowledgement");
  match A.recorded_items_by_event_ids ~base_path ~keeper_name:message.keeper_name
          ~event_ids:[message.event_id] with
  | Ok [_, original] ->
    Alcotest.(check (list string)) "reading again keeps the original mention set"
      ["alpha"] (names original);
    Alcotest.(check string) "display text stays intact" message.content_preview original.content_preview
  | Ok _ | Error _ -> Alcotest.fail "the original event was not recovered"

let test_discord_ambient_activity () =
  with_temp_base "discord-ambient-activity" @@ fun base_path ->
  let message = item ~external_message:(external_message "msg-1") ~urgency:A.Ambient () in
  Alcotest.(check bool) "message retained" true (A.record ~base_path message = `Recorded);
  let module Activity = Masc.External_activity in
  let readers = Option.to_list (Activity.keeper message.keeper_name) in
  match Activity.page ~base_path ~readers ~before:None with
  | Error _ -> Alcotest.fail "could not read activity"
  | Ok page ->
      let open Yojson.Safe.Util in
      let rows = page |> member "entries" |> to_list in
      Alcotest.(check int) "one observation" 1 (List.length rows);
      let row = List.hd rows in
      Alcotest.(check string) "observed channel" "discord" (member "service" row |> to_string);
      Alcotest.(check string) "originating server" "guild-1" (member "tenant_id" row |> to_string);
      Alcotest.(check string) "no claim that the Keeper replied" "ambient" (member "kind" row |> to_string);
      Alcotest.(check bool) "omit private text" true (member "content" row = `Null)

let test_account_requires_matching_origin () =
  with_temp_base "keeper-external-attention-account" @@ fun base_path ->
  let user_id = "900000000000000001" in
  let reference = Option.get (Masc.Connector_account_ref.discord_user user_id) in
  let account = Some (A.Account_of_original_message reference) in
  let message = external_message "msg-1" in
  let att = item ~external_message:message () in
  let att = { att with actor = { att.actor with actor_id = Some user_id; account } } in
  check_roundtrip "proven account" A.item_to_json A.item_of_json att;
  Alcotest.(check bool) "original proof can supply the account" true
    (A.original_message_account att = Some reference);
  let older = { att with actor = { att.actor with
    account = Some (A.Account_without_original_proof reference) } } in
  check_roundtrip "older account without proof of original authorship" A.item_to_json A.item_of_json older;
  Alcotest.(check bool) "older observation cannot supply original proof" true
    (Option.is_none (A.original_message_account older));
  (match record ~base_path att with
   | `Recorded -> ()
   | `Duplicate _ -> Alcotest.fail "the first account evidence was already recorded"
   | `Error detail -> Alcotest.fail detail);
  (match A.load_events_result ~base_path ~keeper_name:att.keeper_name with
   | Ok events ->
     let accounts = List.map (fun (A.Recorded row) -> A.original_message_account row) events in
     Alcotest.(check bool) "original proof survives a strict store read" true
       (accounts = [ Some reference ])
   | Error error -> Alcotest.fail (A.read_error_to_string error));
  let mismatched_actor = { att with actor = { att.actor with actor_id = Some "900000000000000002" } } in
  let wrong_surface = { message with surface = discord_surface "other-channel" } in
  List.iter
    (fun (reason, row) ->
      Alcotest.(check bool) (reason ^ " rejected by decoder") true
        (Result.is_error (A.item_of_json (A.item_to_json row)));
      match A.record ~base_path row with
      | `Error _ -> ()
      | _ -> Alcotest.failf "%s accepted by writer" reason)
    [ "different actor", mismatched_actor
    ; "missing original message", { att with external_message = None }
    ; "different message surface", { att with external_message = Some wrong_surface }
    ]
;;

let write_file path contents =
  Fs_compat.mkdir_p (Filename.dirname path);
  let channel = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr channel)
    (fun () -> output_string channel contents)
;;

let test_first_admission_returns_the_decoded_original () =
  with_temp_base "original-decoded-" @@ fun base_path ->
  let slack thread_ts =
    A.Slack { team_id = Some "T1"; channel_id = "C1"; channel_name = None; thread_ts }
  in
  let surface = slack (Some " ") in
  let incoming =
    item ~dedupe_key:"slack:C1:123.456"
      ~conversation:(conversation ~surface "slack:C1")
      ~external_message:(external_message ~surface "123.456") ()
  in
  let incoming =
    { incoming with source_label = "slack"; actor = { incoming.actor with display_name = Some "" } }
  in
  let first =
    match A.record_original ~base_path incoming with
    | Ok (`Recorded original) -> original
    | Ok (`Duplicate _) -> Alcotest.fail "first event was already present"
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check (option string)) "blank display name" None first.actor.display_name;
  Alcotest.(check bool) "no blank thread on first delivery" true
    (first.conversation.surface = slack None);
  Alcotest.(check bool) "confirmation returns the first delivery" true
    (A.confirm_original ~base_path ~keeper_name:incoming.keeper_name ~event_id:incoming.event_id
     = Ok (Some first));
  Alcotest.(check bool) "duplicate returns the first delivery" true
    (A.record_original ~base_path incoming = Ok (`Duplicate first))
;;

let test_original_admission_across_the_tail () =
  with_temp_base "original-admission-" @@ fun base_path ->
  let first = item ~preview:"first @alpha" () in
  let keeper_name = first.keeper_name in
  let confirm () = A.confirm_original ~base_path ~keeper_name ~event_id:first.event_id in
  Alcotest.(check bool) "lookup never admits a new event" true (confirm () = Ok None);
  let commit value =
    match A.record_original ~base_path ~authored_text:value.A.content_preview value with
    | Ok result -> result
    | Error detail -> Alcotest.fail detail
  in
  let admitted = match commit first with
    | `Recorded value -> value
    | `Duplicate _ -> Alcotest.fail "first event was already present" in
  let later = item ~dedupe_key:"another" ~preview:(String.make (2 * A.dedup_window_bytes) 'x') () in
  ignore (commit later);
  let path = A.attention_path ~base_path ~keeper_name in
  let before = Fs_compat.load_file path in
  Alcotest.(check bool) "a control retry finds the original" true (confirm () = Ok (Some admitted));
  let edited = { first with content_preview = "edited @beta" } in
  Alcotest.(check bool) "replay returns the original including its timestamp" true
    (commit edited = `Duplicate admitted);
  Alcotest.(check bool) "no new attention row" true (String.equal before (Fs_compat.load_file path));
  (* Older versions could write a second copy after the first left the tail. *)
  write_file path (before ^ Yojson.Safe.to_string (A.event_to_json (A.Recorded edited)) ^ "\n");
  Alcotest.(check bool) "legacy duplicate cannot replace the first writer" true
    (commit edited = `Duplicate admitted);
  let event_ids = [ later.event_id; first.event_id; "absent"; first.event_id ] in
  match A.recorded_items_by_event_ids ~base_path ~keeper_name ~event_ids with
  | Ok [_, last; _, original; _, repeated] ->
    Alcotest.(check bool) "request order, duplicates and original value" true
      (last.event_id = later.event_id && original = admitted && repeated = admitted)
  | Ok _ | Error _ -> Alcotest.fail "batch lookup lost an original"
;;

let test_original_index_requires_the_actual_bytes () =
  with_temp_base "attention-index-" @@ fun base_path ->
  let record = item ~preview:"first" () in
  let keeper_name = record.keeper_name in
  let path = A.attention_path ~base_path ~keeper_name in
  let row item = Yojson.Safe.to_string (A.event_to_json (A.Recorded item)) ^ "\n" in
  let first = row record in
  let original () = A.record_original ~base_path record in
  write_file path first;
  Alcotest.(check bool) "warm the lookup" true (original () = Ok (`Duplicate record));
  let changed = { record with content_preview = "other" } in
  let replacement = row changed in
  Alcotest.(check int) "same byte count" (String.length first) (String.length replacement);
  write_file path replacement;
  Alcotest.(check bool) "read changed row" true (original () = Ok (`Duplicate changed));
  let bad = Bytes.of_string replacement in
  Bytes.set bad 0 '!';
  List.iter (fun content ->
    write_file path content;
    Alcotest.(check bool) "an invalid log cannot admit a message" true (Result.is_error (original ()));
    Alcotest.(check string) "refusal leaves the exact log" content (Fs_compat.load_file path))
    [Bytes.to_string bad; replacement ^ "{"; replacement ^ "bad\n"];
  write_file path "";
  match original () with
  | Ok (`Recorded _) -> ()
  | Ok (`Duplicate _) | Error _ -> Alcotest.fail "old index survived truncation"
;;

let test_competing_originals () =
  with_temp_base "attention-competitors-" @@ fun base_path ->
  let submit text = A.record_original ~base_path ~authored_text:text (item ~preview:text ()) in
  let left, right = Eio_main.run (fun _ ->
      Eio.Fiber.pair (fun () -> submit "@first") (fun () -> submit "@second")) in
  match left, right with
  | Ok (`Recorded first), Ok (`Duplicate other)
  | Ok (`Duplicate other), Ok (`Recorded first) ->
    Alcotest.(check bool) "both callers observe the same original" true (first = other);
    Alcotest.(check bool) "exactly one durable event" true
      (A.load_events_result ~base_path ~keeper_name:first.keeper_name = Ok [A.Recorded first])
  | _ -> Alcotest.fail "expected one original and one duplicate"
;;

let test_unsupported_account_does_not_hide_stored_observations () =
  with_temp_base "keeper-external-attention-account-version" @@ fun base_path ->
  let first = item () in
  let encode ?proof account att =
    match A.item_to_json att with
    | `Assoc fields ->
      (match List.assoc_opt "actor" fields with
       | Some (`Assoc actor_fields) ->
         let proof_field = match proof with
           | None -> []
           | Some value -> [ "account_proof", `String value ]
         in
         let actor = `Assoc (("account", account) :: proof_field @ actor_fields) in
         `Assoc [ "event", `String "recorded"
                ; "item", `Assoc (("actor", actor) :: List.remove_assoc "actor" fields) ]
         |> Yojson.Safe.to_string
       | _ -> Alcotest.fail "fixture has no actor")
    | _ -> Alcotest.fail "fixture has no fields"
  in
  let second = item ~dedupe_key:"other-event" () in
  let user_id = "900000000000000001" in
  let known_account = Option.get (Masc.Connector_account_ref.discord_user user_id) in
  let third = item ~dedupe_key:"future-proof-event"
      ~external_message:(external_message "future-proof-message") () in
  let third = { third with actor = { third.actor with actor_id = Some user_id } } in
  let third_without_proof = { third with actor = { third.actor with
    account = Some (A.Account_without_original_proof known_account) } } in
  let unsupported_version = `Assoc [ "kind", `String "discord_user"; "version", `Int 2 ] in
  let unsupported_kind = `Assoc [ "kind", `String "future_user"; "version", `Int 1 ] in
  let path = A.attention_path ~base_path ~keeper_name:first.keeper_name in
  let original = String.concat "\n"
      [ encode unsupported_version first; encode unsupported_kind second
      ; encode ~proof:"discord_original_message_v2"
          (Masc.Connector_account_ref.to_json known_account) third
      ; "" ] in
  write_file path original;
  (match A.load_events_result ~base_path ~keeper_name:first.keeper_name with
   | Ok events ->
     Alcotest.(check bool) "all observations remain readable without original proof" true
       (events = [ A.Recorded first; A.Recorded second; A.Recorded third_without_proof ])
   | Error error -> Alcotest.fail (A.read_error_to_string error));
  Alcotest.(check string) "read preserves original bytes" original (Fs_compat.load_file path);
  let malformed = `Assoc [ "kind", `String "discord_user"; "version", `Int 1 ] in
  write_file path (encode malformed first ^ "\n");
  Alcotest.(check bool) "malformed known keys still reject the row" true
    (Result.is_error (A.load_events_result ~base_path ~keeper_name:first.keeper_name))
;;

(* F943: [record] dedups against a bounded recent tail, not the whole
   (unbounded) store. A duplicate inside the window is still suppressed;
   one pushed past the window is re-appended (rare, harmless). This pins
   both halves of that contract and, by recording past the window
   without parsing the whole file each time, exercises the O(window)
   path. *)
let test_record_dedup_window_bounded () =
  with_temp_base "keeper-external-attention-window" @@ fun base_path ->
  let keeper_name = "windowkeeper" in
  let mk i =
    item ~keeper_name
      ~dedupe_key:(Printf.sprintf "discord:chan-1:msg-%d" i)
      ()
  in
  let record_exn it =
    match record ~base_path it with
    | `Recorded -> ()
    | `Duplicate _ -> Alcotest.fail "unexpected duplicate while filling"
    | `Error d -> Alcotest.failf "record failed: %s" d
  in
  (* The oldest event, then enough distinct fillers to push it out of the
     dedup window. Size the count from the measured per-event byte cost
     so the test self-adjusts if the window or item shape changes. *)
  let first = mk 0 in
  record_exn first;
  let line_bytes =
    String.length (Yojson.Safe.to_string (A.event_to_json (A.Recorded first)))
    + 1 (* newline *)
  in
  let fillers = (A.dedup_window_bytes / line_bytes) + 64 in
  let last_filler = ref first in
  for i = 1 to fillers do
    let it = mk i in
    record_exn it;
    last_filler := it
  done;
  (* The oldest event has scrolled past the window: re-recording it is a
     fresh append, not a duplicate. *)
  (match record ~base_path first with
   | `Recorded -> ()
   | `Duplicate _ ->
       Alcotest.fail "event older than the dedup window was treated as duplicate"
   | `Error d -> Alcotest.failf "record failed: %s" d);
  (* A recent event is still inside the window and is deduped. *)
  match record ~base_path !last_filler with
  | `Duplicate dup ->
      Alcotest.(check string) "recent duplicate still caught"
        !last_filler.A.event_id dup.A.event_id
  | `Recorded -> Alcotest.fail "recent duplicate inside window was re-recorded"
  | `Error d -> Alcotest.failf "record failed: %s" d

let test_record_dedupes_and_reads_pending () =
  with_temp_base "keeper-external-attention-record" @@ fun base_path ->
  let actor_id = "900000000000000001" in
  let att = item ~external_message:(external_message "msg-1") () in
  let att = { att with actor = { att.actor with actor_id = Some actor_id } } in
  let account =
    Masc.Connector_account_ref.discord_user actor_id
    |> Option.map (fun account -> A.Account_of_original_message account)
  in
  Alcotest.(check bool) "replay has valid account evidence" true (Option.is_some account);
  let replay = { att with actor = { att.actor with account } } in
  (match record ~base_path att with
  | `Recorded -> ()
  | `Duplicate _ -> Alcotest.fail "first record was duplicate"
  | `Error detail -> Alcotest.failf "record failed: %s" detail);
  (match record ~base_path replay with
  | `Duplicate duplicate ->
      Alcotest.(check string) "duplicate event id" att.A.event_id
        duplicate.A.event_id;
      Alcotest.(check bool) "replay keeps first admission without account proof" true
        (Option.is_none duplicate.actor.account)
  | `Recorded -> Alcotest.fail "duplicate record appended again"
  | `Error detail -> Alcotest.failf "duplicate record failed: %s" detail);
  Alcotest.(check int) "one physical recorded event" 1
    (List.length (A.load_events ~base_path ~keeper_name:att.A.keeper_name));
  (match A.load_events_result ~base_path ~keeper_name:att.A.keeper_name with
   | Ok [ A.Recorded recorded ] ->
     Alcotest.(check string)
       "durable writer makes a complete strict row"
       att.A.event_id
       recorded.A.event_id
   | Ok events ->
     Alcotest.failf "expected 1 strict event, got %d" (List.length events)
   | Error error ->
     Alcotest.failf "strict read failed: %s" (A.read_error_to_string error));
  match
    A.load_events ~base_path ~keeper_name:att.A.keeper_name
    |> List.filter_map (function A.Recorded item -> Some item)
  with
  | [ recorded ] ->
      Alcotest.(check string) "recorded event id" att.A.event_id
        recorded.A.event_id
  | recorded ->
      Alcotest.failf "expected 1 recorded item, got %d" (List.length recorded)

let test_large_row_dedupes_and_is_recent () =
  with_temp_base "keeper-external-attention-large-row" @@ fun base_path ->
  let keeper_name = "large-row" in
  let older = item ~keeper_name ~dedupe_key:"large:older" () in
  let preview = String.make (3 * A.dedup_window_bytes) '"' in
  let large = item ~keeper_name ~dedupe_key:"large:message" ~preview () in
  let newer = item ~keeper_name ~dedupe_key:"large:newer" () in
  List.iter
    (fun item ->
      match record ~base_path item with
      | `Recorded -> ()
      | `Duplicate _ -> Alcotest.fail "first admission was a duplicate"
      | `Error detail -> Alcotest.fail detail)
    [ older; large; newer ];
  let recent item = A.recent_recorded_item ~base_path ~keeper_name ~event_id:item.A.event_id in
  (match recent large with
   | Ok (Some recorded) ->
     Alcotest.(check string) "complete recent content" preview recorded.A.content_preview
   | Ok None -> Alcotest.fail "large row missing from recent lookup"
   | Error detail -> Alcotest.fail detail);
  (match recent older with
   | Ok None -> ()
   | Ok (Some _) -> Alcotest.fail "read extended beyond the crossing row"
   | Error detail -> Alcotest.fail detail);
  (match record ~base_path large with
   | `Duplicate recorded ->
     Alcotest.(check string) "duplicate event id" large.A.event_id recorded.A.event_id
   | `Recorded -> Alcotest.fail "large duplicate was appended again"
   | `Error detail -> Alcotest.fail detail);
  Alcotest.(check int) "physical rows" 3
    (List.length (A.load_events ~base_path ~keeper_name))
;;

let test_strict_reader_rejects_torn_tail () =
  with_temp_base "keeper-external-attention-torn-tail" @@ fun base_path ->
  let keeper_name = "torn-reader" in
  let first = item ~keeper_name ~dedupe_key:"torn:first" ~preview:"first" () in
  let second = item ~keeper_name ~dedupe_key:"torn:second" ~preview:"second" () in
  let first_line =
    Yojson.Safe.to_string (A.event_to_json (A.Recorded first)) ^ "\n"
  in
  let second_line = Yojson.Safe.to_string (A.event_to_json (A.Recorded second)) in
  let path = A.attention_path ~base_path ~keeper_name in
  write_file path (first_line ^ second_line);
  (match A.load_events_result ~base_path ~keeper_name with
   | Error (A.Incomplete_tail { rows_end; end_offset; _ }) ->
     Alcotest.(check int) "complete prefix boundary" (String.length first_line) rows_end;
     Alcotest.(check int)
       "physical file end"
       (String.length first_line + String.length second_line)
       end_offset
   | Error error ->
     Alcotest.failf "wrong strict error: %s" (A.read_error_to_string error)
   | Ok _ -> Alcotest.fail "strict reader accepted a torn final row");
  (match A.load_events ~base_path ~keeper_name with
   | [ A.Recorded recorded ] ->
     Alcotest.(check string)
       "permissive reader keeps the complete prefix"
       first.A.event_id
       recorded.A.event_id
   | events ->
     Alcotest.failf "expected one permissive event, got %d" (List.length events));
  write_file path (first_line ^ second_line ^ "\n");
  match A.load_events_result ~base_path ~keeper_name with
  | Ok events -> Alcotest.(check int) "completed rows pass" 2 (List.length events)
  | Error error ->
    Alcotest.failf "completed fixture stayed unreadable: %s" (A.read_error_to_string error)

let test_store_read_errors_rechecks_bytes_and_tail () =
  with_temp_base "keeper-attention-validation" @@ fun base_path ->
  let keeper_name = "present" in
  let names = [ "missing"; keeper_name; "another"; keeper_name ] in
  let line =
    A.event_to_json (A.Recorded (item ~keeper_name ())) |> Yojson.Safe.to_string
  in
  let path = A.attention_path ~base_path ~keeper_name in
  let check_scan label =
    let expected =
      List.map (fun name -> name, A.store_read_error ~base_path ~keeper_name:name) names
    in
    Alcotest.(check (list (pair string (option string)))) label expected
      (A.store_read_errors ~base_path names)
  in
  let complete = line ^ "\n" in
  write_file path complete;
  check_scan "first read";
  check_scan "same contents";
  write_file path (complete ^ line);
  check_scan "valid prefix followed by an incomplete tail";
  write_file path complete;
  check_scan "restored";
  let damaged = Bytes.of_string complete in
  Bytes.set damaged 0 '!';
  write_file path (Bytes.to_string damaged);
  check_scan "same length with a malformed row";
  check_scan "failure remains visible";
  write_file path (Bytes.to_string damaged ^ line);
  check_scan "malformed row precedes tail error";
  write_file path (complete ^ complete);
  check_scan "repaired and appended";
  let prefix = complete ^ complete ^ "\n  \n" in
  write_file path prefix;
  check_scan "blank lines also advance the prefix";
  write_file path (prefix ^ complete ^ "!\n");
  check_scan "malformed appended row keeps its absolute line number";
  write_file path prefix;
  check_scan "shorter repaired file";
  write_file path (Bytes.to_string damaged ^ complete ^ complete ^ complete);
  check_scan "growth with a replaced prefix";
  write_file path prefix;
  check_scan "restored after replacement";
  write_file path (Bytes.to_string damaged);
  check_scan "shorter damaged file";
  write_file path "";
  check_scan "truncated";
  Sys.remove path;
  Unix.mkdir path 0o700;
  check_scan "replaced by directory";
  Unix.rmdir path;
  check_scan "removed"
;;

let test_discord_channel_and_thread_conversation_ids_stay_distinct () =
  let channel =
    conversation ~surface:(discord_surface "chan-1") "discord:guild-1:chan-1"
  in
  let thread =
    conversation
      ~surface:
        (discord_surface ~thread_id:"thread-1" ~parent_channel_id:"chan-1"
           "thread-1")
      "discord:guild-1:thread-1"
  in
  Alcotest.(check bool) "distinct lane ids" true
    (channel.A.conversation_id <> thread.A.conversation_id)

let test_admission_refuses_an_incomplete_log () =
  with_temp_base "keeper-external-admission-torn" @@ fun base_path ->
  let incoming = item () in
  let path = A.attention_path ~base_path ~keeper_name:incoming.keeper_name in
  write_file path "{\"event\":";
  match A.For_testing.record_with_clock
          ~now:(fun () -> Alcotest.fail "torn log sampled admission time")
          ~base_path incoming with
  | `Error _ ->
    Alcotest.(check string) "torn log is unchanged" "{\"event\":"
      (Fs_compat.load_file path)
  | `Recorded | `Duplicate _ -> Alcotest.fail "torn log accepted admission"
;;

(* The production strict reader must wait across admission's timestamp-to-
   append interval. Pipes pause the writer exactly inside its clock callback;
   the reader uses another process, exercising the descriptor lock too. *)
let test_strict_reader_waits_for_admission () =
  with_temp_base "keeper-external-admission-lock" @@ fun base_path ->
  let incoming = item ~received_at:10.0 () in
  let ready_read, ready_write = Unix.pipe ~cloexec:true () in
  let release_read, release_write = Unix.pipe ~cloexec:true () in
  let signal fd = ignore (Unix.write_substring fd "x" 0 1 : int) in
  let receive fd =
    let byte = Bytes.create 1 in
    if Unix.read fd byte 0 1 <> 1 then Alcotest.fail "child closed before signal"
  in
  let writer = match Unix.fork () with
    | 0 ->
      Unix.close ready_read;
      Unix.close release_write;
      (try
         let now () =
           signal ready_write;
           receive release_read;
           20.0
         in
         (match A.For_testing.record_with_clock ~now ~base_path incoming with
          | `Recorded -> Unix._exit 0
          | `Duplicate _ | `Error _ -> Unix._exit 3)
       with _ -> Unix._exit 2)
    | pid -> pid
  in
  Unix.close ready_write;
  Unix.close release_read;
  receive ready_read;
  Unix.close ready_read;
  let started_read, started_write = Unix.pipe ~cloexec:true () in
  let result_read, result_write = Unix.pipe ~cloexec:true () in
  let reader = match Unix.fork () with
    | 0 ->
      Unix.close release_write;
      Unix.close started_read;
      Unix.close result_read;
      (try
         signal started_write;
         (match A.load_events_result ~base_path ~keeper_name:incoming.keeper_name with
          | Ok [A.Recorded stored] when stored.received_at = 20.0 -> signal result_write
          | Ok _ | Error _ -> Unix._exit 3);
         Unix._exit 0
       with _ -> Unix._exit 2)
    | pid -> pid
  in
  Unix.close started_write;
  Unix.close result_write;
  let released = ref false in
  let release () = if not !released then (released := true; signal release_write) in
  Fun.protect
    ~finally:(fun () ->
      release ();
      Unix.close release_write;
      Unix.close started_read;
      Unix.close result_read;
      List.iter (fun pid ->
        match Safe_ops.waitpid_nointr pid with
        | _, Unix.WEXITED 0 -> ()
        | _ -> Alcotest.fail "admission lock fixture child failed") [writer; reader])
    (fun () ->
      receive started_read;
      (* Like the existing private-JSONL writer/reader scenario, this short
         interval observes exclusion; it is no production delay or deadline. *)
      let readable, _, _ = Unix.select [result_read] [] [] 0.05 in
      Alcotest.(check int) "no snapshot between admission time and append"
        0 (List.length readable);
      release ();
      receive result_read)
;;

let test_tail_boundary_keeps_complete_row () =
  with_temp_base "keeper-external-tail-boundary" @@ fun base_path ->
  let path = Filename.concat base_path "tail.jsonl" in
  let source = "old\nkept\nlast\n" in
  write_file path source;
  let read max_bytes expected =
    match Fs_compat.update_private_file_tail_durable_locked_result path ~max_bytes
      (fun rows -> None, rows) with
    | Fs_compat.Private_file_succeeded rows ->
      Alcotest.(check string) "tail contains exactly complete boundary rows" expected rows
    | _ -> Alcotest.fail "tail transaction failed" in
  read 10 "kept\nlast\n";
  read 9 "last\n";
  Alcotest.(check string) "read-only decision preserves log" source (Fs_compat.load_file path)
;;

(* Pool jobs whose name ends with [suffix]: {!Pool_wait} records a job when a
   worker takes it, so work run in place is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.concat_map
    (fun lane ->
      match member lane json with
      | `Null -> []
      | counted -> to_list (member "by_name" counted))
    [ "read"; "background" ]
  |> List.fold_left
       (fun count entry ->
         if String.ends_with ~suffix (to_string (member "name" entry))
         then count + to_int (member "count" entry)
         else count)
       0

let with_a_pool f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests f

let test_a_lookup_reads_the_log_on_the_pool () =
  with_temp_base "attention-pool-" @@ fun base_path ->
  let first = item () in
  let keeper_name = first.keeper_name in
  let log = Yojson.Safe.to_string (A.event_to_json (A.Recorded first)) ^ "\n" in
  write_file (A.attention_path ~base_path ~keeper_name) log;
  with_a_pool @@ fun () ->
  let name = "Keeper_external_attention.recorded_items_by_event_ids" in
  let before = pool_jobs_named name in
  match
    A.recorded_items_by_event_ids ~base_path ~keeper_name ~event_ids:[ first.event_id ]
  with
  | Ok [ (_ : string), found ] ->
    Alcotest.(check bool) "the recorded item" true (found = first);
    Alcotest.(check int) "read in one pool job" 1 (pool_jobs_named name - before)
  | Ok _ | Error _ -> Alcotest.fail "the lookup lost the recorded item"
;;

let () =
  Alcotest.run "keeper_external_attention"
    [
      ( "json",
        [ Alcotest.test_case "surface/item/event roundtrip" `Quick test_json_roundtrip
        ; Alcotest.test_case "attachments roundtrip" `Quick test_attachments_roundtrip
        ; Alcotest.test_case "account requires a matching origin" `Quick
            test_account_requires_matching_origin
        ]
      );
      ( "store",
        [
          Alcotest.test_case "first delivery returns the decoded original" `Quick
            test_first_admission_returns_the_decoded_original;
          Alcotest.test_case "replay beyond the tail" `Quick test_original_admission_across_the_tail;
          Alcotest.test_case "validate cached offsets against current bytes" `Quick
            test_original_index_requires_the_actual_bytes;
          Alcotest.test_case "only the first authored mentions reach a replay" `Quick
            test_mentions_are_admitted_once;
          Alcotest.test_case "passive Discord activity" `Quick test_discord_ambient_activity;
          Alcotest.test_case "unsupported account keys preserve stored observations" `Quick
            test_unsupported_account_does_not_hide_stored_observations;
          Alcotest.test_case "tail boundary preserves a complete first row" `Quick
            test_tail_boundary_keeps_complete_row;
          Alcotest.test_case "strict reader waits for timestamped admission" `Quick
            test_strict_reader_waits_for_admission;
          (* Run the process-isolation case before starting Eio workers. *)
          Alcotest.test_case "competing originals have one winner" `Quick test_competing_originals;
          Alcotest.test_case "admission refuses a torn log" `Quick
            test_admission_refuses_an_incomplete_log;
          Alcotest.test_case "record dedupes and reads pending" `Quick
            test_record_dedupes_and_reads_pending;
          Alcotest.test_case "record dedup window is bounded (F943)" `Quick
            test_record_dedup_window_bounded;
          Alcotest.test_case "large row dedupes and is recent" `Quick
            test_large_row_dedupes_and_is_recent;
          Alcotest.test_case "inventory rechecks store contents and incomplete tails" `Quick
            test_store_read_errors_rechecks_bytes_and_tail;
          Alcotest.test_case "strict reader rejects torn final row" `Quick
            test_strict_reader_rejects_torn_tail;
          Alcotest.test_case "Discord channel/thread lanes are distinct" `Quick
            test_discord_channel_and_thread_conversation_ids_stay_distinct;
          Alcotest.test_case "a lookup reads the log on the pool" `Quick
            test_a_lookup_reads_the_log_on_the_pool] )]
