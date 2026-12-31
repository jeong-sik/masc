(* Each simulated container command is a fresh process. Keep the production
   argv builders and the guest relay protocol here. The server and its
   account, turn and test setup belong to the driver alone. *)
open Alcotest
open Masc
open Keeper_guest_fixture
module Microvm = Keeper_sandbox_microvm

let append path value =
  let output = open_out_gen [Open_creat; Open_append; Open_text] 0o600 path in
  Fun.protect ~finally:(fun () -> close_out output)
    (fun () -> output_string output (Yojson.Safe.to_string value ^ "\n"))

let image_platform = `Assoc ["architecture", `String "arm64"; "os", `String "linux"]
let image_entrypoint root =
  let path = Filename.concat root "image-entrypoint" in
  if Sys.file_exists path then
    match json path with
    | `List values -> List.map text values
    | _ -> fail "fixture image entrypoint must be an argv array"
  else []

let image_inspect root reference =
  `List [`Assoc ["id", `String (String.make 64 'a');
    "configuration", `Assoc ["name", `String reference;
      "descriptor", `Assoc ["digest", `String image_digest]];
    "variants", `List [`Assoc ["platform", image_platform;
      "digest", `String ("sha256:" ^ String.make 64 'b');
      "config", `Assoc ["architecture", `String "arm64"; "os", `String "linux";
        "config", `Assoc ["Entrypoint", strings (image_entrypoint root);
                          "Cmd", strings ["/bin/bash"]]]]]]]

let inspect_from_run root arguments =
  let one = Hashtbl.create 16 and repeated = Hashtbl.create 8 in
  let add key v = Hashtbl.replace repeated key (v :: Option.value ~default:[] (Hashtbl.find_opt repeated key)) in
  let rec flags = function
    | ("-d" | "--read-only" | "--rm" | "--no-dns" | "--init") as key :: rest -> Hashtbl.replace one key "true"; flags rest
    | ("--name" | "--user" | "--memory" | "--cpus" | "--workdir" | "--network" | "--dns" | "--entrypoint") as key :: v :: rest ->
      Hashtbl.replace one key v; flags rest
    | ("--label" | "--env" | "-e" | "-v" | "--volume" | "--tmpfs" | "--cap-drop" | "--cap-add"
      | "--publish-socket") as key :: v :: rest ->
      add key v; flags rest
    | image :: command -> image, command
    | [] -> fail "provider did not receive an image"
  in
  let image, explicit_command = flags arguments in
  (* Apple's entrypoint option replaces the image entrypoint; the arguments
     after the image replace its Cmd. Without an override, use the image's
     entrypoint as the prefix. *)
  let command =
    match Hashtbl.find_opt one "--entrypoint" with
    | Some executable -> executable :: explicit_command
    | None -> image_entrypoint root @ explicit_command in
  let all key = Option.value ~default:[] (Hashtbl.find_opt repeated key) |> List.rev in
  let get key = Hashtbl.find one key in
  let mount kind source destination options = `Assoc
    ["type", kind; "source", `String source; "destination", `String destination; "options", strings options] in
  let host raw = match String.split_on_char ':' raw with
    | [source; destination; "ro"] -> mount (`Assoc ["virtiofs", `Assoc []]) source destination ["ro"]
    | [source; destination] -> mount (`Assoc ["virtiofs", `Assoc []]) source destination []
    | _ -> fail "provider received invalid host mount" in
  let volume raw = match String.split_on_char ':' raw with
    | [name; destination] -> mount (`Assoc ["volume", `Assoc ["name", `String name]])
        ("/provider/" ^ name ^ ".img") destination []
    | _ -> fail "provider received invalid volume" in
  let label raw = match String.index_opt raw '=' with
    | Some at -> String.sub raw 0 at, `String (String.sub raw (at + 1) (String.length raw - at - 1))
    | None -> fail "provider received invalid label" in
  let published raw = match String.split_on_char ':' raw with
    | [host_path; guest_path] ->
      `Assoc ["containerPath", `String guest_path; "hostPath", `String host_path]
    | _ -> fail "provider received invalid published socket" in
  let memory = value (Keeper_microvm_guest_size.memory_of_string (get "--memory")) in
  let name = get "--name" in
  let executable, args = match command with first :: rest -> first, rest | [] -> fail "provider got no command" in
  let memory_bytes = Int64.mul (Int64.of_int (Keeper_microvm_guest_size.memory_mib memory)) 1_048_576L in
  let mounts = List.map host (all "-v") @ List.map volume (all "--volume")
      @ List.map (fun destination -> mount (`Assoc ["tmpfs", `Assoc []]) "tmpfs" destination []) (all "--tmpfs") in
  `Assoc ["id", `String name; "status", `Assoc ["state", `String "running"];
    "configuration", `Assoc ["id", `String name;
      "image", `Assoc ["reference", `String image;
        "descriptor", `Assoc ["digest", `String image_digest]];
      "platform", image_platform;
      "resources", `Assoc ["cpus", `Int (int_of_string (get "--cpus")); "memoryInBytes", `Intlit (Int64.to_string memory_bytes)];
      "initProcess", `Assoc ["user", `Assoc ["raw", `Assoc ["userString", `String (get "--user")]];
        "workingDirectory", `String (get "--workdir"); "executable", `String executable;
        "arguments", strings args; "environment", strings ("PATH=/fixture/image/bin" :: all "--env")];
      "mounts", `List mounts; "readOnly", `Bool (Hashtbl.mem one "--read-only");
      "capDrop", strings (all "--cap-drop"); "capAdd", strings (all "--cap-add");
      "publishedSockets", `List (List.map published (all "--publish-socket"));
      "useInit", `Bool (Hashtbl.mem one "--init");
      "networks", `List (match Hashtbl.find_opt one "--network" with
        | Some "none" -> []
        | Some name -> [`Assoc ["network", `String name]]
        | None -> [`Assoc ["network", `String "default"]]); "labels", `Assoc (List.map label (all "--label"))]]

let read_exact fd length =
  let buffer = Bytes.create length in
  let rec loop offset = if offset < length then
      let count = Unix.read fd buffer offset (length - offset) in
      if count = 0 then fail "truncated actual shim frame" else loop (offset + count) in
  loop 0; Bytes.to_string buffer

(* The provider fixture models the guest's mount observation from the mounts
   its own run parser recorded. It can also simulate an absent mount or an
   incomplete observation without claiming either is a successful mount. *)
let fixture_work_mount_response ~root guest =
  let marker name = Sys.file_exists (Filename.concat root name) in
  if marker "work-mount-unverified" then ""
  else if marker "work-mount-absent" then "not_mounted\n"
  else
    let mounts = match field "configuration" guest |> field "mounts" with
      | `List mounts -> mounts
      | _ -> fail "fixture guest mounts are not an array" in
    let work_mounts = List.filter (fun mount ->
      field "destination" mount = `String Microvm.work_volume_guest_root) mounts in
    match work_mounts with
    | [] -> "not_mounted\n"
    | [mount] ->
      let legacy_name = value (Microvm.work_volume_name ~keeper_name:keeper) in
      let scoped_name = value (Microvm.scoped_work_volume_name ~base_path:root ~keeper_name:keeper) in
      let volume_name = match field "type" mount with
        | `Assoc ["volume", `Assoc volume] ->
          (match List.assoc_opt "name" volume with
           | Some (`String name) -> Some name
           | Some _ | None -> None)
        | _ -> None in
      let volume_exists name =
        match Unix.lstat (Filename.concat root (name ^ ".img")) with
        | { Unix.st_kind = Unix.S_REG; _ } -> true
        | { Unix.st_kind = (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK); _ }
        | exception Unix.Unix_error _ -> false in
      (* Both the legacy and workspace-scoped names are accepted: this
         fixture probes those, and #54406 switched Apple guests to scoped
         workspace storage. *)
      (match volume_name with
       | Some name when (name = legacy_name || name = scoped_name
           || Microvm.is_numbered_work_volume_name ~base_path:root ~keeper_name:keeper name)
          && volume_exists name ->
         "mounted\n"
       | Some _ | None -> "")
    | _ :: _ :: _ -> fail "fixture has duplicate work mount destinations"

(* The claims helper that reads who uses the legacy volume, and the one that
   writes that this workspace left it. False for any other helper. *)
let fixture_volume_workspaces ~file rest =
  let left = file "work-volume-left.json" in
  let rows ~none path = if Sys.file_exists path then json path else none in
  let left_entry = List.find_map (fun argument ->
    let prefix = "MASC_VOLUME_LEFT_ENTRY=" in
    if String.starts_with ~prefix argument then
      let from = String.length prefix in
      Some (Yojson.Safe.from_string (String.sub argument from (String.length argument - from)))
    else None) rest in
  let image = match List.rev rest with
    | _script :: "-c" :: "-eu" :: image :: _ -> image
    | _ -> fail "claims helper did not carry its command" in
  let volume_name = value (Microvm.work_volume_name ~keeper_name:keeper) in
  if "container" :: "run" :: rest
     = Keeper_sandbox_microvm_volume_claim_scripts.apple_volume_workspaces_read_argv
         ~keeper_name:keeper ~volume_name ~image
  then (
    print_string (Yojson.Safe.to_string
      (`Assoc ["claims", rows ~none:`Null (file "work-volume-claims.json");
        "left", rows ~none:(`List []) left]) ^ "\n");
    flush stdout; true)
  else match left_entry with
    | Some entry when not (List.exists (String.starts_with ~prefix:"MASC_VOLUME_CLAIMANT=") rest) ->
      (match rows ~none:(`List []) left with
       | `List entries -> save_json left (`List (entries @ [entry]))
       | _ -> fail "invalid fixture list of workspaces that left");
      print_string "left\n"; flush stdout; true
    | Some _ | None -> false

let fixture_shell ~cwd script =
  let previous = Sys.getcwd () in
  Fun.protect ~finally:(fun () -> Unix.chdir previous) (fun () ->
    Unix.chdir cwd;
    let output = Unix.open_process_args_in "/bin/sh" [|"/bin/sh"; "-eu"; "-c"; script|] in
    let stdout = In_channel.input_all output in
    Unix.close_process_in output, stdout)

let fixture_build_input_fields input =
  match List.rev (String.split_on_char '\000' input) with
  | "" :: fields -> List.rev fields
  | _ -> fail "fixture received an unterminated build input"

(* The fields a build helper received in argv after its name and count,
   framed as the NUL-terminated input the rest of the fixture records. *)
let fixture_build_input_of_argv ~name argv =
  let rec after = function
    | helper :: count :: fields when String.equal helper name ->
      if int_of_string_opt count <> Some (List.length fields)
      then fail "the build helper count does not match its fields"
      else (match fields with
        | [] -> ""
        | _ :: _ -> String.concat "\000" fields ^ "\000")
    | _ :: rest -> after rest
    | [] -> fail "the build helper name is missing"
  in
  after argv

let fixture_apply_build_input root kind input =
  let fields = fixture_build_input_fields input in
  match kind with
  | "mkdir" ->
    if models_build_filesystem root then
      List.iter (fun target -> Fs_compat.mkdir_p (fixture_build_target root target)) fields
  | "link" ->
    let rec pairs = function
      | [] -> []
      | checkout :: target :: rest -> (checkout, target) :: pairs rest
      | [_] -> fail "fixture received an incomplete link pair" in
    let actions = pairs fields in
    if models_build_filesystem root then
      List.iter (fun (checkout, target) ->
        let link = Filename.concat (Filename.concat (fixture_work_root root) checkout) "_build" in
        try Unix.symlink target link with Unix.Unix_error _ -> exit 1) actions;
    let scan_output = Filename.concat root "scan-output" in
    if Sys.file_exists scan_output then (
      let rows = value (Microvm.build_scan_rows_of_output (read scan_output)) in
      let output = List.map (fun (row : Microvm.build_scan_row) ->
        let state = match List.assoc_opt row.checkout actions with
          | Some target -> Microvm.Build_symlink target
          | None -> row.state in
        let kind, target = match state with
          | Microvm.Build_absent -> "absent", ""
          | Microvm.Build_real_directory -> "real", ""
          | Microvm.Build_symlink target -> "symlink", target in
        row.checkout ^ "\000" ^ kind ^ "\000" ^ target ^ "\000") rows in
      write scan_output (String.concat "" output))
  | _ -> fail "fixture received an unknown build effect"

let fixture_clean_build_target root =
  (* Model the payload's targeted clean on the disposable volume. It keeps
     the target directory and native lock, and never touches checkout source. *)
  let target = Filename.concat (fixture_build_root root) "new" in
  Sys.readdir target |> Array.iter (fun leaf ->
    if leaf <> ".lock" then Fs_compat.remove_tree (Filename.concat target leaf))

(* The guest agent behind [--publish-socket], as this fixture runs it: a
   process that outlives the [run -d] call that started it, as a guest's first
   process does. It serves while the lease file holds its token; [delete]
   and the next [run -d] take the lease away, and so does removing the
   fixture root. An agent whose test runner was killed before it removed
   the root stops after its lifetime; every test ends well within it. *)
let fixture_agent_lease root = Filename.concat root "agent-lease"
let fixture_agent_poll_sec = 0.05
let fixture_agent_backlog = 16
let fixture_agent_lifetime_sec = 600.

let published_host_sockets row =
  match field "configuration" row |> field "publishedSockets" with
  | `List sockets -> List.map (fun socket -> text (field "hostPath" socket)) sockets
  | _ -> fail "fixture guest published sockets are not an array"

(* An agent is the program its guest was booted with, so a guest marked as
   booted by another build keeps saying so until the next boot. *)
let agent_source_identity root =
  if Sys.file_exists (Filename.concat root another_build_agent)
  then Some { Source_identity.commit = String.make 40 'a'; state = Source_identity.Clean }
  else Source_identity.current

(* The facts the production check reads from a hello: a build's source
   identity, a read-only root, the Keeper's uid and gid (this host's in the fixture)
   and no_new_privs. *)
let fixture_agent_hello root : Exec_ssh_protocol.Relay.hello =
  { relay_version = Exec_ssh_protocol.Relay.version;
    source_identity = agent_source_identity root; root_read_only = true;
    uid = Unix.getuid (); gid = Unix.getgid (); no_new_privs = true }

let rec write_all fd bytes offset =
  if offset < String.length bytes then
    write_all fd bytes (offset + Unix.write_substring fd bytes offset (String.length bytes - offset))

(* One connection: the hello, the kind byte, then one provider process that
   reads the rest of the connection as its stdin, so a request reaches the
   shim emulation an exec request reaches. Its stdout and stderr go back as
   chunks and its exit code as the exit chunk. The provider always exits on
   its own; one ended by a signal leaves the connection without an exit
   chunk, which the host reads as a broken stream. *)
let relay_fixture_agent ~root ~guest conn =
  let module Relay = Exec_ssh_protocol.Relay in
  let send chunk = write_all conn (Relay.encode chunk) 0 in
  send (Relay.Hello (fixture_agent_hello root));
  let kind = Bytes.create 1 in
  let request = match Unix.read conn kind 0 1 with
    | 0 -> None
    | _ -> Relay.request_kind_of_byte (Bytes.get kind 0) in
  match request with
  | None -> ()
  | Some request ->
    let request = match request with
      | Relay.Run -> "run"
      | Relay.Probe -> "probe"
      | Relay.Interactive_run | Relay.Vsock_interactive_run | Relay.Save ->
        failwith "finite survival fixture received another request"
    in
    let stdout_r, stdout_w = Unix.pipe ~cloexec:true () in
    let stderr_r, stderr_w = Unix.pipe ~cloexec:true () in
    let executable = Unix.realpath Sys.executable_name in
    let pid = Unix.create_process executable
        [|executable; "--provider"; root; "agent"; request; guest|] conn stdout_w stderr_w in
    Unix.close stdout_w; Unix.close stderr_w;
    let buffer = Bytes.create Relay.max_payload_bytes in
    let rec pump outputs =
      if outputs <> [] then (
        let ready, _, _ = Unix.select (List.map fst outputs) [] [] (-1.) in
        pump (List.filter (fun (fd, chunk) ->
          not (List.mem fd ready)
          || (match Unix.read fd buffer 0 (Bytes.length buffer) with
              | 0 -> Unix.close fd; false
              | count -> send (chunk (Bytes.sub_string buffer 0 count)); true)) outputs)) in
    pump [stdout_r, (fun bytes -> Relay.Stdout bytes); stderr_r, (fun bytes -> Relay.Stderr bytes)];
    match Unix.waitpid [] pid with
    | _, Unix.WEXITED code -> send (Relay.Exit (Relay.Exited code))
    | _, (Unix.WSIGNALED _ | Unix.WSTOPPED _) -> ()

let serve_fixture_agent ~root ~token ~guest listener =
  let deadline = Unix.gettimeofday () +. fixture_agent_lifetime_sec in
  let leased () = Unix.gettimeofday () < deadline && match read (fixture_agent_lease root) with
    | current -> String.equal current token
    | exception Sys_error _ -> false in
  let rec reap () = match Unix.waitpid [Unix.WNOHANG] (-1) with
    | 0, _ -> ()
    | _, _ -> reap ()
    | exception Unix.Unix_error (Unix.ECHILD, _, _) -> () in
  let rec loop () =
    reap ();
    if leased () then (
      (match Unix.select [listener] [] [] fixture_agent_poll_sec with
       | [], _, _ -> ()
       | _ :: _, _, _ ->
         (match Unix.accept ~cloexec:true listener with
          | conn, _ ->
            (match Unix.fork () with
             | 0 ->
               Unix.close listener;
               (* A forked relay never returns into the loop it came from. *)
               (match relay_fixture_agent ~root ~guest conn with
                | () -> Unix._exit 0
                | exception _ -> Unix._exit 3)
             | _ -> Unix.close conn)
          | exception Unix.Unix_error ((Unix.EINTR | Unix.EAGAIN | Unix.ECONNABORTED), _, _) -> ())
       | exception Unix.Unix_error (Unix.EINTR, _, _) -> ());
      loop ()) in
  loop ()

(* Started before [run -d] reports the guest: the socket listens by then,
   and the agent is detached from the step that booted it. The server kills
   what is left of the call's process group once the call ends, so the call
   waits until the agent has left that group. A socket file
   already at the path fails the bind, as it stops [container run]. *)
let start_fixture_agent ~root row =
  match published_host_sockets row with
  | [] -> ()
  | [host_socket] ->
    let guest = text (field "id" row) in
    let listener = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    Unix.bind listener (Unix.ADDR_UNIX host_socket);
    Unix.listen listener fixture_agent_backlog;
    let token = Printf.sprintf "%d:%.9f" (Unix.getpid ()) (Unix.gettimeofday ()) in
    write (fixture_agent_lease root) token;
    let detached_r, detached_w = Unix.pipe ~cloexec:true () in
    (match Unix.fork () with
     | 0 ->
       Unix.close detached_r;
       ignore (Unix.setsid ());
       Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
       let null = Unix.openfile "/dev/null" [Unix.O_RDWR] 0 in
       List.iter (fun fd -> Unix.dup2 ~cloexec:false null fd) [Unix.stdin; Unix.stdout; Unix.stderr];
       Unix.close null;
       ignore (Unix.write_substring detached_w "d" 0 1);
       Unix.close detached_w;
       (match serve_fixture_agent ~root ~token ~guest listener with
        | () -> Unix._exit 0
        | exception _ -> Unix._exit 3)
     | _ ->
       Unix.close listener;
       Unix.close detached_w;
       let detached = Unix.read detached_r (Bytes.create 1) 0 1 in
       Unix.close detached_r;
       if detached = 0 then fail "the fixture guest agent ended before it was detached")
  | _ :: _ :: _ -> fail "the fixture guest publishes more than its agent socket"

let retire_fixture_agent ~root row =
  List.iter (fun path ->
    match Unix.unlink path with
    | () -> ()
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ())
    (fixture_agent_lease root :: published_host_sockets row)

let rec provider_command root args =
  let file name = Filename.concat root name in
  let answer value = print_string (Yojson.Safe.to_string value); flush stdout in
  let guest_rows () = if Sys.file_exists (file "guest.json") then [json (file "guest.json")] else [] in
  let hold ~marker ~started ~released =
    if Sys.file_exists (file marker) then (
      Unix.unlink (file marker);
      write (file started) "";
      let deadline = Unix.gettimeofday () +. 10. in
      while not (Sys.file_exists (file released)) && Unix.gettimeofday () < deadline do
        Unix.sleepf 0.01
      done;
      if not (Sys.file_exists (file released)) then fail (marker ^ " timed out")) in
  match args with
  | "inspect" :: name :: _ ->
    if Sys.file_exists (file "inspect-fails-after-run") && guest_rows () <> [] then exit 1;
    (match guest_rows () with
     | [row] when field "id" row = `String name ->
       let output = if Sys.file_exists (file "inspect-override") then read (file "inspect-override")
         else Yojson.Safe.to_string (`List [row]) in
       hold ~marker:"hold-inspect" ~started:"inspect-held" ~released:"release-inspect";
       print_string output; flush stdout
     | [] | [_] -> exit 1 | _ -> fail "provider invalid rows")
  | ["list"; "--all"; "--format"; "json"] ->
    if Sys.file_exists (file "inventory-fails-after-run") && guest_rows () <> [] then exit 1;
    if Sys.file_exists (file "list-override") then print_string (read (file "list-override"))
    else if Sys.file_exists (file "helper-after-run") && guest_rows () <> [] then
      answer (`List (guest_rows () @
        [`Assoc ["id", `String (Microvm.work_volume_trim_name ~keeper_name:keeper)]]))
    else answer (`List (guest_rows ()))
  | "image" :: "inspect" :: reference :: _ ->
    if Sys.file_exists (file "image-inspect-fails") then exit 1;
    if Sys.file_exists (file "image-inspect-override") then print_string (read (file "image-inspect-override"))
    else answer (image_inspect root reference)
  | "volume" :: "inspect" :: name :: _ ->
    (* A test that wants [Legacy] resolution seeds the legacy volume images
       before boot (see [seed_legacy_volumes]); the real file is what the
       fake's create handler would have built, so inspect and volume list
       agree. Every other boot resolves to [Workspace_scoped]. *)
    if Sys.file_exists (file (name ^ ".img")) then
      answer (`List [`Assoc ["configuration", `Assoc ["name", `String name;
        "format", `String "ext4"; "source", `String (file (name ^ ".img"))]]])
    else exit 1
  | ["volume"; "list"; "--format"; "json"] ->
    answer (`List (Sys.readdir root |> Array.to_list |> List.filter_map (fun leaf ->
      if Filename.check_suffix leaf ".img" then Some (`Assoc ["id", `String (Filename.chop_suffix leaf ".img")]) else None)))
  | ["volume"; "delete"; name] ->
    if Sys.file_exists (file (name ^ ".img")) then Unix.unlink (file (name ^ ".img"));
    let work_names =
      [ value (Microvm.work_volume_name ~keeper_name:keeper)
      ; value (Microvm.scoped_work_volume_name ~base_path:root ~keeper_name:keeper) ]
    in
    let build_names =
      [ value (Microvm.build_volume_name ~keeper_name:keeper)
      ; value (Microvm.scoped_build_volume_name ~base_path:root ~keeper_name:keeper) ]
    in
    (* #54406: Apple guests run with workspace-scoped volume names, so both
       naming forms are accepted here and at creation. *)
    if List.mem name work_names
       && Sys.file_exists (file "work-volume-claims.json") then
      Unix.unlink (file "work-volume-claims.json");
    if models_build_filesystem root && List.mem name build_names
       && Sys.file_exists (fixture_build_root root) then
      Fs_compat.remove_tree (fixture_build_root root)
  | "volume" :: "create" :: rest ->
    let name = List.hd (List.rev rest) in
    if Sys.file_exists (file "build-create-failure")
       && name = value (Microvm.scoped_build_volume_name ~base_path:root ~keeper_name:keeper)
    then (
      prerr_endline "fixture build volume cannot be created"; exit 17);
    create_fake_volume_image ~root ~discard_absent:(Sys.file_exists (file "discard-absent")) name;
    (let build_names =
       [ value (Microvm.build_volume_name ~keeper_name:keeper)
       ; value (Microvm.scoped_build_volume_name ~base_path:root ~keeper_name:keeper) ]
     in
     if models_build_filesystem root && List.mem name build_names then
       Fs_compat.mkdir_p (fixture_build_root root))
  | "run" :: rest ->
    if List.mem "-d" rest then (
      let row = inspect_from_run root rest in
      if Sys.file_exists (file another_build_agent) then Sys.remove (file another_build_agent);
      start_fixture_agent ~root row;
      save_json (file "guest.json") row)
    else if fixture_volume_workspaces ~file rest then ()
    else (
      let rec claimant = function
        | "--env" :: value :: _ when String.starts_with ~prefix:"MASC_VOLUME_CLAIMANT=" value ->
          String.sub value (String.length "MASC_VOLUME_CLAIMANT=")
            (String.length value - String.length "MASC_VOLUME_CLAIMANT=")
        | _ :: rest -> claimant rest
        | [] -> fail "claims helper did not carry a claimant" in
      let claimant = claimant rest in
      let image = match List.rev rest with
        | _script :: "-c" :: "-eu" :: image :: _ -> image
        | _ -> fail "claims helper did not carry its command" in
      let legacy_name = value (Microvm.work_volume_name ~keeper_name:keeper) in
      let expected =
        Microvm.apple_volume_claim_add_argv ~keeper_name:keeper ~volume_name:legacy_name
          ~image ~claimant
      in
      (* Production claims only in the [Legacy] resolution, so only the
         legacy volume name is expected here. *)
      (match expected with
       | "container" :: e when args = e -> ()
       | _ -> fail "unexpected non-guest helper");
      let marker = file "work-volume-claims.json" in
      let claims = if Sys.file_exists marker then match json marker with
        | `List rows -> List.map text rows
        | _ -> fail "invalid fixture claims" else [] in
      let present = List.mem claimant claims in
      if not present then
        save_json marker (`List (List.map (fun item -> `String item) (claims @ [claimant])));
      if Sys.file_exists (file "claim-report-failure") then (
        prerr_endline "fixture claim result unavailable"; exit 17);
      print_string (if present then "present\n" else "added\n");
      flush stdout)
  | "stop" :: _ ->
    if Sys.file_exists (file "replacement-keep-guest") then exit 19
  | "delete" :: rest ->
    if Sys.file_exists (file "replacement-keep-guest") then exit 19;
    (match guest_rows () with
     | [row] when List.mem (text (field "id" row)) rest ->
       Unix.unlink (file "guest.json");
       retire_fixture_agent ~root row
     | [] | [_] -> () | _ -> fail "provider invalid rows")
  (* A request through the agent is the one an exec of the shim carries, so
     it is served by that branch; the call record says it came by the agent. *)
  | ["agent"; "run"; guest] -> provider_command root ["exec"; guest; Microvm.shim_guest_path]
  | ["agent"; "probe"; guest] -> provider_command root ["exec"; guest; Microvm.shim_guest_path; "--probe"]
  | "exec" :: rest ->
    let work_mount_probe = match guest_rows () with
      | [guest] ->
        let name = text (field "id" guest) in
        if "container" :: args = Microvm.work_volume_mounted_probe_argv_for backend ~container_name:name
        then Some guest else None
      | [] -> None
      | _ :: _ :: _ -> fail "provider invalid rows" in
    let build_scan = match guest_rows () with
      | [guest] ->
        let name = text (field "id" guest) in
        "container" :: args = Microvm.build_scan_argv_for backend ~container_name:name
          ~keeper_work_root:(Microvm.keeper_work_root ~keeper_name:keeper)
          ~uid:(Unix.getuid ()) ~gid:(Unix.getgid ())
      | [] -> false
      | _ :: _ :: _ -> fail "provider invalid rows" in
    (match work_mount_probe with
    | Some guest ->
      print_string (fixture_work_mount_response ~root guest);
      flush stdout
    | None -> if build_scan then (
      if Sys.file_exists (file "scan-fail-first") && not (Sys.file_exists (file "scan-failed")) then (
        write (file "scan-failed") ""; prerr_endline "fixture scan failure"; exit 13);
      if models_build_filesystem root then (
        (* [build_scan] matched the complete production argv above; execute
           the actual received script against the modeled work mount. *)
        let script = List.hd (List.rev rest) in
        let status, output = fixture_shell ~cwd:(fixture_work_root root) script in
        if Sys.file_exists (file "release-pending-link-on-mkdir") then
          write (file "scan-before-late-link") output;
        print_string output;
        match status with Unix.WEXITED 0 -> () | _ -> exit 1)
      else if Sys.file_exists (file "scan-output") then print_string (read (file "scan-output"));
      flush stdout)
    else if List.mem "masc-build-mkdir" rest || List.mem "masc-build-link" rest then (
      if List.mem "-i" rest then fail "a build input was sent on stdin";
      let kind = if List.mem "masc-build-mkdir" rest then "mkdir" else "link" in
      let input =
        fixture_build_input_of_argv ~name:(if kind = "mkdir" then "masc-build-mkdir" else "masc-build-link") rest in
      append (file "build-inputs") (`Assoc [
        "kind", `String kind;
        "bytes", `Int (String.length input);
        "sha256", `String (Agent_core_sha256.hex input)]);
      if kind = "link" && Sys.file_exists (file "retain-unconfirmed-build-link") then
        write (file "pending-build-link-input") input;
      if kind = "mkdir" && Sys.file_exists (file "release-pending-link-on-mkdir") then (
        let pending = file "pending-build-link-input" in
        fixture_apply_build_input root "link" (read pending);
        Unix.unlink pending;
        Unix.unlink (file "release-pending-link-on-mkdir");
        write (file "late-build-link-applied") "");
      let applied_before_failure = Sys.file_exists (file "apply-before-build-failure") in
      if applied_before_failure then fixture_apply_build_input root kind input;
      List.iter (fun status ->
        if Sys.file_exists (file (Printf.sprintf "build-effect-status-%d-%s" status kind)) then (
          prerr_endline fixture_effect_stderr;
          exit status)) [127; 2];
      if kind = "mkdir" && Sys.file_exists (file "build-mkdir-fails") then exit 19;
      if not applied_before_failure then fixture_apply_build_input root kind input)
    else if List.mem "--probe" rest then (
      print_string (Exec_ssh_protocol.render_probe {name="masc-exec-shim"; version="3.0.0"; capabilities=[Exec_ssh_protocol.effect_box_capability]; release=None; source_identity=None; boot_id=None});
      flush stdout)
    else if List.mem "masc-mount-probe" rest then (
      print_string "mounted\n";
      flush stdout)
    else if List.mem Microvm.shim_guest_path rest then (
      let header = read_exact Unix.stdin 8 in
      let length = Bytes.get_int64_be (Bytes.of_string header) 0 |> Int64.to_int in
      let request, payload = value (Exec_ssh_protocol.decode_request (header ^ read_exact Unix.stdin length)) in
      append (file "requests") (`Assoc ["argv", strings request.argv;
        "environment", `Assoc (List.map (fun (key,v) -> key, `String v) request.env)]);
      let is_cleanup = request.argv = ["/bin/sh"; "-eu"; "-c";
          Microvm.first_handoff_build_cleanup_script
            ~keeper_work_root:(Microvm.keeper_work_root ~keeper_name:keeper)] in
      let is_maintenance = match request.argv with
        | ["python3"; "-"; "--guest-root"; guest_root; "--build-root"; build_root;
           "--idle-hours"; _; "--apply"] ->
          check string "maintenance uses the Keeper work root"
            (Microvm.keeper_work_root ~keeper_name:keeper) guest_root;
          check string "maintenance uses the disposable build root" Microvm.build_volume_guest_root build_root;
          (match Embedded_config.read "scripts/keeper-build-cleanup.py" with
           | Some expected -> check string "the actual embedded maintenance payload is sent" expected payload
           | None -> fail "embedded maintenance payload is missing");
          append (file "maintenance-requests") (strings request.argv);
          true
        | _ -> false in
      let timed_out = (is_cleanup && Sys.file_exists (file "cleanup-terminal-timeout"))
        || (is_maintenance && Sys.file_exists (file "maintenance-terminal-timeout")) in
      let refused = (is_cleanup && Sys.file_exists (file "cleanup-terminal-refused"))
        || (is_maintenance && Sys.file_exists (file "maintenance-terminal-refused")) in
      let status =
        if is_maintenance then (
          if refused then Unix.WEXITED 0
          else if timed_out then fst (fixture_shell ~cwd:root "kill -TERM $$")
          else (
            if models_build_filesystem root then fixture_clean_build_target root;
            if Sys.file_exists (file "maintenance-terminal-nonzero") then Unix.WEXITED 2
            else Unix.WEXITED 0))
        else if is_cleanup && models_build_filesystem root && not refused then (
          let script = Microvm.first_handoff_build_cleanup_script ~keeper_work_root:(fixture_work_root root) in
          (* Model a shim deadline firing before the first filesystem effect.
             The local helper is reaped before its terminal trailer is sent. *)
          let script = if timed_out then "kill -TERM $$\n" ^ script else script in
          let status, output = fixture_shell ~cwd:root script in
          print_string output; flush stdout;
          status)
        else Unix.WEXITED 0 in
      if is_maintenance && Sys.file_exists (file "maintenance-transport-failure") then (
        prerr_endline "fixture transport ended without a result trailer";
        exit 17);
      if is_maintenance then (
        print_string (Yojson.Safe.to_string (`Assoc ["entries", `List [`Assoc ["action", `String "cleaned"]];
          "private_output", `String fixture_maintenance_stdout]));
        flush stdout);
      (match request.argv with
       | "python3" :: "-c" :: _ -> print_string "{\"entries\":[],\"checkouts\":[],\"limit\":null}"; flush stdout
       | _ -> ());
      let execution_receipt : Exec_ssh_protocol.execution_receipt option =
        if Sys.file_exists (file "cleanup-missing-receipt")
           || (is_maintenance && Sys.file_exists (file "maintenance-missing-receipt")) then None
        else Some {mode=request.mode; boundary=(if refused then Refused else Sandbox_applied)} in
      let payload_exit, signal = match status with
        | Unix.WEXITED code -> Some code, None
        | Unix.WSIGNALED signal when signal = Sys.sigterm ->
          (* The trailer carries the POSIX signal number, rather than
             OCaml's abstract [Sys.sigterm] value. *)
          None, Some 15
        | Unix.WSIGNALED _ -> fail "fixture cleanup helper died from an unexpected signal"
        | Unix.WSTOPPED _ -> fail "fixture cleanup helper stopped without terminating" in
      output_string stderr (Exec_ssh_protocol.render_trailer ?execution_receipt
        {v=request.v; exit=(if refused then None else payload_exit); signal; timed_out;
         shim_error=(if refused then Some (if is_maintenance then fixture_maintenance_refusal
           else "fixture setup refused before cleanup") else None); observed_syscalls=[]});
      flush stderr;
      if refused then exit 1))
  | _ -> fail ("unsupported provider command " ^ String.concat " " args)

let provider root args =
  append (Filename.concat root "calls") (strings args);
  provider_command root args

let () =
  match Array.to_list Sys.argv with
  | _ :: "--provider" :: root :: arguments -> provider root arguments
  | _ -> fail "expected a fixture root and a provider command"
