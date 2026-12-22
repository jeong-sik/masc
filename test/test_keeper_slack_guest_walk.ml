(** One Slack guest walk (RFC a-keeper-answers-its-slack-guests §3.3, §6) on
    a fake Claude Code CLI: the answer comes back, the host Keeper's files are
    the same bytes before and after, and the walk base and its config folders
    are gone whichever way the walk ends. The fake CLI makes a config folder
    for its walk base the way an official client's workspace would be made,
    so the clean-up has something to remove. *)

open Alcotest
open Masc

module Conversation = Keeper_slack_guest_conversation
module Parts = Keeper_slack_guest_walk_parts
module Walk = Keeper_slack_guest_walk

let host_name = "claude-fixture"

let shell_quote value =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' value) ^ "'"
;;

let auth_subscription =
  {|{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"team","apiProvider":"firstParty"}|}
;;

let assistant text =
  Printf.sprintf
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-guest","message":{"role":"assistant","model":"claude-fixture","content":[{"type":"text","text":%S}]}}|}
    text
;;

let result text =
  Printf.sprintf
    {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-guest","result":%S,"api_error_status":null}|}
    text
;;

let prompt_too_long_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-overflow-1","result":"Prompt is too long · the request is ~250000 tokens (limit 200000)","api_error_status":400,"terminal_reason":"prompt_too_long"}|}
;;

(* What the fake CLI does once it has made the config folder. *)
type turn =
  | Answer of string list  (** Answers the turn with these frames. *)
  | Exit_before_initialize  (** Exits 1 before the turn starts. *)
  | Sleep_before_initialize  (** Waits, as a client that never answers. *)

(* The client runs in its Keeper folder,
   [<config_dir>/official-clients/<sha256 of the canonical base>/claude-workspaces/<sha256 of the Keeper name>]
   ({!Keeper_native_cwd.resolve}). The fake CLI takes the config folder two
   levels up, the one {!Keeper_native_cwd.base_folder} names for the walk
   base, and plants a file in it. It writes that folder's path to
   [cwd_marker] once it is made. The walk removes the folder only if its own
   name for it is the same. The walk base is the folder under the host base
   path whose canonical path hashes to that folder's name. The prompt the CLI
   reads is appended to [cwd_marker ^ ".prompt"]. The names of the Keepers
   whose official-client session store lies under the walk base, the name
   the lane ran it under, go to [cwd_marker ^ ".names"], one a line. *)
let state_dirname =
  match Keeper_official_client_paths.state_dir ~base_path:"/" ~keeper_name:host_name with
  | Ok dir -> Filename.basename dir
  | Error detail -> failwith detail
;;

let plant =
  String.concat
    "; "
    [ "import hashlib, os, sys"
    ; "sha = lambda path: hashlib.sha256(path.encode()).hexdigest()"
    ; "folder = os.path.dirname(os.path.dirname(os.path.realpath(os.getcwd())))"
    ; "assert os.path.dirname(folder) == \
       os.path.join(os.path.realpath(sys.argv[1]), 'official-clients'), folder"
    ; "base = next(root for root, _, _ in os.walk(os.path.realpath(sys.argv[3])) \
       if sha(root) == os.path.basename(folder))"
    ; "workspace = os.path.join(folder, 'acp-workspaces', 'guest')"
    ; "os.makedirs(workspace, mode=0o700, exist_ok=True)"
    ; "open(os.path.join(workspace, 'state'), 'w').write('x')"
    ; "names = sorted(os.path.basename(root) for root, dirs, _ in os.walk(base) \
       if " ^ Printf.sprintf "%S" state_dirname ^ " in dirs)"
    ; "open(sys.argv[2] + '.names', 'w').write('\\n'.join(names))"
    ; "open(sys.argv[2], 'w').write(folder)"
    ]
;;

let fixture_script ?(check_fork=false) ~config_dir ~base_path ~cwd_marker turn =
  let path = Filename.temp_file "masc-guest-walk-claude-" ".sh" in
  let lines =
    [ "#!/bin/sh"
    ; "set -eu"
    ; "case \" $* \" in *\" auth status \"*)"
    ; "  printf '%s\\n' " ^ shell_quote auth_subscription
    ; "  exit 0"
    ; "  ;;"
    ; "esac"
    ]
    @ (if check_fork then
         [ "python3 -c " ^ shell_quote
             (* Native_none leaves schema lookup only. No dynamic or
                declared tools may be discoverable by that lookup. *)
             ("import json, sys; args=sys.argv[1:]; "
              ^ "assert any(a.startswith('--session-id=') for a in args); "
              ^ "assert not any(a.startswith('--resume') for a in args); "
              ^ "assert '--no-session-persistence' in args and '--strict-mcp-config' in args; "
              ^ "assert args[args.index('--tools')+1] == 'ToolSearch', 'unexpected fork tool set'; "
              ^ "assert '--allowedTools' not in args and '--setting-sources=' in args; "
              ^ "assert json.loads(args[args.index('--mcp-config')+1]) == {'mcpServers':{}}")
           ^ " \"$@\"" ]
       else [])
    @ [ "session=''"
    ; "for arg in \"$@\"; do"
    ; "  case \"$arg\" in"
    ; "    --session-id=*) session=${arg#--session-id=} ;;"
    ; "    --resume=*) session=${arg#--resume=} ;;"
    ; "  esac"
    ; "done"
    ; "[ -n \"$session\" ] || exit 94"
    ; "python3 -c "
      ^ shell_quote plant
      ^ " "
      ^ shell_quote config_dir
      ^ " "
      ^ shell_quote cwd_marker
      ^ " "
      ^ shell_quote base_path
    ; "emit() { printf '%s\\n' \"$1\" | sed \"s/__SESSION__/$session/g\"; }"
    ]
    @ (match turn with
       | Exit_before_initialize -> [ "exit 1" ]
       | Sleep_before_initialize -> [ "exec sleep 60" ]
       | Answer frames ->
         [ "IFS= read -r initialize"
         ; "request_id=$(printf '%s' \"$initialize\" | sed -n \
            's/.*\"request_id\":\"\\([^\"]*\\)\".*/\\1/p')"
         ; "[ -n \"$request_id\" ] || exit 95"
         ; "printf \
            '{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"%s\",\"response\":{}}}\\n' \
            \"$request_id\""
         ; "IFS= read -r user_message"
         ; "printf '%s\\n' \"$user_message\" >> " ^ shell_quote (cwd_marker ^ ".prompt")
         ]
         @ List.map (fun frame -> "emit " ^ shell_quote frame) frames
         @ [ "while IFS= read -r ignored; do :; done" ])
  in
  Out_channel.with_open_bin path (fun output ->
    List.iter (fun line -> output_string output (line ^ "\n")) lines);
  Unix.chmod path 0o700;
  path
;;

let claude_runtime_toml cli_path =
  Printf.sprintf
    "[providers.claude]\n\
     protocol = \"claude-code\"\n\
     command = %S\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"claude-code\", model = \"claude-fixture\" }]\n\
     \n\
     [runtime.services.claude-code.models.claude-fixture]\n\
     max-context = 200000\n"
    cli_path
;;

let exists path =
  match Unix.lstat path with
  | (_ : Unix.stats) -> true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let contains ~sub text =
  let n = String.length sub in
  let rec at i =
    i + n <= String.length text && (String.equal (String.sub text i n) sub || at (i + 1))
  in
  at 0
;;

let with_temp_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

(* Every path under [root] except [skip] and what is under it, with each
   file's bytes and each link's target, sorted. *)
let snapshot ~skip root =
  let rec walk relative acc =
    let path = if relative = "" then root else Filename.concat root relative in
    if String.equal path skip
    then acc
    else (
      match Unix.lstat path with
      | { Unix.st_kind = Unix.S_DIR; _ } ->
        Sys.readdir path
        |> Array.to_list
        |> List.fold_left
             (fun acc name ->
                walk (if relative = "" then name else Filename.concat relative name) acc)
             ((relative ^ "/", "") :: acc)
      | { Unix.st_kind = Unix.S_LNK; _ } -> (relative, "-> " ^ Unix.readlink path) :: acc
      | { Unix.st_kind = Unix.S_REG; _ } -> (relative, read_file path) :: acc
      | { Unix.st_kind = Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
        (relative, "special") :: acc)
  in
  List.sort compare (walk "" [])
;;

(* The guest who wrote: [U0001] of [T0001] unless a test says. *)
let sender_exn ?(team = "T0001") ?(user = "U0001") () =
  match
    Authz_types.Slack_team_id.of_string team, Authz_types.Slack_user_id.of_string user
  with
  | Ok team, Ok user -> { Conversation.team; user }
  | Error error, (Ok (_ : Authz_types.Slack_user_id.t) | Error (_ : Authz_id.error))
  | Ok (_ : Authz_types.Slack_team_id.t), Error error ->
    failf "sender refused: %s" (Authz_id.error_to_string error)
;;

let key_exn () =
  match
    Conversation.key
      ~engine_name:host_name
      ~team_id:"T0001"
      ~channel_id:"C0001"
      ~thread:(Conversation.Thread "1712345678.000100")
      ~sender:(sender_exn ())
  with
  | Ok key -> key
  | Error error -> failf "key refused: %s" (Conversation.key_error_to_string error)
;;

let turn_exn ~text ~ts =
  match Conversation.turn ~text ~ts with
  | Ok turn -> turn
  | Error error -> failf "turn refused: %s" (Conversation.turn_error_to_string error)
;;

let walks_dir ~base_path =
  Filename.concat (Conversation.guests_dir ~base_path ~engine_name:host_name) "walks"
;;

let entries dir = if exists dir then Array.to_list (Sys.readdir dir) else []

(* Runs [f] in an Eio context with the runtimes of [toml], by default the
   fake CLI as runtime [claude.claude-fixture]. *)
let with_runtime_config ?toml ~cli_path f =
  let runtime_path = Filename.temp_file "masc-guest-walk-runtime-" ".toml" in
  Out_channel.with_open_bin runtime_path (fun output ->
    output_string
      output
      (match toml with
       | Some toml -> toml
       | None -> claude_runtime_toml cli_path));
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore runtime_snapshot;
      Sys.remove runtime_path)
    (fun () ->
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Eio_context.set_env env;
           Eio_context.with_test_env
             ~net:(Eio.Stdenv.net env)
             ~clock:(Eio.Stdenv.clock env)
             ~mono_clock:(Eio.Stdenv.mono_clock env)
             ~sw
             (fun () ->
                match Runtime.init_default ~config_path:runtime_path with
                | Error error -> fail error
                | Ok () -> f env runtime_path))))
;;

let with_runtime ?toml ~cli_path f =
  with_runtime_config ?toml ~cli_path (fun env _runtime_path -> f env)
;;

let run_walk
    ~base_path
    ~config_dir
    ?(runtime_id = "claude.claude-fixture")
    ?(walk_id = "walk-1")
    ?(text = "GUEST GOAL")
    ()
  =
  Walk.run
    ~base_path
    ~config_dir:(Some config_dir)
    ~host:(Parts.operator_host ~keeper_name:host_name)
    ~runtime_id
    ~persona:"HOST PERSONA"
    ~key:(key_exn ())
    ~guest:(turn_exn ~text ~ts:"1712345679.000200")
    ~walk_id
;;

(* A host, a config directory, and a fake CLI that makes the walk's config
   folder and then does [turn]. [f] gets the paths and the marker. The config
   directory is the user's MASC config directory for the test, the one the
   Claude Code adapter makes its Keeper folder under. *)
let with_walk_fixture ?(check_fork=false) turn f =
  with_temp_dir "masc-guest-walk-host-" (fun base_path ->
    Masc_test_deps.with_user_config_dir (fun config_dir ->
      Fs_compat.mkdir_p config_dir;
      with_temp_dir "masc-guest-walk-marks-" (fun marks ->
        let cwd_marker = Filename.concat marks "cwd" in
        let cli_path = fixture_script ~check_fork ~config_dir ~base_path ~cwd_marker turn in
        Fun.protect
          ~finally:(fun () -> Sys.remove cli_path)
          (fun () -> f ~base_path ~config_dir ~cwd_marker ~cli_path))))
;;

(* The config folder the fake CLI made for the walk base it ran in. *)
let planted_folder ~cwd_marker =
  check bool "the fake CLI made the walk's config folder" true (exists cwd_marker);
  read_file cwd_marker
;;

let check_nothing_left ~base_path ~cwd_marker (outcome : Walk.outcome) =
  (match outcome.cleanup with
   | Ok () -> ()
   | Error failure -> failf "clean-up left: %s" (Walk.cleanup_failure_to_string failure));
  check (list string) "no walk base is left" [] (entries (walks_dir ~base_path));
  check bool "the walk's config folder is gone" false
    (exists (planted_folder ~cwd_marker))
;;

let failure_label = function
  | Ok answer -> "an answer: " ^ (answer : Walk.answer :> string)
  | Error failure -> Walk.failure_to_string failure
;;

(* The host Keeper's stores that a turn of its own writes outside the
   official-client session: its canonical turns, external attention and turn
   log. The ones the host's turn did not write get bytes of their own, so
   each is there to be left alone. *)
let host_stores ~base_path =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let stores =
    [ Keeper_canonical_turn_store.db_path ~keepers_dir ~keeper_id:host_name
    ; Keeper_external_attention.attention_path ~base_path ~keeper_name:host_name
    ; Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:host_name
    ]
  in
  let under root path = String.starts_with ~prefix:(root ^ Filename.dir_sep) path in
  List.iter
    (fun path ->
       (* A config dir from the environment would put a store outside the
          test's folders, and this writes there. *)
       if not (under base_path path || under (Unix.realpath base_path) path)
       then failf "a host store outside the test's base path: %s" path;
       if not (exists path)
       then (
         Fs_compat.mkdir_p (Filename.dirname path);
         Out_channel.with_open_bin path (fun output -> output_string output ("HOST " ^ path))))
    stores;
  stores
;;

(* Every folder that holds a host store, the base path and the config
   directory, each by its bytes, so a walk that wrote anywhere the host
   reads shows. The walks folder is the walk's. *)
let host_snapshot ~skip ~base_path ~config_dir stores =
  List.sort_uniq String.compare (base_path :: config_dir :: List.map Filename.dirname stores)
  |> List.map (fun root -> root, snapshot ~skip root)
;;

let test_a_walk_answers_and_leaves_the_host_as_it_was () =
  with_walk_fixture
    (Answer [ assistant "GUEST ANSWER"; result "GUEST ANSWER" ])
    (fun ~base_path ~config_dir ~cwd_marker ~cli_path ->
       Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None host_name;
       (match
          Conversation.append
            ~base_path
            (key_exn ())
            { guest = turn_exn ~text:"EARLIER GUEST QUESTION" ~ts:"1712345678.000100"
            ; keeper = turn_exn ~text:"EARLIER KEEPER ANSWER" ~ts:"1712345678.000150"
            }
        with
        | Ok () -> ()
        | Error error -> failf "append: %s" (Conversation.error_to_string error));
       let skip = walks_dir ~base_path in
       let before, config_after, outcome =
         with_runtime ~cli_path (fun env ->
           (* The host's own turn first, so its session store, turn records
              and official-client folders exist for the walk to leave
              alone. *)
           (match
              Eio.Switch.run (fun sw ->
                Keeper_turn_driver.run_named
                  ~input_source:(Keeper_request_source.Keeper_history { trace_id = "host-trace" })
                  ~walk_owner:Keeper_turn_driver.One_shot_walk
                  ~runtime_id:"claude.claude-fixture"
                  ~keeper_name:host_name
                  ~base_path
                  ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                  ~goal:"HOST TURN"
                  ~system_prompt:"host system prompt"
                  ~agent_core_tools:[]
                  ~raw_trace:None
                  ~sw
                  ~net:(Eio.Stdenv.net env)
                  ())
            with
            | Ok (_ : Keeper_turn_driver.named_run_result) -> ()
            | Error error -> failf "host turn: %s" (Agent_core.Error.to_string error));
           Sys.remove (cwd_marker ^ ".prompt");
           check (list string) "the host's turn ran under the host's name" [ host_name ]
             (String.split_on_char '\n' (read_file (cwd_marker ^ ".names")));
           let stores = host_stores ~base_path in
           let snapshot () = host_snapshot ~skip ~base_path ~config_dir stores in
           let before = snapshot () in
           let outcome = run_walk ~base_path ~config_dir () in
           before, snapshot (), outcome)
       in
       (match outcome.result with
        | Ok answer -> check string "the answer" "GUEST ANSWER" (answer :> string)
        | Error _ as result -> failf "no answer: %s" (failure_label result));
       check bool "the conversation read to its first row" true
         (Option.is_none outcome.stopped_at);
       check_nothing_left ~base_path ~cwd_marker outcome;
       List.iter2
         (fun (root, before) (_, after) ->
            check (list (pair string string)) ("the same bytes under " ^ root) before after)
         before
         config_after;
       let walk_base =
         match Parts.guest_walk_base ~base_path ~keeper_name:host_name ~walk_id:"walk-1" with
         | Ok walk_base -> walk_base
         | Error detail -> failf "walk base: %s" detail
       in
       let walk_names = String.split_on_char '\n' (read_file (cwd_marker ^ ".names")) in
       check (list string) "the walk ran under its throwaway name"
         [ Parts.throwaway_keeper_name walk_base ] walk_names;
       check bool "the walk never ran under the host's name" false (List.mem host_name walk_names);
       let prompt = read_file (cwd_marker ^ ".prompt") in
       check bool "the walk sent the earlier exchange" true
         (contains ~sub:"EARLIER GUEST QUESTION" prompt
          && contains ~sub:"EARLIER KEEPER ANSWER" prompt);
       check bool "the walk sent the guest's message" true (contains ~sub:"GUEST GOAL" prompt))
;;

(* Exercise the other user of the disposable host and its actual
   named-runtime boundary, using the same local CLI transport. *)
let test_fork_has_its_own_input_and_no_parent_files () =
  with_walk_fixture ~check_fork:true
    (Answer [assistant "FORK ANSWER"; result "FORK ANSWER"])
    (fun ~base_path ~config_dir ~cwd_marker ~cli_path ->
      Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None host_name;
      let input : Keeper_fork.input =
        { keeper=host_name; trace="host-trace"; parent="turn:7"; task=None; basis=None
        ; persona="HOST PERSONA"; route="claude.claude-fixture"; subject="FORK QUESTION"
        ; context="FORK EVIDENCE"
        ; source=Thought {turn="turn:7";call="call-3";resource=None;channel=None} } in
      let module Isolated = Keeper_isolated_walk in
      let folder = Isolated.base (Forks {base_path}) ~walk_id:(Keeper_fork.id input) |> Result.get_ok in
      let name = Isolated.throwaway_keeper_name Fork folder in
      Unix.mkdir (Filename.concat config_dir "official-clients") 0o700;
      with_runtime_config ~cli_path (fun _env runtime_path ->
        let stores = host_stores ~base_path in
        let snapshot () = host_snapshot ~skip:(Filename.dirname (folder :> string))
            ~base_path ~config_dir stores in
        let before = snapshot () in
        let run recheck = Keeper_fork_walk.For_testing.run ~base_path ~config_dir:(Some config_dir)
            ~recheck input in
        check bool "assignment changed before dispatch" true
          (Result.is_error (run (fun () -> Error (Keeper_fork_runner.Rejected "route changed"))));
        check bool "nothing dispatched for a retired route" false (exists cwd_marker);
        let first = ref true in
        let revoked () =
          if !first then (first := false; Ok ()) else Error Keeper_fork_runner.Revalidate_before_model in
        check bool "revoked after workspace creation" true
          (run revoked = Error Keeper_fork_runner.Revalidate_before_model);
        check bool "client never receives the revoked request" false (exists cwd_marker);
        (* The fixture writes the marker before replying to initialize and
           .prompt only after it has read the user message. *)
        let revoke_during_init () =
          if exists cwd_marker then Error Keeper_fork_runner.Revalidate_before_model else Ok () in
        check bool "revoked during client initialization" true
          (run revoke_during_init = Error Keeper_fork_runner.Revalidate_before_model);
        check bool "client did initialize" true (exists cwd_marker);
        check bool "no user input reached the client" false (exists (cwd_marker ^ ".prompt"));
        check bool "retired client removed" false (exists (planted_folder ~cwd_marker));
        check bool "retired workspace gone" false (exists (folder :> string));
        Sys.remove cwd_marker;
        (* Replace the binding under the same runtime id while the
           initial client is waiting for its first question. *)
        let publish command =
          Out_channel.with_open_bin runtime_path (fun ch -> output_string ch (claude_runtime_toml command));
          match Runtime.init_default ~config_path:runtime_path with Ok () -> () | Error why -> fail why in
        let changed = ref false in
        let other = fixture_script ~config_dir ~base_path ~cwd_marker:(cwd_marker ^ ".other") Exit_before_initialize in
        Fun.protect ~finally:(fun () -> Sys.remove other; publish cli_path) (fun () ->
          let replace_binding () =
            if exists cwd_marker && not !changed then (publish other; changed := true);
            Ok () in
          check bool "unchanged route name cannot authorize a retired binding" true
            (run replace_binding = Error Keeper_fork_runner.Revalidate_before_model);
          check bool "binding changed during client startup" true !changed;
          check bool "old client never saw a user line" false (exists (cwd_marker ^ ".prompt"));
          check bool "the old walk cannot try the replacement" false (exists (cwd_marker ^ ".other")));
        Sys.remove cwd_marker;
        let unchanged = ref false in
        let reload_same () =
          if exists cwd_marker && not !unchanged then (publish cli_path; unchanged := true);
          Ok () in
        let draft = match run reload_same with
          | Ok draft -> draft
          | Error (Rejected reason) -> fail reason
          | Error (Revalidate_before_model | Station_unavailable | Reservation_released | Reservation_unavailable _) ->
            fail "unexpected invalidation" in
        check bool "an identical binding can finish after reload" true !unchanged;
        check string "result only" "FORK ANSWER" draft.text;
        check string "runtime that answered" "claude.claude-fixture" draft.runtime;
        check bool "parent stores unchanged" true (before = snapshot ());
        check bool "private client removed" false (exists (planted_folder ~cwd_marker));
        check bool "temporary workspace gone" false (exists (folder :> string));
        check string "separate session name" name (read_file (cwd_marker ^ ".names"));
        let prompt = read_file (cwd_marker ^ ".prompt") in
        check bool "only explicit question and selected evidence" true
          (contains ~sub:"FORK QUESTION" prompt && contains ~sub:"FORK EVIDENCE" prompt);
        check bool "no persisted control fields" false (contains ~sub:"host-trace" prompt)))
;;

(* Capture one real Keeper turn under the test operator. Hold the supervisor
   inactive so replay, cancellation and redelivery have deterministic order. *)
let test_fork_replay_and_delivery () =
  let module Store = Keeper_fork_store in
  let module Runner = Keeper_fork_runner in
  let module Channel = Keeper_continuation_channel in
  let module Execution = Keeper_tool_execution in
  let module Service = Keeper_fork_service in
  let module J = Yojson.Safe.Util in
  let require = function Ok value -> value | Error reason -> fail reason in
  let stored r = require (Result.map_error Store.describe r) in
  with_walk_fixture Exit_before_initialize
    (fun ~base_path ~config_dir:_ ~cwd_marker ~cli_path ->
      with_runtime ~cli_path (fun env ->
        Masc_test_deps.ensure_rng_initialized ();
        Masc_test_deps.init_eio_clock env;
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        Eio.Switch.run (fun sw ->
          let config = Workspace.default_config base_path in
          let keeper = host_name in
          let root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
          check string "workspace-local controls"
            (Config_dir_resolver.base_path_config_root ~cwd:(Sys.getcwd ()) base_path) root;
          Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:(Some Docker)
            ~sandbox_image:"base" keeper;
          let uid = Keeper_id.Uid.generate () |> Keeper_id.Uid.to_string in
          let meta = require (Masc_test_deps.meta_of_json_fixture
            (`Assoc ["name", `String keeper; "keeper_id", `String uid; "trace_id", `String "fork-test"])) in
          let trace = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
          let registered = Keeper_registry.For_testing.register ~base_path keeper meta in
          Eio.Switch.on_release sw Keeper_registry.For_testing.clear;
          let module Owners = Keeper_owner_registry in
          ignore (Owners.install_from_store ~sw ~operation_runner:None config
            |> Result.map_error Owners.install_error_to_string |> require);
          ignore (Owners.create_meta ~base_path meta
            |> Result.map_error Owners.command_error_to_string |> require |> Option.get);
          let store = stored (Store.open_store ~directory:(Common.masc_dir_from_base_path ~base_path)) in
          let hooks : Runner.hooks =
            { now=Unix.gettimeofday; io={run=(fun f -> f ())}
            ; capture=(fun _ -> fail "unexpected capture")
            ; panel=(fun ~owner:_ ~same_station:_ _ -> fail "unexpected panel preflight")
            ; active_owner=(fun ~keeper:_ -> None); prepare=(fun ~owner:_ _ -> fail "unexpected start")
            ; deliver=(fun _ ~receipt:_ -> fail "unexpected delivery"); observe=(fun _ -> None)
            ; error=(fun ~keeper:_ reason -> fail reason) } in
          ignore (require (Keeper_fork_workspace.start ~sw ~base_path ~prepare:(fun () -> Ok store) hooks));
          let route thread_id = require (Channel.dashboard ~thread_id) in
          let call ?(channel=route "one") ?(origin=trace) ?(invocation="call-fork") name args =
            Keeper_fork_tool.handle ~config ~meta ~source_context:None
              ~continuation_channel:(Some channel) ~tool_use_id:(Some invocation)
              ~turn_ref:(Some (Ids.Turn_ref.make ~trace_id:origin ~absolute_turn:2))
              ~trace_id:(Some trace) ~name ~args in
          let success (execution : Execution.t) =
            match execution.disposition, execution.data with
            | Completed (), Some json -> json
            | _ -> fail execution.raw_output in
          let refused (execution : Execution.t) =
            match execution.disposition, execution.failure_effect_disposition with
            | Failed Policy_rejection, Proven_pre_effect -> ()
            | _ -> fail "request not rejected before effect" in
          let args value = `Assoc ["subject", `String "question"; "context", `String value] in
          let original = args "chosen context only" in
          refused (call ~origin:"retired" "keeper_fork" original);
          check (option string) "the isolated candidate keeps the assigned route"
            (Some "main") (Keeper_isolated_runtime.fork_route ~keeper_name:keeper);
          let first = success (call "keeper_fork" original) in
          let id = J.(first |> member "fork_id" |> to_string) in
          let exact = `Assoc ["fork_id", `String id] in
          refused (call ~origin:"retired" "keeper_fork_cancel" exact);
          refused (call ~origin:"retired" "keeper_fork_status" exact);
          let replay = success (call "keeper_fork" original) in
          check bool "original invocation replays" true J.(replay |> member "replayed" |> to_bool);
          check string "stable id" id J.(replay |> member "fork_id" |> to_string);
          refused (call "keeper_fork" (args "changed"));
          let hidden channel exact =
            refused (call ~channel "keeper_fork_status" exact);
            refused (call ~channel "keeper_fork_cancel" exact);
            let list = success (call ~channel "keeper_fork_status" (`Assoc [])) in
            check int "other destination sees no requests" 0
              J.(list |> member "pending" |> to_list |> List.length) in
          hidden (route "two") exact;
          let row () = Option.get (stored (Store.get store ~keeper ~id)) in
          check string "frozen instructions" (keeper ^ " fixture instructions") (row ()).input.persona;
          check string "assigned lane" "main" (row ()).input.route;
          check int "one branch" 1 (List.length (stored (Store.pending_for store ~keeper)));
          let connector invocation channel others =
            let first = success (call ~channel ~invocation "keeper_fork" original) in
            let exact = `Assoc ["fork_id", J.member "fork_id" first] in
            ignore (success (call ~channel "keeper_fork_status" exact));
            List.iter (fun other -> hidden other exact) others;
            ignore (success (call ~channel "keeper_fork_cancel" exact)) in
          let slack thread user sender =
            require (Channel.slack ~team_id:(Some "T") ~sender_team_id:(Some sender)
              ~channel_id:"C" ~thread_ts:(Some thread) ~user_id:user) in
          connector "slack" (slack "1.1" "A" "T")
            [slack "2.2" "A" "T"; slack "1.1" "B" "T"; slack "1.1" "A" "U"];
          let discord user message =
            require (Channel.discord ~guild_id:(Some "G") ~channel_id:"C" ~user_id:user
              ~thread_id:None ~parent_channel_id:None ~reply_to_message_id:message ()) in
          connector "discord" (discord "A" "1") [discord "B" "1"; discord "A" "2"];
          refused (call ~channel:(Channel.unrouted "missing") ~invocation:"absent"
            "keeper_fork" original);
          let again = success (call "keeper_fork" original) in
          check bool "lost receipt replays" true J.(again |> member "replayed" |> to_bool);
          let safe = success (call "keeper_fork_status" exact) in
          check bool "status carries no prompt" false
            (contains ~sub:"chosen context only" (Yojson.Safe.to_string safe));
          ignore (success (call "keeper_fork_cancel" exact));
          let cancelled = row () in
          ignore (success (call "keeper_fork_cancel" exact));
          check int64 "cancel replays without a journal update" cancelled.revision (row ()).revision;
          let receipt = Option.get (Store.receipt cancelled) in
          let deliver () = require (Service.deliver ~base_path cancelled ~receipt) in
          check string "durable commit" receipt (deliver ());
          check string "lost ack replay" receipt (deliver ());
          let queue () = require (Keeper_registry_event_queue.pending_selections_result ~base_path keeper) in
          let selection = match queue () with
            | [only] -> only | _ -> fail "expected one fork handoff" in
          check bool "new results preserve ordinary work"
            true (selection.source.urgency = Keeper_event_queue.Normal);
          (match require (Keeper_registry_event_queue.terminalize_pending_turn_completed_result
              ~base_path keeper ~applied_at:1. ~selection) with
           | Turn_source_acked (Acked _) -> ()
           | Turn_source_acked (Ack_committed_followup_failed {detail;_}) -> fail detail
           | Turn_source_acked (Already_acked _) | Turn_selection_withdrawn ->
             fail "the first accepted turn was not projected");
          let state = require (Keeper_event_queue_persistence.load_state_result
              ~base_path ~keeper_name:keeper) in
          check bool "handoff survives outbox retirement" true
            (Keeper_event_queue_state.transition_outbox state = []);
          check string "lost producer ACK after consumption" receipt (deliver ());
          check int "no second parent turn" 0 (List.length (queue ()));
          let observation_token = Keeper_turn_observation_token.fresh () in
          Keeper_registry.mark_turn_started ~turn_id:2 ~observation_token ~base_path
            ~wake:Keeper_registry.Proactive_tick keeper;
          let executing = Keeper_execution_basis.capture ~base_path ~keeper_name:keeper in
          let work = success (call ~invocation:"old-proposal" "keeper_fork" original) in
          let id = J.member "fork_id" work in
          let include_prior = `Assoc ["fork_id",id; "include_proposal",`Bool true] in
          refused (call "keeper_fork_status" include_prior);
          refused (call "keeper_fork_status" (`Assoc ["include_proposal",`Bool true]));
          refused (call "keeper_fork_cancel" include_prior);
          let running = stored (Store.claim store ~keeper ~trace ~now:3.) |> Option.get in
          let prior = stored (Store.change store ~now:4. running
             (Propose {text="the earlier answer"; runtime="test"; input_tokens=None; output_tokens=None})) in
          ignore (stored (Store.change store ~now:5. prior (Acknowledge (Option.get (Store.receipt prior)))));
          Keeper_registry.record_turn_tool_inflight ~observation_token ~base_path keeper ~count:1;
          ignore (success (call ~invocation:"following-proposal" "keeper_fork" original));
          Keeper_registry.mark_turn_finished ~observation_token ~base_path keeper;
          check bool "turn progress really changed" true
            (Option.is_some executing && executing <> Keeper_execution_basis.capture ~base_path ~keeper_name:keeper);
          let running = stored (Store.claim store ~keeper ~trace ~now:6.) |> Option.get in
          let following = stored (Store.change store ~now:7. running
             (Propose {text="later answer";runtime="test";input_tokens=None;output_tokens=None})) in
          let event = require (Keeper_fork_join.stimulus following ~receipt:(Option.get (Store.receipt following))) in
          let source = Option.get (Keeper_event_queue.fork_completion event) in
          let receive () =
            require (Keeper_fork_workspace.read_pocket ~config ~keeper ~trace ~post_id:event.post_id source) in
          let same = receive () in
          check string "the answer survives the actual turn boundary" "the earlier answer"
            J.(same |> member "previous_proposal" |> member "result" |> member "answer" |> member "text" |> to_string);
          let set_task task_id =
            ignore (Owners.apply_meta ~base_path ~keeper_name:keeper
              (Set_current_task {task_id;updated_at="2026-12-15T12:00:00Z"})
              |> Result.map_error Owners.command_error_to_string |> require) in
          set_task (Some (Result.get_ok (Keeper_id.Task_id.of_string "task-new-owner")));
          let changed = receive () in
          check string "live task changed" "historical" J.(changed |> member "basis" |> to_string);
          check bool "no stale proposal after switching tasks" false
            (contains ~sub:"the earlier answer" (Yojson.Safe.to_string changed));
          refused (call ~channel:(route "two") "keeper_fork_status" include_prior);
          refused (call ~origin:"retired" "keeper_fork_status" include_prior);
          let ordinary = success (call "keeper_fork_status" (`Assoc ["fork_id",id])) in
          check bool "ordinary status never embeds an answer" false
            (contains ~sub:"the earlier answer" (Yojson.Safe.to_string ordinary));
          let recalled = success (call "keeper_fork_status" include_prior) in
          check string "explicit read returns the prior proposal" "the earlier answer"
            J.(recalled |> member "proposal" |> member "result" |> member "answer" |> member "text" |> to_string);
          check string "opening a different task's historical proposal preserves its age" "historical"
            J.(recalled |> member "proposal" |> member "basis" |> to_string);
          set_task None;
          let reopened = success (call "keeper_fork_status" include_prior) in
          check string "an explicit archive read remains historical" "historical"
            J.(reopened |> member "proposal" |> member "basis" |> to_string);
          check bool "explicit read omits the working context" false
            (contains ~sub:"chosen context only" (Yojson.Safe.to_string recalled));
          let entry, refresh = Option.get (Keeper_registry.observe_current_owner ~base_path keeper) in
          check bool "live observation" true (Option.is_some (refresh ()));
          let operation_id = Keeper_shutdown_types.Operation_id.generate () in
          let reopen = ref [] in
          Keeper_lifecycle_reservation.install_reopen_observer
            (fun ~base_path -> reopen := base_path :: !reopen);
          Eio.Switch.on_release sw (fun () ->
            Keeper_lifecycle_reservation.install_reopen_observer (fun ~base_path:_ -> ()));
          ignore (Owners.begin_shutdown ~base_path ~keeper_name:keeper ~operation_id
            |> Result.map_error Owners.command_error_to_string |> require);
          check bool "shutdown blocks dispatch before the lane stops" true (Option.is_none (refresh ()));
          ignore (Owners.rollback_shutdown ~base_path ~keeper_name:keeper ~operation_id
            |> Result.map_error Owners.command_error_to_string |> require);
          check (list string) "rollback wakes the canonical workspace"
            [Keeper_registry_types.canonical_base_path_exn base_path] !reopen;
          check bool "owner open after rollback" true
            (Option.is_some (Keeper_registry.observe_current_owner ~base_path keeper));
          Keeper_registry.For_testing.unsafe_put_entry ~base_path keeper
            {entry with transition_seq=entry.transition_seq + 2};
          check bool "fast pause and resume invalidates old observation" true (Option.is_none (refresh ()));
          check bool "same trace is available for a fresh check" true
            (Option.is_some (Keeper_registry.observe_current_owner ~base_path keeper));
          let retired = require (Masc_test_deps.meta_of_json_fixture
            (`Assoc ["name", `String keeper; "trace_id", `String "retired"])) in
          Keeper_registry.For_testing.unsafe_put_entry ~base_path keeper {registered with meta=retired};
          check bool "registration is checked before replacing its metadata" true
            (Option.is_none (Keeper_registry.current_owner_entry ~base_path keeper));
          refused (call "keeper_fork_status" exact);
          check bool "no model call" false (exists cwd_marker))))
;;

let test_cancellation_during_workspace_acquisition () =
  let module I = Keeper_isolated_walk in
  with_temp_dir "isolated-walk-cancel-" (fun base_path ->
    Eio_main.run (fun _env ->
      let exercise kind root =
        let base = I.base root ~walk_id:(String.make 64 'a') |> Result.get_ok in
        let path = (base :> string) in
        let created = ref false in
        let cancel () = Eio.Cancel.sub (fun context ->
          let after_create () =
            created := exists path;
            Eio.Cancel.cancel context Exit
          in
          I.For_testing.with_workspace ~after_create ~config_dir:None kind base
            (fun _ -> fail "dispatch started after cancellation")) in
        (match cancel () with
         | exception Eio.Cancel.Cancelled _ -> ()
         | _ -> fail "cancellation did not propagate");
        check bool "made before cancellation" true !created;
        check bool "released after cancellation" false (exists path);
        (match I.with_workspace ~config_dir:None kind base (fun _ -> ()) with
         | Ok ((), Ok ()) -> ()
         | _ -> fail "workspace id was not reusable")
      in
      exercise Guest (Slack_guests {base_path;keeper_name=host_name});
      exercise Fork (Forks {base_path});
      exercise Patch (Patch_walks {base_path})))
;;

let test_a_failed_walk_still_removes_what_it_made () =
  with_walk_fixture Exit_before_initialize (fun ~base_path ~config_dir ~cwd_marker ~cli_path ->
    let outcome = with_runtime ~cli_path (fun _env -> run_walk ~base_path ~config_dir ()) in
    (match outcome.result with
     | Error (Walk.Walk_failed _) -> ()
     | result -> failf "expected a walk failure, got %s" (failure_label result));
    check_nothing_left ~base_path ~cwd_marker outcome)
;;

let test_a_blank_answer_is_its_own_failure () =
  with_walk_fixture
    (Answer [ assistant " \n "; result " \n " ])
    (fun ~base_path ~config_dir ~cwd_marker ~cli_path ->
       let outcome = with_runtime ~cli_path (fun _env -> run_walk ~base_path ~config_dir ()) in
       (match outcome.result with
        | Error Walk.Blank_answer -> ()
        | result -> failf "expected a blank answer, got %s" (failure_label result));
       check_nothing_left ~base_path ~cwd_marker outcome)
;;

let test_a_size_refusal_is_its_own_failure () =
  with_walk_fixture
    (Answer [ prompt_too_long_result ])
    (fun ~base_path ~config_dir ~cwd_marker ~cli_path ->
       let outcome = with_runtime ~cli_path (fun _env -> run_walk ~base_path ~config_dir ()) in
       (match outcome.result with
        | Error (Walk.Size_refused _) -> ()
        | result -> failf "expected a size refusal, got %s" (failure_label result));
       check_nothing_left ~base_path ~cwd_marker outcome)
;;

(* The walk is cancelled while its client has not answered: the clean-up
   still runs, uncancelled, and the cancellation goes on. *)
let test_a_cancelled_walk_still_removes_what_it_made () =
  with_walk_fixture Sleep_before_initialize (fun ~base_path ~config_dir ~cwd_marker ~cli_path ->
    let walk_ended = ref `Still_running in
    let ended =
      with_runtime ~cli_path (fun env ->
        let clock = Eio.Stdenv.clock env in
        Eio.Fiber.first
          (fun () ->
             match run_walk ~base_path ~config_dir () with
             | (_ : Walk.outcome) ->
               walk_ended := `Returned;
               `Walk_returned
             | exception (Eio.Cancel.Cancelled _ as exn) ->
               walk_ended := `Raised_cancelled;
               raise exn)
          (fun () ->
             let rec wait tries =
               if exists cwd_marker
               then `Cancelled_the_walk
               else if tries = 0
               then fail "the fake CLI never started"
               else (
                 Eio.Time.sleep clock 0.05;
                 wait (tries - 1))
             in
             wait 600))
    in
    (match ended with
     | `Cancelled_the_walk -> ()
     | `Walk_returned -> fail "the walk returned before it was cancelled");
    (match !walk_ended with
     | `Raised_cancelled -> ()
     | `Returned -> fail "the cancelled walk returned an outcome"
     | `Still_running -> fail "the cancelled walk had not ended");
    check (list string) "no walk base is left" [] (entries (walks_dir ~base_path));
    check bool "the walk's config folder is gone" false
      (exists (planted_folder ~cwd_marker)))
;;

let test_a_used_walk_id_is_refused_and_its_base_kept () =
  with_temp_dir "masc-guest-walk-host-" (fun base_path ->
    with_temp_dir "masc-guest-walk-config-" (fun config_dir ->
      let walk_base = Filename.concat (walks_dir ~base_path) "walk-1" in
      Fs_compat.mkdir_p walk_base;
      let kept = Filename.concat walk_base "kept" in
      Out_channel.with_open_bin kept (fun output -> output_string output "x");
      let outcome = Eio_main.run (fun _env -> run_walk ~base_path ~config_dir ()) in
      (match outcome.result with
       | Error (Walk.Walk_base_unmade { path; detail = _ }) ->
         check string "the base that exists" walk_base path
       | result -> failf "expected the used base to be refused, got %s" (failure_label result));
      check bool "nothing to clean" true (Result.is_ok outcome.cleanup);
      check bool "the other walk's file stays" true (exists kept)))
;;

let test_a_walk_id_outside_the_walks_folder_is_refused () =
  with_temp_dir "masc-guest-walk-host-" (fun base_path ->
    with_temp_dir "masc-guest-walk-config-" (fun config_dir ->
      let outcome =
        Eio_main.run (fun _env -> run_walk ~base_path ~config_dir ~walk_id:"../escape" ())
      in
      (match outcome.result with
       | Error (Walk.Walk_base_refused _) -> ()
       | result -> failf "expected the walk id to be refused, got %s" (failure_label result));
      check (list string) "nothing was made" [] (entries (walks_dir ~base_path))))
;;

(* A leftover base and the config folder its path names, as a walk the
   server stopped leaves them. *)
let plant_leftover ~base_path ~config_dir ~walk_id =
  let walk_base =
    match Parts.guest_walk_base ~base_path ~keeper_name:host_name ~walk_id with
    | Ok walk_base -> (walk_base :> string)
    | Error detail -> failf "walk base: %s" detail
  in
  Fs_compat.mkdir_p walk_base;
  Out_channel.with_open_bin (Filename.concat walk_base "session") (fun output ->
    output_string output "x");
  let folder =
    match
      Keeper_native_cwd.base_folder
        ~config_dir:(Some config_dir)
        ~canonical_base:(Unix.realpath walk_base)
    with
    | Ok (Some folder) -> folder
    | Ok None -> fail "the config directory makes no config folders"
    | Error detail -> failf "base_folder refused: %s" detail
  in
  let workspace = Filename.concat (Filename.concat folder "acp-workspaces") "guest" in
  Fs_compat.mkdir_p workspace;
  Out_channel.with_open_bin (Filename.concat workspace "state") (fun output ->
    output_string output "x");
  walk_base, folder
;;

let test_sweep_removes_a_leftover_and_its_config_folder () =
  with_temp_dir "masc-guest-walk-host-" (fun base_path ->
    with_temp_dir "masc-guest-walk-config-" (fun config_dir ->
      let walk_base, folder = plant_leftover ~base_path ~config_dir ~walk_id:"walk-left" in
      let stray = Filename.concat (walks_dir ~base_path) "not-a-base" in
      Out_channel.with_open_bin stray (fun output -> output_string output "x");
      (match
         Eio_main.run (fun _env ->
           Walk.sweep_leftovers ~base_path ~keeper_name:host_name ~config_dir:(Some config_dir))
       with
       | Ok () -> ()
       | Error (first, rest) ->
         failf "sweep left: %s"
           (String.concat "; " (List.map Walk.sweep_error_to_string (first :: rest))));
      check bool "the leftover base is gone" false (exists walk_base);
      check bool "its config folder is gone" false (exists folder);
      check bool "a file in the walks folder is no base" true (exists stray)))
;;

(* A config folder the sweep may not touch keeps the walk base too, so a
   later sweep can still find the folder by the base's path. *)
let test_sweep_keeps_a_base_whose_config_folder_stays () =
  with_temp_dir "masc-guest-walk-host-" (fun base_path ->
    with_temp_dir "masc-guest-walk-config-" (fun config_dir ->
      with_temp_dir "masc-guest-walk-elsewhere-" (fun elsewhere ->
        Unix.symlink elsewhere (Filename.concat config_dir "official-clients");
        let walk_base =
          match Parts.guest_walk_base ~base_path ~keeper_name:host_name ~walk_id:"walk-left" with
          | Ok walk_base -> (walk_base :> string)
          | Error detail -> failf "walk base: %s" detail
        in
        Fs_compat.mkdir_p walk_base;
        (match
           Eio_main.run (fun _env ->
             Walk.sweep_leftovers ~base_path ~keeper_name:host_name ~config_dir:(Some config_dir))
         with
         | Error
             ( Walk.Leftover_left
                 { walk_base = left
                 ; failure = Walk.Config_folders_left (Parts.Not_an_owned_directory _, [])
                 }
             , [] ) -> check string "the base the sweep left" walk_base left
         | Error (first, rest) ->
           failf "unexpected sweep failure: %s"
             (String.concat "; " (List.map Walk.sweep_error_to_string (first :: rest)))
         | Ok () -> fail "the sweep went through a linked config folder");
        check bool "the base stays for a later sweep" true (exists walk_base))))
;;

(* A host whose child outlived the reap wait, or whose close raised, may
   still write in the walk's folders, and a host whose own folders stayed
   is a failure too: the walk's folders stay with the walk base, for the
   sweep. Hosts that all ended with their folders removed let the clean-up
   remove both. *)
let test_an_unreaped_host_keeps_the_walks_folders () =
  with_temp_dir "masc-guest-walk-host-" (fun base_path ->
    with_temp_dir "masc-guest-walk-config-" (fun config_dir ->
      Eio_main.run (fun _env ->
        let clean_up ~walk_id evict =
          let walk_base, folder = plant_leftover ~base_path ~config_dir ~walk_id in
          let resolved =
            match Parts.guest_walk_base ~base_path ~keeper_name:host_name ~walk_id with
            | Error detail -> failf "walk base: %s" detail
            | Ok walk_base ->
              (match Parts.resolve_walk_base walk_base with
               | Ok resolved -> resolved
               | Error error -> failf "walk base: %s" (Parts.removal_error_to_string error))
          in
          walk_base, folder, Walk.For_testing.clean_up ~evict ~config_dir:(Some config_dir) resolved
        in
        let kept label ~walk_id evict expected =
          let walk_base, folder, cleanup = clean_up ~walk_id evict in
          (match cleanup with
           | Error (Walk.Eviction_failed failure) when expected failure -> ()
           | Error failure -> failf "%s: %s" label (Walk.cleanup_failure_to_string failure)
           | Ok () -> failf "%s: the clean-up removed the walk's files" label);
          check bool (label ^ ": the walk base stays") true (exists walk_base);
          check bool (label ^ ": the config folder stays") true (exists folder)
        in
        kept "a child not reaped" ~walk_id:"walk-unreaped"
          (fun () -> Runtime_acp_client.Child_not_reaped)
          (function
            | Walk.Child_not_reaped -> true
            | Walk.Close_raised (_ : string) | Walk.Host_folders_left _ -> false);
        kept "a close that raised" ~walk_id:"walk-raised"
          (fun () -> failwith "close failed")
          (function
            | Walk.Close_raised (_ : string) -> true
            | Walk.Child_not_reaped | Walk.Host_folders_left _ -> false);
        let host_folder = Filename.concat base_path "host-folder" in
        kept "a host folder left" ~walk_id:"walk-host-folder"
          (fun () ->
             Runtime_acp_client.Host_folders_left
               ({ Runtime_acp_client.path = host_folder; detail = "Permission denied" }, []))
          (function
            | Walk.Host_folders_left ({ Runtime_acp_client.path; detail = _ }, []) ->
              String.equal path host_folder
            | Walk.Host_folders_left (_, _ :: _) | Walk.Close_raised (_ : string) | Walk.Child_not_reaped ->
              false);
        let walk_base, folder, cleanup =
          clean_up ~walk_id:"walk-reaped" (fun () -> Runtime_acp_client.Closed)
        in
        (match cleanup with
         | Ok () -> ()
         | Error failure -> failf "a reaped host: %s" (Walk.cleanup_failure_to_string failure));
        check bool "a reaped host: the walk base is gone" false (exists walk_base);
        check bool "a reaped host: the config folder is gone" false (exists folder))))
;;

(* An account check that could not decide is not a refusal: the next layer
   writes the message back as released. Every other account refusal stays
   one, and a guest walk on a client that saves its sessions in the
   server's home is refused as such. *)
let test_an_undecided_account_is_not_a_refusal () =
  let failure_of refusal =
    Walk.For_testing.failure_of_error (Keeper_account_refusal.core_error refusal)
  in
  List.iter
    (fun refusal ->
       match refusal, failure_of refusal with
       | Keeper_account_refusal.Authorization_zone_uncertain, Walk.Account_undecided Walk.Zone_uncertain
       | ( Keeper_account_refusal.Authorization_not_bootstrapped
         , Walk.Account_undecided Walk.Log_not_bootstrapped ) -> ()
       | ( ( Keeper_account_refusal.Authorization_zone_uncertain
           | Keeper_account_refusal.Authorization_not_bootstrapped )
         , failure ) ->
         failf "%s: %s" (Keeper_account_refusal.to_string refusal) (Walk.failure_to_string failure)
       | _, Walk.Runtime_refused (Walk.Account_refused refused)
         when Keeper_account_refusal.equal refused refusal -> ()
       | _, failure ->
         failf "%s: %s" (Keeper_account_refusal.to_string refusal) (Walk.failure_to_string failure))
    Keeper_account_refusal.all;
  match
    Walk.For_testing.failure_of_error
      Keeper_official_client_session_refusal.(core_error Guest_sessions_in_server_home)
  with
  | Walk.Runtime_refused Walk.Guest_sessions_in_server_home -> ()
  | failure -> failf "a session store in the server home: %s" (Walk.failure_to_string failure)
;;

(* Kimi Code saves its sessions under the server's own home. A guest walk on
   it is refused before the client starts, and nothing is left. The same
   client does start for the host's own turn, so the walk's refusal is what
   kept it from starting. *)
let test_a_client_saving_in_the_server_home_is_refused () =
  with_temp_dir "masc-guest-walk-host-" (fun base_path ->
    with_temp_dir "masc-guest-walk-config-" (fun config_dir ->
      with_temp_dir "masc-guest-walk-marks-" (fun marks ->
        let started = Filename.concat marks "started" in
        let command = Filename.concat marks "kimi" in
        Out_channel.with_open_bin command (fun output ->
          output_string output ("#!/bin/sh\ntouch " ^ shell_quote started ^ "\nexit 1\n"));
        Unix.chmod command 0o700;
        let toml =
          Printf.sprintf
            "[providers.kimi]\n\
             protocol = \"acp\"\n\
             driver = \"kimi_code\"\n\
             command = %S\n\
             args = [\"acp\"]\n\
             \n\
             [runtime]\n\
             default = \"main\"\n\
             \n\
             [runtime.orders.main]\n\
             steps = [{ service = \"kimi_code\", model = \"k3\" }]\n\
             \n\
             [runtime.services.kimi_code.models.k3]\n\
             max-context = 262144\n"
            command
        in
        Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None host_name;
        let outcome, started_by_the_walk =
          with_runtime ~toml ~cli_path:command (fun env ->
            check (option string) "a server-home-only lane cannot start a fork"
              None (Keeper_isolated_runtime.fork_route ~keeper_name:host_name);
            let outcome = run_walk ~base_path ~config_dir ~runtime_id:"kimi.k3" () in
            let started_by_the_walk = exists started in
            (* The host's own turn on the same client. The script exits at
               once, so the turn fails; only its start is checked. *)
            (match
               Eio.Switch.run (fun sw ->
                 Keeper_turn_driver.run_named
                   ~input_source:(Keeper_request_source.Keeper_history { trace_id = "host-trace" })
                   ~walk_owner:Keeper_turn_driver.One_shot_walk
                   ~runtime_id:"kimi.k3"
                   ~keeper_name:host_name
                   ~base_path
                   ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                   ~goal:"HOST TURN"
                   ~system_prompt:"host system prompt"
                   ~agent_core_tools:[]
                   ~raw_trace:None
                   ~sw
                   ~net:(Eio.Stdenv.net env)
                   ())
             with
             | Ok (_ : Keeper_turn_driver.named_run_result) | Error (_ : Agent_core.Error.t) -> ());
            outcome, started_by_the_walk)
        in
        (match outcome.result with
         | Error (Walk.Runtime_refused Walk.Guest_sessions_in_server_home) -> ()
         | result -> failf "expected the client to be refused, got %s" (failure_label result));
        check bool "the client never started for the walk" false started_by_the_walk;
        check bool "the client starts for the host's own turn" true (exists started);
        (match outcome.cleanup with
         | Ok () -> ()
         | Error failure -> failf "clean-up left: %s" (Walk.cleanup_failure_to_string failure));
        check (list string) "no walk base is left" [] (entries (walks_dir ~base_path)))))
;;

let () =
  run
    "keeper_slack_guest_walk"
    [ ( "walk"
      , [ test_case "a walk answers and leaves the host as it was" `Quick
            test_a_walk_answers_and_leaves_the_host_as_it_was
        ; test_case "fork returns on its own request without changing the Keeper" `Quick
            test_fork_has_its_own_input_and_no_parent_files
        ; test_case "fork tools retain the original turn, conversation and receipt" `Quick
            test_fork_replay_and_delivery
        ; test_case "cancellation during workspace acquisition" `Quick
            test_cancellation_during_workspace_acquisition
        ; test_case "a failed walk still removes what it made" `Quick
            test_a_failed_walk_still_removes_what_it_made
        ; test_case "a blank answer is its own failure" `Quick
            test_a_blank_answer_is_its_own_failure
        ; test_case "a size refusal is its own failure" `Quick
            test_a_size_refusal_is_its_own_failure
        ; test_case "a cancelled walk still removes what it made" `Quick
            test_a_cancelled_walk_still_removes_what_it_made
        ; test_case "a used walk id is refused and its base kept" `Quick
            test_a_used_walk_id_is_refused_and_its_base_kept
        ; test_case "a walk id outside the walks folder is refused" `Quick
            test_a_walk_id_outside_the_walks_folder_is_refused
        ; test_case "an unreaped host keeps the walk's folders" `Quick
            test_an_unreaped_host_keeps_the_walks_folders
        ; test_case "an undecided account is not a refusal" `Quick
            test_an_undecided_account_is_not_a_refusal
        ; test_case "a client saving in the server home is refused" `Quick
            test_a_client_saving_in_the_server_home_is_refused
        ] )
    ; ( "sweep"
      , [ test_case "a leftover and its config folder are removed" `Quick
            test_sweep_removes_a_leftover_and_its_config_folder
        ; test_case "a base whose config folder stays is kept" `Quick
            test_sweep_keeps_a_base_whose_config_folder_stays
        ] )
    ]
;;
