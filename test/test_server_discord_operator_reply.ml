open Alcotest
open Masc

module Reply = Server_discord_operator_reply.For_testing

let with_root f =
  let path = Filename.temp_file "discord-operator-reply-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  let root = Unix.realpath path in
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
  in
  Fun.protect ~finally:(fun () -> remove root) (fun () -> Eio_main.run (fun _ -> f root))

let keeper = "reviewer"
let operation_id = "discord-reply-fixture"
let text_field name value = name, `String value
let status_json = `Assoc [ text_field "operation_id" operation_id ]

let payload content =
  `Assoc
    [ text_field "operation_id" operation_id; text_field "keeper_name" keeper
    ; text_field "chat_id" "original-row"; text_field "content" content ]

let resolve_origin ~keeper_name ~chat_id =
  check string "selected Keeper" keeper keeper_name;
  check string "selected chat row" "original-row" chat_id;
  Ok ("110", "220", Some "100")

let bound ~keeper_name ~channel_id =
  String.equal keeper_name keeper && String.equal channel_id "110"

let submit_json ~sw ~root ?(binding_allows = bound) ~send json =
  Reply.submit ~sw ~root ~base_path:root ~actor:"operator" ~resolve_origin
    ~binding_allows ~send json

let submit ~sw ~root ?binding_allows ~send content =
  submit_json ~sw ~root ?binding_allows ~send (payload content)

let state expected (code, json) =
  check int "HTTP status" expected (Httpun.Status.to_code code);
  Yojson.Safe.Util.(json |> member "state" |> to_string)

let check_status expected response =
  check int "HTTP status" expected (Httpun.Status.to_code (fst response))

let test_duplicate_during_send () =
  with_root (fun root ->
    let started, mark_started = Eio.Promise.create () in
    let release, release_send = Eio.Promise.create () in
    let calls = ref 0 in
    let send ~channel_id ~message_id ~content ~attachments =
      incr calls;
      check bool "a text reply uploads nothing" true (Option.is_none attachments);
      check string "actual thread" "110" channel_id;
      check string "native reply target" "220" message_id;
      check string "exact UTF-8 content and whitespace" " 한글\n" content;
      Eio.Promise.resolve mark_started ();
      Eio.Promise.await release;
      Ok "330"
    in
    Eio.Switch.run (fun sw ->
      check string "admission" "sending" (submit ~sw ~root ~send " 한글\n" |> state 202);
      Eio.Promise.await started;
      check string "replayed in flight" "sending" (submit ~sw ~root ~send " 한글\n" |> state 200);
      check_status 409 (submit ~sw ~root ~send "different");
      check_status 404 (Reply.status ~root ~actor:"other-operator" status_json);
      Eio.Promise.resolve release_send ());
    let receipt = Reply.status ~root ~actor:"operator" status_json in
    check string "settled" "delivered" (state 200 receipt);
    check string "created Discord ID" "330"
      Yojson.Safe.Util.(snd receipt |> member "message_id" |> to_string);
    Eio.Switch.run (fun sw ->
      check string "terminal replay" "delivered" (submit ~sw ~root ~send " 한글\n" |> state 200));
    check int "one network effect" 1 !calls)

let test_operator_chart_follows_its_receipt () =
  with_root (fun root ->
    let source = "```chart\n{\"title\":\"응답 시간\",\"series\":[{\"label\":\"p95\",\"values\":[1,2]}]}\n```" in
    let calls = ref [] in
    let send ~channel_id:_ ~message_id:_ ~content ~attachments =
      calls := (content, attachments) :: !calls;
      Ok "330"
    in
    Eio.Switch.run (fun sw -> check_status 202 (submit ~sw ~root ~send source));
    Eio.Switch.run (fun sw ->
      check string "same source reuses the receipt" "delivered" (submit ~sw ~root ~send source |> state 200));
    match !calls with
    | [ (content, Some (Channel_gate_discord_state.Uploads (file, []))) ] ->
      check bool "preserve the chart label" true (String.starts_with ~prefix:"응답 시간" content);
      check string "chart file" "image/png" (Discord_rest_client.upload_media_type file);
      (match Keeper_chat_store.load_all_result ~base_dir:root ~keeper_name:keeper with
       | Ok [ (row : Keeper_chat_store.chat_message) ] ->
         check string "operator history preserves the approved source" source row.content;
         (match row.blocks with
          | Some [ Chart _; Attach attachment ] ->
            check string "history includes the uploaded chart" (Discord_rest_client.upload_filename file)
              attachment.name;
            check (option int) "history includes its wire size"
              (Some (Discord_rest_client.upload_byte_size file)) attachment.size_bytes
          | _ -> fail "missing chart or sent file metadata")
       | Ok _ | Error _ -> fail "expected one operator history entry")
    | _ -> fail "expected just one image post")
;;

let replay_after result =
  with_root (fun root ->
    let calls = ref 0 in
    let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      incr calls;
      result
    in
    check_status 404 (Reply.status ~root ~actor:"operator" status_json);
    Eio.Switch.run (fun sw -> check_status 202 (submit ~sw ~root ~send "one message"));
    let receipt = Reply.status ~root ~actor:"operator" status_json in
    Eio.Switch.run (fun sw ->
      check bool "the same operation reuses the settled receipt" true
        (submit ~sw ~root ~send "one message" = receipt));
    check int "no second send" 1 !calls;
    receipt)

let test_unknown_does_not_resend () =
  List.iter (fun result ->
    check string "unknown replay" "outcome_unknown" (state 200 (replay_after result)))
    [ Error (Discord_rest_client.Network "response lost"); Ok "0"; Ok "0123"; Ok "18446744073709551616" ]

let test_refusal_origin () =
  let check_refusal reason error =
    let receipt = replay_after (Error error) in
    check string "terminal refusal" "refused" (state 200 receipt);
    check string "who refused the request" reason
      Yojson.Safe.Util.(snd receipt |> member "reason" |> to_string)
  in
  check_refusal "local_request_refused" (Discord_rest_client.Request_refused "invalid upload");
  check_refusal "local_request_refused" Discord_rest_client.Delivery_unverified;
  check_refusal "discord_rejected"
    (Discord_rest_client.Http_status { request_id = "reply"; code = 403; body_bytes = 0 })

let test_rebinding_before_dispatch () =
  with_root (fun root ->
    let calls = ref 0 in
    let binding_allows ~keeper_name:_ ~channel_id:_ = incr calls; !calls = 1 in
    let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      fail "reply to rebound channel"
    in
    Eio.Switch.run (fun sw ->
      check_status 202 (submit ~sw ~root ~binding_allows ~send "one message"));
    let receipt = Reply.status ~root ~actor:"operator" status_json in
    check string "settled" "refused" (state 200 receipt);
    check string "refusal reason" "binding_changed"
      Yojson.Safe.Util.(snd receipt |> member "reason" |> to_string))

let test_invalid_payload () =
  with_root (fun root ->
    let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      fail "invalid input reached transport"
    in
    Eio.Switch.run (fun sw ->
      check_status 400 (submit ~sw ~root ~send (String.make 2001 'x'));
      check_status 400 (submit ~sw ~root ~send " ");
      check_status 400 (submit ~sw ~root ~send (String.make 1 (Char.chr 255)));
      let forged =
        match payload "text" with
        | `Assoc fields -> `Assoc (text_field "channel_id" "999" :: fields)
        | _ -> fail "invalid test fixture"
      in
      check_status 400 (submit_json ~sw ~root ~send forged));
    check_status 404 (Reply.status ~root ~actor:"operator" status_json))

(* A 2x1 PNG header: the store sniffs it by its magic bytes. *)
let tiny_png =
  String.concat ""
    [ "\x89PNG\r\n\x1a\n"; "\x00\x00\x00\x0d"; "IHDR"; "\x00\x00\x00\x02"
    ; "\x00\x00\x00\x01"; "\x08\x06\x00\x00\x00"; "\x72\xb6\x0d\x24"
    ]

(* One stored file. The default is a durable upload, as
   [POST /api/v1/attachments] stores it. *)
let store_png ?(retention = Attachment_store.Durable) ?(bytes = tiny_png)
    ?max_bytes ?(filename = "cat.png") ~base_path () =
  match
    Attachment_store.put ?max_bytes ~declared_mime:"image/png" ~filename
      ~origin:Attachment_store.User_upload ~created_by:"operator" ~retention
      (Attachment_store.create ~base_path) ~bytes
  with
  | Ok (meta : Attachment_store.meta) -> meta
  | Error error -> fail (Attachment_store.put_error_to_string error)

let reply_with fields =
  `Assoc
    ([ text_field "operation_id" operation_id; text_field "keeper_name" keeper
     ; text_field "chat_id" "original-row" ]
     @ fields)

let attachment_ids ids = "attachment_ids", `List (List.map (fun id -> `String id) ids)
let as_voice = "as_voice_message", `Bool true

let error_text (_, json) = Yojson.Safe.Util.(json |> member "error" |> to_string)

let file_receipts ~base_path =
  let readers = Option.to_list (External_activity.keeper keeper) in
  match External_activity.page ~base_path ~readers ~before:None with
  | Error _ -> fail "operator reply activity is unavailable"
  | Ok page ->
    let open Yojson.Safe.Util in
    page |> member "entries" |> to_list |> List.concat_map (fun row ->
      row |> member "uploads" |> to_list |> List.map (fun group ->
        let state = member "state" group |> to_string in
        check bool "operator post and files share the same result" true
          (member "state" row = `String state);
        check bool "the whole single request is required" true (member "required" group = `Bool true);
        state, member "count" group |> to_int,
        (member "remote_ids" group |> function `Null -> [] | ids -> ids |> to_list |> List.map to_string)))
;;

let test_files_reply () =
  with_root (fun root ->
    let stored = store_png ~base_path:root () in
    let id = stored.id in
    let other = (store_png ~base_path:root ~bytes:(tiny_png ^ "other") ()).id in
    let sent = ref [] in
    let send ~channel_id:_ ~message_id:_ ~content ~attachments =
      let names =
        match (attachments : Channel_gate_discord_state.post_attachments option) with
        | Some (Uploads (first, rest)) ->
          List.map Discord_rest_client.upload_filename (first :: rest)
        | Some (Voice _) -> fail "files were sent as a voice message"
        | None -> fail "the files did not reach the send"
      in
      sent := (content, names) :: !sent;
      Ok "330"
    in
    let body = reply_with [ text_field "content" ""; attachment_ids [ id ] ] in
    Eio.Switch.run (fun sw -> check_status 202 (submit_json ~sw ~root ~send body));
    Eio.Switch.run (fun sw ->
      check string "the same reply is replayed" "delivered"
        (submit_json ~sw ~root ~send body |> state 200);
      let different fields =
        check_status 409 (submit_json ~sw ~root ~send (reply_with fields))
      in
      different [ text_field "content" "caption"; attachment_ids [ id ] ];
      different [ text_field "content" "text only" ];
      (* Only the file, or only the voice flag, differs from the sent reply. *)
      different [ text_field "content" ""; attachment_ids [ other ] ];
      different [ text_field "content" ""; attachment_ids [ id ]; as_voice ];
      (* A known operation is answered from its receipt. Its files are not read
         again, so a replay still works after the file is gone. *)
      (match
         Attachment_store.delete_unreferenced
           (Attachment_store.create ~base_path:root) ~sha256:stored.sha256
       with
       | Ok true -> ()
       | Ok false -> fail "the stored file was already gone"
       | Error detail -> fail detail);
      check string "replayed without the file" "delivered"
        (submit_json ~sw ~root ~send body |> state 200));
    check (list (pair string (list string))) "one send, with the file"
      [ "", [ "cat.png" ] ] !sent;
    check (list (triple string int (list string))) "one confirmation even after replay"
      ["confirmed", 1, ["330"]] (file_receipts ~base_path:root));
  List.iter (fun (failure, expected) ->
    with_root (fun root ->
      let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ = Error failure in
      let first = store_png ~base_path:root () in
      let second = store_png ~base_path:root ~bytes:(tiny_png ^ "another") () in
      let body = reply_with [text_field "content" ""; attachment_ids [first.id; second.id]] in
      Eio.Switch.run (fun sw -> check_status 202 (submit_json ~sw ~root ~send body));
      check (list (triple string int (list string))) "no invented remote id"
        [expected, 2, []] (file_receipts ~base_path:root)))
    [Discord_rest_client.Delivery_withdrawn, "not_sent";
     Discord_rest_client.Delivery_unverified, "not_sent";
     Discord_rest_client.Network "lost response", "unconfirmed"]

let test_operator_filename_redaction () =
  with_root (fun root ->
    let value = "orchard-fixture" in
    check (result unit string) "project a synthetic value" (Ok ())
      (Keeper_secret_projection.set_env_entry ~base_path:root ~keeper_name:keeper
         ~scope:Keeper_secret ~name:"REPORT_CODE" ~value);
    let stored = store_png ~base_path:root ~filename:("report-" ^ value ^ ".png") () in
    let sent = ref None in
    let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments =
      (match (attachments : Channel_gate_discord_state.post_attachments option) with
       | Some (Uploads (file, [])) -> sent := Some (Discord_rest_client.upload_filename file)
       | _ -> fail "expected one operator upload");
      Ok "330"
    in
    let body = reply_with [ text_field "content" ""; attachment_ids [stored.id] ] in
    Eio.Switch.run (fun sw -> check_status 202 (submit_json ~sw ~root ~send body));
    check (option string) "Discord gets the masked name" (Some "report-[REDACTED].png") !sent;
    match Keeper_chat_store.load_all_result ~base_dir:root ~keeper_name:keeper with
    | Ok [ { blocks = Some [ Attach file ]; _ } ] ->
      check (option string) "history keeps the same name" !sent (Some file.name)
    | Ok _ | Error _ -> fail "expected a single recorded upload")

let test_inline_table_at_upload_limit () =
  let module R = Discord_rest_client in
  let ok = function Ok value -> value | Error detail -> fail detail in
  with_root (fun root ->
    let source = "| Product | Qty |\n| --- | --- |\n| A | 1 |\n| Long product name | 2 |" in
    let filename = "cat.png" and media_type = "image/png" in
    let reply_to_message_id = "220" in
    (* Measure the framing with an empty file, then size both candidate
       captions from metadata. Only the actual reply needs a stored file. *)
    let empty = ok (R.upload ~filename ~media_type "") in
    let request = ok (R.prepare_files ~channel_id:"110" ~reply_to_message_id
      ~content:source ~files:(empty, []) ()) in
    let _, _, body = R.build_document_request ~token:"unused" request in
    let size = R.max_message_request_bytes - String.length body in
    let meta = ok (R.upload_metadata ~filename ~media_type size) in
    let fits content = R.preflight_files ~reply_to_message_id ~content ~files:(meta, []) () in
    ok (fits source);
    let projected = Keeper_chat_discord_visuals.project ~filenames:[filename]
      ~available_bytes:0 source in
    check bool "the table is inline" true (projected.files = []);
    check bool "padding alone overflows the request" true (Result.is_error (fits projected.content));
    let stored = store_png ~base_path:root ~max_bytes:size
      ~bytes:(tiny_png ^ String.make (size - String.length tiny_png) '\000') () in
    let json = reply_with [ text_field "content" source; attachment_ids [stored.id] ] in
    let calls = ref [] in
    let send ~channel_id:_ ~message_id ~content ~attachments =
      match (attachments : Channel_gate_discord_state.post_attachments option) with
      | Some (Uploads (file, [])) ->
        calls := (content, R.upload_filename file, R.upload_byte_size file) :: !calls;
        R.preflight_files ~reply_to_message_id:message_id ~content
          ~files:(R.metadata_of_upload file, []) ()
        |> Result.map (fun () -> "330")
        |> Result.map_error (fun detail -> R.Request_refused detail)
      | Some (Uploads (_, _ :: _) | Voice _) | None -> fail "expected the original file"
    in
    Eio.Switch.run (fun sw -> check_status 202 (submit_json ~sw ~root ~send json));
    Eio.Switch.run (fun sw ->
      check string "the successful receipt is reused" "delivered"
        (submit_json ~sw ~root ~send json |> state 200));
    check (list (triple string string int)) "one send with the source and explicit file"
      [source, filename, size] !calls)

let test_refused_files_record_nothing () =
  with_root (fun root ->
    let id = (store_png ~base_path:root ()).id in
    let absent = "att_" ^ String.make 64 '0' in
    let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      fail "a refused reply reached the send"
    in
    Eio.Switch.run (fun sw ->
      let refused label fields =
        let response = submit_json ~sw ~root ~send (reply_with fields) in
        check_status 400 response;
        check bool (label ^ " says why") true (error_text response <> "")
      in
      refused "an absent file" [ text_field "content" ""; attachment_ids [ absent ] ];
      let max_bytes = Discord_rest_client.max_message_request_bytes in
      let big =
        store_png ~base_path:root ~max_bytes
          ~bytes:(tiny_png ^ String.make (max_bytes - String.length tiny_png) '\000') ()
      in
      refused "an upload whose framing cannot fit"
        [ text_field "content" ""; attachment_ids [ big.id ] ];
      refused "an image as a voice message"
        [ text_field "content" ""; attachment_ids [ id ]; as_voice ];
      refused "blank text beside a file" [ text_field "content" " "; attachment_ids [ id ] ];
      refused "no text and no file" [ text_field "content" "" ];
      let voice_with_text =
        submit_json ~sw ~root ~send
          (reply_with [ text_field "content" "listen"; attachment_ids [ id ]; as_voice ])
      in
      check_status 400 voice_with_text;
      check string "a voice message takes no text"
        "A Discord voice message carries no text" (error_text voice_with_text));
    check_status 404 (Reply.status ~root ~actor:"operator" status_json);
    let delivered ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ = Ok "330" in
    Eio.Switch.run (fun sw ->
      check_status 202
        (submit_json ~sw ~root ~send:delivered
           (reply_with [ text_field "content" "text instead" ]))))

(* The reply posts only what the answered Keeper may read. Another Keeper's
   ephemeral file would otherwise reach this Keeper's channel. *)
let test_ephemeral_file_of_another_keeper () =
  with_root (fun root ->
    let ephemeral owner bytes =
      (store_png ~base_path:root ~bytes
         ~retention:(Attachment_store.Ephemeral { keeper = owner }) ())
        .id
    in
    let theirs = ephemeral "someone-else" (tiny_png ^ "theirs") in
    let own = ephemeral keeper (tiny_png ^ "own") in
    let sent = ref 0 in
    let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      incr sent;
      Ok "330"
    in
    let with_file id = reply_with [ text_field "content" ""; attachment_ids [ id ] ] in
    Eio.Switch.run (fun sw ->
      check_status 400 (submit_json ~sw ~root ~send (with_file theirs)));
    check_status 404 (Reply.status ~root ~actor:"operator" status_json);
    check int "nothing was sent" 0 !sent;
    Eio.Switch.run (fun sw ->
      check_status 202 (submit_json ~sw ~root ~send (with_file own)));
    check int "the Keeper's own file is sent" 1 !sent)

let test_stored_origin () =
  with_root (fun base_dir ->
    let thread_surface =
      Surface_ref.Discord { guild_id = Some "42"; channel_id = "110"; channel_name = None;
                            parent_channel_id = Some "100"; thread_id = Some "110" }
    in
    let persist ?(guild_id = "42") channel_id parent_channel_id thread_id speaker_authority =
      let surface =
        Surface_ref.Discord { guild_id = Some guild_id; channel_id; channel_name = None;
                              parent_channel_id; thread_id }
      in
      let speaker = Keeper_chat_store.{ speaker_authority; speaker_id = Some "43"; speaker_name = Some "same" } in
      Keeper_chat_store.append_user_message ~base_dir ~keeper_name:keeper ~content:"incoming"
        ~surface ~conversation_id:("discord:42:" ^ channel_id) ~external_message_id:"220" ~speaker ()
    in
    persist "110" (Some "100") (Some "110") External;
    persist "111" (Some "100") (Some "999") External;
    persist "112" None None Owner;
    persist ~guild_id:"18446744073709551616" "113" None None External;
    persist "00" None None External;
    let rows =
      match Keeper_chat_store.load_captured_result ~base_dir ~keeper_name:keeper ~select:(fun _ -> true) with
      | Ok rows -> List.map Keeper_chat_store.captured_row_message rows
      | Error _ -> fail "the real chat store did not return the rows"
    in
    let origins =
      List.filter_map (fun (row : Keeper_chat_store.chat_message) -> Reply.origin_from_chat ~chat_id:row.id row) rows
    in
    check (list (triple string string (option string))) "one verified reply route"
      ["110", "220", Some "100"] origins;
    (* A reply to a thread message is written into that thread's conversation,
       not its parent channel's. *)
    match List.filter_map (fun (row : Keeper_chat_store.chat_message) -> Reply.reply_place ~chat_id:row.id row) rows with
    | [ surface, conversation_id ] ->
      check bool "the thread's own surface" true (Surface_ref.equal thread_surface surface);
      check (option string) "the thread's conversation" (Some "discord:42:110") conversation_id
    | places -> failf "expected one reply place, found %d" (List.length places))

let test_cancelled_switch_returns_503_without_stranding_sending () =
  with_root (fun root ->
    let failed_sw = ref None in
    (try
       Eio.Switch.run (fun sw ->
         failed_sw := Some sw;
         raise Exit)
     with Exit -> ());
    let sw = Option.get !failed_sw in
    let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      fail "must not dispatch on stopped switch"
    in
    check_status 503 (submit ~sw ~root ~send "stopped server");
    check_status 404 (Reply.status ~root ~actor:"operator" status_json))

(* The lines of the one receipt under [root], read with the standard library
   so a subscriber that calls it stays non-yielding. *)
let receipt_lines root =
  let dir = Filename.concat root "discord-operator-replies" in
  match List.filter (fun name -> Filename.check_suffix name ".jsonl") (Array.to_list (Sys.readdir dir)) with
  | [ name ] ->
    In_channel.with_open_bin (Filename.concat dir name) In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter (fun line -> line <> "")
    |> List.length
  | names -> failf "expected one receipt, found %d" (List.length names)

(* A settled reply is announced once, after the send returned, for the
   workspace that admitted it, naming only its Keeper and operation. A
   dashboard reads the receipt on it instead of asking again on a timer. *)
let test_settlement_is_announced () =
  with_root (fun root ->
    let heard = ref [] in
    let unsubscribe =
      Dashboard_observation_commit.subscribe (function
        | Dashboard_observation_commit.Workspace { base_path; payload }
          when payload.Sse_event.Types.topic = `Discord_reply ->
          heard := (base_path, payload.scope, receipt_lines root) :: !heard
        | Dashboard_observation_commit.Workspace _ | Dashboard_observation_commit.Process _ -> ())
    in
    Fun.protect ~finally:unsubscribe (fun () ->
      let send ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ = Ok "330" in
      Eio.Switch.run (fun sw ->
        check string "admission" "sending" (submit ~sw ~root ~send "quiet words" |> state 202));
      check string "settled" "delivered" (state 200 (Reply.status ~root ~actor:"operator" status_json));
      match !heard with
      | [ base_path, scope, stored_lines ] ->
        check int "announced after the outcome was stored beside the admission" 2 stored_lines;
        check string "for the admitting workspace" root base_path;
        check bool "the operation and its Keeper are named" true
          (scope = `Operation { Sse_event.Types.keeper_name = keeper; operation_id })
      | heard -> failf "expected one announcement, heard %d" (List.length heard)))

(* A delivered reply joins the answered conversation once, as the row the
   Keeper's account posted and the operator wrote. A reply Discord refused
   writes nothing there. *)
let test_delivered_reply_joins_the_conversation () =
  with_root (fun root ->
    let operator =
      match Authz_types.User_id.of_string "operator-1" with
      | Ok id -> id
      | Error error -> fail (Authz_id.error_to_string error)
    in
    let rows () =
      match Keeper_chat_store.load_captured_result ~base_dir:root ~keeper_name:keeper
              ~select:(fun _ -> true) with
      | Ok rows -> List.map Keeper_chat_store.captured_row_message rows
      | Error _ -> fail "the chat store did not return the rows"
    in
    let reply ~sw ~send json =
      Reply.submit ~sw ~root ~base_path:root ~actor:"operator-1" ~operator
        ~conversation_id:"discord:110" ~resolve_origin ~binding_allows:bound ~send json
    in
    let delivered ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ = Ok "330" in
    Eio.Switch.run (fun sw ->
      check string "admission" "sending" (reply ~sw ~send:delivered (payload "운영자 답") |> state 202));
    Eio.Switch.run (fun sw ->
      check string "replay" "delivered" (reply ~sw ~send:delivered (payload "운영자 답") |> state 200));
    (match rows () with
     | [ (row : Keeper_chat_store.chat_message) ] ->
       check string "the reply's text" "운영자 답" row.content;
       check bool "the Keeper's account posted it" true
         (Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Assistant);
       check (option string) "the operator wrote it" (Some "operator-1")
         (Option.map Authz_types.User_id.to_string row.dashboard_sender);
       check bool "spoken as the Owner" true
         Keeper_chat_store.(match row.speaker with
          | Some { speaker_authority = Owner; _ } -> true
          | Some { speaker_authority = External | Keeper | Agent_session; _ } | None -> false);
       check (option string) "in the answered conversation" (Some "discord:110") row.conversation_id;
       check bool "named by the reply's operation" true
         (let reply_operation = operation_id in
          Keeper_chat_delivery_identity.(match row.delivery_provenance with
          | Some { delivery_key = Operator_reply id; transcript_slot = Terminal_result } ->
            String.equal (Request_id.to_string id) reply_operation
          | Some _ | None -> false));
       check bool "it opens no turn" true (Option.is_none row.turn_ref);
       check bool "in the answered thread" true
         (Option.fold ~none:false
            ~some:(Surface_ref.equal
                     (Surface_ref.Discord
                        { guild_id = None; channel_id = "110"; channel_name = None
                        ; parent_channel_id = Some "100"; thread_id = Some "110" }))
            row.surface)
     | rows -> failf "expected the one reply row, found %d" (List.length rows));
    let refused ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      Error (Discord_rest_client.Http_status { request_id = "refused"; code = 403; body_bytes = 0 })
    in
    let other =
      `Assoc
        [ text_field "operation_id" "discord-reply-refused"; text_field "keeper_name" keeper
        ; text_field "chat_id" "original-row"; text_field "content" "거절될 답" ]
    in
    Eio.Switch.run (fun sw ->
      check string "refused admission" "sending" (reply ~sw ~send:refused other |> state 202));
    check string "Discord refused it" "refused"
      (state 200 (Reply.status ~root ~actor:"operator-1"
                    (`Assoc [ text_field "operation_id" "discord-reply-refused" ])));
    check int "a refused reply writes no row" 1 (List.length (rows ()));
    let lost ~channel_id:_ ~message_id:_ ~content:_ ~attachments:_ =
      Error (Discord_rest_client.Network "response lost")
    in
    let unknown =
      `Assoc
        [ text_field "operation_id" "discord-reply-unknown"; text_field "keeper_name" keeper
        ; text_field "chat_id" "original-row"; text_field "content" "모르는 답" ]
    in
    Eio.Switch.run (fun sw ->
      check string "unknown admission" "sending" (reply ~sw ~send:lost unknown |> state 202));
    check int "a reply nobody saw arrive writes no row" 1 (List.length (rows ())))

let () =
  run "Discord operator reply"
    [ "delivery",
      [ test_case "equivalent in-flight and terminal retries" `Quick test_duplicate_during_send
      ; test_case "ambiguous response stays unknown" `Quick test_unknown_does_not_resend
      ; test_case "local refusal and Discord rejection stay distinct" `Quick test_refusal_origin
      ; test_case "binding changes before dispatch" `Quick test_rebinding_before_dispatch
      ; test_case "invalid text and forged route" `Quick test_invalid_payload
      ; test_case "a file reply is one send" `Quick test_files_reply
      ; test_case "a reply masks the Keeper's projected value in filenames" `Quick
          test_operator_filename_redaction
      ; test_case "inline table fits only as source beside the upload" `Quick
          test_inline_table_at_upload_limit
      ; test_case "a refused file records nothing" `Quick test_refused_files_record_nothing
      ; test_case "another keeper's ephemeral file is refused" `Quick
          test_ephemeral_file_of_another_keeper
      ; test_case "persisted external row establishes route" `Quick test_stored_origin
      ; test_case "stopped switch rejects with 503" `Quick
          test_cancelled_switch_returns_503_without_stranding_sending
      ; test_case "operator chart reuses the receipt" `Quick test_operator_chart_follows_its_receipt
      ; test_case "a settled reply is announced" `Quick test_settlement_is_announced
      ; test_case "a delivered reply joins the conversation" `Quick
          test_delivered_reply_joins_the_conversation ] ]
