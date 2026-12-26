(* A server that hosts Keepers in processes of their own, for a test that is that
   server: a workspace, a model it answers for, and chat with a Keeper. *)
open Masc
module Host = Server_keeper_process_host
module Lending = Server_keeper_lending
module Lease = Keeper_process_lease
module Paths = Server_keeper_process_paths
module Fixture = Exact_output_fixture

let get render = function
  | Ok value -> value
  | Error error -> Alcotest.fail (render error)
;;

let model_id = "deepseek-v4.1-flash"

let save path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path text
;;

let configure ~base_path ~endpoint ~keepers =
  let config = Common.masc_dir_from_base_path ~base_path ^ "/config" in
  let off lane = Printf.sprintf "[runtime.exact_output_lanes.%s]\nenabled = false\n" lane in
  save (config ^ "/runtime.toml")
    (Printf.sprintf
       {|[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "ollama_cloud", model = %S }]
[providers.ollama_cloud]
protocol = "openai-compatible-http"
endpoint = "%s/v1"
exact-body-timeout-s = 1200.0
[providers.ollama_cloud.credentials]
type = "inline"
value = "loopback"
[runtime.services.ollama_cloud.models.%S]
max-context = 32768
tools-support = true
streaming = true
%s|}
       model_id endpoint model_id
       (String.concat ""
          (List.map off
             [ "librarian_exact"; "verifier_exact"; "candle_appraiser"
             ; "workspace_memory_curator" ])));
  (* No turn here runs a command, so the image is only named. *)
  save (config ^ "/sandbox-image-builds.toml")
    "[images.base.docker]\nreference = \"masc-test-image:none\"\n";
  List.iter
    (fun keeper ->
      save
        (Printf.sprintf "%s/keepers/%s.toml" config keeper)
        "[keeper]\n\
         sandbox_profile = \"docker\"\n\
         sandbox_image = \"base\"\n\
         network_mode = \"none\"\n\
         activation_mode = \"on_demand\"\n\
         instructions = \"Post what you are asked to post.\"\n")
    keepers
;;

(* {1 A model that speaks the OpenAI stream} *)

let stream ~finish delta =
  let chunk choice extra =
    `Assoc
      ([ "id", `String "fixture"; "object", `String "chat.completion.chunk"
       ; "model", `String model_id; "choices", `List [ `Assoc (("index", `Int 0) :: choice) ]
       ]
       @ extra)
    |> Yojson.Safe.to_string
    |> Printf.sprintf "data: %s\n\n"
  in
  chunk [ "delta", `Assoc (("role", `String "assistant") :: delta) ] []
  ^ chunk
      [ "delta", `Assoc []; "finish_reason", `String finish ]
      [ ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int 1; "completion_tokens", `Int 1; "total_tokens", `Int 2 ] )
      ]
  ^ "data: [DONE]\n\n"
;;

let call ~id name arguments =
  stream ~finish:"tool_calls"
    [ ( "tool_calls"
      , `List
          [ `Assoc
              [ "index", `Int 0; "id", `String id; "type", `String "function"
              ; ( "function"
                , `Assoc
                    [ "name", `String name
                    ; "arguments", `String (Yojson.Safe.to_string (`Assoc arguments))
                    ] )
              ]
          ] )
    ]
;;

let operation_id id = Keeper_chat_operation.Operation_id.of_string id |> get Fun.id

let chat ~host ~keeper ~id text =
  let source =
    let thread_id = "keeper:" ^ keeper in
    Keeper_chat_operation_payload.source_to_json ~submitted_by:"operator" ~thread_id
      ~continuation_channel:(Keeper_continuation_channel.dashboard ~thread_id |> get Fun.id)
      ~surface:(Surface_ref.Dashboard { session_id = None })
      ~channel:"" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
      ~conversation_id:None ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
    |> get Fun.id
  in
  match
    Host.command host
      (Submit_operation
         { operation_id = operation_id id
         ; source
         ; input =
             Keeper_chat_operation_payload.input_to_json ~message:text ~user_blocks:[]
               ~turn_instructions:None ~surface_context:None ~attachments:[]
         })
  with
  | Ok { existing; queued_count = _ } -> Alcotest.(check bool) "it is new" false existing
  | Error (Not_taken detail) -> Alcotest.failf "%s was not taken: %s" id detail
  | Error Ended_without_it -> Alcotest.failf "%s came to a Keeper that was stopped" id
  | Error (Rejected error) ->
    Alcotest.failf "%s was refused: %s" id (Keeper_owner_error.error_to_string error)
;;

let await clock what promise =
  match
    Eio.Time.with_timeout clock 120. (fun () -> Ok (Eio.Promise.await promise))
  with
  | Ok value -> value
  | Error `Timeout -> Alcotest.failf "still waiting for %s" what
;;

let await_until clock what holds =
  let rec wait () =
    if not (holds ())
    then (
      Eio.Time.sleep clock 0.05;
      wait ())
  in
  match Eio.Time.with_timeout clock 120. (fun () -> Ok (wait ())) with
  | Ok () -> ()
  | Error `Timeout -> Alcotest.failf "still waiting for %s" what
;;

type server =
  { config : Workspace.config
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  }

let lend (config : Workspace.config) server = Lending.start ~sw:server ~base_path:config.base_path

let start { config; clock; net } ~executable ~server keeper_name =
  let host =
    Host.create ~executable ~config ~lending:(lend config server)
      ~publication_recovery_provider:Keeper_publication_recovery_availability.non_runtime_provider
      ~keeper_name ~observed:ignore ~meta_committed:Fun.id
  in
  Host.start host ~sw:server ~clock ~net;
  host
;;

(* As the server reads it: from the operation store the process writes. *)
let succeeds { config; clock; _ } ~keeper ~id =
  let path =
    Keeper_chat_operation_store.path_for_keeper ~keeper_name:keeper
      ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path:config.base_path)
  in
  await_until clock id (fun () ->
    match
      Keeper_chat_operation_store.read_file ~path (fun store ->
        Keeper_chat_operation_store.get store (operation_id id))
    with
    | Error error -> Alcotest.fail (Keeper_chat_operation_store.error_to_string error)
    | Ok None -> false
    | Ok (Some { state = Queued | Running _; _ }) -> false
    | Ok (Some { state = Succeeded _; _ }) -> true
    | Ok (Some { state = (Failed _ | Cancelled _) as state; _ }) ->
      Alcotest.failf "%s ended as %s" id (Keeper_chat_operation.state_to_string state))
;;

let held { config; _ } keeper_name =
  Lease.is_held ~path:(Paths.lease ~base_path:config.base_path ~keeper_name)
  |> get Lease.error_to_string
;;

let up { clock; _ } what host =
  await_until clock (what ^ "'s process") (fun () -> Option.is_some (Host.pid host));
  Option.get (Host.pid host)
;;

(* The socket's path is longer than the kernel takes. *)
let long_base_path () =
  let base_path =
    Filename.concat
      (Process_test_workspace.create ~prefix:"masc-keeper-process")
      (String.make 80 'w')
  in
  Fs_compat.mkdir_p base_path;
  base_path
;;

let with_server ~keepers ~model run =
  let base_path = long_base_path () in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs env#fs;
  Masc_test_deps.init_eio_clock ~sw env;
  Masc_test_deps.ensure_rng_initialized ();
  let clock = env#clock in
  let provider = Fixture.start_server ~sw ~net:env#net ~clock (Fixture.Stream_reply_with model) in
  configure ~base_path ~endpoint:provider.base_url ~keepers;
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None : string);
  Config_dir_resolver.reset ();
  ignore
    (Managed_asset_sync.sync ~domain:Managed_asset_sync.Prompts
       ~edit_layer:
         (Managed_asset_sync.Prompt_overrides (Prompt_registry.promote_file_edit ~base_path))
       ~read:Embedded_config.read ~files:Embedded_config.file_list
       ~dest_dir:(Config_dir_resolver.prompts_dir_for_base_path ~base_path) ()
     : Managed_asset_sync.sync_result);
  Board_dispatch.init_jsonl ~base_path
    ~recipient_lookup:(Keeper_board_recipient_lookup.make ~config) ()
  |> get (fun _ -> "the Board did not start");
  (* A Keeper that was created before: creating one asks the host for Docker. *)
  List.iter
    (fun name ->
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
      |> get Fun.id
      |> Keeper_meta_store.replace_snapshot config
      |> get Fun.id)
    keepers;
  run { config; clock; net = (env#net :> [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t) }
;;
