open Alcotest

module Store = Masc.Keeper_chat_store
module SP = Masc.Keeper_surface_post
module Uploads = Masc.Keeper_post_uploads

(* No connector cable holds an answer in these cases. *)
let no_answer_cable _ ~draft:_ = Ok ()

(* A 2x1 PNG header and a MIDI header: the store sniffs both by magic bytes. *)
let tiny_png =
  String.concat ""
    [ "\x89PNG\r\n\x1a\n"; "\x00\x00\x00\x0d"; "IHDR"; "\x00\x00\x00\x02"
    ; "\x00\x00\x00\x01"; "\x08\x06\x00\x00\x00"; "\x72\xb6\x0d\x24"
    ]

let tiny_midi = "MThd\x00\x00\x00\x06\x00\x00\x00\x01\x00\x60"

(* A RIFF/WAVE header, which is what the attachment store sniffs as WAV. *)
let tiny_wav = "RIFF\x24\x00\x00\x00WAVEfmt "

let opaque_bytes = "\x00sample\xff"

(* The digest that repeats one hex digit, and its attachment id. *)
let digest c = String.make 64 c |> Agent_core_sha256.of_hex |> Result.get_ok
let attachment_id c = Attachment_store.id_of_sha256 (digest c)

let store_opaque ?filename store =
  match Attachment_store.put_opaque ?filename ~origin:Tool_capture ~created_by:"alice"
          ~retention:Durable store ~bytes:opaque_bytes with
  | Ok meta ->
    check bool "the store kept an opaque binary" true (Attachment_store.is_opaque_binary meta);
    meta.id
  | Error error -> fail (Attachment_store.put_error_to_string error)
;;

let target_pp fmt = function
  | SP.To_native route -> Format.fprintf fmt "To_native{%s}" (Yojson.Safe.to_string (Masc.Keeper_native_origin_reply.to_yojson route))
  | SP.To_dashboard -> Format.fprintf fmt "To_dashboard"
  | SP.To_discord { channel_id } ->
      Format.fprintf fmt "To_discord{%s}" channel_id
  | SP.To_slack { channel_id; thread_ts; blocks } ->
      let blocks_label =
        match blocks with None -> "no-blocks" | Some [] -> "empty" | Some _ -> "blocks"
      in
      let thread_label =
        match thread_ts with None -> "root" | Some ts -> "thread:" ^ ts
      in
      Format.fprintf fmt "To_slack{%s,%s,%s}" channel_id thread_label blocks_label

let target : SP.post_target testable = testable target_pp ( = )

(* A Keeper without a Slack app; the Slack tests name their own reach. *)
let resolve =
  SP.resolve_target ~slack_reach:(Channel_gate_slack_state.Unreachable Slack_app.No_app_file)

(* The [blocks] argument as the tool reads it, then as the post checks it. *)
let posted_blocks blocks =
  Result.bind
    (SP.blocks_of_args ~surface:"slack" (`Assoc [ "blocks", `List blocks ]))
    (Masc.Keeper_surface_slack_post.slack_post_blocks ~mention_user_ids:[] ~content:"note"
       SP.Slack_text_only)

let assert_post_group ~base_path ~keeper ~service ~expected ?(post_state = expected) ~count ids =
  let readers = Option.to_list (Masc.External_activity.keeper keeper) in
  let open Yojson.Safe.Util in
  let rows = match Masc.External_activity.page ~base_path ~readers ~before:None with
    | Error _ -> fail "unable to read posted file receipts"
    | Ok page -> member "entries" page |> to_list in
  match List.find_opt (fun row ->
      member "kind" row = `String "post" && member "service" row = `String service) rows with
  | None -> fail "missing post receipt"
  | Some row ->
    check string "whole post result" post_state (member "state" row |> to_string);
    match member "uploads" row with
    | `List [group] ->
      check string "current upload result" expected (member "state" group |> to_string);
      check int "the actual number in the request" count (member "count" group |> to_int);
      check bool "approved files are required" true (member "required" group |> to_bool);
      let observed = match member "remote_ids" group with
        | `Null -> []
        | values -> List.map to_string (to_list values) in
      check (list string) "file references follow the send order" ids observed
    | _ -> fail "expected a single group for one file post"
;;

let discord_file_sent ~on_file_post id =
  on_file_post Connector_laws.Share_unknown;
  on_file_post (Connector_laws.Shared id);
  Ok id
;;

(* A binding file with channel rows only, as the connector writes it. *)
let discord_channel_bindings_json rows =
  Yojson.Safe.to_string
    (Channel_gate_discord_binding.encode
       (List.map
          (fun (channel_id, keeper_name) ->
             { Channel_gate_discord_binding.target = Channel channel_id
             ; keeper_name
             ; stance = Channel_gate_discord_binding.default_stance
             })
          rows))
;;

(* The Discord bindings file of the workspace at [base_path], its folder made. *)
let discord_bindings_file ~base_path =
  let dir = Common.connector_state_dir_of_base ~base_path Common.Connector_discord in
  Fs_compat.mkdir_p dir;
  Filename.concat dir Common.connector_bindings_filename
;;

let load_upload_approvals ~base_path =
  match Masc.Keeper_approval_queue.install_persistence ~base_path with
  | Ok (_ : Masc.Keeper_approval_queue_result.install_report) -> ()
  | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
;;

let install_upload_approval ~config ~meta ~base_path =
  (match Masc.Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> fail detail);
  load_upload_approvals ~base_path;
  (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
   | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
   | Error detail -> fail detail)
;;

let resolve_held_post ~base_path =
  let module Approval = Masc.Keeper_approval_queue in
  Approval.For_testing.reset_runtime_state ();
  load_upload_approvals ~base_path;
  let pending = match Approval.list_pending_entries_for_workspace ~base_path with
    | Ok [entry] -> entry
    | Ok _ | Error _ -> fail "expected one persisted connector post" in
  let id = pending.id and continuation_channel = pending.continuation_channel in
  let replay =
    match Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input pending.input with
    | Ok replay -> replay
    | Error detail -> fail detail
  in
  (match Approval.resolve_with_policy ~base_path ~id
      ~decision:Keeper_approval_queue_rules_types.Decision.Approve
      ~source:Keeper_approval_queue_rules_types.Human_operator () with
   | Ok _ -> ()
   | Error error -> fail (Approval.resolve_error_to_string error));
  let gate_grant =
    Masc.Keeper_gate.cycle_grant_of_resolution
      { approval_id = id; decision = Hitl_approved; channel = continuation_channel }
    |> Option.get in
  id, continuation_channel, gate_grant, replay
;;

let confirmed_uploads ~base_path =
  let readers = Option.to_list (Masc.External_activity.keeper "alice") in
  let rows = match Masc.External_activity.page ~base_path ~readers ~before:None with
    | Error _ -> fail "could not read post activity"
    | Ok page ->
      let open Yojson.Safe.Util in
      Masc.External_activity_message.enrich_page ~base_path page
      |> member "entries" |> to_list
      |> List.filter_map (fun row -> match member "state" row with
        | `String "confirmed" -> Some (member "message" row)
        | _ -> None) in
  rows
;;

let uploaded_names message =
  Yojson.Safe.Util.(member "attachments" message |> to_list
    |> List.map (fun file -> member "name" file |> to_string))
;;

let replay_approved_document ~config ~base_path ~meta ~hidden_id ~attachment_id =
  let module Approval = Masc.Keeper_approval_queue in
  let id, continuation_channel, gate_grant, replay = resolve_held_post ~base_path in
  let posted = ref 0 in
  let discord_document_send ~on_file_post request =
    let url, _headers, body = Discord_rest_client.build_document_request ~token:"unused" request in
    check string "gate channel" (Discord_rest_client.api_base ^ "/channels/123456789012345678/messages") url;
    let contains piece = String_util.contains_substring body piece in
    check bool "spoiler file delivered" true
      (contains "attachment://file-1.mid" && contains tiny_midi);
    check bool "gallery uses uploaded filename" true (contains "attachment://file-2.png");
    check bool "local IDs stay local" false (contains attachment_id || contains hidden_id);
    check bool "stored filenames stay local" false
      (contains "added-while-pending.png" || contains "private.mid");
    check bool "authored description preserved" true (contains "증가 추세");
    check bool "attached PNG" true (contains tiny_png);
    incr posted;
    discord_file_sent ~on_file_post "377700000000000001"
  in
  let post ?release_post ?(here = continuation_channel) () =
    Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
      ~config ~meta ?release_post ~continuation_channel:here ~gate_grant ~discord_document_send
      replay in
  (* The review of the answer cable ends without a verdict. *)
  let here =
    Keeper_continuation_channel.discord ~guild_id:None ~channel_id:"123456789012345678"
      ~parent_channel_id:None ~thread_id:None ~user_id:"100001" ()
    |> Result.get_ok in
  let reviewed = ref "" in
  (match
     post ~here
       ~release_post:(fun _ ~draft ->
         reviewed := draft;
         raise (Eio.Cancel.Cancelled Exit))
       ()
   with
   | (result : Masc.Keeper_tool_execution.t) -> fail result.raw_output
   | exception Eio.Cancel.Cancelled Exit -> ());
  List.iter
    (fun (which, media_type, bytes) ->
      check bool (which ^ " reaches the reviewer with its type and size") true
        (String_util.contains_substring !reviewed
           (Printf.sprintf {|"media_type":"%s","bytes":%d|} media_type (String.length bytes))))
    [ "the file behind the spoiler", "audio/midi", tiny_midi
    ; "the visible file", "image/png", tiny_png
    ];
  check int "an interrupted review sends nothing" 0 !posted;
  check bool "and leaves the approval" true
    (match Approval.approved_resolution_request ~base_path ~id with
     | Ok (Some _) -> true
     | Ok None | Error _ -> false);
  let result = post () in
  (match result.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Failed _ | Tool_result.Deferred () -> fail result.raw_output);
  assert_post_group ~base_path ~keeper:"alice" ~service:"discord"
    ~expected:"confirmed" ~count:2 ["377700000000000001"];
  check bool "the exact grant was consumed" true
    (Approval.approved_resolution_request ~base_path ~id = Ok None);
  ignore (post ());
  check int "one grant, one post" 1 !posted;
  let history = match Store.load_all_result ~base_dir:base_path ~keeper_name:"alice" with
    | Error _ -> fail "could not read Discord post history"
    | Ok rows ->
      List.concat_map (fun (row : Store.chat_message) ->
        Option.value row.blocks ~default:[]
        |> List.filter_map (function
          | Masc.Keeper_chat_blocks.Attach file -> Some (file.name, file.src)
          | _ -> None)) rows
  in
  check (list (pair string (option string))) "history pairs the second upload with its own ID"
    ["file-2.png", Some (Attachment_store.url_of_id attachment_id)] history;
  let rows = confirmed_uploads ~base_path in
  match rows with
  | [ message ] ->
    let visible = Yojson.Safe.Util.(message |> member "text" |> to_string) in
    check bool "display and alt text reach the timeline" true
      (String_util.contains_substring visible "분기 매출"
       && String_util.contains_substring visible "증가 추세");
    check (list string) "timeline only shows files with a visible placement" ["file-2.png"]
      (uploaded_names message);
    let encoded = Yojson.Safe.to_string message in
    check bool "timeline retains visible file" true (String_util.contains_substring encoded attachment_id);
    check bool "timeline hides spoiler ID" false (String_util.contains_substring encoded hidden_id)
  | _ -> failf "expected one confirmed post, got %d" (List.length rows)
;;

(* The target and mention checks run after the file check. A post either of
   them refuses leaves its files ephemeral, because promotion is the last step
   before the gate. Each refusal is also checked to come from that check, not
   from an earlier one that would leave the file alone anyway. A post that
   passes them all waits for an operator in Manual mode, and by then its file
   is durable. The Keeper has no always_allow, so a check that stopped
   refusing would end at the gate, not at Discord. *)
let staged_post ~rich () =
  let base_path = Filename.temp_dir "surface-post-refused-" "" in
  let bindings = discord_bindings_file ~base_path in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "refused-post-test"));
       Fs_compat.save_file bindings
         (discord_channel_bindings_json [ "123456789012345678", "alice" ]);
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       install_upload_approval ~config ~meta ~base_path;
       let store = Attachment_store.create ~base_path in
       let ephemeral = Attachment_store.Ephemeral { keeper = "alice" } in
       let put ?filename ?(retention = ephemeral) ~declared_mime bytes =
         match
           Attachment_store.put ~declared_mime ?filename ~retention
             ~max_bytes:Discord_rest_client.max_message_request_bytes
             ~origin:Attachment_store.Model_generated ~created_by:"alice"
             store ~bytes
         with
         | Ok (meta : Attachment_store.meta) -> meta
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let id = (put ~declared_mime:"image/png" tiny_png).id in
       let post ~ids ?(content = "그림이에요") fields =
         Masc.Keeper_surface_post_tool.surface_post_with_outcome ~config ~meta
           ~release_post:no_answer_cable
           ~args:
             (`Assoc
                ([ "surface", `String "discord"
                 ; "content", `String content
                 ; "attachment_ids", `List (List.map (fun id -> `String id) ids)
                 ]
                 @ fields))
           ()
       in
       let retention id =
         match
           Attachment_store.get_meta_by_sha256 store
             ~sha256:(Result.get_ok (Attachment_store.parse_id id))
         with
         | Ok (Some (stored : Attachment_store.meta)) -> stored.retention
         | Ok None -> fail "the file vanished"
         | Error error -> fail (Attachment_store.get_error_to_string error)
       in
       let refused ?(attachment = id) ?(others = []) ?content label ~reason fields =
         let result = post ~ids:(attachment :: others) ?content fields in
         (match result.disposition, result.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            failf "%s: not refused before any effect: %s" label result.raw_output);
         check bool (label ^ ": refused by that check") true
           (Astring.String.is_infix ~affix:reason result.raw_output);
         check bool (label ^ ": the file stays ephemeral") true (retention attachment = ephemeral)
       in
       refused "a channel not bound to the Keeper" ~reason:"is not bound to this keeper"
         [ "channel_id", `String "999999999999999999" ];
       refused "a mention outside the roster" ~reason:"not in the current participant roster"
         [ "channel_id", `String "123456789012345678"
         ; "mention_user_ids", `List [ `String "223456789012345678" ]
         ];
       refused "unknown upload" ~reason:"attachment_ids"
         [ "components", `List [ Discord_components.file ~url:"attachment://other" ] ];
       refused "raw button callback" ~reason:"masc_ask"
         [ "components", Yojson.Safe.from_string
           {|[{"type":1,"components":[{"type":2,"style":1,"custom_id":"start"}]}]|} ];
       let stage ids extras =
         let waiting = post ~ids (("channel_id", `String "123456789012345678") :: extras) in
         (match waiting.disposition with
          | Tool_result.Deferred () -> ()
          | Tool_result.Completed () | Tool_result.Failed _ ->
            failf "a post that passed every check did not wait at the gate: %s"
              waiting.raw_output);
         check bool "a post waiting at the gate holds a durable file" true
           (retention id = Attachment_store.Durable)
       in
       if not rich then (
         let chunk = String.make Discord_rest_client.message_content_limit 'a' in
         let wav = put ~declared_mime:"audio/wav" tiny_wav in
         refused ~content:("\xff" ^ chunk) "invalid first chunk with a file" ~reason:"UTF-8" [];
         refused ~attachment:wav.id ~content:(chunk ^ "\xe2\x82") "truncated voice caption"
           ~reason:"UTF-8" [ "as_voice_message", `Bool true ];
         check bool "neither caption requested approval" true
           (Masc.Keeper_approval_queue.list_pending_entries_for_workspace ~base_path = Ok []);
         refused "host-only metadata" ~reason:Uploads.field [ Uploads.field, `List [] ];
         stage [id; store_opaque store] [];
         let added = put ~retention:Attachment_store.Durable ~filename:"added-after-approval.png"
           ~declared_mime:"image/png" tiny_png in
         check (option string) "the same content now has a name" (Some "added-after-approval.png") added.filename;
         let _, continuation_channel, gate_grant, replay = resolve_held_post ~base_path in
         (match replay with
          | Masc.Keeper_connector_post_replay.Replay_discord_post { input = `Assoc fields; _ } ->
            check bool "new post includes a frozen name" true (List.mem_assoc Uploads.field fields)
          | _ -> fail "expected a Discord file post");
         let sent = ref [] in
         let result =
           Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
             ~config ~meta ~continuation_channel ~gate_grant
             ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
                 ~attachments ~on_posted:_ ~on_file_post ->
               (match attachments with
                | Some (Channel_gate_discord_state.Uploads (file, [binary])) ->
                  sent := (Discord_rest_client.upload_filename file,
                           Discord_rest_client.upload_filename binary,
                           Discord_rest_client.upload_media_type binary) :: !sent
                | _ -> fail "expected both approved uploads");
               discord_file_sent ~on_file_post "377700000000000002") replay
         in
         (match result.disposition with
          | Tool_result.Completed () -> ()
          | Tool_result.Deferred () | Tool_result.Failed _ -> fail result.raw_output);
         check (list (triple string string string)) "Discord keeps approved names and opaque MIME"
           ["file-1.png", "file-2.bin", "application/octet-stream"] !sent;
         assert_post_group ~base_path ~keeper:"alice" ~service:"discord"
           ~expected:"confirmed" ~count:2 ["377700000000000002"];
         check (list string) "Discord timeline records the approved names" ["file-1.png"; "file-2.bin"]
           (List.concat_map uploaded_names (confirmed_uploads ~base_path)))
       else (
         (* The raw files fit exactly, leaving no room for JSON or framing. *)
         let padding = Discord_rest_client.max_message_request_bytes - 2 * String.length tiny_png in
         let large = put ~retention:Attachment_store.Durable ~declared_mime:"image/png"
           (tiny_png ^ String.make padding '\000') in
         refused ~others:[large.id] "oversized ordinary post" ~reason:"25 MiB" [];
         refused ~others:[large.id] "oversized presentation" ~reason:"25 MiB"
           [ "components", `List [Discord_components.display "사진"] ];
         check bool "oversized document never requested approval" true
           (Masc.Keeper_approval_queue.list_pending_entries_for_workspace ~base_path = Ok []);
         let hidden_id = (put ~filename:"private.mid" ~declared_mime:"audio/midi" tiny_midi).id in
         let file id = Discord_components.file ~url:("attachment://" ^ id) in
         let hidden = `Assoc [ "type", `Int 17; "spoiler", `Bool true;
                               "components", `List [file hidden_id; file id] ] in
         let item = `Assoc [ "media", `Assoc [ "url", `String ("attachment://" ^ id) ];
                              "description", `String "증가 추세" ] in
         stage [hidden_id; id]
           [ "components", `List [ hidden; Discord_components.display "분기 매출";
                                   `Assoc [ "type", `Int 12; "items", `List [item] ] ] ];
         let renamed = put ~retention:Attachment_store.Durable ~filename:"added-while-pending.png"
           ~declared_mime:"image/png" tiny_png in
         check string "same approved bytes" id renamed.id;
         check (option string) "filename added during approval" (Some "added-while-pending.png")
           renamed.filename;
         replay_approved_document ~config ~base_path ~meta ~hidden_id ~attachment_id:id))
