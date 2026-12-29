(** Disposable Keeper and local model used by the admission and loopback
    exercises. The server URL is always loopback. The caller owns the
    process and its temporary workspace. *)
open Masc

let keeper = "presenter"
let trace = "conversation"

(* The order the Keeper is assigned, and the runtime that answers for it. *)
let route = "main"
let runtime_id = "lab.local-fork"

let require = function Ok x -> x | Error why -> failwith why

let configure_runtime ~base_path ~port ~request_max_tokens =
  if port < 1 || port > 65535 then invalid_arg "invalid loopback port";
  let max_output_tokens = Option.value request_max_tokens ~default:64 in
  let request_limit = match request_max_tokens with
    | None -> ""
    | Some limit -> Printf.sprintf ", max-tokens = %d" limit in
  let catalog =
    Printf.sprintf {|[[models]]
model_id="local-fork"
provider_name="lab"
base="openai_chat"
max_context_tokens=4096
max_output_tokens=%d
supports_tools=true
supports_native_streaming=false
|} max_output_tokens in
  Agent_core.Llm_provider.Model_catalog.of_toml_string ~source:"fork-test" catalog
    |> require |> (fun models -> Agent_core.Llm_provider.Catalog_snapshot.publish
      (Masc_test_deps.admit_catalogs ~models:(Some models)));
  let path = Filename.concat base_path "runtime.toml" in
  Out_channel.with_open_bin path (fun output -> Printf.fprintf output {|[runtime]
default = "main"
[runtime.assignments]
presenter = "main"
[providers.lab]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
max-concurrent = 4
[runtime.orders.main]
steps = [{ service = "lab", model = "local-fork"%s }]
[runtime.services.lab.models.local-fork]
max-context = 4096
tools-support = true
streaming = false
|} port request_limit);
  (match Runtime.init_default ~config_path:path with Ok () -> () | Error why -> failwith why)
;;

let runtime ~base_path ~port = configure_runtime ~base_path ~port ~request_max_tokens:None

type t =
  { base_path:string; config:Workspace.config; uid:Keeper_id.Uid.t
  ; database:Keeper_fork_store.t }

let install ~sw (config : Workspace.config) =
  let base_path = config.base_path in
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
  {base_path;config;uid;database}
;;

let with_runtime ~port run =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:env#fs @@ fun config ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.ensure_rng_initialized ();
  Masc_test_deps.init_eio_clock ~sw env;
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  runtime ~base_path:config.base_path ~port;
  run ~sw (install ~sw config) env
;;

module D = Keeper_fork_dialogue
module Channel = Keeper_continuation_channel

let address ?(channel="456") ?(speaker="789") route message =
  D.address ~route ~workspace:"123" ~channel ~speaker ~receiver:"200" ~message |> require
;;

let submit ?registration ?(eligible=true) ?(metadata=[]) lab ~(address:D.address) ~content =
  let channel_id = address.channel and user_id = address.speaker in
  let workspace_id = Some address.workspace in
  let continuation_channel,surface,conversation_id = match address.route with
    | Slack {root;sender_team;_} ->
      let team_id = workspace_id and thread_ts = Some root in
      let channel =
        require (Channel.slack ~team_id ~channel_id ~thread_ts ~user_id ~sender_team_id:sender_team) in
      let channel = match registration with
        | None -> channel
        | Some saved -> require (Channel.with_slack_registration channel saved) in
      channel,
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
    { continuation_channel;surface;conversation_id=Some conversation_id;mention_source = Gate_keeper_backend.Message_body
    ; external_message_id=Some address.message;attachments=[];workspace_id;fork_candidate } in
  let clock = Option.get (Eio_context.get_clock_opt ()) in
  Gate_keeper_backend.accept_connector ~delivery ~clock ~config:lab.config
    ~channel:(D.network address) ~channel_user_id:user_id ~channel_user_name:"Host"
    ~channel_workspace_id:address.workspace ~keeper_name:keeper ~idempotency_key:(D.operation address)
    ~metadata:(("mentions_bound_keeper","true")::metadata) ~content
;;

let request = function
  | Gate_protocol.Reply {message_request=Some request;_} -> request
  | Reply {message_request=None;_} -> failwith "missing receipt"
  | Keeper_error_result detail -> failwith detail
  | Unavailable_result -> failwith "Keeper is unavailable"
;;
