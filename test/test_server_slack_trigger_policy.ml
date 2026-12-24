(* masc#29078 — the Slack gateway's trigger-policy resolution must
   delegate to the single canonical grammar in [Slack_gateway_state] and apply
   the same precedence and failure posture as the Discord sibling
   ([test_server_discord_trigger_policy]).

   These assertions pin the contract on both configured planes: env wins over
   TOML, a blank/unset env falls through to TOML, a missing file/key yields the
   default, and an unparseable value on *either* plane is a typed load error.
   Neither plane may quietly resolve to a policy the operator did not write —
   the default is [Mention_or_thread], which is wider than [Mention_only], so a
   silent fallback would broaden the trigger surface on a typo. *)

open Alcotest
open Masc
module G = Server_slack_in_process_gateway
module State = Channel_gate_slack_state

external unsetenv : string -> unit = "masc_test_unsetenv"

let ps p = Slack_gateway_state.trigger_policy_to_string p

(* A call that does not test viewing contexts gets a cache of its own, so no
   test sees another's. *)
let fresh_context_cache () = Slack_context_cache.create ~max_entries:16 ()
let default_str = ps (G.default_trigger_policy ())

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

let with_temp_base f =
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc-slack-trigger-policy-status-%d-%d"
         (Unix.getpid ())
         (Random.bits ()))
  in
  Masc_test_deps.with_workspace base_path f
;;

let with_temp_toml content f =
  let path = Filename.temp_file "masc-slack-trigger-policy-" ".toml" in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () ->
       let out = open_out_bin path in
       Fun.protect
         ~finally:(fun () -> close_out_noerr out)
         (fun () -> output_string out content);
       f path)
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
      (Printf.sprintf
         "masc-slack-trigger-policy-root-%d-%d"
         (Unix.getpid ())
         (Random.bits ()))
  in
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)
;;

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)
;;

let load_error_to_string error = G.trigger_policy_load_error_to_string error

let test_with_env_restores_unset () =
  let key = "MASC_TEST_WITH_ENV_RESTORE_PROBE" in
  unsetenv key;
  with_env key "all" (fun () ->
    check (option string) "set inside scope" (Some "all") (Sys.getenv_opt key));
  check (option string) "restored unset" None (Sys.getenv_opt key)
;;

(* -- resolved_trigger_policy: runtime.toml > default -- *)

(* [base_path]'s runtime.toml, in the config root of that workspace. *)
let write_policy base_path raw =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path (Printf.sprintf "[slack]\ntrigger_policy = %S\n" raw)
;;

let test_valid_values_parse_through () =
  (* Each valid form resolves to exactly what the strict grammar yields, so the
     config boundary delegates rather than re-implementing the grammar. *)
  List.iter
    (fun raw ->
      let expected =
        match Slack_gateway_state.parse_trigger_policy raw with
        | Ok p -> ps p
        | Error msg -> failf "strict grammar rejected %S: %s" raw msg
      in
      with_temp_dir @@ fun dir ->
      write_policy dir raw;
      Masc_test_deps.with_workspace dir @@ fun () ->
      match G.resolved_trigger_policy () with
      | Ok p ->
        check string (Printf.sprintf "%S resolves through" raw) expected (ps p)
      | Error e ->
        failf "expected %S to resolve, got error: %s" raw
          (load_error_to_string e))
    [ "mention_only"; "mention_or_thread"; "all" ]
;;

let test_invalid_value_is_load_error () =
  (* A typo must not resolve. Before masc#29078 this logged a WARN and returned
     Mention_or_thread, quietly widening the trigger surface. *)
  with_temp_dir @@ fun dir ->
  write_policy dir "mention_ony";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match G.resolved_trigger_policy () with
  | Error (G.Trigger_policy_invalid _) -> ()
  | Error e -> failf "expected policy_invalid, got: %s" (load_error_to_string e)
  | Ok p -> failf "invalid value must not resolve, got %s" (ps p)
;;

let test_policy_that_names_a_person_is_load_error () =
  (* One Slack id cannot be the owner of every Keeper's app. A file that still
     names one stops the gateway: falling back would answer more people than
     the operator wrote down. *)
  with_temp_dir @@ fun dir ->
  write_policy dir "user_only:U123";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match G.resolved_trigger_policy () with
  | Error (G.Trigger_policy_invalid _) -> ()
  | Error e -> failf "expected policy_invalid, got: %s" (load_error_to_string e)
  | Ok p -> failf "a policy that names a person must not resolve, got %s" (ps p)
;;

let test_blank_value_is_unset () =
  with_temp_dir @@ fun dir ->
  write_policy dir "   ";
  Masc_test_deps.with_workspace dir @@ fun () ->
  match G.resolved_trigger_policy () with
  | Ok p -> check string "blank value is unset" default_str (ps p)
  | Error e -> failf "expected default, got error: %s" (load_error_to_string e)
;;

let test_all_unset_is_default () =
  with_temp_dir @@ fun dir ->
  Masc_test_deps.with_workspace dir @@ fun () ->
  match G.resolved_trigger_policy () with
  | Ok p -> check string "default when nothing configured" default_str (ps p)
  | Error e -> failf "expected default, got error: %s" (load_error_to_string e)
;;

(* -- load_trigger_policy_from_toml: the TOML plane in isolation -- *)

let test_missing_runtime_toml_is_typed_missing () =
  let path = Filename.temp_file "masc-slack-trigger-policy-missing-" ".toml" in
  Sys.remove path;
  match G.load_trigger_policy_from_toml ~path with
  | Ok G.Runtime_toml_missing -> ()
  | Ok G.Trigger_policy_missing ->
    fail "expected missing runtime.toml, got missing key"
  | Ok (G.Trigger_policy_loaded policy) ->
    failf "expected missing runtime.toml, got policy %s" (ps policy)
  | Error error ->
    failf "expected typed missing, got %s" (load_error_to_string error)
;;

let test_dangling_runtime_toml_symlink_is_unreadable () =
  let link_path = Filename.temp_file "masc-slack-trigger-policy-link-" ".toml" in
  Sys.remove link_path;
  let missing_target = link_path ^ ".missing" in
  Unix.symlink missing_target link_path;
  Fun.protect
    ~finally:(fun () -> try Sys.remove link_path with Sys_error _ -> ())
    (fun () ->
       match G.load_trigger_policy_from_toml ~path:link_path with
       | Error (G.Runtime_toml_unreadable _) -> ()
       | Error error ->
         failf "expected unreadable dangling symlink, got %s" (load_error_to_string error)
       | Ok _ -> fail "dangling runtime.toml symlink must not enable fallback")
;;

let test_missing_key_is_deliberate_no_config () =
  with_temp_toml "[server]\nport = 8935\n" (fun path ->
    match G.load_trigger_policy_from_toml ~path with
    | Ok G.Trigger_policy_missing -> ()
    | Ok G.Runtime_toml_missing -> fail "runtime.toml should exist"
    | Ok (G.Trigger_policy_loaded policy) ->
      failf "expected missing Slack key, got policy %s" (ps policy)
    | Error error ->
      failf "expected missing Slack key, got %s" (load_error_to_string error))
;;

let test_malformed_runtime_toml_is_error () =
  with_temp_toml "[slack\ntrigger_policy = \"all\"\n" (fun path ->
    match G.load_trigger_policy_from_toml ~path with
    | Error (G.Runtime_toml_invalid _) -> ()
    | Error error ->
      failf "expected invalid TOML, got %s" (load_error_to_string error)
    | Ok _ -> fail "malformed runtime.toml must fail closed")
;;

let test_valid_runtime_toml_loads_policy () =
  with_temp_toml "[slack]\ntrigger_policy = \"all\"\n" (fun path ->
    match G.load_trigger_policy_from_toml ~path with
    | Ok (G.Trigger_policy_loaded policy) ->
      check string "policy" "all" (ps policy)
    | Ok G.Runtime_toml_missing -> fail "runtime.toml should exist"
    | Ok G.Trigger_policy_missing -> fail "trigger policy should be present"
    | Error error ->
      failf "expected valid policy, got %s" (load_error_to_string error))
;;

let test_wrong_type_runtime_toml_is_error () =
  with_temp_toml "[slack]\ntrigger_policy = 42\n" (fun path ->
    match G.load_trigger_policy_from_toml ~path with
    | Error (G.Trigger_policy_invalid _) -> ()
    | Error error ->
      failf "expected invalid policy type, got %s" (load_error_to_string error)
    | Ok _ -> fail "wrong trigger-policy type must fail closed")
;;

let test_wrong_type_slack_parent_is_error () =
  with_temp_toml "slack = \"not-a-table\"\n" (fun path ->
    match G.load_trigger_policy_from_toml ~path with
    | Error (G.Trigger_policy_invalid _) -> ()
    | Error error ->
      failf "expected invalid Slack table, got %s" (load_error_to_string error)
    | Ok _ -> fail "wrong Slack parent type must fail closed")
;;

let test_invalid_runtime_toml_policy_is_error () =
  with_temp_toml "[slack]\ntrigger_policy = \"mention_ony\"\n" (fun path ->
    match G.load_trigger_policy_from_toml ~path with
    | Error (G.Trigger_policy_invalid _) -> ()
    | Error error ->
      failf "expected invalid policy value, got %s" (load_error_to_string error)
    | Ok _ -> fail "invalid trigger-policy value must fail closed")
;;

let test_startup_error_is_operator_visible () =
  with_temp_base (fun () ->
    State.record_startup_error "invalid Slack trigger policy";
    Fun.protect
      ~finally:State.clear_startup_error
      (fun () ->
         let status = State.status_json () in
         check bool "not available" false
           Yojson.Safe.Util.(status |> member "available" |> to_bool);
         check bool "not connected" false
           Yojson.Safe.Util.(status |> member "connected" |> to_bool);
         check string "status uses connector vocabulary" "offline"
           Yojson.Safe.Util.(status |> member "status" |> to_string);
         check string "error" "invalid Slack trigger policy"
           Yojson.Safe.Util.(status |> member "error" |> to_string)))
;;

let slack_message ?(user_id = "U123") ?sender_team_id ?(user_name = Some "operator") ?(conversation = None) ?(files = [])
    ?(text = "wake the keeper") ?(blocks = Slack_block_text.none) ?(channel_id = "C123") ?thread_ts
    ?(mentions_bot = true) ?(mentioned_user_ids = []) ?bot_id ~ts () =
  Slack_gateway_state.Message_create
    { channel_id
    ; thread_ts
    ; user_id
    ; user_name
    ; text
    ; blocks
    ; ts
    ; parent_user_id = None
    ; mentioned_user_ids
    ; mentions_bot
    ; bot_id
    ; files; conversation; team_id = None; sender_team_id; context_entities = []
    }
;;

(* Slack omits [user_name] when the workspace directory is unavailable. The
   gateway used to put [user_id] in its place and wrap it back into [Some], so
   the durable row said the author is called [U123] and the chat pane drew an
   id where a name goes.

   Driven through [submit_event] rather than the recorder underneath it: the
   collapse was in the handler, and a test that called past it stayed green
   with the collapse restored. *)
(* The directory holds names in memory for an hour and loses them on restart,
   so the same person arrives named and then not -- one channel had twelve of
   each from one human. A name seen once is written down and spoken for the
   messages that arrive without one.

   Two submissions through the real path: the first carries a name, the second
   carries none. *)
let expect_ingress = function
  | Ok Slack_gateway_state.Durable_accepted -> ()
  | Ok (Slack_gateway_state.Intentionally_ignored _) -> fail "expected durable source acceptance"
  | Error (Slack_gateway_state.Retryable_refusal detail) -> fail detail

let queued_receipt ~channel ~keeper_name ~idempotency_key =
  Gate_protocol.Reply { content="queued"; structured=None; stats=None;
    message_request=Some {Gate_protocol.request_id=idempotency_key; destination_type="keeper";
      destination_id=keeper_name; channel; actor_id=Some "U123"; status=Gate_protocol.Queued;
      modalities=["text"]; transport=Some channel; metadata=[]} }

(* luna's own Slack app: every event it receives is luna's. *)
let luna_app : G.gateway_app = { G.keeper_name = "luna"; team_id = "T123"; bot_token = "xoxb-test" }

(* The names of the conversations these tests write in. The gateway asks
   Slack for a channel's name only when none is written down, so with these
   written down no test reaches Slack. Each name differs from its id, so a
   label read back shows the name and not the address. *)
let test_channel_names =
  [ ("C123", "general"); ("C111", "ops"); ("C222", "design"); ("C333", "random")
  ; ("C999", "lobby"); ("D777", "dm-operator"); ("D888", "dm-guest") ]

let remember_test_channels ~base_dir =
  Keeper_connector_names.remember_many ~base_dir ~connector:State.channel
    ~scope:Keeper_connector_names.Channel test_channel_names

let test_a_name_seen_once_is_remembered () =
  with_temp_base (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      remember_test_channels ~base_dir:(Env_config_core.base_path ());
      let ingress =
        Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) ()
      in
      let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
          ~channel_workspace_id:_ ~keeper_name ~idempotency_key
          ~metadata:_ ~content:_ =
        queued_receipt ~channel ~keeper_name ~idempotency_key
      in
      let submit ~user_name ~ts =
        G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ())
          ingress ~dispatch_for_delivery:(fun _ -> dispatch)
          ~clock:(Eio.Stdenv.clock env)
          ~base_dir:(Env_config_core.base_path ())
          (slack_message ~user_name ~ts ()) |> expect_ingress
      in
      submit ~user_name:(Some "Vincent") ~ts:"1710000000.000001";
      submit ~user_name:None ~ts:"1710000000.000002";
      let names =
        Keeper_external_attention.load_events
          ~base_path:(Env_config_core.base_path ())
          ~keeper_name:"luna"
        |> List.filter_map (function
             | Keeper_external_attention.Recorded item -> Some item)
        |> List.map (fun item ->
             item.Keeper_external_attention.actor
               .Keeper_external_attention.display_name)
      in
      check int "both messages were recorded" 2 (List.length names);
      check (list (option string))
        "the message with no name speaks the one seen before"
        [ Some "Vincent"; Some "Vincent" ]
        names)
;;

let test_a_missing_author_name_is_not_replaced_by_the_id () =
  with_temp_base (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      remember_test_channels ~base_dir:(Env_config_core.base_path ());
      let ingress =
        Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) ()
      in
      let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
          ~channel_workspace_id:_ ~keeper_name ~idempotency_key
          ~metadata:_ ~content:_ =
        queued_receipt ~channel ~keeper_name ~idempotency_key
      in
      G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
        ~team_id:"T123"
        ~deliver:(fun () -> ())
        ingress
        ~dispatch_for_delivery:(fun _ -> dispatch)
        ~clock:(Eio.Stdenv.clock env)
        ~base_dir:(Env_config_core.base_path ())
        (slack_message ~user_name:None ~ts:"1710000000.999999" ()) |> expect_ingress;
      match
        Keeper_external_attention.load_events
          ~base_path:(Env_config_core.base_path ())
          ~keeper_name:"luna"
        |> List.filter_map (function
             | Keeper_external_attention.Recorded item -> Some item)
      with
      | [] -> fail "no attention recorded for the app's message"
      | item :: _ ->
        check (option string) "the id is not offered as a name" None
          item.Keeper_external_attention.actor
            .Keeper_external_attention.display_name;
        (* The id itself is still carried: an author nobody named is still a
           particular author. *)
        check (option string) "and the author is still identified" (Some "U123")
          item.Keeper_external_attention.actor
            .Keeper_external_attention.actor_id)
;;

let test_an_app_message_queues_exact_slack_ts () =
  try
    with_temp_base (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      remember_test_channels ~base_dir:(Env_config_core.base_path ());
      let observed, resolve_observed = Eio.Promise.create () in
      let ingress =
        Connector_ingress_lane.create ~sw
          ~on_failure:(fun failure ->
            Eio.Promise.resolve resolve_observed failure)
          ()
      in
      let accepted_before_delivery = ref false in
      let observed_delivery = ref None in
      let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
          ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata:_
          ~content:_ =
        accepted_before_delivery := true;
        queued_receipt ~channel ~keeper_name ~idempotency_key
      in
      let dispatch_for_delivery delivery =
        observed_delivery := Some delivery;
        dispatch
      in
      G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
        ~team_id:"T123" ~bot_user_id:"B123"
        ~deliver:(fun () ->
          if not !accepted_before_delivery then
            failwith "delivery ran before durable accept";
          failwith "observe Slack ingress identity")
        ingress ~dispatch_for_delivery
        ~clock:(Eio.Stdenv.clock env)
        ~base_dir:(Env_config_core.base_path ())
        (slack_message ~conversation:(Some Slack_gateway_state.Public_channel)
           ~ts:"1710000000.123456" ())
      |> expect_ingress;
      check bool "accept completed before handoff" true !accepted_before_delivery;
      (match !observed_delivery with
       | Some
           { continuation_channel =
               Keeper_continuation_channel.Slack
                 { channel_id; user_id; team_id; thread_ts }
           ; surface =
               Surface_ref.Slack
                 { team_id = surface_team_id
                 ; channel_id = surface_channel_id
                 ; thread_ts = surface_thread_ts
                 }
           ; conversation_id
           ; external_message_id
           ; workspace_id
           ; fork_candidate
           } ->
         check string "Slack delivery channel" "C123" channel_id;
         check string "Slack delivery actor" "U123" user_id;
         check (option string) "Slack delivery team" (Some "T123") team_id;
         check (option string) "Slack delivery workspace identity"
           (Some "T123") workspace_id;
         check (option string) "Slack reply thread"
           (Some "1710000000.123456") thread_ts;
         check string "Slack surface channel" "C123" surface_channel_id;
         check (option string) "Slack surface team" (Some "T123") surface_team_id;
         check (option string) "Slack surface preserves reply thread"
           (Some "1710000000.123456") surface_thread_ts;
         check (option string) "Slack conversation identity"
           (Some "slack:channel:C123") conversation_id;
         check (option string) "Slack external event identity"
           (Some "1710000000.123456") external_message_id;
         (match fork_candidate with
          | Some address ->
            check string "Slack fork workspace" "T123" address.Keeper_fork_dialogue.workspace;
            check string "Slack fork channel" "C123" address.channel;
            check string "Slack fork speaker" "U123" address.speaker;
            check string "Slack fork receiver" "B123" address.receiver;
            check string "Slack fork message" "1710000000.123456" address.message;
            (match address.route with
             | Keeper_fork_dialogue.Slack { root; sender_team } ->
               check string "Slack fork thread root" "1710000000.123456" root;
               check (option string) "Slack fork sender team" None sender_team
             | Keeper_fork_dialogue.Discord _ ->
               fail "Slack leaf emitted the wrong fork route")
          | None -> fail "Slack leaf did not supply its authenticated fork candidate")
       | Some _ -> fail "Slack leaf emitted another connector projection"
       | None -> fail "Slack leaf did not emit a delivery projection");
      let failure = Eio.Promise.await observed in
      check string "exact Slack event ts" "1710000000.123456"
        failure.Connector_ingress_lane.event_id.opaque_id;
      check string "typed source" "slack_triggered"
        failure.event_id.source;
      let (Connector_ingress_lane.Keeper_lane keeper_name) = failure.lane in
      check string "resolved Keeper lane" "luna" keeper_name;
      Eio.Switch.fail sw Exit)
  with Exit -> ()
;;

module Gw = Slack_gateway_state

(* -- the params plane above env and TOML -------------------------- *)

(* The gateway publishes what it resolved from env and runtime.toml, and the
   param answers with that until an operator overrides it from the params
   surface. This is the layer that lets a policy change take effect without a
   restart, so what it must hold is: an override wins, and clearing one returns
   to the configured answer rather than to the hardcoded baseline. *)

let installed_policy () = ps (Runtime_params.get Connector_trigger_params.slack)

let set_override policy =
  match Runtime_params.set Connector_trigger_params.slack policy with
  | Ok () -> ()
  | Error detail -> fail ("override rejected: " ^ detail)
;;

let with_clean_override f =
  Fun.protect
    ~finally:(fun () -> Runtime_params.clear Connector_trigger_params.slack)
    f
;;

let test_start_without_transport_publishes_configured_policy () =
  with_temp_dir @@ fun base_path ->
  write_policy base_path "all";
  Masc_test_deps.with_workspace base_path @@ fun () ->
  with_clean_override @@ fun () ->
  let previous_connector = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Env_config_slack.configure_connector previous_connector;
      State.clear_startup_error ();
      Connector_trigger_params.set_slack_configured Gw.Mention_or_thread)
    (fun () ->
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      List.iter (fun connector ->
        Env_config_slack.configure_connector connector;
        List.iter (fun override ->
          Connector_trigger_params.set_slack_configured Gw.Mention_or_thread;
          Runtime_params.clear Connector_trigger_params.slack;
          Option.iter set_override override;
          G.start ~sw ~env ~state;
          let expected = Option.value ~default:Gw.All override in
          List.iter (fun json ->
            check string "start without transport reports the effective policy"
              (ps expected)
              Yojson.Safe.Util.(json |> member "trigger_policy" |> to_string))
            [ State.status_json () ];
          check bool "transport remains disconnected" false (State.connected ());
          Runtime_params.clear Connector_trigger_params.slack;
          check string "clearing exposes the configuration published by start"
            (ps Gw.All) (installed_policy ()))
          [None; Some Gw.Mention_only])
        [Env_config_slack.Enabled; Env_config_slack.Disabled])
;;

let test_start_without_token_preserves_policy_error () =
  with_temp_dir @@ fun base_path ->
  write_policy base_path "mention_ony";
  Masc_test_deps.with_workspace base_path @@ fun () ->
  with_clean_override @@ fun () ->
  let previous_connector = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Env_config_slack.configure_connector previous_connector;
      State.clear_startup_error ();
      Connector_trigger_params.set_slack_configured Gw.Mention_or_thread)
    (fun () ->
      Env_config_slack.configure_connector Env_config_slack.Enabled;
      Connector_trigger_params.set_slack_configured Gw.All;
      Runtime_params.clear Connector_trigger_params.slack;
      let expected_error = match G.resolved_trigger_policy () with
        | Error error -> G.trigger_policy_load_error_to_string error
        | Ok _ -> fail "fixture must reject its invalid configured policy" in
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      let state = Mcp_server.For_testing.create_state ~base_path in
      G.start ~sw ~env ~state;
      check string "strict policy error is authoritative without a token"
        expected_error
        Yojson.Safe.Util.(State.status_json () |> member "error" |> to_string);
      check string "invalid configuration did not publish a fallback"
        (ps Gw.All) (installed_policy ());
      check bool "invalid policy did not start transport" false (State.connected ()))
;;

let test_configured_answers_without_override () =
  with_clean_override (fun () ->
    Runtime_params.clear Connector_trigger_params.slack;
    Connector_trigger_params.set_slack_configured Gw.All;
    check string "the configured policy answers when nothing overrides it"
      (ps Gw.All) (installed_policy ()))
;;

let test_override_wins_over_configured () =
  with_clean_override (fun () ->
    Connector_trigger_params.set_slack_configured Gw.All;
    set_override Gw.Mention_only;
    check string "an operator override outranks env and TOML"
      (ps Gw.Mention_only) (installed_policy ()))
;;

let test_clear_returns_to_configured () =
  with_clean_override (fun () ->
    Connector_trigger_params.set_slack_configured Gw.Mention_or_thread;
    set_override Gw.All;
    Runtime_params.clear Connector_trigger_params.slack;
    check string "clearing returns to what env and TOML said, not the baseline"
      (ps Gw.Mention_or_thread) (installed_policy ()))
;;

(* The runtime parameter commits before persistence/audit. Status must follow
   the committed policy even when the subsequent audit append fails, and
   clearing an override must expose the configured policy again. *)
let test_status_follows_param_set_clear_and_failed_audit () =
  with_temp_dir @@ fun base_path ->
  Masc_test_deps.with_workspace base_path (fun () ->
    with_clean_override (fun () ->
      Connector_trigger_params.set_slack_configured Gw.Mention_or_thread;
      let key = Runtime_params.key Connector_trigger_params.slack in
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

let expect_value = function Ok value -> value | Error detail -> fail detail

let test_transport_refusal_and_exception_withhold_ack () =
  let delivery : Gw.delivery = {envelope_id=Some "original-envelope";
    event=slack_message ~ts:"1710000001.000001" ()} in
  let attempts = ref 0 and acks = ref [] in
  let send_ack id = acks := id :: !acks in
  let admit event =
    incr attempts;
    (match event with
     | Gw.Message_create {ts;_} -> check string "original source on retry" "1710000001.000001" ts
     | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
     | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
     | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
     | Gw.Ignored_event _ -> fail "changed original event");
    if !attempts=1 then Error (Gw.Retryable_refusal "host storage refused")
    else Ok Gw.Durable_accepted
  in
  (match Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "refusal became ACK success");
  check (list string) "no ACK before acceptance" [] !acks;
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery);
  check int "same refused event reaches host again" 2 !attempts;
  check (list string) "only original envelope ACK" ["original-envelope"] !acks;
  let before = !acks in
  (match Slack_socket_client.For_testing.deliver
    ~admit:(fun _ -> failwith "host callback failed") ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "exception became ACK success");
  check (list string) "exception adds no ACK" before !acks

let reaction_delivery : Gw.delivery =
  { envelope_id = Some "reaction"
  ; event =
      Gw.Reaction_added
        { channel_id = "C123"; message_ts = "1710000000.000100"; user_id = "U123"; reaction = "+1"
        ; message_author_id = Some "UBOT"; conversation = None; event_ts = "1710000001.000100"
        ; team_id = Some "T123" } }

let message_delivery : Gw.delivery =
  { envelope_id = Some "message"; event = slack_message ~ts:"1710000002.000100" () }

let test_a_reaction_being_read_holds_up_no_message () =
  Eio_main.run @@ fun _env ->
  let acks = ref [] in
  let send_ack id = acks := id :: !acks in
  Eio.Switch.run (fun sw ->
    let slack_answered, answer = Eio.Promise.create () in
    let admit = function
      | Gw.Reaction_added _ ->
        Eio.Promise.await slack_answered;
        Ok Gw.Durable_accepted
      | Gw.Message_create _ | Gw.App_mention _ | Gw.Agent_session_stopped _
      | Gw.Feedback_given _ | Gw.Question_submitted _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
      | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
      | Gw.Ignored_event _ -> Ok Gw.Durable_accepted
    in
    let hand_over =
      Slack_socket_client.For_testing.hand_over ~sw ~slots:(Eio.Semaphore.make 1)
        ~admit ~send_ack ~refused:fail
    in
    hand_over reaction_delivery;
    check (list string) "no ACK before the reaction is taken" [] !acks;
    hand_over message_delivery;
    check (list string) "the message behind it is taken" [ "message" ] !acks;
    Eio.Promise.resolve answer ());
  check (list string) "then the reaction" [ "reaction"; "message" ] !acks

let stop_delivery : Gw.delivery =
  { envelope_id = Some "stop"
  ; event = Gw.Agent_session_stopped
      { user_id = "U123"; channel_id = "C123"; thread_ts = "1710000000.000100"
      ; event_ts = "1710000001.000100"; team_id = Some "T123" } }

let test_a_stop_waits_for_identity_without_blocking_messages () =
  Eio_main.run @@ fun _ ->
  let slots = Eio.Semaphore.make 1 and acks = ref [] in
  Eio.Switch.run (fun sw ->
    let waiting, answer = Eio.Promise.create () in
    let admit = function
      | Gw.Agent_session_stopped _ -> Eio.Promise.await waiting; Ok Gw.Durable_accepted
      | _ -> Ok Gw.Durable_accepted
    in
    let hand_over =
      Slack_socket_client.For_testing.hand_over ~sw ~slots ~admit
        ~send_ack:(fun id -> acks := id :: !acks) ~refused:fail
    in
    let dispatched = Eio.Fiber.fork_promise ~sw (fun () -> hand_over stop_delivery) in
    check bool "the socket can read the next event" true (Eio.Promise.is_resolved dispatched);
    hand_over message_delivery;
    check (list string) "no premature stop ACK" [ "message" ] !acks;
    let pending = Eio.Fiber.fork_promise ~sw (fun () -> hand_over reaction_delivery) in
    check bool "the next read waits for capacity" false (Eio.Promise.is_resolved pending);
    Eio.Promise.resolve answer ());
  check (list string) "the switch waited for both reads" [ "reaction"; "stop"; "message" ] !acks;
  check int "the slot was released" 1 (Eio.Semaphore.get_value slots)

let test_socket_shutdown_cancels_a_pending_stop () =
  Eio_main.run @@ fun _ ->
  let slots = Eio.Semaphore.make 1 and entered = ref false and reports = ref [] in
  let report value = reports := value :: !reports in
  (try Eio.Switch.run (fun sw ->
     Eio.Fiber.fork ~sw (fun () ->
       Slack_socket_client.For_testing.hand_over ~sw ~slots
         ~admit:(fun _ -> entered := true; Eio.Fiber.await_cancel ())
         ~send_ack:report ~refused:report stop_delivery);
     Eio.Switch.fail sw Exit)
   with Exit -> ());
  check bool "the stop was being read" true !entered;
  check int "shutdown released its slot" 1 (Eio.Semaphore.get_value slots);
  check (list string) "shutdown sent no ACK or refusal" [] !reports

(* The fiber runs on the gateway's switch, which a raise would fail. *)
let test_a_reactions_failed_ack_leaves_the_gateway_running () =
  Eio_main.run @@ fun _env ->
  let refused = ref 0 and acks = ref [] in
  let slots = Eio.Semaphore.make 1 in
  Eio.Switch.run (fun sw ->
    let hand_over send_ack =
      Slack_socket_client.For_testing.hand_over ~sw ~slots
        ~admit:(fun _ -> Ok Gw.Durable_accepted)
        ~send_ack
        ~refused:(fun _ -> incr refused)
    in
    hand_over (fun _ -> raise Exit) reaction_delivery;
    hand_over (fun id -> acks := id :: !acks) message_delivery);
  check int "the failed ACK released its slot" 1 (Eio.Semaphore.get_value slots);
  check int "the failure is told" 1 !refused;
  check (list string) "the next event is taken" [ "message" ] !acks

(* A fresh workspace whose conversations have names written down; the
   events these tests submit arrive through luna's own app. *)
let with_luna_app f =
  with_temp_base @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base = Env_config_core.base_path () in
  remember_test_channels ~base_dir:base;
  f env sw base

let ambient_admit env sw base =
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  fun ?team_id event -> G.For_testing.submit_ambient_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ?team_id ingress
    ~dispatch_for_delivery:(fun _delivery -> fun ~channel:_ ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ ->
      fail "original ambient work must not become a triggered operation")
    ~clock:(Eio.Stdenv.clock env) ~base_dir:base event

let ambient_delivery ts : Gw.delivery =
  {envelope_id=Some ("envelope-" ^ ts); event=slack_message ~ts ()}

let pending_queue base =
  Keeper_registry_event_queue.snapshot_result ~base_path:base "luna" |> expect_value
  |> Keeper_event_queue.to_list

let test_ambient_original_survives_lost_ack_and_consumption () =
  with_luna_app @@ fun env sw base ->
  let ambient = ambient_admit env sw base in
  let delivery = ambient_delivery "1710000002.000001" in
  let admit = ambient ~team_id:"T123" in
  (match Slack_socket_client.For_testing.deliver ~admit
    ~send_ack:(fun _ -> raise Exit) delivery with
   | exception Exit -> ()
   | Ok _ | Error _ -> fail "lost ACK was not exercised");
  let attention () = Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna" in
  let chat () = Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" in
  check int "host attention committed before lost ACK" 1 (List.length (attention ()));
  let original_rows = chat () in
  check int "host user row committed before lost ACK" 1 (List.length original_rows);
  check int "host queue committed before lost ACK" 1 (List.length (pending_queue base));
  let acks = ref [] in
  let send_ack id = acks := id :: !acks in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery);
  check int "duplicate attention is same original" 1 (List.length (attention ()));
  check (list string) "duplicate reuses exact transcript row" (List.map (fun row -> row.Keeper_chat_store.id) original_rows)
    (List.map (fun row -> row.Keeper_chat_store.id) (chat ()));
  check int "duplicate queue source is not multiplied" 1 (List.length (pending_queue base));
  let state = Keeper_registry_event_queue.durable_state_result ~base_path:base "luna" |> expect_value in
  let selection = match Keeper_event_queue_state.pending_selections state with
    | [selection] -> selection | _ -> fail "expected one original pending selection" in
  let _ = Keeper_registry_event_queue.terminalize_pending_turn_completed_result
    ~base_path:base "luna" ~applied_at:(Unix.gettimeofday ()) ~selection |> expect_value in
  check int "actual terminal source consumed" 0 (List.length (pending_queue base));
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit ~send_ack delivery);
  check int "late producer retry does not recreate consumed source" 0 (List.length (pending_queue base));
  check int "late producer retry does not append chat" 1 (List.length (chat ()))

let test_partial_ambient_failure_retains_original_without_ack () =
  with_luna_app @@ fun env sw base ->
  let ambient = ambient_admit env sw base in
  let path = Keeper_chat_store.chat_path ~base_dir:base ~keeper_name:"luna" in
  Fs_compat.mkdir_p path;
  let delivery = ambient_delivery "1710000003.000001" in
  let acks = ref [] in
  let send_ack id = acks := id :: !acks in
  (match Slack_socket_client.For_testing.deliver
    ~admit:(ambient ~team_id:"T123")
    ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "failed transcript append authorized ACK");
  check (list string) "no ACK on partial storage" [] !acks;
  check int "original attention remains retained" 1
    (List.length (Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"));
  check int "no queue before required transcript append" 0 (List.length (pending_queue base));
  Unix.rmdir path;
  let retry ?user_id text =
    { delivery with event = slack_message ?user_id ~text ~ts:"1710000003.000001" () } in
  let deliver = Slack_socket_client.For_testing.deliver ~admit:(ambient ?team_id:None) ~send_ack in
  (match deliver (retry ~user_id:"U456" "") with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "another sender could finish the first observation");
  check (list string) "no ACK for a different author" [] !acks;
  (* Today's auth.test metadata and body are absent. The stored source
     must still reach the transcript and the queue. *)
  expect_ingress (deliver (retry ""));
  expect_ingress (deliver (retry (String.make (Channel_gate.max_content_length () + 1) 'x')));
  check int "both redeliveries recover the first message" 2 (List.length !acks);
  (match Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" with
   | [{surface=Some (Surface_ref.Slack {team_id;_});_}] ->
     check (option string) "stored source workspace preserved" (Some "T123") team_id
   | _ -> fail "missing original Slack transcript surface");
  (match pending_queue base with
   | [{payload=Keeper_event_queue.Connector_attention {channel=Keeper_continuation_channel.Slack {team_id;_};_};_}] ->
     check (option string) "queue keeps original workspace" (Some "T123") team_id
   | _ -> fail "missing original Slack queue source");
  let before = !acks in
  (match Slack_socket_client.For_testing.deliver
    ~admit:(ambient ~team_id:"OTHER") ~send_ack delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "old source authorized a different Slack workspace");
  check (list string) "workspace mismatch adds no ACK" before !acks

let test_triggered_unproven_dispatch_withholds_ack () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
    ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ =
    Gate_protocol.Reply {content="looks successful";structured=None;stats=None;message_request=None} in
  let acks = ref [] in
  let delivery = ambient_delivery "1710000004.000001" in
  let admit = G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> fail "no notice before durable proof")
    ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  (match Slack_socket_client.For_testing.deliver ~admit ~send_ack:(fun id -> acks:=id :: !acks) delivery with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "unproven reply authorized ACK");
  check (list string) "no ACK for a success-shaped reply" [] !acks

let test_policy_changed_retry_preserves_original_ambient () =
  with_luna_app @@ fun env sw base ->
  let delivery = ambient_delivery "1710000005.000001" in
  let ambient = ambient_admit env sw base in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123") ~send_ack:(fun _ -> ()) delivery);
  let state = Keeper_registry_event_queue.durable_state_result ~base_path:base "luna" |> expect_value in
  let selection = match Keeper_event_queue_state.pending_selections state with
    | [selection] -> selection | _ -> fail "missing original ambient source" in
  let _ = Keeper_registry_event_queue.terminalize_pending_turn_completed_result
    ~base_path:base "luna" ~applied_at:(Unix.gettimeofday ()) ~selection |> expect_value in
  let attention_path = Keeper_external_attention.attention_path ~base_path:base ~keeper_name:"luna" in
  let before_padding = (Unix.stat attention_path).Unix.st_size in
  let _ = G.For_testing.record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000099.000001" ~user_id:"U123" ~user_name:(Some "operator")
    ~content:(String.make (Keeper_external_attention.dedup_window_bytes + 1) 'x')
    ~mentions_bot:false ~route:"ambient" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  check bool "actual appended bytes exceed producer tail window" true
    ((Unix.stat attention_path).Unix.st_size - before_padding > Keeper_external_attention.dedup_window_bytes);
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
    ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ = fail "policy change minted a new triggered operation" in
  let triggered = G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit:triggered ~send_ack:(fun _ -> ()) delivery);
  check int "consumed ambient source stays consumed after policy change" 0 (List.length (pending_queue base));
  check int "no second chat producer" 1 (List.length (Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna"))

let test_policy_changed_retry_preserves_original_operation () =
  with_luna_app @@ fun env sw base ->
  let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error) in
  let store = Keeper_chat_operation_store.open_or_create ~path:(Filename.concat base "original-operation.sqlite") |> store_ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close store |> store_ok) @@ fun () ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch ~channel ~channel_user_id ~channel_user_name:_ ~channel_workspace_id
    ~keeper_name ~idempotency_key ~metadata:_ ~content =
    let operation_id = Keeper_chat_operation.Operation_id.of_string idempotency_key |> expect_value in
    let source = `Assoc ["channel",`String channel;"user",`String channel_user_id;"workspace",`String channel_workspace_id] in
    let _ = Keeper_chat_operation_queue.submit store ~now:(Unix.gettimeofday ()) ~operation_id ~source ~input:(`String content) |> store_ok in
    queued_receipt ~channel ~keeper_name ~idempotency_key in
  let delivery = ambient_delivery "1710000006.000001" in
  let triggered = G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ()) ingress
    ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  (match Slack_socket_client.For_testing.deliver ~admit:triggered ~send_ack:(fun _ -> raise Exit) delivery with
   | exception Exit -> () | Ok _ | Error _ -> fail "lost ACK not exercised");
  let ambient = G.For_testing.submit_ambient_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ingress
    ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env) ~base_dir:base in
  expect_ingress (Slack_socket_client.For_testing.deliver ~admit:ambient ~send_ack:(fun _ -> ()) delivery);
  let inventory = Keeper_chat_operation_store.inventory store |> store_ok in
  check int "one actual durable operation after policy change" 1 inventory.Keeper_chat_operation_store.queued_count;
  check int "original triggered source does not become ambient queue" 0 (List.length (pending_queue base));
  check int "no extra ambient transcript writer" 0 (List.length (Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna"))

let test_unknown_original_route_refuses_ack () =
  with_luna_app @@ fun env sw base ->
  let original = G.For_testing.record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000007.000001" ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
    ~mentions_bot:true ~route:"unknown-route" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  let ambient = ambient_admit env sw base in
  let acks = ref [] in
  (match Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123")
    ~send_ack:(fun id -> acks := id :: !acks) (ambient_delivery "1710000007.000001") with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "unknown original route fell through to current policy");
  check (list string) "no ACK for unknown original route" [] !acks;
  check int "no unknown-route queue admission" 0 (List.length (pending_queue base));
  check string "retained original kept" original.Keeper_external_attention.event_id
    (match Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna" with
     | [Keeper_external_attention.Recorded item] -> item.event_id | _ -> fail "original lost")

let test_unreadable_original_history_is_not_absence () =
  with_luna_app @@ fun env sw base ->
  let _ = G.For_testing.record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000008.000001" ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
    ~mentions_bot:true ~route:"ambient" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  let path = Keeper_external_attention.attention_path ~base_path:base ~keeper_name:"luna" in
  Fs_compat.save_file path (Fs_compat.load_file path ^ "{invalid-complete-row}\n");
  let ambient = ambient_admit env sw base in
  let acks = ref [] in
  (match Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123")
    ~send_ack:(fun id -> acks:=id :: !acks) (ambient_delivery "1710000008.000001") with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "unreadable original history became absence/success");
  let blank = { (ambient_delivery "1710000008.000001") with
    event = slack_message ~ts:"1710000008.000001" ~text:"" () } in
  (match Slack_socket_client.For_testing.deliver ~admit:(ambient ~team_id:"T123")
     ~send_ack:(fun id -> acks:=id :: !acks) blank with
   | Error (Gw.Retryable_refusal _) -> () | Ok _ -> fail "empty retry hid unreadable history");
  check (list string) "strict original read failure adds no ACK" [] !acks;
  check int "no admission from malformed original history" 0 (List.length (pending_queue base))

(* RFC a-keeper-has-its-own-slack-app §3.3: a boot-time blip no longer leaves
   an app without its bot identity until restart. The call is tried
   again with the reconnect backoff while the failure may pass, and a
   rejected token stops at once. *)
let test_checked_slack_app_has_one_first_url () =
  let module Open = Server_slack_open_call in
  let module Check = Server_slack_app_token_check in
  let calls = ref [] in
  let record label = calls := label :: !calls in
  let observe _ = record "scopes" in
  let auth : Slack_rest_client.auth_test_ok =
    { user_id = "U"; team_id = Some "T"; bot_id = Some "B"
    ; team_name = Some "Workspace"; granted_scopes = Some [ "users:read" ] }
  in
  let bots_info ~bot_id =
    record "bots.info";
    check string "bot from auth.test" "B" bot_id;
    Ok { Slack_rest_client.app_id = "A"; name = Some "Keeper" }
  in
  let identify auth =
    Open.identify ~on_scopes:observe ~auth_test:(fun () -> record "auth.test"; Ok auth) ~bots_info
  in
  let tokens = { Server_slack_keeper_apps.app_token = "app"; bot_token = "bot" } in
  let check_with ask_app =
    let api : Check.slack =
      { ask_bot = (fun ~bot_token:_ -> identify auth); ask_app }
    in
    Check.check api ~keeper_name:"here" tokens
  in
  let save () = check_with (fun ~app_token:_ -> record "open"; Ok "first") in
  let reset () = Slack_apps.set_keeper_apps ~folder_problems:[] [] in
  reset ();
  Fun.protect ~finally:reset (fun () ->
    check bool "no app ID without bot" true (Result.is_error (identify { auth with bot_id = None }));
    check (list string) "stop at missing bot" [ "auth.test"; "scopes" ] (List.rev !calls);
    calls := [];
    check bool "empty team cannot reserve an app" true
      (Result.is_error (identify { auth with team_id = Some " " }));
    calls := [];
    let checked = Result.get_ok (save ()) in
    let next () =
      Slack_socket_client.For_testing.next_url (Some checked.opening)
        ~fetch:(fun () -> record "reconnect"; Ok "later") |> Result.get_ok
    in
    check string "use the opening once" "first" (next ());
    check string "reconnect needs a fresh URL" "later" (next ());
    check (list string) "each request once"
      [ "auth.test"; "scopes"; "bots.info"; "open"; "reconnect" ] (List.rev !calls);
    let bot = checked.bot.identity in
    let publish () =
      Slack_apps.upsert_keeper_app ~keeper_name:"other" (Bot_checked { bot_token = "different"; bot })
    in
    let expect_conflict = function
      | Error (Check.Already_assigned "other") -> ()
      | Ok _ | Error (Already_assigned _ | Token _ | Identification_pending) ->
        fail "a second assignment was accepted"
    in
    expect_conflict (check_with (fun ~app_token:_ -> publish (); Ok "late"));
    calls := [];
    expect_conflict (save ());
    check (list string) "no socket request with a known duplicate"
      [ "auth.test"; "scopes"; "bots.info" ] (List.rev !calls);
    check bool "preparation cannot authorize traffic" false
      (Slack_apps.connected_for_keeper ~keeper_name:"other");
    check (option string) "a Keeper can rotate its own token" None
      (Slack_apps.app_claimant ~except_keeper:"other" ~app_id:"A");
    let changed = { bot with Slack_app.bot_user_id = "different" } in
    check bool "hello cannot replace the verified identity" true
      (Result.is_error (Slack_apps.claim_keeper_hello ~keeper_name:"other" ~bot:changed ~app_id:(Some "A")));
    publish ();
    check bool "matching hello" true
      (Result.is_ok (Slack_apps.claim_keeper_hello ~keeper_name:"other" ~bot ~app_id:(Some "A")));
    expect_conflict (save ());
    Slack_apps.remove_keeper_app ~keeper_name:"other";
    check bool "app released" true (Result.is_ok (save ())))

let test_a_failed_handshake_releases_only_the_provisional_app_id () =
  let module Check = Server_slack_app_token_check in
  let keeper_name = "file" and bot_token = "file-token" in
  let bot : Slack_app.bot_identity =
    { bot_app_id = "A"; bot_user_id = "U"; team_id = "T"; bot_name = None; team_name = None }
  in
  let api : Check.slack =
    { ask_bot = (fun ~bot_token:_ -> Ok { identity = bot; granted_scopes = None })
    ; ask_app = (fun ~app_token:_ -> Ok "new-opening") }
  in
  let save () =
    Check.check api ~keeper_name:"other" { bot_token = "new-bot"; app_token = "new-app" }
  in
  let expect_reserved () =
    check bool "another Keeper cannot save this app" true
      (save () = Error (Check.Already_assigned keeper_name))
  in
  let verify () =
    Slack_apps.set_keeper_apps ~folder_problems:[] [ keeper_name, Starting { bot_token } ];
    Slack_apps.verify_file_bot ~keeper_name ~bot_token
      ~identify:(fun ~bot_token:_ ~on_scopes:_ -> Ok bot)
    |> Option.get |> Result.get_ok |> ignore
  in
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  List.iter (fun (app_id, expected) ->
    verify ();
    expect_reserved ();
    check bool "the unconfirmed socket is closed" true
      (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id = Error expected);
    check bool "no traffic through the refused pair" true
      (Option.is_none (Slack_apps.open_keeper_bot ~keeper_name));
    check (option string) "the literal token still belongs to the file"
      (Some keeper_name) (Slack_apps.duplicate_bot_token_owner ~bot_token ());
    check bool "another pair can now save the bot's app" true (Result.is_ok (save ())))
    [ Some "B", Slack_app.App_id_mismatch; None, Slack_app.Hello_without_app_id ];
  verify ();
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some "A") |> Result.get_ok;
  check bool "a failed reconnect closes an established socket" true
    (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some "B")
     = Error Slack_app.App_id_mismatch);
  expect_reserved ()

let test_file_bot_reserves_app_before_hello_and_after_failure () =
  let module Check = Server_slack_app_token_check in
  let bot : Slack_app.bot_identity =
    { bot_app_id = "A"; bot_user_id = "U"; team_id = "T"; bot_name = None; team_name = None }
  in
  let scopes = Some [ "users:read" ] in
  let api : Check.slack =
    { ask_bot = (fun ~bot_token:_ -> Ok { identity = bot; granted_scopes = scopes })
    ; ask_app = (fun ~app_token:_ -> fail "opened a second socket for a registered app") }
  in
  let keeper_name = "file" in
  let bot_token = "file-token" in
  let attempt_save () =
    let tokens = { Server_slack_keeper_apps.app_token = "new-app"; bot_token = "new-bot" } in
    match Check.check api ~keeper_name:"live" tokens with
    | Error (Check.Already_assigned "file") ->
      check bool "the live app stays connected" true (Slack_apps.connected_for_keeper ~keeper_name:"live")
    | Ok _ | Error (Already_assigned _ | Token _ | Identification_pending) ->
      fail "the file's registration was lost"
  in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Starting { bot_token }; "live", Starting { bot_token = "live-token" } ];
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  Slack_apps.claim_keeper_hello ~keeper_name:"live" ~bot:{ bot with bot_app_id = "B" } ~app_id:(Some "B")
  |> Result.get_ok;
  Slack_apps.verify_file_bot ~keeper_name ~bot_token
    ~identify:(fun ~bot_token:_ ~on_scopes -> on_scopes scopes; Ok bot)
  |> Option.get |> Result.get_ok |> ignore;
  Slack_apps.set_connection ~keeper_name Gw.Awaiting_hello;
  check bool "waiting for hello cannot authorize traffic" false (Slack_apps.connected_for_keeper ~keeper_name);
  let snapshot = (Slack_apps.snapshot ()).keepers |> List.find (fun row -> row.Slack_apps.keeper_name = keeper_name) in
  check (option (list string)) "checking the bot preserves scopes" scopes snapshot.granted_scopes;
  attempt_save ();
  Slack_apps.set_connection ~keeper_name (Gw.Failed (Slack_app.Rejected Slack_app.Call_withdrawn));
  attempt_save ();
  Slack_apps.upsert_keeper_app ~keeper_name (Bot_checked { bot_token; bot });
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some "A") |> Result.get_ok;
  Slack_apps.set_connection ~keeper_name (Gw.Failed Slack_app.Gateway_unavailable);
  attempt_save ();
  Slack_apps.remove_keeper_app ~keeper_name;
  check (option string) "removal releases the app" None
    (Slack_apps.app_claimant ~except_keeper:"live" ~app_id:"A")

let test_reservations_cover_identification_and_legacy_rotations () =
  let module Check = Server_slack_app_token_check in
  let bot id : Slack_app.bot_identity =
    { bot_app_id = id; bot_user_id = "U"; team_id = "T"; bot_name = None; team_name = None }
  in
  let starts =
    [ "known", Slack_apps.Starting { bot_token = "old" }
    ; "legacy", Slack_apps.Starting { bot_token = "legacy" }
    ; "slow", Slack_apps.Starting { bot_token = "slow" } ]
  in
  let load () =
    Slack_apps.set_keeper_apps ~reservations:[ "known", "A" ] ~folder_problems:[] starts
  in
  let calls = ref 0 in
  let save ?(other_reservations = []) keeper_name bot_token id =
    let slack : Check.slack =
      { ask_bot = (fun ~bot_token:_ -> Ok { identity = bot id; granted_scopes = None })
      ; ask_app = (fun ~app_token:_ -> incr calls; Ok "url") }
    in
    Check.check ~other_reservations slack ~keeper_name { app_token = "app"; bot_token }
  in
  let identify keeper_name bot_token id =
    Slack_apps.verify_file_bot ~keeper_name ~bot_token
      ~identify:(fun ~bot_token:_ ~on_scopes:_ -> Ok (bot id))
  in
  load ();
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  check bool "previous save blocks a different pair before auth.test" true
    (save "new" "new-token" "A" = Error (Check.Already_assigned "known"));
  check bool "orphan reserves an ID without a live slot" true
    (save ~other_reservations:[ "orphan", "D" ] "new" "new-token" "D"
     = Error (Check.Already_assigned "orphan"));
  check bool "legacy file prevents new assignment before identity" true
    (save "new" "new-token" "B" = Error Check.Identification_pending);
  check int "no socket request for a duplicate or unknown assignment" 0 !calls;
  check bool "an unrelated slow file permits known rotation" true
    (Result.is_ok (save "known" "new-token" "A"));
  check bool "an unchanged legacy bot can replace its socket token" true
    (Result.is_ok (save "legacy" "legacy" "B"));
  check bool "legacy token cannot stand in for another app" true
    (save "legacy" "other" "B" = Error Check.Identification_pending);
  check bool "mismatched file is not launched" true (Option.is_none (identify "known" "old" "C"));
  check bool "mismatch closes the app" true
    (Slack_apps.closed_by_other ~keeper_name:"known" = Some Slack_app.App_id_mismatch);
  check bool "mismatch retains the original reservation" true
    (save "new" "new-token" "A" = Error (Check.Already_assigned "known"));
  check bool "verified legacy file" true (Option.is_some (identify "legacy" "legacy" "B"));
  check bool "legacy file now blocks the exact ID" true
    (save "new" "new-token" "B" = Error (Check.Already_assigned "legacy"));
  Slack_apps.set_connection ~keeper_name:"slow" (Gw.Failed Slack_app.Gateway_unavailable);
  check bool "a terminal unidentified file no longer blocks a new app" true
    (Result.is_ok (save "new" "new-token" "C"));
  load ();
  check bool "saved identity alone cannot send" true
    (Option.is_none (Slack_apps.open_keeper_bot ~keeper_name:"known"));
  check bool "matching ID can proceed" true (Option.is_some (identify "known" "old" "A"));
  check bool "wrong hello rejects the identified saved ID" true
    (Slack_apps.claim_keeper_hello ~keeper_name:"known" ~bot:(bot "A") ~app_id:(Some "C")
     = Error Slack_app.App_id_mismatch);
  check bool "wrong socket does not release a saved app ID" true
    (save "new" "new-token" "A" = Error (Check.Already_assigned "known"));
  load ();
  check bool "saved ID can reconnect with corrected tokens" true
    (Option.is_some (identify "known" "old" "A"));
  check bool "matching ID and hello open the socket" true
    (Result.is_ok (Slack_apps.claim_keeper_hello ~keeper_name:"known" ~bot:(bot "A") ~app_id:(Some "A")))

let test_an_opening_call_retries_only_what_may_pass () =
  let waits : Slack_gateway_state.reconnect_waits =
    { first_wait_sec = 1.0; max_wait_sec = 30.0 }
  in
  let sleeps = ref [] in
  let sleep seconds = sleeps := seconds :: !sleeps in
  let answers answers =
    let left = ref answers in
    fun () ->
      match !left with
      | answer :: rest -> left := rest; answer
      | [] -> fail "called after it settled"
  in
  (match
     Server_slack_open_call.until_settled ~what:"auth.test" ~waits ~sleep
       ~call:(answers
                [ Error
                    (Slack_rest_client.Network
                       (Masc_http_client.Request_failed
                          (Masc_http_client.Pool.Exchange_failed "reset")))
                ; Error (Slack_rest_client.refusal_of_code "ratelimited")
                ; Ok "U0BOT" ])
   with
   | Ok id -> check string "the third answer" "U0BOT" id
   | Error _ -> fail "two passing failures then success settles on success");
  check (list (float 0.)) "backoff 1 s then 2 s" [ 1.0; 2.0 ] (List.rev !sleeps);
  sleeps := [];
  (match
     Server_slack_open_call.until_settled ~what:"auth.test" ~waits ~sleep
       ~call:(answers [ Error (Slack_rest_client.refusal_of_code "invalid_auth") ])
   with
   | Error (Slack_app.Slack_api (Slack_app.Auth_rejected "invalid_auth")) -> ()
   | Ok _ | Error _ -> fail "a rejected token settles as rejected");
  check (list (float 0.)) "no wait before giving up" [] !sleeps

(* RFC a-keeper-has-its-own-slack-app §3.4, §3.8: a Keeper's own app gives
   every event it receives to that Keeper, whatever the channel, and its DM
   carries the DM field so the reply stream opens in the DM. *)
let test_a_keeper_app_event_reaches_its_keeper_from_any_channel () =
  with_temp_base @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base = Env_config_core.base_path () in
  (* Known names: the app's bot token is never used to ask Slack for them. *)
  List.iter
    (fun id ->
       Keeper_connector_names.remember ~base_dir:base ~connector:State.channel
         ~scope:Keeper_connector_names.Channel ~id ~name:id ())
    [ "C900"; "D900" ];
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let reached = ref [] in
  let candidates = ref [] in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery) ~channel
      ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name ~idempotency_key
      ~metadata:_ ~content:_ =
    let dm =
      match delivery.continuation_channel with
      | Keeper_continuation_channel.Slack { direct_messages_team_id; _ } -> direct_messages_team_id
      | _ -> fail "a Slack event got another connector's continuation"
    in
    reached := (keeper_name, dm) :: !reached;
    candidates := delivery.fork_candidate :: !candidates;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let app : G.gateway_app = { G.keeper_name = "luna"; team_id = "TAPP"; bot_token = "xoxb-test" } in
  let submit ~channel_id ~conversation ~ts =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app ~team_id:"TAPP" ~bot_user_id:"BAPP" ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery ~clock:(Eio.Stdenv.clock env) ~base_dir:base
      (Slack_gateway_state.Message_create
         { channel_id; thread_ts = None; user_id = "U123"; user_name = Some "operator"
         ; text = "wake the keeper"; blocks = Slack_block_text.none; ts; parent_user_id = None; mentioned_user_ids = []
         ; mentions_bot = true; bot_id = None; files = []; conversation = Some conversation
         ; team_id = Some "TAPP"; sender_team_id = None; context_entities = [] })
    |> expect_ingress
  in
  submit ~channel_id:"C900" ~conversation:Slack_gateway_state.Public_channel ~ts:"1710000900.000001";
  submit ~channel_id:"D900" ~conversation:Slack_gateway_state.Direct_message ~ts:"1710000900.000002";
  submit ~channel_id:"D900" ~conversation:Slack_gateway_state.App_home_messages ~ts:"1710000900.000003";
  check (list (pair string (option string))) "both direct surfaces carry the app's workspace"
    [ ("luna", None); ("luna", Some "TAPP"); ("luna", Some "TAPP") ] (List.rev !reached);
  (match List.rev !candidates with
   | [ Some _; None; None ] -> ()
   | _ -> fail "only the public channel should supply a fork candidate")

(* A fork answers in a channel thread. A group DM, the app's Home tab and a
   message whose channel_type is absent stay ordinary turns; an app_mention,
   which Slack never sends for a DM, is a channel. *)
let test_only_a_channel_message_is_a_slack_fork_candidate () =
  with_temp_base @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let base = Env_config_core.base_path () in
  let channels = [ "C910"; "G911"; "G912"; "D913"; "D914"; "C915"; "C916" ] in
  List.iter
    (fun id ->
       Keeper_connector_names.remember ~base_dir:base ~connector:State.channel
         ~scope:Keeper_connector_names.Channel ~id ~name:id ())
    channels;
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let candidates = ref [] in
  let dispatch_for_delivery (delivery : Gate_keeper_backend.connector_delivery) ~channel
      ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name ~idempotency_key
      ~metadata:_ ~content:_ =
    let channel_id =
      match delivery.surface with
      | Surface_ref.Slack { channel_id; _ } -> channel_id
      | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
      | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
        fail "a Slack event got another connector's surface"
    in
    candidates := (channel_id, Option.is_some delivery.fork_candidate) :: !candidates;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let app : G.gateway_app = { G.keeper_name = "luna"; team_id = "TAPP"; bot_token = "xoxb-test" } in
  let submit event =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app ~team_id:"TAPP" ~bot_user_id:"BAPP" ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery ~clock:(Eio.Stdenv.clock env) ~base_dir:base event
    |> expect_ingress
  in
  let message ~channel_id ~conversation ~ts =
    Slack_gateway_state.Message_create
      { channel_id; thread_ts = None; user_id = "U123"; user_name = Some "operator"
      ; text = "wake the keeper"; blocks = Slack_block_text.none; ts; parent_user_id = None; mentioned_user_ids = []
      ; mentions_bot = true; bot_id = None; files = []; conversation
      ; team_id = Some "TAPP"; sender_team_id = None; context_entities = [] }
  in
  submit (message ~channel_id:"C910" ~conversation:(Some Slack_gateway_state.Public_channel)
            ~ts:"1710000910.000001");
  submit (message ~channel_id:"G911" ~conversation:(Some Slack_gateway_state.Private_channel)
            ~ts:"1710000911.000001");
  submit (message ~channel_id:"G912" ~conversation:(Some Slack_gateway_state.Group_direct_message)
            ~ts:"1710000912.000001");
  submit (message ~channel_id:"D913" ~conversation:(Some Slack_gateway_state.App_home_messages)
            ~ts:"1710000913.000001");
  submit (message ~channel_id:"D914" ~conversation:(Some Slack_gateway_state.Direct_message)
            ~ts:"1710000914.000001");
  submit (message ~channel_id:"C915" ~conversation:None ~ts:"1710000915.000001");
  submit
    (Slack_gateway_state.App_mention
       { channel_id = "C916"; thread_ts = None; user_id = "U123"; user_name = None
       ; text = "<@BAPP> wake"
       ; blocks = Slack_block_text.none
       ; ts = "1710000916.000001"; bot_id = None; files = []; team_id = Some "TAPP"; sender_team_id = None });
  check (list (pair string bool)) "a fork candidate only from a channel or an app mention"
    [ ("C910", true); ("G911", true); ("G912", false); ("D913", false); ("D914", false)
    ; ("C915", false); ("C916", true) ]
    (List.rev !candidates)

let test_stdio_discovery_settles_without_a_socket () =
  with_temp_dir @@ fun base_path ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let previous = Env_config_slack.connector_state () in
  let keeper_name = "resuming" in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name Gw.Disconnected;
      Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let state = Mcp_server.For_testing.create_state ~base_path in
  let config = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p config;
  write_file (Filename.concat config (keeper_name ^ ".toml"))
    "[keeper]\nname = \"resuming\"\ninstructions = \"test keeper\"\nactivation_mode = \"manual\"\n";
  let path = Slack_apps.app_file ~base_path ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path "app_token = \"test-app\"\nbot_token = \"test-bot\"\n";
  Slack_apps.begin_keeper_app_load ();
  G.prepare_without_gateway ~state;
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. @@ fun () ->
  check bool "stdio cannot verify an app, so the Keeper writes nothing" true
    (Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name =
     Error (Slack_app.App_unreachable (Slack_app.App_closed Slack_app.Gateway_unavailable)));
  check bool "a Keeper without an app file settles at once" true
    (Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name:"nobody" =
     Error (Slack_app.App_unreachable Slack_app.No_app_file))

(* A queued Slack reply may resume before the gateway has even read the
   app files. It waits until the Keeper's own app opens, closes, or turns
   out to be missing; a failed delivery does not win this race. *)
let test_resumed_slack_reply_waits_for_its_app () =
  let keeper_name = "resuming" in
  let bot = { Slack_app.bot_user_id = "UTEST"; team_id = "T1"; bot_app_id = "ATEST"; bot_name = None; team_name = None } in
  let previous = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_startup_error None;
      Slack_apps.set_connection ~keeper_name Slack_gateway_state.Disconnected;
      Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let resume () =
    Eio.Fiber.fork_promise ~sw (fun () -> Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name)
  in
  let check_pending reason result =
    Eio.Fiber.yield ();
    check bool reason false (Eio.Promise.is_resolved result)
  in
  let start () =
    Slack_apps.set_keeper_apps ~folder_problems:[]
      [ keeper_name, Slack_apps.Starting { bot_token = "own-test" } ]
  in
  let no_app_file = Error (Slack_app.App_unreachable Slack_app.No_app_file) in
  Slack_apps.begin_keeper_app_load ();
  check bool "discovery is pending while loading" true (Slack_apps.discovery_pending ());
  let first = resume () in
  check_pending "the app inventory is unknown, so the reply waits" first;
  start ();
  check bool "discovery settles after set_keeper_apps" false (Slack_apps.discovery_pending ());
  check_pending "a verifying app has no terminal reply yet" first;
  Slack_apps.set_connection ~keeper_name Slack_gateway_state.Awaiting_hello;
  check_pending "a socket alone does not open the app" first;
  (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
   | Ok () -> ()
   | Error _ -> fail "test app did not open");
  check bool "the waiting reply uses this Keeper's app" true
    (Eio.Promise.await_exn first = Ok "own-test");
  start ();
  let stopped = resume () in
  check_pending "a later run waits too" stopped;
  Slack_apps.set_connection ~keeper_name (Slack_gateway_state.Failed Slack_app.Gateway_unavailable);
  check bool "an exited gateway releases its waiter" true
    (Eio.Promise.await_exn stopped =
     Error (Slack_app.App_unreachable (Slack_app.App_closed Slack_app.Gateway_unavailable)));
  Slack_apps.begin_keeper_app_load ();
  let failed = resume () in
  Slack_apps.set_startup_error (Some "test startup error");
  check bool "startup error settles discovery_pending" false (Slack_apps.discovery_pending ());
  check bool "startup failure is terminal" true
    (Eio.Promise.await_exn failed = Error (Slack_app.Slack_config_invalid "Slack gateway startup failed"));
  Slack_apps.begin_keeper_app_load ();
  let unread = resume () in
  Slack_apps.set_keeper_apps ~folder_problems:[ Slack_apps.Folder_unread "test read failed" ] [];
  check bool "an unread app folder leaves the Keeper with no app file" true
    (Eio.Promise.await_exn unread = no_app_file);
  Slack_apps.begin_keeper_app_load ();
  let cancelled = Eio.Fiber.first
    (fun () -> ignore (Slack_apps.await_delivery_token ~clock:(Eio.Stdenv.clock env) ~keeper_name); false)
    (fun () -> Eio.Fiber.yield (); true)
  in
  check bool "the wait can be cancelled without a connection event" true cancelled;
  Slack_apps.begin_keeper_app_load ();
  let waiting = resume () in
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  check bool "a completed inventory without the Keeper settles as no app file" true
    (Eio.Promise.await_exn waiting = no_app_file)

(* RFC a-keeper-has-its-own-slack-app §3.8: one function picks the bot token
   a Keeper writes with: its own app's token, once [hello] opened the app.
   A Keeper whose app did not start, or that has no app file, writes
   nothing. *)
let test_a_keeper_writes_with_its_own_apps_token () =
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ ("terra", Slack_apps.Starting { bot_token = "xoxb-terra" })
    ; ("luna", Slack_apps.Not_starting (Slack_app.Missing_token Slack_app.Bot_token))
    ];
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name:"terra" Slack_gateway_state.Disconnected)
  @@ fun () ->
  let token keeper_name =
    match Slack_apps.bot_token_for ~keeper_name with
    | Ok token -> token
    | Error error -> "error: " ^ Slack_app.token_error_to_string error
  in
  check string "a verifying app writes nothing" "error: the Keeper's Slack app is not verified yet"
    (token "terra");
  let bot = { Slack_app.bot_user_id = "UTOKEN"; team_id = "T1"; bot_app_id = "A-TOKEN-TEST"; bot_name = None; team_name = None } in
  (match Slack_apps.claim_keeper_hello ~keeper_name:"terra" ~bot ~app_id:(Some "A-TOKEN-TEST") with
   | Ok () -> ()
   | Error _ -> fail "the app did not open");
  check string "an open app writes with its own token" "xoxb-terra" (token "terra");
  check string "a Keeper whose app did not start writes nothing"
    "error: the Keeper's Slack app did not start: the app file has no bot_token" (token "luna");
  check string "nor does a Keeper with no app file"
    "error: the Keeper has no Slack app of its own" (token "nobody");
  Slack_apps.set_connection ~keeper_name:"terra"
    (Slack_gateway_state.Failed (Slack_app.Rejected (Slack_app.Network "down")));
  check string "a closed app writes nothing"
    "error: the Keeper's Slack app is closed: refused: network: down" (token "terra")

(* RFC a-keeper-has-its-own-slack-app §3.1: an app file holds both tokens
   as non-empty TOML strings. *)
let test_an_app_file_needs_both_tokens () =
  let module K = Server_slack_keeper_apps in
  let refusal_of content =
    with_temp_toml content (fun path ->
      match K.read_app_file path with
      | Ok _ -> "read"
      | Error (Slack_app.Missing_token Slack_app.App_token) -> "missing app_token"
      | Error (Slack_app.Missing_token Slack_app.Bot_token) -> "missing bot_token"
      | Error (Slack_app.Invalid_file _) -> "invalid"
      | Error (Slack_app.Same_token_as _) -> "unexpected")
  in
  check string "both tokens" "read"
    (refusal_of "app_token = \"xapp-1\"\nbot_token = \"xoxb-1\"\n");
  check string "blank saved ID cannot bypass reservations" "invalid"
    (refusal_of "app_token = \"xapp-1\"\nbot_token = \"xoxb-1\"\napp_id = \" \"\n");
  check string "no bot token" "missing bot_token" (refusal_of "app_token = \"xapp-1\"\n");
  check string "an empty app token" "missing app_token"
    (refusal_of "app_token = \"\"\nbot_token = \"xoxb-1\"\n");
  check string "a number" "invalid" (refusal_of "app_token = 1\nbot_token = \"xoxb-1\"\n");
  check string "a number too large to read" "invalid"
    (refusal_of "app_token = 99999999999999999999999\nbot_token = \"xoxb-1\"\n");
  check string "a blank app token" "missing app_token"
    (refusal_of "app_token = \"  \"\nbot_token = \"xoxb-1\"\n");
  check (option string) "a token is trimmed" (Some "xoxb-1")
    (with_temp_toml "app_token = \"xapp-1\"\nbot_token = \" xoxb-1 \"\n" (fun path ->
       match K.read_app_file path with
       | Ok { K.bot_token; _ } -> Some bot_token
       | Error _ -> None));
  check string "not TOML" "invalid" (refusal_of "app_token = [\n");
  let detail =
    with_temp_toml "xoxb-pasted\n" (fun path ->
      match K.read_app_file path with
      | Error (Slack_app.Invalid_file detail) -> detail
      | Ok _ | Error (Slack_app.Missing_token _ | Slack_app.Same_token_as _) -> "unexpected")
  in
  let quotes_the_token =
    List.exists
      (fun start -> String.equal (String.sub detail start 4) "xoxb")
      (List.init (max 0 (String.length detail - 3)) Fun.id)
  in
  check bool "a token alone on a line is not quoted back" false quotes_the_token;
  check bool "the refusal still says where" true (not (String.equal detail "unexpected"))

(* RFC a-keeper-has-its-own-slack-app §3.3 step 1 and §3.7: a file that
   could not be read keeps its refusal, and two files that share either
   token are both refused, each naming the other. *)
let test_app_files_decide_which_apps_start () =
  let module K = Server_slack_keeper_apps in
  let tokens app bot = Ok { K.app_token = app; bot_token = bot } in
  let decisions =
    K.decide ~reservations:[ "saved-a", "A"; "saved-b", "A"; "terra", "B" ]
      [ ("broken", Error (Slack_app.Missing_token Slack_app.Bot_token))
      ; ("garbled", Error (Slack_app.Invalid_file "not TOML"))
      ; ("twin-a", tokens "xapp-twin-a" "xoxb-twin")
      ; ("twin-b", tokens "xapp-twin-b" "xoxb-twin")
      ; ("pair-a", tokens "xapp-pair" "xoxb-pair-a")
      ; ("pair-b", tokens "xapp-pair" "xoxb-pair-b")
      ; ("saved-a", tokens "xapp-saved-a" "xoxb-saved-a")
      ; ("saved-b", tokens "xapp-saved-b" "xoxb-saved-b")
      ; ("terra", tokens "xapp-terra" "xoxb-terra")
      ]
  in
  let label = function
    | K.Starts { K.bot_token; _ } -> "starts with " ^ bot_token
    | K.Refused (Slack_app.Missing_token _) -> "missing token"
    | K.Refused (Slack_app.Invalid_file _) -> "invalid file"
    | K.Refused (Slack_app.Same_token_as { keeper_name }) -> "same token as " ^ keeper_name
  in
  check (list (pair string string)) "each file's entry"
    [ ("broken", "missing token")
    ; ("garbled", "invalid file")
    ; ("twin-a", "same token as twin-b")
    ; ("twin-b", "same token as twin-a")
    ; ("pair-a", "same token as pair-b")
    ; ("pair-b", "same token as pair-a")
    ; ("saved-a", "invalid file")
    ; ("saved-b", "invalid file")
    ; ("terra", "starts with xoxb-terra")
    ]
    (List.map (fun (name, decision) -> (name, label decision)) decisions)

(* RFC a-keeper-has-its-own-slack-app §3.5. A person's channel thread reply
   without a mention is a turn only in a thread the Keeper joined: one this
   bot opened, or one where the Keeper took a turn. Elsewhere it is ambient,
   which still reaches an operator Keeper's queue. *)
let thread_reply ?parent_user_id ?sender_team_id ~thread_ts ts : Gw.slack_event =
  Gw.Message_create { channel_id = "C123"; thread_ts = Some thread_ts; user_id = "U123"
    ; user_name = Some "operator"; text = "이어서 볼게요"; blocks = Slack_block_text.none; ts; parent_user_id
    ; mentioned_user_ids = []; mentions_bot = false; bot_id = None
    ; files = []; conversation = None; team_id = None; sender_team_id; context_entities = [] }

let thread_lanes env sw base ~dispatched =
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name ~idempotency_key ~metadata:_ ~content:_ =
    incr dispatched;
    queued_receipt ~channel ~keeper_name ~idempotency_key in
  let clock = Eio.Stdenv.clock env in
  let reply event =
    G.For_testing.submit_thread_message ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ~team_id:"T123"
      ~bot_user_id:"UBOT" ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock
      ~base_dir:base event in
  let mention event =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ~team_id:"T123" ~bot_user_id:"UBOT"
      ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir:base event in
  reply, mention

let test_personal_keeper_records_ambient_without_waking () =
  with_luna_app @@ fun env sw base ->
  let module Fixture = Masc_test_rbac_fixture in
  Fixture.with_fixture @@ fun fixture ->
  let owner = fixture.worker_user_id and keeper_name = luna_app.keeper_name in
  Fixture.create_person_keeper fixture ~owner ~keeper_id:"keeper-w" ~engine_name:keeper_name;
  ignore (Fixture.register_slack_owner fixture ~app_id:"ALUNA" ~keeper:keeper_name ~owner ~team:"T123" ~user:"U123");
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous) @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  let bot : Slack_app.bot_identity =
    { bot_app_id = "ALUNA"; team_id = luna_app.team_id; bot_user_id = "UBOT"
    ; bot_name = None; team_name = None }
  in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Bot_checked { bot_token = luna_app.bot_token; bot } ];
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) |> Result.get_ok;
  let dispatched = ref 0 in
  let reply, mention = thread_lanes env sw base ~dispatched in
  let event = thread_reply ~sender_team_id:"T123" ~thread_ts:"1710000300.000001" "1710000300.000002" in
  expect_ingress (reply event);
  expect_ingress (reply event);
  check int "one durable observation after redelivery" 1
    (List.length (Keeper_external_attention.load_events ~base_path:base ~keeper_name));
  (match Keeper_chat_store.load_all ~base_dir:base ~keeper_name with
   | [row] -> check (option string) "transcript keeps the verified workspace" (Some "T123")
       row.sender_workspace_id
   | _ -> fail "expected one ambient transcript line");
  check int "no ambient operation" 0 !dispatched;
  check int "no autonomous wake" 0 (List.length (pending_queue base));
  expect_ingress (mention (slack_message ~sender_team_id:"T123" ~ts:"1710000302.000001" ()));
  check int "explicit owner mention still starts a turn" 1 !dispatched;
  List.iter (fun app_id ->
      ignore (Fixture.register_slack_owner fixture ~app_id ~keeper:keeper_name ~owner ~team:"T123" ~user:"U123"))
    [ "AREPLACEMENT"; "ALUNA" ];
  check bool "old personal observation cannot be readmitted after A-B-A" true
    (reply event = Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed));
  check int "no new transcript row on the stale retry" 1
    (List.length (Keeper_chat_store.load_all ~base_dir:base ~keeper_name));
  check int "no stale turn" 1 !dispatched

let test_a_thread_reply_is_a_turn_only_in_a_joined_thread () =
  with_luna_app @@ fun env sw base ->
  let dispatched = ref 0 in
  let reply, mention = thread_lanes env sw base ~dispatched in
  expect_ingress (reply (thread_reply ~thread_ts:"1710000300.000001" "1710000300.000002"));
  check int "a thread the Keeper never joined is ambient" 0 !dispatched;
  check int "the ambient reply reaches the queue" 1 (List.length (pending_queue base));
  expect_ingress
    (reply (thread_reply ~parent_user_id:"UBOT" ~thread_ts:"1710000301.000001" "1710000301.000002"));
  check int "a thread this bot opened is a turn" 1 !dispatched;
  expect_ingress (mention (slack_message ~ts:"1710000302.000001" ()));
  check int "a mention starts a turn" 2 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000302.000001" "1710000302.000002"));
  check int "the thread under that turn is joined" 3 !dispatched

(* RFC a-keeper-has-its-own-slack-app §3.5: in a thread the Keeper joined, a
   reply that mentions another open app's bot is for that app's Keeper; for
   this one it is ambient. *)
let test_a_reply_to_another_apps_bot_is_ambient () =
  with_luna_app @@ fun env sw base ->
  Slack_apps.set_keeper_apps ~folder_problems:[] [ ("terra", Slack_apps.Starting { bot_token = "xoxb-terra" }) ];
  Fun.protect ~finally:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) @@ fun () ->
  let other_bot = { Slack_app.bot_user_id = "UTERRA"; team_id = "T123"; bot_app_id = "ATERRA"; bot_name = None; team_name = None } in
  (match Slack_apps.claim_keeper_hello ~keeper_name:"terra" ~bot:other_bot ~app_id:(Some "ATERRA") with
   | Ok () -> ()
   | Error _ -> fail "the other Keeper's app did not open");
  let dispatched = ref 0 in
  let reply, _mention = thread_lanes env sw base ~dispatched in
  let to_other : Gw.slack_event =
    Gw.Message_create { channel_id = "C123"; thread_ts = Some "1710000700.000001"; user_id = "U123"
      ; user_name = Some "operator"; text = "<@UTERRA> 봐 주세요"; blocks = Slack_block_text.none; ts = "1710000700.000002"
      ; parent_user_id = Some "UBOT"; mentioned_user_ids = [ "UTERRA" ]; mentions_bot = false
      ; bot_id = None; files = []; conversation = None; team_id = None; sender_team_id = None
      ; context_entities = [] } in
  expect_ingress (reply to_other);
  check int "a reply to the other app's bot starts no turn here" 0 !dispatched;
  check int "it still wakes this Keeper" 1 (List.length (pending_queue base));
  expect_ingress
    (reply (thread_reply ~parent_user_id:"UBOT" ~thread_ts:"1710000700.000001" "1710000700.000003"));
  check int "a reply that mentions no bot is still a turn" 1 !dispatched

(* A mention the gate drops as too long still leaves its triggered row, so the
   thread is joined in this process as it would be after a restart. *)
let test_a_dropped_mention_still_joins_its_thread () =
  with_luna_app @@ fun env sw base ->
  let dispatched = ref 0 in
  let reply, mention = thread_lanes env sw base ~dispatched in
  (* Loads the table, so the last answer comes from it and not the log. *)
  expect_ingress (reply (thread_reply ~thread_ts:"1710000600.000001" "1710000600.000002"));
  let long_mention : Gw.slack_event =
    Gw.Message_create { channel_id = "C123"; thread_ts = None; user_id = "U123"
      ; user_name = Some "operator"; text = String.make 64 'x'; blocks = Slack_block_text.none; ts = "1710000601.000001"
      ; parent_user_id = None; mentioned_user_ids = [ "UBOT" ]; mentions_bot = true
      ; bot_id = None; files = []; conversation = None; team_id = None; sender_team_id = None
      ; context_entities = [] } in
  (match with_env "MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH" "32" (fun () -> mention long_mention) with
   | Ok (Gw.Intentionally_ignored Gw.Oversized_message) -> ()
   | Ok _ | Error _ -> fail "a mention over the limit is dropped");
  check int "the dropped mention started no turn" 0 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000601.000001" "1710000601.000002"));
  check int "its thread is joined all the same" 1 !dispatched

let test_a_joined_thread_is_read_back_from_the_attention_log () =
  with_luna_app @@ fun env sw base ->
  let record ?thread_ts ~route ~urgency ts =
    G.For_testing.record_external_attention ~base_dir:base ~keeper_name:"luna"
      ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts ~ts
      ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
      ~mentions_bot:true ~route ~urgency
    |> expect_value |> ignore in
  (* Rows a previous process wrote; this process has seen no turn. *)
  record ~route:"triggered" ~urgency:Keeper_external_attention.Mention "1710000400.000001";
  record ~route:"ambient" ~urgency:Keeper_external_attention.Ambient "1710000401.000001";
  (* A mention made inside a thread: its root is the thread, not itself. *)
  record ~thread_ts:"1710000402.000001" ~route:"triggered" ~urgency:Keeper_external_attention.Mention
    "1710000402.000005";
  let dispatched = ref 0 in
  let reply, _ = thread_lanes env sw base ~dispatched in
  expect_ingress (reply (thread_reply ~thread_ts:"1710000400.000001" "1710000400.000002"));
  check int "a thread with a recorded turn is a turn" 1 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000401.000001" "1710000401.000002"));
  check int "a thread with only ambient rows is not joined" 1 !dispatched;
  expect_ingress (reply (thread_reply ~thread_ts:"1710000402.000001" "1710000402.000006"));
  check int "a mention inside a thread joins that thread" 2 !dispatched

let test_an_unreadable_attention_log_withholds_the_thread_ack () =
  with_luna_app @@ fun env sw base ->
  let _ = G.For_testing.record_external_attention ~base_dir:base ~keeper_name:"luna"
    ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
    ~ts:"1710000500.000001" ~user_id:"U123" ~user_name:(Some "operator") ~content:"wake the keeper"
    ~mentions_bot:true ~route:"triggered" ~urgency:Keeper_external_attention.Mention |> expect_value in
  let path = Keeper_external_attention.attention_path ~base_path:base ~keeper_name:"luna" in
  Fs_compat.save_file path (Fs_compat.load_file path ^ "{invalid-complete-row}\n");
  let log_before = Fs_compat.load_file path in
  let dispatched = ref 0 in
  let reply, _ = thread_lanes env sw base ~dispatched in
  let acks = ref [] in
  (match Slack_socket_client.For_testing.deliver ~admit:reply
    ~send_ack:(fun id -> acks := id :: !acks)
    { envelope_id = Some "envelope-thread"
    ; event = thread_reply ~thread_ts:"1710000500.000001" "1710000500.000002" } with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "an unreadable attention log decided the thread");
  check (list string) "no ACK" [] !acks;
  check int "no turn" 0 !dispatched;
  (* Either lane would append its own row before refusing; the refusal comes
     before both. *)
  check string "the log is left as it was" log_before (Fs_compat.load_file path);
  check int "no ambient admission" 0 (List.length (pending_queue base))

(* #28401: the workspace calls the bot "KinoBot", and the app is luna's. A
   Keeper that read "@KinoBot 듄" took it for another bot and refused the
   turn. The bot's own mention -- bare or with Slack's label -- reads as the
   app's Keeper on both lanes; other people keep their names, and without a
   known bot id every mention renders as before. *)
let test_own_bot_mention_reads_as_its_keeper () =
  with_luna_app @@ fun env sw base ->
  let directory =
    Slack_user_directory.create
      ~success_ttl_sec:3600.0 ~failure_ttl_sec:300.0
      ~fetch:(fun ~user_id ->
        let named display_name =
          Ok { Slack_rest_client.user_id; name = None; real_name = None
             ; display_name = Some display_name; team_id = None; is_bot = Some false } in
        match user_id with
        | "UBOT" -> named "KinoBot"
        | "U999" -> named "Vincent"
        | _ -> Error (Slack_rest_client.refusal_of_code "user_not_found"))
      ~now:(fun () -> 0.0) ()
  in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let delivered = ref [] in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name ~idempotency_key ~metadata:_ ~content =
    delivered := content :: !delivered;
    queued_receipt ~channel ~keeper_name ~idempotency_key in
  let clock = Eio.Stdenv.clock env in
  let triggered ?bot_user_id event =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ())
      ~user_directory:directory ?bot_user_id ingress
      ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir:base event
    |> expect_ingress in
  let text = "<@UBOT> 듄 <@UBOT|KinoBot> <@U999>" in
  let message ts : Gw.slack_event =
    Gw.Message_create { channel_id = "C123"; thread_ts = None; user_id = "U123"
      ; user_name = Some "operator"; text; blocks = Slack_block_text.none; ts; parent_user_id = None
      ; mentioned_user_ids = [ "UBOT"; "U999" ]; mentions_bot = true; bot_id = None
      ; files = []; conversation = None; team_id = None; sender_team_id = None; context_entities = [] } in
  triggered ~bot_user_id:"UBOT" (message "1710000010.000001");
  triggered ~bot_user_id:"UBOT"
    (Gw.App_mention { channel_id = "C123"; thread_ts = None; user_id = "U123"; user_name = None; text
      ; blocks = Slack_block_text.none
      ; ts = "1710000010.000002"; bot_id = None; files = []; team_id = None; sender_team_id = None });
  triggered (message "1710000010.000003");
  check (list string) "the Keeper reads its own mention as itself"
    [ "@luna 듄 @luna @Vincent"; "@luna 듄 @luna @Vincent"
    ; "@KinoBot 듄 @KinoBot @Vincent" ]
    (List.rev !delivered);
  let with_table ~event_type ~ts =
    let payload =
      `Assoc [ "channel", `String "C123"; "user", `String "U123"; "ts", `String ts;
               "text", `String "notification";
               "blocks", Yojson.Safe.from_string
                 {|[{"type":"section","text":{"type":"mrkdwn","text":"&lt;summary&gt;"}},
                   {"type":"data_table","caption":"<@U999>","rows":[[{"type":"raw_text","text":"A"}],
                     [{"type":"raw_text","text":"<test>"}]]},
                   {"type":"table","rows":[[{"type":"raw_text","text":"private"}],
                     [{"type":"raw_text","text":"masc-link-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]]}]|} ] in
    match Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:None ~event_type ~payload with
    | Ok event -> event
    | Error detail -> fail detail in
  let expected = {wire|<summary>

<@U999>

| A |
| --- |
| \<test\> ||wire} in
  List.iter (fun (event_type, ts) ->
    triggered ~bot_user_id:"UBOT" (with_table ~event_type ~ts);
    check string "wire rendering leaves table data intact" expected (List.hd !delivered))
    ["message", "1710000010.000005"; "app_mention", "1710000010.000006"];
  let record_ambient event = expect_ingress
    (G.For_testing.submit_ambient_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~user_directory:directory
       ~bot_user_id:"UBOT" ingress
       ~dispatch_for_delivery:(fun _ -> fail "ambient work must not dispatch")
       ~clock ~base_dir:base event) in
  record_ambient (message "1710000010.000004");
  record_ambient (with_table ~event_type:"message" ~ts:"1710000010.000007");
  let ambient =
    Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"
    |> List.filter_map (fun (Keeper_external_attention.Recorded item) ->
         match item.Keeper_external_attention.external_message with
         | Some { Keeper_external_attention.message_id = ("1710000010.000004" | "1710000010.000007"); _ } ->
           Some item.Keeper_external_attention.content_preview
         | Some _ | None -> None)
  in
  check (list string) "the ambient record reads it the same way"
    [ "@luna 듄 @luna @Vincent"; expected ] ambient

(* A mention [users.info] does not name reads by the name seen before, and a
   group by the handle [usergroups.list] gave: the record keeps what is
   written here. *)
let test_ambient_mentions_read_by_names_seen_before () =
  with_luna_app @@ fun env sw base ->
  Keeper_connector_names.remember ~base_dir:base ~connector:State.channel
    ~scope:Keeper_connector_names.Person ~id:"U999" ~name:"Ada" ();
  let learn body =
    Keeper_slack_usergroup_names.learn ~base_dir:base ~keeper_name:"luna"
      ~fetch:(fun () -> Slack_rest_client.parse_usergroups_list_response ~status:200 ~body)
  in
  learn {|{"ok":true,"usergroups":[{"id":"S999","handle":"fe-crew","name":"FE"}]}|};
  learn {|{"ok":false,"error":"missing_scope"}|};
  let directory =
    Slack_user_directory.create ~success_ttl_sec:3600. ~failure_ttl_sec:300.
      ~fetch:(fun ~user_id:_ -> Error (Slack_rest_client.refusal_of_code "ratelimited"))
      ~now:(fun () -> 0.) ()
  in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  expect_ingress
    (G.For_testing.submit_ambient_event ~context_cache:(fresh_context_cache ())
       ~app:luna_app ~team_id:"T123" ~user_directory:directory ingress
       ~dispatch_for_delivery:(fun _ -> fail "ambient work must not dispatch")
       ~clock:(Eio.Stdenv.clock env) ~base_dir:base
       (Gw.Message_create
          { channel_id = "C123"; thread_ts = None; user_id = "U123"
          ; user_name = Some "operator"; text = "<@U999> <!subteam^S999> <@U111>"
          ; blocks = Slack_block_text.none; ts = "1710000011.000001"; parent_user_id = None
          ; mentioned_user_ids = [ "U999"; "U111" ]; mentions_bot = false; bot_id = None
          ; files = []; conversation = None; team_id = None; sender_team_id = None
          ; context_entities = [] }));
  check (list string) "stored name, group handle, and an unknown id as written"
    [ "@Ada @fe-crew <@U111>" ]
    (Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"
     |> List.map (fun (Keeper_external_attention.Recorded item) ->
          item.Keeper_external_attention.content_preview))

(* RFC a-slack-app-is-one-keepers-agent §3.1-3.2: every person's DM with the
   app is its own channel. The app is one Keeper's, so every DM with it is
   that Keeper's: the message starts a turn without a mention, and its
   attention row says it was addressed to the Keeper. Driven through
   [submit_event], the handler that picks the urgency. The workspace is the
   one the event's own wrapper names; no [auth.test] team is passed, as
   after a failed startup call. *)
let direct_message ?(conversation = Gw.Direct_message) ~team_id ~channel_id ~ts ()
  : Gw.slack_event =
  Gw.Message_create { channel_id; thread_ts = None; user_id = "U123"
    ; user_name = Some "operator"; text = "오늘 일정 알려줘"; blocks = Slack_block_text.none; ts
    ; parent_user_id = None; mentioned_user_ids = []
    ; mentions_bot = false; bot_id = None; files = []
    ; conversation = Some conversation
    ; team_id = Some team_id; sender_team_id = None; context_entities = [] }

let recording_dispatch () =
  let dispatched = ref [] in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata:_ ~content:_ =
    dispatched := keeper_name :: !dispatched;
    queued_receipt ~channel ~keeper_name ~idempotency_key in
  dispatch, fun () -> List.rev !dispatched

let submit_direct_message ?conversation env sw base ~team_id ~channel_id ~ts =
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch, dispatched = recording_dispatch () in
  let receipt =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env)
      ~base_dir:base (direct_message ?conversation ~team_id ~channel_id ~ts ()) in
  receipt, dispatched ()

let attention_urgencies base ~keeper_name =
  Keeper_external_attention.load_events ~base_path:base ~keeper_name
  |> List.map (fun (Keeper_external_attention.Recorded item) ->
       Keeper_external_attention.urgency_to_string
         item.Keeper_external_attention.urgency)

let check_activity_team ~base_path ~keeper ~team_id ~room =
  let readers = Option.to_list (External_activity.keeper keeper) in
  match External_activity.page ~base_path ~readers ~before:None with
  | Error _ -> fail "could not read Slack activity"
  | Ok page ->
      let open Yojson.Safe.Util in
      match External_activity_message.enrich_page ~base_path page |> member "entries" |> to_list with
      | [row] ->
          check string "the event's workspace is visible" team_id (row |> member "tenant_id" |> to_string);
          let message = member "message" row in
          check (pair string string) "the row shows its own message whatever workspace the gateway knew"
            ("operator", "오늘 일정 알려줘")
            (message |> member "author" |> to_string, message |> member "text" |> to_string);
          check bool "no DM or channel address in activity" true
            (member "channel_id" row = `Null);
          check (option string) "the conversation shows by its written-down name" (Some room)
            (row |> member "label" |> to_string_option)
      | _ -> fail "expected a single Slack receipt"

(* The Keeper reads a "[file]" line per file. The timeline shows the files
   themselves, so both lanes also record what was written without those lines. *)
let test_both_lanes_record_the_files_of_a_message () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let message ts =
    slack_message ~ts
      ~files:
        [ { Gw.if_id = "F_PDF"; if_name = Some "guide.pdf"
          ; if_mimetype = Some "application/pdf"; if_size = Some 40
          ; if_permalink = None; if_access = Some Gw.Visible
          ; if_url_private = None; if_url_private_download = None; if_preview_url = None } ]
      ()
  in
  let dispatch, _ = recording_dispatch () in
  expect_ingress
    (G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ())
       ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir:base
       (message "1710000020.000001"));
  expect_ingress
    (G.For_testing.submit_ambient_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~team_id:"T123" ingress
       ~dispatch_for_delivery:(fun _ -> fail "ambient work must not dispatch")
       ~clock ~base_dir:base (message "1710000020.000002"));
  let recorded =
    Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"
    |> List.map (fun (Keeper_external_attention.Recorded item) ->
         ( Keeper_external_attention.activity_text item
         , Option.map
             (List.map (fun (file : Keeper_external_attention.attachment) ->
                file.name, file.bytes))
             item.Keeper_external_attention.attachments ))
  in
  let written = "wake the keeper", Some [ Some "guide.pdf", Some 40 ] in
  check
    (list (pair string (option (list (pair (option string) (option int))))))
    "a mention and an ambient message keep the text and the file apart"
    [ written; written ] recorded

let test_only_authored_mentions_survive_enrichment_and_retry () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let dispatch, _ = recording_dispatch () in
  let names ids = List.map Keeper_identity.Keeper_id.to_string ids in
  let captures = ref [] in
  let dispatch_for_delivery (d : Gate_keeper_backend.connector_delivery) =
    (match d.mention_source with
     | Recorded_mentions ids -> captures := names ids :: !captures
     | Message_body -> fail "Slack must reuse the original mention decision");
    dispatch
  in
  let trigger = G.For_testing.submit_event ~context_cache:(fresh_context_cache ())
      ~app:luna_app ~team_id:"T123" ~deliver:(fun () -> ()) ingress
      ~dispatch_for_delivery ~clock ~base_dir:base in
  let file =
    { Gw.if_id = "F_PDF"; if_name = Some "@filename"
    ; if_mimetype = Some "application/pdf"; if_size = Some 40
    ; if_permalink = None; if_access = Some Gw.Visible
    ; if_url_private = None; if_url_private_download = None; if_preview_url = None }
  in
  let blocks =
    Slack_block_text.of_message
      (Yojson.Safe.from_string
         {|{"blocks":[{"type":"section","text":{"type":"plain_text","text":"차트 값 @caption"}}]}|})
  in
  let message ~ts text = slack_message ~ts ~text ~blocks ~files:[file] () in
  let first = message ~ts:"1710000020.000101" in
  expect_ingress (trigger (first "안녕 @teammate"));
  expect_ingress (trigger (first "retry @someone"));
  check (list (list string)) "the retry cannot change who was addressed"
    [ ["teammate"]; ["teammate"] ] !captures;
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  expect_ingress (ambient (message ~ts:"1710000020.000102" "안녕 @teammate"));
  expect_ingress (ambient (message ~ts:"1710000020.000103" ""));
  let rows = Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" in
  check (list (list string)) "captions and filenames can never create a mention"
    [ ["teammate"]; [] ] (List.map (fun row -> names row.Keeper_chat_store.mentions) rows);
  List.iter (fun (row : Keeper_chat_store.chat_message) ->
    check bool "the caption remains readable" true
      (String_util.contains_substring row.content "@caption")) rows

let test_ambient_workspace_does_not_rewrite_attention () =
  with_luna_app @@ fun env sw base ->
  let event = direct_message ~conversation:Gw.Public_channel ~channel_id:"C123"
    ~team_id:"T111" ~ts:"1710000099.000001" () in
  expect_ingress (ambient_admit env sw base ~team_id:"T222" event);
  check_activity_team ~base_path:base ~keeper:"luna" ~team_id:"T111" ~room:"general";
  match Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna" with
  | [Keeper_external_attention.Recorded
       {conversation = {surface = Slack {team_id; _}; _}; _}] ->
      check (option string) "durable gateway identity is unchanged" (Some "T222") team_id
  | _ -> fail "expected one stored Slack item"

let test_a_direct_message_reaches_the_apps_keeper () =
  with_luna_app @@ fun env sw base ->
  let receipt, dispatched =
    submit_direct_message env sw base ~team_id:"T123" ~channel_id:"D777"
      ~ts:"1710000020.000001" in
  expect_ingress receipt;
  check (list string) "the app's Keeper takes the turn" [ "luna" ] dispatched;
  check_activity_team ~base_path:base ~keeper:"luna" ~team_id:"T123" ~room:"dm-operator";
  let receipt, dispatched =
    submit_direct_message ~conversation:Gw.App_home_messages env sw base ~team_id:"T123"
      ~channel_id:"D777" ~ts:"1710000020.000002" in
  expect_ingress receipt;
  check (list string) "the Messages tab reaches the app's Keeper" [ "luna" ] dispatched;
  check (list string) "both direct surfaces have direct attention without a mention"
    [ "direct_message"; "direct_message" ] (attention_urgencies base ~keeper_name:"luna")

(* RFC a-slack-app-is-one-keepers-agent §3.1 (layer 2b): a turn a DM
   started posts back into that DM with [keeper_surface_post]. Driven from
   [submit_event]: the delivery's continuation is what the turn carries to
   the post. A channel's turn posts back into its channel, and a Keeper
   whose app is closed posts nowhere. *)
let test_a_dms_turn_posts_back_into_its_dm () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatch, _ = recording_dispatch () in
  let continuations = ref [] in
  let submit event =
    expect_ingress
      (G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ingress
         ~dispatch_for_delivery:(fun (delivery : Gate_keeper_backend.connector_delivery) ->
           continuations := delivery.continuation_channel :: !continuations;
           dispatch)
         ~clock:(Eio.Stdenv.clock env) ~base_dir:base event)
  in
  submit (direct_message ~team_id:"T123" ~channel_id:"D777" ~ts:"1710000022.000001" ());
  submit
    (direct_message ~conversation:Gw.Public_channel ~team_id:"T123" ~channel_id:"C123"
       ~ts:"1710000022.000002" ());
  let dm_turn, channel_turn =
    match List.rev !continuations with
    | [ dm_turn; channel_turn ] -> dm_turn, channel_turn
    | _ -> fail "expected one delivery per message"
  in
  let open_app = Channel_gate_slack_state.Through_own_app { team_id = "T123" } in
  let post_target ?(slack_reach = open_app) continuation_channel =
    match
      Keeper_surface_post.resolve_target ~surface:"slack" ~channel_id:None
        ~continuation_channel ~slack_reach ()
    with
    | Ok (Keeper_surface_post.To_slack { channel_id; _ }) -> Ok channel_id
    | Ok Keeper_surface_post.(To_native _ | To_dashboard | To_discord _) ->
      Error "not a Slack target"
    | Error message -> Error message
  in
  check (result string string) "the DM's turn posts back into the DM" (Ok "D777")
    (post_target dm_turn);
  check (result string string) "the channel's turn posts back into its channel" (Ok "C123")
    (post_target channel_turn);
  check bool "a closed app posts nowhere" true
    (Result.is_error
       (post_target
          ~slack_reach:
            (Channel_gate_slack_state.Unreachable
               (Slack_app.App_closed Slack_app.Gateway_unavailable))
          dm_turn))

(* RFC a-keeper-has-its-own-slack-app §3.6: a Keeper with its own open Slack
   app posts to any channel or past DM by id, refuses channel names, and
   fails closed while verifying or closed. *)
let test_own_app_keeper_posts_by_id_and_refuses_names () =
  let own_reach = Channel_gate_slack_state.Through_own_app { team_id = "T999" } in
  let post ?channel_id ?continuation_channel slack_reach =
    match
      Keeper_surface_post.resolve_target ~surface:"slack" ~channel_id
        ?continuation_channel ~slack_reach ()
    with
    | Ok (Keeper_surface_post.To_slack { channel_id; _ }) -> Ok channel_id
    | Ok Keeper_surface_post.(To_native _ | To_dashboard | To_discord _) ->
      Error "not a Slack target"
    | Error message -> Error message
  in
  check (result string string) "own app posts to any past DM by id" (Ok "D888")
    (post ~channel_id:"D888" own_reach);
  check (result string string) "own app posts to any channel by id" (Ok "C999")
    (post ~channel_id:"C999" own_reach);
  check bool "own app refuses channel name with hash" true
    (Result.is_error (post ~channel_id:"#general" own_reach));
  check bool "own app refuses bare channel name" true
    (Result.is_error (post ~channel_id:"general" own_reach));
  check bool "own app requires channel_id without Slack continuation" true
    (Result.is_error (post own_reach));
  check bool "verifying own app refuses post" true
    (Result.is_error
       (post ~channel_id:"D888"
          (Channel_gate_slack_state.Unreachable Slack_app.App_verifying)))

let test_viewing_context_metadata_and_observational_agent_events () =
  with_luna_app @@ fun env sw base ->
  let context_cache = Slack_context_cache.create ~max_entries:16 () in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let seen_metadata = ref [] in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata ~content:_ =
    seen_metadata := metadata :: !seen_metadata;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let submit ev =
    G.For_testing.submit_event ~app:luna_app ~deliver:(fun () -> ())
      ~context_cache ingress
      ~dispatch_for_delivery:(fun _ -> dispatch)
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base ev
  in
  let dm_with_context =
    Gw.Message_create
      { channel_id = "D777"; thread_ts = None; user_id = "U123"
      ; user_name = Some "operator"; text = "이 채널 봐줘"; blocks = Slack_block_text.none; ts = "1710000033.000001"
      ; parent_user_id = None; mentioned_user_ids = []
      ; mentions_bot = false; bot_id = None; files = []
      ; conversation = Some Gw.Direct_message; team_id = Some "T123"; sender_team_id = None
      ; context_entities =
          [ Gw.Channel_context { channel_id = "C999"; team_id = Some "T123" } ]
      }
  in
  expect_ingress (submit dm_with_context);
  (match !seen_metadata with
   | [ metadata ] ->
     check (option string) "viewing context propagated to slack metadata"
       (Some "channel:C999(team:T123)")
       (List.assoc_opt "slack.viewing_context" metadata);
     check (option string) "viewing context propagated to connector-neutral metadata"
       (Some "channel:C999(team:T123)")
       (List.assoc_opt "viewing_context" metadata);
     (match Gate_keeper_backend.surface_context_for_metadata ~channel:"slack" metadata with
      | Some surface_ctx ->
        (match Keeper_turn.surface_context_to_instructions surface_ctx with
         | Some text ->
           check bool "surface_context renders viewing context into Keeper instructions" true
             (let needle = "channel:C999(team:T123)" in
              let nlen = String.length needle in
              let hlen = String.length text in
              let rec scan i =
                if i + nlen > hlen then false
                else if String.sub text i nlen = needle then true
                else scan (i + 1)
              in
              scan 0)
         | None -> fail "expected Keeper_turn.surface_context_to_instructions output")
      | None -> fail "expected Gate_keeper_backend.surface_context_for_metadata output")
   | _ -> fail "expected one dispatch with viewing context");
  List.iter
    (fun (name, ev) ->
       match submit ev with
       | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
       | Ok _ | Error _ -> fail (name ^ " must be ACKed as Observational_event"))
    [ ( "app_home_opened"
      , Gw.App_home_opened
          { channel_id = "D777"; user_id = "U123"; tab = "messages"
          ; context_entities = []; team_id = Some "T123" } )
    ; ( "app_context_changed"
      , Gw.App_context_changed
          { user_id = None
          ; context_entities =
              [ Gw.Channel_context { channel_id = "C999"; team_id = Some "T123" } ]
          ; team_id = Some "T123" } )
    ; ( "agent_session_title_changed"
      , Gw.Agent_session_title_changed
          { channel_id = "D777"; thread_ts = "1710000033.000001"
          ; title = "채널 검토"; team_id = Some "T123" } )
    ]

let test_viewing_context_cache_populated_and_consulted_on_inbound () =
  with_luna_app @@ fun env sw base ->
  let context_cache = Slack_context_cache.create ~max_entries:16 () in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let latest_metadata = ref None in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata ~content:_ =
    latest_metadata := Some metadata;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let submit ev =
    G.For_testing.submit_event ~app:luna_app ~deliver:(fun () -> ())
      ~context_cache ingress
      ~dispatch_for_delivery:(fun _ -> dispatch)
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base ev
  in
  let expect_observed label ev =
    match submit ev with
    | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
    | Ok _ | Error _ -> fail (label ^ " must ACK as Observational_event")
  in
  let send_dm ~user_id ~ts ?(sender_team_id = Some "T123") ?(context_entities = []) () =
    latest_metadata := None;
    expect_ingress
      (submit
         (Gw.Message_create
            { channel_id = "D777"; thread_ts = None; user_id
            ; user_name = Some "operator"; text = "확인해줘"; blocks = Slack_block_text.none; ts
            ; parent_user_id = None; mentioned_user_ids = []
            ; mentions_bot = false; bot_id = None; files = []
            ; conversation = Some Gw.Direct_message; team_id = Some "T123"; sender_team_id
            ; context_entities
            }));
    match !latest_metadata with
    | Some metadata -> metadata
    | None -> fail "expected dispatch metadata"
  in
  expect_observed "unattributed app_context_changed"
    (Gw.App_context_changed
       { user_id = None
       ; context_entities = [ Gw.Channel_context { channel_id = "C111"; team_id = Some "T123" } ]
       ; team_id = Some "T123"
       });
  let m1 = send_dm ~user_id:"U123" ~ts:"1710000040.000001" () in
  check (option string) "unattributed viewing_context is omitted"
    None (List.assoc_opt "viewing_context" m1);
  check (option string) "unattributed slack.viewing_context is omitted"
    None (List.assoc_opt "slack.viewing_context" m1);
  expect_observed "app_home_opened updates per-user cache"
    (Gw.App_home_opened
       { channel_id = "D777"; user_id = "U123"; tab = "messages"
       ; context_entities = [ Gw.Channel_context { channel_id = "C222"; team_id = Some "T123" } ]
       ; team_id = Some "T123"
       });
  let m2 = send_dm ~user_id:"U123" ~ts:"1710000040.000002" () in
  check (option string) "matching user receives their own context"
    (Some "channel:C222(team:T123)") (List.assoc_opt "viewing_context" m2);
  expect_observed "app_home_opened on home tab preserves cached viewing context"
    (Gw.App_home_opened
       { channel_id = "D777"; user_id = "U123"; tab = "home"
       ; context_entities = []; team_id = Some "T123"
       });
  let m2_after_home = send_dm ~user_id:"U123" ~ts:"1710000040.000025" () in
  check (option string) "home tab with empty entities does not wipe user viewing_context"
    (Some "channel:C222(team:T123)") (List.assoc_opt "viewing_context" m2_after_home);
  latest_metadata := None;
  expect_ingress
    (submit
       (Gw.Message_create
          { channel_id = "C123"; thread_ts = None; user_id = "U123"
          ; user_name = Some "operator"; text = "공개 채널 질문"; blocks = Slack_block_text.none; ts = "1710000040.000026"
          ; parent_user_id = None; mentioned_user_ids = [ "UBOT" ]
          ; mentions_bot = true; bot_id = None; files = []
          ; conversation = Some Gw.Public_channel; team_id = Some "T123"; sender_team_id = None
          ; context_entities = []
          }));
  let pub_meta =
    match !latest_metadata with
    | Some metadata -> metadata
    | None -> fail "expected public channel dispatch metadata"
  in
  check (option string) "public channel message never inherits cached DM viewing_context"
    None (List.assoc_opt "viewing_context" pub_meta);
  check (option string) "public channel message never inherits cached slack.viewing_context"
    None (List.assoc_opt "slack.viewing_context" pub_meta);
  let m3 = send_dm ~user_id:"U999" ~ts:"1710000040.000003" () in
  check (option string) "another user has no viewing context"
    None (List.assoc_opt "viewing_context" m3);
  let other_team =
    send_dm ~user_id:"U123" ~sender_team_id:(Some "T456") ~ts:"1710000040.000027" ()
  in
  check (option string) "the app's workspace cannot substitute for the sender's"
    None (List.assoc_opt "viewing_context" other_team);
  let m4 =
    send_dm ~user_id:"U123" ~ts:"1710000040.000004"
      ~context_entities:[ Gw.Channel_context { channel_id = "C333"; team_id = Some "T123" } ]
      ()
  in
  check (option string) "explicit message context_entities overrides cache"
    (Some "channel:C333(team:T123)") (List.assoc_opt "viewing_context" m4);
  expect_observed "empty user app_context_changed clears user slot"
    (Gw.App_context_changed { user_id = Some "U123"; context_entities = []; team_id = Some "T123" });
  let m5 = send_dm ~user_id:"U123" ~ts:"1710000040.000005" () in
  check (option string) "cleared cache emits no viewing_context" None
    (List.assoc_opt "viewing_context" m5)

(* RFC a-slack-app-is-one-keepers-agent §3.3: the stop button of an agent
   session stops that thread's work and nothing else. Driven through
   [submit_event] with the event Slack sends, against real Owners whose
   queues hold the work: [sol]'s app receives a DM, [luna]'s the channel
   C123. Nothing runs ([operation_runner:None]), so the work stays queued
   and the stop cancels it. *)
let sol_app : G.gateway_app = { G.keeper_name = "sol"; team_id = "T123"; bot_token = "xoxb-sol" }

let with_slack_owner_config ?operation_runner f =
  with_temp_base @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let requested = Env_config_core.base_path () in
  Fs_compat.mkdir_p requested;
  Eio.Switch.on_release sw (fun () -> rm_rf requested);
  (* [default_config] moves the base-path variable to the resolved path, so
     the channel names are written after it, where the gateway reads them. *)
  let config = Workspace_core.default_config requested in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  (match Keeper_owner_registry.install_from_store ~sw ~operation_runner config with
   | Ok _ -> ()
   | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
  let base = config.Workspace_utils_backend_setup.base_path in
  List.iter
    (fun keeper_name ->
       match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ]) with
       | Error detail -> fail detail
       | Ok meta ->
         Keeper_owner_registry.create_meta ~base_path:base meta
         |> Result.map_error Keeper_owner_registry.command_error_to_string
         |> expect_value |> ignore)
    [ "sol"; "luna" ];
  remember_test_channels ~base_dir:base;
  f env sw base config

let with_slack_owners f =
  with_slack_owner_config (fun env sw base _config -> f env sw base)

(* The continuation and the surface name the same channel and thread: the
   payload refuses a Slack operation whose two differ. *)
let queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts ~continuation
    ~posted_at =
  let source =
    Keeper_chat_operation_payload.source_to_json ~submitted_by:"slack-user"
      ~thread_id:("keeper:" ^ keeper_name) ~continuation_channel:continuation
      ~surface:(Surface_ref.Slack
                  { team_id = Some "T123"; channel_id; channel_name = None
                  ; thread_ts = Some thread_ts })
      ~channel:"slack" ~channel_user_id:user_id ~channel_user_name:"operator"
      ~channel_workspace_id:"T123" ~conversation_id:None
      ~external_message_id:(Some posted_at) ~workspace_id:(Some "T123")
      ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> expect_value
  in
  let input =
    Keeper_chat_operation_payload.input_to_json ~message:"오늘 일정 알려줘"
      ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments:[]
  in
  let operation_id = Keeper_chat_operation.Operation_id.of_string id |> expect_value in
  Keeper_owner_registry.submit_operation ~base_path:base ~keeper_name ~operation_id
    ~source ~input
  |> Result.map_error Keeper_owner_registry.command_error_to_string
  |> expect_value |> ignore

let queued_ids base ~keeper_name =
  Keeper_owner_registry.list_queued_operations ~base_path:base ~keeper_name
    ~after_sequence:None ~limit:10
  |> Result.map_error Keeper_owner_registry.command_error_to_string
  |> expect_value
  |> List.map (fun (operation : Keeper_chat_operation.t) ->
       Keeper_chat_operation.Operation_id.to_string operation.operation_id)

(* The retry is an ambient event under the actual trigger policy. The
   Owner compares the full source and input, including the DM workspace,
   original file and context. A matching operation key alone is insufficient. *)
let test_a_recovered_direct_message_stays_a_direct_message () =
  with_slack_owner_config @@ fun env sw base config ->
  let module Payload = Keeper_chat_operation_payload in
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let context_cache = fresh_context_cache () in
  let ts = "1710000021.000001" and channel_id = "D777" in
  let writer = Some "T123" in
  let set_context channel_id =
    Slack_context_cache.update context_cache ~keeper_name:"luna" ~team_id:writer ~user_id:"U123"
      [ Gw.Channel_context { channel_id; team_id = writer } ]
  in
  let file =
    { Gw.if_id = "F0123ABCD"; if_name = Some "guide.pdf"; if_mimetype = Some "application/pdf"
    ; if_size = Some 40; if_permalink = None; if_access = Some Gw.Visible
    ; if_url_private = Some "https://files.slack.com/files-pri/T123-F0123ABCD/guide.pdf"
    ; if_url_private_download = None; if_preview_url = None }
  in
  let message ?(user_id = "U123") ?(sender_team_id = writer) ?(team_id = Some "T123")
      ?conversation ?(files = []) ?(text = "") ?(context_entities = []) () =
    Gw.Message_create
      { channel_id; thread_ts = None; user_id; user_name = Some "operator"; text; blocks = Slack_block_text.none; ts
      ; parent_user_id = None; mentioned_user_ids = []; mentions_bot = false; bot_id = None
      ; files; conversation; team_id; sender_team_id; context_entities }
  in
  let original = message ~conversation:Gw.Direct_message ~files:[file] () in
  let envelope event : Gw.delivery = { envelope_id = Some "slack-dm"; event } in
  let dispatch_for_delivery delivery = Gate_keeper_backend.accept_connector ~delivery ~clock ~config in
  let triggered ~dispatch_for_delivery event =
    G.For_testing.submit_event ~app:luna_app ~context_cache ~team_id:"T123" ~deliver:ignore ingress
      ~dispatch_for_delivery ~clock ~base_dir:base event
  in
  let ambient ?(app = luna_app) event =
    G.For_testing.submit_ambient_event ~app ~context_cache ~team_id:"T123" ingress
      ~dispatch_for_delivery ~clock ~base_dir:base event
  in
  let socket = Slack_socket_client.For_testing.deliver in
  let no_ack _ = fail "ACK before proving the original admission" in
  let refused ~admit event =
    match socket ~admit ~send_ack:no_ack (envelope event) with
    | Error (Gw.Retryable_refusal _) -> ()
    | Ok _ -> fail "an unproven delivery was acknowledged"
  in
  let first = ref None in
  let interrupt delivery =
    first := Some delivery;
    raise Exit
  in
  set_context "C111";
  refused ~admit:(triggered ~dispatch_for_delivery:interrupt) original;
  check (list string) "attention survived interruption before dispatch" [ "direct_message" ]
    (attention_urgencies base ~keeper_name:"luna");
  check bool "reached the dispatch boundary" true (Option.is_some !first);
  set_context "C222";
  refused ~admit:(ambient ?app:None) (message ~user_id:"U456" ());
  refused ~admit:(ambient ?app:None) (message ~sender_team_id:(Some "T456") ());
  refused ~admit:(ambient ?app:None) (message ~sender_team_id:None ());
  refused ~admit:(ambient ?app:None) (message ~team_id:(Some "T456") ());
  refused ~admit:(ambient ~app:{ luna_app with team_id = "T456" }) (message ());
  refused ~admit:(triggered ~dispatch_for_delivery)
    (message ~conversation:Gw.Direct_message ~sender_team_id:(Some "T456") ());
  check (list string) "a different account or workspace cannot finish the turn" []
    (queued_ids base ~keeper_name:"luna");
  let policy : Gw.config =
    { trigger_policy = Mention_or_thread; bot_user_id = Some "UBOT"
    ; reconnect_waits = { first_wait_sec = 1.; max_wait_sec = 30. } }
  in
  let state, _ = Gw.step (Gw.create ~config:policy) ~now_mono:0. Gw.Connect_requested in
  let state, _ = Gw.step state ~now_mono:0. (Gw.Envelope_received
      { kind = Hello_env { app_id = None }; envelope_id = None; event = None }) in
  let retry =
    let _, effects = Gw.step state ~now_mono:0. (Gw.Envelope_received
        { kind = Events_api_env; envelope_id = Some "slack-dm"; event = Some (message ()) }) in
    let ambient = function
      | Gw.Emit_ambient delivery -> Some delivery
      | Apps_connections_open | Open_wss _ | Close_wss | Send_ack _ | Emit_event _
      | Emit_thread_message _ | Schedule_backoff _ | Log _ -> None
    in
    match List.filter_map ambient effects with
    | [ delivery ] -> delivery
    | [] | _ :: _ -> fail "a retry with no channel_type must exercise ambient recovery"
  in
  let admit = ambient ?app:None in
  (match socket ~admit ~send_ack:(fun _ -> raise Exit) retry with
   | exception Exit -> ()
   | Ok _ | Error _ -> fail "lost ACK after durable Owner submission not exercised");
  let queued () =
    match Keeper_owner_registry.list_queued_operations ~base_path:base ~keeper_name:"luna"
        ~after_sequence:None ~limit:2 |> Result.map_error Keeper_owner_registry.command_error_to_string
        |> expect_value with
    | [ operation ] -> operation
    | [] | _ :: _ -> fail "expected exactly one durable Keeper operation"
  in
  let operation = queued () in
  let source = Payload.source_of_json operation.source |> expect_value in
  let input = match operation.input with
    | Some json -> Payload.input_of_json json |> expect_value
    | None -> fail "queued Slack DM has no input"
  in
  (match source.continuation_channel with
   | Keeper_continuation_channel.Slack route ->
     check (option string) "original DM app workspace" (Some "T123") route.direct_messages_team_id;
     check (option string) "original writer" writer route.sender_team_id;
     check (option string) "original message owns the reply thread" (Some ts) route.thread_ts
   | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
     fail "lost Slack continuation");
  check bool "the original file travels without its private URL" true
    (source.connector_attachments =
       [ Payload.Slack_file { file_id = file.if_id; name = file.if_name; mimetype = file.if_mimetype
                            ; size = file.if_size } ]);
  check string "file-only body" (Gw.text_with_files ~text:"" ~files:[file]) input.message;
  check bool "the first viewing context survived the cache change" true
    (Option.equal Yojson.Safe.equal input.surface_context
       (Gate_keeper_backend.surface_context_for_metadata ~channel:State.channel
          ["viewing_context", "channel:C111(team:T123)"]));
  Slack_context_cache.clear context_cache;
  expect_ingress (socket ~admit ~send_ack:ignore retry);
  expect_ingress (admit (message ~text:(String.make (Channel_gate.max_content_length () + 1) 'x') ()));
  expect_ingress (triggered ~dispatch_for_delivery (message ~conversation:Gw.Direct_message
    ~context_entities:[Gw.Channel_context { channel_id = "C333"; team_id = writer }] ()));
  let replay = queued () in
  check bool "one unchanged admission after ACK loss" true
    (operation.source = replay.source && operation.input = replay.input
     && String.equal operation.admission_digest replay.admission_digest);
  check int "no ambient wake for an admitted DM" 0 (List.length (pending_queue base))

let test_message_and_mention_keep_the_first_admission () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let seen = ref [] in
  let dispatch_for_delivery delivery ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata ~content =
    seen := (delivery, metadata, content) :: !seen;
    queued_receipt ~channel ~keeper_name ~idempotency_key
  in
  let submit event =
    G.For_testing.submit_event ~app:luna_app ~context_cache:(fresh_context_cache ())
      ~team_id:"T123" ~bot_user_id:"UBOT" ~deliver:ignore ingress ~dispatch_for_delivery
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base event |> expect_ingress
  in
  let mention ts = Gw.App_mention
      { channel_id = "C123"; thread_ts = None; user_id = "U123"; user_name = None; text = "<@UBOT> help"
      ; blocks = Slack_block_text.none; ts; bot_id = None; files = []; team_id = Some "T123"; sender_team_id = None } in
  let message ts = slack_message ~ts ~conversation:(Some Gw.Public_channel) () in
  let check_pair ts first second expected =
    seen := [];
    submit (first ts);
    submit (second ts);
    match !seen with
    | [ ((_, metadata, _) as retry); initial ] ->
      check bool "a second envelope cannot change delivery or metadata" true (initial = retry);
      check (option string) "the first event determines is_app_mention" (Some expected)
        (List.assoc_opt "slack.is_app_mention" metadata)
    | [] | _ :: _ -> fail "the two envelopes were not both admitted"
  in
  check_pair "1710000021.000002" message mention "false";
  check_pair "1710000021.000003" mention message "true"

let test_an_older_file_receipt_is_verified_without_dispatch () =
  with_slack_owners @@ fun env sw base ->
  let module Payload = Keeper_chat_operation_payload in
  let module Attention = Keeper_external_attention in
  let keeper_name = "luna" and channel_id = "C123" and user_id = "U123" in
  let team_id = Some "T123" and ts = "1710000021.000004" in
  let body = "[file] older.pdf" in
  let template =
    G.For_testing.record_external_attention ~base_dir:(Filename.concat base "template")
      ~keeper_name ~team_id ~channel_id ~channel_name:(Some "general") ~thread_ts:None
      ~ts ~user_id ~user_name:(Some "operator") ~content:body ~mentions_bot:true
      ~route:"triggered" ~urgency:Attention.Mention |> expect_value
  in
  let name = Some "older.pdf" and mimetype = Some "application/pdf" in
  let old_file = Attention.attachment ~name ~media_type:mimetype ~bytes:None in
  ignore (Attention.record_original ~base_path:base
    { template with attachments = Some [old_file] } |> expect_value);
  let thread_ts = Some ts in
  let continuation_channel = Keeper_continuation_channel.slack ~sender_team_id:team_id
      ~team_id ~channel_id ~thread_ts ~user_id |> expect_value in
  let source = Payload.source_to_json
      ~submitted_by:(Gate_keeper_backend.agent_name_for_channel_actor ~channel:"slack"
        ~channel_workspace_id:"T123" ~channel_user_id:user_id)
      ~thread_id:(Ag_ui.keeper_thread_id keeper_name) ~continuation_channel
      ~surface:(Surface_ref.Slack { team_id; channel_id; channel_name = Some "general"; thread_ts })
      ~channel:"slack" ~channel_user_id:user_id ~channel_user_name:"operator" ~channel_workspace_id:"T123"
      ~conversation_id:(Some template.conversation.conversation_id) ~external_message_id:(Some ts)
      ~workspace_id:team_id ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append |> expect_value in
  let source = Payload.with_connector_attachments ~source
      [Payload.Slack_file { file_id = "F0123ABCD"; name; mimetype; size = None }]
      |> expect_value in
  let input = Payload.input_to_json ~message:body ~user_blocks:[] ~turn_instructions:None
      ~surface_context:None ~attachments:[] in
  let id = Keeper_fork_dialogue.slack_message_operation ~team:team_id ~channel:channel_id ~message:ts in
  let operation_id = Keeper_chat_operation.Operation_id.of_string id |> expect_value in
  Keeper_owner_registry.submit_operation ~base_path:base ~keeper_name ~operation_id ~source ~input
  |> Result.map_error Keeper_owner_registry.command_error_to_string |> expect_value |> ignore;
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let trigger event = G.For_testing.submit_event ~app:luna_app ~team_id:"T123"
      ~context_cache:(fresh_context_cache ()) ~deliver:ignore ingress
      ~dispatch_for_delivery:(fun _ -> fail "a committed file was redispatched")
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base event in
  let retry sender_team_id = slack_message ~ts ~sender_team_id ~text:"" () in
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  (match ambient (retry "T456") with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a changed writer acknowledged a prior operation");
  expect_ingress (ambient (retry "T123"));
  expect_ingress (trigger (retry "T123"));
  check (list string) "a prior file receipt remains the only operation" [ id ] (queued_ids base ~keeper_name)

let test_an_older_ambient_receipt_needs_both_commits () =
  with_luna_app @@ fun env sw base ->
  let module Chat = Keeper_chat_store in
  let keeper_name = "luna" and channel_id = "C123" and user_id = "U123" in
  let team_id = Some "T123" and ts = "1710000021.000005" in
  let original = G.For_testing.record_external_attention ~base_dir:base ~keeper_name
      ~team_id ~channel_id ~channel_name:(Some "general") ~thread_ts:None ~ts ~user_id
      ~user_name:(Some "operator") ~content:"old admission" ~mentions_bot:false
      ~route:"ambient" ~urgency:Keeper_external_attention.Ambient |> expect_value in
  let event_id = original.event_id in
  let delivery_key = Keeper_chat_delivery_identity.Connector_message
      (Keeper_chat_delivery_identity.Request_id.of_string event_id |> expect_value) in
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  let retry sender_team_id = ambient (slack_message ~ts ~sender_team_id ~text:"" ()) in
  let refused writer =
    match retry writer with
    | Error (Gw.Retryable_refusal _) -> ()
    | Ok _ -> fail "unproven ambient replay was acknowledged"
  in
  refused "T123";
  ignore (Chat.append_user_message_once ~base_dir:base ~keeper_name ~delivery_key
      ~content:original.content_preview ~sender_workspace_id:"T123"
      ~surface:original.conversation.surface ~conversation_id:original.conversation.conversation_id
      ~external_message_id:ts ~speaker:{ speaker_id = Some user_id; speaker_name = Some "operator"
                                       ; speaker_authority = Chat.External } () |> expect_value);
  refused "T123";
  let channel = Keeper_continuation_channel.slack ~team_id ~channel_id ~thread_ts:None
      ~user_id ~sender_team_id:None |> expect_value in
  (match Server_connector_attention_delivery.deliver ~base_path:base ~keeper_name ~event_id ~channel
         |> expect_value with
   | Server_connector_attention_delivery.Enqueued -> ()
   | Already_present -> fail "the first delivery found its event in the queue");
  refused "T456";
  expect_ingress (retry "T123");
  check int "one original chat row" 1 (List.length (Chat.load_all ~base_dir:base ~keeper_name));
  check int "one original wake" 1 (List.length (pending_queue base))

let with_control_fixture f =
  with_slack_owners @@ fun env sw base ->
  Masc_test_rbac_fixture.with_fixture ~operator_keepers:[ "luna"; "sol" ] @@ fun fixture ->
  let register keeper =
    Masc_test_rbac_fixture.register_slack_owner fixture ~keeper
      ~app_id:("A" ^ String.uppercase_ascii keeper)
      ~owner:fixture.admin_user_id ~team:"T123" ~user:"U0OPERATOR"
  in
  ignore (register "luna");
  ignore (register "sol");
  let owner_link = Masc_test_rbac_fixture.slack_owner_link fixture ~keeper:"sol" in
  let engine_name = Authz_types.Engine_name.of_string "sol" |> Result.get_ok in
  let team_id = Authz_types.Slack_team_id.of_string "T123" |> Result.get_ok in
  let slack_user_id = Authz_types.Slack_user_id.of_string "UOTHER" |> Result.get_ok in
  (match Authz_slack_guest.grant fixture.zone ~author:fixture.admin_user_id ~engine_name
           ~subject:(By_code { team_id; slack_user_id; owner_link })
           ~draw:(fun () -> "guest-control") with
   | Ok _ -> ()
   | Error err -> fail (Authz_write.error_to_string err));
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  let apps = [ sol_app; luna_app ] in
  Slack_apps.set_keeper_apps ~folder_problems:[] (List.map (fun (app : G.gateway_app) ->
    app.keeper_name, Slack_apps.Starting {bot_token = app.bot_token}) apps);
  List.iter (fun (app : G.gateway_app) ->
    let bot : Slack_app.bot_identity =
      { bot_user_id = "B" ^ app.keeper_name; team_id = app.team_id
      ; bot_app_id = "A" ^ String.uppercase_ascii app.keeper_name; bot_name = None; team_name = None }
    in
    match Slack_apps.claim_keeper_hello ~keeper_name:app.keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
    | Ok () -> ()
    | Error _ -> fail "could not open the fixture app") apps;
  f env sw base fixture

let with_control_owner f = with_control_fixture (fun env sw base _ -> f env sw base)

let control_registration keeper =
  match Slack_sender_access.decide_presser_with_registration
          (Runtime_account_access.keeper_access_environment ())
          ~keeper ~sender_team_id:(Some "T123") ~sender_user_id:"U0OPERATOR" with
  | _, Some registration -> registration
  | _, None -> fail "expected the fixture's verified owner registration"

let bind_control registration channel =
  Keeper_continuation_channel.with_slack_registration channel registration |> expect_value

(* The stop event names a user and the receiving team. Only users.info
   supplies the actor's own team, which can differ on Slack Connect. *)
let stop_directory ?(identify = Fun.id) team_id =
  Slack_user_directory.create ~success_ttl_sec:3600. ~failure_ttl_sec:300.
    ~fetch:(fun ~user_id ->
      Ok { Slack_rest_client.user_id = identify user_id; team_id; name = None
         ; display_name = None; real_name = None; is_bot = Some false })
    ~now:(fun () -> 0.) ()

let submit_stop ~clock ~base_dir ~ingress ~user_directory ~event_ts ~user_id ~app ~channel_id
    ~thread_ts ~team_id =
  G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app ?user_directory
    ~deliver:(fun () -> fail "a stop delivers nothing") ingress
    ~dispatch_for_delivery:(fun _ -> fun ~channel:_ ~channel_user_id:_
      ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name:_
      ~idempotency_key:_ ~metadata:_ ~content:_ -> fail "a stop starts no turn")
    ~clock ~base_dir
    (Gw.Agent_session_stopped { user_id; channel_id; thread_ts; event_ts; team_id })

let guest_registration ~keeper ~user_id ~sender_team_id ~channel_id =
  match Slack_sender_access.decide_with_registration
          (Runtime_account_access.keeper_access_environment ()) ~keeper
          ~sender_team_id ~sender_user_id:user_id
          ~place:(Channel { team_id = Some "T123"; channel_id }) with
  | Guest _, Some registration -> registration
  | _ -> fail "expected a verified invitation"

(* ---- a post that calls the owner ----
   RFC a-cable-brings-the-posts-that-call-the-owner. [UCOLLEAGUE] is nobody
   the Keeper answers, and calls [U0OPERATOR], whom luna's app is
   registered to. *)

let calls_patch base =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:base in
  Patchbay_toml.patch_file_path ~config_root ~id:"calls"

let wire_owner_calls base ?(enabled = true) ?(gate = "") channels =
  let path = calls_patch base in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path
    (Printf.sprintf
       {|[patch]
name = "Calls"
operator_authority = true
enabled = %b
[[cables]]
id = "owner-called"
from = "keeper:luna.out.owner_mention"
to = "keeper:luna.in.inbox"
wake = "now"
when = %S
%s
|}
       enabled ("channel:" ^ channels) gate)

let call_of_the_owner ?(user_id = "UCOLLEAGUE") ?channel_id ?thread_ts ?(mentions_bot = false)
    ?(mentioned_user_ids = [ "U0OPERATOR" ]) ?bot_id ?(conversation = Some Gw.Public_channel) ts =
  slack_message ~user_id ~sender_team_id:"T123" ~user_name:(Some "Colleague") ~conversation
    ~text:"<@U0OPERATOR> when does it ship?" ?channel_id ?thread_ts ~mentions_bot
    ~mentioned_user_ids ?bot_id ~ts ()

let observed base = Keeper_external_attention.load_events ~base_path:base ~keeper_name:"luna"

let owner_call_passages base =
  let ({ newest; total = _ } : Patchbay_passage_store.cable_lines) =
    Patchbay_passage_store.cable_lines
      ~masc_root:(Workspace.masc_dir (Workspace.default_config base))
      ~now:(Unix.gettimeofday ()) ~patch_id:"calls" ~cable_id:"owner-called" ~limit:10
    |> expect_value
  in
  List.rev_map
    (fun (line : Patchbay_passage.t) ->
       Patchbay_signal.trigger_fact_to_string line.envelope.fact ^ " "
       ^ (match line.outcome with
          | Patchbay_passage.Delivered { row_id = Some _ } -> "delivered"
          | Already_held _ -> "already held"
          | Not_delivered reason -> Patchbay_passage.not_delivered_to_string reason
          | _ -> "another outcome"))
    newest

(* [UCOLLEAGUE] has no masc account. The answer is the sender gate's own, as
   for any post it turns away. *)
let ignored label = function
  | Ok (Gw.Intentionally_ignored Gw.Sender_not_linked) -> ()
  | Ok (Gw.Intentionally_ignored _) -> fail (label ^ ": ignored for another reason")
  | Ok Gw.Durable_accepted -> fail (label ^ ": taken")
  | Error (Gw.Retryable_refusal detail) -> fail (label ^ ": " ^ detail)

let test_a_call_of_the_owner_follows_its_cable () =
  with_control_owner @@ fun env sw base ->
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  let root = "1710000500.000001" in
  ignored "no cable" (ambient (call_of_the_owner root));
  wire_owner_calls base ~enabled:false "C123";
  ignored "a patch that is off" (ambient (call_of_the_owner root));
  wire_owner_calls base "C999";
  ignored "another channel's cable" (ambient (call_of_the_owner root));
  wire_owner_calls base ~gate:{|gate = "false"|} "C123";
  ignored "a cable whose gate is shut" (ambient (call_of_the_owner root));
  check (list string) "the record says why" [ "owner_mentioned gate_shut" ]
    (owner_call_passages base);
  wire_owner_calls base "C123";
  ignored "a post that calls nobody" (ambient (call_of_the_owner ~mentioned_user_ids:[] root));
  ignored "a post that calls someone else"
    (ambient (call_of_the_owner ~mentioned_user_ids:[ "UOTHER" ] root));
  ignored "a post that calls the Keeper too" (ambient (call_of_the_owner ~mentions_bot:true root));
  ignored "a group DM"
    (ambient (call_of_the_owner ~conversation:(Some Gw.Group_direct_message) root));
  (match ambient (call_of_the_owner ~bot_id:"BOTHER" root) with
   | Ok (Gw.Intentionally_ignored _) -> ()
   | Ok Gw.Durable_accepted | Error _ -> fail "a bot's post was not left alone");
  check int "nothing of them is kept" 0 (List.length (observed base));
  check int "and nobody is woken" 0 (List.length (pending_queue base));
  let post = call_of_the_owner root in
  expect_ingress (ambient post);
  expect_ingress (ambient post);
  let reply = "1710000501.000001" in
  expect_ingress (ambient (call_of_the_owner ~thread_ts:root reply));
  check int "a post sent twice is one observation" 2 (List.length (observed base));
  (match Keeper_chat_store.load_all ~base_dir:base ~keeper_name:"luna" with
   | [ first; _ ] ->
     check (option string) "the transcript names who wrote it" (Some "UCOLLEAGUE")
       (Option.bind first.speaker (fun (speaker : Keeper_chat_store.speaker) -> speaker.speaker_id))
   | rows -> failf "expected two transcript lines, got %d" (List.length rows));
  let owner_registration = control_registration "luna" in
  let answers =
    List.map
      (fun (stimulus : Keeper_event_queue.stimulus) ->
         match stimulus.payload with
         | Keeper_event_queue.Connector_attention
             { channel =
                 Keeper_continuation_channel.Slack
                   { channel_id; thread_ts; user_id; sender_team_id; registration; _ }
             ; _
             } ->
           check (option string) "it answers under the owner's registration"
             (Some owner_registration) registration;
           check (option string) "an observation has no sender" None sender_team_id;
           String.concat " " [ channel_id; Option.value thread_ts ~default:"no thread"; user_id ]
         | _ -> "another wake")
      (pending_queue base)
  in
  check (list string) "one wake each, answered in the thread"
    [ "C123 " ^ root ^ " U0OPERATOR"; "C123 " ^ root ^ " U0OPERATOR" ]
    answers;
  check (list string) "one line for each delivery"
    [ "owner_mentioned gate_shut"; "owner_mentioned delivered"; "owner_mentioned already held"
    ; "owner_mentioned delivered"
    ]
    (owner_call_passages base);
  (* The owner's own post keeps its own road, whatever the cable says. *)
  expect_ingress (ambient (call_of_the_owner ~user_id:"U0OPERATOR" "1710000502.000001"));
  check int "the owner's post leaves no line on the cable" 4
    (List.length (owner_call_passages base))

let test_a_call_of_the_owner_waits_for_readable_patches () =
  with_control_owner @@ fun env sw base ->
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  wire_owner_calls base "any";
  write_file (Filename.concat (Filename.dirname (calls_patch base)) "broken.toml") "[[cables]\n";
  (match ambient (call_of_the_owner "1710000510.000001") with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a post was acknowledged although its cable is unknown");
  ignored "a post that calls nobody needs no patch"
    (ambient (call_of_the_owner ~mentioned_user_ids:[] "1710000510.000002"));
  check int "nothing is kept" 0 (List.length (observed base))

(* The turn reads the cable again: the post waited in the queue. *)
let test_a_waiting_call_of_the_owner_checks_its_cable_again () =
  with_control_owner @@ fun env sw base ->
  let ambient = ambient_admit env sw base ~team_id:"T123" in
  wire_owner_calls base "C123";
  expect_ingress (ambient (call_of_the_owner "1710000520.000001"));
  let stimulus =
    match pending_queue base with
    | [ stimulus ] -> stimulus
    | _ -> fail "expected one wake"
  in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "luna" ]) with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let module Intake = Keeper_heartbeat_stimulus_intake in
  let ctx : _ Keeper_types_profile.context =
    { config = Workspace.default_config base; agent_name = "owner-mention-test"; sw
    ; clock = Eio.Stdenv.clock env; proc_mgr = None; net = None
    ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  let read () = Intake.observe_single_heartbeat_stimulus ~ctx ~meta_after_triage:meta stimulus in
  (match read () with
   | Intake.Stimulus_observed
       [ { event_kind = Keeper_world_observation.External_attention { writer; _ }; _ } ] ->
     check bool "the turn's record names the account that wrote it" true
       (writer = Outside_text_laws.Slack_account (Some "T123", "UCOLLEAGUE"))
   | Intake.Stimulus_observed _ -> fail "the turn did not get the post"
   | Intake.Stimulus_owner_mention_withdrawn _ -> fail "the cable was read as gone"
   | Intake.Stimulus_owner_mention_cable_unread _ -> fail "the cable was not read"
   | Intake.Stimulus_connector_missing _ -> fail "the recorded post was not found"
   | _ -> fail "the post was read as something else");
  let withdrawn label =
    match read () with
    | Intake.Stimulus_owner_mention_withdrawn _ -> ()
    | _ -> fail (label ^ ": the post still opens a turn")
  in
  wire_owner_calls base "C999";
  withdrawn "the channel was taken out";
  wire_owner_calls base ~enabled:false "C123";
  withdrawn "the patch is off";
  write_file (calls_patch base) "[[cables]\n";
  match read () with
  | Intake.Stimulus_owner_mention_cable_unread _ -> ()
  | _ -> fail "an unread cable must keep the post waiting"

let test_the_stop_button_stops_only_its_threads_work () =
  with_control_owner @@ fun env sw base ->
  let dm_thread = "1765400000.000100" and pressed = "1765400010.000000" in
  let queue_dm ~user_id ~sender_team_id ~id ~thread_ts ~posted_at =
    queue_slack_work base ~keeper_name:"sol" ~user_id ~id ~channel_id:"D777" ~thread_ts
      ~continuation:
        (Keeper_continuation_channel.slack_direct_message ~sender_team_id ~direct_messages_team_id:"T123"
           ~team_id:(Some "T123") ~channel_id:"D777" ~thread_ts:(Some thread_ts)
           ~user_id
         |> expect_value |> bind_control (control_registration "sol"))
      ~posted_at
  in
  let user_id = "U0OPERATOR" in
  let sender_team_id = Some "T123" in
  let queue_owner = queue_dm ~user_id ~sender_team_id in
  queue_owner ~id:"kmsg-asked-before-stop" ~thread_ts:dm_thread ~posted_at:dm_thread;
  queue_owner ~id:"kmsg-another-thread" ~thread_ts:"1765400000.000200"
    ~posted_at:"1765400000.000200";
  (* Posted in the same thread after the button was pressed: a stop Slack
     delivers late must not reach it. *)
  queue_owner ~id:"kmsg-asked-after-stop" ~thread_ts:dm_thread
    ~posted_at:"1765400020.000000";
  queue_dm ~user_id:"UOTHER" ~sender_team_id ~id:"kmsg-other-user"
    ~thread_ts:dm_thread ~posted_at:dm_thread;
  queue_dm ~user_id ~sender_team_id:(Some "T456") ~id:"kmsg-other-team"
    ~thread_ts:dm_thread ~posted_at:dm_thread;
  queue_dm ~user_id ~sender_team_id:None ~id:"kmsg-unknown-team"
    ~thread_ts:dm_thread ~posted_at:dm_thread;
  let channel_thread = "1765400000.000300" in
  queue_slack_work base ~keeper_name:"luna" ~user_id ~id:"kmsg-channel-thread"
    ~channel_id:"C123" ~thread_ts:channel_thread
    ~continuation:
      (Keeper_continuation_channel.slack ~sender_team_id ~team_id:(Some "T123") ~channel_id:"C123"
         ~thread_ts:(Some channel_thread) ~user_id
       |> expect_value |> bind_control (control_registration "luna"))
    ~posted_at:channel_thread;
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let stop = submit_stop ~clock:(Eio.Stdenv.clock env) ~base_dir:base ~ingress
      ~event_ts:pressed ~user_directory:(Some (stop_directory sender_team_id))
  in
  let original = queued_ids base ~keeper_name:"sol" in
  List.iter (fun (app, user_id, team_id) ->
    (match stop ~app ~user_id ~team_id ~channel_id:"D777" ~thread_ts:dm_thread with
     | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
     | Ok _ | Error _ -> fail "a stop requires the current app, team and owner");
    check (list string) "an unrelated stop leaves the queue intact" original
      (queued_ids base ~keeper_name:"sol"))
    [ sol_app, "UUNKNOWN", sender_team_id; sol_app, user_id, None
    ; sol_app, user_id, Some "T456"; { sol_app with bot_token = "retired" }, user_id, sender_team_id ];
  expect_ingress (stop ~app:sol_app ~user_id:"UOTHER" ~team_id:sender_team_id
                    ~channel_id:"D777" ~thread_ts:dm_thread);
  check (list string) "a guest cannot stop work with the owner's registration" original
    (queued_ids base ~keeper_name:"sol");
  let after_read authorize =
    Server_slack_session_stop.stop ~base_path:base ~keeper_name:"sol"
      ~registration:(control_registration "sol")
      ~team_id:"T123" ~sender_team_id:"T123" ~user_id ~authorize ~channel_id:"D777" ~thread_ts:dm_thread
      ~pressed_at:pressed
  in
  (match after_read (fun () -> Ok false), after_read (fun () -> Error "uncertain") with
   | Ok { interrupted = false; cancelled = 0 }, Error _ -> ()
   | _ -> fail "a stop must recheck before cancelling and surface an uncertain read");
  check (list string) "losing access leaves the queue intact" original
    (queued_ids base ~keeper_name:"sol");
  let stop = stop ~user_id in
  expect_ingress (stop ~app:sol_app ~channel_id:"D777" ~thread_ts:dm_thread ~team_id:(Some "T123"));
  let survivors =
    [ "kmsg-another-thread"; "kmsg-asked-after-stop"; "kmsg-other-user"
    ; "kmsg-other-team"; "kmsg-unknown-team" ]
  in
  check (list string) "only the owner's earlier work is cancelled" survivors
    (queued_ids base ~keeper_name:"sol");
  check (list string) "the channel Keeper's work is untouched"
    [ "kmsg-channel-thread" ] (queued_ids base ~keeper_name:"luna");
  expect_ingress (stop ~app:luna_app ~channel_id:"C123" ~thread_ts:channel_thread ~team_id:(Some "T123"));
  check (list string) "a channel thread stops through the app that received the press" []
    (queued_ids base ~keeper_name:"luna");
  expect_ingress (stop ~app:luna_app ~channel_id:"D777" ~thread_ts:dm_thread ~team_id:(Some "T123"));
  check (list string) "another Keeper's app does not stop sol's DM"
    survivors
    (queued_ids base ~keeper_name:"sol")

let test_a_guest_stops_only_their_own_invitation () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "sol" and channel_id = "C123" and user_id = "UCONNECT" in
  let sender_team_id = Some "T456" and team_id = Some "T123" in
  let thread_ts = "1765400000.000100" and other = "1765400000.000200" in
  let author = fixture.admin_user_id in
  let grant id =
    let owner_link = Masc_test_rbac_fixture.slack_owner_link fixture ~keeper:keeper_name in
    let engine_name = Authz_types.Engine_name.of_string keeper_name |> Result.get_ok in
    let team_id = Authz_types.Slack_team_id.of_string "T456" |> Result.get_ok in
    let slack_user_id = Authz_types.Slack_user_id.of_string user_id |> Result.get_ok in
    Authz_slack_guest.grant fixture.zone ~author ~engine_name ~draw:(fun () -> id)
      ~subject:(By_code { team_id; slack_user_id; owner_link }) |> Result.get_ok
  in
  let queue ~user_id ~sender_team_id ~thread_ts ~registration id =
    let continuation =
      Keeper_continuation_channel.slack ~sender_team_id ~team_id ~channel_id
        ~thread_ts:(Some thread_ts) ~user_id |> expect_value |> bind_control registration
    in
    queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts ~continuation
      ~posted_at:thread_ts
  in
  let invite = grant "grant-before-stop" in
  let registration () = guest_registration ~keeper:keeper_name ~user_id ~sender_team_id ~channel_id in
  queue ~user_id ~sender_team_id ~thread_ts ~registration:(registration ()) "kmsg-former";
  Authz_slack_guest.revoke fixture.zone ~author invite |> Result.get_ok;
  ignore (grant "grant-current-stop");
  let registration = registration () in
  queue ~user_id ~sender_team_id ~thread_ts ~registration "kmsg-visitor";
  queue ~user_id ~sender_team_id ~thread_ts:other ~registration "kmsg-other-thread";
  queue ~user_id ~sender_team_id:team_id ~thread_ts ~registration "kmsg-wrong-team";
  queue ~user_id:"U0OPERATOR" ~sender_team_id:team_id ~thread_ts
    ~registration:(control_registration keeper_name) "kmsg-owner";
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let stop user_directory =
    submit_stop ~clock:(Eio.Stdenv.clock env) ~base_dir:base ~ingress ~user_directory
      ~event_ts:"1765400010.000000" ~user_id ~app:sol_app ~channel_id ~thread_ts ~team_id
  in
  let original = queued_ids base ~keeper_name in
  List.iter (fun directory ->
    match stop directory with
    | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
    | _ -> fail "the host team or an unverified actor cannot identify the guest")
    [ None; Some (stop_directory None); Some (stop_directory team_id)
    ; Some (stop_directory ~identify:(fun _ -> "UOTHER") sender_team_id) ];
  let unavailable =
    Slack_user_directory.create ~success_ttl_sec:3600. ~failure_ttl_sec:300.
      ~fetch:(fun ~user_id:_ -> Error (Slack_rest_client.refusal_of_code "ratelimited"))
      ~now:(fun () -> 0.) ()
  in
  (match stop (Some unavailable) with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a temporary directory failure must allow Slack to retry");
  check (list string) "unverified presses leave the queue intact" original (queued_ids base ~keeper_name);
  expect_ingress (stop (Some (stop_directory sender_team_id)));
  check (list string) "only the same visitor, invitation and thread stopped"
    [ "kmsg-former"; "kmsg-other-thread"; "kmsg-wrong-team"; "kmsg-owner" ]
    (queued_ids base ~keeper_name)

(* Admit both messages before the runner claims anything. The Owner freezes
   the real batch and the runner holds the slot until interrupted or released
   after deferral. *)
let with_slack_stop_batch f =
  let module Op = Keeper_chat_operation in
  let owner_ok result = Result.map_error Keeper_owner_error.error_to_string result |> expect_value in
  let ready = Atomic.make false in
  let started, start = Eio.Promise.create () and release, finish = Eio.Promise.create () in
  let operation_runner : Keeper_operation_runner.operation_runner =
    { ready = (fun ~keeper_name:_ -> Atomic.get ready)
    ; execute = (fun ~sw:_ ~keeper_name:_ ~claim ->
        Atomic.set ready false;
        Eio.Promise.resolve start (claim ());
        Eio.Promise.await release;
        Keeper_operation_runner.Operation_deferred)
    ; on_execution_settled = (fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution:_ -> ())
    ; on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())
    ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ())
    }
  in
  with_slack_owner_config ~operation_runner @@ fun _env _sw base _config ->
  let keeper_name = "sol" and user_id = "U0OPERATOR" and channel_id = "D777" in
  let thread_ts = "1765400000.000100" and later = "1765400020.000000" in
  let registration = String.make 64 'a' in
  let continuation = Keeper_continuation_channel.slack_direct_message
      ~sender_team_id:(Some "T123") ~direct_messages_team_id:"T123"
      ~team_id:(Some "T123") ~channel_id ~thread_ts:(Some thread_ts) ~user_id
    |> expect_value |> bind_control registration in
  let queue id posted_at =
    queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts ~continuation ~posted_at
  in
  queue "kmsg-before-stop" thread_ts;
  queue "kmsg-after-stop" later;
  let owner = Keeper_owner_registry.get ~base_path:base ~keeper_name
    |> Result.map_error Keeper_owner_registry.lookup_error_to_string |> expect_value in
  Atomic.set ready true;
  Keeper_owner.wake_operation_drain owner |> owner_ok;
  let operation = Eio.Promise.await started |> owner_ok |> Option.get in
  let members () = Keeper_owner.batch_operations owner operation.operation_id |> owner_ok in
  let check_members state =
    let batch = members () in
    check (list string) "both messages share the execution" ["kmsg-before-stop"; "kmsg-after-stop"]
      (List.map (fun (op : Op.t) -> Op.Operation_id.to_string op.operation_id) batch);
    List.iter (fun (op : Op.t) ->
      check bool "member shares the expected state" true (Op.state_name op.state = state)) batch
  in
  let defer () =
    let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "slack-stop" |> Result.get_ok) ~turn_count:1
        ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "stop checkpoint") |> Result.get_ok in
    let continuation = Keeper_semantic_execution.runtime_retry ~not_before:None
        ~checkpoint ~assignment_id:"original-lane" ~failed_runtime_id:"primary.test_model"
        ~next_runtime_id:"alternate.test_model" ~later_runtime_ids:[] |> expect_value in
    Keeper_owner.defer_direct_runtime_retry owner ~operation_id:operation.operation_id
      ~execution_digest:operation.execution_digest ~continuation |> owner_ok |> ignore;
    check (list string) "only the requeued leader is visible" ["kmsg-before-stop"]
      (queued_ids base ~keeper_name);
    fun () -> Eio.Promise.resolve finish ()
  in
  let stop ~pressed_at ~authorize =
    Server_slack_session_stop.stop ~base_path:base ~keeper_name ~team_id:"T123" ~sender_team_id:"T123" ~user_id
      ~channel_id ~thread_ts ~pressed_at ~registration ~authorize
  in
  check_members Op.State_name.Running;
  f ~owner ~stop ~defer ~check_members

let test_a_stop_checks_every_frozen_member () =
  with_slack_stop_batch @@ fun ~owner:_ ~stop ~defer ~check_members ->
  let stop pressed_at = stop ~pressed_at ~authorize:(fun () -> Ok true) |> expect_value in
  let before_later () =
    match stop "1765400010.000000" with
    | { Server_slack_session_stop.interrupted = false; cancelled = 0 } -> ()
    | _ -> fail "a later batch member was stopped"
  in
  before_later ();
  check_members Keeper_chat_operation.State_name.Running;
  let finish = defer () in
  finish ();
  before_later ();
  check_members Keeper_chat_operation.State_name.Queued;
  (match stop "1765400030.000000" with
   | { interrupted = false; cancelled = 1 } -> ()
   | _ -> fail "the later stop should cancel one shared execution");
  check_members Keeper_chat_operation.State_name.Cancelled

let test_a_stop_rechecks_before_interrupting () =
  with_slack_stop_batch @@ fun ~owner ~stop ~defer:_ ~check_members ->
  let token = Keeper_owner.chat_control_token owner in
  let stop authorize = stop ~pressed_at:"1765400030.000000" ~authorize in
  (match stop (fun () -> Ok false), stop (fun () -> Error "uncertain") with
   | Ok { Server_slack_session_stop.interrupted = false; cancelled = 0 }, Error _ -> ()
   | _ -> fail "a running stop requires a current grant");
  check string "a refused interrupt leaves control intact" token (Keeper_owner.chat_control_token owner);
  check_members Keeper_chat_operation.State_name.Running;
  (match stop (fun () -> Ok true) |> expect_value with
   | { interrupted = true; cancelled = 0 } -> ()
   | _ -> fail "the current grant should interrupt the execution");
  check_members Keeper_chat_operation.State_name.Failed

let test_a_stop_rechecks_after_the_publisher_finishes () =
  with_slack_stop_batch @@ fun ~owner ~stop ~defer ~check_members ->
  let finish = defer () in
  let pending () =
    let grant = Atomic.make (Ok true) in
    let ticket = Keeper_owner.begin_operation_stop owner ~matches:(fun _ -> true)
        ~authorize:(fun () -> Atomic.get grant)
      |> Result.map_error Keeper_owner_error.error_to_string |> expect_value in
    grant, ticket
  in
  let revoked, first = pending () and uncertain, second = pending () in
  Atomic.set revoked (Ok false);
  Atomic.set uncertain (Error "uncertain");
  finish ();
  (match Keeper_owner.await_operation_stop first, Keeper_owner.await_operation_stop second with
   | Ok (Keeper_owner.Stopped_operations { interrupted = false; cancelled = 0 }),
     Ok (Keeper_owner.Stop_unconfirmed _) -> ()
   | _ -> fail "a deferred cancellation used stale authority");
  check_members Keeper_chat_operation.State_name.Queued;
  (match stop ~pressed_at:"1765400030.000000" ~authorize:(fun () -> Ok true) |> expect_value with
   | { Server_slack_session_stop.interrupted = false; cancelled = 1 } -> ()
   | _ -> fail "a retry should cancel the requeued execution");
  check_members Keeper_chat_operation.State_name.Cancelled

(* RFC a-slack-app-is-one-keepers-agent §3.5: a feedback click is counted
   under the Keeper that answered and its rating. It starts no turn and
   delivers nothing. A click naming a Keeper other than the one whose app
   received it is not counted. *)
let test_a_feedback_click_is_counted () =
  with_control_owner @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let turn = Ids.Turn_ref.make ~trace_id:"trace-7" ~absolute_turn:3 in
  let count ?(keeper_name = "sol") rating =
    Otel_metric_store_core.metric_value_or_zero
      Otel_transport_metric_names.metric_slack_feedback
      ~labels:[ ("keeper", keeper_name); ("rating", Slack_feedback.rating_label rating) ]
      ()
  in
  let click ?(keeper_name = "sol") ?(app = sol_app) ?(user_id = "U0OPERATOR")
      ?(team_id = Some "T123") ?(user_team_id = Some "T123") rating =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app ~deliver:(fun () -> fail "a rating delivers nothing")
      ingress
      ~dispatch_for_delivery:(fun _ -> fun ~channel:_ ~channel_user_id:_
        ~channel_user_name:_ ~channel_workspace_id:_ ~keeper_name:_
        ~idempotency_key:_ ~metadata:_ ~content:_ -> fail "a rating starts no turn")
      ~clock:(Eio.Stdenv.clock env) ~base_dir:base
      (Gw.Feedback_given
         { feedback = { keeper_name; turn; rating }
         ; channel_id = "D777"
         ; message_ts = "1765400020.000100"
         ; user_id; user_team_id; team_id
         })
  in
  let good = count Slack_feedback.Good and bad = count Slack_feedback.Bad in
  List.iter (function
    | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
    | Ok _ | Error _ -> fail "a refused rating is acknowledged")
    [ click ~app:{ sol_app with bot_token = "retired" } Slack_feedback.Good
    ; click ~user_id:"UOTHER" Slack_feedback.Good
    ; click ~user_team_id:None Slack_feedback.Good
    ; click ~user_team_id:(Some "T456") Slack_feedback.Good
    ; click ~team_id:(Some "T456") Slack_feedback.Good ];
  check (float 0.) "refused ratings do not count" good (count Slack_feedback.Good);
  (match click Slack_feedback.Good with
   | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
   | Ok _ | Error _ -> fail "a click is acknowledged as observed");
  check (float 0.) "a good click counts once" (good +. 1.) (count Slack_feedback.Good);
  check (float 0.) "a good click is not a bad one" bad (count Slack_feedback.Bad);
  let luna = count ~keeper_name:"luna" Slack_feedback.Good in
  (match click ~keeper_name:"luna" Slack_feedback.Good with
   | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
   | Ok _ | Error _ -> fail "a click for another Keeper is acknowledged");
  check (float 0.) "sol's app does not rate luna" luna
    (count ~keeper_name:"luna" Slack_feedback.Good)

let test_slack_file_payload_roundtrip () =
  let module Payload = Keeper_chat_operation_payload in
  let route =
    Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "T123")
      ~channel_id:"C123" ~thread_ts:(Some "1700000000.000100") ~user_id:"U123"
    |> expect_value
  in
  let slack_source ~external_message_id =
    Payload.source_to_json ~submitted_by:"slack-user" ~thread_id:"keeper:luna"
      ~continuation_channel:route
      ~surface:
        (Surface_ref.Slack
           { team_id = Some "T123"
           ; channel_id = "C123"
           ; channel_name = None
           ; thread_ts = Some "1700000000.000100"
           })
      ~channel:"slack" ~channel_user_id:"U123" ~channel_user_name:"alice"
      ~channel_workspace_id:"T123" ~conversation_id:None ~external_message_id
      ~workspace_id:(Some "T123") ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> expect_value
  in
  let file =
    Payload.Slack_file
      { file_id = "F0123ABCD"
      ; name = Some "notes.md"
      ; mimetype = Some "text/markdown"
      ; size = Some 42
      }
  in
  let bare =
    Payload.Slack_file
      { file_id = "F0123ABCE"; name = None; mimetype = None; size = None }
  in
  let message = Some "1700000000.000100" in
  let encoded =
    Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
      [ file; bare ]
    |> expect_value
  in
  (match Payload.source_of_json encoded with
   | Ok decoded ->
     check bool "a Slack file and its missing fields round-trip" true
       (decoded.connector_attachments = [ file; bare ])
   | Error detail -> fail detail);
  check bool "rejects a Slack file without external_message_id" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:None)
          [ file ]));
  check bool "rejects a blank file id" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
          [ Payload.Slack_file
              { file_id = " "; name = None; mimetype = None; size = None } ]));
  check bool "rejects a duplicate file id" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
          [ file; file ]));
  check bool "rejects Discord_file on Slack source" true
    (Result.is_error
       (Payload.with_connector_attachments ~source:(slack_source ~external_message_id:message)
          (Payload.discord_files [ "100005" ])));
  let legacy_url_shape =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if String.equal key "connector_attachments" then
                ( key
                , `List
                    [ `Assoc
                        [ "kind", `String "slack_file"
                        ; "file_id", `String "F0123ABCD"
                        ; "name", `String "notes.md"
                        ; "mimetype", `String "text/markdown"
                        ; "size", `Int 42
                        ; "url", `String "https://files.slack.com/files-pri/T123-F0123ABCD/download/notes.md"
                        ]
                    ] )
              else (key, value))
           fields)
    | _ -> fail "encoded source is not an object"
  in
  check bool "refuses legacy Slack attachment carrying a url field" true
    (Result.is_error (Payload.source_of_json legacy_url_shape));
  (* Hard cut: an operation queued before this build kept a stored image
     ID; the reader refuses it rather than reading it another way. *)
  let old_shape =
    match encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (key, value) ->
              if String.equal key "connector_attachments" then
                ( key
                , `List
                    [ `Assoc
                        [ "kind", `String "slack_image"
                        ; "attachment_id", `String ("att_" ^ String.make 64 'a')
                        ]
                    ] )
              else (key, value))
           fields)
    | _ -> fail "encoded source is not an object"
  in
  check bool "refuses the old slack_image attachment" true
    (Result.is_error (Payload.source_of_json old_shape))

let test_inbound_slack_files_ride_the_operation () =
  with_luna_app @@ fun env sw base ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let download_url = "https://files.slack.com/files-pri/T123-F0123ABCD/download/shot.png" in
  let event =
    Gw.Message_create
      { channel_id = "C123"
      ; thread_ts = None
      ; user_id = "U123"
      ; user_name = Some "alice"
      ; text = "look at this"
      ; blocks = Slack_block_text.none
      ; ts = "1765400100.000100"
      ; parent_user_id = None
      ; mentioned_user_ids = [ "U_BOT" ]
      ; mentions_bot = true
      ; bot_id = None
      ; files =
          [ { Gw.if_id = "F0123ABCD"
            ; if_name = Some "shot.png"
            ; if_mimetype = Some "image/png"
            ; if_size = Some 68
            ; if_permalink = Some "https://team.slack.com/files/F0123ABCD"
            ; if_access = Some Gw.Visible
            ; if_url_private = Some "https://files.slack.com/files-pri/T123-F0123ABCD/shot.png"
            ; if_url_private_download = Some download_url; if_preview_url = None
            }
          ; { Gw.if_id = "F0123ABCE"
            ; if_name = None
            ; if_mimetype = None
            ; if_size = None
            ; if_permalink = None
            ; if_access = None
            ; if_url_private = None
            ; if_url_private_download = None; if_preview_url = None
            }
          ]
      ; conversation = Some Gw.Public_channel
      ; team_id = Some "T123"; sender_team_id = None
      ; context_entities = []
      }
  in
  let observed = ref None in
  let fork_candidate = ref None in
  let submit event =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ())
      ~team_id:"T123" ~bot_user_id:"B123" ingress
      ~dispatch_for_delivery:(fun (delivery : Gate_keeper_backend.connector_delivery)
          ~channel ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
          ~keeper_name ~idempotency_key ~metadata:_ ~content ->
        observed := Some (delivery.attachments, content);
        fork_candidate := delivery.fork_candidate;
        queued_receipt ~channel ~keeper_name ~idempotency_key)
      ~clock ~base_dir:base event
  in
  expect_ingress (submit event);
  (match !observed with
   | Some (attachments, content) ->
     check bool "each file rides the operation as Slack named it" true
       (attachments
        = [ Keeper_chat_operation_payload.Slack_file
              { file_id = "F0123ABCD"
              ; name = Some "shot.png"
              ; mimetype = Some "image/png"
              ; size = Some 68
              }
          ; Keeper_chat_operation_payload.Slack_file
              { file_id = "F0123ABCE"; name = None; mimetype = None; size = None }
          ]);
     check bool "the text keeps its file line" true
       (Astring.String.is_infix ~affix:"[file] shot.png" content)
   | None -> fail "the message was not dispatched");
  check bool "a message with files is not a text-only fork" true (!fork_candidate = None);
  let original = !observed in
  let replacement =
    { Gw.if_id = "F_REPLACEMENT"; if_name = Some "new.wav"; if_mimetype = Some "audio/wav"
    ; if_size = Some 123; if_permalink = None; if_access = Some Gw.Visible
    ; if_url_private = None; if_url_private_download = None; if_preview_url = None } in
  let repeated = { replacement with Gw.if_id = "F0123ABCD" } in
  let replay ~ts files =
    observed := None;
    expect_ingress
      (submit (slack_message ~ts ~conversation:(Some Gw.Public_channel) ~text:"" ~files ()))
  in
  List.iter
    (fun files ->
       replay ~ts:"1765400100.000100" files;
       check bool "first file IDs, metadata and text survive a changed retry" true
         (!observed = original);
       check bool "a retry without a file cannot become a fork" true (!fork_candidate = None))
    [ []; [ replacement; repeated; repeated ] ];
  let ts = "1765400100.000101" in
  expect_ingress
    (submit (slack_message ~ts ~conversation:(Some Gw.Public_channel) ~text:"original" ()));
  check bool "text-only fork is available" true (Option.is_some !fork_candidate);
  replay ~ts [ replacement ];
  check bool "the extra file never becomes input" true (!observed = Some ([], "original"));
  check bool "the original fork remains available" true (Option.is_some !fork_candidate);
  let ts = "1765400100.000103" in
  let legacy =
    G.For_testing.record_external_attention ~base_dir:(Filename.concat base "old") ~keeper_name:"luna"
      ~team_id:(Some "T123") ~channel_id:"C123" ~channel_name:None ~thread_ts:None
      ~ts ~user_id:"U123" ~user_name:(Some "operator") ~content:"older file"
      ~mentions_bot:true ~route:"triggered" ~urgency:Keeper_external_attention.Mention
    |> expect_value in
  let legacy_file = Keeper_external_attention.attachment ~name:(Some "old.pdf")
      ~media_type:(Some "application/pdf") ~bytes:None in
  ignore (Keeper_external_attention.record_original ~base_path:base
      { legacy with attachments = Some [legacy_file] } |> expect_value);
  observed := None;
  (match submit (slack_message ~ts ~files:[replacement] ()) with
   | Error (Gw.Retryable_refusal _) -> ()
   | Ok _ -> fail "a row without its original admission cannot authorize a new turn");
  check bool "an unproven file cannot borrow a new ID or become text-only" true (!observed = None);
  let ts = "1765400100.000102" in
  replay ~ts [ replacement; replacement ];
  match !observed with
  | Some ([ Keeper_chat_operation_payload.Slack_file { file_id = "F_REPLACEMENT"; _ } ], _) -> ()
  | Some _ | None -> fail "queued the same file more than once"

let drain_keeper_lane ingress ~keeper_name =
  let done_p, done_r = Eio.Promise.create () in
  (match
     Connector_ingress_lane.submit ingress
       ~lane:(Connector_ingress_lane.Keeper_lane keeper_name)
       ~event_id:{ Connector_ingress_lane.source = "test_barrier"; opaque_id = "drain" }
       (fun () -> Eio.Promise.resolve done_r ())
   with
   | Ok () -> Eio.Promise.await done_p
   | Error error ->
     fail (Connector_ingress_lane.submit_error_to_string error))

let contains_substring haystack needle =
  let hlen = String.length haystack and nlen = String.length needle in
  let rec scan i =
    if i + nlen > hlen then false
    else if String.sub haystack i nlen = needle then true
    else scan (i + 1)
  in
  scan 0

let unused_approval_dispatch _ =
  fun ~channel:_ ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ ->
    fail "tool approval clicks start no turn"

let test_controls_stay_with_the_original_registration () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "luna" and user_id = "U0OPERATOR" and channel_id = "D777" in
  let team_id = Some "T123" and thread_ts = "1765400000.000100" in
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let original = control_registration keeper_name in
  let route =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:team_id
      ~direct_messages_team_id:"T123" ~team_id ~channel_id ~thread_ts:(Some thread_ts)
      ~user_id |> expect_value
  in
  let queue id continuation =
    queue_slack_work base ~keeper_name ~user_id ~id ~channel_id ~thread_ts
      ~continuation ~posted_at:thread_ts
  in
  queue "kmsg-legacy" route;
  queue "kmsg-before-replacement" (bind_control original route);
  let permitted ?(keeper_name = keeper_name) channel =
    match Keeper_tool_approval_gate.origin_of_channel ~keeper_name channel with
    | Keeper_tool_approval_gate.Slack { authorize; _ } -> authorize
    | Non_slack -> fail "the Slack source must remain scoped"
  in
  let before = permitted (bind_control original route) in
  check bool "the owner can answer the original request" true (before ());
  let observation user_id =
    Keeper_continuation_channel.slack ~sender_team_id:None ~team_id ~channel_id:"C123"
      ~thread_ts:(Some thread_ts) ~user_id |> expect_value |> bind_control original
  in
  let owner_observation = observation user_id in
  let observed = permitted owner_observation in
  check bool "a registered owner observation may ask on the dashboard" true (observed ());
  check bool "the observation receives no approval buttons" false
    (Slack_sender_access.may_post_approval (Runtime_account_access.keeper_access_environment ())
       ~keeper:keeper_name ~app_workspace:team_id owner_observation);
  check bool "someone else's channel observation cannot ask" false
    (permitted (observation "UOTHER") ());
  let unknown_dm =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:None
      ~direct_messages_team_id:"T123" ~team_id ~channel_id ~thread_ts:(Some thread_ts)
      ~user_id |> expect_value |> bind_control original
  in
  check bool "an unknown DM is not an observation" false (permitted unknown_dm ());
  let register app_id =
    ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
        ~app_id ~owner:fixture.admin_user_id ~team:"T123" ~user:user_id)
  in
  register "ALUNA";
  check bool "renewing the same live registration preserves the request" true (before ());
  (* Even returning to the same verified app and account starts a new
     registration after the owner has switched to another app. *)
  register "AREPLACEMENT";
  register "ALUNA";
  let current = control_registration keeper_name in
  check bool "the original registration ended" false (String.equal current original);
  check bool "the original waiter no longer has permission" false (before ());
  check bool "the same owner's old observation no longer qualifies" false (observed ());
  check bool "the new registration still admits its owner" true
    (permitted (bind_control current route) ());
  let guest_source =
    Keeper_continuation_channel.slack_direct_message ~sender_team_id:team_id
      ~direct_messages_team_id:"T123" ~team_id ~channel_id ~thread_ts:(Some thread_ts)
      ~user_id:"UOTHER" |> expect_value
  in
  let guest =
    guest_source
    |> bind_control (guest_registration ~keeper:"sol" ~user_id:"UOTHER" ~sender_team_id:team_id ~channel_id)
  in
  check bool "an invited guest's turn may ask on the dashboard" true
    (permitted ~keeper_name:"sol" guest ());
  check bool "an invited guest receives no Slack approval buttons" false
    (Slack_sender_access.may_post_approval (Runtime_account_access.keeper_access_environment ())
       ~keeper:"sol" ~app_workspace:team_id guest);
  check bool "an invited guest cannot inherit the owner's permission" false
    (permitted ~keeper_name:"sol" (bind_control (control_registration "sol") guest_source) ());
  queue "kmsg-current" (bind_control current route);
  let submit event =
    G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
      ~user_directory:(stop_directory team_id)
      ~deliver:(fun () -> fail "a control starts no turn")
      ~approval_registry:(Keeper_tool_approval_registry.create ())
      ~approval_late_store:(Keeper_late_approval.create ())
      ~edit_message:(fun ~channel_id:_ ~ts:_ ~text:_ ~blocks:_ -> fail "stale edit")
      ~post_ephemeral:(fun ~authorize:_ ~channel_id:_ ~user_id:_ ?thread_ts:_ ~text:_ () -> Ok ())
      ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock ~base_dir:base event
  in
  expect_ingress (submit (Gw.Agent_session_stopped
    { user_id; channel_id; thread_ts; event_ts = "1765400010.000000"; team_id }));
  check (list string) "only the turn of this registration can stop"
    [ "kmsg-legacy"; "kmsg-before-replacement" ] (queued_ids base ~keeper_name);
  let approval_id = "ap-before-replacement" and message_ts = "1765400001.000100" in
  let press = Gw.Tool_approval_action
    { channel_id; message_ts; thread_ts = Some thread_ts; user_id; keeper_name; approval_id
    ; decision = Slack_tool_approval.Approve; team_id; user_team_id = team_id }
  in
  let refused registration =
    Slack_tool_approval.register_prompt ~approval_id ~keeper_name ~channel_id ~message_ts
      ~thread_ts ?registration ~tool_call_id:"tc-old" ~tool_call_name:"keeper_shell" ();
    let intact () =
      let find () = Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id in
      let prior = find () |> Option.get in
      (match submit press with
       | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
       | _ -> fail "a replaced or missing registration cannot settle");
      check bool "the press did not claim the pending prompt" true (find () = Some prior)
    in
    intact ();
    ignore (Slack_tool_approval.mark_timed_out ~approval_id ~now:(Eio.Time.now clock)
        ~ttl_sec:Keeper_late_approval.ttl_sec);
    intact ()
  in
  Fun.protect ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () -> refused None; refused (Some original))
;;

(* A person's Keeper shows no approval buttons in Slack. Its owner answers in
   the dashboard, so the question has to get that far. *)
let test_a_persons_keeper_asks_about_a_held_call () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "worker-keeper" and owner_account = "U0MEMBER1" and team = "T123" in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "BWORKER"; bot_app_id = "AWORKER"; team_id = team; bot_name = None
    ; team_name = None }
  in
  Masc_test_rbac_fixture.create_person_keeper fixture ~owner:fixture.worker_user_id
    ~keeper_id:"keeper-w" ~engine_name:keeper_name;
  ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
      ~app_id:bot.bot_app_id ~owner:fixture.worker_user_id ~team ~user:owner_account);
  let start () =
    Slack_apps.upsert_keeper_app ~keeper_name
      (Slack_apps.Starting { bot_token = "worker-credential" })
  in
  let verified () =
    match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
    | Ok () -> ()
    | Error _ -> fail "could not open the person's app"
  in
  start ();
  verified ();
  let registration =
    Authz_record.Hash.to_hex
      (Masc_test_rbac_fixture.slack_owner_link fixture ~keeper:keeper_name)
  in
  let registry = Keeper_tool_approval_registry.create () and asked = ref 0 in
  let settlements = ref [] in
  let held_call ?timeout_sec ?(bound = true) ?(before_answer = Fun.id)
      ?(on_answer = Fun.id) ?(on_settle = Fun.id) ~from answer =
    let route =
      Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
        ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:"D0WORKER"
        ~thread_ts:None ~user_id:from
      |> expect_value
    in
    let route = if bound then bind_control registration route else route in
    let publish = function
      | Keeper_chat_events.Tool_approval_requested { tool_call_id; approval_id; _ } ->
        incr asked;
        before_answer ();
        let answer_as person =
          Keeper_tool_approval_registry.settle registry ~base_path:base ~keeper_name
            ~reviewer:(Outside_text_laws.Masc_person person) ~tool_call_id ~approval_id answer
        in
        check bool "another person cannot decide" false (answer_as fixture.admin_user_id);
        check bool "the owner reaches the waiting call" true (answer_as fixture.worker_user_id);
        (* Start the reload after the decision, before the waiting call resumes. *)
        on_answer ()
      | Keeper_chat_events.Tool_approval_settled { outcome; _ } ->
        settlements := outcome :: !settlements;
        on_settle ()
      | _ -> ()
    in
    let gate =
      Keeper_tool_approval_gate.create
        ~origin:(Keeper_tool_approval_gate.origin_of_channel ~keeper_name route)
        ~registry ~late_approvals:(Keeper_late_approval.create ()) ~publish
        ~redact_text:Fun.id ~clock:(Eio.Stdenv.clock env) ~base_path:base ~keeper_name
        ~timeout_sec
    in
    match
      gate.Keeper_tool_approval_gate.tool_approval
        { Agent_core.Hooks.prompt =
            { question = "Run it?"; because = "this call reaches outside masc" }
        ; invocation =
            Agent_core.Tool_contract.Invocation.create ~tool_use_id:"tc-held" ~turn:1
              ~schedule:
                { Agent_core.Tool_contract.planned_index = 0
                ; batch_index = 0
                ; batch_size = 1
                ; execution_mode = Agent_core.Tool_contract.Serial
                }
              ~completion:Agent_core.Tool_contract.Continue_after_success
        ; tool_name = "keeper_shell"
        ; input = `Assoc []
        }
    with
    | Agent_core.Hooks.Approved -> "approved"
    | Agent_core.Hooks.Denied -> "denied"
    | Agent_core.Hooks.Timed_out -> "timed out"
  in
  check string "the owner approves" "approved"
    (held_call ~from:owner_account Keeper_tool_approval_registry.Approve);
  check string "the owner declines" "denied"
    (held_call ~from:owner_account Keeper_tool_approval_registry.Deny);
  check int "each call was asked about" 2 !asked;
  check string "a turn of another account" "denied"
    (held_call ~from:"UOTHER" Keeper_tool_approval_registry.Approve);
  check string "an old unbound turn cannot borrow today's registration" "denied"
    (held_call ~bound:false ~from:owner_account Keeper_tool_approval_registry.Approve);
  check int "neither turn opened a question" 2 !asked;
  let pending phase =
    settlements := [];
    let started, signal = Eio.Promise.create () in
    let verifying () = start (); Eio.Promise.resolve signal () in
    let call = Eio.Fiber.fork_promise ~sw (fun () ->
      let approve = held_call ~from:owner_account in
      match phase with
      | `Before_question -> verifying (); approve Keeper_tool_approval_registry.Approve
      | `During_review -> approve ~before_answer:verifying Keeper_tool_approval_registry.Approve
      | `On_answer -> approve ~on_answer:verifying Keeper_tool_approval_registry.Approve
      | `On_settle -> approve ~on_settle:verifying Keeper_tool_approval_registry.Approve)
    in
    Eio.Promise.await started;
    Eio.Fiber.yield ();
    check bool "no decision while verifying" false (Eio.Promise.is_resolved call);
    check int "only the unanswered question remains pending"
      (if phase = `During_review then 1 else 0)
      (List.length (Keeper_tool_approval_registry.pending registry));
    call
  in
  let resume call =
    verified ();
    check string "same registration" "approved" (Eio.Promise.await_exn call);
    check bool "one approval settlement" true
      (!settlements = [ Keeper_chat_events.Answered_approve ])
  in
  let before_question = pending `Before_question in
  check int "no question before verification" 2 !asked;
  resume before_question;
  resume (pending `During_review);
  resume (pending `On_answer);
  resume (pending `On_settle);
  let failed = pending `On_answer in
  Slack_apps.set_startup_error (Some "verification failed");
  check string "a failed startup cannot release the call" "denied" (Eio.Promise.await_exn failed);
  check bool "a failed check closes the question" true
    (!settlements = [ Keeper_chat_events.Cancelled ]);
  Slack_apps.set_startup_error None;
  verified ();
  let removed = pending `On_answer in
  Slack_apps.remove_keeper_app ~keeper_name;
  check string "removal stops the approved call" "denied" (Eio.Promise.await_exn removed);
  check bool "the disclosed question is closed once" true
    (!settlements = [ Keeper_chat_events.Cancelled ]);
  start ();
  verified ();
  settlements := [];
  check string "a human denial needs no verification wait" "denied"
    (held_call ~from:owner_account ~on_answer:start Keeper_tool_approval_registry.Deny);
  check bool "the actual denial is retained" true
    (!settlements = [ Keeper_chat_events.Answered_deny ]);
  verified ();
  settlements := [];
  check string "an app verification deadline is not a human denial" "timed out"
    (held_call ~from:owner_account ~timeout_sec:0.01 ~on_answer:start Keeper_tool_approval_registry.Approve);
  check bool "no second chance to answer an already settled request" true
    (!settlements = [ Keeper_chat_events.Cancelled ]);
  verified ();
  let finished = ref false and started, signal = Eio.Promise.create () in
  let on_answer () = start (); Eio.Promise.resolve signal () in
  settlements := [];
  Eio.Fiber.first
    (fun () ->
      ignore (held_call ~from:owner_account ~on_answer Keeper_tool_approval_registry.Approve);
      finished := true)
    (fun () -> Eio.Promise.await started; Eio.Fiber.yield ());
  check bool "the pending check propagates cancellation" false !finished;
  check bool "cancellation closes the question once" true
    (!settlements = [ Keeper_chat_events.Cancelled ]);
  verified ();
  let changed = pending `On_answer in
  ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
      ~app_id:"ANEW" ~owner:fixture.worker_user_id ~team ~user:owner_account);
  ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
      ~app_id:bot.bot_app_id ~owner:fixture.worker_user_id ~team ~user:owner_account);
  verified ();
  check string "a different registration cannot inherit the answer" "denied"
    (Eio.Promise.await_exn changed);
  check bool "the revoked call closes exactly once" true
    (!settlements = [ Keeper_chat_events.Cancelled ])
;;

let test_tool_approval_previous_registration () =
  with_control_fixture @@ fun env sw base fixture ->
  let keeper_name = "luna" and owner = "U0OPERATOR" and team_id = Some "T123" in
  let channel_id = "D777" and thread_ts = "1765400000.000100" in
  let approval_id = "ap-earlier" and message_ts = "1765400001.000100" in
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let original = control_registration keeper_name in
  let reconnect () =
    List.iter (fun app_id ->
      ignore (Masc_test_rbac_fixture.register_slack_owner fixture ~keeper:keeper_name
        ~app_id ~owner:fixture.admin_user_id ~team:"T123" ~user:owner))
      [ "AREPLACEMENT"; "ALUNA" ]
  in
  let notices = ref [] and edits = ref 0 in
  let click user_id decision =
    notices := [];
    let find () = Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id in
    let prior = find () |> Option.get in
    let outcome =
      G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
        ~deliver:(fun () -> fail "approval must not start a turn")
        ~approval_registry:(Keeper_tool_approval_registry.create ())
        ~approval_late_store:(Keeper_late_approval.create ())
        ~edit_message:(fun ~channel_id:_ ~ts:_ ~text:_ ~blocks:_ -> incr edits; Ok ())
        ~post_ephemeral:(fun ~authorize ~channel_id ~user_id ?thread_ts ~text () ->
          if authorize () then notices := (channel_id, user_id, thread_ts, text, authorize) :: !notices;
          Ok ())
        ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock ~base_dir:base
        (Gw.Tool_approval_action
          { channel_id; message_ts; thread_ts = None; user_id; keeper_name; approval_id
          ; decision; team_id; user_team_id = team_id })
    in
    drain_keeper_lane ingress ~keeper_name;
    check bool "the pending prompt survives" true (find () = Some prior);
    check int "the button was not replaced" 0 !edits;
    outcome
  in
  let refused () =
    match click owner Slack_tool_approval.Approve with
    | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
    | _ -> fail "a replaced or missing registration cannot settle"
  in
  let explain () =
    refused ();
    match !notices with
    | [ (channel, recipient, thread, text, authorize) ] ->
      check (triple string string (option string)) "only the owner, on the original message"
        (channel_id, owner, Some thread_ts) (channel, recipient, thread);
      check bool "the reason is a change of registration" true (contains_substring text "이전 Slack 앱 연결");
      reconnect ();
      check bool "even this notice cannot pass a second reconnect" false (authorize ())
    | _ -> fail "expected one private explanation"
  in
  let register ?registration () =
    Slack_tool_approval.register_prompt ~approval_id ~keeper_name ~channel_id ~message_ts
      ~thread_ts ?registration ~tool_call_id:"tc-earlier" ~tool_call_name:"keeper_shell" ()
  in
  Fun.protect ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id) @@ fun () ->
  reconnect ();
  register ();
  refused ();
  check int "no registration is not evidence of a reconnect" 0 (List.length !notices);
  register ~registration:original ();
  explain ();
  (match click "UOTHER" Slack_tool_approval.Deny with
   | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
   | _ -> fail "a bystander was not refused");
  List.iter (fun (_, _, _, text, _) ->
    check bool "a bystander learns no approval state" false (contains_substring text "이전 Slack 앱 연결"))
    !notices;
  ignore (Slack_tool_approval.mark_timed_out ~approval_id ~now:(Eio.Time.now clock)
      ~ttl_sec:Keeper_late_approval.ttl_sec);
  explain ()
;;


let test_tool_approval_authorized_approve_and_deny () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let run_case decision expected_outcome expected_label approval_id =
    let registry = Keeper_tool_approval_registry.create () in
    let late = Keeper_late_approval.create () in
    let module Registry = Keeper_tool_approval_registry in
    let review = ref Registry.Unauthorized in
    let check_reviewer = function
      | Outside_text_laws.Slack_account (Some "T123", "U0OPERATOR") -> !review
      | _ -> Keeper_tool_approval_registry.Unauthorized
    in
    let edits = ref [] in
    let ephemerals = ref [] in
    let registered_p, registered_r = Eio.Promise.create () in
    let outcome_p, outcome_r = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      let outcome =
        Keeper_tool_approval_registry.await_reviewed ~check_reviewer ~base_path:base registry ~clock
          ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
          ~keeper_name:"luna" ~tool_call_id:"tc-1" ~approval_id
          ~tool_name:"keeper_shell" ~args:{|{"cmd":"ls"}|}
          ~question:"Allow?" ~because:"policy" ~timeout_sec:5.0
      in
      Eio.Promise.resolve outcome_r outcome);
    Eio.Promise.await registered_p;
    Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-1"
      ~registration:(control_registration "luna")
      ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
      ~thread_ts:"1765400000.000001" ~message_ts:"1765400020.000100" ();
    Fun.protect
      ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
      (fun () ->
         let click () =
           G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
             ~deliver:(fun () -> fail "tool approval delivers no reply")
             ~approval_registry:registry ~approval_late_store:late
             ~approval_operator_keeper_authorized:true
             ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
               edits := (channel_id, ts, text, blocks) :: !edits;
               Ok ())
             ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
               ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
               Ok ())
             ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
             ~base_dir:base
             (Gw.Tool_approval_action
                { channel_id = "C123"
                ; message_ts = "1765400020.000100"
                ; thread_ts = Some "1765400000.000001"
                ; user_id = "U0OPERATOR"
                ; keeper_name = "luna"
                ; approval_id
                ; decision
                ; team_id = Some "T123"; user_team_id = Some "T123"
                })
         in
         List.iter (fun why ->
           review := Registry.Verification_pending why;
           match click () with
           | Error (Gw.Retryable_refusal _) -> ()
           | Ok _ -> fail "a pending authority check cannot acknowledge the Slack envelope")
           [ Registry.Slack_verification; Registry.Authority_snapshot ];
         drain_keeper_lane ingress ~keeper_name:"luna";
         check int "verification neither edits nor refuses the prompt" 0
           (List.length !edits + List.length !ephemerals);
         review := Registry.Unauthorized;
         (* This account can use the Keeper but cannot yet review this call. *)
         (match click () with
          | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
          | Ok _ | Error _ -> fail "the question's reviewer check must still apply");
         drain_keeper_lane ingress ~keeper_name:"luna";
         check int "no shared edit on a rejected review" 0 (List.length !edits);
         (match !ephemerals with
          | [ ("C123", "U0OPERATOR", Some "1765400000.000001", text) ] ->
            check bool "a private permission notice" true (contains_substring text "권한")
          | _ -> fail "only the presser gets the reviewer refusal");
         ephemerals := [];
         check int "the same question is pending" 1
           (List.length (Keeper_tool_approval_registry.pending ~base_path:base registry));
         (match Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id with
          | Some { settlement = Open; _ } -> ()
          | _ -> fail "the same Slack buttons must remain open");
         review := Registry.Authorized;
         expect_ingress (click ());
         let outcome, reviewer = Eio.Promise.await outcome_p in
         check bool "registry wait settled with expected decision" true
           (outcome = expected_outcome);
         check bool "the decision carries the Slack account that clicked" true
           (reviewer = Some (Outside_text_laws.Slack_account (Some "T123", "U0OPERATOR")));
         (* Second click on already-claimed prompt must not emit a duplicate update. *)
         (match click () with
          | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
          | Ok _ | Error _ -> fail "duplicate click must be ignored");
         drain_keeper_lane ingress ~keeper_name:"luna";
         check int "one ephemeral notice for duplicate click" 1
           (List.length !ephemerals);
         match !edits with
         | [ (ch, ts, _text, blocks) ] ->
           check string "updated channel" "C123" ch;
           check string "updated message_ts" "1765400020.000100" ts;
           let wire = Yojson.Safe.to_string (`List blocks) in
           check bool "buttons removed on chat.update" false
             (contains_substring wire "\"actions\"");
           check bool "outcome label rendered" true
             (contains_substring wire expected_label);
           check bool "operator actor mention rendered" true
             (contains_substring wire "<@U0OPERATOR>")
         | _ -> fail "expected exactly one chat.update after settlement")
  in
  run_case Slack_tool_approval.Approve
    (Keeper_tool_approval_registry.Answered Keeper_tool_approval_registry.Approve)
    "승인됨" "ap-auth-approve";
  run_case Slack_tool_approval.Deny
    (Keeper_tool_approval_registry.Answered Keeper_tool_approval_registry.Deny)
    "거절됨" "ap-auth-deny"

let test_tool_approval_bystander_refused_and_requester_still_settles () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-bystander-guard" in
  let edits = ref [] in
  let ephemerals = ref [] in
  let registered_p, registered_r = Eio.Promise.create () in
  let outcome_p, outcome_r = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      Keeper_tool_approval_registry.await ~base_path:base registry ~clock
        ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
        ~keeper_name:"luna" ~tool_call_id:"tc-priv" ~approval_id
        ~tool_name:"keeper_shell" ~args:{|{"cmd":"rm -rf /tmp/x"}|}
        ~question:"Allow?" ~because:"policy" ~timeout_sec:5.0
    in
    Eio.Promise.resolve outcome_r outcome);
  Eio.Promise.await registered_p;
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-priv"
    ~registration:(control_registration "luna")
    ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
    ~thread_ts:"1765400000.000010" ~message_ts:"1765400020.000200" ();
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let click ?(app = luna_app) ?(team_id = Some "T123") ~operator_keeper_authorized ~user_id decision =
         G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app
           ~deliver:(fun () -> fail "tool approval delivers no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:operator_keeper_authorized
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
             ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id = "C123"
              ; message_ts = "1765400020.000200"
              ; thread_ts = Some "1765400000.000010"
              ; user_id
              ; keeper_name = "luna"
              ; approval_id
              ; decision
              ; team_id; user_team_id = Some "T123"
              })
       in
       List.iter (fun (app, team_id) ->
         match click ~app ~team_id ~operator_keeper_authorized:true
                 ~user_id:"U0OPERATOR" Slack_tool_approval.Approve with
         | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
         | Ok _ | Error _ -> fail "an old app or foreign team cannot resolve this approval")
         [ { luna_app with bot_token = "retired" }, Some "T123"; luna_app, Some "T456" ];
       (* External requester under Mention_or_thread MUST NOT self-approve. *)
       (match
          click ~operator_keeper_authorized:true
            ~user_id:"U_REQ" Slack_tool_approval.Approve
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "external user self-approval must fail closed");
       (* A bystander MUST NOT settle. *)
       (match
          click ~operator_keeper_authorized:true
            ~user_id:"U_BYSTANDER" Slack_tool_approval.Approve
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "bystander click must be ignored");
       (* Registered owner MUST NOT settle a Person Keeper. *)
       (match
          click ~operator_keeper_authorized:false
            ~user_id:"U0OPERATOR" Slack_tool_approval.Approve
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "a Person Keeper takes no approval from Slack");
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "wait remains pending after all unauthorized clicks" 1
         (List.length (Keeper_tool_approval_registry.pending ~base_path:base registry));
       check int "the prompt message is not changed on unauthorized refusals" 0
         (List.length !edits);
       check int "ephemeral refusal sent to each unauthorized clicker" 3
         (List.length !ephemerals);
       (* Registered owner on Operator Keeper settles the wait. *)
       expect_ingress
         (click ~operator_keeper_authorized:true
            ~user_id:"U0OPERATOR" Slack_tool_approval.Approve);
       check bool "configured operator settles the wait" true
         (Eio.Promise.await outcome_p
          = Keeper_tool_approval_registry.Answered
              Keeper_tool_approval_registry.Approve);
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "chat.update ran once for authorized operator" 1 (List.length !edits))

let test_tool_approval_uses_registered_owner () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-unattributed" in
  let edits = ref [] in
  let ephemerals = ref [] in
  let registered_p, registered_r = Eio.Promise.create () in
  let outcome_p, outcome_r = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      Keeper_tool_approval_registry.await ~base_path:base registry ~clock
        ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
        ~keeper_name:"luna" ~tool_call_id:"tc-u" ~approval_id
        ~tool_name:"keeper_shell" ~args:"{}" ~question:"Allow?" ~because:"policy"
        ~timeout_sec:5.0
    in
    Eio.Promise.resolve outcome_r outcome);
  Eio.Promise.await registered_p;
  (* Only the registered owner of an Operator Keeper can approve. A
     trigger policy decides which messages start turns, never who approves. *)
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-u"
    ~registration:(control_registration "luna")
    ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
    ~message_ts:"1765400020.000300" ();
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let click ?(operator_keeper_authorized = true) ~user_id () =
         G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
           ~deliver:(fun () -> fail "no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:operator_keeper_authorized
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
             ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id = "C123"
              ; message_ts = "1765400020.000300"
              ; thread_ts = None
              ; user_id
              ; keeper_name = "luna"
              ; approval_id
              ; decision = Slack_tool_approval.Approve
              ; team_id = Some "T123"; user_team_id = Some "T123"
              })
       in
       (match click ~user_id:"UUNKNOWN" () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "an unknown sender cannot approve");
       (match click ~user_id:"U_ANY" () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "a channel participant cannot approve");
       (match click ~user_id:"U_OTHER" () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "a different sender cannot approve");
       (match
          click ~operator_keeper_authorized:false
            ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "Person Keeper must fail closed");
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "still pending after all unauthorized attempts" 1
         (List.length (Keeper_tool_approval_registry.pending ~base_path:base registry));
       check int "no chat.update while unauthorized" 0 (List.length !edits);
       check int "ephemeral refusal sent for every unauthorized click" 4
         (List.length !ephemerals);
       expect_ingress (click ~user_id:"U0OPERATOR" ());
       check bool "registered owner settles the wait" true
         (Eio.Promise.await outcome_p
          = Keeper_tool_approval_registry.Answered
              Keeper_tool_approval_registry.Approve);
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "chat.update ran once for operator" 1 (List.length !edits))

let test_tool_approval_app_channel_keeper_and_spoof_guards () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-spoof-guard" in
  let edits = ref [] in
  let ephemerals = ref [] in
  let registered_p, registered_r = Eio.Promise.create () in
  let outcome_p, outcome_r = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      Keeper_tool_approval_registry.await ~base_path:base registry ~clock
        ~on_registered:(fun () -> Eio.Promise.resolve registered_r ())
        ~keeper_name:"sol" ~tool_call_id:"tc-sol" ~approval_id
        ~tool_name:"keeper_shell" ~args:"{}" ~question:"Allow?" ~because:"policy"
        ~timeout_sec:5.0
    in
    Eio.Promise.resolve outcome_r outcome);
  Eio.Promise.await registered_p;
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-sol"
    ~registration:(control_registration "sol")
    ~keeper_name:"sol" ~tool_call_name:"keeper_shell" ~channel_id:"D777"
    ~message_ts:"1765400020.000400" ();
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let send ?(app = sol_app) ~channel_id ~message_ts ~keeper_name
           ~approval_id ~user_id () =
         G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app ~deliver:(fun () -> fail "no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:true
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id ~user_id ?thread_ts ~text () ->
             ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id
              ; message_ts
              ; thread_ts = None
              ; user_id
              ; keeper_name
              ; approval_id
              ; decision = Slack_tool_approval.Approve
              ; team_id = Some "T123"; user_team_id = Some "T123"
              })
       in
       (* A click naming sol from another channel -> rejected. *)
       (match
          send ~channel_id:"C123" ~message_ts:"1765400020.000400"
            ~keeper_name:"sol" ~approval_id ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "cross-keeper click on another channel must be ignored");
       (* Forged message_ts in the right channel -> rejected. *)
       (match
          send ~channel_id:"D777" ~message_ts:"1765400099.999999"
            ~keeper_name:"sol" ~approval_id ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "forged message_ts must be ignored");
       (* Unknown approval_id -> ephemeral notice, never calls edit_message. *)
       (match
          send ~channel_id:"D777" ~message_ts:"1765400020.000400"
            ~keeper_name:"sol" ~approval_id:"ap-unknown" ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "unknown approval_id must be ignored");
       drain_keeper_lane ingress ~keeper_name:"sol";
       check int "no chat.update for spoofed or unknown clicks" 0
         (List.length !edits);
       check int "ephemeral sent for unknown/expired approval_id" 1
         (List.length !ephemerals);
       (* Only sol's app settles sol's prompt: another Keeper's app is
          refused, and so is a click naming another Keeper. *)
       (match
          send ~app:luna_app ~channel_id:"D777"
            ~message_ts:"1765400020.000400" ~keeper_name:"sol" ~approval_id
            ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "another Keeper's app must not settle sol's prompt");
       (match
          send ~channel_id:"D777"
            ~message_ts:"1765400020.000400" ~keeper_name:"luna" ~approval_id
            ~user_id:"U0OPERATOR" ()
        with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "an app must reject another keeper name");
       expect_ingress
         (send ~channel_id:"D777" ~message_ts:"1765400020.000400"
            ~keeper_name:"sol" ~approval_id ~user_id:"U0OPERATOR" ());
       check bool "the Keeper's app settles its own wait" true
         (Eio.Promise.await outcome_p
          = Keeper_tool_approval_registry.Answered
              Keeper_tool_approval_registry.Approve);
       drain_keeper_lane ingress ~keeper_name:"sol";
       check int "chat.update ran once via the Keeper's app" 1 (List.length !edits))

let test_tool_approval_late_answer_remembered () =
  with_control_owner @@ fun env sw base ->
  let clock = Eio.Stdenv.clock env in
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let registry = Keeper_tool_approval_registry.create () in
  let late = Keeper_late_approval.create () in
  let approval_id = "ap-late-1" in
  let args_json = `Assoc [ "cmd", `String "status" ] in
  let now = Eio.Time.now clock in
  let slack_registration = control_registration "luna" in
  Keeper_late_approval.note_timed_out late ~now ~slack_registration
    ~slack_owner_registration:slack_registration
    ~base_path:base ~keeper_name:"luna" ~tool_call_id:"tc-late" ~approval_id
    ~tool_name:"keeper_shell" ~args:args_json ();
  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"tc-late"
    ~registration:slack_registration
    ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"C123"
    ~message_ts:"1765400020.000500" ~now ();
  (* Simulate Keeper_chat_slack processing Tool_approval_settled { Timed_out }. *)
  ignore
    (Slack_tool_approval.mark_timed_out ~now
       ~ttl_sec:Keeper_late_approval.ttl_sec ~approval_id
     : Slack_tool_approval.active_prompt option);
  let edits = ref [] in
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id)
    (fun () ->
       let send_click () =
         G.For_testing.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app
           ~deliver:(fun () -> fail "no reply")
           ~approval_registry:registry ~approval_late_store:late
           ~approval_operator_keeper_authorized:true
           ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
             edits := (channel_id, ts, text, blocks) :: !edits;
             Ok ())
           ~post_ephemeral:(fun ~authorize:_ ~channel_id:_ ~user_id:_ ?thread_ts:_ ~text:_ () ->
             Ok ())
           ingress ~dispatch_for_delivery:unused_approval_dispatch ~clock
           ~base_dir:base
           (Gw.Tool_approval_action
              { channel_id = "C123"
              ; message_ts = "1765400020.000500"
              ; thread_ts = None
              ; user_id = "U0OPERATOR"
              ; keeper_name = "luna"
              ; approval_id
              ; decision = Slack_tool_approval.Approve
              ; team_id = Some "T123"; user_team_id = Some "T123"
              })
       in
       let keeper_name = luna_app.keeper_name in
       let bot, token = Option.get (Slack_apps.open_keeper_bot ~keeper_name) in
       let pending bot_token bot =
         Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Bot_checked { bot_token; bot })
       in
       let raw_socket app =
         G.For_testing.from_current_socket ~app (fun () -> fail "an unverified socket submitted work")
       in
       let ignored = function
         | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> ()
         | Ok _ | Error _ -> fail "a displaced app must not keep this click pending"
       in
       let retry = function
         | Error (Gw.Retryable_refusal _) -> ()
         | Ok _ -> fail "the current socket must retry after verification"
       in
       pending token { bot with team_id = "TREPLACEMENT" };
       ignored (raw_socket luna_app);
       pending "other-credential" bot;
       ignored (raw_socket luna_app);
       ignored (send_click ());
       pending token bot;
       retry (raw_socket luna_app);
       retry (send_click ());
       check int "no edit before verification" 0 (List.length !edits);
       check bool "the late question remains available" true
         (Option.is_some (Slack_tool_approval.find_prompt ~now ~approval_id));
       (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
        | Ok () -> ()
        | Error _ -> fail "the original app did not reopen");
       expect_ingress (send_click ());
       (* A second late click is consumed and ignored. *)
       (match send_click () with
        | Ok (Gw.Intentionally_ignored Gw.Observational_event) -> ()
        | Ok _ | Error _ -> fail "second late click must be ignored");
       drain_keeper_lane ingress ~keeper_name:"luna";
       check int "chat.update replaced buttons once on late approval" 1
         (List.length !edits);
       check bool "a Slack decision cannot authorize an ordinary call" true
         (Keeper_late_approval.take late ~now:(Eio.Time.now clock)
            ~base_path:base ~keeper_name:"luna" ~tool_name:"keeper_shell"
            ~args:args_json () = None);
       let retry () =
         Keeper_late_approval.take_reviewed late ~now:(Eio.Time.now clock) ~slack_registration
           ~base_path:base ~keeper_name:"luna" ~tool_name:"keeper_shell"
           ~args:args_json ()
       in
       check bool "the retry carries the Slack account that approved" true
         (retry ()
          = Some (Keeper_tool_approval_registry.Approve,
                  Some (Outside_text_laws.Slack_account (Some "T123", "U0OPERATOR"))));
       check bool "the same approval cannot be used twice" true (retry () = None))

let () =
  run "server_slack_trigger_policy"
    [ ( "resolved_trigger_policy (env > TOML > default)"
      , [ test_case "with_env restores unset" `Quick test_with_env_restores_unset
        ; test_case "valid values resolve through strict grammar" `Quick
            test_valid_values_parse_through
        ; test_case "invalid value => load error (no silent default)" `Quick
            test_invalid_value_is_load_error
        ; test_case "a policy that names a person => load error" `Quick
            test_policy_that_names_a_person_is_load_error
        ; test_case "blank value => unset" `Quick test_blank_value_is_unset
        ; test_case "all unset => default" `Quick test_all_unset_is_default
        ] )
    ; ( "runtime.toml loading"
      , [ test_case "missing file => typed missing" `Quick
            test_missing_runtime_toml_is_typed_missing
        ; test_case "dangling symlink => unreadable" `Quick
            test_dangling_runtime_toml_symlink_is_unreadable
        ; test_case "missing key => deliberate no-config" `Quick
            test_missing_key_is_deliberate_no_config
        ; test_case "malformed file => error" `Quick
            test_malformed_runtime_toml_is_error
        ; test_case "valid file => configured policy" `Quick
            test_valid_runtime_toml_loads_policy
        ; test_case "wrong field type => error" `Quick
            test_wrong_type_runtime_toml_is_error
        ; test_case "wrong Slack table type => error" `Quick
            test_wrong_type_slack_parent_is_error
        ; test_case "invalid policy value => error" `Quick
            test_invalid_runtime_toml_policy_is_error
        ; test_case "startup error => offline with error" `Quick
            test_startup_error_is_operator_visible
        ] )
    ; ( "ingress handoff"
      , [ test_case "strict original history failure withholds ACK" `Quick test_unreadable_original_history_is_not_absence
        ; test_case "policy change beyond tail window keeps original ambient admission" `Quick test_policy_changed_retry_preserves_original_ambient
        ; test_case "policy change keeps original durable operation" `Quick test_policy_changed_retry_preserves_original_operation
        ; test_case "unknown original route refuses ACK" `Quick test_unknown_original_route_refuses_ack
        ; test_case "a post that calls the owner follows its cable" `Quick
            test_a_call_of_the_owner_follows_its_cable
        ; test_case "a post that calls the owner waits for readable patches" `Quick
            test_a_call_of_the_owner_waits_for_readable_patches
        ; test_case "a waiting post that calls the owner reads its cable again" `Quick
            test_a_waiting_call_of_the_owner_checks_its_cable_again
        ; test_case "one app assignment and one first URL per save" `Quick
            test_checked_slack_app_has_one_first_url
        ; test_case "a checked file blocks duplicate saves before hello and after failure" `Quick
            test_file_bot_reserves_app_before_hello_and_after_failure
        ; test_case "only a failed first handshake releases a provisional app ID" `Quick
            test_a_failed_handshake_releases_only_the_provisional_app_id
        ; test_case "saved and legacy Slack apps during restart" `Quick
            test_reservations_cover_identification_and_legacy_rotations
        ; test_case "an opening call retries only what may pass" `Quick
            test_an_opening_call_retries_only_what_may_pass
        ; test_case "a Keeper app's event reaches its Keeper from any channel" `Quick
            test_a_keeper_app_event_reaches_its_keeper_from_any_channel
        ; test_case "only a channel message is a Slack fork candidate" `Quick
            test_only_a_channel_message_is_a_slack_fork_candidate
        ; test_case "stdio settles discovery without a socket" `Quick
            test_stdio_discovery_settles_without_a_socket
        ; test_case "a restored reply waits for app discovery and verification" `Quick
            test_resumed_slack_reply_waits_for_its_app
        ; test_case "a Keeper writes with its own app's token" `Quick
            test_a_keeper_writes_with_its_own_apps_token
        ; test_case "an app file needs both tokens" `Quick test_an_app_file_needs_both_tokens
        ; test_case "app files decide which apps start" `Quick
            test_app_files_decide_which_apps_start
        ; test_case "a thread reply is a turn only in a joined thread" `Quick
            test_a_thread_reply_is_a_turn_only_in_a_joined_thread
        ; test_case "a reply to another app's bot is ambient" `Quick
            test_a_reply_to_another_apps_bot_is_ambient
        ; test_case "a dropped mention still joins its thread" `Quick
            test_a_dropped_mention_still_joins_its_thread
        ; test_case "a joined thread is read back from the attention log" `Quick
            test_a_joined_thread_is_read_back_from_the_attention_log
        ; test_case "an unreadable attention log withholds the thread ACK" `Quick
            test_an_unreadable_attention_log_withholds_the_thread_ack
        ; test_case "transport refusal and exception withhold ACK" `Quick test_transport_refusal_and_exception_withhold_ack
        ; test_case "a reaction being read holds up no message" `Quick test_a_reaction_being_read_holds_up_no_message
        ; test_case "a stop waits for a bounded identity read" `Quick
            test_a_stop_waits_for_identity_without_blocking_messages
        ; test_case "socket shutdown cancels a pending stop" `Quick
            test_socket_shutdown_cancels_a_pending_stop
        ; test_case "a reaction's failed ACK leaves the gateway running" `Quick test_a_reactions_failed_ack_leaves_the_gateway_running
        ; test_case "a personal Keeper records ambient messages without waking" `Quick
            test_personal_keeper_records_ambient_without_waking
        ; test_case "ambient original survives lost ACK and consumption" `Quick test_ambient_original_survives_lost_ack_and_consumption
        ; test_case "ambient mentions read by names seen before" `Quick test_ambient_mentions_read_by_names_seen_before
        ; test_case "partial ambient failure keeps original without ACK" `Quick test_partial_ambient_failure_retains_original_without_ack
        ; test_case "triggered unproven reply withholds ACK" `Quick test_triggered_unproven_dispatch_withholds_ack
        ; test_case "an app's message retains exact Slack ts" `Quick
            test_an_app_message_queues_exact_slack_ts
        ; test_case "a missing author name is not replaced by the id" `Quick
            test_a_missing_author_name_is_not_replaced_by_the_id
        ; test_case "a name seen once is remembered" `Quick
            test_a_name_seen_once_is_remembered
        ; test_case "own bot mention reads as its Keeper" `Quick
            test_own_bot_mention_reads_as_its_keeper
        ; test_case "ambient receipt uses the event workspace without changing the route" `Quick
            test_ambient_workspace_does_not_rewrite_attention
        ; test_case "both lanes record a message's files" `Quick
            test_both_lanes_record_the_files_of_a_message
        ; test_case "only the original author's words produce mentions" `Quick
            test_only_authored_mentions_survive_enrichment_and_retry
        ; test_case "a DM reaches the app's Keeper" `Quick
            test_a_direct_message_reaches_the_apps_keeper
        ; test_case "a DM recovered from the ambient lane stays a DM" `Quick
            test_a_recovered_direct_message_stays_a_direct_message
        ; test_case "message and app_mention keep the original admission" `Quick
            test_message_and_mention_keep_the_first_admission
        ; test_case "a previous file receipt is confirmed without dispatch" `Quick
            test_an_older_file_receipt_is_verified_without_dispatch
        ; test_case "a previous ambient receipt needs both commits" `Quick
            test_an_older_ambient_receipt_needs_both_commits
        ; test_case "a DM's turn posts back into its DM" `Quick
            test_a_dms_turn_posts_back_into_its_dm
        ; test_case "a Keeper's own app posts by id and refuses names" `Quick
            test_own_app_keeper_posts_by_id_and_refuses_names
        ; test_case "viewing context metadata and observational agent_view events" `Quick
            test_viewing_context_metadata_and_observational_agent_events
        ; test_case "viewing context cache populated by app_context_changed/app_home_opened and consulted on inbound" `Quick
            test_viewing_context_cache_populated_and_consulted_on_inbound
        ; test_case "a feedback click is counted" `Quick test_a_feedback_click_is_counted
        ; test_case "authorized Slack click settles Approve and Deny" `Quick
            test_tool_approval_authorized_approve_and_deny
        ; test_case "only the current owner can see why an earlier approval button was refused" `Quick
            test_tool_approval_previous_registration
        ; test_case "controls stay with the original Slack registration" `Quick
            test_controls_stay_with_the_original_registration
        ; test_case "a person's Keeper asks about a held call" `Quick
            test_a_persons_keeper_asks_about_a_held_call
        ; test_case "unauthorized bystander in a channel cannot settle" `Quick
            test_tool_approval_bystander_refused_and_requester_still_settles
        ; test_case "only the registered owner approves" `Quick
            test_tool_approval_uses_registered_owner
        ; test_case "app, channel, keeper, and message_ts spoof guards" `Quick
            test_tool_approval_app_channel_keeper_and_spoof_guards
        ; test_case "late Slack click after timeout remembers once for retry" `Quick
            test_tool_approval_late_answer_remembered
        ; test_case "the stop button stops only its thread's work" `Quick
            test_the_stop_button_stops_only_its_threads_work
        ; test_case "a Slack Connect guest stops only their current invitation" `Quick
            test_a_guest_stops_only_their_own_invitation
        ; test_case "a stop checks every running and requeued batch member" `Quick
            test_a_stop_checks_every_frozen_member
        ; test_case "a running stop requires live authority" `Quick
            test_a_stop_rechecks_before_interrupting
        ; test_case "a deferred stop rechecks after the publisher finishes" `Quick
            test_a_stop_rechecks_after_the_publisher_finishes
        ; test_case "Slack file operation payload roundtrip, validation, hard cut" `Quick
            test_slack_file_payload_roundtrip
        ; test_case "inbound Slack files ride the operation without a download" `Quick
            test_inbound_slack_files_ride_the_operation
        ] )
    ; ( "params_plane"
      , [ test_case "start without transport publishes configuration and keeps overrides" `Quick
            test_start_without_transport_publishes_configured_policy
        ; test_case "start without token keeps the strict policy error" `Quick
            test_start_without_token_preserves_policy_error
        ; test_case "configured answers without an override" `Quick
            test_configured_answers_without_override
        ; test_case "override wins over configured" `Quick
            test_override_wins_over_configured
        ; test_case "clear returns to configured" `Quick
            test_clear_returns_to_configured
        ; test_case "status follows set, clear and post-commit audit failure" `Quick
            test_status_follows_param_set_clear_and_failed_audit
        ] )
    ]
