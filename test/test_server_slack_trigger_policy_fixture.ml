open Alcotest
open Masc

module State = Channel_gate_slack_state

external unsetenv : string -> unit = "masc_test_unsetenv"

(* A call that does not test viewing contexts gets a cache of its own, so no
   test sees another's. *)
let fresh_context_cache () = Slack_context_cache.create ~max_entries:16 ()

(* A message without files: the Keeper reads what was written. *)
let record_external_attention ~content =
  Server_slack_original_messages.record_external_attention ~admission:[]
    ~activity_team_id:None ~content ~authored_text:content ~text:content ~files:[]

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
let luna_app : Server_slack_gateway_app.gateway_app = { Server_slack_gateway_app.keeper_name = "luna"; team_id = "T123"; bot_token = "xoxb-test" }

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

module Gw = Slack_gateway_state

let expect_value = function Ok value -> value | Error detail -> fail detail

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
  fun ?team_id event -> Server_slack_event_intake.submit_ambient_event ~app:luna_app ?team_id ingress
    ~dispatch_for_delivery:(fun _delivery -> fun ~channel:_ ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name:_ ~idempotency_key:_ ~metadata:_ ~content:_ ->
      fail "original ambient work must not become a triggered operation")
    ~clock:(Eio.Stdenv.clock env) ~base_dir:base event

let pending_queue base =
  Keeper_registry_event_queue.snapshot_result ~base_path:base "luna" |> expect_value
  |> Keeper_event_queue.to_list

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
    Server_slack_event_intake.submit_thread_message ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ~team_id:"T123"
      ~bot_user_id:"UBOT" ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock
      ~base_dir:base event in
  let mention event =
    Server_slack_event_intake.submit_event ~context_cache:(fresh_context_cache ()) ~app:luna_app ~deliver:(fun () -> ()) ~team_id:"T123" ~bot_user_id:"UBOT"
      ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir:base event in
  reply, mention

let recording_dispatch () =
  let dispatched = ref [] in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata:_ ~content:_ =
    dispatched := keeper_name :: !dispatched;
    queued_receipt ~channel ~keeper_name ~idempotency_key in
  dispatch, fun () -> List.rev !dispatched

(* RFC a-slack-app-is-one-keepers-agent §3.3: the stop button of an agent
   session stops that thread's work and nothing else. Driven through
   [submit_event] with the event Slack sends, against real Owners whose
   queues hold the work: [sol]'s app receives a DM, [luna]'s the channel
   C123. Nothing runs ([operation_runner:None]), so the work stays queued
   and the stop cancels it. *)
let sol_app : Server_slack_gateway_app.gateway_app = { Server_slack_gateway_app.keeper_name = "sol"; team_id = "T123"; bot_token = "xoxb-sol" }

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

let queued_ids base ~keeper_name =
  Keeper_owner_registry.list_queued_operations ~base_path:base ~keeper_name
    ~after_sequence:None ~limit:10
  |> Result.map_error Keeper_owner_registry.command_error_to_string
  |> expect_value
  |> List.map (fun (operation : Keeper_chat_operation.t) ->
       Keeper_chat_operation.Operation_id.to_string operation.operation_id)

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
  Slack_apps.set_keeper_apps ~folder_problems:[] (List.map (fun (app : Server_slack_gateway_app.gateway_app) ->
    app.keeper_name, Slack_apps.Starting {bot_token = app.bot_token}) apps);
  List.iter (fun (app : Server_slack_gateway_app.gateway_app) ->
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
