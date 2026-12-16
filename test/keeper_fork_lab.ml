(** Disposable Keeper and local model used by the admission and loopback
    exercises. The server URL is always loopback. The caller owns the
    process and its temporary workspace. *)
open Masc

let keeper = "presenter"
let trace = "conversation"
let route = "lab.qwen"
let require = function Ok x -> x | Error why -> failwith why

let runtime ~base_path ~port =
  if port < 1 || port > 65535 then invalid_arg "invalid loopback port";
  let catalog =
    "[[models]]\nmodel_id=\"local-fork\"\nprovider_name=\"lab\"\nbase=\"openai_chat\"\nmax_context_tokens=4096\nmax_output_tokens=64\nsupports_tools=true\nsupports_native_streaming=false\n" in
  Agent_core.Llm_provider.Model_catalog.of_toml_string ~source:"fork-test" catalog
    |> require |> (fun models -> Agent_core.Llm_provider.Catalog_snapshot.publish
      (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers:None));
  let path = Filename.concat base_path "runtime.toml" in
  Out_channel.with_open_bin path (fun output -> Printf.fprintf output {|[runtime]
default = "lab.qwen"
[runtime.assignments]
presenter = "lab.qwen"
[providers.lab]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
[models.qwen]
api-name = "local-fork"
max-context = 4096
tools-support = true
streaming = false
[lab.qwen]
max-concurrent = 4
is-default = true
|} port);
  (match Runtime.init_default ~config_path:path with Ok () -> () | Error why -> failwith why)
;;

type t =
  { base_path:string; config:Workspace.config; uid:Keeper_id.Uid.t
  ; settings:string; database:Keeper_fork_store.t }

let enroll lab slots =
  Fs_compat.save_file (Filename.concat lab.settings "keeper-forks.toml")
    (Printf.sprintf {|[keepers.presenter]
keeper_id = "%s"
slots = %d
[keepers.presenter.slack]
"123" = ["456", "654"]
[keepers.presenter.discord]
"123" = ["456", "654"]
|} (Keeper_id.Uid.to_string lab.uid) slots)
;;

let install ~sw ~base_path ~slots =
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some keeper));
  let directory = Common.masc_dir_from_base_path ~base_path in
  let settings = Filename.concat directory "config" in
  Fs_compat.mkdir_p (Filename.concat settings "keepers");
  Fs_compat.save_file (Filename.concat settings "keepers/presenter.toml")
    {|[keeper]
name = "presenter"
instructions = "방송 편집자. 확인된 정보로만 답한다."
sandbox_profile = "docker"
sandbox_image = "base"
|};
  let uid = Keeper_id.Uid.generate () in
  let meta = require (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name",`String keeper;"trace_id",`String trace;
              "keeper_id",`String (Keeper_id.Uid.to_string uid)])) in
  ignore (Keeper_registry.For_testing.register ~base_path keeper meta);
  Eio.Switch.on_release sw Keeper_registry.For_testing.clear;
  let module O = Keeper_owner_registry in
  ignore (O.install_from_store ~sw ~operation_runner:None config
          |> Result.map_error O.install_error_to_string |> require);
  ignore (O.create_meta ~base_path meta |> Result.map_error O.command_error_to_string
          |> require |> Option.get);
  let database = Keeper_fork_store.open_store ~directory
    |> Result.map_error Keeper_fork_store.describe |> require in
  let lab = {base_path;config;uid;settings;database} in
  enroll lab slots;
  lab
;;

let with_runtime ~port run =
  let base_path = Filename.temp_dir "test-fork-" ".lab" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.ensure_rng_initialized ();
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  runtime ~base_path ~port;
  run ~sw ~base_path env
;;

module D = Keeper_fork_dialogue
module Channel = Keeper_continuation_channel

let address ?(channel="456") ?(speaker="789") route message =
  D.address ~route ~workspace:"123" ~channel ~speaker ~receiver:"200" ~message |> require
;;

let submit ?operation ?(eligible=true) ?(metadata=[]) lab ~(address:D.address) ~content =
  let channel_id = address.channel and user_id = address.speaker in
  let workspace_id = Some address.workspace in
  let continuation_channel,surface,conversation_id = match address.route with
    | Slack {root;sender_team;_} ->
      let team_id = workspace_id and thread_ts = Some root in
      require (Channel.slack ~team_id ~channel_id ~thread_ts ~user_id ~sender_team_id:sender_team),
      Surface_ref.Slack {team_id;channel_id;channel_name=None;thread_ts},
      Keeper_fork_channel.slack_conversation_id ~channel_id
    | Discord {parent;_} ->
      let guild_id = workspace_id and parent_channel_id = parent in
      let thread_id = Option.map (fun _ -> channel_id) parent in
      require (Channel.discord ~guild_id ~channel_id ~user_id ~parent_channel_id ~thread_id
                 ~reply_to_message_id:address.message ()),
      Surface_ref.Discord {guild_id;channel_id;channel_name=None;parent_channel_id;thread_id},
      Keeper_discord_conversation.id ~guild_id ~channel_id in
  let fork_candidate = if eligible then Some address else None in
  let delivery : Gate_keeper_backend.connector_delivery =
    { continuation_channel;surface;conversation_id=Some conversation_id
    ; external_message_id=Some address.message;attachments=[];workspace_id;fork_candidate } in
  let clock = Option.get (Eio_context.get_clock_opt ()) in
  let idempotency_key = Option.value operation ~default:(D.operation address) in
  Gate_keeper_backend.accept_connector ~delivery ~clock ~config:lab.config
    ~channel:(D.network address) ~channel_user_id:user_id ~channel_user_name:"Host"
    ~channel_workspace_id:address.workspace ~keeper_name:keeper ~idempotency_key
    ~metadata:(("mentions_bound_keeper","true")::metadata) ~content
;;

let request = function
  | Gate_protocol.Reply {message_request=Some request;_} -> request
  | Reply {message_request=None;_} -> failwith "missing receipt"
  | Keeper_error_result detail -> failwith detail
  | Unavailable_result -> failwith "Keeper is unavailable"
;;
