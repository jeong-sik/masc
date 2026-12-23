(* Missing and blank settings use the default. Unknown policies and
   malformed TOML stop startup. Keep old nonempty user restrictions visible
   even if the ID can never match. *)

open Alcotest
open Masc
module G = Server_discord_in_process_gateway
module State = Channel_gate_discord_state

external unsetenv : string -> unit = "masc_test_unsetenv"

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv key previous
      | None -> unsetenv key)
    (fun () ->
      Unix.putenv key value;
      f ())
;;

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path
    end
    else Sys.remove path
;;

let with_temp_dir f =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-discord-preworker-%d-%d" (Unix.getpid ())
         (Random.bits ()))
  in
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)
;;

let ps p = Discord_gateway_state.trigger_policy_to_string p
let default_str = ps (G.default_trigger_policy ())

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

(* -- load_trigger_policy_from_toml: the TOML plane in isolation -- *)

let test_toml_missing_file_is_unset () =
  with_temp_dir @@ fun dir ->
  match
    G.load_trigger_policy_from_toml
      ~path:(Filename.concat dir "runtime.toml")
  with
  | Ok G.Runtime_toml_missing -> ()
  | Ok _ -> fail "expected Runtime_toml_missing"
  | Error e -> failf "expected missing, got error: %s"
                 (G.trigger_policy_load_error_to_string e)

let test_toml_missing_key_is_unset () =
  with_temp_dir @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path "[discord]\nother = \"x\"\n";
  match G.load_trigger_policy_from_toml ~path with
  | Ok G.Trigger_policy_missing -> ()
  | Ok _ -> fail "expected Trigger_policy_missing"
  | Error e -> failf "expected missing key, got error: %s"
                 (G.trigger_policy_load_error_to_string e)

let test_toml_empty_value_is_unset () =
  with_temp_dir @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path "[discord]\ntrigger_policy = \"  \"\n";
  match G.load_trigger_policy_from_toml ~path with
  | Ok G.Trigger_policy_missing -> ()
  | Ok _ -> fail "expected Trigger_policy_missing for blank value"
  | Error e -> failf "expected unset, got error: %s"
                 (G.trigger_policy_load_error_to_string e)

let test_toml_valid_value_loads () =
  with_temp_dir @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path "[discord]\ntrigger_policy = \"mention_only\"\n";
  match G.load_trigger_policy_from_toml ~path with
  | Ok (G.Trigger_policy_loaded p) ->
    check string "loaded policy" "mention_only" (ps p)
  | Ok _ -> fail "expected loaded policy"
  | Error e -> failf "expected policy, got error: %s"
                 (G.trigger_policy_load_error_to_string e)

let test_toml_malformed_is_load_error () =
  with_temp_dir @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path "[discord\ntrigger_policy = \"mention_only\"\n";
  match G.load_trigger_policy_from_toml ~path with
  | Error (G.Runtime_toml_invalid _) -> ()
  | Error e -> failf "expected Runtime_toml_invalid, got: %s"
                 (G.trigger_policy_load_error_to_string e)
  | Ok _ -> fail "malformed TOML must not load"

let test_toml_wrong_type_is_load_error () =
  with_temp_dir @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  write_file path "[discord]\ntrigger_policy = 7\n";
  match G.load_trigger_policy_from_toml ~path with
  | Error (G.Trigger_policy_invalid _) -> ()
  | Error e -> failf "expected Trigger_policy_invalid, got: %s"
                 (G.trigger_policy_load_error_to_string e)
  | Ok _ -> fail "a non-string trigger_policy must not load"

let test_toml_invalid_policy_is_load_error () =
  with_temp_dir @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  List.iter
    (fun value ->
      write_file path (Printf.sprintf "[discord]\ntrigger_policy = %S\n" value);
      match G.load_trigger_policy_from_toml ~path with
      | Error (G.Trigger_policy_invalid _) -> ()
      | Error e -> failf "expected Trigger_policy_invalid, got: %s"
                     (G.trigger_policy_load_error_to_string e)
      | Ok _ -> failf "%s must not load" value)
    [ "mention_ony"; "user_only:" ]

(* -- resolved_trigger_policy: runtime.toml > default -- *)

(* The runtime.toml of the temp workspace [dir], under its config root
   [<dir>/.masc/config]. Adopting [dir] points the config resolver there, so
   the TOML plane is under test control. *)
let runtime_toml_in dir =
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:dir dir in
  List.iter
    (fun path -> if not (Sys.file_exists path) then Unix.mkdir path 0o700)
    [ Filename.dirname config_root; config_root ];
  Filename.concat config_root "runtime.toml"

let test_configured_value_resolves () =
  with_temp_dir @@ fun dir ->
  write_file (runtime_toml_in dir)
    "[discord]\ntrigger_policy = \"all\"\n";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match G.resolved_trigger_policy () with
  | Ok p -> check string "the configured value resolves" "all" (ps p)
  | Error e -> failf "expected the configured policy, got error: %s"
                 (G.trigger_policy_load_error_to_string e)

let test_invalid_value_is_load_error () =
  with_temp_dir @@ fun dir ->
  write_file (runtime_toml_in dir)
    "[discord]\ntrigger_policy = \"mention_ony\"\n";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match G.resolved_trigger_policy () with
  | Error (G.Trigger_policy_invalid _) -> ()
  | Error e -> failf "expected policy_invalid, got: %s"
                 (G.trigger_policy_load_error_to_string e)
  | Ok p -> failf "invalid value must not resolve, got %s" (ps p)

let test_all_unset_is_default () =
  with_temp_dir @@ fun dir ->
  Masc_test_deps.with_workspace dir @@ fun () ->
  match G.resolved_trigger_policy () with
  | Ok p -> check string "default when nothing configured" default_str (ps p)
  | Error e -> failf "expected default, got error: %s"
                 (G.trigger_policy_load_error_to_string e)

let test_channel_directory_reads_named_channel () =
  match
    G.For_testing.discord_channel_directory_entry
      (`Assoc [ "id", `String "10"; "name", `String "general" ])
  with
  | Ok entry ->
    check (pair string string) "named channel projection"
      ("10", "general") entry
  | Error detail -> fail detail

let test_message_people_directory_prefers_global_names () =
  match
    G.For_testing.discord_message_people_entries
      (`List
        [ `Assoc
            [ "author",
              `Assoc
                [ "id", `String "20"
                ; "global_name", `String "Alice"
                ; "username", `String "alice_1"
                ]
            ]
        ; `Assoc
            [ "author",
              `Assoc
                [ "id", `String "20"
                ; "global_name", `String "Old Alice"
                ; "username", `String "alice_old"
                ]
            ]
        ; `Assoc
            [ "author",
              `Assoc
                [ "id", `String "21"
                ; "global_name", `Null
                ; "username", `String "bob_2"
                ]
            ]
        ])
  with
  | Ok entries ->
    check (list (pair string string)) "person projection"
      [ "20", "Alice"; "21", "bob_2" ] entries
  | Error detail -> fail detail

let test_guild_roles_come_with_the_guild () =
  match
    G.For_testing.discord_guild_role_entries
      (`Assoc
        [ "id", `String "10"
        ; "roles", `List [ `Assoc [ "id", `String "600"; "name", `String "ops" ] ]
        ])
  with
  | Ok entries -> check (list (pair string string)) "roles" [ "600", "ops" ] entries
  | Error detail -> fail detail

let test_full_directory_pages_keep_channels_and_global_people () =
  let channels =
    G.For_testing.discord_channel_directory_entries
      (`List
        [ `Assoc [ "id", `String "30"; "name", `String "general" ]
        ; `Assoc [ "id", `String "31"; "name", `String "ops" ]
        ])
  in
  let members =
    G.For_testing.discord_member_directory_page
      (`List
        [ `Assoc
            [ "nick", `String "Guild Nick"
            ; "user",
              `Assoc
                [ "id", `String "40"
                ; "global_name", `String "Global Name"
                ; "username", `String "account_name"
                ]
            ]
        ])
  in
  (match channels with
   | Ok entries ->
     check (list (pair string string)) "all visible channels"
       [ "30", "general"; "31", "ops" ] entries
   | Error detail -> fail detail);
  match members with
  | Ok (entries, after, count) ->
    check (list (pair string string)) "global identity, not guild nickname"
      [ "40", "Global Name" ] entries;
    check (option string) "member cursor" (Some "40") after;
    check int "member count" 1 count
  | Error detail -> fail detail

let discord_message ~message_id =
  Discord_gateway_client.Message_create
    { channel_id = "8123"
    ; guild_id = Some "G123"
    ; message_id
    ; author_id = "U123"
    ; author_name = Some "operator"
    ; guild_nickname = None
    ; attachments = []
    ; rich_content = Discord_message_body.empty
    ; raw_content = "wake the keeper"
    ; resolved_mentions = []
    ; bot_user_id = Some "B123"
    ; mention_user_ids = []
    ; mentions_bot = true
    ; explicit_mentions_bot = true
    ; replies_to_bot_with_ping = false
    ; author_is_bot = false
    ; author_is_user_message = false
    ; message_reference_channel_id = None
    ; message_reference_message_id = None
    ; referenced_message_author_id = None
    }
;;

let luna_metadata ~base_dir =
  Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:base_dir)
    (Keeper_runtime_root_entry.keeper_basename ~keeper_name:"luna" Metadata)
;;

let write_luna ~base_dir keeper_id =
  let path = luna_metadata ~base_dir in
  Fs_compat.mkdir_p (Filename.dirname path);
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ([ "name", `String "luna"; "paused", `Bool true ]
               @ List.map (fun id -> "keeper_id", Keeper_id.uid_to_yojson id)
                   (Option.to_list keeper_id)))
    |> Result.get_ok in
  write_file path (Yojson.Safe.to_string (Keeper_meta_json.meta_to_json meta))
;;

let install_luna ~base_dir = write_luna ~base_dir (Some (Keeper_id.Uid.generate ()))

let test_durable_accept_precedes_delivery_handoff () =
  with_temp_dir @@ fun base_dir ->
  install_luna ~base_dir;
  Masc_test_deps.with_workspace base_dir @@ fun () ->
  (match State.bind ~channel_id:"8123" ~keeper_name:"luna" ~actor_name:"test" with
   | Error detail -> fail detail
   | Ok _ -> ());
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let observed, resolve_observed = Eio.Promise.create () in
  let ingress =
    Connector_ingress_lane.create ~sw
      ~on_failure:(fun failure -> Eio.Promise.resolve resolve_observed failure)
      ()
  in
  let accepted_before_delivery = ref false in
  let observed_delivery = ref None in
  let dispatch ~channel:_ ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name:_ ~idempotency_key:_ ~metadata:_
      ~content:_ =
    accepted_before_delivery := true;
    Gate_protocol.Reply
      { content = "queued"
      ; structured = None
      ; stats = None
      ; message_request = None
      }
  in
  let dispatch_for_delivery delivery =
    observed_delivery := Some delivery;
    dispatch
  in
  G.For_testing.submit_triggered_event
    ~deliver:(fun () ->
      if not !accepted_before_delivery then
        failwith "delivery ran before durable accept";
      failwith "observe Discord ingress identity")
    ingress ~dispatch_for_delivery ~base_dir
    (discord_message ~message_id:"discord-exact-123");
  check bool "accept completed before handoff" true !accepted_before_delivery;
  (match !observed_delivery with
   | Some
       { continuation_channel =
           Keeper_continuation_channel.Discord
             { guild_id = continuation_guild_id
             ; channel_id
             ; parent_channel_id = continuation_parent_channel_id
             ; thread_id = continuation_thread_id
             ; reply_to_message_id
             ; user_id
             }
       ; surface =
           Surface_ref.Discord
             { guild_id; channel_id = surface_channel_id; parent_channel_id
             ; thread_id }
       ; conversation_id
       ; external_message_id
       ; workspace_id
       ; attachments = []
       ; mention_source = _
       ; fork_candidate
       } ->
     check string "Discord delivery channel" "8123" channel_id;
     check string "Discord delivery actor" "U123" user_id;
     check (option string) "Discord continuation guild"
       (Some "G123") continuation_guild_id;
     check (option string) "Discord continuation parent"
       None continuation_parent_channel_id;
     check (option string) "Discord continuation thread"
       None continuation_thread_id;
     check (option string) "Discord continuation reply target"
       (Some "discord-exact-123") reply_to_message_id;
     check string "Discord surface channel" "8123" surface_channel_id;
     check (option string) "Discord surface guild" (Some "G123") guild_id;
     check (option string) "Discord surface parent" None parent_channel_id;
     check (option string) "Discord surface thread" None thread_id;
     check (option string) "Discord conversation identity"
       (Some "discord:G123:channel:8123") conversation_id;
     check (option string) "Discord external event identity"
       (Some "discord-exact-123") external_message_id;
     check (option string) "Discord delivery workspace identity"
       (Some "G123") workspace_id;
     (match fork_candidate with
      | Some address ->
        check string "Discord fork workspace" "G123" address.Keeper_fork_dialogue.workspace;
        check string "Discord fork channel" "8123" address.channel;
        check string "Discord fork speaker" "U123" address.speaker;
        check string "Discord fork receiver" "B123" address.receiver;
        check string "Discord fork message" "discord-exact-123" address.message;
        (match address.route with
         | Keeper_fork_dialogue.Discord
             { parent = None; binding = Keeper_fork_dialogue.Exact } ->
           ()
         | Keeper_fork_dialogue.Discord _
         | Keeper_fork_dialogue.Slack _ ->
           fail "Discord leaf emitted the wrong fork route")
      | None -> fail "Discord leaf did not supply its authenticated fork candidate")
   | Some _ -> fail "Discord leaf emitted another connector projection"
   | None -> fail "Discord leaf did not emit a delivery projection");
  let failure = Eio.Promise.await observed in
  check string "exact Discord message id" "discord-exact-123"
    failure.Connector_ingress_lane.event_id.opaque_id;
  check string "typed source" "discord_triggered" failure.event_id.source;
  let (Connector_ingress_lane.Keeper_lane keeper_name) = failure.lane in
  check string "resolved Keeper lane" "luna" keeper_name
;;

(* #51900: the guild calls the bot "KinoBot" and channel 8123 is bound to
   "luna". A Keeper that read "@KinoBot 안녕" took its own mention for
   another bot. The mention is named only after the binding is read: the
   bot's id reads as the bound Keeper on both lanes, other people keep their
   Discord names, a message decoded without the bot's id renders every
   mention by name as before, and an unbound channel still reaches no
   Keeper. *)
let discord_bot_id = "900000000000000001"
let discord_bob_id = "900000000000000999"

let mention_payload ~channel_id ~message_id =
  let user ~id ~username ~global_name =
    `Assoc
      [ "id", `String id
      ; "username", `String username
      ; "global_name", `String global_name
      ]
  in
  `Assoc
    [ "id", `String message_id
    ; "channel_id", `String channel_id
    ; "guild_id", `String "G123"
    ; "content",
      `String (Printf.sprintf "<@%s> 안녕 <@%s>" discord_bot_id discord_bob_id)
    ; "author", user ~id:"U123" ~username:"operator" ~global_name:"Operator"
    ; "mentions",
      `List
        [ user ~id:discord_bot_id ~username:"kino_bot" ~global_name:"KinoBot"
        ; user ~id:discord_bob_id ~username:"bob_2" ~global_name:"Bob"
        ]
    ]
;;

let decoded_mention ~bot_user_id ~channel_id ~message_id =
  match
    Discord_gateway_state.decode_dispatch ~bot_user_id
      ~event_name:"MESSAGE_CREATE"
      ~payload:(mention_payload ~channel_id ~message_id)
  with
  | Ok event -> event
  | Error detail -> fail detail
;;

let row ?trigger ?(unmentioned = Channel_gate_discord_binding.Wake) target =
  { Channel_gate_discord_binding.target
  ; keeper_name = "luna"
  ; stance = { trigger; unmentioned }
  }

(* The channel bound so that a message that starts no turn wakes the Keeper. *)
let wake_rows =
  [ row ~unmentioned:Channel_gate_discord_binding.Wake
      (Channel_gate_discord_binding.Channel "8123")
  ]

let drain_luna ingress =
  (* Lanes are FIFO: once this marker runs, every earlier callback on the
     Keeper's lane has run. *)
  let drained, resolve_drained = Eio.Promise.create () in
  (match
     Connector_ingress_lane.submit ingress
       ~lane:(Connector_ingress_lane.Keeper_lane "luna")
       ~event_id:{ source = "test"; opaque_id = "drain" }
       (fun () -> Eio.Promise.resolve resolve_drained ())
   with
   | Ok () -> Eio.Promise.await drained
   | Error error -> fail (Connector_ingress_lane.submit_error_to_string error))
;;

let with_bound_luna ?thread_id ?rows f =
  with_temp_dir @@ fun base_dir ->
  install_luna ~base_dir;
  Masc_test_deps.with_workspace base_dir @@ fun () ->
  (match rows with
   | None ->
     (match State.bind ~channel_id:"8123" ~keeper_name:"luna" ~actor_name:"test" with
      | Error detail -> fail detail
      | Ok _ -> ())
   | Some rows ->
     let connector_dir =
       Common.connector_state_dir_of_base ~base_path:base_dir Common.Connector_discord
     in
     Fs_compat.mkdir_p connector_dir;
     write_file (Filename.concat connector_dir Common.connector_bindings_filename)
       (Yojson.Safe.to_string (Channel_gate_discord_binding.encode rows)));
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  Option.iter
    (fun thread_id ->
      State.register_thread ~thread_id ~parent_channel_id:"8123";
      Eio.Switch.on_release sw (fun () -> State.unregister_thread ~thread_id))
    thread_id;
  let failures = ref [] in
  let ingress =
    Connector_ingress_lane.create ~sw
      ~on_failure:(fun failure -> failures := failure :: !failures)
      ()
  in
  let after_drain = f ~base_dir ingress in
  drain_luna ingress;
  check (list string) "no ingress callback failed" []
    (List.map
       (fun (failure : Connector_ingress_lane.failure) ->
         Connector_ingress_lane.failure_reason_to_string failure.reason)
       !failures);
  after_drain ()
;;

(* With no bot token the reaction and the post both stop before the network.
   The counted outcomes show which of the two the delivery chose. A reply
   counter moves only when the delivery tried to post. *)
let delivery_counters =
  let dispatch outcome =
    Otel_transport_metric_names.metric_discord_inbound_dispatch, outcome
  and reply outcome =
    Otel_transport_metric_names.metric_discord_outbound_replies, outcome
  in
  [ dispatch "receipt_reaction_error"; dispatch "receipt_reacted"
  ; dispatch "reply_send_error"; dispatch "reply_sent"; dispatch "empty_reply"
  ; reply "send_error"; reply "sent"; reply "empty" ]
;;

let delivery_counter_values () =
  List.map
    (fun (metric, outcome) ->
      Otel_metric_store_core.metric_value_or_zero metric
        ~labels:[ "outcome", outcome ] ())
    delivery_counters
;;

let check_delivery_outcome ~content ~message_request ~expected =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  let before = delivery_counter_values () in
  with_bound_luna @@ fun ~base_dir ingress ->
  (* A reaction names numeric ids; the shared fixture's channel is not one. *)
  (match State.bind ~channel_id:"123" ~keeper_name:"luna" ~actor_name:"test" with
   | Error detail -> fail detail
   | Ok _ -> ());
  let message =
    match discord_message ~message_id:"456" with
    | Discord_gateway_client.Message_create created ->
      Discord_gateway_client.Message_create { created with channel_id = "123" }
    | _ -> fail "expected a message event"
  in
  let dispatch ~channel:_ ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name:_ ~idempotency_key:_ ~metadata:_
      ~content:_ =
    Gate_protocol.Reply
      { content; structured = None; stats = None; message_request }
  in
  G.For_testing.submit_triggered_event ingress ~base_dir
    ~dispatch_for_delivery:(fun _ -> dispatch)
    message;
  fun () ->
    let names =
      List.map (fun (metric, outcome) -> metric ^ " " ^ outcome) delivery_counters
    in
    check (list (pair string (float 0.))) "counted delivery outcomes"
      (List.map2
         (fun name counter ->
           name, if List.mem counter expected then 1. else 0.)
         names delivery_counters)
      (List.combine names
         (List.map2 ( -. ) (delivery_counter_values ()) before))
;;

let queued_request request_id =
  { Gate_protocol.request_id
  ; destination_type = "keeper"
  ; destination_id = "luna"
  ; channel = State.channel
  ; actor_id = Some "U123"
  ; status = Gate_protocol.Queued
  ; modalities = [ "text" ]
  ; transport = Some State.channel
  ; metadata = []
  }
;;

let test_a_taken_message_is_marked_not_answered_with_a_receipt () =
  check_delivery_outcome
    ~content:"luna accepted operation discord-msg-456 (queued)"
    ~message_request:(Some (queued_request "discord-msg-456"))
    ~expected:
      [ ( Otel_transport_metric_names.metric_discord_inbound_dispatch
        , "receipt_reaction_error" ) ]
;;

let test_a_reply_that_is_the_answer_is_posted () =
  check_delivery_outcome ~content:"the answer" ~message_request:None
    ~expected:
      [ ( Otel_transport_metric_names.metric_discord_inbound_dispatch
        , "reply_send_error" )
      ; Otel_transport_metric_names.metric_discord_outbound_replies, "send_error"
      ]
;;

let test_the_receipt_mark_is_the_eyes_emoji () =
  match G.For_testing.receipt_emoji with
  | Error detail -> fail detail
  | Ok emoji ->
    check string "receipt mark" "👀"
      (Discord_rest_client.reaction_emoji_to_string emoji)
;;

let test_own_bot_mention_reads_as_the_bound_keeper () =
  with_bound_luna @@ fun ~base_dir ingress ->
  let delivered = ref [] in
  let dispatch ~channel:_ ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key:_ ~metadata:_
      ~content =
    delivered := (keeper_name, content) :: !delivered;
    Gate_protocol.Reply
      { content = ""; structured = None; stats = None; message_request = None }
  in
  let triggered event =
    G.For_testing.submit_triggered_event ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery:(fun _ -> dispatch) ~base_dir event
  in
  triggered
    (decoded_mention ~bot_user_id:(Some discord_bot_id) ~channel_id:"8123"
       ~message_id:"9100");
  triggered
    (decoded_mention ~bot_user_id:None ~channel_id:"8123" ~message_id:"9101");
  triggered
    (decoded_mention ~bot_user_id:(Some discord_bot_id) ~channel_id:"C404"
       ~message_id:"9102");
  fun () ->
    check (list (pair string string))
      "the Keeper reads its own mention as itself; unbound reaches no Keeper"
      [ "luna", "@luna 안녕 @Bob"; "luna", "@KinoBot 안녕 @Bob" ]
      (List.rev !delivered)
;;

let no_turn _delivery ~channel:_ ~channel_user_id:_ ~channel_user_name:_
    ~channel_workspace_id:_ ~keeper_name:_ ~idempotency_key:_ ~metadata:_
    ~content:_ =
  fail "an unmentioned message started a turn"

let test_ambient_own_bot_mention_reads_as_the_bound_keeper () =
  with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
  G.For_testing.submit_ambient_event ingress ~base_dir
    ~dispatch_for_delivery:no_turn
    (decoded_mention ~bot_user_id:(Some discord_bot_id) ~channel_id:"8123"
       ~message_id:"9103");
  fun () ->
    let ambient =
      Keeper_external_attention.load_events ~base_path:base_dir
        ~keeper_name:"luna"
      |> List.filter_map (fun (Keeper_external_attention.Recorded item) ->
           match item.Keeper_external_attention.external_message with
           | Some { Keeper_external_attention.message_id = "9103"; _ } ->
             Some item.Keeper_external_attention.content_preview
           | Some _ | None -> None)
    in
    check (list string) "the ambient record reads it the same way"
      [ "@luna 안녕 @Bob" ] ambient
;;

let test_thread_and_guild_nickname_survive_ingress () =
  let thread_id = "thread-456" in
  let first_user = "900000000000000001" in
  let second_user = "900000000000000002" in
  with_bound_luna ~thread_id ~rows:wake_rows @@ fun ~base_dir ingress ->
  let event ?webhook_id ?bot ?system ?flags ?(message_type = 0)
            ~message_id ~author_id ~global_name ~nickname () =
    let fields key = function None -> [] | Some value -> [ key, value ] in
    let payload =
      `Assoc
        ([ "id", `String message_id
        ; "type", `Int message_type
        ; "channel_id", `String thread_id
        ; "guild_id", `String "G123"
        ; "content", `String "A message in the thread"
        ; "author", `Assoc ([ "id", `String author_id; "global_name", `String global_name ]
                            @ fields "bot" bot @ fields "system" system)
        ; "member", `Assoc [ "nick", `String nickname ]
         ] @ fields "webhook_id" webhook_id @ fields "flags" flags)
    in
    match Discord_gateway_state.decode_dispatch ~bot_user_id:None
            ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok event -> event
    | Error detail -> fail detail
  in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery)
      ~channel:_ ~channel_user_id ~channel_user_name ~channel_workspace_id:_
      ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ =
    check string "triggered account" first_user channel_user_id;
    check string "triggered nickname" "New nickname" channel_user_name;
    (match delivery.surface with
     | Surface_ref.Discord
         { guild_id = Some "G123"; parent_channel_id = Some "8123";
           thread_id = Some id; _ } ->
       check string "delivery thread" thread_id id
     | _ -> fail "missing Discord delivery thread coordinates");
    Gate_protocol.Reply
      { content = ""; structured = None; stats = None; message_request = None }
  in
  let release, resolve_release = Eio.Promise.create () in
  (match Connector_ingress_lane.submit ingress
           ~lane:(Connector_ingress_lane.Keeper_lane "luna")
           ~event_id:{ source = "test"; opaque_id = "hold" }
           (fun () -> Eio.Promise.await release) with
   | Ok () -> ()
   | Error error -> fail (Connector_ingress_lane.submit_error_to_string error));
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery
    (event ~message_id:"m1" ~author_id:first_user ~global_name:"First" ~nickname:"Nickname" ());
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery
    (event ~message_id:"m2" ~author_id:second_user ~global_name:"Second" ~nickname:"Nickname" ());
  G.For_testing.submit_triggered_event ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery ~base_dir
    (event ~message_type:19 ~message_id:"m3" ~author_id:first_user ~global_name:"First"
       ~nickname:"New nickname" ());
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery
    (event ~webhook_id:(`String "900000000000000003") ~message_id:"m4" ~author_id:first_user
       ~global_name:"First" ~nickname:"Nickname" ());
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery
    (event ~bot:(`String "false") ~message_id:"m5" ~author_id:first_user
       ~global_name:"First" ~nickname:"Nickname" ());
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery
    (event ~message_type:7 ~message_id:"m6" ~author_id:first_user
       ~global_name:"First" ~nickname:"Nickname" ());
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery
    (event ~system:(`Bool true) ~message_id:"m7" ~author_id:first_user
       ~global_name:"First" ~nickname:"Nickname" ());
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery
    (event ~flags:(`Int 2) ~message_id:"m8" ~author_id:first_user
       ~global_name:"First" ~nickname:"Nickname" ());
  State.unregister_thread ~thread_id;
  Eio.Promise.resolve resolve_release ();
  fun () ->
    let observations =
      Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:"luna"
      |> List.map (fun (Keeper_external_attention.Recorded item) ->
        (match item.conversation.surface with
         | Surface_ref.Discord
             { guild_id = Some "G123"; parent_channel_id = Some "8123";
               thread_id = Some id; _ } ->
           check string "recorded thread" thread_id id
         | _ -> fail "missing Discord observation thread coordinates");
        match item.external_message with
        | Some message ->
          check bool "message and conversation have the same surface" true
            (Surface_ref.equal item.conversation.surface message.surface);
          let account =
            Option.map
              (fun account ->
                Yojson.Safe.Util.(Connector_account_ref.to_json account |> member "user_id" |> to_string))
              (Keeper_external_attention.original_message_account item)
          in
          message.message_id, (item.actor.actor_id, item.actor.display_name, account)
        | None -> fail "missing Discord message identity")
      |> List.sort (fun (left, _) (right, _) -> String.compare left right)
    in
    check (list (pair string (triple (option string) (option string) (option string))))
      "user accounts survive nicknames, and unproven authors have no account"
      [ "m1", (Some first_user, Some "Nickname", Some first_user)
      ; "m2", (Some second_user, Some "Nickname", Some second_user)
      ; "m3", (Some first_user, Some "New nickname", Some first_user)
      ; "m4", (Some first_user, Some "Nickname", None)
      ; "m5", (Some first_user, Some "Nickname", None)
      ; "m6", (Some first_user, Some "Nickname", None)
      ; "m7", (Some first_user, Some "Nickname", None)
      ; "m8", (Some first_user, Some "Nickname", None)
      ] observations;
    check (option string) "guild nickname stays out of the global directory"
      (Some "First")
      (Keeper_connector_names.recall ~base_dir ~connector:"discord"
         ~scope:Keeper_connector_names.Person ~id:first_user)
;;

(* A message that does not mention the bot, as the state machine would hand
   it to the ambient path under the connector policy. *)
let plain_message ?(guild = true) ?(content = "그냥 말") ?reply_ping ~channel_id ~message_id
    () =
  let guild_fields = if guild then [ "guild_id", `String "G123" ] else [] in
  (* A reply to one of the bot's messages, with the reply ping on or off. *)
  let message_type, reply_fields =
    match reply_ping with
    | None -> 0, []
    | Some ping ->
      let bot = `Assoc [ "id", `String discord_bot_id ] in
      ( 19
      , [ "referenced_message", `Assoc [ "author", bot ]
        ; "mentions", `List (if ping then [ bot ] else [])
        ] )
  in
  let payload =
    `Assoc
      ([ "id", `String message_id
       ; "type", `Int message_type
       ; "channel_id", `String channel_id
       ; "content", `String content
       ; ( "author"
         , `Assoc
             [ "id", `String "900000000000000007"; "username", `String "operator" ] )
       ]
       @ guild_fields @ reply_fields)
  in
  match
    Discord_gateway_state.decode_dispatch ~bot_user_id:(Some discord_bot_id)
      ~event_name:"MESSAGE_CREATE" ~payload
  with
  | Ok event -> event
  | Error detail -> fail detail

let recorded_message_ids ~base_dir =
  Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:"luna"
  |> List.filter_map (fun (Keeper_external_attention.Recorded item) ->
    Option.map
      (fun (message : Keeper_external_attention.external_message_ref) ->
         message.message_id)
      item.external_message)
  |> List.sort String.compare

(* Runs one plain message through [rows] and reports whether it started a
   turn and what was recorded. *)
let route_plain_message ~rows ?guild ?reply_ping ~channel_id () =
  let turns = ref 0 in
  let recorded = ref [] in
  with_bound_luna ~rows (fun ~base_dir ingress ->
    let dispatch_for_delivery _delivery ~channel:_ ~channel_user_id:_
        ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name:_
        ~idempotency_key:_ ~metadata:_ ~content:_ =
      incr turns;
      Gate_protocol.Reply
        { content = ""; structured = None; stats = None; message_request = None }
    in
    G.For_testing.submit_ambient_event ~deliver:(fun () -> ()) ingress ~base_dir
      ~dispatch_for_delivery
      (plain_message ?guild ?reply_ping ~channel_id ~message_id:"9200" ());
    fun () -> recorded := recorded_message_ids ~base_dir);
  !turns, !recorded

let model_control_fixture () =
  let channel_id = "710" and guild_id = "720" and user_id = "730" in
  let event ?reply ?(ping=true) id text =
    let bot = `Assoc [ "id", `String discord_bot_id; "bot", `Bool true ] in
    let extra = match reply with
      | None -> ["type", `Int 0]
      | Some target ->
        [ "type", `Int 19
        ; "message_reference", `Assoc [ "channel_id", `String channel_id; "message_id", `String target ]
        ; "referenced_message", `Assoc [ "id", `String target; "author", bot ] ]
    in
    let content = if ping then "<@" ^ discord_bot_id ^ "> " ^ text else text in
    let payload =
      `Assoc ([ "id", `String id; "channel_id", `String channel_id; "guild_id", `String guild_id
              ; "author", `Assoc [ "id", `String user_id; "username", `String "reader" ]
              ; "content", `String content; "mentions", `List (if ping then [bot] else []) ] @ extra)
    in
    match Discord_gateway_state.decode_dispatch ~bot_user_id:(Some discord_bot_id)
            ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok event -> event
    | Error detail -> fail detail
  in
  let menu = Server_discord_model_menu.create ~now:(fun () -> 2.)
      ~capture:(fun ~keeper_name:_ () -> true)
      ~available:(fun ~keeper_name ->
        Keeper_model_choice.For_testing.options ~keeper_name ~name_of:Option.some
          (Runtime_lane.make ~id:"writing" ["red"; "blue"])) in
  channel_id, user_id, event, menu
;;

let test_gateway_restart_with_pending_receipts () =
  let token = "initial-discord-bot" in
  with_env "DISCORD_BOT_TOKEN" token @@ fun () ->
  with_bound_luna @@ fun ~base_dir ingress ->
  let _, _, _, menu = model_control_fixture () in
  let attempts = ref [] in
  let record id authorize =
    let allowed = authorize () in
    attempts := (id, allowed) :: !attempts;
    allowed
  in
  let react ~authorize ~channel_id:_ ~message_id =
    if record message_id authorize then Ok () else Error "withdrawn"
  in
  let post ~authorize ~channel_id:_ ~reply_to_message_id ~content:_ =
    if record reply_to_message_id authorize then Ok "999"
    else Error (State.Rest_error Discord_rest_client.Delivery_withdrawn)
  in
  let select ~model_choice:_ ~delivery:_ = fail "unexpected model selection" in
  let models : G.model_routing = { menu; select; post } in
  let submit message_id message_request =
    let dispatch_for_delivery _ ~channel:_ ~channel_user_id:_ ~channel_user_name:_
        ~channel_workspace_id:_ ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ =
      Gate_protocol.Reply { content = "reply"; structured = None; stats = None; message_request }
    in
    G.For_testing.submit_triggered_event ~models ~react
      ~current_installation:(fun () -> State.current_installation ~base_path:base_dir ~token)
      ingress ~base_dir ~dispatch_for_delivery (discord_message ~message_id)
  in
  submit "101" (Some (queued_request "first"));
  submit "102" None;
  drain_luna ingress;
  let release, resume = Eio.Promise.create () in
  (match Connector_ingress_lane.submit ingress
           ~lane:(Connector_ingress_lane.Keeper_lane "luna")
           ~event_id:{ source = "test"; opaque_id = "hold" }
           (fun () -> Eio.Promise.await release) with
   | Ok () -> ()
   | Error error -> fail (Connector_ingress_lane.submit_error_to_string error));
  submit "103" (Some (queued_request "second"));
  submit "104" None;
  Unix.putenv "DISCORD_BOT_TOKEN" "replacement-discord-bot";
  Eio.Promise.resolve resume ();
  fun () ->
    check (list (pair string bool)) "only the receiving bot can react or reply"
      ["101", true; "102", true; "103", false; "104", false] (List.rev !attempts)
;;

let test_interrupted_model_control_lookup () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  let channel_id, _, event, menu = model_control_fixture () in
  let rows = [row ~trigger:Mention_only (Channel channel_id)] in
  with_bound_luna ~rows @@ fun ~base_dir ingress ->
  let replies = ref [] in
  let post ~authorize:_ ~channel_id:_ ~reply_to_message_id ~content =
    check bool "a posted reply has a body" true (String.trim content <> "");
    replies := reply_to_message_id :: !replies;
    Ok ("8" ^ reply_to_message_id)
  in
  let select ~model_choice:_ ~delivery:_ = fail "an uncertain selection started a turn" in
  let models : G.model_routing = { menu; select; post } in
  let submit = G.For_testing.submit_triggered_event ~models ingress ~base_dir
      ~dispatch_for_delivery:no_turn in
  submit (event "1201" "/model sky");
  drain_luna ingress;
  check (list string) "the menu was posted" ["1201"] !replies;
  let path = Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name:"luna" in
  write_file path "{";
  let selection = event ~reply:"81201" "1202" "/choose 2" in
  submit selection;
  submit selection;
  drain_luna ingress;
  check (list string) "one uncertainty notice for the selection" ["1202"; "1201"] !replies;
  check string "the interrupted row was not changed" "{" (Fs_compat.load_file path);
  write_file path "";
  submit selection;
  submit (event "1202" "changed body");
  submit (event ~reply:"81202" "1203" "2");
  fun () ->
    check (list string) "the notice is still a control and the selection stays claimed"
      ["1203"; "1202"; "1201"] !replies;
    check (list string) "no admission before or after repair" [] (recorded_message_ids ~base_dir)
;;

let test_model_control_admission () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  let test ~reject unmentioned =
    let channel_id, user_id, event, menu = model_control_fixture () in
    let rows = [row ~trigger:Mention_only ~unmentioned (Channel channel_id)] in
    with_bound_luna ~rows @@ fun ~base_dir ingress ->
    let turns = ref [] and receipts = ref [] in
    let drain () = drain_luna ingress in
    let post ~authorize:_ ~channel_id:_ ~reply_to_message_id ~content =
      if reply_to_message_id = "1104" then (
        check bool "send an admission notice" true (String.trim content <> "");
        check bool "internal cause stays private" false (String.contains content '#'));
      receipts := reply_to_message_id :: !receipts;
      Ok ("8" ^ reply_to_message_id)
    in
    let select ~(model_choice : Keeper_chat_operation_payload.discord_selection)
        ~(delivery : Gate_keeper_backend.connector_delivery)
        ~channel:_ ~channel_user_id ~channel_user_name:_ ~channel_workspace_id:_
        ~keeper_name ~idempotency_key ~metadata:_ ~content =
      check string "selection belongs to the reader" user_id channel_user_id;
      check string "selection belongs to the binding" "luna" keeper_name;
      check string "confirmation owns admission" "discord-msg-1104" idempotency_key;
      check (option string) "confirmation owns delivery" (Some "1104") delivery.external_message_id;
      check string "original message owns quoted context" "1101" model_choice.question_message_id;
      turns := (content, Option.map Keeper_model_choice.label model_choice.preferred) :: !turns;
      if reject then Gate_protocol.Keeper_error_result "#internal"
      else Gate_protocol.Reply { content = ""; structured = None; stats = None; message_request = None }
    in
    let models : G.model_routing = {menu; select; post} in
    let dispatch_for_delivery _ = fail "a menu message reached ordinary chat" in
    let triggered = G.For_testing.submit_triggered_event ~models ingress ~base_dir ~dispatch_for_delivery in
    let ambient = G.For_testing.submit_ambient_event ~models ingress ~base_dir ~dispatch_for_delivery in
    ambient (event ~ping:false "1100" "/모델 draft");
    triggered (event "1101" "/모델 sky");
    drain ();
    check (list string) "one menu in the original conversation" ["1101"] !receipts;
    let reply = "81101" in
    let oversized = event "1110" ("/모델 " ^ String.make (Channel_gate.max_content_length ()) 'a') in
    triggered oversized;
    triggered oversized;
    List.iter
      (fun id ->
        triggered (event id "edited into an ordinary question");
        ambient (event ~ping:false id "edited into an ambient message"))
      ["1101"; "1110"];
    ambient (event ~reply ~ping:false "1102" "/선택 취소");
    triggered (event ~reply ~ping:false "1103" "/선택 1");
    drain ();
    check (list string) "controls create no Keeper attention" [] (recorded_message_ids ~base_dir);
    (* A row-level trigger may admit a reply the connector policy did not.
       A repeated delivery and a bare reply to the spent menu cannot run. *)
    ambient (event ~reply "1104" "/선택 3");
    triggered (event ~reply "1104" "/선택 3");
    triggered (event "1104" "edited to look like an ordinary question");
    ambient (event ~reply ~ping:false "1105" "3");
    triggered (event ~reply "1106" "3");
    drain ();
    check (list string) "tell the sender once if admission was uncertain"
      (if reject then ["1104"] else []) (List.filter (String.equal "1104") !receipts);
    let correction = "81106" in
    ambient (event ~reply:correction ~ping:false "1107" "2");
    triggered (event ~reply:correction "1108" "2");
    triggered (event ~reply:correction "1108" "2");
    if reject then triggered (event ~reply:"81104" "1109" "1");
    fun () ->
      check (list string) "a rejected control gets one notice on replay"
        ["1110"] (List.filter (String.equal "1110") !receipts);
      check (list string) "a repeated correction is not answered twice"
        ["1108"] (List.filter (String.equal "1108") !receipts);
      check (list (pair string (option string))) "one question, one preferred model"
        ["sky", Some "blue"] !turns;
      check (list string) "only the submitted question was recorded" ["1104"]
        (recorded_message_ids ~base_dir)
  in
  List.iter (fun stance -> test ~reject:false stance; test ~reject:true stance)
    [Channel_gate_discord_binding.Passive; Wake]
;;

let test_row_stance_decides_an_unmentioned_message () =
  let outcome = check (pair int (list string)) in
  let channel = Channel_gate_discord_binding.Channel "8123" in
  outcome "an inheriting row records it" (0, [ "9200" ])
    (route_plain_message ~rows:[ row channel ] ~channel_id:"8123" ());
  outcome "a row trigger replaces the connector policy" (1, [ "9200" ])
    (route_plain_message
       ~rows:[ row ~trigger:Discord_gateway_state.All channel ]
       ~channel_id:"8123" ());
  let mention_only =
    row ~trigger:Discord_gateway_state.Mention_only channel
  in
  outcome "a row trigger counts a reply that pings the bot" (1, [ "9200" ])
    (route_plain_message ~rows:[ mention_only ] ~reply_ping:true
       ~channel_id:"8123" ());
  outcome "and not a reply with the ping off" (0, [ "9200" ])
    (route_plain_message ~rows:[ mention_only ] ~reply_ping:false
       ~channel_id:"8123" ());
  outcome "a passive row records it" (0, [ "9200" ])
    (route_plain_message
       ~rows:[ row ~unmentioned:Channel_gate_discord_binding.Passive channel ]
       ~channel_id:"8123" ());
  outcome "an ignoring row records nothing" (0, [])
    (route_plain_message
       ~rows:[ row ~unmentioned:Channel_gate_discord_binding.Ignore channel ]
       ~channel_id:"8123" ());
  outcome "a server row answers an unbound channel" (0, [ "9200" ])
    (route_plain_message
       ~rows:[ row (Channel_gate_discord_binding.Server "G123") ]
       ~channel_id:"C777" ());
  outcome "a bound direct message starts a turn" (1, [ "9200" ])
    (route_plain_message ~rows:[ row channel ] ~guild:false ~channel_id:"8123" ());
  outcome "a server row never answers a direct message" (0, [])
    (route_plain_message
       ~rows:[ row (Channel_gate_discord_binding.Server "G123") ]
       ~guild:false ~channel_id:"8123" ())

(* What one unmentioned message that names the Keeper leaves behind on a row
   with the given stance: the chat rows, how many entries the Keeper's queue
   holds, how many lines it owes, and its recent direct lines. *)
let stored_after_unmentioned_message ?(deliveries = 1) ~unmentioned () =
  let rows = ref [] and queued = ref (-1) in
  let channel = Channel_gate_discord_binding.Channel "8123" in
  with_bound_luna ~rows:[ row ~unmentioned channel ] (fun ~base_dir ingress ->
    for _ = 1 to deliveries do
      G.For_testing.submit_ambient_event ~deliver:(fun () -> ()) ingress ~base_dir
        ~dispatch_for_delivery:no_turn
        (plain_message ~content:"@luna 이건 지나가는 말" ~channel_id:"8123"
           ~message_id:"9300" ())
    done;
    fun () ->
      rows := Keeper_chat_store.load ~base_dir ~keeper_name:"luna";
      queued :=
        (match
           Keeper_registry_event_queue.snapshot_result ~base_path:base_dir "luna"
         with
         | Ok queue -> Keeper_event_queue.length queue
         | Error detail -> fail detail));
  let owed =
    Keeper_world_observation_message_scope.pending_messages_of_messages
      ~targets:[ "luna" ] !rows
  in
  let recent =
    Keeper_world_observation_message_scope.recent_direct_conversation_of_messages
      !rows
  in
  !rows, !queued, List.length owed, List.length recent

let test_passive_row_records_and_queues_nothing () =
  (* The [Wake] row is the control: the same message is queued, owed and
     recent there, so the zeros below are the stance's doing. *)
  let _, wake_queued, wake_owed, wake_recent =
    stored_after_unmentioned_message
      ~unmentioned:Channel_gate_discord_binding.Wake ()
  in
  check (triple int int int) "wake: queued, owed, recent" (1, 1, 1)
    (wake_queued, wake_owed, wake_recent);
  let rows, queued, owed, recent =
    stored_after_unmentioned_message
      ~unmentioned:Channel_gate_discord_binding.Passive ()
  in
  check (triple int int int) "passive: queued, owed, recent" (0, 0, 0)
    (queued, owed, recent);
  match rows with
  | [ stored ] ->
    check bool "the row is passive" true
      (stored.Keeper_chat_store.disposition = Keeper_chat_store.Passive_row);
    check int "the literal name is not a mention" 0
      (List.length stored.Keeper_chat_store.mentions);
    check (option string) "the row carries the Discord message id"
      (Some "9300") stored.Keeper_chat_store.external_message_id;
    let redelivered, _, _, _ =
      stored_after_unmentioned_message ~deliveries:2
        ~unmentioned:Channel_gate_discord_binding.Passive ()
    in
    check int "the same message delivered twice is one row" 1
      (List.length redelivered)
  | other -> failf "expected one chat row, got %d" (List.length other)

let push_attention_outside_tail ~base_dir (original : Keeper_external_attention.item) =
  let dedupe_key =
    Keeper_external_attention.discord_message_dedupe_key
      ~conversation_id:original.conversation.conversation_id ~message_id:"9302"
  in
  let filler =
    { original with
      event_id = Keeper_external_attention.event_id_of_dedupe_key dedupe_key
    ; dedupe_key
    ; external_message =
        Option.map
          (fun (message : Keeper_external_attention.external_message_ref) ->
            { message with message_id = "9302" })
          original.external_message
    ; content_preview =
        String.make (Keeper_external_attention.dedup_window_bytes + 1) 'x'
    }
  in
  (match Keeper_external_attention.record ~base_path:base_dir filler with
   | `Recorded -> ()
   | `Duplicate _ -> fail "the filler was already recorded"
   | `Error detail -> fail detail)
;;

let queued_for_luna ~base_dir =
  match Keeper_registry_event_queue.snapshot_result ~base_path:base_dir "luna" with
  | Ok queue -> Keeper_event_queue.length queue
  | Error detail -> fail detail
;;

let image : Discord_gateway_state.inbound_attachment =
  { ia_id = "9509"; ia_filename = "diagram.png"; ia_size = Some 7; ia_content_type = Some "image/png" }
;;

let file_channel = "8123"

let file_message ?(channel_id = file_channel) ~message_id ~content attachments =
  match plain_message ~channel_id ~message_id ~content () with
  | Discord_gateway_client.Message_create message ->
    Discord_gateway_client.Message_create { message with attachments }
  | _ -> fail "expected a Discord message"
;;

let test_triggered_retries_with_model_routing () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
  let models : G.model_routing =
    { menu = Server_discord_model_menu.create ~now:(fun () -> 2.)
        ~capture:(fun ~keeper_name:_ () -> true)
        ~available:(fun ~keeper_name:_ -> fail "a retry opened a menu")
    ; select = (fun ~model_choice:_ ~delivery:_ -> fail "a retry selected a model")
    ; post = (fun ~authorize:_ ~channel_id:_ ~reply_to_message_id:_ ~content:_ -> fail "unexpected reply")
    }
  in
  let retry ~first ~again ~body ~files ~fork =
    let attempts = ref 0 in
    let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery)
          ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
          ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content =
      check string "original body" body content;
      check bool "original files" true (delivery.attachments = files);
      check bool "original fork eligibility" fork (Option.is_some delivery.fork_candidate);
      incr attempts;
      if !attempts = 1 then Gate_protocol.Keeper_error_result "owner unavailable"
      else Gate_protocol.Reply { content = ""; structured = None; stats = None; message_request = None }
    in
    let submit = G.For_testing.submit_triggered_event ~models ~deliver:ignore
        ingress ~dispatch_for_delivery ~base_dir in
    submit first;
    let path = Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name:"luna" in
    let original = Fs_compat.load_file path in
    write_file path (original ^ "{");
    submit again;
    check int "an uncertain lookup cannot redispatch" 1 !attempts;
    write_file path original;
    submit again;
    check int "a control claim cannot hide the recovered ordinary admission" 2 !attempts
  in
  let photo = file_message ~message_id:"9501" ~content:"" in
  retry ~first:(photo [image]) ~again:(photo []) ~body:"[file] diagram.png · 7 bytes · image/png"
    ~files:(Keeper_chat_operation_payload.discord_files ["9509"]) ~fork:false;
  let plain = file_message ~message_id:"9502" in
  retry ~first:(plain ~content:"plain question" [])
    ~again:(plain ~content:"/model different question" [image])
    ~body:"plain question" ~files:[] ~fork:true;
  G.For_testing.submit_triggered_event ~models ~deliver:ignore ingress
    ~dispatch_for_delivery:no_turn ~base_dir (file_message ~message_id:"9503" ~content:"" []);
  fun () ->
    check (list string) "fresh empty input has no admission" ["9501"; "9502"]
      (recorded_message_ids ~base_dir)
;;

let test_previously_ambiguous_question_stays_history () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
  let event = plain_message ~channel_id:"8123" ~message_id:"9504" () in
  let dispatch_for_delivery _delivery ~channel:_ ~channel_user_id:_
      ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name:_
      ~idempotency_key:_ ~metadata:_ ~content:_ =
    Gate_protocol.Keeper_error_result "interrupted after admission"
  in
  let submit = G.For_testing.submit_triggered_event ~deliver:ignore ingress ~base_dir in
  submit ~dispatch_for_delivery event;
  drain_luna ingress;
  let keeper_name = "luna" in
  let module A = Keeper_external_attention in
  let old =
    match A.load_events_result ~base_path:base_dir ~keeper_name with
    | Ok [A.Recorded original] ->
      A.Recorded { original with
        metadata = ("route", "triggered") :: List.remove_assoc "route" original.metadata }
    | _ -> fail "expected one original"
  in
  write_file (A.attention_path ~base_path:base_dir ~keeper_name)
    (Yojson.Safe.to_string (A.event_to_json old) ^ "\n");
  submit ~dispatch_for_delivery:no_turn event;
  fun () ->
    check (list string) "the old question remains once without redispatch"
      ["9504"] (recorded_message_ids ~base_dir)
;;

let test_empty_ambient_retry_recovers_the_admitted_file () =
  let exercise unmentioned ~queued =
    with_bound_luna ~rows:[row ~unmentioned (Channel "8123")] @@ fun ~base_dir ingress ->
    let submit = G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn in
    let message = file_message ~message_id:"9501" ~content:"" in
    let transcript = Keeper_chat_store.chat_path ~base_dir ~keeper_name:"luna" in
    Fs_compat.mkdir_p transcript;
    submit (message [image]);
    drain_luna ingress;
    check (list string) "admitted before writing the transcript" ["9501"]
      (recorded_message_ids ~base_dir);
    (* Leave just the original attention, as after an interruption between
       committing attention and writing the passive receipt. *)
    (match unmentioned with
     | Channel_gate_discord_binding.Passive ->
       let path = Keeper_discord_passive_inbox.For_testing.path ~base_path:base_dir in
       Unix.rename path (path ^ ".saved")
     | Wake -> ()
     | Ignore -> fail "this binding should admit the message");
    Unix.rmdir transcript;
    (match message [] with
     | Discord_gateway_client.Message_create created ->
       submit (Discord_gateway_client.Message_create { created with author_is_user_message = false })
     | _ -> fail "expected a Discord message");
    G.For_testing.submit_triggered_event ~deliver:ignore ingress ~dispatch_for_delivery:no_turn
      ~base_dir (message [image]);
    drain_luna ingress;
    check int "wrong actor type or route cannot finish the admission" 0
      (List.length (Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna"));
    check int "no stimulus before recovery" 0 (queued_for_luna ~base_dir);
    submit (message []);
    fun () ->
      check (list string) "recovered the original file once" ["[file] diagram.png · 7 bytes · image/png"]
        (List.map (fun (row : Keeper_chat_store.chat_message) -> row.content)
           (Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna"));
      check int "only a wake creates a stimulus" queued (queued_for_luna ~base_dir)
  in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  exercise Channel_gate_discord_binding.Wake ~queued:1;
  exercise Channel_gate_discord_binding.Passive ~queued:0
;;

let check_unstored_passive ~block_attention =
  let module Inbox = Keeper_discord_passive_inbox in
  let thread_id = "630000000000000001" and message_id = "9505" in
  let rows = [row ~unmentioned:Passive (Channel thread_id)] in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna ~rows ~thread_id @@ fun ~base_dir ingress ->
  let submit = G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn in
  let message content = plain_message ~channel_id:thread_id ~message_id ~content () in
  let path = Inbox.For_testing.path ~base_path:base_dir in
  let pending () =
    match Inbox.pending_keepers ~base_path:base_dir with
    | Ok keepers -> keepers
    | Error detail -> fail detail
  in
  let transcript () = Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna" in
  let blocked = if block_attention then
      Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name:"luna"
    else path in
  Fs_compat.mkdir_p blocked;
  submit (message "first body");
  drain_luna ingress;
  Unix.rmdir blocked;
  check (list string) "maintenance can discover the waiting message" ["luna"] (pending ());
  check (list string) "attention precedes SQLite" (if block_attention then [] else [message_id])
    (recorded_message_ids ~base_dir);
  let retry = message "different body" in
  (match retry with
   | Discord_gateway_client.Message_create created ->
     submit (Discord_gateway_client.Message_create { created with author_id = discord_bob_id });
     submit (Discord_gateway_client.Message_create { created with author_is_user_message = false })
   | _ -> fail "expected a Discord message");
  State.register_thread ~thread_id ~parent_channel_id:"C456";
  submit retry;
  drain_luna ingress;
  check int "a changed speaker, account type or parent cannot project the receipt" 0
    (List.length (transcript ()));
  check bool "mismatched retries do not alter the initial storage stage"
    block_attention (Sys.file_exists path);
  check (list string) "mismatched retries cannot introduce an original"
    (if block_attention then [] else [message_id]) (recorded_message_ids ~base_dir);
  check (list string) "the original is still available for recovery" ["luna"] (pending ());
  State.register_thread ~thread_id ~parent_channel_id:"8123";
  submit retry;
  fun () ->
    check (list string) "matching retry projects only the first body" ["first body"]
      (List.map (fun (entry : Keeper_chat_store.chat_message) -> entry.content) (transcript ()));
    check (list string) "the retry did not record attention again" [message_id]
      (recorded_message_ids ~base_dir);
    check (list string) "the waiting receipt was settled" [] (pending ())
;;

let test_unstored_passive_requires_original_sender_and_parent () =
  check_unstored_passive ~block_attention:true;
  check_unstored_passive ~block_attention:false
;;

let with_waiting_passive run =
  let channel_id = file_channel in
  let rows = [row ~unmentioned:Passive (Channel channel_id)] in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna ~rows @@ fun ~base_dir ingress ->
  let submit = G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn in
  let path = Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name:"luna" in
  Fs_compat.mkdir_p (Filename.dirname path);
  let pending () =
    match Keeper_discord_passive_inbox.pending_keepers ~base_path:base_dir with
    | Ok keepers -> keepers
    | Error detail -> fail detail
  in
  let contents () =
    Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna"
    |> List.map (fun (entry : Keeper_chat_store.chat_message) -> entry.content)
  in
  run ~base_dir ~ingress ~path ~submit ~pending ~contents;
  fun () ->
    check int "no wake" 0 (queued_for_luna ~base_dir);
    check (list string) "no unresolved receipt" [] (pending ())
;;

let test_passive_waits_for_a_readable_log () =
  let module Inbox = Keeper_discord_passive_inbox in
  with_waiting_passive @@ fun ~base_dir ~ingress:_ ~path ~submit ~pending ~contents ->
  let marker = "masked-on-arrival" and later = "masked-before-admission" in
  let env = Filename.concat
      (Keeper_secret_projection.secret_root ~base_path:base_dir ~keeper_name:"luna") "env" in
  Fs_compat.mkdir_p env;
  let fixture = Filename.concat env "EXAMPLE" in
  write_file fixture marker;
  write_file path "{broken}\n";
  submit (file_message ~message_id:"9300" ~content:"" []);
  submit (file_message ~message_id:" " ~content:"invalid coordinates" []);
  check (list string) "invalid and unsupported inputs are never queued" [] (pending ());
  let file = { image with ia_filename = marker ^ "-" ^ later ^ ".png" } in
  submit (file_message ~message_id:"9301" ~content:("lunch " ^ marker ^ " " ^ later) [file]);
  submit (file_message ~message_id:"9301" ~content:"replacement" []);
  G.replay_pending_passive ~base_dir;
  check (list string) "first candidate retained" ["luna"] (pending ());
  check (list string) "no projection while the log is broken" [] (contents ());
  let inbox = Inbox.For_testing.path ~base_path:base_dir in
  check bool "only masked data reaches the durable candidate" false
    (String_util.contains_substring (In_channel.with_open_bin inbox In_channel.input_all) marker);
  write_file fixture later;
  write_file path "";
  let conversation_id = Keeper_discord_conversation.id ~guild_id:(Some "G123") ~channel_id:file_channel in
  let before trigger_message_id =
    match Inbox.replay ~base_path:base_dir ~keeper_name:"luna"
            ~scope:(Before { conversation_id; trigger_message_id }) with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  before "9301";
  check (list string) "a trigger cannot see a later or equal message" [] (contents ());
  before "9302";
  G.replay_pending_passive ~base_dir;
  check (list string) "the original is admitted once" ["9301"] (recorded_message_ids ~base_dir);
  let log = In_channel.with_open_bin path In_channel.input_all in
  check bool "text and file metadata respect both redaction policies" false
    (String_util.contains_substring log marker || String_util.contains_substring log later);
  match contents () with
  | [body] ->
    check bool "only the first message reached the transcript" true
      (String.starts_with ~prefix:"lunch " body && String_util.contains_substring body ".png"
       && not (String_util.contains_substring body marker || String_util.contains_substring body later))
  | _ -> fail "expected the first redacted message exactly once"
;;

let test_passive_retry_cannot_change_producer () =
  with_waiting_passive @@ fun ~base_dir ~ingress ~path ~submit ~pending ~contents ->
  let message_id = "9301" in
  let message content = file_message ~message_id ~content [] in
  let _, _, _, menu = model_control_fixture () in
  let select ~model_choice:_ ~delivery:_ = fail "a passive retry selected a model" in
  let post ~authorize:_ ~channel_id:_ ~reply_to_message_id:_ ~content:_ =
    fail "a passive retry posted a reply" in
  let models : G.model_routing = { menu; select; post } in
  let ping content =
    match message ("<@" ^ discord_bot_id ^ "> " ^ content) with
    | Discord_gateway_client.Message_create created ->
      G.For_testing.submit_triggered_event ~models ingress ~base_dir ~dispatch_for_delivery:no_turn
        (Discord_gateway_client.Message_create
           { created with mentions_bot = true; explicit_mentions_bot = true })
    | _ -> fail "expected a Discord message"
  in
  let bind unmentioned =
    match State.bind_target ~target:(Channel "8123") ~keeper_name:"luna"
            ~stance:{ trigger = None; unmentioned } ~actor_name:"test" with
    | Ok _ -> ()
    | Error detail -> fail detail
  in
  write_file path "{broken}\n";
  submit (message "first body");
  check (list string) "first candidate retained" ["luna"] (pending ());
  ping "/model changed";
  write_file path "";
  ping "/model changed";
  ping "edited into a question";
  drain_luna ingress;
  check bool "no model control claim" false (Server_discord_model_menu.claimed menu ~message_id);
  check (list string) "a ping cannot introduce an original" [] (recorded_message_ids ~base_dir);
  bind Wake;
  submit (message "edited into a wake");
  drain_luna ingress;
  check int "no stimulus for the held ID" 0 (queued_for_luna ~base_dir);
  check (list string) "no wake admission" [] (recorded_message_ids ~base_dir);
  check (list string) "no wake projection" [] (contents ());
  check (list string) "the passive candidate survived both retries" ["luna"] (pending ());
  bind Passive;
  G.replay_pending_passive ~base_dir;
  check (list string) "one original" [message_id] (recorded_message_ids ~base_dir);
  check (list string) "only the first body" ["first body"] (contents ())
;;

let while_luna_waits ingress run =
  let release, resume = Eio.Promise.create () in
  (match Connector_ingress_lane.submit ingress
           ~lane:(Connector_ingress_lane.Keeper_lane "luna")
           ~event_id:{ source = "test"; opaque_id = "hold" }
           (fun () -> Eio.Promise.await release) with
   | Ok () -> ()
   | Error error -> fail (Connector_ingress_lane.submit_error_to_string error));
  Fun.protect ~finally:(fun () -> Eio.Promise.resolve resume ()) run;
  drain_luna ingress
;;

let test_queued_wake_cannot_outlive_the_passive_claim () =
  with_waiting_passive @@ fun ~base_dir ~ingress ~path ~submit ~pending ~contents ->
  let message content = file_message ~message_id:"9301" ~content [] in
  write_file path "{broken}\n";
  submit (message "held");
  check (list string) "first candidate retained" ["luna"] (pending ());
  write_file path "";
  (match State.bind_target ~target:(Channel "8123") ~keeper_name:"luna"
           ~stance:{ trigger = None; unmentioned = Wake } ~actor_name:"test" with
   | Ok _ -> ()
   | Error detail -> fail detail);
  while_luna_waits ingress (fun () ->
    submit (message "edited into a wake");
    G.replay_pending_passive ~base_dir;
    check (list string) "maintenance retires the revoked claim" [] (pending ()));
  check (list string) "the queued edit cannot become an original" [] (recorded_message_ids ~base_dir);
  check (list string) "no projection after revocation" [] (contents ())
;;

let purge_luna ~base_dir =
  match Keeper_discord_passive_inbox.purge ~base_path:base_dir ~keeper_name:"luna"
          ~remove_transcript:(fun () -> Ok ()) with
  | Ok () -> ()
  | Error detail -> fail detail
;;

(* No pending passive item. A former recipient's wake must not create
   attention in the next lifetime, even if the same name is still bound. *)
let test_queued_wake_requires_the_original_keeper () =
  let exercise label change =
    with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
    let wake id =
      G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn
        (file_message ~message_id:id ~content:"waiting" [])
    in
    while_luna_waits ingress (fun () ->
      wake "9310";
      change ~base_dir);
    check (list string) (label ^ ": no original") [] (recorded_message_ids ~base_dir);
    check int (label ^ ": no stimulus") 0 (queued_for_luna ~base_dir);
    check int (label ^ ": no transcript") 0
      (List.length (Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna"));
    fun () -> ()
  in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  exercise "purged, identical metadata" purge_luna;
  exercise "missing Keeper" (fun ~base_dir -> Sys.remove (luna_metadata ~base_dir));
  exercise "another Keeper with the same name" install_luna;
  exercise "removed channel binding" (fun ~base_dir:_ ->
    match State.unbind ~channel_id:"8123" ~actor_name:"test" with
    | Ok _ -> ()
    | Error detail -> fail detail)
;;

let test_trigger_requires_the_original_keeper () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
  let turns = ref [] and receipts = ref [] in
  let dispatch_for_delivery _ ~channel:_ ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content =
    turns := content :: !turns;
    Gate_protocol.Reply { content = ""; structured = None; stats = None;
                          message_request = Some (queued_request "accepted") }
  in
  let react ~authorize ~channel_id:_ ~message_id =
    receipts := (message_id, authorize ()) :: !receipts;
    Ok ()
  in
  let ask message_id content =
    G.For_testing.submit_triggered_event ~current_installation:(Fun.const true) ~react
      ingress ~base_dir ~dispatch_for_delivery (file_message ~message_id ~content [])
  in
  while_luna_waits ingress (fun () ->
    ask "9320" "before";
    purge_luna ~base_dir);
  Sys.remove (luna_metadata ~base_dir);
  ask "9321" "nobody";
  install_luna ~base_dir;
  ask "9322" "after";
  fun () ->
    check (list string) "only messages with a recipient reached the gate" ["before"; "after"]
      (List.rev !turns);
    check (list (pair string bool)) "a delayed receipt cannot reach the next lifetime"
      ["9320", false; "9322", true] (List.rev !receipts)
;;

let test_prior_question_survives_a_waiting_passive_retry () =
  with_waiting_passive @@ fun ~base_dir ~ingress ~path ~submit ~pending ~contents ->
  let message content = file_message ~message_id:"9301" ~content [] in
  let turns = ref [] in
  let dispatch_for_delivery _delivery ~channel:_ ~channel_user_id:_
      ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name:_
      ~idempotency_key:_ ~metadata:_ ~content =
    turns := content :: !turns;
    Gate_protocol.Reply { content = ""; structured = None; stats = None; message_request = None }
  in
  let trigger = G.For_testing.submit_triggered_event ~deliver:ignore ingress ~base_dir
      ~dispatch_for_delivery in
  trigger (message "the original question");
  drain_luna ingress;
  let log = In_channel.with_open_bin path In_channel.input_all in
  write_file path (String.trim log);
  submit (message "passive retry");
  check (list string) "waiting for the complete log" ["luna"] (pending ());
  write_file path log;
  trigger (message "edited question");
  drain_luna ingress;
  G.replay_pending_passive ~base_dir;
  check (list string) "only the admitted question reaches the gate"
    ["the original question"; "the original question"] !turns;
  check string "no second admission" log (In_channel.with_open_bin path In_channel.input_all);
  check (list string) "no passive projection" [] (contents ())
;;

let test_passive_waits_for_owner_evidence () =
  with_waiting_passive @@ fun ~base_dir ~ingress:_ ~path ~submit ~pending ~contents ->
  let keeper_name = "luna" in
  let metadata = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:base_dir)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name Metadata) in
  let original = In_channel.with_open_bin metadata In_channel.input_all in
  write_file path "{broken}\n";
  submit (file_message ~message_id:"9301" ~content:"first body" []);
  write_file path "";
  write_file metadata "{broken}\n";
  (match Keeper_discord_passive_inbox.replay ~base_path:base_dir ~keeper_name ~scope:All with
   | Error _ -> ()
   | Ok () -> fail "history replay could not confirm the owner");
  check (list string) "cannot admit under an unknown owner" [] (recorded_message_ids ~base_dir);
  check (list string) "a metadata read failure is retryable" ["luna"] (pending ());
  write_file metadata original;
  G.replay_pending_passive ~base_dir;
  check (list string) "the original survives metadata recovery" ["first body"] (contents ())
;;

let test_replacement_retires_held_passive_attention () =
  with_waiting_passive @@ fun ~base_dir ~ingress:_ ~path ~submit ~pending ~contents ->
  write_file path "{broken}\n";
  submit (file_message ~message_id:"9301" ~content:"former Keeper" []);
  check (list string) "first candidate retained" ["luna"] (pending ());
  write_file path "";
  install_luna ~base_dir;
  (match Keeper_discord_passive_inbox.replay ~base_path:base_dir ~keeper_name:"luna" ~scope:All with
   | Error detail -> fail detail
   | Ok () -> ());
  check (list string) "a known replacement retires the candidate" [] (pending ());
  check (list string) "no attention for the successor" [] (recorded_message_ids ~base_dir);
  check (list string) "no old transcript" [] (contents ())
;;

let test_passive_receipts_stay_with_the_original_keeper () =
  let module Inbox = Keeper_discord_passive_inbox in
  let exercise ~uidless ~replace =
    with_waiting_passive @@ fun ~base_dir ~ingress ~path:_ ~submit ~pending ~contents ->
    if uidless then write_luna ~base_dir None;
    let metadata = luna_metadata ~base_dir in
    let original = In_channel.with_open_bin metadata In_channel.input_all in
    let replay () = Inbox.replay ~base_path:base_dir ~keeper_name:"luna" ~scope:All in
    while_luna_waits ingress (fun () ->
      submit (file_message ~message_id:"9301" ~content:"first" []);
      check (list string) "the lane still owes a receipt" ["luna"] (pending ());
      Sys.remove metadata;
      check bool "missing metadata does not identify the recipient" true (Result.is_error (replay ()));
      write_file metadata "{broken}\n";
      check bool "unreadable metadata is retryable" true (Result.is_error (replay ()));
      check (list string) "waiting for evidence" ["luna"] (pending ());
      check (list string) "no early projection" [] (contents ());
      if replace then install_luna ~base_dir else write_file metadata original;
      submit (file_message ~message_id:"9302" ~content:"second" []);
      G.replay_pending_passive ~base_dir;
      check (list string) "maintenance settles the matching and retired receipts" [] (pending ()));
    check (list string) "only the matching Keeper sees the first item"
      (if replace then ["second"] else ["first"; "second"]) (contents ())
  in
  List.iter (fun uidless ->
    exercise ~uidless ~replace:false;
    exercise ~uidless ~replace:true) [false; true]
;;

let test_passive_waits_for_the_original_tail () =
  let module Inbox = Keeper_discord_passive_inbox in
  let exercise ~changed_author =
    with_waiting_passive @@ fun ~base_dir ~ingress:_ ~path ~submit ~pending ~contents ->
    let db = Inbox.For_testing.path ~base_path:base_dir in
    Fs_compat.mkdir_p db;
    let message content = file_message ~message_id:"9301" ~content [] in
    submit (message "the original");
    Unix.rmdir db;
    let original = In_channel.with_open_bin path In_channel.input_all in
    (* Simulate the first admission before the SQLite write and a reader
       which cannot see the final newline while receiving a redelivery. *)
    (match Inbox.purge ~base_path:base_dir ~keeper_name:"luna" ~remove_transcript:(fun () -> Ok ()) with
     | Ok () -> () | Error detail -> fail detail);
    write_file path (String.trim original);
    (match message "a changed body" with
     | Discord_gateway_client.Message_create created when changed_author ->
       submit (Discord_gateway_client.Message_create { created with author_id = discord_bob_id })
     | event -> submit event);
    check (list string) "a torn tail cannot prove a new original" ["luna"] (pending ());
    check (list string) "no projection before confirmation" [] (contents ());
    write_file path original;
    G.replay_pending_passive ~base_dir;
    check (list string) "a repaired tail authorizes only its original writer"
      (if changed_author then [] else ["the original"]) (contents ());
    check string "no second admission" original (In_channel.with_open_bin path In_channel.input_all)
  in
  exercise ~changed_author:false;
  exercise ~changed_author:true
;;

let test_deferred_passive_obeys_revocation_and_purge () =
  let exercise ~purge =
    with_waiting_passive @@ fun ~base_dir ~ingress:_ ~path ~submit ~pending ~contents ->
    write_file path "{broken}\n";
    submit (file_message ~message_id:"9301" ~content:"not admitted" []);
    check (list string) "one waiting message" ["luna"] (pending ());
    if purge then (
      match Keeper_discord_passive_inbox.purge ~base_path:base_dir ~keeper_name:"luna"
              ~remove_transcript:(fun () -> Ok ()) with
      | Ok () -> () | Error detail -> fail detail)
    else (
      match State.unbind ~channel_id:file_channel ~actor_name:"test" with
      | Ok _ -> () | Error detail -> fail detail);
    write_file path "";
    G.replay_pending_passive ~base_dir;
    check (list string) "the former route cannot admit anything" [] (recorded_message_ids ~base_dir);
    check (list string) "no transcript for the former owner" [] (contents ())
  in
  exercise ~purge:false;
  exercise ~purge:true
;;

let test_deferred_message_restart () =
  let module Inbox = Keeper_discord_passive_inbox in
  let exercise unmentioned queued =
    with_bound_luna ~rows:[row ~unmentioned (Channel "8123")] @@ fun ~base_dir ingress ->
    let keeper_name = "luna" and base_path = base_dir in
    let path = Keeper_external_attention.attention_path ~base_path ~keeper_name in
    Fs_compat.mkdir_p (Filename.dirname path);
    let pending () = Inbox.pending_keepers ~base_path |> Result.get_ok in
    let submit content =
      G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn
        (plain_message ~channel_id:"8123" ~message_id:"9701" ~content ());
      drain_luna ingress
    in
    write_file path "{broken}\n";
    submit "first @teammate";
    check bool "a durable candidate exists before restart" true
      (Sys.file_exists (Inbox.For_testing.path ~base_path));
    check (list string) "discover the interrupted admission" ["luna"] (pending ());
    check int "no transcript before confirmation" 0
      (List.length (Keeper_chat_store.load_all ~base_dir ~keeper_name));
    check int "no premature wake" 0 (queued_for_luna ~base_dir);
    Inbox.For_testing.forget_callbacks ~base_path ~keeper_name;
    submit "edited @luna";
    Inbox.For_testing.forget_callbacks ~base_path ~keeper_name;
    G.replay_pending_passive ~base_dir;
    check (list string) "a failed retry stays durable" ["luna"] (pending ());
    write_file path "";
    G.replay_pending_passive ~base_dir;
    G.replay_pending_passive ~base_dir;
    submit "another edit";
    fun () ->
      check (list string) "one original" ["9701"] (recorded_message_ids ~base_dir);
      check (list string) "one transcript slot" ["first @teammate"]
        (List.map (fun (m : Keeper_chat_store.chat_message) -> m.content)
           (Keeper_chat_store.load_all ~base_dir ~keeper_name));
      check int "only wake is queued" queued (queued_for_luna ~base_dir);
      check (list string) "both sinks acknowledged" [] (pending ())
  in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  exercise Channel_gate_discord_binding.Passive 0;
  exercise Channel_gate_discord_binding.Wake 1
;;

let test_wake_retries_the_original_admission () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
  let wake = G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn in
  let message content = plain_message ~channel_id:"8123" ~message_id:"9300" ~content () in
  let path = Keeper_chat_store.chat_path ~base_dir ~keeper_name:"luna" in
  Fs_compat.mkdir_p path;
  wake (message "first @teammate");
  drain_luna ingress;
  check int "no wake without a committed row" 0 (queued_for_luna ~base_dir);
  let original =
    match Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:"luna" with
    | [Keeper_external_attention.Recorded item] -> item
    | _ -> fail "the failed append must leave one original"
  in
  push_attention_outside_tail ~base_dir original;
  Unix.rmdir path;
  let retry = message "retry @luna" in
  (match retry with
   | Discord_gateway_client.Message_create created ->
     wake (Discord_gateway_client.Message_create { created with author_id = discord_bob_id })
   | _ -> fail "expected a Discord message");
  G.For_testing.submit_triggered_event ~deliver:ignore ingress ~base_dir
    ~dispatch_for_delivery:no_turn retry;
  drain_luna ingress;
  check int "a different actor cannot finish the wake" 0 (queued_for_luna ~base_dir);
  check int "a different actor cannot write the original row" 0
    (List.length (Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna"));
  wake retry;
  wake (message "again @another");
  fun () ->
    check (list string) "one original and the padding record" ["9300"; "9302"]
      (recorded_message_ids ~base_dir);
    check int "one durable stimulus" 1 (queued_for_luna ~base_dir);
    match Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna" with
    | [stored] ->
      check string "recovery uses the first body" "first @teammate" stored.content;
      check (list string) "recovery uses the first authored mentions" ["teammate"]
        (List.map Keeper_identity.Keeper_id.to_string stored.mentions)
    | _ -> fail "expected one transcript row after recovery and duplicate delivery"
;;

let test_uncertain_attention_cannot_dispatch () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
  let submit message_id =
    let event = plain_message ~channel_id:"8123" ~message_id ~content:"@luna" () in
    G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn event;
    G.For_testing.submit_triggered_event ~deliver:ignore ingress ~base_dir
      ~dispatch_for_delivery:no_turn event;
    drain_luna ingress
  in
  submit " ";
  check (list string) "blank message identity is refused" [] (recorded_message_ids ~base_dir);
  let path = Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name:"luna" in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path "{invalid-record}\n";
  submit "9300";
  fun () ->
    check int "no durable stimulus from an uncertain log" 0 (queued_for_luna ~base_dir);
    check int "no transcript without an original" 0
      (List.length (Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna"))
;;

(* The log cannot say whether the message is new, so no turn starts. Its
   writer would otherwise see nothing at all. *)
let test_unconfirmed_question_notice () =
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  let channel = "8123" in
  with_bound_luna ~rows:[row ~unmentioned:Wake (Channel channel)] @@ fun ~base_dir ingress ->
  let _, _, _, menu = model_control_fixture () in
  let replies = ref [] in
  let post ~authorize ~channel_id ~reply_to_message_id ~content =
    check bool "the original channel is still bound" true (authorize ());
    check string "same channel" channel channel_id;
    check bool "the notice omits the private diagnostic" true
      (String.trim content <> "" && not (String_util.contains_substring content base_dir));
    replies := reply_to_message_id :: !replies;
    Ok ("8" ^ reply_to_message_id)
  in
  let select ~model_choice:_ ~delivery:_ = fail "an ordinary question selected a model" in
  let models : G.model_routing = { menu; select; post } in
  let submit = G.For_testing.submit_triggered_event ~models ~current_installation:(fun () -> true)
      ingress ~base_dir
      ~dispatch_for_delivery:no_turn in
  let path = Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name:"luna" in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path "{invalid-record}\n";
  submit (plain_message ~channel_id:channel ~message_id:"9300" ~content:"@luna" ());
  (match plain_message ~channel_id:channel ~message_id:"9301" ~content:"@luna" () with
   | Discord_gateway_client.Message_create created ->
     submit (Discord_gateway_client.Message_create { created with author_is_user_message = false })
   | _ -> fail "expected a Discord message");
  drain_luna ingress;
  fun () ->
    check (list string) "a person learns it, another bot is not answered" ["9300"] !replies;
    check int "no durable stimulus" 0 (queued_for_luna ~base_dir)
;;

let check_rich_display ~description ~display ~omitted =
  let message = Yojson.Safe.from_string (Printf.sprintf {|{
    "id":"9301","type":0,"channel_id":"8123","guild_id":"G123",
    "content":"hello @teammate","author":{"id":"900000000000000007","username":"operator"},
    "embeds":[{"type":"rich","description":%s}],
    "attachments":[
      {"id":"9302","filename":"graph.png","description":"@caption","size":7,"url":"https://cdn.example/graph.png"},
      {"id":"9303","filename":"secret.png","description":"hidden","size":7,"url":"https://cdn.example/secret.png","flags":8}]
  }|} (Yojson.Safe.to_string (`String description))) in
  let event = match Discord_gateway_state.decode_dispatch ~bot_user_id:(Some discord_bot_id)
                      ~event_name:"MESSAGE_CREATE" ~payload:message with
    | Ok event -> event
    | Error detail -> fail detail
  in
  let check_stored stance expected_mentions =
    with_bound_luna ~rows:[row ~unmentioned:stance (Channel "8123")] @@ fun ~base_dir ingress ->
    G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn event;
    fun () ->
      let markers =
        Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:"luna"
        |> List.filter_map (fun (Keeper_external_attention.Recorded item) ->
          List.assoc_opt "discord.rich_content_omitted" item.metadata)
      in
      let rows = Keeper_chat_store.load ~base_dir ~keeper_name:"luna" in
      match rows with
      | [stored] ->
        check string "visible content survives storage" display stored.content;
        check (list string) "the stored admission reports any omission"
          (if omitted then ["true"] else []) markers;
        check (list string) "only authored addresses can be reactive" expected_mentions
          (List.map Keeper_identity.Keeper_id.to_string stored.mentions);
        check int "the embed creates no pending mention" 0
          (List.length (Keeper_world_observation_message_scope.pending_messages_of_messages
                          ~targets:["luna"] rows))
      | _ -> fail "expected the ambient message"
  in
  check_stored Channel_gate_discord_binding.Wake ["teammate"];
  check_stored Channel_gate_discord_binding.Passive [];
  with_bound_luna ~rows:wake_rows @@ fun ~base_dir ingress ->
  let delivered = ref 0 in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery)
      ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name:_ ~idempotency_key:_ ~metadata ~content =
    check string "display reaches the queued turn" display content;
    check (option string) "the admission reports an omission even if no marker fits"
      (if omitted then Some "true" else None)
      (List.assoc_opt "discord.rich_content_omitted" metadata);
    check (option string) "a retry cannot add a structured ping" (Some "false")
      (List.assoc_opt "mentions_bound_keeper" metadata);
    (match delivery.mention_source with
     | Recorded_mentions ids ->
       check (list string) "only the original author supplied mentions" ["teammate"]
         (List.map Keeper_identity.Keeper_id.to_string ids)
     | Message_body -> fail "expected the persisted mention decision");
    check bool "only the original visible file is submitted, even on a retry" true
      (delivery.attachments = Keeper_chat_operation_payload.discord_files ["9302"]);
    incr delivered;
    Gate_protocol.Reply { content = ""; structured = None; stats = None; message_request = None }
  in
  let submit = G.For_testing.submit_triggered_event ~deliver:ignore ingress
      ~dispatch_for_delivery ~base_dir in
  submit event;
  (match event with
   | Discord_gateway_client.Message_create created ->
     submit (Discord_gateway_client.Message_create { created with
       raw_content = "edited @luna"; mentions_bot = true; explicit_mentions_bot = true;
       attachments = [] });
     submit (Discord_gateway_client.Message_create { created with author_id = discord_bob_id })
   | _ -> fail "expected a Discord message");
  G.For_testing.submit_ambient_event ingress ~base_dir ~dispatch_for_delivery:no_turn event;
  fun () ->
    check int "only the two deliveries by the same actor reach the gate" 2 !delivered;
    check int "a triggered admission cannot be replayed as a wake" 0 (queued_for_luna ~base_dir);
    check int "the turn remains the only transcript producer" 0
      (List.length (Keeper_chat_store.load_all ~base_dir ~keeper_name:"luna"))
;;

let test_rich_mentions_stay_display_only () =
  let display =
    "hello @teammate\n\n@luna\n\n@caption\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]\n\
     [file] graph.png · 7 bytes"
  in
  check_rich_display ~description:"@luna" ~display ~omitted:false
;;

let test_rich_ingress_limit () =
  let run extra =
    let display = "hello @teammate" ^ extra ^ "\n[file] graph.png · 7 bytes" in
    let prefix = "@luna 서울" in
    let description = prefix ^ String.make (4096 - String.length prefix) 'x' in
    with_env "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" (string_of_int (String.length display))
      (fun () -> check_rich_display ~description ~display ~omitted:true)
  in
  run "\n\n@luna 서울\n[Discord rich content omitted]";
  run ""
;;

(* One reaction by the account [plain_message] writes as. *)
let reaction_event ?(guild = true) ?(emoji = "👍")
    ?(user_id = "900000000000000007") ?message_author_id ~channel_id ~message_id
    () =
  let guild_fields =
    if guild
    then
      [ "guild_id", `String "G123"
      ; ( "member"
        , `Assoc
            [ "nick", `String "오퍼레이터"
            ; "user", `Assoc [ "username", `String "operator" ]
            ] )
      ]
    else []
  in
  let author_fields =
    match message_author_id with
    | Some id -> [ "message_author_id", `String id ]
    | None -> []
  in
  let payload =
    `Assoc
      ([ "channel_id", `String channel_id
       ; "message_id", `String message_id
       ; "user_id", `String user_id
       ; "emoji", `Assoc [ "name", `String emoji ]
       ]
       @ guild_fields @ author_fields)
  in
  match
    Discord_gateway_state.decode_dispatch ~bot_user_id:(Some discord_bot_id)
      ~event_name:"MESSAGE_REACTION_ADD" ~payload
  with
  | Ok event -> event
  | Error detail -> fail detail

(* Delivers [events] to a channel bound with [unmentioned] and reports the chat
   rows, how many entries the Keeper's queue holds and how many lines it owes.
   [no_turn] fails the test if any of them starts a turn. *)
let stored_after_reactions ~unmentioned events =
  let rows = ref [] and queued = ref (-1) in
  let channel = Channel_gate_discord_binding.Channel "8123" in
  with_bound_luna ~rows:[ row ~unmentioned channel ] (fun ~base_dir ingress ->
    List.iter
      (G.For_testing.submit_ambient_event ~deliver:(fun () -> ()) ingress
         ~base_dir ~dispatch_for_delivery:no_turn)
      events;
    fun () ->
      rows := Keeper_chat_store.load ~base_dir ~keeper_name:"luna";
      queued :=
        (match
           Keeper_registry_event_queue.snapshot_result ~base_path:base_dir "luna"
         with
         | Ok queue -> Keeper_event_queue.length queue
         | Error detail -> fail detail));
  let owed =
    Keeper_world_observation_message_scope.pending_messages_of_messages
      ~targets:[ "luna" ] !rows
  in
  !rows, !queued, List.length owed

(* A reaction is recorded where the channel's messages are, and never wakes the
   Keeper, whatever the row says about messages that start no turn. *)
let test_a_reaction_is_recorded_and_wakes_nobody () =
  let on_own_message () =
    reaction_event ~message_author_id:discord_bot_id ~channel_id:"8123"
      ~message_id:"9400" ()
  in
  List.iter
    (fun (label, unmentioned) ->
       let rows, queued, owed =
         stored_after_reactions ~unmentioned [ on_own_message () ]
       in
       check (pair int int) (label ^ ": queued, owed") (0, 0) (queued, owed);
       match rows with
       | [ stored ] ->
         check bool (label ^ ": a typed reaction row") true
           (stored.Keeper_chat_store.disposition
            = Keeper_chat_store.Reaction_row
                { emoji = "👍"; reacted_message_id = "9400" });
         check string (label ^ ": what it says")
           "reacted 👍 to message_id 9400, which this bot account posted"
           stored.Keeper_chat_store.content;
         check (option string) (label ^ ": no message id of its own") None
           stored.Keeper_chat_store.external_message_id;
         check (option (pair (option string) (option string)))
           (label ^ ": who reacted")
           (Some (Some "900000000000000007", Some "오퍼레이터"))
           (Option.map
              (fun (speaker : Keeper_chat_store.speaker) ->
                 speaker.speaker_id, speaker.speaker_name)
              stored.Keeper_chat_store.speaker)
       | other -> failf "%s: expected one chat row, got %d" label (List.length other))
    [ "wake", Channel_gate_discord_binding.Wake
    ; "passive", Channel_gate_discord_binding.Passive
    ];
  let ignored, _, _ =
    stored_after_reactions ~unmentioned:Channel_gate_discord_binding.Ignore
      [ on_own_message () ]
  in
  check int "an ignoring row records nothing" 0 (List.length ignored)

(* One row per account, emoji and message: a redelivery adds none. *)
let test_a_redelivered_reaction_is_one_row () =
  let react ?emoji ?user_id ?(message_id = "9401") () =
    reaction_event ?emoji ?user_id ~channel_id:"8123" ~message_id ()
  in
  let rows, _, _ =
    stored_after_reactions ~unmentioned:Channel_gate_discord_binding.Passive
      [ react ()
      ; react ()
      ; react ~emoji:"🔥" ()
      ; react ~user_id:"900000000000000008" ()
      ; react ~message_id:"9402" ()
      ]
  in
  check (list string) "one row for each person, message and emoji"
    [ "reacted 👍 to message_id 9401"
    ; "reacted 🔥 to message_id 9401"
    ; "reacted 👍 to message_id 9401"
    ; "reacted 👍 to message_id 9402"
    ]
    (List.map (fun (stored : Keeper_chat_store.chat_message) -> stored.content) rows)

(* What the executor of a turn the gateway admitted would decode: the delivery's
   own coordinates. *)
let admitted_source (delivery : Gate_keeper_backend.connector_delivery)
    ~channel_user_id ~channel_user_name =
  match
    Result.bind
      (Keeper_chat_operation_payload.source_to_json
         ~submitted_by:channel_user_id ~thread_id:"keeper:luna"
         ~continuation_channel:delivery.continuation_channel
         ~surface:delivery.surface ~channel:"discord" ~channel_user_id
         ~channel_user_name ~channel_workspace_id:"G123"
         ~conversation_id:delivery.conversation_id
         ~external_message_id:delivery.external_message_id
         ~workspace_id:delivery.workspace_id ~extra_mentions:[]
         ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append)
      Keeper_chat_operation_payload.source_of_json
  with
  | Ok source -> source
  | Error detail -> fail detail

(* The lane is held, as it is while an earlier reply is being sent. The gateway
   does not write a passive row on its own loop, and the turn a later trigger
   starts still quotes it. *)
let test_a_turn_quotes_a_passive_row_while_the_lane_is_held () =
  let channel = Channel_gate_discord_binding.Channel "8123" in
  let quoted = ref None in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna
    ~rows:[ row ~unmentioned:Channel_gate_discord_binding.Passive channel ]
    (fun ~base_dir ingress ->
      check bool "the paused Keeper has no registry fiber" false
        (Keeper_registry.is_registered ~base_path:base_dir "luna");
      let passive_ids () =
        Keeper_chat_store.load ~base_dir ~keeper_name:"luna"
        |> List.filter_map (fun (stored : Keeper_chat_store.chat_message) ->
             match stored.disposition with
             | Keeper_chat_store.Passive_row -> stored.external_message_id
             | Keeper_chat_store.Reaction_row _
             | Keeper_chat_store.Conversation
             | Keeper_chat_store.Fork_exchange ->
               None)
      in
      let release, resolve_release = Eio.Promise.create () in
      (match
         Connector_ingress_lane.submit ingress
           ~lane:(Connector_ingress_lane.Keeper_lane "luna")
           ~event_id:{ source = "test"; opaque_id = "hold" }
           (fun () -> Eio.Promise.await release)
       with
       | Ok () -> ()
       | Error error -> fail (Connector_ingress_lane.submit_error_to_string error));
      let dispatch_for_delivery delivery ~channel:_ ~channel_user_id
          ~channel_user_name ~channel_workspace_id:_ ~keeper_name:_
          ~idempotency_key:_ ~metadata:_ ~content:_ =
        let request_id =
          match
            Keeper_chat_delivery_identity.Request_id.of_string "op-after-passive"
          with
          | Ok request_id -> request_id
          | Error detail -> fail detail
        in
        quoted :=
          Some
            (Server_discord_turn_context.passive ~base_path:base_dir
               ~keeper_name:"luna"
               ~succeeded:(fun _ -> Ok false)
               ~delivery_key:(Keeper_chat_delivery_identity.Operation request_id)
               (admitted_source delivery ~channel_user_id ~channel_user_name)
             |> Server_discord_turn_context.passive_lines
             |> List.map Keeper_input_entry.quoted_text);
        Gate_protocol.Reply
          { content = ""; structured = None; stats = None; message_request = None }
      in
      G.For_testing.submit_ambient_event ~deliver:(fun () -> ()) ingress ~base_dir
        ~dispatch_for_delivery
        (plain_message ~content:"step 3 broke" ~channel_id:"8123"
           ~message_id:"9300" ());
      (match Keeper_discord_passive_inbox.pending_keepers ~base_path:base_dir with
       | Ok owners -> check (list string) "the gateway committed the receipt" [ "luna" ] owners
       | Error detail -> fail detail);
      check (list string) "the gateway wrote nothing on its own loop" []
        (passive_ids ());
      G.For_testing.submit_triggered_event ~deliver:(fun () -> ()) ingress
        ~dispatch_for_delivery ~base_dir
        (decoded_mention ~bot_user_id:(Some discord_bot_id) ~channel_id:"8123"
           ~message_id:"9301");
      Eio.Promise.resolve resolve_release ();
      fun () ->
        check (list string) "one row after the lane ran too" [ "9300" ]
          (passive_ids ()));
  match !quoted with
  | None -> fail "the trigger was not dispatched"
  | Some lines ->
    check bool "the turn quotes what was said before the trigger" true
      (List.exists (String.ends_with ~suffix:": step 3 broke") lines)

let test_maintenance_recovers_an_offline_keeper_receipt () =
  let channel = Channel_gate_discord_binding.Channel "8123" in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna
    ~rows:[ row ~unmentioned:Channel_gate_discord_binding.Passive channel ]
    (fun ~base_dir ingress ->
      let transcript = Keeper_chat_store.chat_path ~base_dir ~keeper_name:"luna" in
      Fs_compat.mkdir_p transcript;
      G.For_testing.submit_ambient_event ~deliver:(fun () -> ()) ingress ~base_dir
        ~dispatch_for_delivery:no_turn
        (plain_message ~content:"resume this receipt" ~channel_id:"8123"
           ~message_id:"9300" ());
      G.For_testing.submit_ambient_event ~deliver:(fun () -> ()) ingress ~base_dir
        ~dispatch_for_delivery:no_turn
        (reaction_event ~channel_id:"8123" ~message_id:"9300" ());
      fun () ->
        check bool "the paused Keeper still has no registered fiber" false
          (Keeper_registry.is_registered ~base_path:base_dir "luna");
        let pending () =
          match Keeper_discord_passive_inbox.pending_keepers ~base_path:base_dir with
          | Ok owners -> owners
          | Error detail -> fail detail
        in
        check (list string) "failed transcript append kept the durable receipt"
          ["luna"] (pending ());
        Unix.rmdir transcript;
        G.replay_pending_passive ~base_dir;
        G.replay_pending_passive ~base_dir;
        let rows = Keeper_chat_store.load ~base_dir ~keeper_name:"luna" in
        check (list (option string)) "maintenance projects the message and reaction once"
          [ Some "9300"; None ]
          (List.map (fun (row : Keeper_chat_store.chat_message) -> row.external_message_id) rows);
        check bool "the recovered second row is the typed reaction" true
          (match rows with
           | [ _; row ] ->
             row.disposition = Keeper_chat_store.Reaction_row
               { emoji = "👍"; reacted_message_id = "9300" }
           | [] | [ _ ] | _ :: _ :: _ :: _ -> false);
        check (list string) "the projected receipts are settled" [] (pending ()))

let test_a_trigger_retries_a_failed_passive_append () =
  let channel = Channel_gate_discord_binding.Channel "8123" in
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_bound_luna
    ~rows:[ row ~unmentioned:Channel_gate_discord_binding.Passive channel ]
    (fun ~base_dir ingress ->
      let path = Keeper_chat_store.chat_path ~base_dir ~keeper_name:"luna" in
      Fs_compat.mkdir_p path;
      let quote = ref None in
      let dispatch_for_delivery delivery ~channel:_ ~channel_user_id
          ~channel_user_name ~channel_workspace_id:_ ~keeper_name:_
          ~idempotency_key:_ ~metadata:_ ~content:_ =
        let request_id =
          match Keeper_chat_delivery_identity.Request_id.of_string "op-retry-passive" with
          | Ok request_id -> request_id
          | Error detail -> fail detail
        in
        quote :=
          Server_discord_turn_context.passive ~base_path:base_dir
            ~keeper_name:"luna" ~succeeded:(fun _ -> Ok false)
            ~delivery_key:(Keeper_chat_delivery_identity.Operation request_id)
            (admitted_source delivery ~channel_user_id ~channel_user_name)
          |> Server_discord_turn_context.passive_quote;
        Gate_protocol.Reply
          { content = ""; structured = None; stats = None; message_request = None }
      in
      G.For_testing.submit_ambient_event ingress ~dispatch_for_delivery ~base_dir
        (plain_message ~content:"kept after write failure" ~channel_id:"8123"
           ~message_id:"9300" ());
      fun () ->
        let attention () =
          Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:"luna"
        in
        let original =
          match attention () with
          | [ Keeper_external_attention.Recorded item ] -> item
          | _ -> fail "the failed append still leaves one attention record"
        in
        push_attention_outside_tail ~base_dir original;
        Unix.rmdir path;
        G.For_testing.submit_triggered_event ~deliver:(fun () -> ()) ingress
          ~dispatch_for_delivery ~base_dir
          (decoded_mention ~bot_user_id:(Some discord_bot_id) ~channel_id:"8123"
             ~message_id:"9301");
        check bool "the trigger quotes the recovered passive row" true
          (Option.is_some !quote);
        let passive_ids =
          Keeper_chat_store.load ~base_dir ~keeper_name:"luna"
          |> List.filter_map (fun (stored : Keeper_chat_store.chat_message) ->
            match stored.disposition with
            | Keeper_chat_store.Passive_row -> stored.external_message_id
            | Keeper_chat_store.Reaction_row _
            | Keeper_chat_store.Conversation
            | Keeper_chat_store.Fork_exchange ->
              None)
        in
        check (list string) "the retry commits exactly one passive row" [ "9300" ] passive_ids;
        let original_records =
          List.filter
            (fun (Keeper_external_attention.Recorded item) ->
              String.equal item.event_id original.event_id)
            (attention ())
        in
        check int "retry reuses the original attention beyond the dedup window" 1
          (List.length original_records))

module Gw = Discord_gateway_state

(* -- the params plane above env and TOML -------------------------- *)

(* The gateway publishes what it resolved from env and runtime.toml, and the
   param answers with that until an operator overrides it from the params
   surface. This is the layer that lets a policy change take effect without a
   restart, so what it must hold is: an override wins, and clearing one returns
   to the configured answer rather than to the hardcoded baseline. *)

let installed_policy () = ps (Runtime_params.get Connector_trigger_params.discord)

let set_override policy =
  match Runtime_params.set Connector_trigger_params.discord policy with
  | Ok () -> ()
  | Error detail -> fail ("override rejected: " ^ detail)
;;

let with_clean_override f =
  Fun.protect
    ~finally:(fun () -> Runtime_params.clear Connector_trigger_params.discord)
    f
;;

let with_started_policy configured check_routing =
  with_temp_dir @@ fun base_path ->
  write_file (runtime_toml_in base_path)
    (Printf.sprintf "[discord]\ntrigger_policy = %S\n" (ps configured));
  Masc_test_deps.with_workspace base_path @@ fun () ->
  with_env "DISCORD_BOT_TOKEN" "" @@ fun () ->
  with_clean_override @@ fun () ->
  Fun.protect
    ~finally:(fun () ->
      Connector_trigger_params.set_discord_configured Gw.Mention_or_thread)
    (fun () ->
      let start () =
        Eio_main.run @@ fun env ->
        Eio.Switch.run @@ fun sw ->
        let state = Mcp_server.For_testing.create_state ~base_path in
        List.iter (fun override ->
          Connector_trigger_params.set_discord_configured Gw.Mention_or_thread;
          Runtime_params.clear Connector_trigger_params.discord;
          Option.iter set_override override;
          check bool "no token in the startup fixture" false
            (Option.is_some (Env_config_discord.bot_token_opt ()));
          G.start ~sw ~env ~clock:(Eio.Stdenv.clock env) ~state;
          let expected = Option.value ~default:configured override in
          List.iter (fun json ->
            check string "startup accepted the configuration" "enabled"
              Yojson.Safe.Util.(json |> member "config_state" |> member "state" |> to_string);
            check string "start without a token reports the effective policy"
              (ps expected)
              Yojson.Safe.Util.(json |> member "trigger_policy" |> to_string))
            [ State.status_json () ];
          check bool "transport remains disconnected" false (State.connected ());
          Runtime_params.clear Connector_trigger_params.discord;
          check string "clearing exposes the configuration published by start"
            (ps configured) (installed_policy ()))
          [None; Some Gw.Mention_only]
      in
      start ();
      check_routing (Runtime_params.get Connector_trigger_params.discord))
;;

let test_start_without_token_publishes_configured_policy () =
  with_started_policy Gw.All ignore
;;

let test_start_preserves_stored_user_restrictions () =
  let check_id id =
    with_started_policy (Gw.User_only id) @@ fun policy ->
    List.iter
      (fun author_id ->
        check bool "the stored restriction matches nobody" false
          (Gw.message_starts_turn policy ~author_id ~author_is_bot:false
             ~explicit_mentions_bot:true ~replies_to_bot_with_ping:true ~is_thread:true))
      [ id; "900000000000000007" ];
    let channel_id = "8123" in
    let channel = Channel_gate_discord_binding.Channel channel_id in
    let routed label = check (pair int (list string)) label (1, [ "9200" ]) in
    routed "a binding's mention rule still works"
      (route_plain_message ~rows:[ row ~trigger:Gw.Mention_only channel ]
         ~reply_ping:true ~channel_id ());
    routed "a bound DM still works"
      (route_plain_message ~rows:[ row channel ] ~guild:false ~channel_id ())
  in
  List.iter check_id [ "U123"; "0" ]
;;

let test_configured_answers_without_override () =
  with_clean_override (fun () ->
    Runtime_params.clear Connector_trigger_params.discord;
    Connector_trigger_params.set_discord_configured Gw.All;
    check string "the configured policy answers when nothing overrides it"
      (ps Gw.All) (installed_policy ()))
;;

let test_override_wins_over_configured () =
  with_clean_override (fun () ->
    Connector_trigger_params.set_discord_configured Gw.All;
    set_override Gw.Mention_only;
    check string "an operator override outranks env and TOML"
      (ps Gw.Mention_only) (installed_policy ()))
;;

let test_clear_returns_to_configured () =
  with_clean_override (fun () ->
    Connector_trigger_params.set_discord_configured Gw.Mention_or_thread;
    set_override Gw.All;
    Runtime_params.clear Connector_trigger_params.discord;
    check string "clearing returns to what env and TOML said, not the baseline"
      (ps Gw.Mention_or_thread) (installed_policy ()))
;;

(* The parameterized form is not offered by the picker but must still round
   trip, or an operator who types it loses it on the next read. *)
let test_user_only_round_trips_through_the_param () =
  with_clean_override (fun () ->
    set_override (Gw.User_only "123456789");
    check string "user_only survives serialize and deserialize"
      (ps (Gw.User_only "123456789")) (installed_policy ()))
;;

let test_stored_user_restriction_survives_restart () =
  with_temp_dir @@ fun base_path ->
  let param = Connector_trigger_params.discord in
  let key = Runtime_params.key param in
  let dir = Common.masc_dir_from_base_path ~base_path in
  Fs_compat.mkdir_p dir;
  write_file (Filename.concat dir Runtime_params.params_filename)
    (Yojson.Safe.to_string (`Assoc [ key, `String "user_only:0" ]));
  let reset () =
    Runtime_params.clear ~base_path:(Filename.concat base_path "reset") param
  in
  Fun.protect
    ~finally:(fun () ->
      reset ();
      Connector_trigger_params.set_discord_configured Gw.Mention_or_thread)
    (fun () ->
      Connector_trigger_params.set_discord_configured Gw.All;
      let restart () =
        reset ();
        check string "startup default before override restore" "all" (installed_policy ());
        Runtime_params.restore ~base_path;
        check string "restriction restored verbatim" "user_only:0" (installed_policy ());
        List.iter
          (fun author_id ->
            check bool "a stored invalid user never triggers" false
              (Gw.message_starts_turn (Runtime_params.get param) ~author_id
                 ~author_is_bot:false ~explicit_mentions_bot:true
                 ~replies_to_bot_with_ping:true ~is_thread:true))
          [ "0"; "123" ]
      in
      restart ();
      check bool "a new invalid JSON override is rejected" true
        (Result.is_error (Runtime_params.set_by_key ~base_path key (`String "user_only:01")));
      check bool "a new invalid typed override is rejected" true
        (Result.is_error (Runtime_params.set ~base_path param (Gw.User_only "U123")));
      Runtime_params.persist ~base_path;
      restart ();
      check bool "a valid replacement is accepted" true
        (Result.is_ok (Runtime_params.set_by_key ~base_path key (`String "user_only:123")));
      check string "restriction repaired" "user_only:123" (installed_policy ()))
;;

(* The runtime parameter commits before persistence/audit. Status must follow
   the committed policy even when the subsequent audit append fails, and
   clearing an override must expose the configured policy again. *)
let test_status_follows_param_set_clear_and_failed_audit () =
  with_temp_dir @@ fun base_path ->
  Masc_test_deps.with_workspace base_path (fun () ->
    with_clean_override (fun () ->
      Connector_trigger_params.set_discord_configured Gw.Mention_or_thread;
      let key = Runtime_params.key Connector_trigger_params.discord in
      let mutate f =
        match
          Server_routes_http_routes_activity.mutate_runtime_param_with_effects
            ~base_path ~param_key:key f
        with
        | Ok ((_ : Runtime_params.json_change), (_ : (string * Yojson.Safe.t) list)) -> ()
        | Error detail -> fail ("param mutation rejected: " ^ detail)
      in
      let check_surfaces expected =
        check string "dispatch reads the committed policy" (ps expected)
          (installed_policy ());
        List.iter
          (fun json ->
            check string "connector status reads the committed policy" (ps expected)
              Yojson.Safe.Util.(json |> member "trigger_policy" |> to_string))
          [ State.status_json () ]
      in
      mutate (fun () -> Runtime_params.set_by_key_with_change ~base_path key (`String "all"));
      check_surfaces Gw.All;
      let retained_status = State.status_json () in
      mutate (fun () -> Runtime_params.clear_by_key_with_change ~base_path key);
      check_surfaces Gw.Mention_or_thread;
      check string "retained status is an immutable observation" "all"
        Yojson.Safe.Util.(retained_status |> member "trigger_policy" |> to_string);
      (* A fresh audit destination avoids any previously opened append handle.
         The parameter file remains writable; only the audit append fails. *)
      let failing_base = Filename.concat base_path "audit-failure" in
      let audit_path = Filename.concat
          (Common.masc_dir_from_base_path ~base_path:failing_base) "param_audit.jsonl" in
      Fs_compat.mkdir_p audit_path;
      let audit_failed =
        try
          mutate (fun () ->
            Runtime_params.set_by_key_with_change ~base_path:failing_base key
              (`String "mention_only"));
          false
        with
        | Sys_error _ | Unix.Unix_error _ | Eio.Io _ | Fs_compat.Append_io_error _ -> true
      in
      check bool "the post-commit audit append failed" true audit_failed;
      check_surfaces Gw.Mention_only))
;;

let test_gateway_admits_image_ids_with_the_origin () =
  with_bound_luna @@ fun ~base_dir ingress ->
  let raw = {|{
    "id":"30001","type":0,"channel_id":"8123","guild_id":"G123","content":"what is in the image?",
    "author":{"id":"30002","username":"alice"},
    "attachments":[{"id":"30003","filename":"image.png","size":40,"content_type":"image/png",
      "url":"https://cdn.discordapp.com/attachments/8123/30003/image.png?hm=old"}]}|} in
  let event =
    match Discord_gateway_state.decode_dispatch ~bot_user_id:None
            ~event_name:"MESSAGE_CREATE" ~payload:(Yojson.Safe.from_string raw) with
    | Ok event -> event
    | Error detail -> fail detail
  in
  let observed = ref false in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery)
      ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content =
    check (option string) "recorded message" (Some "30001") delivery.external_message_id;
    check bool "image ID was admitted through the native gateway" true
      (delivery.attachments = [Keeper_chat_operation_payload.Discord_file { attachment_id = "30003" }]);
    check string "queued text retains the image name without the signed URL"
      "what is in the image?\n[file] image.png · 40 bytes · image/png" content;
    observed := true;
    Gate_protocol.Reply { content = ""; structured = None; stats = None; message_request = None }
  in
  G.For_testing.submit_triggered_event ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery ~base_dir event;
  let raw_non_image = {|{
    "id":"30011","type":0,"channel_id":"8123","guild_id":"G123","content":"read this PDF",
    "author":{"id":"30002","username":"alice"},
    "attachments":[{"id":"30013","filename":"guide.pdf","size":0,"content_type":"application/pdf",
      "url":"https://cdn.discordapp.com/attachments/8123/30013/guide.pdf"}]}|} in
  let non_image_event =
    match Discord_gateway_state.decode_dispatch ~bot_user_id:(Some "B123")
            ~event_name:"MESSAGE_CREATE" ~payload:(Yojson.Safe.from_string raw_non_image) with
    | Ok event -> event
    | Error detail -> fail detail
  in
  let observed_non_image = ref false in
  let dispatch_non_image (delivery : Gate_keeper_backend.connector_delivery)
      ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content =
    check (option string) "recorded non-image message" (Some "30011") delivery.external_message_id;
    check bool "PDF is admitted by its ID" true
      (delivery.attachments = Keeper_chat_operation_payload.discord_files [ "30013" ]);
    check bool "the message has no attachment URL" false
      (Astring.String.is_infix ~affix:"https://" content);
    check bool "original PDF is not a text-only fork" true (delivery.fork_candidate = None);
    observed_non_image := true;
    Gate_protocol.Reply { content = ""; structured = None; stats = None; message_request = None }
  in
  G.For_testing.submit_triggered_event ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery:dispatch_non_image ~base_dir non_image_event;
  let recorded =
    Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:"luna"
    |> List.map (fun (Keeper_external_attention.Recorded item) ->
         ( Keeper_external_attention.activity_text item
         , Option.map
             (List.map (fun (file : Keeper_external_attention.attachment) ->
                file.name, file.bytes))
             item.Keeper_external_attention.attachments ))
  in
  check
    (list (pair string (option (list (pair (option string) (option int))))))
    "the timeline gets the written text beside each file, and no size for an unknown one"
    [ "what is in the image?", Some [ Some "image.png", Some 40 ]
    ; "read this PDF", Some [ Some "guide.pdf", None ] ]
    recorded;
  fun () ->
    check bool "durable admission was called" true !observed;
    check bool "non-image admission was called" true !observed_non_image
;;

let test_gateway_admits_component_uploads () =
  with_bound_luna @@ fun ~base_dir ingress ->
  let payload = Yojson.Safe.from_string {|{
    "id":"30021","type":0,"channel_id":"8123","guild_id":"G123","content":"",
    "author":{"id":"30002","username":"alice"},"attachments":[],"flags":32768,
    "components":[{"type":12,"items":[
      {"description":"매출","media":{"attachment_id":"30023","content_type":"image/png",
       "url":"https://cdn.discordapp.com/attachments/8123/30023/chart.png?hm=expires"}},
      {"spoiler":true,"description":"hidden","media":{"attachment_id":"30024",
       "url":"https://cdn.discordapp.com/attachments/8123/30024/other.png?hm=expires"}}
    ]}]}|} in
  let event = match Discord_gateway_state.decode_dispatch ~bot_user_id:(Some "B123")
    ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok event -> event
    | Error detail -> fail detail
  in
  let observed = ref false in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery)
      ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content =
    check (option string) "message ID" (Some "30021") delivery.external_message_id;
    check bool "only the displayed upload enters the operation" true
      (delivery.attachments = Keeper_chat_operation_payload.discord_files ["30023"]);
    check string "queued caption with unknown size"
      "매출\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]\n[file] chart.png · image/png" content;
    observed := true;
    Gate_protocol.Reply { content = ""; structured = None; stats = None; message_request = None }
  in
  G.For_testing.submit_triggered_event ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery ~base_dir event;
  (match Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:"luna" with
   | [Keeper_external_attention.Recorded item] ->
     check string "timeline names only the visible upload"
       "매출\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]" (Keeper_external_attention.activity_text item);
     let files = Option.value item.attachments ~default:[] in
     check (list (pair (option string) (option int))) "metadata never infers a size"
       [Some "chart.png", None]
       (List.map (fun (f : Keeper_external_attention.attachment) -> f.name,f.bytes) files)
   | rows -> failf "expected one admission, got %d" (List.length rows));
  fun () -> check bool "component file reached durable delivery" true !observed
;;

let discord_file_failures (loaded : Server_discord_inbound_media.loaded) =
  List.map (fun ((file : Server_discord_inbound_media.file), reason) -> file.id, reason)
    loaded.failures
;;

let test_discord_documents_sound_video_and_replay_scope () =
  with_temp_dir @@ fun base_path ->
  let module Media = Server_discord_inbound_media in
  let module Payload = Keeper_chat_operation_payload in
  let channel_id = "100002" and message_id = "100003" and author_id = "100004" in
  let audio = "ID3\x03\x00\x00\x00\x00\x00\x00audio" in
  let video = "\x00\x00\x00\x18ftypM4V \x00\x00\x00\x00M4V isom" ^ String.make 16 '\x00' in
  let raw =
    [ "801", "clip.mp4", Some "video/mp4", video
    ; "802", "cost.csv", Some "text/plain; charset=UTF-8", "unit,cost\na,3\nb,0"
    ; "803", "memo.mp3", Some "audio/mpeg", audio
    ; "804", "wrong.jpg", Some "image/jpeg", audio
    ; "805", "copy.mp3", None, audio ]
  in
  let url id name = "https://cdn.discordapp.com/attachments/" ^ channel_id ^ "/" ^ id ^ "/" ^ name in
  let attachment (id, name, media_type, bytes) =
    `Assoc ([ "id", `String id; "filename", `String name; "size", `Int (String.length bytes)
            ; "url", `String (url id name) ]
            @ (match media_type with None -> [] | Some mime -> [ "content_type", `String mime ]))
  in
  let original ~extra () = Ok (`Assoc
    (extra @ [ "id", `String message_id; "channel_id", `String channel_id
    ; "author", `Assoc [ "id", `String author_id ]
    ; "attachments", `List (List.map attachment raw) ])) in
  let read ?(extra = []) ?(bound = fun () -> true) ?(after_download = fun () -> ()) requested =
    Media.For_testing.resolve ~base_path ~max_bytes:1024 ~is_bound:bound ~fetch_original:(original ~extra)
      ~fetch_bytes:(fun ~max_bytes request ->
          let _, _, _, bytes =
            List.find (fun (id, name, _, _) -> String.equal request (url id name)) raw
          in
          check int "receive cap equals the recorded length" (String.length bytes) max_bytes;
          after_download ();
          Ok bytes)
      ~channel_id ~message_id ~author_id ~requested
  in
  let requested = List.map (fun (id, _, _, _) -> id) raw in
  let loaded = read requested in
  let files = List.map (fun (f : Keeper_chat_store.attachment) ->
      check string "no inline bytes in the ledger" (Attachment_store.url_of_id f.id) f.data;
      f.name, Attachment_store.media_kind_to_string f.att_type) loaded.files in
  check (list (pair string string)) "original order and validated kinds"
    [ "clip.mp4", "video"; "cost.csv", "document"; "memo.mp3", "audio" ] files;
  check bool "mismatch refused and duplicate bytes counted once" true
    (discord_file_failures loaded = [ "804", Media.Invalid_attachment; "805", Media.Duplicate_file "803" ]);
  check (list string) "each failure names its own visible upload, including a duplicate"
    [ "[Discord file 804 (wrong.jpg) unavailable: the file did not match its attachment metadata]"
    ; "[Discord file 805 (copy.mp3) unavailable: the same bytes as 803]" ]
    (List.map Media.warning loaded.failures);
  let downloads = ref 0 in
  let extra =
    [ "flags", `Int Discord_message_body.components_v2
    ; "components", Yojson.Safe.from_string {|[
        {"type":13,"file":{"attachment_id":"802"}},
        {"type":13,"spoiler":true,"file":{"attachment_id":"803"}}
      ]|} ]
  in
  let edited = read ~extra ~after_download:(fun () -> incr downloads)
      [ "801"; "802"; "803" ] in
  check int "edited visibility is checked before downloading" 1 !downloads;
  check (list string) "only the currently exposed file is retained" ["cost.csv"]
    (List.map (fun (file : Keeper_chat_store.attachment) -> file.name) edited.files);
  check bool "both newly hidden attachments are unavailable" true
    (discord_file_failures edited = ["801", Media.Attachment_missing; "803", Media.Attachment_missing]);
  check (list (option string)) "edited and hidden files leave no stale name" [None; None]
    (List.map (fun ((file : Media.file), _) -> file.name) edited.failures);
  let active = ref true in
  let held = read ~bound:(fun () -> !active) ~after_download:(fun () -> active := false)
      [ "803" ] in
  check bool "the binding must remain live" true
    (held.files = [] && discord_file_failures held = ["803", Media.Binding_changed]);
  check (list string) "a revoked binding does not disclose the old file name"
    ["[Discord file 803 unavailable: Discord channel binding changed]"]
    (List.map Media.warning held.failures);
  let max_id = "18446744073709551615" in
  let ids = Payload.discord_files
      ["803"; "bad"; max_id; "18446744073709551616"; "801"; "803"; "0"; "01"] in
  let file attachment_id = Payload.Discord_file { attachment_id } in
  check bool "IDs are validated and deduplicated in upload order" true
    (ids = [file "803"; file max_id; file "801"])
;;

let test_discord_component_media_read () =
  with_temp_dir @@ fun base_path ->
  let module Media = Server_discord_inbound_media in
  let module Payload = Keeper_chat_operation_payload in
  let channel_id = "100002" and message_id = "100003" and author_id = "100004" in
  let url id name = "https://cdn.discordapp.com/attachments/" ^ channel_id ^ "/"
                    ^ id ^ "/" ^ name ^ "?hm=refreshed" in
  let png = Base64.decode_exn
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII=" in
  let text = "region,total\nseoul,42" in
  let media id name mime = `Assoc [
    "attachment_id", `String id; "url", `String (url id name); "content_type", `String mime ] in
  let gallery ?(hidden = false) () =
    `Assoc [ "type", `Int 12; "items", `List [ `Assoc [ "spoiler", `Bool hidden;
             "media", media "801" "plot.png" "image/png"; "description", `String "orders" ] ] ]
  in
  let file size =
    `Assoc [ "type", `Int 13; "name", `String "table.csv"; "size", `Int size;
             "file", media "802" "table.csv" "text/plain" ] in
  let original components =
    `Assoc [ "channel_id", `String channel_id; "id", `String message_id;
             "author", `Assoc [ "id", `String author_id ]; "attachments", `List [];
             "flags", `Int Discord_components.components_v2; "components", `List components ] in
  let calls = ref [] in
  let read ?(limit = 1024) components ids =
    calls := [];
    Media.For_testing.resolve ~base_path ~max_bytes:limit ~is_bound:(fun () -> true)
      ~fetch_original:(fun () -> Ok (original components))
      ~fetch_bytes:(fun ~max_bytes observed ->
        calls := (observed, max_bytes) :: !calls;
        if observed = url "801" "plot.png" then Ok png
        else if observed = url "802" "table.csv" then Ok text
        else fail "unexpected attachment")
      ~channel_id ~message_id ~author_id
      ~requested:ids
  in
  let items = [gallery (); gallery (); file (String.length text)] in
  let read_both = read items ["801"; "802"] in
  check (list string) "file and gallery survive the re-read" ["plot.png";"table.csv"]
    (List.map (fun (x : Keeper_chat_store.attachment) -> x.name) read_both.files);
  check (list (pair string int)) "unknown size is bounded, File uses the reported length"
    [url "801" "plot.png",1024; url "802" "table.csv",String.length text] (List.rev !calls);
  let plot size = `Assoc [ "type", `Int 13; "name", `String "plot.png"; "size", `Int size;
    "file", `Assoc [ "attachment_id", `String "801"; "url", `String (url "801" "plot.png") ] ] in
  let size = String.length png in
  List.iter (fun components ->
    let shared = read components ["801"] in
    check (list string) "one visible file" ["plot.png"]
      (List.map (fun (x : Keeper_chat_store.attachment) -> x.name) shared.files);
    check (list (pair string int)) "one download at the exact declared size"
      [url "801" "plot.png", size] !calls)
    [[gallery (); plot size]; [plot size; gallery ()]];
  List.iter (fun invalid ->
    let rejected = read [gallery (); plot size; invalid; gallery ()] ["801"] in
    check bool "invalid or conflicting size prevents a download" true
      (rejected.files = [] && !calls = []))
    [plot (-1); plot (size + 1)];
  let hidden = read [gallery ~hidden:true (); file (String.length text)] ["801"] in
  check bool "edits cannot substitute a different visible file" true
    (!calls = [] && discord_file_failures hidden = ["801", Media.Attachment_missing]);
  let over = read ~limit:(String.length png - 1) items ["801"] in
  check bool "a transport violating the size cap cannot persist an unknown length file" true
    (over.files = [] && discord_file_failures over = ["801", Media.Byte_budget_exceeded]);
  check (list string) "component failures use the public filename and omit the refreshed signature"
    ["[Discord file 801 (plot.png) unavailable: the file exceeds the turn's attachment byte budget]"]
    (List.map Media.warning over.failures);
  let changed = read [file (String.length text + 1)] ["802"] in
  check bool "wrong declared size is rejected" true
    (changed.files = [] && discord_file_failures changed = ["802", Media.Invalid_attachment]);
  let malformed = read [file (-1)] ["802"] in
  check bool "malformed size does not permit an unknown length" true
    (malformed.files = [] && !calls = [])
;;

let test_discord_image_admission_and_read () =
  with_temp_dir @@ fun base_path ->
  let module Media = Server_discord_inbound_media in
  let module Payload = Keeper_chat_operation_payload in
  let channel_id = "100002" and message_id = "100003" and author_id = "100004" in
  let good_id = "100005" and bad_id = "100006" in
  let route =
    match Keeper_continuation_channel.discord ~guild_id:None ~channel_id
            ~parent_channel_id:None ~thread_id:None ~reply_to_message_id:message_id
            ~user_id:author_id () with
    | Ok route -> route
    | Error detail -> fail detail
  in
  let source original =
    match Payload.source_to_json ~submitted_by:"discord-author" ~thread_id:"keeper:luna"
            ~continuation_channel:route
            ~surface:(Surface_ref.Discord { guild_id = None; channel_id; channel_name = None;
                       parent_channel_id = None; thread_id = None })
            ~channel:"discord" ~channel_user_id:author_id ~channel_user_name:"nickname"
            ~channel_workspace_id:"" ~conversation_id:None ~external_message_id:(Some original)
            ~workspace_id:None ~extra_mentions:[] ~sender_keeper:None
            ~user_row_origin:Keeper_chat_store.Needs_append with
    | Ok source -> source
    | Error detail -> fail detail
  in
  let ref_ = Payload.Discord_file { attachment_id = good_id } in
  let encode original = Payload.with_connector_attachments ~source:(source original) [ ref_ ] in
  let encoded = match encode message_id with Ok value -> value | Error err -> fail err in
  (match Payload.source_of_json encoded with
   | Ok observed ->
     check bool "durable codec retains the exact attachment ID" true
       (observed.connector_attachments = [ ref_ ])
   | Error detail -> fail detail);
  let legacy_discord_image =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if String.equal key "connector_attachments" then
                ( key
                , `List
                    [ `Assoc
                        [ "kind", `String "discord_image"
                        ; "attachment_id", `String good_id
                        ]
                    ] )
              else key, value)
           fields)
    | _ -> fail "encoded source is not an object"
  in
  check bool "legacy discord_image attachment kind is rejected" true
    (Result.is_error (Payload.source_of_json legacy_discord_image));
  check bool "a different original cannot gain the attachment" true
    (Result.is_error (encode "100008"));
  let png = Base64.decode_exn
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII=" in
  let url = "https://cdn.discordapp.com/attachments/100002/100005/test.png?ex=1&is=1&hm=current" in
  let attachment ?(name = "test.png") id url =
    `Assoc [ "id", `String id; "filename", `String name;
             "size", `Int (String.length png); "url", `String url;
             "content_type", `String "image/png" ]
  in
  let original id =
    `Assoc [ "id", `String id; "channel_id", `String channel_id;
             "author", `Assoc [ "id", `String author_id ];
             "attachments", `List [ attachment good_id url;
               attachment bad_id "https://example.invalid/test.png" ] ]
  in
  let fetched = ref [] in
  let resolve ~bound ~id ~max_bytes =
    Media.For_testing.resolve ~base_path ~max_bytes ~is_bound:bound
      ~fetch_original:(fun () -> fetched := "original" :: !fetched; Ok (original id))
      ~fetch_bytes:(fun ~max_bytes observed_url ->
        check int "HTTP receive cap is the observed size" (String.length png) max_bytes;
        fetched := observed_url :: !fetched;
        Ok png)
      ~channel_id ~message_id ~author_id ~requested:[good_id; bad_id]
  in
  let before = resolve ~bound:(fun () -> false) ~id:message_id ~max_bytes:1024 in
  check int "binding refusal prevents both network calls" 0 (List.length !fetched);
  check bool "binding refusal covers all attachments" true
    (discord_file_failures before = [good_id, Media.Binding_changed; bad_id, Media.Binding_changed]);
  let mismatch = resolve ~bound:(fun () -> true) ~id:"100008" ~max_bytes:1024 in
  check int "wrong original prevents CDN access" 1 (List.length !fetched);
  check bool "wrong original yields no images" true (mismatch.files = []);
  let exhausted = resolve ~bound:(fun () -> true) ~id:message_id ~max_bytes:1 in
  check bool "byte limit is evaluated before download" true
    (List.assoc_opt good_id (discord_file_failures exhausted) = Some Media.Byte_budget_exceeded);
  let leak = "https://cdn.discordapp.com/private/data.csv?hm=do-not-copy" in
  let as_name = attachment ~name:leak good_id url in
  let from_url = Media.For_testing.resolve ~base_path ~max_bytes:1 ~is_bound:(fun () -> true)
      ~fetch_original:(fun () -> Ok (`Assoc [
        "channel_id", `String channel_id; "id", `String message_id;
        "author", `Assoc ["id", `String author_id]; "attachments", `List [as_name]]))
      ~fetch_bytes:(fun ~max_bytes:_ _ -> fail "oversized upload fetched")
      ~channel_id ~message_id ~author_id ~requested:[good_id] in
  check (list (option string)) "a URL posing as a filename leaves no signed basename" [None]
    (List.map (fun ((file : Media.file), _) -> file.name) from_url.failures);
  check string "sidecar parse errors do not quote the private file in operator logs"
    "corrupt metadata for att_example"
    (Keeper_chat_attachment.read_diagnostic
       (Attachment_store.Corrupt_metadata { id = "att_example"; detail = leak }));
  let loaded = resolve ~bound:(fun () -> true) ~id:message_id ~max_bytes:1024 in
  check string "only the fresh authorized CDN URL is fetched" url (List.hd !fetched);
  (match loaded.files with
   | [ image ] ->
     check string "durable reference" (Attachment_store.url_of_id image.id) image.data;
     check bool "verified image bytes" true
       (Attachment_store.get_bytes (Attachment_store.create ~base_path) ~id:image.id = Ok (Some png));
     check string "image media type" "image/png" image.mime_type
   | _ -> fail "expected one materialized image");
  check bool "an unapproved origin cannot produce image bytes" true
    (discord_file_failures loaded = [bad_id, Media.Invalid_attachment]);
  check (list (option string)) "the rejected download origin supplies no filename" [None]
    (List.map (fun ((file : Media.file), _) -> file.name) loaded.failures)
;;

let () =
  run "server_discord_trigger_policy"
    [ ( "toml_loader"
      , [ test_case "missing file => unset" `Quick test_toml_missing_file_is_unset
        ; test_case "missing key => unset" `Quick test_toml_missing_key_is_unset
        ; test_case "blank value => unset" `Quick test_toml_empty_value_is_unset
        ; test_case "valid value loads" `Quick test_toml_valid_value_loads
        ; test_case "malformed TOML => load error" `Quick
            test_toml_malformed_is_load_error
        ; test_case "wrong type => load error" `Quick
            test_toml_wrong_type_is_load_error
        ; test_case "invalid policy => load error" `Quick
            test_toml_invalid_policy_is_load_error
        ] )
    ; ( "resolved_precedence"
      , [ test_case "the configured value resolves" `Quick
            test_configured_value_resolves
        ; test_case "invalid value => load error (no silent default)" `Quick
            test_invalid_value_is_load_error
        ; test_case "all unset => default" `Quick test_all_unset_is_default
        ] )
    ; ( "ingress handoff"
      , [ test_case "durable accept precedes Discord delivery" `Quick
            test_durable_accept_precedes_delivery_handoff
        ; test_case "own bot mention reads as the bound Keeper" `Quick
            test_own_bot_mention_reads_as_the_bound_keeper
        ; test_case "ambient own bot mention reads as the bound Keeper" `Quick
            test_ambient_own_bot_mention_reads_as_the_bound_keeper
        ; test_case "rich text has no mention authority" `Quick test_rich_mentions_stay_display_only
        ; test_case "direct, wake and passive reserve text and files" `Quick test_rich_ingress_limit
        ; test_case "wake retries finish the first admission exactly once" `Quick
            test_wake_retries_the_original_admission
        ; test_case "deferred admissions survive a cold replay" `Quick test_deferred_message_restart
        ; test_case "model routing replays original files and fork eligibility" `Quick
            test_triggered_retries_with_model_routing
        ; test_case "ambiguous legacy model choices stay in history" `Quick
            test_previously_ambiguous_question_stays_history
        ; test_case "wake and passive recover an image from an empty retry" `Quick
            test_empty_ambient_retry_recovers_the_admitted_file
        ; test_case "an unstored passive receipt requires its original sender and parent" `Quick
            test_unstored_passive_requires_original_sender_and_parent
        ; test_case "a passive message waits for readable attention" `Quick
            test_passive_waits_for_a_readable_log
        ; test_case "a held passive message cannot become a turn, menu or wake" `Quick
            test_passive_retry_cannot_change_producer
        ; test_case "a queued wake cannot claim a retired passive message" `Quick
            test_queued_wake_cannot_outlive_the_passive_claim
        ; test_case "a queued wake stays in the original Keeper lifetime" `Quick
            test_queued_wake_requires_the_original_keeper
        ; test_case "trigger and receipt recheck the original Keeper" `Quick
            test_trigger_requires_the_original_keeper
        ; test_case "a repaired question predates a held passive retry" `Quick
            test_prior_question_survives_a_waiting_passive_retry
        ; test_case "a passive retry waits for readable owner evidence" `Quick
            test_passive_waits_for_owner_evidence
        ; test_case "a replacement retires held passive attention" `Quick
            test_replacement_retires_held_passive_attention
        ; test_case "a durable passive receipt stays with its Keeper" `Quick
            test_passive_receipts_stay_with_the_original_keeper
        ; test_case "a repaired tail restores only the original author and body" `Quick
            test_passive_waits_for_the_original_tail
        ; test_case "a deferred passive admission respects revocation and purge" `Quick
            test_deferred_passive_obeys_revocation_and_purge
        ; test_case "unknown attention cannot dispatch" `Quick test_uncertain_attention_cannot_dispatch
        ; test_case "an unconfirmed question gives only the person a notice" `Quick
            test_unconfirmed_question_notice
        ; test_case "the row's stance decides an unmentioned message" `Quick
            test_row_stance_decides_an_unmentioned_message
        ; test_case "Discord menu controls never wake a Keeper" `Quick
            test_model_control_admission
        ; test_case "an interrupted lookup warns once and never submits the selection" `Quick
            test_interrupted_model_control_lookup
        ; test_case "a passive row records the message and queues nothing" `Quick
            test_passive_row_records_and_queues_nothing
        ; test_case "a turn quotes a passive row while the lane is held" `Quick
            test_a_turn_quotes_a_passive_row_while_the_lane_is_held
        ; test_case "maintenance recovers a passive receipt for a paused Keeper" `Quick
            test_maintenance_recovers_an_offline_keeper_receipt
        ; test_case "a trigger retries a failed passive append" `Quick
            test_a_trigger_retries_a_failed_passive_append
        ; test_case "a reaction is recorded and wakes nobody" `Quick
            test_a_reaction_is_recorded_and_wakes_nobody
        ; test_case "a redelivered reaction is one row" `Quick
            test_a_redelivered_reaction_is_one_row
        ; test_case "Discord thread and guild nickname survive ingress" `Quick
            test_thread_and_guild_nickname_survive_ingress
        ] )
    ; ( "image intake"
      , [ test_case "visible component uploads reach admission and timeline" `Quick
            test_gateway_admits_component_uploads
        ; test_case "Discord documents, audio, video and replay scope" `Quick
            test_discord_documents_sound_video_and_replay_scope
        ; test_case "Discord V2 file and gallery with no attachment rows" `Quick
            test_discord_component_media_read
        ; test_case "exact Discord attachment and bounded authorized read" `Quick
            test_discord_image_admission_and_read
        ; test_case "gateway submits exact image IDs with the original" `Quick
            test_gateway_admits_image_ids_with_the_origin ] )
    ; ( "delivery receipt"
      , [ test_case "a taken message is marked, not answered with a receipt" `Quick
            test_a_taken_message_is_marked_not_answered_with_a_receipt
        ; test_case "a reply that is the answer is posted" `Quick
            test_a_reply_that_is_the_answer_is_posted
        ; test_case "the receipt mark is the eyes emoji" `Quick
            test_the_receipt_mark_is_the_eyes_emoji
        ; test_case "gateway replacement withdraws queued reactions and posts" `Quick
            test_gateway_restart_with_pending_receipts
        ] )
    ; ( "directory projection"
      , [ test_case "named channels" `Quick
            test_channel_directory_reads_named_channel
        ; test_case "recent participant names" `Quick
            test_message_people_directory_prefers_global_names
        ; test_case "guild roles" `Quick test_guild_roles_come_with_the_guild
        ; test_case "full channel and member pages" `Quick
            test_full_directory_pages_keep_channels_and_global_people
        ] )
    ; ( "params_plane"
      , [ test_case "start without token publishes configuration and keeps overrides" `Quick
            test_start_without_token_publishes_configured_policy
        ; test_case "a stored invalid ID leaves channel rules, DMs and overrides active" `Quick
            test_start_preserves_stored_user_restrictions
        ; test_case "configured answers without an override" `Quick
            test_configured_answers_without_override
        ; test_case "override wins over configured" `Quick
            test_override_wins_over_configured
        ; test_case "clear returns to configured" `Quick
            test_clear_returns_to_configured
        ; test_case "user_only round trips" `Quick
            test_user_only_round_trips_through_the_param
        ; test_case "stored invalid user restriction survives restart without matching" `Quick
            test_stored_user_restriction_survives_restart
        ; test_case "status follows set, clear and post-commit audit failure" `Quick
            test_status_follows_param_set_clear_and_failed_audit
        ] )
    ]
