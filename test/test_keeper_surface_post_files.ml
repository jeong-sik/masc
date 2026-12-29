open Alcotest
open Test_keeper_surface_post_fixture

module Store = Masc.Keeper_chat_store
module SP = Masc.Keeper_surface_post
module Uploads = Masc.Keeper_post_uploads

let test_discord_files_args_decode () =
  let id = attachment_id in
  let decode ?(surface = "discord") fields = SP.discord_files_of_args ~surface (`Assoc fields) in
  let ids values = ("attachment_ids", `List (List.map (fun v -> `String v) values)) in
  check bool "absent decodes to text only" true (decode [] = Ok SP.Text_only);
  check bool "ids keep their order" true
    (decode [ ids [ id 'b'; id 'a' ] ] = Ok (SP.Files (digest 'b', [ digest 'a' ])));
  check bool "as_voice_message false is files" true
    (decode [ ids [ id 'a' ]; ("as_voice_message", `Bool false) ]
     = Ok (SP.Files (digest 'a', [])));
  check bool "one id as a voice message" true
    (decode [ ids [ id 'a' ]; ("as_voice_message", `Bool true) ]
     = Ok (SP.Voice_message (digest 'a')));
  let refused label = function
    | Error (_ : string) -> ()
    | Ok _ -> fail (label ^ " was accepted")
  in
  refused "files on Slack" (decode ~surface:"slack" [ ids [ id 'a' ] ]);
  refused "files on the dashboard" (decode ~surface:"dashboard" [ ids [ id 'a' ] ]);
  refused "a voice flag on Slack" (decode ~surface:"slack" [ ("as_voice_message", `Bool false) ]);
  refused "empty array" (decode [ ("attachment_ids", `List []) ]);
  refused "repeated id" (decode [ ids [ id 'a'; id 'a' ] ]);
  refused "malformed id" (decode [ ids [ "att_xyz" ] ]);
  refused "non-string id" (decode [ ("attachment_ids", `List [ `Int 1 ]) ]);
  refused "non-array" (decode [ ("attachment_ids", `String (id 'a')) ]);
  refused "repeated attachment_ids" (decode [ ids [ id 'a' ]; ids [ id 'b' ] ]);
  refused "a voice message without a file" (decode [ ("as_voice_message", `Bool true) ]);
  refused "a voice message with two files"
    (decode [ ids [ id 'a'; id 'b' ]; ("as_voice_message", `Bool true) ]);
  refused "a non-boolean voice flag"
    (decode [ ids [ id 'a' ]; ("as_voice_message", `String "true") ]);
  let distinct n = ids (List.init n (fun i -> "att_" ^ Printf.sprintf "%064x" i)) in
  check bool "ten files fit one Discord message" true
    (match decode [ distinct 10 ] with
     | Ok (SP.Files (_, rest)) -> List.length rest = 9
     | Ok (SP.Text_only | SP.Voice_message _) | Error _ -> false);
  refused "an eleventh file" (decode [ distinct 11 ])

(* Before approval a post may name only files its Keeper may read, and a voice
   message only sound. The check changes no file. Promotion makes them
   durable, so the Keeper's later ephemeral files cannot evict them while the
   post waits for an operator. *)
let test_discord_attachments_held_before_approval () =
  let base_path = Filename.temp_dir "surface-post-held-" "" in
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let store = Attachment_store.create ~base_path in
       let alice_file ~mime ~filename bytes =
         match
           Attachment_store.put ~declared_mime:mime ~filename
             ~origin:Attachment_store.Model_generated ~created_by:"alice"
             ~retention:(Attachment_store.Ephemeral { keeper = "alice" })
             store ~bytes
         with
         | Ok (meta : Attachment_store.meta) -> meta.sha256
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let cat = alice_file ~mime:"image/png" ~filename:"cat.png" tiny_png in
       let held keeper named =
         let files =
           match named with
           | first :: rest -> SP.Files (first, rest)
           | [] -> SP.Text_only
         in
         Masc.Keeper_discord_post_files.held
           ~base_path ~keeper files
       in
       let retention_of sha256 =
         match Attachment_store.get_meta_by_sha256 store ~sha256 with
         | Ok (Some (meta : Attachment_store.meta)) -> meta.retention
         | Ok None -> fail "the attachment vanished"
         | Error error -> fail (Attachment_store.get_error_to_string error)
       in
       let retention () = retention_of cat in
       let ephemeral = Attachment_store.Ephemeral { keeper = "alice" } in
       check bool "another keeper's ephemeral file is refused" true
         (Result.is_error (held "bob" [ cat ]));
       check bool "a refused check leaves the file ephemeral" true
         (retention () = Attachment_store.Ephemeral { keeper = "alice" });
       check bool "an absent file is refused" true
         (Result.is_error (held "alice" [ digest 'f' ]));
       check bool "a post with one absent file is refused" true
         (Result.is_error (held "alice" [ cat; digest 'f' ]));
       check bool "its readable file stays ephemeral" true (retention () = ephemeral);
       (match held "alice" [ cat ] with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "a passed check changes no file" true (retention () = ephemeral);
       let promoted files =
         Masc.Keeper_discord_post_files.promoted ~base_path ~keeper:"alice"
           files
       in
       (match promoted (SP.Files (cat, [])) with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "the promoted file is durable" true
         (retention () = Attachment_store.Durable);
       (* A voice message must be sound MASC can transcode. *)
       let voice sha256 =
         Masc.Keeper_discord_post_files.held
           ~base_path ~keeper:"alice" (SP.Voice_message sha256)
       in
       let midi = alice_file ~mime:"audio/midi" ~filename:"riff.mid" tiny_midi in
       check bool "a MIDI voice message is refused" true (Result.is_error (voice midi));
       check bool "the refused MIDI file stays ephemeral" true
         (retention_of midi = ephemeral);
       let png = alice_file ~mime:"image/png" ~filename:"dog.png" (tiny_png ^ "dog") in
       check bool "an image voice message is refused" true (Result.is_error (voice png));
       check bool "the refused image stays ephemeral" true (retention_of png = ephemeral);
       let wav = alice_file ~mime:"audio/wav" ~filename:"hello.wav" tiny_wav in
       (match voice wav with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "the checked sound stays ephemeral" true (retention_of wav = ephemeral);
       (match promoted (SP.Voice_message wav) with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "the promoted sound is durable" true
         (retention_of wav = Attachment_store.Durable))

let test_files_become_durable_only_at_the_gate = staged_post ~rich:false

(* keeper_voice_speak's clip becomes the Keeper's ephemeral attachment, and a
   voice post naming that id passes the check before approval. A clip that
   cannot be read is reported in the result, not raised. *)
let test_spoken_clip_is_a_voice_message_file () =
  let base_path = Filename.temp_dir "surface-post-spoken-" "" in
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let spoken audio_file =
         Masc.Keeper_tool_voice_runtime.For_testing.with_clip_attachment
           ~base_dir:base_path ~keeper:"alice" ~audio_file
           [ ("status", `String "spoken") ]
       in
       let clip = Filename.concat base_path "reply.wav" in
       Fs_compat.save_file clip tiny_wav;
       let open Yojson.Safe.Util in
       let result = spoken clip in
       check string "the speak result is kept" "spoken"
         (result |> member "status" |> to_string);
       let sha256 =
         result |> member "attachment_id" |> to_string |> Attachment_store.parse_id
         |> Result.get_ok
       in
       let store = Attachment_store.create ~base_path in
       (match Attachment_store.get_meta_by_sha256 store ~sha256 with
        | Ok (Some (meta : Attachment_store.meta)) ->
          check string "stored as WAV, read from the bytes" "audio/wav"
            (Attachment_store.mime_type_of_content meta.content);
          check bool "the Keeper's ephemeral file" true
            (meta.retention = Attachment_store.Ephemeral { keeper = "alice" })
        | Ok None -> fail "the clip is not in the attachment store"
        | Error error -> fail (Attachment_store.get_error_to_string error));
       (match
          Masc.Keeper_discord_post_files.held
            ~base_path ~keeper:"alice" (SP.Voice_message sha256)
        with
        | Ok () -> ()
        | Error detail -> fail detail);
       let unread = spoken (Filename.concat base_path "gone.wav") in
       check bool "an unreadable clip has no attachment_id" true
         (unread |> member "attachment_id" = `Null);
       check bool "and says why" true
         (match unread |> member "attachment_error" with
          | `String detail -> String.length detail > 0
          | _ -> false))

let test_approved_discord_input_carries_files () =
  let input files =
    Masc.Keeper_connector_post_replay.connector_post_gate_input
      ~connector:"discord" ~channel_id:"123" ~content:"그림이에요"
      ~mention_user_ids:[] ~discord_files:files ()
  in
  let round_trip files =
    match
      Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
        (input files)
    with
    | Ok (Masc.Keeper_connector_post_replay.Replay_discord_post { files; _ }) -> files
    | Ok _ -> fail "a Discord post decoded as another connector"
    | Error detail -> fail detail
  in
  check bool "approved files keep their order" true
    (round_trip (SP.Files (digest 'b', [ digest 'a' ])) = SP.Files (digest 'b', [ digest 'a' ]));
  check bool "an approved voice message stays one" true
    (round_trip (SP.Voice_message (digest 'c')) = SP.Voice_message (digest 'c'));
  (match input SP.Text_only with
   | `Assoc fields ->
     check bool "text-only input names no files" false
       (List.mem_assoc "attachment_ids" fields || List.mem_assoc "as_voice_message" fields)
   | _ -> fail "approved input is not an object");
  match
    Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
      (`Assoc
         [ "connector", `String "discord"; "channel_id", `String "123"
         ; "content", `String "x"; "mention_user_ids", `List []
         ; "attachment_ids", `List [ `String "att_xyz" ]
         ])
  with
  | Error _ -> ()
  | Ok _ -> fail "an approved input with a malformed id decoded"

let test_upload_metadata () =
  let module Store = Attachment_store in
  let base_path = Filename.temp_dir "approval-metadata-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let store = Store.create ~base_path in
  let put ?filename bytes =
    match Store.put ?filename ~declared_mime:"text/plain" ~origin:Model_generated
            ~created_by:"alice" ~retention:Durable store ~bytes with
    | Ok stored -> stored
    | Error detail -> fail (Store.put_error_to_string detail)
  in
  let first = put ~filename:"private.txt" "first" and second = put "second" in
  let ids = [first.sha256; second.sha256] in
  let approved = Uploads.capture ~base_path ~redact:(fun _ -> "공유.txt") ids |> Result.get_ok in
  let fields = Uploads.fields approved in
  check bool "unredacted file name omitted" false
    (String_util.contains_substring (Yojson.Safe.to_string (`Assoc fields)) "private.txt");
  let reopened = Uploads.decode ~ids fields |> Result.get_ok in
  check (result string string) "redacted name" (Ok "공유.txt") (Uploads.filename reopened ~index:1 first);
  let second = put ~filename:"new-name.txt" "second" in
  check (result string string) "same approved bytes after rename" (Ok "file-2.txt")
    (Uploads.filename reopened ~index:2 second);
  let old = Uploads.decode ~ids [] |> Result.get_ok in
  check (result string string) "old records never republish a current name" (Ok "file-1.txt")
    (Uploads.filename old ~index:1 first);
  let refused label outcome = check bool label true (Result.is_error outcome) in
  refused "wrong file" (Uploads.filename reopened ~index:1 second);
  refused "changed MIME" (Uploads.filename reopened ~index:1 {first with content = Store.Opaque_binary});
  refused "changed length" (Uploads.filename reopened ~index:1 {first with bytes = first.bytes + 1});
  refused "repeated metadata" (Uploads.decode ~ids (fields @ fields));
  refused "unexpected metadata" (Uploads.decode ~ids:[] fields);
  refused "different order" (Uploads.decode ~ids:(List.rev ids) fields);
  refused "missing upload" (Uploads.decode ~ids:[first.sha256] fields);
  refused "wrong type" (Uploads.decode ~ids [Uploads.field, `String "file"]);
  let raw attrs = [Uploads.field, `List [`Assoc attrs]] in
  let valid = ["id", `String first.id; "bytes", `Int first.bytes;
               "mime_type", `String (Store.mime_type_of_content first.content)] in
  let name value = "filename", `String value in
  List.iter (fun attrs -> refused "invalid name or extra field"
    (Uploads.decode ~ids:[first.sha256] (raw (attrs @ valid))))
    [[name "../escape.txt"]; [name ""]; [name "a"; name "a"]; [name "a"; "unexpected", `Null]];
  let hex = Agent_core_sha256.to_hex first.sha256 in
  let sidecar = Filename.concat (Store.root_dir store)
      (Printf.sprintf "meta/%s/%s.json" (String.sub hex 0 2) hex) in
  let original = Yojson.Safe.from_file sidecar |> Yojson.Safe.Util.to_assoc in
  let replace key value =
    Yojson.Safe.to_file sidecar (`Assoc ((key, value) :: List.remove_assoc key original))
  in
  let capture () = Uploads.capture ~base_path ~redact:Fun.id [first.sha256] in
  List.iter (fun mime ->
    replace "mime_type" (`String mime);
    refused "noncanonical MIME before approval" (capture ());
    let attrs = name "file.txt" :: ("mime_type", `String mime) :: List.remove_assoc "mime_type" valid in
    refused "noncanonical MIME in approval" (Uploads.decode ~ids:[first.sha256] (raw attrs)))
    ["application/unknown"; "image/jpg"; "text/plain; charset=utf-8"; "APPLICATION/OCTET-STREAM"];
  replace "kind" (`String "image");
  refused "a stored kind that its MIME type contradicts" (capture ());
  (* The sidecar and approval agree, but the actual blob is shorter. *)
  replace "bytes" (`Int (first.bytes + 1));
  let approved = capture () |> Result.get_ok in
  refused "an inconsistent approved length cannot reach delivery"
    (Uploads.load approved ~index:1 store ~sha256:first.sha256)
;;

let test_slack_files_args_and_replay () =
  let id = attachment_id in
  let decode ?(surface = "slack") fields =
    SP.slack_files_of_args ~surface (`Assoc fields)
  in
  let ids values = ("attachment_ids", `List (List.map (fun v -> `String v) values)) in
  check bool "absent decodes to text only" true
    (decode [] = Ok SP.Slack_text_only);
  check bool "ids keep their order on Slack" true
    (decode [ ids [ id 'b'; id 'a' ] ]
     = Ok (SP.Slack_files (digest 'b', [ digest 'a' ])));
  let refused label = function
    | Error (_ : string) -> ()
    | Ok _ -> fail (label ^ " was accepted")
  in
  refused "as_voice_message on Slack"
    (decode [ ids [ id 'a' ]; ("as_voice_message", `Bool true) ]);
  refused "as_voice_message false on Slack"
    (decode [ ("as_voice_message", `Bool false) ]);
  refused "files on dashboard" (decode ~surface:"dashboard" [ ids [ id 'a' ] ]);
  refused "empty array" (decode [ ("attachment_ids", `List []) ]);
  refused "repeated id" (decode [ ids [ id 'a'; id 'a' ] ]);
  refused "malformed id" (decode [ ids [ "att_xyz" ] ]);
  let distinct n =
    ids (List.init n (fun i -> "att_" ^ Printf.sprintf "%064x" i))
  in
  check bool "ten files fit one Slack batch" true
    (match decode [ distinct 10 ] with
     | Ok (SP.Slack_files (_, rest)) -> List.length rest = 9
     | Ok SP.Slack_text_only | Error _ -> false);
  refused "eleventh Slack file" (decode [ distinct 11 ]);
  let slack_input ?approved ?(blocks = []) ?(thread_ts = Some "1700000000.000100") files =
    Masc.Keeper_connector_post_replay.connector_post_gate_input
      ~connector:"slack" ~channel_id:"CFILES" ~content:"차트 공유해요"
      ~mention_user_ids:[ "U123ABC" ] ?thread_ts
      ~blocks ?approved ~slack_files:files ()
  in
  let divider = `Assoc [ "type", `String "divider" ] in
  let dividers n = List.init n (fun _ -> divider) in
  (* Beside files, custom blocks follow the mentions and content, and the
     whole message is counted: one mention block and one content block leave
     room for 48 of the Keeper's own. *)
  let file_post_blocks blocks =
    Masc.Keeper_surface_slack_post.slack_post_blocks
      ~mention_user_ids:[ "U123ABC" ] ~content:"차트 공유해요"
      (SP.Slack_files (digest 'b', [])) blocks
  in
  check bool "files alone carry no blocks" true (file_post_blocks None = Ok []);
  let block_has affix block =
    Astring.String.is_infix ~affix (Yojson.Safe.to_string block)
  in
  let beside_files =
    match file_post_blocks (Some [ divider ]) with
    | Ok blocks -> blocks
    | Error detail -> fail detail
  in
  (match beside_files with
   | [ mention; text; last ] ->
     check bool "mentions come first" true (block_has "<@U123ABC>" mention);
     check bool "content comes second" true (block_has "차트 공유해요" text);
     check bool "the Keeper's block comes last" true (last = divider)
   | other ->
     fail (Printf.sprintf "expected mention, content, divider; got %d blocks"
             (List.length other)));
  check string "a file comment escapes mentions it was not given"
    "<@U123ABC>\n&lt;!channel&gt; &lt;@U999&gt; a&amp;b"
    (Masc.Keeper_chat_slack_blocks.file_comment_text ~mention_user_ids:[ "U123ABC" ]
       "<!channel> <@U999> a&b");
  check bool "48 own blocks fit beside files" true
    (Result.is_ok (file_post_blocks (Some (dividers 48))));
  check bool "49 own blocks do not fit beside files" true
    (Result.is_error (file_post_blocks (Some (dividers 49))));
  (match
     Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
       (slack_input ~blocks:beside_files (SP.Slack_files (digest 'b', [])))
   with
   | Ok (Masc.Keeper_connector_post_replay.Replay_slack_post { blocks; files; _ }) ->
     check int "approved blocks beside files are kept" 3 (List.length blocks);
     check bool "approved files are kept beside blocks" true
       (files = SP.Slack_files (digest 'b', []))
   | Ok _ -> fail "Slack post decoded as another connector"
   | Error detail -> fail detail);
  check bool "approved file post over 50 blocks is refused" true
    (Result.is_error
       (Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
          (slack_input ~blocks:(dividers 51) (SP.Slack_files (digest 'b', [])))));
  (match
     Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
       (slack_input (SP.Slack_files (digest 'b', [ digest 'a' ])))
   with
   | Ok (Masc.Keeper_connector_post_replay.Replay_slack_post { files; _ } as replay) ->
     check bool "approved Slack files keep order" true
       (files = SP.Slack_files (digest 'b', [ digest 'a' ]));
     check (option string) "call summary names file count"
       (Some "slack CFILES: 차트 공유해요 (+2 files)")
       (Masc.Keeper_connector_post_replay.connector_post_call_summary replay)
   | Ok _ -> fail "Slack post decoded as another connector"
   | Error detail -> fail detail);
  (match slack_input SP.Slack_text_only with
   | `Assoc fields ->
     check bool "text-only Slack gate input omits attachment_ids" false
       (List.mem_assoc "attachment_ids" fields)
   | _ -> fail "approved input is not an object");
  let previous = Env_config_slack.connector_state () in
  let base_path = Filename.temp_dir "surface-post-slack-files-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous;
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "slack-files-test"));
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok m -> m
         | Error detail -> fail detail
       in
       let store = Attachment_store.create ~base_path in
       let draft =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"draft.png"
             ~origin:Attachment_store.Model_generated ~created_by:"alice"
             ~retention:(Attachment_store.Ephemeral { keeper = "alice" })
             store ~bytes:(tiny_png ^ "slack-ephemeral")
         with
         | Ok (m : Attachment_store.meta) -> m.sha256
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       let retention_of sha256 =
         match Attachment_store.get_meta_by_sha256 store ~sha256 with
         | Ok (Some (m : Attachment_store.meta)) -> m.retention
         | Ok None -> fail "Slack ephemeral attachment vanished"
         | Error err -> fail (Attachment_store.get_error_to_string err)
       in
       let ephemeral = Attachment_store.Ephemeral { keeper = "alice" } in
       check bool "another keeper's ephemeral Slack file is refused" true
         (Result.is_error
            (Masc.Keeper_surface_slack_post.slack_files_held
               ~base_path ~keeper:"bob" (SP.Slack_files (draft, []))));
       check bool "refused Slack check leaves file ephemeral" true
         (retention_of draft = ephemeral);
       (match
          Masc.Keeper_surface_slack_post.slack_files_held
            ~base_path ~keeper:"alice" (SP.Slack_files (draft, []))
        with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "passed Slack hold check leaves file ephemeral" true
         (retention_of draft = ephemeral);
       (match
          Masc.Keeper_surface_slack_post.slack_files_promoted
            ~base_path ~keeper:"alice" (SP.Slack_files (draft, []))
        with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "promoted Slack file becomes durable" true
         (retention_of draft = Attachment_store.Durable);
       let png =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"chart.png"
             ~origin:Attachment_store.Model_generated ~created_by:"alice"
             ~retention:Attachment_store.Durable store ~bytes:tiny_png
         with
         | Ok (m : Attachment_store.meta) -> m.sha256
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       (* 50 own blocks are allowed alone, but beside files the content is a
          block too, so the message would carry 51. It is refused before any
          target, approval or upload. *)
       let over_limit_res =
         Masc.Keeper_surface_post_tool.surface_post_with_outcome
           ~config ~meta ~release_post:no_answer_cable
           ~args:
             (`Assoc
                [ "surface", `String "slack"
                ; "content", `String "차트 공유해요"
                ; "blocks", `List (dividers 50)
                ; "attachment_ids", `List [ `String (Attachment_store.id_of_sha256 png) ]
                ])
           ()
       in
       (match
          over_limit_res.disposition,
          over_limit_res.failure_effect_disposition
        with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          fail "a file post over 50 blocks must fail Proven_pre_effect");
       check bool "the refusal names the 51 blocks" true
         (Astring.String.is_infix ~affix:"carries 51 blocks" over_limit_res.raw_output);
       let module F = Masc_test_rbac_fixture in
       F.with_fixture ~base_path ~operator_keepers:[ meta.name ]
       @@ fun fx ->
       Env_config_slack.configure_connector Env_config_slack.Enabled;
       let team = "T1" and app_id = "AFILES1" and user = "U123ABC" in
       ignore (F.register_slack_owner fx ~keeper:meta.name ~owner:fx.admin_user_id
                 ~team ~user ~app_id);
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ meta.name, Slack_apps.Starting { bot_token = "own-files" } ];
       (let bot : Slack_app.bot_identity =
          { bot_user_id = "UFILESBOT"; team_id = team; bot_app_id = app_id
          ; bot_name = None; team_name = None }
        in
        match
          Slack_apps.claim_keeper_hello ~keeper_name:meta.name ~bot ~app_id:(Some bot.bot_app_id)
        with
        | Ok () -> ()
        | Error (_ : Slack_app.identity_rejection) -> fail "the hello did not open the app");
       let origin =
         Keeper_continuation_channel.slack ~sender_team_id:(Some team) ~team_id:(Some team)
           ~channel_id:"CFILES" ~thread_ts:(Some "1700000000.000100")
           ~user_id:user
         |> Result.get_ok
       in
       let registration = F.slack_owner_link fx ~keeper:meta.name |> Authz_record.Hash.to_hex in
       let slack_cont =
         Keeper_continuation_channel.with_slack_registration origin registration |> Result.get_ok
       in
       let replay ?approved ?(blocks = []) ?(thread_ts = Some "1700000000.000100") files =
         let input = slack_input ?approved ~blocks ~thread_ts files in
         match Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input input with
         | Ok replay -> replay
         | Error detail -> fail detail
       in
       let approved = Uploads.capture ~base_path ~redact:Fun.id [png] |> Result.get_ok in
       let put ?filename () =
         match Attachment_store.put ?filename ~declared_mime:"text/plain"
             ~origin:Model_generated ~created_by:"alice" ~retention:Durable store ~bytes:"report" with
         | Ok stored -> stored
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let unnamed = put () in
       let binary = store_opaque ~filename:"staging/report.bin" store in
       install_upload_approval ~config ~meta ~base_path;
       let waiting = Masc.Keeper_surface_post_tool.surface_post_with_outcome
           ~config ~meta ~release_post:no_answer_cable ~continuation_channel:slack_cont
           ~args:(`Assoc [ "surface", `String "slack"; "content", `String "보고서"
                         ; "attachment_ids", `List [`String unnamed.id; `String binary] ]) () in
       (match waiting.disposition with
        | Tool_result.Deferred () -> ()
        | Tool_result.Failed _ | Tool_result.Completed () -> fail waiting.raw_output);
       let updated = put ~filename:"outside-approval.txt" () in
       check (option string) "store gained a title" (Some "outside-approval.txt") updated.filename;
       let _, continuation_channel, gate_grant, request = resolve_held_post ~base_path in
       (match request with
        | Masc.Keeper_connector_post_replay.Replay_slack_post {input = `Assoc fields; _} ->
          check bool "Slack records the approved name" true (List.mem_assoc Uploads.field fields)
        | _ -> fail "missing Slack file post");
       let received = ref [] in
       let posted = Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
          ~config ~meta ~continuation_channel ~gate_grant
          ~slack_files_send:(fun ~channel_id:_ ~thread_ts:_ ~message:_ ~files ->
            received := List.map (fun (file : Slack_rest_client.upload_file_spec) ->
              file.filename, file.title, file.bytes) files;
            Ok ["FREPORT"; "FBINARY"]) request in
       (match posted.disposition with
        | Tool_result.Completed () -> ()
        | Tool_result.Failed _ | Tool_result.Deferred () -> fail posted.raw_output);
       check (list (triple string (option string) string)) "Slack preserves names, titles and bytes"
         ["file-1.txt", Some "file-1.txt", "report"; "report.bin", Some "report.bin", opaque_bytes]
         !received;
       assert_post_group ~base_path ~keeper:"alice" ~service:"slack"
         ~expected:"confirmed" ~count:2 ["FREPORT"; "FBINARY"];
       check (list string) "Slack timeline records the approved names" ["file-1.txt"; "report.bin"]
         (List.concat_map uploaded_names (confirmed_uploads ~base_path));
       (* Reload a pre-registration request while the same account and app
          are open. Even an approval cannot bind it to today's installation. *)
       let input = slack_input ~approved (SP.Slack_files (png, [])) in
       (match Masc.Keeper_approval_queue.submit_pending
                ~origin:Keeper_approval_origin.unavailable ~base_path
                ~keeper_name:meta.name ~tool_name:Masc.Keeper_gate.connector_post_gate_operation
                ~input ~call_summary:None ~continuation_channel:origin () with
        | Ok _ -> ()
        | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
       let _, continuation_channel, gate_grant, request = resolve_held_post ~base_path in
       let refused = Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel ~gate_grant
           ~slack_files_send:(fun ~channel_id:_ ~thread_ts:_ ~message:_ ~files:_ ->
             fail "an unregistered post must not reach Slack") request in
       (match refused.disposition, refused.failure_effect_disposition with
        | Tool_result.Failed Tool_result.Policy_rejection, Tool_result.Proven_pre_effect -> ()
        | _ -> fail "an old Slack request must fail before posting");
       check bool "a missing registration calls for a new request" true
         (Astring.String.is_infix
            ~affix:"The original Slack app registration is missing. Start a new post request in Slack."
            refused.raw_output);
       (* A replay executes an approved post, but this one carries no one-shot
          grant, so the Gate decides it again. The workspace is still in the
          default mode, where the replay defers instead of sending. Switch to
          Always_allow to exercise replay execution, as the sibling replay
          tests do. *)
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let observed = ref None in
       let res =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:slack_cont
           ~slack_files_send:
             (fun ~channel_id ~thread_ts ~message ~files ->
                observed :=
                  Some
                    ( channel_id
                    , thread_ts
                    , message
                    , List.map
                        (fun (f : Slack_rest_client.upload_file_spec) ->
                           (f.filename, f.content_type))
                        files );
                Ok [ "F_UPLOADED_1" ])
           (replay ~approved (SP.Slack_files (png, [])))
       in
       check bool "Slack file replay succeeded" true
         (res.disposition = Tool_result.Completed ());
       (match List.rev (Store.load ~base_dir:base_path ~keeper_name:meta.name) with
        | row :: _ ->
          check (option string) "a thread upload's file id cannot confirm a message"
            None row.external_message_id
        | [] -> fail "missing Slack file reply");
       check bool "Slack file upload received channel, thread, mention comment, and file"
         true
         (!observed
          = Some
              ( "CFILES"
              , Some "1700000000.000100"
              , Slack_rest_client.Comment "<@U123ABC>\n차트 공유해요"
              , [ ("chart.png", "image/png") ] ));
       let shared_with = ref None in
       let with_blocks_res =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:slack_cont
           ~slack_send:(fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
             fail "blocks beside files must not go through chat.postMessage")
           ~slack_files_send:(fun ~channel_id:_ ~thread_ts:_ ~message ~files ->
             shared_with := Some (message, List.length files);
             Ok [ "F_UPLOADED_2" ])
           (replay ~blocks:beside_files (SP.Slack_files (png, [])))
       in
       check bool "Slack blocks-and-file replay succeeded" true
         (with_blocks_res.disposition = Tool_result.Completed ());
       (match !shared_with with
        | Some (Slack_rest_client.Blocks (first, rest), 1) ->
          check bool "the upload shares the approved blocks, no comment" true
            (first :: rest = beside_files)
        | Some (Slack_rest_client.Comment _, _) ->
          fail "blocks beside files must not become a comment"
        | Some (Slack_rest_client.Blocks _, n) ->
          fail (Printf.sprintf "expected one shared file, got %d" n)
        | None -> fail "the upload was not called");
       let root_upload =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta
           ~slack_files_send:(fun ~channel_id:_ ~thread_ts ~message:_ ~files:_ ->
             check (option string) "top-level upload" None thread_ts;
             Ok [ "F_UPLOADED_3" ])
           (replay ~thread_ts:None (SP.Slack_files (png, []))) in
       check bool "top-level file posted" true (root_upload.disposition = Tool_result.Completed ());
       (match List.rev (Store.load ~base_dir:base_path ~keeper_name:meta.name) with
        | { surface = Some (Masc.Surface_ref.Slack { thread_ts; _ }); external_message_id; _ } :: _ ->
          check (option string) "an upload ID is not a thread" None thread_ts;
          check (option string) "an upload ID is not a message timestamp" None external_message_id
        | _ -> fail "missing Slack file receipt");
       assert_post_group ~base_path ~keeper:meta.name ~service:"slack" ~expected:"confirmed" ~count:1 [];
       List.iter (fun (failure, expected) ->
         let failed =
           Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
             ~config ~meta ~continuation_channel:slack_cont
             ~slack_files_send:(fun ~channel_id:_ ~thread_ts:_ ~message:_ ~files:_ -> Error failure)
             (replay (SP.Slack_files (png, []))) in
         check bool "Slack declined or lost the request" true
           (match failed.disposition with Tool_result.Failed _ -> true | _ -> false);
         assert_post_group ~base_path ~keeper:meta.name ~service:"slack" ~expected ~count:1 [])
         [Slack_rest_client.refusal_of_code "invalid_blocks", "not_sent";
          Slack_rest_client.Other "response lost", "unconfirmed"];
       let missing_res =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:slack_cont
           ~slack_files_send:(fun ~channel_id:_ ~thread_ts:_ ~message:_ ~files:_ ->
             fail "missing file must fail before calling Slack")
           (replay (SP.Slack_files (digest 'e', [])))
       in
       assert_post_group ~base_path ~keeper:meta.name ~service:"slack" ~expected:"not_sent" ~count:1 [];
       (match missing_res.disposition, missing_res.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          fail "missing Slack file must fail Proven_pre_effect"))

let suites =
  [ ( "files"
    , [ test_case "attachment_ids and as_voice_message decode closes its domain" `Quick
            test_discord_files_args_decode
      ; test_case "approved Discord input carries files and voice" `Quick
            test_approved_discord_input_carries_files
      ; test_case "approved file metadata is immutable and ordered" `Quick test_upload_metadata
      ; test_case "Slack attachment_ids args, gate input, and file upload replay" `Quick
            test_slack_files_args_and_replay
      ; test_case "attachments are held before approval" `Quick
            test_discord_attachments_held_before_approval
      ; test_case "files become durable only at the gate" `Quick
            test_files_become_durable_only_at_the_gate
      ; test_case "a spoken clip is a voice message file" `Quick
            test_spoken_clip_is_a_voice_message_file
      ] )
  ]
