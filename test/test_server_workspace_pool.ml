open Alcotest

module Pool = Server_workspace_pool
module Selection = Managed_workspace_pool

let checked = function Ok value -> value | Error message -> fail message
let field key json = Yojson.Safe.Util.member key json
let read controller =
  match Pool.observe controller with
  | Ok result -> result
  | Error _ -> fail "cannot read the pool"

let input view action =
  `Assoc ["action", `String action; "revision", field "revision" view]

let fixture f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env "OPENAI_API_KEY" (Some "synthetic-no-network") @@ fun () ->
  let base_path = Filename.temp_dir "pool-console-" "" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let runtime = Runtime_config_commit.For_testing.snapshot () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore runtime;
    Llm_provider.Catalog_snapshot.publish catalog;
    Fs_compat.remove_tree base_path) @@ fun () ->
  let file = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname file);
  let model = {|[{ service = "openai-responses", model = "gpt-5.6-luna" }]|} in
  Out_channel.with_open_bin file (fun out ->
    output_string out "[runtime]\ndefault = \"main\"\n";
    List.iter (fun lane ->
      Printf.fprintf out "[runtime.exact_output_lanes.%s]\nsteps = %s\nmax_output_tokens = 4096\n" lane model)
      (List.sort_uniq String.compare ("librarian_exact" :: Standalone_lane.required_ids));
    Printf.fprintf out {|[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
[providers.openai-responses.credentials]
type = "env"
key = "OPENAI_API_KEY"
[runtime.orders.main]
steps = %s
|} model);
  Eio.Switch.run (fun sw -> f ~sw ~base_path ~file)
;;

let submit controller request =
  let done_, resolve = Eio.Promise.create () in
  let settled _ ~id ~success = Eio.Promise.resolve resolve (id, success) in
  match Pool.start controller request ~settled with
  | Ok receipt ->
    check bool "bound to the preview" true (field "id" receipt = field "revision" request);
    (fun () ->
      let id, ok = Eio.Promise.await done_ in
      check bool "same operation" true (`String id = field "id" receipt);
      ok)
  | Error _ -> fail "operation was not accepted"
;;

let no_execution _ ~id:_ ~success:_ = fail "unexpected operation"

let separate_workspaces () = fixture @@ fun ~sw:_ ~base_path ~file ->
  let module Paths = Managed_workspace_paths in
  let peer = Filename.temp_dir "second workspace " "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree peer) @@ fun () ->
  let runtime base_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  let publish base_path ~edit =
    let path = runtime base_path in
    edit (In_channel.with_open_bin path In_channel.input_all)
    |> Result.map (fun next -> Out_channel.with_open_bin path (fun out -> output_string out next))
  in
  let write path text =
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun out -> output_string out text)
  in
  write (runtime peer) (In_channel.with_open_bin file In_channel.input_all);
  let enable base_path port =
    let expected = checked (Selection.read ~base_path) in
    checked (Selection.change ~base_path ~expected ~publish:(publish base_path) (Enable_verified port))
  in
  let resume base_path = checked (Selection.resume_port ~base_path) in
  let record base_path port =
    let json = `Assoc [ "base", `String base_path; "port", `Int port;
                       "name", `String "masc-fc-000000000001"; "installed", `Bool true ] in
    write (Filename.concat base_path Paths.worker_record) (Yojson.Safe.to_string json)
  in
  enable base_path 21453;
  enable peer 24871;
  record base_path 21453;
  check (option int) "the first worker can be checked for resume" (Some 21453) (resume base_path);
  check (option int) "another workspace's record never starts the helper" None (resume peer);
  record peer 24871;
  checked (Selection.disable_current ~base_path ~publish:(publish base_path));
  check bool "disabled for new Keepers in the first workspace" true
    (Option.is_some (checked (Selection.read ~base_path)).marker);
  check bool "no opt-out in the second workspace" true
    (Option.is_none (checked (Selection.read ~base_path:peer)).marker);
  check (option int) "existing Keepers keep their assigned endpoint" (Some 21453) (resume base_path);
  check (option int) "the second worker uses its own port" (Some 24871) (resume peer);
  let path = Filename.concat peer Paths.worker_record in
  Sys.remove path;
  Unix.symlink (Filename.concat base_path Paths.worker_record) path;
  check bool "refuse a linked record" true (Result.is_error (Selection.resume_port ~base_path:peer));
  check (option int) "the other endpoint survives" (Some 21453) (resume base_path)
;;

let declared_memory () = fixture @@ fun ~sw ~base_path ~file ->
  let original = In_channel.with_open_bin file In_channel.input_all in
  let settings text =
    Out_channel.with_open_bin file (fun out -> output_string out (original ^ text))
  in
  let inspect ~base_path:_ ~selection:_ = Ok (`Assoc ["state", `String "empty"]) in
  let prepare ~task:_ ~base_path:_ ~selection:_ ~update:_ = fail "reading starts nothing" in
  let pool = Pool.create ~sw ~base_path ~inspect ~prepare in
  let shown () = field "worker_memory" (read pool) in
  let size mib declared =
    `Assoc
      [ "mib", `Int mib
      ; "linux_mib", `Int Env_config_sandbox.Runtime.firecracker_worker_linux_mib
      ; "declared", `Bool declared ]
  in
  let default =
    Keeper_microvm_guest_size.memory_mib
      (checked (Env_config_sandbox.Runtime.firecracker_worker_memory_default ()))
  in
  check bool "without a value the build's size is for a new worker only" true
    (shown () = size default false);
  let reviewed = input (read pool) "enable" in
  settings "[sandbox]\nfirecracker_worker_memory = \"4g\"\n";
  check bool "a saved size is read without a restart" true (shown () = size 4096 true);
  check bool "a review of the old size cannot apply the new one" true
    (Pool.start pool reviewed ~settled:no_execution = Error Pool.Changed);
  List.iter (fun value ->
    settings (Printf.sprintf "[sandbox]\nfirecracker_worker_memory = %s\n" value);
    check bool (value ^ " is reported, and the rest of the choice stays readable") true
      (Yojson.Safe.Util.to_string (field "error" (shown ())) <> "");
    check bool (value ^ " never sizes a worker") true
      (Result.is_error
         (Selection.with_command ~base_path ~expected_port:0 Selection.Prepare
            (fun _ -> fail "a refused size reached the setup"))))
    [ {|"1g"|}; {|"4"|}; "4096" ]
;;

let opt_out_current () = fixture @@ fun ~sw:_ ~base_path ~file ->
  let publish ~edit =
    edit (In_channel.with_open_bin file In_channel.input_all)
    |> Result.map (fun next -> Out_channel.with_open_bin file (fun out -> output_string out next))
  in
  let preview = checked (Selection.read ~base_path) in
  checked (Selection.change ~base_path ~expected:preview ~publish (Enable_verified 21453));
  let stale = Selection.change ~base_path ~expected:preview ~publish Disable in
  check bool "a stale web confirmation cannot opt out" true (Result.is_error stale);
  let now = checked (Selection.read ~base_path) in
  check bool "new default intact" true
    (now.pool = Runtime_config_text.Managed_pool { port = 21453; selected = true; internet = false });
  checked (Selection.disable_current ~base_path ~publish);
  let after = checked (Selection.read ~base_path) in
  check bool "CLI opts out of the latest default and keeps the port" true
    (after.pool = Runtime_config_text.Managed_pool { port = 21453; selected = false; internet = false }
     && Option.is_some after.marker)
;;

let update_shim () = fixture @@ fun ~sw ~base_path ~file ->
  let tasks = ref [] in
  let restored_once = ref false in
  let inspect ~base_path:_ ~selection:_ = Error "worker is busy" in
  let prepare ~task ~base_path:_ ~selection ~update =
    let expected_port = Selection.expected_port selection in
    tasks := (task, expected_port) :: !tasks;
    match task with
    | Selection.Check_guest -> Ok 24871
    | Selection.Turn_internet _ -> fail "an update leaves the switch alone"
    | Selection.Replace_worker ->
      if !restored_once then Ok expected_port
      else (
        restored_once := true;
        update { Server_workspace_pool_worker.stage = Restored; transfer = None };
        Error "old package restored")
    | Selection.Replace_shim ->
      update { Server_workspace_pool_worker.stage = Idle; transfer = None };
      Error "guest appeared during confirmation"
  in
  let controller = Pool.create ~sw ~base_path ~inspect ~prepare in
  let first = read controller in
  check bool "cannot update before enrollment" true
    (Pool.start controller (input first "update_shim") ~settled:no_execution = Error Pool.Protected);
  check bool "worker package also needs enrollment" true
    (Pool.start controller (input first "update_worker") ~settled:no_execution = Error Pool.Protected);
  let installed = submit controller (input first "enable") in
  check bool "endpoint installed" true (installed ());
  let before = In_channel.with_open_bin file In_channel.input_all in
  let preview = read controller in
  let request = input preview "update_shim" in
  let posted = submit controller request in
  check bool "no false completion" false (posted ());
  let operation = field "operation" (read controller) in
  check bool "idle failure visible on reconnect" true
    (field "phase" operation = `String "failed" && field "step" (field "progress" operation) = `String "idle");
  check bool "update uses only the enrolled endpoint" true
    (!tasks = [Selection.Replace_shim, 24871; Selection.Check_guest, 0]);
  check string "worker update never edits runtime.toml" before (In_channel.with_open_bin file In_channel.input_all);
  check bool "failed update is not replayable" true
    (Pool.start controller request ~settled:no_execution = Error Pool.Changed);
  let failed = input (read controller) "update_worker" in
  let restored = submit controller failed in
  check bool "a restored service is a failed update" false (restored ());
  let operation = field "operation" (read controller) in
  check bool "restoration survives a dashboard reconnect" true
    (field "phase" operation = `String "failed"
     && field "step" (field "progress" operation) = `String "restored");
  check bool "restoration does not make the old intent replayable" true
    (Pool.start controller failed ~settled:no_execution = Error Pool.Changed);
  let update = submit controller (input (read controller) "update_worker") in
  check bool "explicit service and guest update" true (update ());
  check bool "only a separate confirmation can replace the service" true
    (List.hd !tasks = (Selection.Replace_worker, 24871));
  check string "service update preserves selection" before (In_channel.with_open_bin file In_channel.input_all)
;;

let internet_switch () = fixture @@ fun ~sw ~base_path ~file ->
  let worker = ref false in
  let answers = ref true in
  let lost = ref false in
  let on_turn = ref ignore in
  let contents () = In_channel.with_open_bin file In_channel.input_all in
  let replace text = Out_channel.with_open_bin file (fun out -> output_string out text) in
  (* What a check would tell the worker. *)
  let saved_switch () =
    let rec find = function
      | "--saved-internet" :: word :: _ -> Some word
      | _ :: rest -> find rest
      | [] -> None
    in
    find (checked (Selection.with_command ~base_path ~expected_port:0 Selection.Prepare (fun argv -> Ok argv)))
  in
  let without_pool = contents () in
  let inspect ~base_path:_ ~selection:_ = Ok (`Assoc ["state", `String "stopped"]) in
  let prepare ~task ~base_path:_ ~selection:_ ~update:_ =
    match task with
    | Selection.Check_guest -> Ok 24871
    | Selection.Turn_internet _ when not !answers -> Error "the worker did not answer"
    | Selection.Turn_internet on ->
      worker := on;
      !on_turn ();
      if !lost then (lost := false; Error "the connection ended before the answer") else Ok 24871
    | Selection.Replace_shim | Selection.Replace_worker -> fail "the switch replaces nothing"
  in
  let controller = Pool.create ~sw ~base_path ~inspect ~prepare in
  check bool "there is nothing to open before an install" true
    (Pool.start controller (input (read controller) "internet_on") ~settled:no_execution = Error Pool.Protected);
  check bool "installed" true ((submit controller (input (read controller) "enable")) ());
  let rec measured attempts =
    let view = read controller in
    if field "worker" view <> `Null then view
    else if attempts = 0 then fail "the worker was never measured"
    else (Eio.Fiber.yield (); measured (attempts - 1))
  in
  let installed = measured 1000 in
  check bool "an install stays closed" true (field "internet" installed = `Bool false);
  check bool "one request turns it on" true ((submit controller (input installed "internet_on")) ());
  let opened = read controller in
  check bool "in the worker" true !worker;
  check (option string) "and in the next check of the worker" (Some "on") (saved_switch ());
  let opened_file = contents () in
  check bool "the next read shows it" true (field "internet" opened = `Bool true);
  check bool "beside the resources measured before it" true
    (field "worker" opened = field "worker" installed);
  check bool "an open terminal keeps its binding" true
    (field "terminal_revision" installed = field "terminal_revision" opened);
  check bool "and another turns it off" true ((submit controller (input opened "internet_off")) ());
  check bool "closed again" true (not !worker && field "internet" (read controller) = `Bool false);
  answers := false;
  check bool "a worker that does not answer" false
    ((submit controller (input (read controller) "internet_on")) ());
  check bool "is not shown as open" true (field "internet" (read controller) = `Bool false);
  answers := true;
  check (option string) "a check closes a worker left open" (Some "off") (saved_switch ());
  lost := true;
  check bool "a change whose answer is lost is not a success" false
    ((submit controller (input (read controller) "internet_on")) ());
  check bool "and the worker goes back to the saved setting" false !worker;
  (* The file changes between the worker's answer and the save. *)
  let closed_file = contents () in
  let press_while_the_file_becomes text =
    on_turn := (fun () -> on_turn := ignore; replace text);
    (submit controller (input (read controller) "internet_on")) ()
  in
  check bool "a change that cannot be saved" false (press_while_the_file_becomes without_pool);
  check bool "is taken back from the worker" false !worker;
  replace closed_file;
  check bool "a failed save" false (press_while_the_file_becomes opened_file);
  check bool "leaves the worker with what the file says" true
    (!worker && field "internet" (read controller) = `Bool true)
;;

let lifecycle () = fixture @@ fun ~sw ~base_path ~file ->
  let inspect_started, inspected = Eio.Promise.create () in
  let release, release_probe = Eio.Promise.create () in
  let inspections = ref 0 in
  let inspect ~base_path:_ ~selection:_ =
    incr inspections;
    if !inspections = 1 then Eio.Promise.resolve inspected ();
    Eio.Promise.await release;
    Ok (`Assoc ["state", `String "empty"; "local_shim", `Bool true])
  in
  let prepare_started, started = Eio.Promise.create () in
  let guest, finish = Eio.Promise.create () in
  let visited = ref [] in
  let prepare ~task ~base_path:_ ~selection ~update =
    let expected_port = Selection.expected_port selection in
    check bool "ordinary actions never replace the binary" true (task = Selection.Check_guest);
    visited := expected_port :: !visited;
    update { Server_workspace_pool_worker.stage = Kernel; transfer = Some (4096, 8192) };
    if expected_port = 0 then Eio.Promise.resolve started ();
    Eio.Promise.await guest;
    Ok 22565
  in
  let controller = Pool.create ~sw ~base_path ~inspect ~prepare in
  let original = In_channel.with_open_bin file In_channel.input_all in
  let preview = read controller in
  Eio.Promise.await inspect_started;
  let again = match Pool.observe ~refresh:true controller with
    | Ok view -> view
    | Error _ -> fail "failed to refresh during a probe"
  in
  check int "concurrent reads share a probe" 1 !inspections;
  check bool "no invented metrics" true (field "worker" again = `Null);
  check (list int) "reading does not provision" [] !visited;
  Eio.Promise.resolve release_probe ();
  let command = input preview "enable" in
  let done_ = submit controller command in
  Eio.Promise.await prepare_started;
  check bool "reject a second install" true
    (Pool.start controller command ~settled:no_execution = Error Pool.Busy);
  let observed = field "operation" (read controller) in
  check bool "progress survives reconnect" true (field "received" (field "progress" observed) = `Int 4096);
  check string "pending guest proof leaves config intact" original
    (In_channel.with_open_bin file In_channel.input_all);
  Eio.Promise.resolve finish ();
  check bool "worker proved" true (done_ ());
  let enabled = read controller in
  check bool "committed" true (field "selection" enabled = `String "default");
  check bool "never resubmit after loss of acknowledgement" true
    (Pool.start controller command ~settled:no_execution = Error Pool.Changed);
  let disable = submit controller (input enabled "disable") in
  check bool "disabled" true (disable ());
  let choice = checked (Selection.read ~base_path) in
  check bool "keep the endpoint for prior assignments" true
    (choice.pool = Runtime_config_text.Managed_pool { port = 22565; selected = false; internet = false });
  check bool "persist opt-out" true (Option.is_some choice.marker);
  let verify = submit controller (input (read controller) "verify") in
  check bool "checked existing endpoint" true (verify ());
  check (list int) "disable never opens a guest" [22565; 0] !visited;
  check bool "verify is not opt-in" true ((checked (Selection.read ~base_path)).pool = choice.pool)
;;

let catalog_change () = fixture @@ fun ~sw ~base_path ~file ->
  let original = In_channel.with_open_bin file In_channel.input_all in
  let register port =
    Out_channel.with_open_bin file (fun out ->
      Printf.fprintf out {|%s
[exec.ssh.endpoints.lab]
host = "127.0.0.1"
user = "worker"
port = %d
remote_root = "/masc-work"
[exec.ssh.endpoints.external]
host = "elsewhere.example"
user = "other"
remote_root = "/masc-work"
|} original port)
  in
  let measured, resolve = Eio.Promise.create () in
  let inspect ~base_path:_ ~(selection : Selection.selection) =
    let local (ep : Selection.local_endpoint) = ep.name, ep.user, ep.port, ep.pin in
    let entries = List.map local selection.local_endpoints in
    if not (Eio.Promise.is_resolved measured) then Eio.Promise.resolve resolve entries;
    Ok (`Assoc ["state", `String "empty"; "local_shim", `Bool true; "linked", `List []])
  in
  let prepare ~task:_ ~base_path:_ ~selection:_ ~update:_ = fail "observation must not install" in
  register 54001;
  let c = Pool.create ~sw ~base_path ~inspect ~prepare in
  ignore (read c);
  check bool "only registered loopback endpoints and their pins reach the observer" true
    (Eio.Promise.await measured = ["lab", "worker", 54001, ".masc/ssh/known_hosts.d/lab"]);
  let first = read c in
  check bool "a cached measurement is available" true (field "worker" first <> `Null);
  register 54002;
  let second = read c in
  check bool "a port change invalidates the sample" true (field "worker" second = `Null);
  check bool "registration changes do not change the install preference" true
    (field "revision" first = field "revision" second)
;;

let worker_replacement () = fixture @@ fun ~sw ~base_path ~file:_ ->
  let inspect ~base_path:_ ~selection:_ = Error "no measurement" in
  let prepare ~task:_ ~base_path:_ ~selection:_ ~update:_ = fail "must not start a replacement" in
  let controller = Pool.create ~sw ~base_path ~inspect ~prepare in
  let path = Filename.concat base_path Managed_workspace_paths.worker_record in
  let replace name =
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun out ->
      Yojson.Safe.to_channel out (`Assoc [ "name", `String name; "port", `Int 54321;
                                          "installed", `Bool true; "base", `String base_path ]));
    Unix.chmod path 0o600
  in
  let old = read controller in
  replace "masc-fc-000000000001";
  let first = read controller in
  check bool "new record supersedes an empty preview" true
    (Pool.start controller (input old "enable") ~settled:no_execution = Error Pool.Changed);
  replace "masc-fc-000000000002";
  check bool "same port and different worker supersedes the previous preview" true
    (Pool.start controller (input first "enable") ~settled:no_execution = Error Pool.Changed)
;;

let concurrent_choice () = fixture @@ fun ~sw ~base_path ~file ->
  let inspect ~base_path:_ ~selection:_ = Error "unavailable" in
  let prepare ~task:_ ~base_path:_ ~selection:_ ~update:_ =
    checked (Selection.disable_current ~base_path ~publish:(fun ~edit:_ -> fail "no managed endpoint"));
    Ok 23456
  in
  let c = Pool.create ~sw ~base_path ~inspect ~prepare in
  let original = In_channel.with_open_bin file In_channel.input_all in
  let finish = submit c (input (read c) "enable") in
  check bool "installation lost the race" false (finish ());
  check string "later opt-out preserved" original (In_channel.with_open_bin file In_channel.input_all);
  check bool "still opted out" true (field "selection" (read c) = `String "disabled")
;;

let terminal_target () = fixture @@ fun ~sw ~base_path ~file:_ ->
  let worker = "masc-fc-000000000001" and keeper = "pilot" and generation = String.make 32 'd' in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p keepers;
  let declare endpoint =
    Out_channel.with_open_bin (Filename.concat keepers (keeper ^ ".toml")) (fun out ->
      Printf.fprintf out {|[keeper]
activation_mode = "manual"
sandbox_profile = "remote_ssh"
remote_endpoint = "%s"
instructions = "Use the assigned workspace."
|} endpoint)
  in
  declare Runtime_config_text.workspace_pool_name;
  let guest = `Assoc ["state", `String "running"; "keeper", `String keeper;
                       "generation", `String generation; "users", `Int 0] in
  let usage = `Assoc ["guests", `List [guest]; "worker_current", `Bool true] in
  let observed, finished = Eio.Promise.create () in
  let inspect ~base_path:_ ~(selection : Selection.selection) =
    if Option.is_none selection.managed_endpoint then Error "not enrolled"
    else (
      if not (Eio.Promise.is_resolved observed) then Eio.Promise.resolve finished ();
      Ok (`Assoc ["state", `String "running"; "name", `String worker; "usage", usage]))
  in
  let prepare ~task:_ ~base_path:_ ~selection:_ ~update:_ = Ok 21453 in
  let controller = Pool.create ~sw ~base_path ~inspect ~prepare in
  let install = submit controller (input (read controller) "enable") in
  check bool "installed" true (install ());
  let view = read controller in
  Eio.Promise.await observed;
  let revision = Yojson.Safe.Util.to_string (field "terminal_revision" view) in
  let target : Pool.terminal_target = { keeper; worker; generation; revision } in
  let accepted request = Result.is_ok (Pool.terminal_selection controller request) in
  check bool "the same managed boot is eligible" true (accepted target);
  List.iter (fun other -> check bool "another selection has no authority" false (accepted other))
    [{target with revision = "prior"}; {target with worker = "linked"};
     {target with keeper = "beta"}; {target with generation = String.make 32 'a'}];
  let verified = submit controller (input view "verify") in
  check bool "an existing shell survives the guest check" true (Pool.still_assigned controller target);
  check bool "guest verified" true (verified ());
  let checked = read controller in
  check bool "setup confirmation consumed" true (field "revision" view <> field "revision" checked);
  check bool "terminal identity retained" true (field "terminal_revision" checked = `String revision);
  check bool "a verified worker retains its shell" true (Pool.still_assigned controller target);
  declare "elsewhere";
  check bool "moving the Keeper prevents attach" false (accepted target);
  check bool "and withdraws a live session" false (Pool.still_assigned controller target)
;;

let terminal_session () =
  let module T = Server_workspace_terminal_session in
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 5. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let control confirm =
    T.Control (Yojson.Safe.to_string (`Assoc [
      "type", `String "open"; "worker", `String "managed"; "keeper", `String "pilot";
      "revision", `String "selected"; "generation", `String (String.make 32 'b');
      "confirmed", `Bool confirm]))
  in
  let connect ?(session_clock = clock) ?(allowed = fun _ -> true) ?(assigned = fun _ -> true) launch =
    let events = Eio.Stream.create max_int in
    let send = Eio.Stream.add events in
    let receive = T.connect ~sw ~clock:session_clock ~allowed ~assigned ~launch ~send in
    receive, (fun () -> Eio.Stream.take events)
  in
  let refused first reason =
    let started = ref false in
    let receive, next = connect ~allowed:(fun _ -> false)
      (fun _ _ -> started := true; T.Unavailable) in
    receive first;
    check bool "rejected" true (next () = T.Closed reason);
    check bool "no dispatch" false !started
  in
  refused (control false) T.Protocol;
  refused (T.Input "unconfirmed") T.Protocol;
  refused (control true) T.Denied;
  let live = ref true and starts = ref 0 and released = ref 0 in
  let sink = Buffer.create 32 in
  let launch (_ : Pool.terminal_target) (serve : T.serve) =
    incr starts;
    Fun.protect ~finally:(fun () -> incr released) (fun () ->
      serve ~input:(Eio.Flow.string_source "masc-pty-v1\n\027[32mguest") ~output:(Eio.Flow.buffer_sink sink);
      T.Finished)
  in
  let receive, next = connect ~allowed:(fun _ -> !live) launch in
  receive (control true);
  check bool "ready before data" true (next () = T.Ready);
  check bool "deliver bytes" true (next () = T.Output "\027[32mguest");
  receive (T.Control {|{"type":"resize","cols":100,"rows":33}|});
  check bool "resize delivered" true (next () = T.Written);
  receive (T.Input "한\003");
  check bool "input delivered while output is pending" true (next () = T.Written);
  check string "framed resize and raw input" "\000\000\000!\000d\000\004한\003" (Buffer.contents sink);
  live := false;
  receive (T.Input "must not reach guest");
  check bool "credentials revoked" true (next () = T.Closed T.Denied);
  let stale, finished = connect ~assigned:(fun _ -> false) launch in
  stale (control true);
  check bool "reassigned before PTY ready" true (finished () = T.Closed T.Changed);
  let cancel, result = connect launch in
  cancel (control true);
  check bool "new channel" true (result () = T.Ready);
  check bool "blocked until the browser drains" true (result () = T.Output "\027[32mguest");
  cancel T.Disconnect;
  check bool "cancel without output ack" true (result () = T.Closed T.Disconnected);
  cancel (T.Input "after close");
  let resume, status = connect launch in
  resume (control true);
  check bool "explicit re-open" true (status () = T.Ready);
  check bool "must drain this channel" true (status () = T.Output "\027[32mguest");
  resume (T.Control {|{"type":"ack"}|});
  check bool "clean EOF after ack" true (status () = T.Closed T.Finished);
  check string "no leaked or replayed input" "\000\000\000!\000d\000\004한\003" (Buffer.contents sink);
  let pending allowed =
    let timer = Eio_mock.Clock.make () in
    let interval = Server_mcp_transport_http_headers.sse_ping_interval_s in
    let receive, next =
      connect ~session_clock:(timer :> float Eio.Time.clock_ty Eio.Resource.t) ~allowed launch
    in
    receive (control true);
    check bool "attached on mock clock" true (next () = T.Ready);
    check bool "pending output" true (next () = T.Output "\027[32mguest");
    let advance now =
      Eio.Fiber.yield ();
      Eio_mock.Clock.set_time timer now;
      next ()
    in
    check bool "keepalive while output is blocked" true (advance interval = T.Ping);
    receive, advance, next, interval
  in
  let signed_in = ref true in
  let answer, tick, _, period = pending (fun _ -> !signed_in) in
  answer T.Pong;
  signed_in := false;
  check bool "quiet sign-out" true (tick (2. *. period) = T.Closed T.Denied);
  let _, tick, _, period = pending (fun _ -> true) in
  check bool "missing pong" true (tick (2. *. period) = T.Closed T.Stalled);
  let answer, tick, next, period = pending (fun _ -> true) in
  answer T.Pong;
  check bool "heartbeat continues" true (tick (2. *. period) = T.Ping);
  answer T.Pong;
  let at_limit = tick Server_mcp_transport_http_headers.sse_stalled_after_s in
  let final = if at_limit = T.Ping then next () else at_limit in
  check bool "heartbeat does not acknowledge output" true (final = T.Closed T.Stalled);
  check int "one child per explicit confirmation" 7 !starts;
  check int "all children released" !starts !released
;;

let () =
  run "managed workspace console"
    [ "workspace", [ test_case "confirm, type, resize, revoke and disconnect" `Quick terminal_session
                   ; test_case "a terminal pins a declared Keeper and an observed generation" `Quick terminal_target
                   ; test_case "read, prepare, inspect progress, opt out and verify" `Quick lifecycle
                   ; test_case "only a declared size is for an existing worker" `Quick declared_memory
                   ; test_case "loopback inventory follows changes to the SSH catalog" `Quick catalog_change
                   ; test_case "same-port worker replacement invalidates confirmation" `Quick worker_replacement
                   ; test_case "worker records and opt-outs are workspace-local" `Quick separate_workspaces
                   ; test_case "explicit CLI opt-out after a concurrent installation" `Quick opt_out_current
                   ; test_case "explicit update and concurrent lease" `Quick update_shim
                   ; test_case "the internet of the VMs turns on and off" `Quick internet_switch
                   ; test_case "CLI opt-out during guest check" `Quick concurrent_choice ] ]
