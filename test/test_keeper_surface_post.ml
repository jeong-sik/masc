(* Keeper_surface_post target resolution + assistant-only
   store append.

   resolve_target is pure (surface label + channel arg + bindings in,
   target or error out). The Discord transport path needs a live REST
   client and stays operational; the dashboard persistence path is
   covered against a temp store here. *)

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

let own_app = Channel_gate_slack_state.Through_own_app { team_id = "T1" }
let resolve_slack ~slack_reach = SP.resolve_target ~surface:"slack" ~slack_reach

(* The [blocks] argument as the tool reads it, then as the post checks it. *)
let posted_blocks blocks =
  Result.bind
    (SP.blocks_of_args ~surface:"slack" (`Assoc [ "blocks", `List blocks ]))
    (Masc.Keeper_surface_slack_post.slack_post_blocks ~mention_user_ids:[] ~content:"note"
       SP.Slack_text_only)

(* ── resolve_target ─────────────────────────────────────────────── *)

let test_dashboard_always_resolves () =
  check (result target string) "no bindings needed" (Ok SP.To_dashboard)
    (resolve ~surface:"dashboard" ~channel_id:None ~bound_discord_channels:[] ())

let test_discord_unbound_is_error () =
  match resolve ~surface:"discord" ~channel_id:None ~bound_discord_channels:[] () with
  | Error message ->
      check bool "names the unbound condition" true
        (Astring.String.is_infix ~affix:"no Discord channel binding" message)
  | Ok _ -> fail "unbound discord must not resolve"

let test_discord_single_binding_resolves_implicitly () =
  check (result target string) "single binding"
    (Ok (SP.To_discord { channel_id = "98791450001" }))
    (resolve ~surface:"discord" ~channel_id:None
       ~bound_discord_channels:[ "98791450001" ] ())

let test_discord_multiple_bindings_require_channel_id () =
  (match
     resolve ~surface:"discord" ~channel_id:None
       ~bound_discord_channels:[ "111"; "222" ] ()
   with
  | Error message ->
      check bool "lists bound channels" true
        (Astring.String.is_infix ~affix:"111, 222" message)
  | Ok _ -> fail "ambiguous binding must not resolve");
  check (result target string) "explicit channel_id picks one"
    (Ok (SP.To_discord { channel_id = "222" }))
    (resolve ~surface:"discord" ~channel_id:(Some "222")
       ~bound_discord_channels:[ "111"; "222" ] ())

let test_discord_continuation_selects_exact_bound_channel () =
  let continuation_channel =
    match
      Keeper_continuation_channel.discord
        ~guild_id:(Some "guild")
        ~channel_id:"222"
        ~parent_channel_id:None
        ~thread_id:None
        ~user_id:"user"
        ()
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "typed continuation channel"
    (Ok (SP.To_discord { channel_id = "222" }))
    (resolve ~surface:"discord" ~channel_id:None ~continuation_channel
       ~bound_discord_channels:[ "111"; "222" ] ())

let test_discord_thread_continuation_stays_in_thread () =
  let continuation_channel =
    match
      Keeper_continuation_channel.discord
        ~guild_id:(Some "guild")
        ~channel_id:"thread-1"
        ~parent_channel_id:(Some "parent-1")
        ~thread_id:(Some "thread-1")
        ~user_id:"user"
        ()
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "thread continuation selects thread channel"
    (Ok (SP.To_discord { channel_id = "thread-1" }))
    (resolve ~surface:"discord" ~channel_id:None ~continuation_channel
       ~bound_discord_channels:[ "parent-1" ] ());
  check (result target string) "explicit thread channel remains in thread"
    (Ok (SP.To_discord { channel_id = "thread-1" }))
    (resolve ~surface:"discord" ~channel_id:(Some "thread-1")
       ~continuation_channel ~bound_discord_channels:[ "parent-1" ] ())

(* A server row covers the channels [covers] names, names no default target,
   and leaves a channel row exactly as it was. *)
let test_discord_server_binding_covers_its_channels () =
  let covers id = String.equal id "in-server" || String.equal id "server-parent" in
  check (result target string) "a channel of the bound server"
    (Ok (SP.To_discord { channel_id = "in-server" }))
    (resolve ~surface:"discord" ~channel_id:(Some "in-server")
       ~discord_server_covers:covers ~bound_discord_channels:[] ());
  check (result target string) "a thread whose parent is in the server"
    (Ok (SP.To_discord { channel_id = "thread-9" }))
    (resolve ~surface:"discord" ~channel_id:(Some "thread-9")
       ~discord_thread_parent:(function "thread-9" -> Some "server-parent" | _ -> None)
       ~discord_server_covers:covers ~bound_discord_channels:[] ());
  (match
     resolve ~surface:"discord" ~channel_id:(Some "elsewhere")
       ~discord_server_covers:covers ~bound_discord_channels:[ "111" ] ()
   with
   | Error message ->
     check bool "the refusal says a server covers a channel once its guild is named"
       true (Astring.String.is_infix ~affix:"nor in a bound server" message);
     check bool "and still lists the bound channels" true
       (Astring.String.is_infix ~affix:"111" message)
   | Ok _ -> fail "a channel outside every bound target must not resolve");
  (match
     resolve ~surface:"discord" ~channel_id:None ~discord_server_covers:covers
       ~bound_discord_channels:[] ()
   with
   | Error message ->
     check bool "a server names no default channel" true
       (Astring.String.is_infix ~affix:"bound to a Discord server" message)
   | Ok _ -> fail "a server binding alone must not pick a channel");
  (match
     resolve ~surface:"discord" ~channel_id:None ~discord_server_covers:covers
       ~bound_discord_channels:[ "111" ] ()
   with
   | Error _ -> ()
   | Ok _ -> fail "one channel row beside a server row is no longer the only target");
  check (result target string) "without a server row nothing changes"
    (Ok (SP.To_discord { channel_id = "111" }))
    (resolve ~surface:"discord" ~channel_id:None ~bound_discord_channels:[ "111" ] ())

let test_discord_thread_foreign_explicit_channel_is_error () =
  let continuation_channel =
    match
      Keeper_continuation_channel.discord
        ~guild_id:(Some "guild")
        ~channel_id:"thread-1"
        ~parent_channel_id:(Some "parent-1")
        ~thread_id:(Some "thread-1")
        ~user_id:"user"
        ()
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  match
    resolve ~surface:"discord" ~channel_id:(Some "thread-2")
      ~continuation_channel ~bound_discord_channels:[ "parent-1" ] ()
  with
  | Error message ->
      check bool "names the rejected channel" true
        (Astring.String.is_infix ~affix:"thread-2" message)
  | Ok _ -> fail "foreign explicit thread must not resolve"

let test_mismatched_continuation_does_not_select_channel () =
  let continuation_channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team")
        ~channel_id:"222"
        ~thread_ts:None
        ~user_id:"user"
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  match
    resolve ~surface:"discord" ~channel_id:None ~continuation_channel
      ~bound_discord_channels:[ "111"; "222" ] ()
  with
  | Error _ -> ()
  | Ok _ -> fail "a Slack continuation selected a Discord channel"

let test_discord_foreign_channel_id_is_error () =
  match
    resolve ~surface:"discord" ~channel_id:(Some "999")
      ~bound_discord_channels:[ "111" ] ()
  with
  | Error message ->
      check bool "names the rejected id" true
        (Astring.String.is_infix ~affix:"999" message)
  | Ok _ -> fail "foreign channel_id must not resolve"

let test_slack_without_an_open_own_app_is_error () =
  let refused label ~affix slack_reach =
    match resolve_slack ~slack_reach ~channel_id:(Some "C0AAA") () with
    | Error message ->
        check bool label true (Astring.String.is_infix ~affix message)
    | Ok _ -> fail (label ^ ": the post resolved")
  in
  refused "no app file" ~affix:"no Slack app of its own"
    (Channel_gate_slack_state.Unreachable Slack_app.No_app_file);
  refused "an app file that did not start" ~affix:"did not start"
    (Channel_gate_slack_state.Unreachable
       (Slack_app.App_not_started (Slack_app.Missing_token Slack_app.Bot_token)))

let test_slack_own_app_takes_a_channel_id () =
  (match resolve_slack ~slack_reach:own_app ~channel_id:None () with
   | Error message ->
       check bool "asks for channel_id" true
         (Astring.String.is_infix ~affix:"pass channel_id" message)
   | Ok _ -> fail "a post with no channel and no conversation resolved");
  check (result target string) "a channel id"
    (Ok (SP.To_slack { channel_id = "C0AAA"; thread_ts = None; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some " C0AAA ") ());
  match resolve_slack ~slack_reach:own_app ~channel_id:(Some "#general") () with
  | Error message ->
      check bool "a name is no id" true
        (Astring.String.is_infix ~affix:"not a Slack channel or DM id" message)
  | Ok _ -> fail "a channel name resolved"

let test_slack_continuation_selects_its_channel () =
  let continuation_channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team")
        ~channel_id:"C0BBB"
        ~thread_ts:(Some "thread")
        ~user_id:"user"
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "typed Slack continuation channel keeps its thread"
    (Ok
       (SP.To_slack
          { channel_id = "C0BBB"; thread_ts = Some "thread"; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:None ~continuation_channel ());
  check (result target string)
    "explicit continuation channel also keeps its thread"
    (Ok
       (SP.To_slack
          { channel_id = "C0BBB"; thread_ts = Some "thread"; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some "C0BBB") ~continuation_channel ());
  check (result target string)
    "explicit different channel posts to its root, not a foreign thread"
    (Ok (SP.To_slack { channel_id = "C0AAA"; thread_ts = None; blocks = None }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some "C0AAA") ~continuation_channel ())

let test_missing_native_origin_and_unknown_surface_are_errors () =
  List.iter
    (fun surface ->
      check bool (surface ^ " has no authorized destination") true
        (Result.is_error (resolve ~surface ~channel_id:None ~bound_discord_channels:[] ())))
    [ "telegram"; "imessage"; "openclaw" ]

(* ── set_blocks ─────────────────────────────────────────────────── *)

let test_set_blocks_attaches_to_slack () =
  let block = `Assoc [ ("type", `String "section") ] in
  let resolved =
    SP.set_blocks
      (SP.To_slack { channel_id = "C1"; thread_ts = None; blocks = None })
      (Some [ block ])
  in
  check (result target string) "blocks attached"
    (Ok
       (SP.To_slack
          { channel_id = "C1"; thread_ts = None; blocks = Some [ block ] }))
    (Ok resolved)

let test_set_blocks_ignores_other_targets () =
  let block = `Assoc [ ("type", `String "section") ] in
  check target "dashboard unchanged" SP.To_dashboard
    (SP.set_blocks SP.To_dashboard (Some [ block ]));
  check target "discord unchanged"
    (SP.To_discord { channel_id = "D1" })
    (SP.set_blocks (SP.To_discord { channel_id = "D1" }) (Some [ block ]))

(* ── delivery_target codec ──────────────────────────────────────── *)

let delivery_target_pp fmt = function
  | SP.Delivered_to_native route -> Format.fprintf fmt "native{%s}" (Yojson.Safe.to_string (Masc.Keeper_native_origin_reply.to_yojson route))
  | SP.Delivered_to_dashboard -> Format.fprintf fmt "dashboard"
  | SP.Delivered_to_discord { channel_id } ->
      Format.fprintf fmt "discord{%s}" channel_id
  | SP.Delivered_to_slack { channel_id; thread_ts } ->
      Format.fprintf fmt "slack{%s,%s}" channel_id
        (Option.value thread_ts ~default:"root")

let delivery_target : SP.delivery_target testable =
  testable delivery_target_pp ( = )

let test_delivery_target_json_round_trip () =
  List.iter
    (fun target ->
      match SP.delivery_target_of_yojson (SP.delivery_target_to_yojson target) with
      | Ok decoded -> check delivery_target "round trip" target decoded
      | Error message -> fail message)
    [ SP.Delivered_to_dashboard
    ; SP.Delivered_to_discord { channel_id = "D1" }
    ; SP.Delivered_to_slack { channel_id = "C1"; thread_ts = None }
    ; SP.Delivered_to_slack
        { channel_id = "C1"; thread_ts = Some "1700000000.000100" }
    ]

let test_delivery_target_decode_rejects_widened_input () =
  List.iter
    (fun json ->
      match SP.delivery_target_of_yojson json with
      | Error _ -> ()
      | Ok _ -> fail "widened delivery target must not decode")
    [ `Assoc [ ("kind", `String "telegram") ]
    ; `Assoc [ ("kind", `String "slack") ]
    ; `Assoc [ ("kind", `String "slack"); ("channel_id", `String " ") ]
    ; `Assoc
        [ ("kind", `String "slack")
        ; ("channel_id", `String "C1")
        ; ("thread_ts", `Int 1700000000)
        ]
    ; `Assoc [ ("channel_id", `String "C1") ]
    ; `String "dashboard"
    ]

let test_delivery_target_of_post_target_drops_payload_only () =
  check delivery_target "dashboard maps" SP.Delivered_to_dashboard
    (SP.delivery_target_of_post_target SP.To_dashboard);
  check delivery_target "slack keeps destination coordinates"
    (SP.Delivered_to_slack
       { channel_id = "C1"; thread_ts = Some "1700000000.000100" })
    (SP.delivery_target_of_post_target
       (SP.To_slack
          { channel_id = "C1"
          ; thread_ts = Some "1700000000.000100"
          ; blocks = Some [ `Assoc [ ("type", `String "section") ] ]
          }))

(* ── append_assistant_message_result ────────────────────────────── *)

let with_temp_base_dir f =
  let dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "surface-post-%d" (Unix.getpid ()))
  in
  let masc = Filename.concat dir ".masc" in
  let keeper_chat = Filename.concat masc "keeper_chat" in
  List.iter
    (fun d -> if not (Sys.file_exists d) then Unix.mkdir d 0o755)
    [ dir; masc; keeper_chat ];
  Fun.protect
    ~finally:(fun () ->
      Array.iter
        (fun f -> try Sys.remove (Filename.concat keeper_chat f) with _ -> ())
        (try Sys.readdir keeper_chat with Sys_error _ -> [||]))
    (fun () -> f dir)

let test_assistant_message_persists_with_typed_surface () =
  with_temp_base_dir (fun base_dir ->
      Store.append_assistant_message_result ~base_dir ~keeper_name:"post-keeper"
        ~content:"keeper-initiated hello"
        ~surface:
          (Masc.Surface_ref.Discord
             {
               guild_id = None;
               channel_id = "chan-1";
               channel_name = None;
               parent_channel_id = None;
               thread_id = None;
             })
        () |> Result.get_ok |> ignore;
      let messages = Store.load ~base_dir ~keeper_name:"post-keeper" in
      check int "one line" 1 (List.length messages);
      let m = List.hd messages in
      check string "role" "assistant" (Store.Role.to_label m.Store.role);
      check string "content" "keeper-initiated hello" m.Store.content;
      check (option string)
        "surface-derived label"
        (Some "discord")
        (Option.map Masc.Surface_ref.lane_label m.Store.surface);
      check bool "no speaker on keeper output" true (m.Store.speaker = None))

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

let test_replay_connector_post_preserves_discord_and_slack_coordinates () =
  let base_path = Filename.temp_dir "surface-post-replay-coords-" "" in
  (* The cleanup calls [Channel_gate_discord_state.unregister_thread], which
     takes an [Eio.Mutex] (`use_rw`), so it must run while the Eio loop below is
     still alive. A [Fun.protect] outside [Eio_main.run] runs its [finally] once
     the loop has ended, and then the mutex raises
     `Fun.Finally_raised: Stdlib.Effect.Unhandled(Eio__core__Cancel.Get_context)`
     instead of the test's own result. *)
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () ->
      Channel_gate_discord_state.unregister_thread ~thread_id:"discord-thread-9";
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "replay-coords-test"));
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc
                [ "name", `String "replay-keeper"
                ; "always_allow", `Bool true
                ])
         with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       let discord_cont =
         Keeper_continuation_channel.discord
           ~guild_id:(Some "guild-42")
           ~channel_id:"discord-thread-9"
           ~parent_channel_id:(Some "discord-parent-3")
           ~thread_id:(Some "discord-thread-9")
           ~user_id:"100001"
           ()
         |> Result.get_ok
       in
       let discord_replay =
         Masc.Keeper_connector_post_replay.Replay_discord_post
           { input =
               `Assoc
                 [ "connector", `String "discord"
                 ; "channel_id", `String "discord-thread-9"
                 ; "content", `String "reply in discord thread"
                 ; "mention_user_ids", `List []
                 ]
           ; channel_id = "discord-thread-9"
           ; content = "reply in discord thread"
           ; mention_user_ids = []
           ; document = None
           ; files = SP.Text_only
           ; approved = Uploads.positional
           ; reply_to_message_id = None
           }
       in
       let discord_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments ~on_posted:_ ~on_file_post:_ ->
             check bool "text-only post sends no files" true (Option.is_none attachments);
             Ok "discord-msg-1")
           discord_replay
       in
       check bool "Discord replay completed" true
         (discord_result.disposition = Tool_result.Completed ());
       (* A post naming stored files sends their bytes under their stored
          names, in order; a post naming a missing file sends nothing. *)
       let store = Attachment_store.create ~base_path in
       let stored ~filename ~declared_mime bytes =
         match
           Attachment_store.put ~declared_mime ~filename
             ~origin:Attachment_store.Model_generated ~created_by:"replay-keeper"
             ~retention:Attachment_store.Durable store ~bytes
         with
         | Ok (meta : Attachment_store.meta) -> meta.id
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let png_id = stored ~filename:"cat.png" ~declared_mime:"image/png" tiny_png in
       let midi_id =
         stored ~filename:"riff.mid" ~declared_mime:"audio/midi" tiny_midi
       in
       let file_content =
         "악보와 그림이에요\n\n```chart\n{\"title\":\"속도\",\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n```"
       in
       let file_replay ?approved ?(content = "악보와 그림이에요") files =
         let input =
           Masc.Keeper_connector_post_replay.connector_post_gate_input
             ~connector:"discord" ~channel_id:"discord-thread-9"
             ~content ~mention_user_ids:[]
             ~reply_to_message_id:"400000000000000001"
             ~discord_files:files ?approved ()
         in
         match Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input input with
         | Ok replay -> replay
         | Error detail -> fail detail
       in
       let approved = Uploads.capture ~base_path ~redact:Fun.id [png_id; midi_id]
         |> Result.get_ok in
       let sent_names = ref None and chart_bytes = ref None in
       let file_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id ~mention_user_ids:_
               ~attachments ~on_posted:_ ~on_file_post ->
             check (option string) "the reply target reaches the send"
               (Some "400000000000000001") reply_to_message_id;
             (match attachments with
              | Some (Channel_gate_discord_state.Uploads (first, ([ _; chart ] as rest))) ->
                chart_bytes := Some (Discord_rest_client.upload_byte_size chart);
                sent_names :=
                  Some (List.map Discord_rest_client.upload_filename (first :: rest))
              | Some (Channel_gate_discord_state.Uploads _) ->
                fail "expected two stored files and a generated chart"
              | Some (Channel_gate_discord_state.Voice _) ->
                fail "a file post was sent as a voice message"
              | None -> fail "a file post was sent without its files");
             discord_file_sent ~on_file_post "2177")
           (file_replay ~approved ~content:file_content (SP.Files (png_id, [ midi_id ])))
       in
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~expected:"confirmed" ~count:3 ["2177"];
       check bool "file post completed" true
         (file_result.disposition = Tool_result.Completed ());
       check (option (list string)) "stored files sent by name, in order"
         (Some [ "cat.png"; "riff.mid"; "chart-1.png" ]) !sent_names;
       (* The conversation row keeps what went out beside the text, so the
          activity timeline can list the files with the post. *)
       let post_blocks =
         match
           Masc.Keeper_chat_store.load_all_result ~base_dir:base_path
             ~keeper_name:"replay-keeper"
         with
         | Error _ -> fail "the conversation is unreadable"
         | Ok rows ->
           (match
              List.find_opt (fun (row : Masc.Keeper_chat_store.chat_message) ->
                String.equal row.content file_content) rows
            with
            | Some row -> Option.value row.blocks ~default:[]
            | None -> fail "the post row is missing")
       in
       check bool "the post keeps its text ahead of the files" true
         (match post_blocks with Masc.Keeper_chat_blocks.Text _ :: _ -> true | _ -> false);
       let recorded =
         List.filter_map (fun block ->
           match block with
           | Masc.Keeper_chat_blocks.Attach attach ->
             Some (attach.name, attach.mime_type, attach.size_bytes, attach.src)
           | _ -> None)
           post_blocks
       in
       check (list (pair (pair string (option string)) (pair (option int) (option string))))
         "the post row lists the sent files"
         [ (("cat.png", Some "image/png"), (Some (String.length tiny_png), Some (Attachment_store.url_of_id png_id)))
         ; (("riff.mid", Some "audio/midi"), (Some (String.length tiny_midi), Some (Attachment_store.url_of_id midi_id)))
         ; (("chart-1.png", Some "image/png"), (!chart_bytes, None))
         ]
         (List.map (fun (name, mime, size, src) -> ((name, mime), (size, src))) recorded);
       (* A voice message that fails after its text: the text is in the
          channel, so the Keeper is told its id and the conversation records
          it. The seam stands in for Discord once the clip is made, and making
          a clip needs ffmpeg, which the runner lacks; the answer to this
          error does not depend on which attachments the seam is handed. *)
       let half_sent =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted ~on_file_post ->
             on_posted content;
             on_file_post Connector_laws.Share_unknown;
             let error = Discord_rest_client.Other
                 { request_id = ""; reason = "voice refused"; body_bytes = 0 } in
             on_file_post (Discord_rest_client.post_status (Error error));
             Error
               (Channel_gate_discord_state.Voice_failed_after_text
                  { text_message_id = "discord-text-7"
                  ; error = Channel_gate_discord_state.Rest_error error
                  }))
           (file_replay (SP.Files (png_id, [])))
       in
       (match half_sent.disposition, half_sent.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Effect_outcome_unknown -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          fail "a voice message that failed after its text is a partial post");
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~expected:"unconfirmed" ~count:1 [];
       check bool "the Keeper is told the text's id" true
         (Astring.String.is_infix ~affix:"discord-text-7" half_sent.raw_output);
       let first_chunk_only =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted ~on_file_post:_ ->
             on_posted "first";
             Error
               (Channel_gate_discord_state.Send_failed
                  (Channel_gate_discord_state.Partially_posted
                     { posted = "discord-chunk-1", []
                     ; error = Discord_rest_client.Network "timed out"
                     })))
           (file_replay (SP.Files (png_id, [])))
       in
       (match first_chunk_only.disposition, first_chunk_only.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Effect_outcome_unknown -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          fail "a post whose later chunk failed is not reported as applied");
       check bool "the Keeper is told which chunk is in the channel" true
         (Astring.String.is_infix ~affix:"discord-chunk-1" first_chunk_only.raw_output);
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~post_state:"unconfirmed" ~expected:"not_sent" ~count:1 [];
       let missing_id = "att_" ^ String.make 64 'a' in
       let missing_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted:_ ~on_file_post:_ ->
             fail "a post naming a missing file reached Discord")
           (file_replay (SP.Files (png_id, [ missing_id ])))
       in
       let failed_before_effect (result : Masc.Keeper_tool_execution.t) =
         match result.disposition with
         | Tool_result.Failed _ ->
           result.failure_effect_disposition = Tool_result.Proven_pre_effect
         | Tool_result.Completed () | Tool_result.Deferred () -> false
       in
       check bool "missing file fails before any effect" true
         (failed_before_effect missing_result);
       (* MIDI is notes, not sound: a voice message naming it stops before
          ffmpeg runs or anything is sent. *)
       let midi_voice_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted:_ ~on_file_post:_ ->
             fail "a MIDI voice message reached Discord")
           (file_replay (SP.Voice_message midi_id))
       in
       check bool "MIDI voice message fails before any effect" true
         (failed_before_effect midi_voice_result);
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~expected:"not_sent" ~count:1 [];
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ meta.name, Slack_apps.Starting { bot_token = "own-replay" } ];
       (let bot : Slack_app.bot_identity =
          { bot_user_id = "UREPLAYBOT"; team_id = "T-SLACK-99"; bot_app_id = "AREPLAY1"
          ; bot_name = None; team_name = None }
        in
        match
          Slack_apps.claim_keeper_hello ~keeper_name:meta.name ~bot ~app_id:(Some bot.bot_app_id)
        with
        | Ok () -> ()
        | Error (_ : Slack_app.identity_rejection) -> fail "the hello did not open the app");
       let slack_cont =
         Keeper_continuation_channel.slack ~sender_team_id:None
           ~team_id:(Some "T-SLACK-77")
           ~channel_id:"CSLACK1"
           ~thread_ts:(Some "1700000000.000100")
           ~user_id:"U123ABC"
         |> Result.get_ok
       in
       let slack_replay =
         Masc.Keeper_connector_post_replay.Replay_slack_post
           { input =
               `Assoc
                 [ "connector", `String "slack"
                 ; "channel_id", `String "CSLACK1"
                 ; "thread_ts", `String "1700000000.000100"
                 ; "content", `String "reply in slack thread"
                 ; "blocks", `List []
                 ; "mention_user_ids", `List []
                 ]
           ; ask_id = None
           ; channel_id = "CSLACK1"
           ; thread_ts = Some "1700000000.000100"
           ; content = "reply in slack thread"
           ; blocks = []
           ; mention_user_ids = []
           ; files = SP.Slack_text_only
           ; approved = Uploads.positional
           }
       in
       let slack_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~continuation_channel:slack_cont
           ~slack_send:
             (fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
               Ok None)
           slack_replay
       in
       check bool "Slack replay completed" true
         (slack_result.disposition = Tool_result.Completed ());
       (* RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.1: the
          Keeper's tool result carries Slack's sentence, and only a refusal
          Slack says applied nothing is correctable in the same turn. The body
          is Slack's answer to an [alert] block, measured 2026-12-14. *)
       let refused_slack_post answer =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:slack_cont
           ~slack_send:(fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
             match Gate_rest_json.parse ~context:"test" answer with
             | Ok json -> Error (Slack_rest_client.refusal_of_answer json)
             | Error message -> Alcotest.fail message)
           slack_replay
       in
       let sentence =
         "[ERROR] Block type is not supported in this container [json-pointer:/blocks/0]"
       in
       let invalid_blocks =
         refused_slack_post
           (Printf.sprintf
              {|{"ok":false,"error":"invalid_blocks","response_metadata":{"messages":[%S]}}|}
              sentence)
       in
       check bool "an invalid_blocks refusal fails before any effect" true
         (failed_before_effect invalid_blocks);
       check bool "the Keeper reads which block Slack refused" true
         (Astring.String.is_infix ~affix:sentence invalid_blocks.raw_output);
       let fatal = refused_slack_post {|{"ok":false,"error":"fatal_error"}|} in
       check bool "fatal_error may have posted, so its outcome is unknown" true
         (match fatal.disposition with
          | Tool_result.Failed _ ->
            fatal.failure_effect_disposition = Tool_result.Effect_outcome_unknown
          | Tool_result.Completed () | Tool_result.Deferred () -> false);
       let no_code = refused_slack_post {|{"ok":false}|} in
       check bool "an answer without Slack's code is no refusal, so its outcome is unknown"
         true
         (no_code.failure_effect_disposition = Tool_result.Effect_outcome_unknown);
       let module Activity = Masc.External_activity in
       let readers = Option.to_list (Activity.keeper meta.name) in
       (match Activity.page ~base_path ~readers ~before:None with
        | Error _ -> fail "could not read posted activity"
        | Ok page ->
            let open Yojson.Safe.Util in
            let tenants = page |> member "entries" |> to_list
              |> List.map (fun row -> row |> member "tenant_id" |> to_string_option)
              |> List.sort_uniq (Option.compare String.compare) in
            check (list (option string)) "posts retain the workspace in their continuation"
              [Some "T-SLACK-77"; Some "guild-42"] tenants);
       match Store.load ~base_dir:base_path ~keeper_name:meta.name with
       (* The text post, the file post, the text of the half-sent voice post,
          the chunk of the partly posted message and the Slack post each persist
          a row; the refused posts persist none. *)
       | [ discord_row; file_row; half_sent_row; first_chunk_row; slack_row ] ->
         check string "the partly posted message's row carries only that chunk"
           "first" first_chunk_row.content;
         check string "the file post's row keeps its source" file_content
           file_row.content;
         check string "the half-sent post's row carries the text in the channel"
           "악보와 그림이에요" half_sent_row.content;
         check (option string) "the half-sent post stays in the Discord conversation"
           (Some "discord:guild-42:channel:discord-thread-9")
           half_sent_row.conversation_id;
         check (option string) "the file post stays in the Discord conversation"
           (Some "discord:guild-42:channel:discord-thread-9")
           file_row.conversation_id;
         check (option string) "Discord conversation_id preserved"
           (Some "discord:guild-42:channel:discord-thread-9")
           discord_row.conversation_id;
         (match discord_row.surface with
          | Some
              (Masc.Surface_ref.Discord
                 { guild_id
                 ; channel_id
                 ; channel_name = _
                 ; parent_channel_id
                 ; thread_id
                 }) ->
            check (option string) "Discord guild_id" (Some "guild-42") guild_id;
            check string "Discord channel_id" "discord-thread-9" channel_id;
            check (option string) "Discord parent_channel_id"
              (Some "discord-parent-3") parent_channel_id;
            check (option string) "Discord thread_id"
              (Some "discord-thread-9") thread_id
          | _ -> fail "expected Discord surface on persisted row");
         check (option string) "Slack conversation_id preserved"
           (Some "slack:channel:CSLACK1")
           slack_row.conversation_id;
         (match slack_row.surface with
          | Some
              (Masc.Surface_ref.Slack
                 { team_id; channel_id; channel_name = _; thread_ts }) ->
            check (option string) "Slack team_id" (Some "T-SLACK-77") team_id;
            check string "Slack channel_id" "CSLACK1" channel_id;
            check (option string) "Slack thread_ts"
              (Some "1700000000.000100") thread_ts
          | _ -> fail "expected Slack surface on persisted row")
       | rows ->
         failf "expected 5 persisted assistant rows, got %d" (List.length rows))

let test_slack_mentions_require_stable_ids () =
  let args =
    `Assoc
      [ "mention_user_ids"
      , `List [ `String "U060QL6SV1V"; `String "W123ABC"; `String "U060QL6SV1V" ]
      ]
  in
  check (result (list string) string) "deduplicated stable ids"
    (Ok [ "U060QL6SV1V"; "W123ABC" ])
    (SP.user_mentions_of_args ~surface:"slack" args);
  match
    SP.user_mentions_of_args ~surface:"slack"
      (`Assoc [ "mention_user_ids", `List [ `String "Vincent" ] ])
  with
  | Error message ->
    check bool "error points to participant and member ids" true
      (Astring.String.is_infix ~affix:"participants or members" message)
  | Ok _ -> fail "Slack display name became a mention id"

let test_discord_mentions_reject_broad_or_named_targets () =
  check (result (list string) string) "decimal snowflakes"
    (Ok [ "1234567890" ])
    (SP.user_mentions_of_args ~surface:"discord"
       (`Assoc [ "mention_user_ids", `List [ `String "1234567890" ] ]));
  List.iter
    (fun value ->
       match
         SP.user_mentions_of_args ~surface:"discord"
           (`Assoc [ "mention_user_ids", `List [ `String value ] ])
       with
       | Error _ -> ()
       | Ok _ -> failf "Discord accepted unsafe mention target %S" value)
    [ "@everyone"; "Vincent"; "<@123>"; "0"; "0001"; "18446744073709551616" ]

let test_dashboard_rejects_nonempty_mentions () =
  match
    SP.user_mentions_of_args ~surface:"dashboard"
      (`Assoc [ "mention_user_ids", `List [ `String "U123" ] ])
  with
  | Error _ -> ()
  | Ok _ -> fail "dashboard accepted connector mention ids"

let roster_message ~surface ~speaker_id : Store.chat_message =
  { id = "roster-message"
  ; role = Store.Role.User
  ; content = "hello"
  ; ts = 1.0
  ; attachments = None
  ; tool_call_id = None
  ; execution_id = None
  ; tool_call_name = None
  ; surface = Some surface
  ; conversation_id = None
  ; external_message_id = None
  ; workspace_id = None
  ; sender_workspace_id = None
  ; dashboard_sender = None
  ; speaker =
      Some
        { Store.speaker_id = Some speaker_id
        ; speaker_name = None
        ; speaker_authority = Store.External
        }
  ; audio = None
  ; blocks = None
  ; mentions = []
  ; turn_ref = None
  ; reply_capture = None
  ; failure_kind = None
  ; stream_lifecycle = None
  ; approval_lifecycle = None
  ; delivery_provenance = None
  ; passive_quote = None
  ; disposition = Store.Conversation
  }

let test_mentions_require_exact_resolved_target_roster () =
  let messages =
    [ roster_message
        ~surface:
          (Masc.Surface_ref.Discord
             { guild_id = None
             ; channel_id = "D-current"
             ; channel_name = None
             ; parent_channel_id = None
             ; thread_id = None
             })
        ~speaker_id:"1234567890"
    ; roster_message
        ~surface:
          (Masc.Surface_ref.Discord
             { guild_id = None
             ; channel_id = "D-other"
             ; channel_name = None
             ; parent_channel_id = None
             ; thread_id = None
             })
        ~speaker_id:"9999999999"
    ; roster_message
        ~surface:
          (Masc.Surface_ref.Slack
             { team_id = None
             ; channel_id = "C-current"
             ; channel_name = None; thread_ts = Some "thread-other"
             })
        ~speaker_id:"UOTHER"
    ]
  in
  check (result unit reject) "current Discord participant is allowed" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~target:(SP.To_discord { channel_id = "D-current" })
       ~messages
       [ "1234567890" ]);
  (match
     SP.validate_user_mentions_against_roster
       ~target:(SP.To_discord { channel_id = "D-current" })
       ~messages
       [ "9999999999" ]
   with
   | Error (SP.Outside_roster message) ->
     check bool "cross-channel id is named" true
       (Astring.String.is_infix ~affix:"9999999999" message)
   | Error (SP.Member_lookup_failed _) -> fail "Discord used the Slack member lookup"
   | Ok () -> fail "cross-channel Discord participant was mentionable");
  let slack_messages =
    [ roster_message
        ~surface:
          (Masc.Surface_ref.Slack
             { team_id = None
             ; channel_id = "C-current"
             ; channel_name = None
             ; thread_ts = Some "thread-other"
             })
        ~speaker_id:"UOTHERTHREAD"
    ; roster_message
        ~surface:
          (Masc.Surface_ref.Slack
             { team_id = None
             ; channel_id = "C-other"
             ; channel_name = None
             ; thread_ts = Some "thread-current"
             })
        ~speaker_id:"UOTHERCHANNEL"
    ]
  in
  check (result unit reject) "same-channel cross-thread Slack participant is allowed" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~target:
         (SP.To_slack
            { channel_id = "C-current"
            ; thread_ts = Some "thread-current"
            ; blocks = None
            })
       ~messages:slack_messages
       [ "UOTHERTHREAD" ]);
  check (result unit reject) "Slack subteam user-group id is allowed" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~target:
         (SP.To_slack
            { channel_id = "C-current"
            ; thread_ts = Some "thread-current"
            ; blocks = None
            })
       ~messages:[]
       [ "S01EXR354RF" ]);
  check (result (list string) string) "Slack mention_user_ids accepts S... subteam ids"
    (Ok [ "S01EXR354RF"; "U12345" ])
    (SP.user_mentions_of_args ~surface:"slack"
       (`Assoc
          [ ( "mention_user_ids"
            , `List [ `String "U12345"; `String "S01EXR354RF" ] )
          ]));
  match
    SP.validate_user_mentions_against_roster
      ~target:
        (SP.To_slack
           { channel_id = "C-current"
           ; thread_ts = Some "thread-current"
           ; blocks = None
           })
      ~messages:slack_messages
      [ "UOTHERCHANNEL" ]
  with
  | Error _ -> ()
  | Ok () -> fail "participant from another Slack channel was mentionable"

let slack_target =
  SP.To_slack { channel_id = "C-current"; thread_ts = None; blocks = None }

let slack_speaker id =
  roster_message
    ~surface:
      (Masc.Surface_ref.Slack
         { team_id = None; channel_id = "C-current"; channel_name = None; thread_ts = None })
    ~speaker_id:id

(* The roster comes first; the channel's members are asked only about the
   ids it lacks, and their answer or failure decides the rest. *)
let test_slack_mentions_fall_back_to_channel_members () =
  let asked = ref [] in
  let members answer wanted =
    asked := wanted :: !asked;
    answer
  in
  check (result unit reject) "a roster id asks no one" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Error "not asked"))
       ~target:slack_target ~messages:[ slack_speaker "USPOKE" ] [ "USPOKE" ]);
  check (list (list string)) "members not read" [] !asked;
  check (result unit reject) "a silent member is mentionable" (Ok ())
    (SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Ok [ "USILENT" ]))
       ~target:slack_target ~messages:[ slack_speaker "USPOKE" ]
       [ "USPOKE"; "USILENT" ]);
  check (list (list string)) "only the unlisted id is asked about" [ [ "USILENT" ] ] !asked;
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Ok [ "USILENT" ]))
       ~target:slack_target ~messages:[] [ "USILENT"; "UOUTSIDE" ]
   with
   | Error (SP.Outside_roster message) ->
     check bool "the outsider is named" true
       (Astring.String.is_infix ~affix:"UOUTSIDE" message);
     check bool "the member is not" false
       (Astring.String.is_infix ~affix:"USILENT" message)
   | Error (SP.Member_lookup_failed _) -> fail "the member lookup succeeded"
   | Ok () -> fail "an id outside the channel was mentionable");
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Error (Slack_rest_client.refusal_of_code "missing_scope")))
       ~target:slack_target ~messages:[] [ "USILENT" ]
   with
   | Error (SP.Member_lookup_failed (Slack_rest_client.Slack_api { error; _ })) ->
     check string "Slack's reason is preserved" "missing_scope" error
   | Error _ -> fail "lookup failure lost Slack's reason"
   | Ok () -> fail "a failed members read admitted the mention");
  asked := [];
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(members (Ok [ "1234567890" ]))
       ~target:(SP.To_discord { channel_id = "D-current" })
       ~messages:[] [ "1234567890" ]
   with
   | Error _ -> check (list (list string)) "Discord asks no Slack members" [] !asked
   | Ok () -> fail "Slack members admitted a Discord mention")

let members_page ?next_cursor members : Slack_rest_client.conversations_members_ok =
  { members; next_cursor }

let test_channel_members_reads_until_every_id_is_seen () =
  let module M = Masc.Keeper_slack_channel_members in
  let cursors = ref [] in
  let pages ~cursor =
    cursors := cursor :: !cursors;
    match cursor with
    | None -> Ok (members_page ~next_cursor:"p2" [ "UA"; "UB" ])
    | Some "p2" -> Ok (members_page ~next_cursor:"p3" [ "UC" ])
    | Some other -> failf "read past the last wanted id, cursor %s" other
  in
  check (result (list string) reject) "found across two pages"
    (Ok [ "UA"; "UC" ]) (M.among ~fetch_page:pages [ "UC"; "UA" ]);
  check (list (option string)) "stopped once both were seen" [ Some "p2"; None ] !cursors;
  cursors := [];
  check (result (list string) reject) "nothing wanted, nothing read" (Ok [])
    (M.among ~fetch_page:pages []);
  check (list (option string)) "no page" [] !cursors;
  let last_page ~cursor:_ = Ok (members_page [ "UA" ]) in
  check (result (list string) reject) "the last page ends the read" (Ok [ "UA" ])
    (M.among ~fetch_page:last_page [ "UA"; "UZ" ]);
  let second_page_fails ~cursor =
    match cursor with
    | None -> Ok (members_page ~next_cursor:"p2" [ "UA" ])
    | Some _ -> Error (Slack_rest_client.Other "the members read time ran out")
  in
  (match M.among ~fetch_page:second_page_fails [ "UA"; "UB" ] with
   | Error (Slack_rest_client.Other _) -> ()
   | Error other -> failf "unexpected error: %a" Slack_rest_client.pp_error other
   | Ok found -> failf "a read cut short answered %s" (String.concat "," found));
  let withdrawn ~cursor =
    match cursor with
    | None -> Ok (members_page ~next_cursor:"p2" [ "UA" ])
    | Some _ ->
      Slack_rest_client.conversations_members ~authorize:(fun () -> false)
        ~token:"xoxb-fixture" ~channel_id:"C1" ~cursor ()
  in
  (match
     SP.validate_user_mentions_against_roster
       ~slack_channel_members:(M.among ~fetch_page:withdrawn)
       ~target:slack_target ~messages:[] [ "UA"; "UB" ]
   with
   | Error (SP.Member_lookup_failed Slack_rest_client.Delivery_withdrawn) -> ()
   | Error _ | Ok () -> fail "a withdrawn lookup must discard even the first page");
  let refused ~cursor:_ = Error (Slack_rest_client.refusal_of_code "not_in_channel") in
  match M.among ~fetch_page:refused [ "UA" ] with
  | Error (Slack_rest_client.Slack_api { error; _ }) ->
    check string "Slack's code" "not_in_channel" error
  | Error other -> failf "unexpected error: %a" Slack_rest_client.pp_error other
  | Ok _ -> fail "a refused page answered members"

let test_an_answer_may_mention_its_threads_people_and_the_asker () =
  let in_thread ~channel_id ~thread_ts speaker_id =
    roster_message ~speaker_id
      ~surface:
        (Masc.Surface_ref.Slack
           { team_id = None; channel_id; channel_name = None; thread_ts = Some thread_ts })
  in
  let module Att = Masc.Keeper_external_attention in
  let att_item ?(authority = Store.External) ~channel_id ~actor_id ~preview () =
    Att.Recorded
      { event_id = "ev-" ^ channel_id ^ "-" ^ actor_id
      ; dedupe_key = "dk-" ^ channel_id ^ "-" ^ actor_id
      ; keeper_name = "k"
      ; conversation =
          { conversation_id = channel_id
          ; surface =
              Masc.Surface_ref.Slack
                { team_id = None; channel_id; channel_name = None; thread_ts = None }
          }
      ; external_message = None
      ; source_label = "slack"
      ; actor =
          { actor_id = Some actor_id
          ; display_name = None
          ; authority
          ; account = None
          }
      ; urgency = Att.Ambient
      ; content_preview = preview
      ; content_ref = None
      ; received_at = 1.0
      ; metadata = []
      ; attachments = None
      }
  in
  let ambient_ids =
    Att.slack_attention_user_ids ~channel_id:"C1"
      [ att_item ~channel_id:"C1" ~actor_id:"U1AMBIENT" ~preview:"cc <@U1INLINE>" ()
      ; att_item ~authority:Store.Owner ~channel_id:"C1" ~actor_id:"U1OWNER" ~preview:"" ()
      ; att_item ~channel_id:"C2" ~actor_id:"U2FOREIGN" ~preview:"cc <@U2INL>" ()
      ]
  in
  check (list string) "attention extracts speakers and inline mentions for target channel"
    [ "U1AMBIENT"; "U1INLINE"; "U1OWNER" ] ambient_ids;
  Fun.protect ~finally:SP.For_testing.clear_observed_slack_channel_users (fun () ->
    SP.For_testing.clear_observed_slack_channel_users ();
    SP.record_observed_slack_channel_users ~keeper_name:"k" ~channel_id:"C1"
      [ "U1OBS"; "bad-id" ];
    let observed = SP.observed_slack_channel_users ~keeper_name:"k" ~channel_id:"C1" in
    check (list string) "observed store keeps valid user ids per keeper and channel"
      [ "U1OBS" ] observed;
    check (list string) "people of this channel across threads, additional ids, and asker"
      [ "U1AMBIENT"; "U1INLINE"; "U1OBS"; "U1OWNER"; "U_ASKER"; "U_HERE"; "U_OTHER_THREAD" ]
      (SP.slack_mentionable
         ~additional_user_ids:(ambient_ids @ observed)
         ~channel_id:"C1" ~thread_ts:(Some "T1") ~asker:"U_ASKER"
         [ in_thread ~channel_id:"C1" ~thread_ts:"T1" "U_HERE"
         ; in_thread ~channel_id:"C1" ~thread_ts:"T2" "U_OTHER_THREAD"
         ; in_thread ~channel_id:"C2" ~thread_ts:"T1" "U_OTHER_CHANNEL"
         ]))

(* ── thread_ts / blocks tool args ───────────────────────────────── *)

let block ?(block_type = "section") () =
  `Assoc [ ("type", `String block_type); ("text", `String "t") ]

let test_thread_ts_args_decode () =
  check (result (option string) string) "absent decodes to None" (Ok None)
    (SP.thread_ts_of_args ~surface:"slack" (`Assoc []));
  check (result (option string) string) "value decodes trimmed"
    (Ok (Some "1755134336.123456"))
    (SP.thread_ts_of_args ~surface:"slack"
       (`Assoc [ ("thread_ts", `String " 1755134336.123456 ") ]));
  (match
     SP.thread_ts_of_args ~surface:"slack"
       (`Assoc [ ("thread_ts", `String "  ") ])
   with
   | Error _ -> ()
   | Ok _ -> fail "blank thread_ts was accepted");
  (match
     SP.thread_ts_of_args ~surface:"discord"
       (`Assoc [ ("thread_ts", `String "1755134336.123456") ])
   with
   | Error _ -> ()
   | Ok _ -> fail "thread_ts on a non-Slack surface was accepted");
  match
    SP.thread_ts_of_args ~surface:"slack" (`Assoc [ ("thread_ts", `Int 3) ])
  with
  | Error _ -> ()
  | Ok _ -> fail "non-string thread_ts was accepted"

let test_reply_to_message_id_args_decode () =
  let decode ?(surface = "discord") value =
    SP.reply_to_message_id_of_args ~surface (`Assoc [ "reply_to_message_id", value ])
  in
  check (result (option string) string) "a message id"
    (Ok (Some "400000000000000001")) (decode (`String "400000000000000001"));
  check (result (option string) string) "absent" (Ok None)
    (SP.reply_to_message_id_of_args ~surface:"discord" (`Assoc []));
  List.iter
    (fun (label, outcome) ->
       match outcome with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was accepted"))
    [ "a Slack reply", decode ~surface:"slack" (`String "400000000000000001")
    ; "a non-numeric id", decode (`String "message-1")
    ; "a number", decode (`Int 4)
    ]

let test_reaction_args_and_approved_input () =
  let module Reaction = Masc.Keeper_surface_reaction in
  let message = "message_id", `String "400000000000000001" in
  let request fields =
    Reaction.request_of_args (`Assoc (("surface", `String "discord") :: fields))
  in
  (match request [ message; "emoji", `String "<:ship_it:500000000000000005>" ] with
   | Ok (Reaction.Discord_request { channel_id = None; emoji; _ }) ->
     check string "server emoji" "ship_it:500000000000000005"
       (Discord_rest_client.reaction_emoji_to_string emoji)
   | Ok _ | Error _ -> fail "expected a server emoji request");
  List.iter
    (fun (label, fields) ->
       match request fields with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was accepted"))
    [ "a shortcode", [ message; "emoji", `String ":thumbsup:" ]
    ; "a word", [ message; "emoji", `String "thumbsup" ]
    ; "two emoji", [ message; "emoji", `String "👍 👀" ]
    ; "no emoji", [ message ]
    ; "a number", [ message; "emoji", `Int 4 ]
    ; "a non-numeric message", [ "message_id", `String "message-1"; "emoji", `String "👍" ]
    ];
  let fields ?(connector = "discord") ?(emoji = "👍") () =
    [ "connector", `String connector
    ; "channel_id", `String "300000000000000003"
    ; "message_id", `String "400000000000000001"
    ; "emoji", `String emoji
    ]
  in
  let approved = `Assoc (fields ()) in
  (match Reaction.of_gate_input approved with
   | Ok reaction ->
     check string "approved input round trip" (Yojson.Safe.to_string approved)
       (Yojson.Safe.to_string (Reaction.gate_input reaction))
   | Error detail -> fail detail);
  List.iter
    (fun (label, input) ->
       match Reaction.of_gate_input (`Assoc input) with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was replayed"))
    [ "an extra field", ("note", `String "x") :: fields ()
    ; "a non-canonical emoji", fields ~emoji:"<:ship_it:500000000000000005>" ()
    ; "another connector", fields ~connector:"telegram" ()
    ];
  check bool "the host replays an approved reaction" true
    (Masc.Keeper_gate.replayable_operation Masc.Keeper_gate.connector_reaction_gate_operation
     = Some Masc.Keeper_gate.Replay_connector_reaction)

let test_thread_args_and_approved_input () =
  let module Thread = Masc.Keeper_surface_thread in
  let message = "message_id", `String "400000000000000001" in
  let request fields = Thread.request_of_args (`Assoc fields) in
  (match request [ message; "name", `String "  설계 논의 " ] with
   | Ok { Thread.channel_id = None; name; _ } ->
     check string "trimmed name" "설계 논의"
       (Discord_rest_client.thread_name_to_string name)
   | Ok _ | Error _ -> fail "expected a thread request");
  List.iter
    (fun (label, fields) ->
       match request fields with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was accepted"))
    [ "no name", [ message ]
    ; "a blank name", [ message; "name", `String "   " ]
    ; "a long name", [ message; "name", `String (String.make 101 'a') ]
    ; "a non-numeric message", [ "message_id", `String "m-1"; "name", `String "x" ]
    ];
  let fields ?(connector = "discord") ?(name = "설계") () =
    [ "connector", `String connector
    ; "channel_id", `String "300000000000000003"
    ; "message_id", `String "400000000000000001"
    ; "name", `String name
    ]
  in
  let approved = `Assoc (fields ()) in
  (match Thread.of_gate_input approved with
   | Ok thread ->
     check string "approved input round trip" (Yojson.Safe.to_string approved)
       (Yojson.Safe.to_string (Thread.gate_input thread))
   | Error detail -> fail detail);
  List.iter
    (fun (label, input) ->
       match Thread.of_gate_input (`Assoc input) with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was replayed"))
    [ "an extra field", ("note", `String "x") :: fields ()
    ; "an untrimmed name", fields ~name:" 설계" ()
    ; "another connector", fields ~connector:"slack" ()
    ];
  check bool "the host replays an approved thread" true
    (Masc.Keeper_gate.replayable_operation Masc.Keeper_gate.connector_thread_gate_operation
     = Some Masc.Keeper_gate.Replay_connector_thread)

(* A binding covers its channel's threads, so a post can address a thread the
   Keeper just started; a thread of another channel stays refused. *)
let test_a_bound_channels_thread_takes_a_post () =
  let resolve parent =
    resolve ~surface:"discord" ~channel_id:(Some "900")
      ~discord_thread_parent:(fun channel_id ->
        if String.equal channel_id "900" then parent else None)
      ~bound_discord_channels:[ "100" ] ()
  in
  (match resolve (Some "100") with
   | Ok (SP.To_discord { channel_id }) -> check string "the thread" "900" channel_id
   | Ok _ | Error _ -> fail "a thread of the bound channel was refused");
  (match resolve (Some "200") with
   | Error _ -> ()
   | Ok _ -> fail "a thread of another channel was accepted");
  match resolve None with
  | Error _ -> ()
  | Ok _ -> fail "an unknown channel was accepted"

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

let test_registered_post_context () =
  let module Discord = Channel_gate_discord_state in
  let module Replay = Masc.Keeper_connector_post_replay in
  let module Attention = Masc.Keeper_external_attention in
  let module Activity = Masc.External_activity in
  let base_path = Filename.temp_dir "post-context-" "" in
  let keeper_name = "reporter" in
  let parent = "123456789012345678" and thread = "223456789012345678" in
  let unknown = "323456789012345678" and guild = "423456789012345678" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect ~finally:(fun () ->
    Discord.unregister_thread ~thread_id:thread;
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Fs_compat.remove_tree base_path) @@ fun () ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some "post-context"));
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "always_allow", `Bool true]) |> Result.get_ok in
  Fs_compat.save_file (discord_bindings_file ~base_path)
    (discord_channel_bindings_json [parent, keeper_name; unknown, keeper_name]);
  Discord.register_channel_guild ~channel_id:parent ~guild_id:guild |> Result.get_ok;
  Discord.register_thread ~thread_id:thread ~parent_channel_id:parent;
  let origin = Keeper_continuation_channel.discord ~guild_id:(Some "other")
      ~channel_id:"source" ~parent_channel_id:(Some "elsewhere") ~thread_id:(Some "source")
      ~user_id:"100001" () |> Result.get_ok in
  let post connector channel_id content ?continuation_channel ?discord_send ?slack_send ?blocks () =
    let input = Replay.connector_post_gate_input ~connector ~channel_id ~content ~mention_user_ids:[] ?blocks () in
    let replay = match Replay.connector_post_replay_of_gate_input input with
      | Ok value -> value | Error detail -> fail detail in
    let result = Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
        ~config ~meta ?continuation_channel ?discord_send ?slack_send replay in
    check bool content true (result.disposition = Tool_result.Completed ()) in
  let discord_send ~channel_id ~content:_ ~reply_to_message_id ~mention_user_ids:_ ~attachments:_
      ~on_posted:_ ~on_file_post:_ =
    check (option string) "no reply address from the source" None reply_to_message_id;
    Ok ("sent-" ^ channel_id) in
  let receive source_label conversation_id surface message_id content_preview =
    let item : Attention.item =
      { event_id = message_id; dedupe_key = message_id; keeper_name; source_label
      ; conversation = { conversation_id; surface }
      ; external_message = Some { surface; message_id; reply_to_message_id = None }
      ; actor = { actor_id = Some "U1"; display_name = None; authority = Store.External; account = None }
      ; urgency = Mention; content_preview; content_ref = None; received_at = 1.
      ; metadata = []; attachments = None } in
    check bool content_preview true (Attention.record ~base_path item = `Recorded) in
  let discord_surface channel_id parent_channel_id =
    Masc.Surface_ref.Discord { guild_id = Some guild; channel_id; channel_name = None
      ; parent_channel_id; thread_id = Option.map (fun _ -> channel_id) parent_channel_id } in
  let discord_id channel_id = Masc.Keeper_discord_conversation.id ~guild_id:(Some guild) ~channel_id in
  post "discord" parent "parent" ~continuation_channel:origin ~discord_send ();
  receive "discord" (discord_id parent) (discord_surface parent None) "msg-one" "parent answer";
  post "discord" thread "thread" ~discord_send ();
  receive "discord" (discord_id thread) (discord_surface thread (Some parent)) "msg-two" "thread answer";
  (* A previous post cannot supply the missing guild or convert an unknown
     channel into a direct message. *)
  Store.append_assistant_message_result ~base_dir:base_path ~keeper_name ~content:"old channel"
    ~surface:(discord_surface unknown (Some parent)) ~conversation_id:(discord_id unknown) () |> Result.get_ok |> ignore;
  post "discord" unknown "unknown" ~continuation_channel:origin ~discord_send ();
  let bot : Slack_app.bot_identity =
    { bot_user_id = "UREPORTER"; team_id = "TNEW"; bot_app_id = "AREPORTER"
    ; bot_name = None; team_name = None } in
  Slack_apps.set_keeper_apps ~folder_problems:[] [keeper_name, Slack_apps.Starting { bot_token = "local" }];
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) |> Result.get_ok;
  let slack_surface team_id thread_ts =
    Masc.Surface_ref.Slack { team_id = Some team_id; channel_id = "CTARGET"; thread_ts; channel_name = None } in
  Store.append_assistant_message_result ~base_dir:base_path ~keeper_name ~content:"old workspace"
    ~surface:(slack_surface "TOLD" None) ~conversation_id:"old" () |> Result.get_ok |> ignore;
  let continuation_channel =
    Keeper_continuation_channel.slack ~sender_team_id:(Some bot.team_id) ~team_id:(Some bot.team_id)
      ~channel_id:"CSOURCE" ~thread_ts:(Some "1600000000.000200") ~user_id:"U1" |> Result.get_ok in
  let root = "1700000000.000100" in
  let blocks = Masc.Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] "report" in
  post "slack" "CTARGET" "report" ~continuation_channel ~blocks
    ~slack_send:(fun ~thread_ts ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
      check (option string) "new root" None thread_ts;
      Ok (Some root)) ();
  receive "slack" "slack:channel:CTARGET" (slack_surface bot.team_id (Some root))
    "1700000000.000200" "report answer";
  let history = Store.load ~base_dir:base_path ~keeper_name in
  let conversation text =
    let row = List.find (fun (row : Store.chat_message) -> String.equal row.content text) history in
    row.conversation_id in
  check (list (option string)) "conversation ids use the current destination"
    [Some (discord_id parent); Some (discord_id thread); None; Some "slack:channel:CTARGET"]
    (List.map conversation ["parent"; "thread"; "unknown"; "report"]);
  let readers = Option.to_list (Activity.keeper keeper_name) in
  let open Yojson.Safe.Util in
  let rows = Activity.page ~base_path ~readers ~before:None |> Result.get_ok
    |> Masc.External_activity_message.enrich_page ~base_path |> member "entries" |> to_list in
  let entry text =
    match List.find_opt (fun row -> member "text" (member "message" row) = `String text) rows with
    | Some row -> row
    | None -> failf "missing activity for %s" text in
  let context text = entry text |> member "message" |> member "context" in
  let group tenant text =
    let answer = text ^ " answer" in
    let key text = entry text |> member "tenant_id" |> to_string, context text |> member "id" |> to_string in
    let writer text = entry text |> member "message" |> member "writer" |> to_string in
    check string "received at the target" tenant (fst (key answer));
    check (pair string string) "writers" ("keeper", "sender") (writer text, writer answer);
    check (pair string string) text (key answer) (key text) in
  group guild "parent";
  group guild "thread";
  group bot.team_id "report";
  check bool "a thread stays apart from the parent" true (context "thread" <> context "parent");
  check bool "an unknown channel stays ungrouped" true
    (member "tenant_id" (entry "unknown") = `Null && context "unknown" = `Null)
;;

(* A text a tool puts into the conversation the turn answers is one of the
   Keeper's answers: one its answer cable holds is not sent. A text to another
   channel answers nobody there, so no cable is asked. *)
let test_a_text_here_waits_for_its_answer_cable () =
  let module Discord = Channel_gate_discord_state in
  let module Replay = Masc.Keeper_connector_post_replay in
  let module Session = Masc.Keeper_surface_slack_session in
  let base_path = Filename.temp_dir "post-release-" "" in
  let keeper_name = "answerer" in
  let parent = "123456789012345678" and thread = "223456789012345678" in
  let sibling = "523456789012345678" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect ~finally:(fun () ->
    List.iter (fun thread_id -> Discord.unregister_thread ~thread_id) [ thread; sibling ];
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Fs_compat.remove_tree base_path) @@ fun () ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some "post-release"));
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "always_allow", `Bool true]) |> Result.get_ok in
  List.iter (fun thread_id -> Discord.register_thread ~thread_id ~parent_channel_id:parent)
    [ thread; sibling ];
  let bot : Slack_app.bot_identity =
    { bot_user_id = "UANSWERER"; team_id = "THERE"; bot_app_id = "AANSWERER"
    ; bot_name = None; team_name = None } in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [keeper_name, Slack_apps.Starting { bot_token = "local" }];
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) |> Result.get_ok;
  let in_discord = Keeper_continuation_channel.discord ~guild_id:(Some "423456789012345678")
      ~channel_id:thread ~parent_channel_id:(Some parent) ~thread_id:(Some thread)
      ~user_id:"100001" () |> Result.get_ok in
  let in_slack = Keeper_continuation_channel.slack ~sender_team_id:(Some bot.team_id)
      ~team_id:(Some bot.team_id) ~channel_id:"CHERE" ~thread_ts:(Some "1700000000.000100")
      ~user_id:"U1" |> Result.get_ok in
  let blocked = Error "its review blocked it" in
  let replay_of input = match Replay.connector_post_replay_of_gate_input input with
    | Ok replay -> replay | Error detail -> fail detail in
  (* The approved input of a Slack text carries the blocks it is sent as. *)
  let text connector channel_id =
    let content = "the answer" in
    let blocks =
      if String.equal connector "slack"
      then Some (Masc.Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] content)
      else None in
    Replay.connector_post_gate_input ~connector ~channel_id ~content ~mention_user_ids:[]
      ?blocks ()
    |> replay_of
  in
  (* The channels the text went to, and how often the cable was asked. *)
  let post ~cable here replay =
    let sent = ref [] and asked = ref 0 in
    let result = Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders ~config ~meta
        ~continuation_channel:here
        ~release_post:(fun route ~draft ->
          incr asked;
          check bool "asked for the conversation in hand" true (route = here);
          check bool "the draft holds the text" true
            (Astring.String.is_infix ~affix:"the answer" draft);
          cable)
        ~discord_send:(fun ~channel_id ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
            ~attachments:_ ~on_posted:_ ~on_file_post:_ ->
          sent := channel_id :: !sent;
          Ok "1700")
        ~slack_send:(fun ~thread_ts:_ ~channel ~content:_ ~blocks:_ ~mention_user_ids:_ ->
          sent := channel :: !sent;
          Ok None)
        replay in
    result, !sent, !asked
  in
  let title action =
    let sent = ref false in
    let result = Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec ~config ~meta
        ~continuation_channel:in_slack
        ~release_post:(fun _ ~draft:_ -> blocked)
        ~exec:(fun ~token:_ (_ : Session.session_control) ->
          sent := true;
          Ok ())
        { Session.channel_id = "CHERE"; thread_ts = "1700000000.000100"; action } in
    result, !sent
  in
  let held where (result : Masc.Keeper_tool_execution.t) =
    check bool (where ^ ": nothing was sent, and the turn goes on") true
      (result.disposition = Tool_result.Failed Tool_result.Policy_rejection
       && result.failure_effect_disposition = Tool_result.Proven_pre_effect);
    check bool (where ^ ": the Keeper reads why") true
      (Astring.String.is_infix ~affix:"its review blocked it" result.raw_output)
  in
  let waits (where, here, channel_id, replay) =
    let result, sent, asked = post ~cable:blocked here replay in
    check (pair (list string) int) (where ^ ", held") ([], 1) (sent, asked);
    held where result;
    let (_ : Masc.Keeper_tool_execution.t), sent, asked = post ~cable:(Ok ()) here replay in
    check (pair (list string) int) (where ^ ", released") ([ channel_id ], 1) (sent, asked)
  in
  List.iter waits
    [ "a Discord thread", in_discord, thread, text "discord" thread
    ; "the channel the thread hangs from", in_discord, parent, text "discord" parent
    ; "another thread of that channel", in_discord, sibling, text "discord" sibling
    ; "a Slack conversation", in_slack, "CHERE", text "slack" "CHERE"
    ];
  List.iter
    (fun (where, connector, channel_id, here) ->
      let (_ : Masc.Keeper_tool_execution.t), sent, asked =
        post ~cable:blocked here (text connector channel_id) in
      check (pair (list string) int) where ([ channel_id ], 0) (sent, asked))
    [ "another Discord channel", "discord", "323456789012345678", in_discord
    ; "another Slack channel", "slack", "CELSEWHERE", in_slack
    ];
  let renamed, sent = title (Session.Rename { title = "the answer" }) in
  check bool "a title the cable holds is not written" false sent;
  held "a title" renamed;
  let (_ : Masc.Keeper_tool_execution.t), sent = title Session.Close in
  check bool "closing writes no text, so no cable is asked" true sent;
  (* The gateway forgets an archived thread and knows none after a restart.
     The turn's own thread is still the one its route names. *)
  Discord.unregister_thread ~thread_id:thread;
  let question =
    let module Ask = Masc.Keeper_ask in
    let ask_id = "ask0123456789abcdef" in
    let choice = Ask.choice ~choice_id:"go" ~label:"Go" () |> Result.get_ok in
    let ask =
      let question = Ask.question ~question_id:"q1" ~header:"Check" ~prompt:"Is this the answer?"
          ~choices:[ choice ] ~mode:Ask.Single ~free_text:Ask.Choices_only |> Result.get_ok in
      Ask.ask ~ask_id ~keeper_name ~questions:[ question ] ~continuation:in_discord
        ~discord_origin:(Masc.Discord_ask_origin.Triggered_by "100001") ~asked_at:1000.0 ()
      |> Result.get_ok
    in
    Masc.Keeper_ask_store.record_ask ~base_path ask |> Result.get_ok;
    Fs_compat.save_file (discord_bindings_file ~base_path)
      (discord_channel_bindings_json [ parent, keeper_name ]);
    Replay.discord_ask_post_gate_input ~ask_id ~channel_id:thread
      ~content:(Masc.Keeper_ask_prompt.fallback ask) ()
    |> replay_of
  in
  List.iter waits
    [ "a thread the gateway does not know", in_discord, thread, text "discord" thread
    ; "a question in such a thread", in_discord, thread, question
    ]
;;

(* Two channels are bound, so a reaction without channel_id resolves only
   through the conversation in hand: a thread under a bound channel. The gate
   is Manual, so an accepted reaction waits there instead of reaching Discord. *)
let test_reaction_channel_comes_from_the_conversation () =
  let base_path = Filename.temp_dir "surface-react-" "" in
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
       ignore (Masc.Workspace.init config ~agent_name:(Some "reaction-test"));
       Fs_compat.save_file bindings
         (discord_channel_bindings_json
            [ "123456789012345678", "alice"; "223456789012345678", "alice" ]);
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       (match Masc.Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match Masc.Keeper_approval_queue.install_persistence ~base_path with
        | Ok (_ : Masc.Keeper_approval_queue_result.install_report) -> ()
        | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let react ?continuation_channel fields =
         Masc.Keeper_surface_react_tool.handle_surface_react_with_outcome ~config ~meta
           ?continuation_channel
           ~args:
             (`Assoc
                ([ "surface", `String "discord"
                 ; "message_id", `String "400000000000000001"
                 ; "emoji", `String "👀"
                 ]
                 @ fields))
           ()
       in
       let refused label ~reason (result : Masc.Keeper_tool_execution.t) =
         (match result.disposition, result.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            failf "%s: not refused before any effect: %s" label result.raw_output);
         check bool (label ^ ": refused by that check") true
           (Astring.String.is_infix ~affix:reason result.raw_output)
       in
       let waits label (result : Masc.Keeper_tool_execution.t) =
         match result.disposition with
         | Tool_result.Deferred () -> ()
         | Tool_result.Completed () | Tool_result.Failed _ ->
           failf "%s did not wait at the gate: %s" label result.raw_output
       in
       refused "no conversation" ~reason:"channel_id is required" (react []);
       refused "an unbound channel" ~reason:"is not bound to keeper"
         (react [ "channel_id", `String "999999999999999999" ]);
       let thread =
         Keeper_continuation_channel.discord
           ~guild_id:(Some "523456789012345678")
           ~channel_id:"323456789012345678"
           ~parent_channel_id:(Some "123456789012345678")
           ~thread_id:(Some "323456789012345678")
           ~user_id:"623456789012345678"
           ()
         |> Result.get_ok
       in
       (* The approval queue holds the channel that was chosen, so a reaction
          in a thread that pinned its parent would show here. *)
       let pending () =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok entries -> entries
       in
       let queued_channel entry =
         Yojson.Safe.Util.(entry |> member "input" |> member "channel_id" |> to_string)
       in
       let queued_channels () =
         List.map queued_channel (pending ()) |> List.sort String.compare
       in
       waits "a reaction in the conversation's thread"
         (react ~continuation_channel:thread []);
       check (list string) "the thread is the queued channel" [ "323456789012345678" ]
         (queued_channels ());
       waits "a reaction in a bound channel"
         (react [ "channel_id", `String "223456789012345678" ]);
       check (list string) "each reaction keeps its own channel"
         [ "223456789012345678"; "323456789012345678" ]
         (queued_channels ());
       (* A thread starts from a message in a bound channel, never inside the
          thread the conversation is in. *)
       let start ?continuation_channel fields =
         Masc.Keeper_surface_thread_tool.handle_surface_start_thread_with_outcome ~config
           ~meta ~release_post:no_answer_cable ?continuation_channel
           ~args:
             (`Assoc
                ([ "message_id", `String "400000000000000001"
                 ; "name", `String "설계 논의"
                 ]
                 @ fields))
           ()
       in
       refused "a thread inside the conversation's thread"
         ~reason:"cannot start inside a thread"
         (start ~continuation_channel:thread []);
       waits "a thread in a bound channel"
         (start [ "channel_id", `String "223456789012345678" ]);
       (* A thread the gateway registered under a bound channel takes a post,
          and no thread starts inside it. *)
       let registered = "723456789012345678" in
       let before_registration =
         Keeper_continuation_channel.discord
           ~guild_id:(Some "523456789012345678") ~channel_id:registered
           ~parent_channel_id:None ~thread_id:None ~user_id:"623456789012345678" ()
         |> Result.get_ok
       in
       Channel_gate_discord_state.register_thread ~thread_id:registered
         ~parent_channel_id:"223456789012345678";
       Fun.protect
         ~finally:(fun () ->
           Channel_gate_discord_state.unregister_thread ~thread_id:registered)
         (fun () ->
            waits "a reaction in the newly registered thread"
              (react ~continuation_channel:before_registration []);
            let entry = List.find (fun entry -> queued_channel entry = registered) (pending ()) in
            let route = Yojson.Safe.Util.member "continuation_channel" entry
                        |> Keeper_continuation_channel.of_yojson |> Result.get_ok in
            check bool "the approval keeps the learned parent" true
              (route = Keeper_continuation_channel.discord_thread_parent before_registration
                         ~parent_channel_id:"223456789012345678");
            waits "a post into a registered thread"
              (Masc.Keeper_surface_post_tool.surface_post_with_outcome ~config
                 ~meta ~release_post:no_answer_cable
                 ~args:
                   (`Assoc
                      [ "surface", `String "discord"
                      ; "channel_id", `String registered
                      ; "content", `String "새 thread 첫 글"
                      ])
                 ());
            refused "a thread inside a registered thread"
              ~reason:"cannot start inside a thread"
              (start [ "channel_id", `String registered ]));
       let thread_summaries =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok entries ->
           List.filter_map
             (fun entry ->
                Yojson.Safe.Util.(
                  entry |> member "input" |> member "name" |> to_string_option))
             entries
       in
       check (list string) "the queued thread keeps its name" [ "설계 논의" ]
         thread_summaries;
       (* The binding is read again when an approved reaction runs. *)
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let approved_reaction channel_id =
         match
           Masc.Keeper_surface_reaction.of_gate_input
             (`Assoc
                [ "connector", `String "discord"
                ; "channel_id", `String channel_id
                ; "message_id", `String "400000000000000001"
                ; "emoji", `String "👀"
                ])
         with
         | Ok reaction -> reaction
         | Error detail -> fail detail
       in
       let module State = Channel_gate_discord_state in
       let module Rest = Discord_rest_client in
       State.register_thread ~thread_id:registered ~parent_channel_id:"223456789012345678";
       Fun.protect ~finally:(fun () -> State.unregister_thread ~thread_id:registered) (fun () ->
         let attempts = ref 0 in
         let discord_react ~authorize ~channel_id ~message_id:_ ~emoji:_ =
           check string "the reaction goes to the thread" registered (Rest.snowflake_to_string channel_id);
           Rest.with_rate_limit_wait ~authorize ~clock:(Eio.Stdenv.clock env) (fun () ->
             incr attempts;
             (* Both parents belong to alice. A retry must still keep the first one. *)
             State.register_thread ~thread_id:registered ~parent_channel_id:"123456789012345678";
             Error (Rest.Rate_limited { request_id = "first"; retry_after_sec = 0. }))
           |> Result.map_error (fun error -> State.Rest_error error)
         in
         let replay =
           Masc.Keeper_surface_react_tool.replay_connector_reaction_with_sender
             ~config ~meta ~continuation_channel:before_registration ~discord_react
             (approved_reaction registered)
         in
         check int "the learned parent authorizes only the first attempt" 1 !attempts;
         (match replay.disposition, replay.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            fail "the conflicting parent did not withdraw the retry before sending"));
       let approved = approved_reaction "123456789012345678" in
       Fs_compat.save_file bindings
         (discord_channel_bindings_json [ "223456789012345678", "alice" ]);
       refused "a channel unbound since approval" ~reason:"is not bound to keeper"
         (Masc.Keeper_surface_react_tool.replay_connector_reaction_with_outcome
            ~config ~meta approved);
       let approved_thread =
         match
           Masc.Keeper_surface_thread.of_gate_input
             (`Assoc
                [ "connector", `String "discord"
                ; "channel_id", `String "123456789012345678"
                ; "message_id", `String "400000000000000001"
                ; "name", `String "설계"
                ])
         with
         | Ok thread -> thread
         | Error detail -> fail detail
       in
       check string "the approval line shows the name as written"
         "discord 123456789012345678 start thread \"설계\" from message 400000000000000001"
         (Masc.Keeper_surface_thread.call_summary approved_thread);
       refused "a thread channel unbound since approval" ~reason:"is not bound to keeper"
         (Masc.Keeper_surface_thread_tool.replay_connector_thread_with_outcome
            ~config ~meta ~release_post:no_answer_cable approved_thread))

(* reactions.add through the Keeper's own app (RFC
   a-keeper-has-its-own-slack-app §3.6): a Slack reaction reaches any channel
   or DM id the app belongs to, and Slack enforces membership. The gate is
   Manual, so an accepted reaction waits there and names exactly the channel,
   message and emoji Slack will receive. *)
let test_slack_reaction_goes_through_the_keepers_own_app () =
  let base_path = Filename.temp_dir "surface-react-slack-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "reaction-test"));
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       (match Masc.Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match Masc.Keeper_approval_queue.install_persistence ~base_path with
        | Ok (_ : Masc.Keeper_approval_queue_result.install_report) -> ()
        | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ "alice", Slack_apps.Starting { bot_token = "own-alice" } ];
       let bot : Slack_app.bot_identity =
         { bot_user_id = "UOWNBOT1"; team_id = "T123"; bot_app_id = "AOWNAPP1"; bot_name = None; team_name = None }
       in
       (match Slack_apps.claim_keeper_hello ~keeper_name:"alice" ~bot ~app_id:(Some bot.bot_app_id) with
        | Ok () -> ()
        | Error (_ : Slack_app.identity_rejection) -> fail "the hello did not open alice's app");
       let dm_turn =
         match
           Keeper_continuation_channel.slack_direct_message ~sender_team_id:None
             ~direct_messages_team_id:"T123" ~team_id:(Some "T123") ~channel_id:"D777"
             ~thread_ts:None ~user_id:"U1"
         with
         | Ok channel -> channel
         | Error detail -> fail detail
       in
       let react ?continuation_channel ?(surface = "slack") fields =
         Masc.Keeper_surface_react_tool.handle_surface_react_with_outcome ~config ~meta
           ?continuation_channel
           ~args:
             (`Assoc
                ([ "surface", `String surface
                 ; "message_id", `String "1712345678.000100"
                 ; "emoji", `String ":thumbsup:"
                 ]
                 @ fields))
           ()
       in
       let refused label ~reason (result : Masc.Keeper_tool_execution.t) =
         (match result.disposition, result.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            failf "%s: not refused before any effect: %s" label result.raw_output);
         check bool (label ^ ": refused by that check") true
           (Astring.String.is_infix ~affix:reason result.raw_output)
       in
       let waits label (result : Masc.Keeper_tool_execution.t) =
         match result.disposition with
         | Tool_result.Deferred () -> ()
         | Tool_result.Completed () | Tool_result.Failed _ ->
           failf "%s did not wait at the gate: %s" label result.raw_output
       in
       let queued () =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok entries ->
           List.sort String.compare
             (List.map
                (fun entry -> Yojson.Safe.to_string (Yojson.Safe.Util.member "input" entry))
                entries)
       in
       let input channel_id =
         Yojson.Safe.to_string
           (`Assoc
              [ "connector", `String "slack"
              ; "channel_id", `String channel_id
              ; "message_id", `String "1712345678.000100"
              ; "emoji", `String "thumbsup"
              ])
       in
       waits "a reaction in the DM this turn came from" (react ~continuation_channel:dm_turn []);
       check (list string) "the DM, the ts and the emoji name wait for approval"
         [ input "D777" ] (queued ());
       waits "a channel the app is in" (react [ "channel_id", `String "C123" ]);
       check (list string) "each reaction keeps its own channel"
         [ input "C123"; input "D777" ] (queued ());
       refused "a channel name" ~reason:"is not a Slack channel or DM id"
         (react [ "channel_id", `String "#general" ]);
       refused "no channel and no conversation" ~reason:"channel_id is required"
         (react []);
       refused "a surface without reactions" ~reason:"takes no reaction"
         (react ~surface:"telegram" []);
       (* The app is read again when an approved reaction runs. *)
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let approved =
         match Masc.Keeper_surface_reaction.of_gate_input (Yojson.Safe.from_string (input "D777")) with
         | Ok reaction -> reaction
         | Error detail -> fail detail
       in
       (* The app is live, but this DM has no verified sender team. Both
          approved operations reach the transport's pre-send check. *)
       let withdrawn label (result : Masc.Keeper_tool_execution.t) =
         match result.disposition, result.failure_effect_disposition with
         | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
         | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
           failf "%s was not recorded as unsent: %s" label result.raw_output
       in
       withdrawn "reaction"
         (Masc.Keeper_surface_react_tool.replay_connector_reaction_with_outcome
            ~config ~meta ~continuation_channel:dm_turn approved);
       withdrawn "session close"
         (Masc.Keeper_surface_slack_session_tool.replay_connector_slack_session_with_outcome
            ~config ~meta ~release_post:no_answer_cable ~continuation_channel:dm_turn
            { channel_id = "D777"; thread_ts = "1712345678.000100"; action = Close });
       Slack_apps.set_keeper_apps ~folder_problems:[] [];
       refused "an approved reaction of a Keeper whose app is gone"
         ~reason:"no Slack app of its own"
         (Masc.Keeper_surface_react_tool.replay_connector_reaction_with_outcome ~config ~meta
            ~continuation_channel:dm_turn approved))

(* A Keeper can queue a post to any valid Slack channel id while its own app
   is open, but Replay_slack_post re-validates the target after approval: a
   Keeper whose app is gone or not verified when the replay runs fails closed
   as Proven_pre_effect without invoking Slack HTTP. *)
let check_slack_post_receipts ~base_path ~config ~meta =
  let module Replay = Masc.Keeper_connector_post_replay in
  let module Keeper_chat_slack_blocks = Masc.Keeper_chat_slack_blocks in
  let module Keeper_chat_slack = Masc.Keeper_chat_slack in
  let post ?thread_ts ?blocks ~ts content =
    let blocks = match blocks with
      | Some blocks -> blocks
      | None -> Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] content in
    let input = Replay.connector_post_gate_input ~connector:"slack" ~channel_id:"COTHER99"
        ~content ~mention_user_ids:[] ?thread_ts ~blocks () in
    let replay = match Replay.connector_post_replay_of_gate_input input with
      | Ok replay -> replay
      | Error detail -> fail detail in
    let result =
      Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
        ~config ~meta ~slack_send:(fun ~thread_ts:address ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
          check (option string) "sent to the requested thread" thread_ts address;
          Ok (Some ts)) replay in
    check bool "Slack accepted the post" true (result.disposition = Tool_result.Completed ()) in
  let first = "1700000000.000100" and second = "1700000000.000200" in
  let section = Yojson.Safe.from_string
    {|{"type":"section","text":{"type":"plain_text","text":"A & B <report>"}}|} in
  let picture = "![Report](https://example.org/report.png)" in
  post ~ts:first ~blocks:[section] "notification";
  post ~ts:second picture;
  post ~ts:"1700000000.000300" ~thread_ts:first "first reply";
  post ~ts:"1700000000.000400" ~thread_ts:second "second reply";
  let open Yojson.Safe.Util in
  let readers = Option.to_list (Masc.External_activity.keeper meta.name) in
  let rows = match Masc.External_activity.page ~base_path ~readers ~before:None with
    | Error _ -> fail "could not read Slack activity"
    | Ok page -> Masc.External_activity_message.enrich_page ~base_path page
                 |> member "entries" |> to_list |> List.map (member "message") in
  let message text =
    match List.find_opt (fun row -> member "text" row = `String text) rows with
    | Some row -> row
    | None -> failf "missing Slack receipt for %s" text in
  let context text = message text |> member "context" |> member "id" |> to_string in
  check string "first reply stays with the first root" (context "notification") (context "first reply");
  check string "second reply stays with the second root" (context picture) (context "second reply");
  check bool "two posts open different threads" false (context "notification" = context picture);
  check bool "plain messages keep their preview" true (member "blocks" (message "first reply") = `Null);
  check string "the visible section survives its notification fallback"
    "A &amp; B &lt;report&gt;"
    (message "notification" |> member "blocks" |> index 0 |> member "text" |> to_string);
  check (list string) "Slack and Markdown share one image" ["https://example.org/report.png"]
    (message picture |> member "blocks" |> to_list |> List.map (fun block -> member "url" block |> to_string))

let test_slack_post_replay_revalidates_route_after_approval () =
  let base_path = Filename.temp_dir "surface-post-slack-replay-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name:"alice" Slack_gateway_state.Disconnected;
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "slack-replay-test"));
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       (match Masc.Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match Masc.Keeper_approval_queue.install_persistence ~base_path with
        | Ok (_ : Masc.Keeper_approval_queue_result.install_report) -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       (* Start with alice on an open own app so queuing an arbitrary channel id passes. *)
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ "alice", Slack_apps.Starting { bot_token = "own-alice" } ];
       let bot : Slack_app.bot_identity =
         { bot_user_id = "UOWNBOT1"; team_id = "T123"; bot_app_id = "AOWNAPP1"; bot_name = None; team_name = None }
       in
       (match
          Slack_apps.claim_keeper_hello ~keeper_name:"alice" ~bot
            ~app_id:(Some bot.bot_app_id)
        with
        | Ok () -> ()
        | Error _ -> fail "claim_keeper_hello for alice failed");
       (* One Markdown block and a picture per paragraph exceed Slack's
          limit. The gate must pin exactly the list the live sender uses. *)
       let module Keeper_chat_slack_blocks = Masc.Keeper_chat_slack_blocks in
       let module Keeper_chat_slack = Masc.Keeper_chat_slack in
       let content =
         List.init SP.max_rich_blocks (fun i -> Printf.sprintf "![plot](https://example.org/%d.png)" i)
         |> String.concat "\n\n"
       in
       let generated = Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] content in
       check bool "explicit blocks cannot use the generated-content allowance" true
         (Result.is_error (posted_blocks generated));
       let expected =
         Keeper_chat_slack.For_testing.build_message_body ~channel:"COTHER99" ~content ~blocks:generated ()
         |> Yojson.Safe.from_string |> Yojson.Safe.Util.member "blocks" |> Yojson.Safe.Util.to_list
       in
       let post content =
         Masc.Keeper_surface_post_tool.surface_post_with_outcome
           ~config
           ~meta
           ~release_post:no_answer_cable
           ~args:
             (`Assoc
                [ "surface", `String "slack"
                ; "channel_id", `String "COTHER99"
                ; "content", `String content
                ])
           ()
       in
       (* The end of a text over one message would be missing on Slack while the
          Keeper hears that it was posted. The one queued entry below is the
          other post. *)
       let too_long = post (String.make (Slack_limits.markdown_text_chars + 1) 'a') in
       check bool "a post over one message is refused before the gate" true
         (match too_long.disposition, too_long.failure_effect_disposition with
          | Tool_result.Failed Tool_result.Policy_rejection, Tool_result.Proven_pre_effect -> true
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ -> false);
       check bool "the refusal names the limit" true
         (Astring.String.is_infix ~affix:(string_of_int Slack_limits.markdown_text_chars)
            too_long.raw_output);
       let queued_result = post content in
       (match queued_result.disposition with
        | Tool_result.Deferred () -> ()
        | Tool_result.Completed () | Tool_result.Failed _ ->
          failf "own-app post did not wait at the gate: %s" queued_result.raw_output);
       let replay =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok [ entry ] ->
           (match
              Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
                (Yojson.Safe.Util.member "input" entry)
            with
            | Ok replay -> replay
            | Error detail -> fail detail)
         | Ok entries ->
           failf "expected exactly 1 queued entry, got %d" (List.length entries)
       in
       (* Operator approves; switch gate to Always_allow to exercise replay execution. *)
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       (* While alice's own app is still open, replay to COTHER99 is allowed. *)
       let sent_while_own_app = ref false in
       let own_app_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~slack_send:
             (fun ~thread_ts:_ ~channel ~content:_ ~blocks ~mention_user_ids:_ ->
               check string "own-app replay targets COTHER99" "COTHER99" channel;
               check bool "replay preserves the wire blocks and omission notice" true
                 (List.equal Yojson.Safe.equal expected blocks);
               sent_while_own_app := true;
               Ok None)
           replay
       in
       check bool "own-app replay completed" true
         (own_app_result.disposition = Tool_result.Completed ());
       check bool "own-app replay invoked sender" true !sent_while_own_app;
       let expected_chat = Keeper_chat_slack_blocks.posted_document expected |> Masc.Keeper_chat_blocks.parse_text_to_blocks in
       check bool "history matches the approved document" true
         (Store.load ~base_dir:base_path ~keeper_name:meta.name
          |> List.exists (fun (row : Store.chat_message) ->
            String.equal row.content content && row.blocks = Some expected_chat));
       check_slack_post_receipts ~base_path ~config ~meta;
       (* Before replay, alice's app file is gone. Replaying COTHER99 must
          fail closed before any Slack HTTP call. *)
       Slack_apps.set_keeper_apps ~folder_problems:[] [];
       let refused_pre_effect label ~reason (result : Masc.Keeper_tool_execution.t) =
         (match result.disposition, result.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            failf "%s: not refused before effect: %s" label result.raw_output);
         check bool (label ^ ": explains refusal") true
           (Astring.String.is_infix ~affix:reason result.raw_output)
       in
       let sent_after_switch = ref false in
       let switched_sender_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~slack_send:
             (fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
               sent_after_switch := true;
               Ok None)
           replay
       in
       check bool "replay without an app does not send" false !sent_after_switch;
       refused_pre_effect
         "replay to COTHER99 without an app (with sender)"
         ~reason:"no Slack app of its own"
         switched_sender_result;
       (* The production path (no ~slack_send override) also refuses before
          touching Slack HTTP. *)
       let switched_prod_result =
         Masc.Keeper_surface_post_send.replay_connector_post_with_outcome
           ~config
           ~meta
           ~release_post:no_answer_cable
           replay
       in
       refused_pre_effect
         "replay to COTHER99 without an app (production path)"
         ~reason:"no Slack app of its own"
         switched_prod_result;
       (* An unreachable own app (Verifying) also fails closed before any send. *)
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ "alice", Slack_apps.Starting { bot_token = "own-alice" } ];
       let sent_while_verifying = ref false in
       let verifying_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~slack_send:
             (fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
               sent_while_verifying := true;
               Ok None)
           replay
       in
       check bool "Verifying own-app replay does not send" false !sent_while_verifying;
       refused_pre_effect
         "An unreachable own app (Verifying) replay"
         ~reason:"not verified yet"
         verifying_result)

let test_discord_files_args_decode () =
  let id c = "att_" ^ String.make 64 c in
  let decode ?(surface = "discord") fields = SP.discord_files_of_args ~surface (`Assoc fields) in
  let ids values = ("attachment_ids", `List (List.map (fun v -> `String v) values)) in
  check bool "absent decodes to text only" true (decode [] = Ok SP.Text_only);
  check bool "ids keep their order" true
    (decode [ ids [ id 'b'; id 'a' ] ] = Ok (SP.Files (id 'b', [ id 'a' ])));
  check bool "as_voice_message false is files" true
    (decode [ ids [ id 'a' ]; ("as_voice_message", `Bool false) ]
     = Ok (SP.Files (id 'a', [])));
  check bool "one id as a voice message" true
    (decode [ ids [ id 'a' ]; ("as_voice_message", `Bool true) ]
     = Ok (SP.Voice_message (id 'a')));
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
         | Ok (meta : Attachment_store.meta) -> meta.id
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let ephemeral_id = alice_file ~mime:"image/png" ~filename:"cat.png" tiny_png in
       let held keeper ids =
         let files =
           match ids with
           | first :: rest -> SP.Files (first, rest)
           | [] -> SP.Text_only
         in
         Masc.Keeper_discord_post_files.held
           ~base_path ~keeper files
       in
       let retention_of id =
         match Attachment_store.get_meta store ~id with
         | Ok (Some (meta : Attachment_store.meta)) -> meta.retention
         | Ok None -> fail "the attachment vanished"
         | Error error -> fail (Attachment_store.get_error_to_string error)
       in
       let retention () = retention_of ephemeral_id in
       let ephemeral = Attachment_store.Ephemeral { keeper = "alice" } in
       check bool "another keeper's ephemeral file is refused" true
         (Result.is_error (held "bob" [ ephemeral_id ]));
       check bool "a refused check leaves the file ephemeral" true
         (retention () = Attachment_store.Ephemeral { keeper = "alice" });
       check bool "an absent file is refused" true
         (Result.is_error (held "alice" [ "att_" ^ String.make 64 'f' ]));
       check bool "a post with one absent file is refused" true
         (Result.is_error (held "alice" [ ephemeral_id; "att_" ^ String.make 64 'f' ]));
       check bool "its readable file stays ephemeral" true (retention () = ephemeral);
       (match held "alice" [ ephemeral_id ] with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "a passed check changes no file" true (retention () = ephemeral);
       let promoted files =
         Masc.Keeper_discord_post_files.promoted ~base_path
           files
       in
       (match promoted (SP.Files (ephemeral_id, [])) with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "the promoted file is durable" true
         (retention () = Attachment_store.Durable);
       (* A voice message must be sound MASC can transcode. *)
       let voice id =
         Masc.Keeper_discord_post_files.held
           ~base_path ~keeper:"alice" (SP.Voice_message id)
       in
       let midi_id = alice_file ~mime:"audio/midi" ~filename:"riff.mid" tiny_midi in
       check bool "a MIDI voice message is refused" true (Result.is_error (voice midi_id));
       check bool "the refused MIDI file stays ephemeral" true
         (retention_of midi_id = ephemeral);
       let png_id = alice_file ~mime:"image/png" ~filename:"dog.png" (tiny_png ^ "dog") in
       check bool "an image voice message is refused" true (Result.is_error (voice png_id));
       check bool "the refused image stays ephemeral" true (retention_of png_id = ephemeral);
       let wav_id = alice_file ~mime:"audio/wav" ~filename:"hello.wav" tiny_wav in
       (match voice wav_id with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "the checked sound stays ephemeral" true (retention_of wav_id = ephemeral);
       (match promoted (SP.Voice_message wav_id) with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "the promoted sound is durable" true
         (retention_of wav_id = Attachment_store.Durable))

let test_approved_components () =
  let module Replay = Masc.Keeper_connector_post_replay in
  let components text = `List [ Discord_components.display text ] in
  let content = "요약" in
  let fields = [ "components", components "비공개" ] in
  let decode ?(surface = "discord") ?(question = false)
      ?(files = SP.Text_only) ?(redact = Fun.id) fields =
    Replay.discord_document_of_args ~surface ~content ~question ~mention_user_ids:[]
      ~files ~redact (`Assoc fields)
  in
  let refuse label result = check bool label true (Result.is_error result) in
  refuse "Slack uses blocks" (decode ~surface:"slack" fields);
  refuse "host controls cannot be overridden" (decode ~question:true fields);
  refuse "no voice components" (decode ~files:(SP.Voice_message "a") fields);
  refuse "no duplicate input" (decode (fields @ fields));
  refuse "only MASC sets flags" (decode [ "flags", `Int 0 ]);
  refuse "redaction cannot invalidate layout" (decode ~redact:(fun _ -> `List []) fields);
  let document = match decode ~redact:(fun _ -> components "공개") fields with
    | Ok (Some document) -> document
    | Ok None -> fail "lost the presentation"
    | Error detail -> fail detail
  in
  let input = Replay.connector_post_gate_input ~connector:"discord" ~channel_id:"42"
    ~content ~mention_user_ids:[] ~document () in
  check bool "only the redacted component goes for approval" true
    (Yojson.Safe.Util.member "components" input = components "공개");
  let decode = Replay.connector_post_replay_of_gate_input in
  (match decode input with
   | Ok (Replay.Replay_discord_post { document = Some from_gate; _ }) ->
     check string "same body" "요약\n\n공개" (Discord_document.text from_gate)
   | Ok _ -> fail "approved input lost the document"
   | Error detail -> fail detail);
  let changed value =
    `Assoc (("components", value) :: List.remove_assoc "components" (Yojson.Safe.Util.to_assoc input))
  in
  let control = Yojson.Safe.from_string
    {|[{"type":1,"components":[{"type":2,"style":1,"label":"click","custom_id":"submit"}]}]|} in
  refuse "approved controls still need a host question" (decode (changed control));
  refuse "file must be approved" (decode (changed (`List [Discord_components.file ~url:"attachment://a"])))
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
         match Attachment_store.get_meta store ~id with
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
       let id = result |> member "attachment_id" |> to_string in
       let store = Attachment_store.create ~base_path in
       (match Attachment_store.get_meta store ~id with
        | Ok (Some (meta : Attachment_store.meta)) ->
          check string "stored as WAV, read from the bytes" "audio/wav" meta.mime_type;
          check bool "the Keeper's ephemeral file" true
            (meta.retention = Attachment_store.Ephemeral { keeper = "alice" })
        | Ok None -> fail "the clip is not in the attachment store"
        | Error error -> fail (Attachment_store.get_error_to_string error));
       (match
          Masc.Keeper_discord_post_files.held
            ~base_path ~keeper:"alice" (SP.Voice_message id)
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

(* The approved input is what the replay sends after approval: the files a
   post names survive it in order, a voice message stays a voice message, and
   a text-only post's input has no file keys at all. *)
let test_approved_discord_input_carries_reply () =
  let input =
    Masc.Keeper_connector_post_replay.connector_post_gate_input
      ~connector:"discord" ~channel_id:"123" ~content:"네"
      ~mention_user_ids:[] ~reply_to_message_id:"400000000000000001" ()
  in
  match Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input input with
  | Ok
      (Masc.Keeper_connector_post_replay.Replay_discord_post { reply_to_message_id; _ })
    ->
    check (option string) "the approved reply target is replayed"
      (Some "400000000000000001") reply_to_message_id
  | Ok _ -> fail "a Discord post decoded as another connector"
  | Error detail -> fail detail

let test_approved_discord_input_carries_files () =
  let id c = "att_" ^ String.make 64 c in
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
    (round_trip (SP.Files (id 'b', [ id 'a' ])) = SP.Files (id 'b', [ id 'a' ]));
  check bool "an approved voice message stays one" true
    (round_trip (SP.Voice_message (id 'c')) = SP.Voice_message (id 'c'));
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
  let ids = [first.id; second.id] in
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
  refused "changed MIME" (Uploads.filename reopened ~index:1 {first with mime_type = "text/csv"});
  refused "changed length" (Uploads.filename reopened ~index:1 {first with bytes = first.bytes + 1});
  refused "repeated metadata" (Uploads.decode ~ids (fields @ fields));
  refused "unexpected metadata" (Uploads.decode ~ids:[] fields);
  refused "different order" (Uploads.decode ~ids:(List.rev ids) fields);
  refused "missing upload" (Uploads.decode ~ids:[first.id] fields);
  refused "wrong type" (Uploads.decode ~ids [Uploads.field, `String "file"]);
  let raw attrs = [Uploads.field, `List [`Assoc attrs]] in
  let valid = ["id", `String first.id; "mime_type", `String first.mime_type; "bytes", `Int first.bytes] in
  let name value = "filename", `String value in
  List.iter (fun attrs -> refused "invalid name or extra field"
    (Uploads.decode ~ids:[first.id] (raw (attrs @ valid))))
    [[name "../escape.txt"]; [name ""]; [name "a"; name "a"]; [name "a"; "unexpected", `Null]];
  let sidecar = Filename.concat (Store.root_dir store)
      (Printf.sprintf "meta/%s/%s.json" (String.sub first.sha256 0 2) first.sha256) in
  let original = Yojson.Safe.from_file sidecar |> Yojson.Safe.Util.to_assoc in
  let replace key value =
    Yojson.Safe.to_file sidecar (`Assoc ((key, value) :: List.remove_assoc key original))
  in
  let capture () = Uploads.capture ~base_path ~redact:Fun.id [first.id] in
  List.iter (fun mime ->
    replace "mime_type" (`String mime);
    refused "noncanonical MIME before approval" (capture ());
    let attrs = name "file.txt" :: ("mime_type", `String mime) :: List.remove_assoc "mime_type" valid in
    refused "noncanonical MIME in approval" (Uploads.decode ~ids:[first.id] (raw attrs)))
    ["application/unknown"; "image/jpg"; "text/plain; charset=utf-8"; "APPLICATION/OCTET-STREAM"];
  (* The sidecar and approval agree, but the actual blob is shorter. *)
  replace "bytes" (`Int (first.bytes + 1));
  let approved = capture () |> Result.get_ok in
  refused "an inconsistent approved length cannot reach delivery"
    (Uploads.load approved ~index:1 store ~id:first.id)
;;

let test_slack_files_args_and_replay () =
  let id c = "att_" ^ String.make 64 c in
  let decode ?(surface = "slack") fields =
    SP.slack_files_of_args ~surface (`Assoc fields)
  in
  let ids values = ("attachment_ids", `List (List.map (fun v -> `String v) values)) in
  check bool "absent decodes to text only" true
    (decode [] = Ok SP.Slack_text_only);
  check bool "ids keep their order on Slack" true
    (decode [ ids [ id 'b'; id 'a' ] ]
     = Ok (SP.Slack_files (id 'b', [ id 'a' ])));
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
      (SP.Slack_files (id 'b', [])) blocks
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
       (slack_input ~blocks:beside_files (SP.Slack_files (id 'b', [])))
   with
   | Ok (Masc.Keeper_connector_post_replay.Replay_slack_post { blocks; files; _ }) ->
     check int "approved blocks beside files are kept" 3 (List.length blocks);
     check bool "approved files are kept beside blocks" true
       (files = SP.Slack_files (id 'b', []))
   | Ok _ -> fail "Slack post decoded as another connector"
   | Error detail -> fail detail);
  check bool "approved file post over 50 blocks is refused" true
    (Result.is_error
       (Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
          (slack_input ~blocks:(dividers 51) (SP.Slack_files (id 'b', [])))));
  (match
     Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
       (slack_input (SP.Slack_files (id 'b', [ id 'a' ])))
   with
   | Ok (Masc.Keeper_connector_post_replay.Replay_slack_post { files; _ } as replay) ->
     check bool "approved Slack files keep order" true
       (files = SP.Slack_files (id 'b', [ id 'a' ]));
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
       let ephemeral_id =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"draft.png"
             ~origin:Attachment_store.Model_generated ~created_by:"alice"
             ~retention:(Attachment_store.Ephemeral { keeper = "alice" })
             store ~bytes:(tiny_png ^ "slack-ephemeral")
         with
         | Ok (m : Attachment_store.meta) -> m.id
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       let retention_of id =
         match Attachment_store.get_meta store ~id with
         | Ok (Some (m : Attachment_store.meta)) -> m.retention
         | Ok None -> fail "Slack ephemeral attachment vanished"
         | Error err -> fail (Attachment_store.get_error_to_string err)
       in
       let ephemeral = Attachment_store.Ephemeral { keeper = "alice" } in
       check bool "another keeper's ephemeral Slack file is refused" true
         (Result.is_error
            (Masc.Keeper_surface_slack_post.slack_files_held
               ~base_path ~keeper:"bob" (SP.Slack_files (ephemeral_id, []))));
       check bool "refused Slack check leaves file ephemeral" true
         (retention_of ephemeral_id = ephemeral);
       (match
          Masc.Keeper_surface_slack_post.slack_files_held
            ~base_path ~keeper:"alice" (SP.Slack_files (ephemeral_id, []))
        with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "passed Slack hold check leaves file ephemeral" true
         (retention_of ephemeral_id = ephemeral);
       (match
          Masc.Keeper_surface_slack_post.slack_files_promoted
            ~base_path (SP.Slack_files (ephemeral_id, []))
        with
        | Ok () -> ()
        | Error detail -> fail detail);
       check bool "promoted Slack file becomes durable" true
         (retention_of ephemeral_id = Attachment_store.Durable);
       let png_id =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"chart.png"
             ~origin:Attachment_store.Model_generated ~created_by:"alice"
             ~retention:Attachment_store.Durable store ~bytes:tiny_png
         with
         | Ok (m : Attachment_store.meta) -> m.id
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
                ; "attachment_ids", `List [ `String png_id ]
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
       let approved = Uploads.capture ~base_path ~redact:Fun.id [png_id] |> Result.get_ok in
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
       let input = slack_input ~approved (SP.Slack_files (png_id, [])) in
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
           (replay ~approved (SP.Slack_files (png_id, [])))
       in
       check bool "Slack file replay succeeded" true
         (res.disposition = Tool_result.Completed ());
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
           (replay ~blocks:(file_post_blocks (Some [ divider ])) (SP.Slack_files (png_id, [])))
       in
       check bool "Slack blocks-and-file replay succeeded" true
         (with_blocks_res.disposition = Tool_result.Completed ());
       (match !shared_with with
        | Some (Slack_rest_client.Blocks (first, rest), 1) ->
          check bool "the upload shares the approved blocks, no comment" true
            (first :: rest = file_post_blocks (Some [ divider ]))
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
           (replay ~thread_ts:None (SP.Slack_files (png_id, []))) in
       check bool "top-level file posted" true (root_upload.disposition = Tool_result.Completed ());
       (match List.rev (Store.load ~base_dir:base_path ~keeper_name:meta.name) with
        | { surface = Some (Masc.Surface_ref.Slack { thread_ts; _ }); _ } :: _ ->
          check (option string) "an upload ID is not a message timestamp" None thread_ts
        | _ -> fail "missing Slack file receipt");
       assert_post_group ~base_path ~keeper:meta.name ~service:"slack" ~expected:"confirmed" ~count:1 [];
       List.iter (fun (failure, expected) ->
         let failed =
           Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
             ~config ~meta ~continuation_channel:slack_cont
             ~slack_files_send:(fun ~channel_id:_ ~thread_ts:_ ~message:_ ~files:_ -> Error failure)
             (replay (SP.Slack_files (png_id, []))) in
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
           (replay (SP.Slack_files (id 'e', [])))
       in
       assert_post_group ~base_path ~keeper:meta.name ~service:"slack" ~expected:"not_sent" ~count:1 [];
       (match missing_res.disposition, missing_res.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          fail "missing Slack file must fail Proven_pre_effect"))

(* A turn can be stopped while its post is on the way. A send that returned
   stays in the Keeper's conversation and the timeline, and one that was cut
   off is shown as unconfirmed instead of left out. *)
let test_a_stopped_post_leaves_its_trace () =
  let base_path = Filename.temp_dir "surface-post-stopped-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "stopped-post-test"));
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc [ "name", `String "replay-keeper"; "always_allow", `Bool true ])
         with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       let continuation_channel =
         Keeper_continuation_channel.discord ~guild_id:(Some "guild-42")
           ~channel_id:"discord-channel-5" ~parent_channel_id:None ~thread_id:None
           ~user_id:"100001" ()
         |> Result.get_ok
       in
       let content = "회의록을 올렸어요" in
       let replay ~content discord_files =
         let module Replay = Masc.Keeper_connector_post_replay in
         let input = Replay.connector_post_gate_input ~connector:"discord"
             ~channel_id:"discord-channel-5" ~content ~mention_user_ids:[] ~discord_files () in
         match Replay.connector_post_replay_of_gate_input input with
         | Ok post -> post
         | Error detail -> fail detail
       in
       let stopped_while_sending ?(parts = []) replay answer =
         match
           Eio.Cancel.sub (fun turn ->
             Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
               ~config ~meta ~continuation_channel
               ~discord_send:
                 (fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
                      ~attachments:_ ~on_posted ~on_file_post ->
                    List.iter on_posted parts;
                    answer ~on_file_post ~cancel:(fun () -> Eio.Cancel.cancel turn Stdlib.Exit))
               replay)
         with
         | _ -> ()
         | exception Eio.Cancel.Cancelled _ -> ()
       in
       let posts () =
         let open Yojson.Safe.Util in
         let readers = Option.to_list (Masc.External_activity.keeper meta.name) in
         match Masc.External_activity.page ~base_path ~readers ~before:None with
         | Error _ -> fail "could not read posted activity"
         | Ok page ->
           Masc.External_activity_message.enrich_page ~base_path page
           |> member "entries" |> to_list
           |> List.map (fun row ->
                ( row |> member "state" |> to_string
                , match member "message" row with
                  | `Assoc _ as message -> message |> member "text" |> to_string_option
                  | _ -> None ))
           |> List.sort compare
       in
       let conversation () =
         Store.load ~base_dir:base_path ~keeper_name:meta.name
         |> List.map (fun (row : Store.chat_message) -> row.content)
       in
       let posted = list (pair string (option string)) in
       let interrupt ~on_file_post:_ ~cancel =
         cancel ();
         Eio.Fiber.check ();
         fail "cancelled transport continued"
       in
       let text = replay ~content SP.Text_only in
       stopped_while_sending text interrupt;
       check posted "a send cut off is unconfirmed" [ "unconfirmed", None ] (posts ());
       check (list string) "no one knows it was said" [] (conversation ());
       stopped_while_sending text (fun ~on_file_post:_ ~cancel -> cancel (); Ok "discord-msg-2");
       check posted "a message that went out shows what it said"
         [ "confirmed", Some content; "unconfirmed", None ]
         (posts ());
       check (list string) "and the Keeper remembers saying it" [ content ] (conversation ());
       stopped_while_sending ~parts:[ "회의록"; "1장" ] text interrupt;
       check posted "a long message stopped halfway shows the parts that arrived"
         [ "confirmed", Some content; "unconfirmed", None; "unconfirmed", Some "회의록\n1장" ]
         (posts ());
       check (list string) "and the Keeper remembers those parts"
         [ content; "회의록\n1장" ] (conversation ());
       let files =
         match Attachment_store.put ~declared_mime:"image/png" ~filename:"minutes.png"
             ~origin:Model_generated ~created_by:meta.name ~retention:Durable
             (Attachment_store.create ~base_path) ~bytes:tiny_png with
         | Ok attachment -> SP.Files (attachment.id, [])
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let module Rest = Discord_rest_client in
       let file = replay ~content files in
       let prefix = String.make Rest.message_content_limit 'a' in
       let long_post = replay ~content:(prefix ^ content) files in
       let receipt ~post_state ~expected =
         assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
           ~post_state ~expected ~count:1 []
       in
       let during_wait ~on_file_post ~cancel =
         let request () =
           on_file_post Connector_laws.Share_unknown;
           let response = Error (Rest.Rate_limited { request_id = "t"; retry_after_sec = 1. }) in
           on_file_post (Rest.post_status response);
           cancel ();
           response
         in
         match Rest.with_rate_limit_wait ~clock:(Eio.Stdenv.clock env) request with
         | Ok _ | Error _ -> fail "the retry wait did not propagate cancellation"
       in
       stopped_while_sending long_post interrupt;
       receipt ~post_state:"unconfirmed" ~expected:"not_sent";
       stopped_while_sending file during_wait;
       receipt ~post_state:"not_sent" ~expected:"not_sent";
       stopped_while_sending file (fun ~on_file_post ~cancel ->
         on_file_post Connector_laws.Share_unknown;
         interrupt ~on_file_post ~cancel);
       receipt ~post_state:"unconfirmed" ~expected:"unconfirmed";
       stopped_while_sending ~parts:[prefix] long_post during_wait;
       receipt ~post_state:"unconfirmed" ~expected:"not_sent";
       check (list string) "only the confirmed text prefix was added"
         [content; "회의록\n1장"; prefix] (conversation ()))

(* masc's question post (RFC a-keeper-asks-in-discord-and-edits-its-own-post
   D2). Its approved input reads back only in its own form, and goes out once
   to the channel that asked, as a reply naming no one. A Keeper cannot write
   that form through its own arguments. *)
let test_a_question_post_is_masc_s_own () =
  let module R = Masc.Keeper_connector_post_replay in
  let ask_id = "ask0123456789abcdef" and channel_id = "123456789012345678" in
  let reply = "400000000000000001" and heading = "질문이 있습니다. 대시보드에서 답변해 주세요." in
  let context = "```chart\n{\"title\":\"추이\",\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n```" in
  let content =
    String.concat "\n\n"
      [ heading; context; "**진행**"; "진행할까요?"; "- 진행"; "**공유**"; "공유할까요?"; "- 공유" ]
  in
  let input =
    R.discord_ask_post_gate_input ~ask_id ~channel_id ~content ~reply_to_message_id:reply ()
  in
  let replay =
    match R.connector_post_replay_of_gate_input input with
    | Ok (R.Replay_discord_ask_post question as replay) ->
      check string "the question it shows" ask_id question.ask_id;
      check string "the channel that asked" channel_id question.channel_id;
      check string "the text as approved" content question.content;
      check (option string) "the message it answers" (Some reply) question.reply_to_message_id;
      replay
    | Ok (R.Replay_native_post _ | R.Replay_discord_post _ | R.Replay_slack_post _) ->
      fail "a question post read back as a Keeper's post"
    | Error detail -> fail detail
  in
  check (option string) "the approval says which question it posts"
    (Some
       (Printf.sprintf "discord %s reply to %s: %s (question %s)" channel_id reply heading ask_id))
    (R.connector_post_call_summary replay);
  let changed name value =
    match input with
    | `Assoc fields ->
      `Assoc
        (if List.mem_assoc name fields
         then List.map (fun (key, old) -> key, if String.equal key name then value else old) fields
         else fields @ [ name, value ])
    | _ -> fail "the question post input is not an object"
  in
  List.iter
    (fun (label, input) ->
       match R.connector_post_replay_of_gate_input input with
       | Error (_ : string) -> ()
       | Ok (_ : R.connector_post_replay) -> fail (label ^ " was read back"))
    [ "a question post with a file", changed "attachment_ids" (`List [ `String ("att_" ^ String.make 64 'a') ])
    ; "a question post naming someone", changed "mention_user_ids" (`List [ `String "100001" ])
    ; "a question post with no question", changed R.ask_id_field (`String " ")
    ];
  let base_path = Filename.temp_dir "surface-question-post-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "question-post-test"));
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc [ "name", `String "replay-keeper"; "always_allow", `Bool true ])
         with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       let continuation_channel =
         Keeper_continuation_channel.discord ~guild_id:(Some "guild-42") ~channel_id
           ~parent_channel_id:None ~thread_id:None ~reply_to_message_id:reply ~user_id:"100001" ()
         |> Result.get_ok
       in
       Fs_compat.save_file (discord_bindings_file ~base_path)
         (discord_channel_bindings_json [ channel_id, meta.name ]);
       (* The approved post goes out only while its question is open. *)
       let question question_id label prompt =
         match Masc.Keeper_ask.choice ~choice_id:"go" ~label () with
         | Error _ -> fail "the choice fixture was refused"
         | Ok choice ->
           (match
              Masc.Keeper_ask.question ~question_id ~header:label ~prompt
                ~choices:[ choice ] ~mode:Masc.Keeper_ask.Single
                ~free_text:Masc.Keeper_ask.Choices_only
            with
            | Ok question -> question
            | Error _ -> fail "the question fixture was refused")
       in
       (match
          Masc.Keeper_ask.ask ~ask_id ~keeper_name:meta.name ~context
            ~questions:[ question "q1" "진행" "진행할까요?"; question "q2" "공유" "공유할까요?" ]
            ~continuation:continuation_channel
            ~discord_origin:(Masc.Discord_ask_origin.Triggered_by "100001") ~asked_at:1000.0 ()
        with
        | Error err -> fail (Masc.Keeper_ask.invalid_ask_to_string err)
        | Ok ask ->
          (match Masc.Keeper_ask_store.record_ask ~base_path ask with
           | Ok () -> ()
           | Error detail -> fail detail));
       let sent = ref [] in
       let replay_post () =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel
           ~discord_send:
             (fun ~channel_id ~content ~reply_to_message_id ~mention_user_ids ~attachments
                  ~on_posted:(_ : string -> unit) ~on_file_post:_ ->
                sent :=
                  (channel_id, content, reply_to_message_id, mention_user_ids, Option.is_some attachments)
                  :: !sent;
                Ok "discord-question-1")
           replay
       in
       Fs_compat.save_file (discord_bindings_file ~base_path)
         (discord_channel_bindings_json [ channel_id, "other-keeper" ]);
       let result = replay_post () in
       check bool "a held post cannot follow a reassigned binding" true
         (match result.disposition with Tool_result.Failed _ -> !sent = [] | _ -> false);
       Fs_compat.save_file (discord_bindings_file ~base_path)
         (discord_channel_bindings_json [ channel_id, meta.name ]);
       let result = replay_post () in
       (match result.disposition with
        | Tool_result.Completed () -> ()
        | Tool_result.Deferred () | Tool_result.Failed _ ->
          failf "the approved question post did not go out: %s" result.raw_output);
       check
         (list (pair (pair string string) (pair (option string) (pair (list string) bool))))
         "one post, to that channel, as a reply naming no one, with no file"
         [ (channel_id, content), (Some reply, ([], false)) ]
         (List.map
            (fun (channel, text, reply, mentions, files) -> (channel, text), (reply, (mentions, files)))
            !sent);
       (match
          Masc.Keeper_ask_store.withdraw ~base_path ~keeper_name:meta.name ~ask_id
            ~reason:"answered elsewhere" ~now:1001.0
        with
        | Ok () -> ()
        | Error failure -> fail (Masc.Keeper_ask_store.withdraw_failure_to_string failure));
       let late = replay_post () in
       (match late.disposition, late.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "an approval after the question closed still posted: %s" late.raw_output);
       check int "a question no longer open is not posted again" 1 (List.length !sent);
       let refused =
         Masc.Keeper_surface_post_tool.surface_post_with_outcome ~config ~meta
           ~release_post:no_answer_cable ~continuation_channel
           ~args:
             (`Assoc
                [ "surface", `String "discord"
                ; "content", `String content
                ; R.ask_id_field, `String ask_id
                ])
           ()
       in
       (match refused.disposition, refused.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "a Keeper's post carrying the question field was not refused: %s"
            refused.raw_output);
       check bool "and the refusal names the field" true
         (Astring.String.is_infix ~affix:R.ask_id_field refused.raw_output);
       check int "nothing more went out" 1 (List.length !sent))

let test_blocks_args_decode () =
  check bool "absent decodes to None" true
    (SP.blocks_of_args ~surface:"slack" (`Assoc []) = Ok None);
  (match
     SP.blocks_of_args ~surface:"slack"
       (`Assoc [ ("blocks", `List [ block () ]) ])
   with
   | Ok (Some [ _ ]) -> ()
   | Ok _ | Error _ -> fail "one valid block was rejected");
  (match
     SP.blocks_of_args ~surface:"discord"
       (`Assoc [ ("blocks", `List [ block () ]) ])
   with
   | Error _ -> ()
   | Ok _ -> fail "blocks on a non-Slack surface were accepted");
  (match
     SP.blocks_of_args ~surface:"slack" (`Assoc [ ("blocks", `List []) ])
   with
   | Error _ -> ()
   | Ok _ -> fail "empty blocks array was accepted");
  (match posted_blocks [ `String "not-a-block" ] with
   | Error _ -> ()
   | Ok _ -> fail "non-object block was accepted");
  (match posted_blocks [ `Assoc [ ("text", `String "x") ] ] with
   | Error _ -> ()
   | Ok _ -> fail "block without a type member was accepted");
  match posted_blocks (List.init (SP.max_rich_blocks + 1) (fun _ -> block ())) with
  | Error _ -> ()
  | Ok _ -> fail "more than max_rich_blocks blocks were accepted"

(* A question button under words the Keeper chose would record an answer to a
   question its reader never saw. *)
let test_nested_block_limits_and_replay () =
  let module R = Masc.Keeper_connector_post_replay in
  let direct = posted_blocks in
  let replay ?ask_id blocks =
    R.connector_post_gate_input ~connector:"slack" ~channel_id:"CFILES" ~content:"분기 매출"
      ~mention_user_ids:[] ?ask_id ~blocks ()
    |> R.connector_post_replay_of_gate_input in
  let container children =
    `Assoc ["type", `String "container";
            "title", `Assoc ["type", `String "plain_text"; "text", `String "결과"];
            "child_blocks", `List children] in
  let divider = block ~block_type:"divider" () in
  let full = List.init (SP.max_rich_blocks - 2) (fun _ -> divider) @ [container [divider]] in
  let over = divider :: full in
  let same name expected blocks =
    check bool (name ^ " direct") expected (Result.is_ok (direct blocks));
    check bool (name ^ " approval replay") expected (Result.is_ok (replay blocks)) in
  same "exact fit" true full;
  same "nested overflow" false over;
  let layout fallback =
    [`Assoc ["type", `String "layout"; "label", `String "results"; "fallback", fallback;
             "rows", `List [`Assoc ["items", `List [`Assoc ["block", divider]]]]]] in
  same "stable fallback" true (layout (`List [divider]));
  same "malformed fallback" false (layout (`String "summary"));
  same "unsupported fallback" false (layout (`List [container [divider]]));
  same "invalid container title" false
    [`Assoc ["type", `String "container"; "title", `Assoc ["type", `String "mrkdwn"; "text", `String "title"];
             "child_blocks", `List [divider]]];
  let controls id =
    let button = `Assoc ["type", `String "button"; "action_id", `String id] in
    [container [`Assoc ["type", `String "actions"; "elements", `List [button]]]] in
  let ask_id = "ask0123456789abcdef" in
  let question = controls (Slack_ask_choice.action_id 1) in
  check bool "no custom question" true (Result.is_error (direct question));
  check bool "no custom question on replay" true (Result.is_error (replay question));
  List.iter (fun id ->
    let blocks = controls id in
    check bool "native control is reserved" true (Result.is_error (direct blocks));
    check bool "replay cannot introduce a native control" true (Result.is_error (replay blocks));
    check bool "an ask cannot become a tool approval" true (Result.is_error (replay ~ask_id blocks)))
    [Slack_feedback.action_id; Slack_tool_approval.approve_action_id; Slack_tool_approval.deny_action_id]

let test_blocks_args_refuse_question_buttons () =
  let button action_id =
    `Assoc
      [ "type", `String "button"
      ; "action_id", `String action_id
      ; "text", `Assoc [ "type", `String "plain_text"; "text", `String "yes" ]
      ] in
  let section_with_accessory accessory =
    `Assoc
      [ "type", `String "section"
      ; "text", `Assoc [ "type", `String "mrkdwn"; "text", `String "Meet at three?" ]
      ; "accessory", accessory
      ] in
  let actions elements =
    `Assoc [ "type", `String "actions"; "elements", `List elements ] in
  let decode = posted_blocks in
  let reserved = Slack_ask_choice.action_id in
  List.iter
    (fun (place, blocks) ->
       match decode blocks with
       | Error message ->
         check bool (place ^ ": the refusal names the block and the tool to use") true
           (String_util.contains_substring message "blocks[1]"
            && String_util.contains_substring message "masc_ask")
       | Ok _ -> fail (place ^ ": a question button was accepted"))
    [ "in an actions block", [ block (); actions [ button "open_link"; button (reserved 2) ] ]
    ; "as a section accessory", [ block (); section_with_accessory (button (reserved 1)) ]
    ; ( "under a repeated key"
      , [ block ()
        ; `Assoc
            [ "type", `String "actions"
            ; "elements", `List []
            ; "elements", `List [ button (reserved Slack_ask_choice.max_choices) ]
            ] ] )
    ];
  match decode [ actions [ button "open_link" ]; section_with_accessory (button "masc_ask") ] with
  | Ok [ _; _ ] -> ()
  | Ok _ | Error _ -> fail "a button of the Keeper's own was refused"

let test_question_button_positions_round_trip () =
  let position = option int in
  List.iter
    (fun n ->
       check position (string_of_int n) (Some n)
         (Slack_ask_choice.position_of_action_id (Slack_ask_choice.action_id n)))
    (List.init Slack_ask_choice.max_choices succ);
  List.iter
    (fun text -> check position text None (Slack_ask_choice.position_of_action_id text))
    [ ""; "masc_ask_choice"; "masc_ask_choice:"; "masc_ask_choice:0"; "masc_ask_choice:01"
    ; "masc_ask_choice:0x1"; "masc_ask_choice:1 "
    ; Slack_ask_choice.action_id (Slack_ask_choice.max_choices + 1)
    ]

let test_resolve_explicit_thread_ts_wins_over_continuation () =
  let continuation_channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team")
        ~channel_id:"C0BBB"
        ~thread_ts:(Some "continuation-thread")
        ~user_id:"user"
    with
    | Ok channel -> channel
    | Error message -> fail message
  in
  check (result target string) "explicit thread_ts wins"
    (Ok
       (SP.To_slack
          { channel_id = "C0BBB"
          ; thread_ts = Some "explicit-thread"
          ; blocks = None
          }))
    (resolve_slack ~slack_reach:own_app ~channel_id:None ~continuation_channel
       ~requested_thread_ts:"explicit-thread" ())

let test_resolve_explicit_thread_ts_without_continuation () =
  check (result target string) "explicit thread_ts travels alone"
    (Ok
       (SP.To_slack
          { channel_id = "C0AAA"
          ; thread_ts = Some "explicit-thread"
          ; blocks = None
          }))
    (resolve_slack ~slack_reach:own_app ~channel_id:(Some "C0AAA")
       ~requested_thread_ts:"explicit-thread" ())


(* ── resolve_bound_channel_reference ─────────────────────────────── *)

let test_channel_reference_resolution () =
  let resolve_ref names bound requested =
    SP.resolve_bound_channel_reference ~names ~bound requested
  in
  let names = [ ("C1", "dev-team"); ("C2", "release-deployment") ] in
  let bound = [ "C1"; "C2" ] in
  check (option string) "plain id passes through"
    (Some "C1") (resolve_ref names bound "C1");
  check (option string) "whitespace is trimmed around an id"
    (Some "C1") (resolve_ref names bound " C1 ");
  check (option string) "bare name resolves to the bound id"
    (Some "C2") (resolve_ref names bound "release-deployment");
  check (option string) "hash-prefixed name resolves to the bound id"
    (Some "C1") (resolve_ref names bound "#dev-team");
  check (option string) "name case must match exactly"
    None (resolve_ref names bound "#Dev-Team");
  check (option string) "unknown name does not resolve"
    None (resolve_ref names bound "#unknown");
  (* A name matching an id of a channel that is NOT bound must not resolve:
     the binding contract, not the store, decides where a post may land. *)
  let wider_names = names @ [ ("C3", "ops") ] in
  check (option string) "unbound channel's name never resolves"
    None (resolve_ref wider_names bound "ops");
  check (option string) "unbound channel's id returns None (caller passes it through)"
    None (resolve_ref wider_names bound "C3");
  (* Ambiguity resolves to nothing: two bound channels sharing a name must
     not pick one silently. *)
  let ambiguous_names = names @ [ ("C2", "dev-team") ] in
  check (option string) "a name held by two bound channels resolves to none"
    None (resolve_ref ambiguous_names bound "#dev-team");
  check (option string) "space after the hash is trimmed away"
    (Some "C1") (resolve_ref names bound "# dev-team")
;;

(* ── keeper_surface_slack_session ─────────────────────────────────── *)

module SS = Masc.Keeper_surface_slack_session

let test_slack_session_args_and_gate_input () =
  check bool "connector_slack_session is registered as replayable" true
    (Masc.Keeper_gate.replayable_operation
       Masc.Keeper_gate.connector_slack_session_gate_operation
     = Some Masc.Keeper_gate.Replay_connector_slack_session);
  (match
     SS.request_of_args
       (`Assoc
          [ "action", `String "rename"
          ; "title", `String "  배포   점검\n요약  "
          ; "channel_id", `String " D777 "
          ; "thread_ts", `String " 1712345678.000100 "
          ])
   with
   | Ok { channel_id; thread_ts; action = SS.Rename { title } } ->
     check (option string) "channel_id trimmed" (Some "D777") channel_id;
     check (option string) "thread_ts trimmed" (Some "1712345678.000100") thread_ts;
     check string "title whitespace is collapsed" "배포 점검 요약" title
   | Ok { action = SS.Close; _ } -> fail "expected normalized Rename request"
   | Error detail -> failf "valid rename rejected: %s" detail);
  (match SS.request_of_args (`Assoc [ "action", `String "close" ]) with
   | Ok { channel_id; thread_ts; action = SS.Close } ->
     check (option string) "close default channel_id" None channel_id;
     check (option string) "close default thread_ts" None thread_ts
   | Ok { action = SS.Rename _; _ } -> fail "expected Close request"
   | Error detail -> failf "valid close rejected: %s" detail);
  let refused label json =
    match SS.request_of_args json with
    | Error (_ : string) -> ()
    | Ok _ -> fail (label ^ " was accepted")
  in
  let title = String.concat "" (List.init 200 (fun _ -> "감")) in
  check (result string string) "Slack's full rename limit is accepted"
    (Ok title) (SS.normalize_title title);
  refused "non-object args" (`String "close");
  refused "missing action" (`Assoc []);
  refused "unknown action" (`Assoc [ "action", `String "archive" ]);
  refused "rename missing title" (`Assoc [ "action", `String "rename" ]);
  refused "rename blank title" (`Assoc [ "action", `String "rename"; "title", `String "   \t\n  " ]);
  refused "rename control char title"
    (`Assoc [ "action", `String "rename"; "title", `String "bad\x07title" ]);
  refused "rename overlong title"
    (`Assoc
       [ "action", `String "rename"
       ; "title", `String (String.make (Slack_limits.session_title_chars + 1) 'a')
       ]);
  refused "close with title"
    (`Assoc [ "action", `String "close"; "title", `String "unexpected" ]);
  refused "unknown key"
    (`Assoc [ "action", `String "close"; "extra", `String "nope" ]);
  refused "duplicate key"
    (`Assoc [ "action", `String "close"; "action", `String "close" ]);
  let rename_control : SS.session_control =
    { channel_id = "D777"
    ; thread_ts = "1712345678.000100"
    ; action = SS.Rename { title = "배포 점검" }
    }
  in
  let close_control : SS.session_control =
    { channel_id = "C123"
    ; thread_ts = "1712345678.000200"
    ; action = SS.Close
    }
  in
  check bool "rename gate_input roundtrips" true
    (SS.of_gate_input (SS.gate_input rename_control) = Ok rename_control);
  check bool "close gate_input roundtrips" true
    (SS.of_gate_input (SS.gate_input close_control) = Ok close_control);
  check string "rename call_summary keeps UTF-8 title readable"
    "slack D777 thread 1712345678.000100 rename session to \"배포 점검\""
    (SS.call_summary rename_control);
  check string "close call_summary"
    "slack C123 thread 1712345678.000200 close session"
    (SS.call_summary close_control);
  let open Yojson.Safe.Util in
  let rename_res = Yojson.Safe.from_string (SS.result_json rename_control) in
  check string "rename result action" "rename" (rename_res |> member "action" |> to_string);
  check string "rename result title" "배포 점검" (rename_res |> member "title" |> to_string);
  let close_res = Yojson.Safe.from_string (SS.result_json close_control) in
  check string "close result action" "close" (close_res |> member "action" |> to_string);
  check string "close result status" "closed" (close_res |> member "status" |> to_string);
  let gate_refused label json =
    match SS.of_gate_input json with
    | Error (_ : string) -> ()
    | Ok _ -> fail (label ^ " decoded as approved gate input")
  in
  gate_refused "wrong connector"
    (`Assoc
       [ "connector", `String "discord"
       ; "action", `String "close"
       ; "channel_id", `String "C123"
       ; "thread_ts", `String "1712345678.000200"
       ]);
  gate_refused "extra field on close"
    (`Assoc
       [ "connector", `String "slack"
       ; "action", `String "close"
       ; "channel_id", `String "C123"
       ; "thread_ts", `String "1712345678.000200"
       ; "title", `String "widened"
       ]);
  gate_refused "non-canonical title on rename"
    (`Assoc
       [ "connector", `String "slack"
       ; "action", `String "rename"
       ; "channel_id", `String "D777"
       ; "thread_ts", `String "1712345678.000100"
       ; "title", `String "  untrimmed  "
       ])
;;

let test_slack_session_own_app_routing_and_exec () =
  let base_path = Filename.temp_dir "surface-slack-session-own-app-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ "alice", Slack_apps.Starting { bot_token = "xoxb-alice-own" } ];
  (match
     Slack_apps.claim_keeper_hello ~keeper_name:"alice"
       ~bot:{ Slack_app.bot_user_id = "UALICE"; team_id = "T999"; bot_app_id = "A999"; bot_name = None; team_name = None }
       ~app_id:(Some "A999")
   with
   | Ok () -> ()
   | Error _ -> fail "expected own-app hello claim to succeed");
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name:"alice" Slack_gateway_state.Disconnected;
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "slack-own-app-session-test"));
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       (match Masc.Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match Masc.Keeper_approval_queue.install_persistence ~base_path with
        | Ok (_ : Masc.Keeper_approval_queue_result.install_report) -> ()
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let call fields =
         Masc.Keeper_surface_slack_session_tool.handle_surface_slack_session_with_outcome
           ~config ~meta ~release_post:no_answer_cable ~args:(`Assoc fields) ()
       in
       let dm_rename =
         call
           [ "action", `String "rename"
           ; "title", `String "Own app session"
           ; "channel_id", `String "D888"
           ; "thread_ts", `String "1712345678.000500"
           ]
       in
       (match dm_rename.disposition with
        | Tool_result.Deferred () -> ()
        | Tool_result.Completed () | Tool_result.Failed _ ->
          failf "own-app valid DM id should reach gate: %s" dm_rename.raw_output);
       let bad_channel =
         call
           [ "action", `String "close"
           ; "channel_id", `String "#general"
           ; "thread_ts", `String "1712345678.000500"
           ]
       in
       (match bad_channel.disposition, bad_channel.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "own-app channel name should be refused: %s" bad_channel.raw_output);
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let seen_tokens = ref [] in
       let rename_control : SS.session_control =
         { channel_id = "C999"
         ; thread_ts = "1712345678.000500"
         ; action = SS.Rename { title = "Own app session" }
         }
       in
       let ok_res =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token _control ->
             seen_tokens := token :: !seen_tokens;
             Ok ())
           rename_control
       in
       (match ok_res.disposition with
        | Tool_result.Completed () -> ()
        | Tool_result.Deferred () | Tool_result.Failed _ ->
          failf "own-app rename replay failed: %s" ok_res.raw_output);
       check (list string) "own-app uses its own bot token" [ "xoxb-alice-own" ]
         !seen_tokens;
       Slack_session_turn.with_turn ~keeper_name:"alice" ~token:"xoxb-alice-own"
         ~channel_id:"D888" ~thread_ts:(Some "1712345678.000500")
       @@ fun turn ->
       check bool "adapter attached to own app" true (Option.is_some turn);
       let stop_status () =
         let sent = ref None in
         let _ =
           Slack_session_turn.stop turn ~requested:Session_active (fun ~status ->
             sent := Some status;
             Ok ())
         in
         Option.map Slack_chat_stream.session_status_wire !sent
       in
       let rejected_close : SS.session_control =
         { channel_id = "D888"; thread_ts = "1712345678.000500"; action = SS.Close }
       in
       let err_res =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token:_ _control ->
             Error (Slack_chat_stream.Rejected { error = "channel_not_found"; messages = [] }))
           rejected_close
       in
       (match err_res.disposition, err_res.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "Slack Rejected must fail as Proven_pre_effect: %s" err_res.raw_output);
       let uncertain =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token:_ _control ->
             Error (Slack_chat_stream.Transport (Slack_rest_client.Http_status { code = 503; body = "" })))
           rejected_close
       in
       (match uncertain.disposition, uncertain.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Effect_outcome_unknown -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "a 503 leaves the close uncertain: %s" uncertain.raw_output);
       check (option string) "failed close leaves status alone" (Some "active")
         (stop_status ());
       let closed_res =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token _control ->
             seen_tokens := token :: !seen_tokens;
             Ok ())
           rejected_close
       in
       (match closed_res.disposition with
        | Tool_result.Completed () -> ()
        | Tool_result.Deferred () | Tool_result.Failed _ ->
          failf "own-app close replay failed: %s" closed_res.raw_output);
       check (list string) "the close also uses the app's own token"
         [ "xoxb-alice-own"; "xoxb-alice-own" ] !seen_tokens;
       check (option string) "a sent close marks the session closed for the turn adapter"
         (Some "closed") (stop_status ()))
;;

let () =
  run "keeper_surface_post"
    [
      ( "resolve_target",
        [
          test_case "channel reference resolution" `Quick
            test_channel_reference_resolution;
          test_case "dashboard always resolves" `Quick
            test_dashboard_always_resolves;
          test_case "discord unbound is an error" `Quick
            test_discord_unbound_is_error;
          test_case "single binding resolves implicitly" `Quick
            test_discord_single_binding_resolves_implicitly;
          test_case "multiple bindings require channel_id" `Quick
            test_discord_multiple_bindings_require_channel_id;
          test_case "Discord continuation selects exact bound channel" `Quick
            test_discord_continuation_selects_exact_bound_channel;
          test_case "Discord thread continuation stays in thread" `Quick
            test_discord_thread_continuation_stays_in_thread;
          test_case "a server binding covers its channels" `Quick
            test_discord_server_binding_covers_its_channels;
          test_case "foreign explicit thread is an error" `Quick
            test_discord_thread_foreign_explicit_channel_is_error;
          test_case "mismatched continuation stays ambiguous" `Quick
            test_mismatched_continuation_does_not_select_channel;
          test_case "foreign channel_id is an error" `Quick
            test_discord_foreign_channel_id_is_error;
          test_case "slack without an open own app is an error" `Quick
            test_slack_without_an_open_own_app_is_error;
          test_case "slack own app takes a channel id" `Quick
            test_slack_own_app_takes_a_channel_id;
          test_case "Slack continuation selects its channel" `Quick
            test_slack_continuation_selects_its_channel;
          test_case "missing native origin and unknown surface are errors" `Quick
            test_missing_native_origin_and_unknown_surface_are_errors;
        ] );
      ( "set_blocks",
        [
          test_case "attaches blocks to slack target" `Quick
            test_set_blocks_attaches_to_slack;
          test_case "ignores non-slack targets" `Quick
            test_set_blocks_ignores_other_targets;
        ] );
      ( "mentions",
        [ test_case "Slack uses stable ids" `Quick
            test_slack_mentions_require_stable_ids
        ; test_case "Discord rejects named or broad targets" `Quick
            test_discord_mentions_reject_broad_or_named_targets
        ; test_case "dashboard rejects connector mentions" `Quick
            test_dashboard_rejects_nonempty_mentions
        ; test_case "requires exact resolved target roster" `Quick
            test_mentions_require_exact_resolved_target_roster
        ; test_case "an answer may mention its channel's people, subteams, and the asker" `Quick
            test_an_answer_may_mention_its_threads_people_and_the_asker
        ; test_case "Slack falls back to the channel's members" `Quick
            test_slack_mentions_fall_back_to_channel_members
        ; test_case "channel members read until every id is seen" `Quick
            test_channel_members_reads_until_every_id_is_seen
        ] );
      ( "thread and blocks args",
        [
          test_case "thread_ts decode closes its domain" `Quick
            test_thread_ts_args_decode;
          test_case "blocks decode closes its domain" `Quick
            test_blocks_args_decode;
          test_case "nested blocks and reserved controls on replay" `Quick
            test_nested_block_limits_and_replay;
          test_case "blocks cannot carry question buttons" `Quick
            test_blocks_args_refuse_question_buttons;
          test_case "question button positions round trip" `Quick
            test_question_button_positions_round_trip;
          test_case "reply_to_message_id decode closes its domain" `Quick
            test_reply_to_message_id_args_decode;
          test_case "reaction arguments and approved input" `Quick
            test_reaction_args_and_approved_input;
          test_case "thread args and approved input" `Quick
            test_thread_args_and_approved_input;
          test_case "a bound channel's thread takes a post" `Quick
            test_a_bound_channels_thread_takes_a_post;
          test_case "a reaction channel comes from the conversation" `Quick
            test_reaction_channel_comes_from_the_conversation;
          test_case "a Slack reaction goes through the Keeper's own app" `Quick
            test_slack_reaction_goes_through_the_keepers_own_app;
          test_case "attachment_ids and as_voice_message decode closes its domain" `Quick
            test_discord_files_args_decode;
          test_case "approved Discord input carries a reply target" `Quick
            test_approved_discord_input_carries_reply;
          test_case "Discord presentation cannot issue decisions on replay" `Quick
            test_approved_components;
          test_case "Discord presentation approval, replay and activity" `Quick
            (staged_post ~rich:true);
          test_case "approved Discord input carries files and voice" `Quick
            test_approved_discord_input_carries_files;
          test_case "approved file metadata is immutable and ordered" `Quick test_upload_metadata;
          test_case "Slack attachment_ids args, gate input, and file upload replay" `Quick
            test_slack_files_args_and_replay;
          test_case "attachments are held before approval" `Quick
            test_discord_attachments_held_before_approval;
          test_case "files become durable only at the gate" `Quick
            test_files_become_durable_only_at_the_gate;
          test_case "a spoken clip is a voice message file" `Quick
            test_spoken_clip_is_a_voice_message_file;
          test_case "explicit thread_ts wins over continuation" `Quick
            test_resolve_explicit_thread_ts_wins_over_continuation;
          test_case "explicit thread_ts travels without continuation" `Quick
            test_resolve_explicit_thread_ts_without_continuation;
        ] );
      ( "delivery target",
        [
          test_case "json round trip" `Quick
            test_delivery_target_json_round_trip;
          test_case "decode rejects widened input" `Quick
            test_delivery_target_decode_rejects_widened_input;
          test_case "post target maps to destination coordinates" `Quick
            test_delivery_target_of_post_target_drops_payload_only;
        ] );
      ( "assistant append",
        [
          test_case "persists assistant line with typed surface" `Quick
            test_assistant_message_persists_with_typed_surface;
          test_case "replay preserves Discord/Slack surface and conversation metadata" `Quick
            test_replay_connector_post_preserves_discord_and_slack_coordinates;
          test_case "explicit posts group with messages at their registered destination" `Quick
            test_registered_post_context;
          test_case "a text into the conversation in hand waits for its answer cable" `Quick
            test_a_text_here_waits_for_its_answer_cable;
          test_case "a stopped post leaves its trace" `Quick
            test_a_stopped_post_leaves_its_trace;
          test_case "a question post is masc's own" `Quick
            test_a_question_post_is_masc_s_own;
          test_case "Slack post replay revalidates route after approval" `Quick
            test_slack_post_replay_revalidates_route_after_approval;
        ] );
      ( "slack session control",
        [
          test_case "args and gate input roundtrip and validation" `Quick
            test_slack_session_args_and_gate_input;
          test_case "own-app routing, own token execution and rejected error disposition" `Quick
            test_slack_session_own_app_routing_and_exec;
        ] );
    ]
