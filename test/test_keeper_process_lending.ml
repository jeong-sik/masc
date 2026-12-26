(* What the Keepers of one machine share, with each Keeper, the server and the
   provider in OS processes of their own.

   This program is the provider, and counts the requests that run at once. It
   starts itself again as the server, which it can kill as a server is killed.
   The Keepers are the built [masc], and this program where a case needs a
   request of a class that no Keeper turn has. *)
open Masc

module Borrowing = Server_keeper_borrowing
module Command = Server_keeper_process_command
module Host = Server_keeper_process_host
module Lease = Keeper_process_lease
module Lending = Server_keeper_lending
module Link = Server_keeper_process_link
module Paths = Server_keeper_process_paths
module Wire = Keeper_process_wire
module Admission_class = Llm_provider.Admission_class

let get render = function
  | Ok value -> value
  | Error error -> Alcotest.fail (render error)
;;

let model_id = "deepseek-v4.1-flash"
let provider_id = "ollama_cloud"

let config_dir base_path = Common.masc_dir_from_base_path ~base_path ^ "/config"
let runtime_toml base_path = config_dir base_path ^ "/runtime.toml"

let save path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path text
;;

let configure_runtime ~base_path ~endpoint ~at_once =
  let off lane = Printf.sprintf "[runtime.exact_output_lanes.%s]\nenabled = false\n" lane in
  save (runtime_toml base_path)
    (Printf.sprintf
       {|[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = %S, model = %S }]
[providers.%s]
protocol = "openai-compatible-http"
endpoint = "%s/v1"
%sexact-body-timeout-s = 1200.0
[providers.%s.credentials]
type = "inline"
value = "loopback"
[runtime.services.%s.models.%S]
max-context = 32768
tools-support = true
streaming = true
%s|}
       provider_id model_id provider_id endpoint
       (Option.fold at_once ~none:"" ~some:(Printf.sprintf "max-concurrent = %d\n"))
       provider_id provider_id model_id
       (String.concat ""
          (List.map off
             [ "librarian_exact"; "verifier_exact"; "candle_appraiser"
             ; "workspace_memory_curator" ])))
;;

let configure ~base_path ~endpoint ~at_once ~keepers =
  configure_runtime ~base_path ~endpoint ~at_once;
  (* No turn here runs a command, so the image is only named. *)
  save (config_dir base_path ^ "/sandbox-image-builds.toml")
    "[images.base.docker]\nreference = \"masc-test-image:none\"\n";
  List.iter
    (fun keeper ->
      save
        (Printf.sprintf "%s/keepers/%s.toml" (config_dir base_path) keeper)
        "[keeper]\n\
         sandbox_profile = \"docker\"\n\
         sandbox_image = \"base\"\n\
         network_mode = \"none\"\n\
         activation_mode = \"on_demand\"\n\
         instructions = \"Answer.\"\n")
    keepers
;;

(* The declaration of the one account, as every caller of it has it. *)
let the_runtime () = Option.get (Runtime.get_default_runtime ())

let provider_config () =
  match (the_runtime ()).execution with
  | Runtime_execution.Agent_core sealed ->
    Runtime_account_access.authorize_api_for
      (Operator_keeper_turn { keeper_name = "test"; runtime_id = Some (the_runtime ()).id })
      sealed
    |> get Runtime_account_access.refusal_to_string
  | Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _ -> Alcotest.fail "the account is no HTTP account"
;;

(* {1 A Keeper process that asks as it is told}

   A chat says the class of the request it makes. [watch] says when this
   process knows that the account is spent. *)

let watch = "watch"

let post ~sw ~net ~endpoint body =
  let client = Cohttp_eio.Client.make ~https:None net in
  let (_ : Cohttp.Response.t), answer =
    Cohttp_eio.Client.post client ~sw ~body:(Cohttp_eio.Body.of_string body)
      (Uri.of_string (endpoint ^ "/told"))
  in
  ignore (Eio.Flow.read_all answer : string)
;;

let play ~base_path ~keeper_name =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let (_ : Lease.t) =
    match Lease.receive ~path:(Paths.lease ~base_path ~keeper_name) Unix.stdin with
    | Ok (Received lease) -> lease
    | Ok Not_the_lease | Error _ -> exit 1
  in
  let listening =
    Eio_unix.Net.import_socket_listening ~sw ~close_unix:true (Unix.dup ~cloexec:true Unix.stdout)
  in
  let link = Link.create () in
  let borrowing =
    Borrowing.install ~sw ~say:(fun message -> Link.say_after_hello link (Lending message))
  in
  Runtime.init_default ~config_path:(runtime_toml base_path) |> get Fun.id;
  Borrowing.configured borrowing;
  let endpoint = Filename.dirname (provider_config ()).base_url in
  let tell = post ~sw ~net:env#net ~endpoint in
  let ask_for admission_class =
    let config = { (provider_config ()) with admission_class } in
    Llm_provider.Provider_admission.with_admission ~config (fun () -> tell keeper_name)
  in
  let rec watch_account () =
    let scope = Option.get (Runtime.quota_scope_of_runtime_id (the_runtime ()).id) in
    if Runtime_quota_window.is_exhausted ~scope ~now:(Time_compat.now ())
    then tell keeper_name
    else (
      Eio.Time.sleep env#clock 0.05;
      watch_account ())
  in
  let do_as_told text =
    if String.equal text watch
    then watch_account ()
    else
      [ Admission_class.Priority; Standard; Background ]
      |> List.find (fun admission_class ->
        String.equal text (Admission_class.to_string admission_class))
      |> ask_for
  in
  let receive : Wire.to_keeper -> unit = function
    | Command_owner { request = _; command = Submit_operation { input; _ } } ->
      let text = Yojson.Safe.Util.(to_string (member "message" input)) in
      Eio.Fiber.fork ~sw (fun () -> do_as_told text)
    | Lending message -> Borrowing.receive borrowing message
    | Stop -> exit 0
    | Command_owner
        { request = _
        ; command =
            ( Submit_interactive_operation _ | Edit_queued_operation _
            | Move_queued_operation_to_end _ | Cancel_queued_operation _ | Run_next_operation _
            | Pause_observed_turn _ | Pause_running_operation _ | Wake_operation_drain
            | Apply_meta _ )
        }
    | Call_answer _ | Standing _ | Deliver_stimulus _ | Wake | Read_answer _ -> ()
  in
  (* As a [masc] ends without its workspace. *)
  Eio.Fiber.fork_daemon ~sw (fun () ->
    while Sys.file_exists base_path do
      Eio.Time.sleep env#clock 0.5
    done;
    exit 0);
  let hello () =
    Wire.Hello
      { keeper_name
      ; pid = Unix.getpid ()
      ; projection =
          Server_keeper_process_owner.observation_to_wire ~pending_stimuli:0
            { phase = Running
            ; conditions = { Keeper_state_machine.default_conditions with fiber_alive = true }
            ; turn_in_flight = None
            ; operations =
                { queued_count = 0; oldest_queued_created_at = None; has_claimable_queued = false
                ; channel_observation_due = false; next_runtime_retry_wake = None
                ; running_operation_id = None; terminal_count = 0; interrupted_count = 0
                ; store_unavailable = false
                }
            ; chat_control_token = "none"
            ; meta_write_unsettled = false
            }
      ; lending = Borrowing.declaration borrowing
      }
  in
  Link.serve link ~sw ~listening ~hello ~receive ~connection_ended:ignore
    ~no_common_wire:failwith
;;

(* {1 The server}

   It does one command per line of its input, and answers each with a line. *)

let server_role = "--server"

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
  Host.command host
    (Submit_operation
       { operation_id = Keeper_chat_operation.Operation_id.of_string id |> get Fun.id
       ; source
       ; input =
           Keeper_chat_operation_payload.input_to_json ~message:text ~user_blocks:[]
             ~turn_instructions:None ~surface_context:None ~attachments:[]
       })
  |> (ignore : (Keeper_own_process.acceptance, Keeper_own_process.refusal) result -> unit)
;;

let serve ~base_path =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs env#fs;
  Masc_test_deps.init_eio_clock ~sw env;
  Masc_test_deps.ensure_rng_initialized ();
  let clock = env#clock and net = env#net in
  Runtime.init_default ~config_path:(runtime_toml base_path) |> get Fun.id;
  let lending = Lending.start ~sw ~base_path in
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
  let hosts = Hashtbl.create 8 in
  let rec await_pid host =
    match Host.pid host with
    | Some pid -> string_of_int pid
    | None ->
      Eio.Time.sleep clock 0.02;
      await_pid host
  in
  let run = function
    | [ "host"; executable; keeper ] ->
      if not (Sys.file_exists (Paths.lease ~base_path ~keeper_name:keeper))
      then
        (* A Keeper that was created before: creating one asks the host for
           Docker. *)
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper; "trace_id", `String ("trace-" ^ keeper) ])
        |> get Fun.id
        |> Keeper_meta_store.replace_snapshot config
        |> get Fun.id;
      let host =
        Host.create ~executable ~config ~lending
          ~publication_recovery_provider:Keeper_publication_recovery_availability.non_runtime_provider
          ~keeper_name:keeper ~observed:ignore
          ~meta_committed:Fun.id
      in
      Host.start host ~sw ~clock ~net;
      Hashtbl.replace hosts keeper host;
      "hosted"
    | [ "pid"; keeper ] -> await_pid (Hashtbl.find hosts keeper)
    | [ "chat"; keeper; id; text ] ->
      (* The scripted process does as told and gives no answer. *)
      Eio.Fiber.fork ~sw (fun () -> chat ~host:(Hashtbl.find hosts keeper) ~keeper ~id text);
      "sent"
    | [ "read the configuration" ] ->
      Runtime.init_default ~config_path:(runtime_toml base_path) |> get Fun.id;
      "read"
    | [ "slots" ] ->
      (match Runtime_admission.of_runtime (the_runtime ()) with
       | Some { slots = Some { active; queue_length; _ }; _ } ->
         Printf.sprintf "%d %d" active queue_length
       | Some { slots = None; _ } | None -> "0 0")
    | [ "stop" ] ->
      Eio.Fiber.List.iter Host.stop (List.of_seq (Hashtbl.to_seq_values hosts));
      "stopped"
    | other -> failwith ("no such command: " ^ String.concat " " other)
  in
  let commands = Eio.Buf_read.of_flow ~max_size:10_000 env#stdin in
  try
    while true do
      let answer = run (String.split_on_char '\t' (Eio.Buf_read.line commands)) in
      Eio.Flow.copy_string (answer ^ "\n") env#stdout
    done
  with
  | End_of_file -> exit 0
;;

(* {1 The provider} *)

type request =
  { by : string  (** What the request names of the callers it may come from. *)
  ; answer : (Cohttp.Code.status_code * string) Eio.Promise.u
  }

type provider =
  { mutable running : request list  (** The last that came first. *)
  ; mutable came : string list  (** Every request there was, the last first. *)
  ; mutable most : int  (** The most that ran at once. *)
  }

let reply text =
  let chunk choice =
    `Assoc
      [ "id", `String "fixture"; "object", `String "chat.completion.chunk"
      ; "model", `String model_id
      ; "choices", `List [ `Assoc (("index", `Int 0) :: choice) ]
      ; ( "usage"
        , `Assoc [ "prompt_tokens", `Int 1; "completion_tokens", `Int 1; "total_tokens", `Int 2 ]
        )
      ]
    |> Yojson.Safe.to_string
    |> Printf.sprintf "data: %s\n\n"
  in
  ( `OK
  , chunk [ "delta", `Assoc [ "role", `String "assistant"; "content", `String text ] ]
    ^ chunk [ "delta", `Assoc []; "finish_reason", `String "stop" ]
    ^ "data: [DONE]\n\n" )
;;

let spent : Cohttp.Code.status_code * string =
  ( `Payment_required
  , {|{"error":{"message":"The balance of this account is used up.","type":"insufficient_quota","code":"insufficient_quota"}}|}
  )
;;

let provide ~sw ~net ~callers =
  let provider = { running = []; came = []; most = 0 } in
  let handle _ _ body =
    let body = Eio.Flow.read_all body in
    let by =
      match List.filter (fun caller -> Astring.String.is_infix ~affix:caller body) callers with
      | [ caller ] -> caller
      | [] | _ :: _ :: _ -> "nobody of the callers: " ^ body
    in
    let answered, answer = Eio.Promise.create () in
    provider.running <- { by; answer } :: provider.running;
    provider.came <- by :: provider.came;
    provider.most <- max provider.most (List.length provider.running);
    let status, body = Eio.Promise.await answered in
    Cohttp_eio.Server.respond_string ~status ~body
      ~headers:
        (Cohttp.Header.init_with "content-type"
           (if status = `OK then "text/event-stream" else "application/json"))
      ()
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:16 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket (Cohttp_eio.Server.make ~callback:handle ()) ~on_error:ignore);
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) -> provider, Printf.sprintf "http://127.0.0.1:%d" port
  | `Unix _ -> Alcotest.fail "the provider has no port"
;;

let finish provider by answer =
  let its, others = List.partition (fun request -> String.equal request.by by) provider.running in
  provider.running <- others;
  List.iter (fun request -> Eio.Promise.resolve request.answer answer) its
;;

(* {1 The cases} *)

type here =
  { clock : float Eio.Time.clock_ty Eio.Resource.t
  ; provider : provider
  ; endpoint : string
  ; base_path : string
  }

let await_until { clock; provider; _ } what holds =
  let rec wait () =
    if not (holds ())
    then (
      Eio.Time.sleep clock 0.02;
      wait ())
  in
  match Eio.Time.with_timeout clock 240. (fun () -> Ok (wait ())) with
  | Ok () -> ()
  | Error `Timeout ->
    Alcotest.failf "still waiting for %s; the provider had %s, %d at once" what
      (String.concat ", " (List.rev provider.came))
      provider.most
;;

type server =
  { pid : int
  ; ask : in_channel
  ; tell : out_channel
  }

let this_program = Unix.realpath Sys.executable_name

let start_server { base_path; _ } =
  let commands, tell = Unix.pipe ~cloexec:true () in
  let ask, answers = Unix.pipe ~cloexec:true () in
  let pid =
    Unix.create_process this_program [| this_program; server_role; base_path |] commands answers
      Unix.stderr
  in
  Unix.close commands;
  Unix.close answers;
  { pid; ask = Unix.in_channel_of_descr ask; tell = Unix.out_channel_of_descr tell }
;;

(* The provider goes on while the server works on its answer. *)
let tell server command =
  Eio_unix.run_in_systhread (fun () ->
    output_string server.tell (String.concat "\t" command ^ "\n");
    flush server.tell;
    input_line server.ask)
;;

let kill { pid; ask; tell } =
  Unix.kill pid Sys.sigkill;
  ignore (Eio_unix.run_in_systhread (fun () -> Unix.waitpid [] pid) : int * Unix.process_status);
  close_in_noerr ask;
  close_out_noerr tell
;;

let host server ~executable keepers =
  List.iter
    (fun keeper -> ignore (tell server [ "host"; executable; keeper ] : string))
    keepers;
  List.iter (fun keeper -> ignore (tell server [ "pid"; keeper ] : string)) keepers
;;

let await_slots here server ~running ~waiting =
  await_until here
    (Printf.sprintf "%d to run and %d to wait" running waiting)
    (fun () ->
       List.length here.provider.running = running
       && String.equal (tell server [ "slots" ]) (Printf.sprintf "%d %d" running waiting))
;;

let running provider = List.map (fun request -> request.by) provider.running

let with_workspace ?at_once ~keepers run =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs env#fs;
  let base_path = Unix.realpath (Filename.temp_dir "masc-lending" "") in
  let provider, endpoint = provide ~sw ~net:env#net ~callers:keepers in
  configure ~base_path ~endpoint ~at_once ~keepers;
  let clock = (env#clock :> float Eio.Time.clock_ty Eio.Resource.t) in
  (* A process that a failed case left behind ends without its workspace. *)
  Fun.protect
    (fun () -> run { clock; provider; endpoint; base_path })
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
;;

let numbered count = List.init count (fun index -> Printf.sprintf "keeper-no%d" (index + 1))

let chat_with server ?(text = "Say something.") ?(id = "chat") keeper =
  ignore (tell server [ "chat"; keeper; id ^ "-" ^ keeper; text ] : string)
;;

let sorted = List.sort String.compare

(* Every Keeper asks at once, and each request is answered by hand. *)
let test_keepers_of_one_account ~masc at_once () =
  let keepers = numbered 8 in
  with_workspace ~at_once ~keepers @@ fun ({ provider; _ } as here) ->
  let server = start_server here in
  host server ~executable:masc keepers;
  List.iter (chat_with server) keepers;
  let rec answer_all left =
    if left > 0
    then (
      let running_now = min at_once left in
      await_slots here server ~running:running_now ~waiting:(left - running_now);
      let answered = List.nth provider.running (running_now - 1) in
      finish provider answered.by (reply "Something.");
      answer_all (left - 1))
  in
  answer_all (List.length keepers);
  Alcotest.(check int) "the most requests at once" at_once provider.most;
  Alcotest.(check (list string)) "each Keeper was answered once" keepers (sorted provider.came);
  ignore (tell server [ "stop" ] : string);
  kill server
;;

(* While one holds the only slot, each class joins the line from a process of
   its own, the last class first. *)
let test_order_between_processes () =
  let holder = "holder" in
  let joins =
    Admission_class.
      [ "maintenance", Background; "ordinary-one", Standard; "awaited-one", Priority
      ; "ordinary-two", Standard; "awaited-two", Priority
      ]
  in
  let keepers = holder :: List.map fst joins in
  with_workspace ~at_once:1 ~keepers @@ fun ({ provider; _ } as here) ->
  let server = start_server here in
  host server ~executable:this_program keepers;
  chat_with server ~text:(Admission_class.to_string Standard) holder;
  await_slots here server ~running:1 ~waiting:0;
  List.iteri
    (fun index (keeper, admission_class) ->
       chat_with server ~text:(Admission_class.to_string admission_class) keeper;
       await_slots here server ~running:1 ~waiting:(index + 1))
    joins;
  List.iteri
    (fun answered (_ : string) ->
       await_until here "the next request" (fun () -> List.length provider.came = answered + 1);
       finish provider (List.hd provider.came) (`OK, ""))
    keepers;
  Alcotest.(check (list string)) "by class, and in a class as they came"
    [ holder; "awaited-one"; "awaited-two"; "ordinary-one"; "ordinary-two"; "maintenance" ]
    (List.rev provider.came);
  Alcotest.(check int) "the most requests at once" 1 provider.most;
  ignore (tell server [ "stop" ] : string);
  kill server
;;

let test_killed_holder ~masc () =
  let keepers = numbered 2 in
  with_workspace ~at_once:1 ~keepers @@ fun ({ provider; _ } as here) ->
  let server = start_server here in
  host server ~executable:masc keepers;
  let holder, next =
    match keepers with
    | [ holder; next ] -> holder, next
    | _ -> assert false
  in
  let pid = int_of_string (tell server [ "pid"; holder ]) in
  chat_with server holder;
  await_slots here server ~running:1 ~waiting:0;
  chat_with server next;
  await_slots here server ~running:1 ~waiting:1;
  Unix.kill pid Sys.sigkill;
  (* Its request ended with it: nobody reads the answer. *)
  finish provider holder (reply "");
  await_until here "the next Keeper's request" (fun () -> List.mem next (running provider));
  (* The next process goes on with the turn that was cut. *)
  await_slots here server ~running:1 ~waiting:1;
  finish provider next (reply "Something.");
  await_until here "the cut turn" (fun () -> running provider = [ holder ]);
  finish provider holder (reply "Something.");
  Alcotest.(check int) "the most requests at once" 1 provider.most;
  ignore (tell server [ "stop" ] : string);
  kill server
;;

(* The first server is killed while one Keeper holds the slot and three wait,
   the second while its holder is answered with no server there. *)
let test_server_swap ~masc () =
  let keepers = numbered 4 in
  with_workspace ~at_once:1 ~keepers @@ fun ({ provider; _ } as here) ->
  let first = start_server here in
  host first ~executable:masc keepers;
  List.iter (chat_with first) keepers;
  await_slots here first ~running:1 ~waiting:3;
  kill first;
  let second = start_server here in
  (* The server knows of the one that holds before that one says a word. *)
  let holder = List.hd (running provider) in
  let waiting = List.filter (fun keeper -> not (String.equal keeper holder)) keepers in
  host second ~executable:masc waiting;
  Eio.Time.sleep here.clock 0.5;
  Alcotest.(check (list string)) "nobody runs beside the holder" [ holder ] (running provider);
  host second ~executable:masc [ holder ];
  await_slots here second ~running:1 ~waiting:3;
  Alcotest.(check (list string)) "the holder goes on" [ holder ] provider.came;
  kill second;
  finish provider holder (reply "Something.");
  let third = start_server here in
  host third ~executable:masc keepers;
  List.iter
    (fun waiting ->
       await_slots here third ~running:1 ~waiting;
       finish provider (List.hd provider.came) (reply "Something."))
    [ 2; 1; 0 ];
  Alcotest.(check (list string)) "each Keeper was answered once" keepers (sorted provider.came);
  Alcotest.(check int) "the most requests at once" 1 provider.most;
  ignore (tell third [ "stop" ] : string);
  kill third
;;

(* The process that holds one of two slots is stopped when the next server
   comes. It is stopped after the server before is gone: Linux ends the stopped
   processes of a group that its parent leaves behind. *)
let test_stopped_holder ~masc () =
  let keepers = numbered 3 in
  with_workspace ~at_once:2 ~keepers @@ fun ({ provider; _ } as here) ->
  let first = start_server here in
  host first ~executable:masc keepers;
  let holder = List.hd keepers and others = List.tl keepers in
  let pid = int_of_string (tell first [ "pid"; holder ]) in
  chat_with first holder;
  await_slots here first ~running:1 ~waiting:0;
  kill first;
  Unix.kill pid Sys.sigstop;
  let go_on () =
    match Unix.kill pid Sys.sigcont with
    | () | (exception Unix.Unix_error (Unix.ESRCH, _, _)) -> ()
  in
  Fun.protect ~finally:go_on (fun () ->
    let second = start_server here in
    ignore (tell second [ "host"; masc; holder ] : string);
    host second ~executable:masc others;
    List.iter (chat_with second) others;
    await_slots here second ~running:2 ~waiting:1;
    let beside = List.hd provider.came in
    finish provider beside (reply "Something.");
    await_until here "the last Keeper" (fun () -> List.length provider.came = 3);
    Alcotest.(check bool) "the stopped one still has its own slot" true
      (List.mem holder (running provider));
    finish provider (List.hd provider.came) (reply "Something.");
    go_on ();
    ignore (tell second [ "pid"; holder ] : string);
    finish provider holder (reply "Something.");
    await_slots here second ~running:0 ~waiting:0;
    Alcotest.(check (list string)) "each Keeper was answered once" keepers (sorted provider.came);
    Alcotest.(check int) "the most requests at once" 2 provider.most;
    ignore (tell second [ "stop" ] : string);
    kill second)
;;

(* The processes read the configuration when they start, and none is started
   again here. *)
let test_limit_set_while_running ~masc () =
  let keepers = numbered 2 in
  with_workspace ~keepers @@ fun ({ provider; endpoint; base_path; _ } as here) ->
  let server = start_server here in
  host server ~executable:masc keepers;
  let all_at_once id =
    List.iter (chat_with server ~id) keepers;
    await_until here "both to run" (fun () -> List.length provider.running = 2);
    List.iter (fun keeper -> finish provider keeper (reply "Something.")) keepers
  in
  let set at_once =
    configure_runtime ~base_path ~endpoint ~at_once;
    ignore (tell server [ "read the configuration" ] : string)
  in
  all_at_once "unlimited";
  set (Some 1);
  provider.most <- 0;
  List.iter (chat_with server ~id:"limited") keepers;
  await_slots here server ~running:1 ~waiting:1;
  finish provider (List.hd provider.came) (reply "Something.");
  await_slots here server ~running:1 ~waiting:0;
  finish provider (List.hd provider.came) (reply "Something.");
  Alcotest.(check int) "the most requests at once" 1 provider.most;
  set None;
  all_at_once "unlimited-again";
  ignore (tell server [ "stop" ] : string);
  kill server
;;

(* A process that was there and one that comes later both know what another
   one was told, and so does the next server. *)
let test_spent_account ~masc () =
  let asks = "asks" and there = "was-there" and later = "comes-later" and last = "comes-last" in
  let keepers = [ asks; there; later; last ] in
  with_workspace ~at_once:4 ~keepers @@ fun ({ provider; _ } as here) ->
  let knows server keeper =
    chat_with server ~text:watch keeper;
    await_until here (keeper ^ " to know") (fun () -> List.mem keeper (running provider));
    finish provider keeper (`OK, "")
  in
  let server = start_server here in
  host server ~executable:masc [ asks ];
  host server ~executable:this_program [ there ];
  chat_with server asks;
  await_until here "the request" (fun () -> running provider = [ asks ]);
  finish provider asks spent;
  knows server there;
  host server ~executable:this_program [ later ];
  knows server later;
  kill server;
  let next = start_server here in
  host next ~executable:masc [ asks ];
  host next ~executable:this_program [ there; later; last ];
  knows next last;
  ignore (tell next [ "stop" ] : string);
  kill next
;;

let () =
  match Command.of_argv Sys.argv with
  | Some { base_path; keeper_name } -> play ~base_path ~keeper_name
  | None ->
    (match Sys.argv with
     | [| _; role; base_path |] when String.equal role server_role -> serve ~base_path
     | _ ->
       let masc = Unix.realpath Sys.argv.(1) in
       Alcotest.run "keeper process lending"
         ~argv:(Array.append [| Sys.argv.(0) |] (Array.sub Sys.argv 2 (Array.length Sys.argv - 2)))
         [ ( "one account, a process per Keeper"
           , [ Alcotest.test_case "eight Keepers, one at a time" `Quick
                 (test_keepers_of_one_account ~masc 1)
             ; Alcotest.test_case "eight Keepers, three at a time" `Quick
                 (test_keepers_of_one_account ~masc 3)
             ; Alcotest.test_case "the order between processes" `Quick test_order_between_processes
             ; Alcotest.test_case "a killed holder" `Quick (test_killed_holder ~masc)
             ; Alcotest.test_case "a server swap" `Quick (test_server_swap ~masc)
             ; Alcotest.test_case "a stopped holder at a server swap" `Quick
                 (test_stopped_holder ~masc)
             ; Alcotest.test_case "a limit set while the Keepers run" `Quick
                 (test_limit_set_while_running ~masc)
             ; Alcotest.test_case "a spent account" `Quick (test_spent_account ~masc)
             ] )
         ])
;;
