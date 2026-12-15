(* A provider process fixture, not a VM. Production CLI capture, durable
   identity storage, boot/adoption, shim framing and process boundaries are
   real; the provider independently renders inspect from received run argv. *)
open Alcotest
open Masc
module Turn = Keeper_turn_sandbox_runtime
module Microvm = Keeper_sandbox_microvm
module Backend = Keeper_microvm_backend
module Profile = Keeper_types_profile_sandbox

(* The shipped catalog's layouts: a started server writes one shim config
   for each (RFC guest-shim-config-follows-its-image D3). *)
let shipped_images () =
  match Keeper_sandbox_image_resolver.shipped_layouts () with
  | Ok images -> images
  | Error error -> Alcotest.fail (Keeper_sandbox_image_catalog.load_error_to_string error)

let write path content = Out_channel.with_open_bin path (fun output -> output_string output content)
let read path = In_channel.with_open_bin path In_channel.input_all
(* A fixture shim this server will mount: it declares the relay version the
   host speaks (#52968). *)
(* This test binary's source identity: the server under test runs only a
   shim that declares it (RFC host-and-shim-share-one-build-identity). *)
let this_source_declaration =
  match Source_identity.current with
  | Some identity -> Source_identity.declaration identity
  | None -> failwith "this test build has no source identity"

let shim_fixture = "#!/bin/sh\nexit 0\n# " ^ this_source_declaration ^ "\n"
let json path = Yojson.Safe.from_string (read path)
let save_json path value = write path (Yojson.Safe.to_string value)
let append path value =
  let output = open_out_gen [Open_creat; Open_append; Open_text] 0o600 path in
  Fun.protect ~finally:(fun () -> close_out output)
    (fun () -> output_string output (Yojson.Safe.to_string value ^ "\n"))
let strings values = `List (List.map (fun value -> `String value) values)
let field key = function `Assoc fields -> List.assoc key fields | _ -> fail "expected object"
let text = function `String value -> value | _ -> fail "expected string"
let value = function Ok value -> value | Error detail -> fail detail
(* Snapshots are 0500. Moving one to another parent on Linux would require
   write permission to update its [..] entry; a sibling keeps it immutable. *)
let held_snapshot_path snapshot name = Filename.concat (Filename.dirname snapshot) name
let replace key value = function
  | `Assoc fields -> `Assoc ((key, value) :: List.remove_assoc key fields)
  | _ -> fail "fixture replacement requires an object"

let foreign_guest row ~state =
  let config = field "configuration" row in
  let labels = field "labels" config
    |> replace Keeper_sandbox_runtime_setup.sandbox_base_path_hash_label_key
         (`String "ff1829ae702ebee4ebcf998baaf17734")
    |> replace Keeper_microvm_boot_plan.label_key (`String "different") in
  row
  |> replace "configuration" (replace "labels" labels config)
  |> replace "status" (`Assoc ["state", `String state])

let guest_with_labels row change =
  let config = field "configuration" row in
  let labels = change (field "labels" config) in
  replace "configuration" (replace "labels" labels config) row

let keeper = "guest-survival-fixture"
let backend = Backend.Apple_container
let network_mode = Profile.Network_none
let fixture_effect_stderr = "fixture-private-helper-stderr"
let fixture_maintenance_stdout = "fixture-private-maintenance-stdout"
let fixture_maintenance_secret = "opaque-audit-fixture-credential"
let fixture_maintenance_refusal =
  "fixture maintenance refused " ^ String.make 1100 'x'
  ^ " Authorization: Bearer " ^ fixture_maintenance_secret

let image_digest = "sha256:" ^ String.make 64 'a'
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
       | Some name when (name = legacy_name || name = scoped_name) && volume_exists name ->
         "mounted\n"
       | Some _ | None -> "")
    | _ :: _ :: _ -> fail "fixture has duplicate work mount destinations"

(* These directories model the two named volumes. The production cleanup and
   scan scripts run over this test-owned work tree; build effects retain their
   guest-visible link targets while their directories live under [root]. *)
let fixture_work_root root = Filename.concat (Filename.concat root "guest-work") keeper
let fixture_build_root root = Filename.concat root "guest-build"
let models_build_filesystem root = Sys.file_exists (Filename.concat root "model-build-filesystem")

let fixture_shell ~cwd script =
  let previous = Sys.getcwd () in
  Fun.protect ~finally:(fun () -> Unix.chdir previous) (fun () ->
    Unix.chdir cwd;
    let output = Unix.open_process_args_in "/bin/sh" [|"/bin/sh"; "-eu"; "-c"; script|] in
    let stdout = In_channel.input_all output in
    Unix.close_process_in output, stdout)

let fixture_build_target root target =
  match String.split_on_char '/' target with
  | [""; "masc-build"; leaf] when leaf <> "" && leaf <> "." && leaf <> ".." ->
    Filename.concat (fixture_build_root root) leaf
  | _ -> fail "fixture received an invalid build target"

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

let initialize_build_filesystem root =
  write (Filename.concat root "model-build-filesystem") "";
  let work = fixture_work_root root in
  List.iter (fun checkout ->
    let directory = Filename.concat work checkout in
    Fs_compat.mkdir_p directory;
    write (Filename.concat directory "dune-project") "(lang dune 3.20)\n") ["ready"; "new"];
  Unix.symlink "/masc-build/ready" (Filename.concat work "ready/_build");
  Fs_compat.mkdir_p (Filename.concat work "new/_build");
  write (Filename.concat work "new/_build/old-output") "output before the first handoff"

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

(* The facts the production check reads from a hello: this build's source
   identity, a read-only root, the Keeper's uid and gid (this host's in the fixture)
   and no_new_privs. *)
let fixture_agent_hello () : Exec_ssh_protocol.Relay.hello =
  { relay_version = Exec_ssh_protocol.Relay.version;
    source_identity = Source_identity.current; root_read_only = true;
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
  send (Relay.Hello (fixture_agent_hello ()));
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
      | Relay.Interactive_run -> failwith "finite survival fixture received an interactive request"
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
   and the agent is detached from the step that booted it. A socket file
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
    (match Unix.fork () with
     | 0 ->
       ignore (Unix.setsid ());
       Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
       let null = Unix.openfile "/dev/null" [Unix.O_RDWR] 0 in
       List.iter (fun fd -> Unix.dup2 ~cloexec:false null fd) [Unix.stdin; Unix.stdout; Unix.stderr];
       Unix.close null;
       (match serve_fixture_agent ~root ~token ~guest listener with
        | () -> Unix._exit 0
        | exception _ -> Unix._exit 3)
     | _ -> Unix.close listener)
  | _ :: _ :: _ -> fail "the fixture guest publishes more than its agent socket"

(* The discard default comes in as an argument: reading the [discard-absent]
   marker here would couple the fresh-image encoding to write order, which is
   how a seeded [discard-absent] test used to silently get a discard-set
   image. *)
let create_fake_volume_image ~root ~discard_absent name =
  let bytes = Bytes.make 2048 '\000' in
  Bytes.set_uint16_le bytes (1024 + 0x38) 0xEF53;
  Bytes.set_int32_le bytes (1024 + 0x100) (if discard_absent then 0l else 0x0400l);
  write (Filename.concat root (name ^ ".img")) (Bytes.to_string bytes)

(* Tests that intend the legacy volume resolution must model a pre-existing
   legacy volume image before boot (the creation path never writes one, so
   the fake's inspect would otherwise lie about the volume). The seed also
   mirrors the fake create handler's side effect of modeling the build
   filesystem root for the build volume. *)
let seed_legacy_volumes ~discard_absent root =
  let work = value (Microvm.work_volume_name ~keeper_name:keeper) in
  let build = value (Microvm.build_volume_name ~keeper_name:keeper) in
  create_fake_volume_image ~root ~discard_absent work;
  create_fake_volume_image ~root ~discard_absent build;
  if models_build_filesystem root then Fs_compat.mkdir_p (fixture_build_root root)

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
      start_fixture_agent ~root row;
      save_json (file "guest.json") row)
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
        "sha256", `String Agent_core_sha256.(digest_string input |> to_hex)]);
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
      print_string (Exec_ssh_protocol.render_probe {name="masc-exec-shim"; version="3.0.0"; capabilities=[]; release=None; boot_id=None});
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

let meta () =
  let meta = value (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper; "trace_id", `String "survival-process-fixture"])) in
  (* A booting meta names its image: the guest mounts that image's shim
     config (RFC guest-shim-config-follows-its-image D4). *)
  {meta with sandbox_profile=Profile.Micro_vm; microvm_backend=Some backend; network_mode;
             sandbox_image=Some "base"}

(* Generate an actual shortened-name collision under this test-owned root. *)
let colliding_fixture_bases root =
  let seen = Hashtbl.create 131_071 in
  let rec find index =
    if index = 1_000_000 then fail "fixture could not find a workspace hash collision";
    let path = Filename.concat root ("authority-workspace-" ^ string_of_int index) in
    let hash = Digest.to_hex (Digest.string path) in
    let prefix = String.sub hash 0 8 in
    match Hashtbl.find_opt seen prefix with
    | Some first -> first, path
    | None -> Hashtbl.add seen prefix path; find (index + 1) in
  find 0

let process_step root operation =
  (* This provider fixture opens no network. Declare its resolver explicitly
     instead of inheriting a host-only systemd resolver in Linux CI. *)
  Unix.putenv "MASC_KEEPER_MICROVM_DNS" "192.0.2.53";
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  (* The agent transport connects from this fiber with these. *)
  Eio_context.set_net (Eio.Stdenv.net env);
  Eio_context.set_clock (Eio.Stdenv.clock env);
  Process_eio.init ~cwd_default:Eio.Path.(fs / root)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  let base, other_base =
    if operation = "authority-collision" then
      let first, second = colliding_fixture_bases root in first, Some second
    else root, None in
  Option.iter (fun other ->
    List.iter (fun base_path ->
      let shim = Config_dir_resolver.microvm_shim_dir ~base_path in
      Fs_compat.mkdir_p shim;
      let binary = Filename.concat shim Microvm.shim_binary_name in
      write binary shim_fixture; Unix.chmod binary 0o700) [base; other]) other_base;
  let config = Workspace.default_config base in
  value (Keeper_microvm_shim_readiness.initialize ~fs ~base_path:base ~images:(shipped_images ())
    |> Result.map_error Keeper_microvm_shim_readiness.error_message);
  Option.iter (fun other ->
    value (Keeper_microvm_shim_readiness.initialize ~fs ~base_path:other ~images:(shipped_images ())
      |> Result.map_error Keeper_microvm_shim_readiness.error_message);
    Fs_compat.mkdir_p (Workspace.keepers_runtime_dir config);
    let directory = value (Keeper_github_identity.ensure_config_dir ~config ~keeper_name:keeper) in
    let hosts = Filename.concat directory "hosts.yml" in
    write hosts "github.com:\n    user: fixture\n    oauth_token: first-fixture-token\n    git_protocol: https\n";
    Unix.chmod hosts 0o600) other_base;
  let effective_network = if operation = "override" then Profile.Network_inherit else network_mode in
  let runtime = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image") ~network_mode:effective_network () in
  if operation = "teardown" then (
    match Turn.teardown_keeper_sandbox_by_name ~timeout_sec:10. ~config ~keeper_name:keeper
        ~backend:Keeper_sandbox.Micro_vm ~microvm_backend:backend () with
    | Ok () -> exit 0
    | Error detail -> prerr_endline detail; exit 2);
  if operation = "cleanup-attached" then (
    match Turn.cleanup_attached_builds ~config ~meta:(meta ()) ~retention_sec:0. () with
    | Ok _ -> exit 0
    | Error detail -> prerr_endline detail; exit 2);
  (* The error text names which side of the typed split failed, so a test
     can tell a guest failure from an identity failure. *)
  let prepare_identity () =
    Turn.prepare_github_identity_secret_files ~timeout_sec:10. runtime
    |> Result.map_error (fun error ->
         let side = match error with
           | Turn.Sandbox_unavailable _ -> "sandbox_unavailable"
           | Turn.Identity_unavailable _ -> "identity_unavailable" in
         side ^ ": " ^ Turn.github_identity_preparation_error_message error) in
  let initialize_review_fixture () =
    let prompts = Filename.concat (Masc_test_deps.find_project_root ()) "config/prompts" in
    Prompt_registry.set_markdown_dir prompts;
    Prompt_registry.load_prompts_from_directory prompts;
    Masc_test_deps.init_unified_tool_registry ();
    let local_config = Filename.concat (Workspace.masc_dir config) "config" in
    Fs_compat.mkdir_p local_config;
    Unix.putenv Env_config_core.config_dir_env_key local_config;
    Config_dir_resolver.reset ();
    let declaration = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:base keeper in
    Fs_compat.mkdir_p (Filename.dirname declaration);
    write declaration (Printf.sprintf
      "[keeper]\nname = %S\ninstructions = \"fixture\"\nsandbox_profile = \"microvm\"\nsandbox_image = \"base\"\nmicrovm_backend = \"apple_container\"\nnetwork_mode = \"none\"\n" keeper);
    value (Keeper_meta_store.replace_snapshot config (meta ())) in
  let diagnostic_read ~config ~meta =
    let endpoint = value (Turn.microvm_attached_endpoint ~timeout_sec:10. ~config ~meta ()) in
    let read_only = Keeper_sandbox_remote.runner ~timeout_sec:10. ~mode:Exec_ssh_protocol.Observe endpoint in
    match read_only ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
        ~env:[||] ~cwd:None ~argv:["/bin/true"] with
    | Masc_exec.Sandbox_target.Ran {status=Unix.WEXITED 0; _} -> ()
    | _ -> fail "unverified build preparation blocked an attached diagnostic read" in
  let endpoint = match operation with
    | "attached" -> Turn.microvm_attached_endpoint ~config ~meta:(meta ()) ()
    | "prepare-identity" ->
      Result.bind (prepare_identity ())
        (fun _ -> Turn.microvm_remote_endpoint ~timeout_sec:10. runtime)
    | "authority-revision" ->
      let module A = Verification_authority_tools in
      let module AR = Task.Anti_rationalization in
      let module V = Verifier_review_original in
      let module O = Verifier_review_owner in
      let module W = Verifier_review_worker in
      initialize_review_fixture ();
      Result.bind (prepare_identity ()) (fun _ ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun first_endpoint ->
        let verification_id = "vrf-apple-identity" and task_id = "task-apple-identity" in
        let installation_id = "masc.verifier" and package_id = "masc.verifier.review" in
        let request_header : Workspace_verification_store.request_header =
          {id=verification_id; task_id; worker=keeper; created_at=1.} in
        let evidence_access = Workspace_verification_store.Evidence_available
            {request=request_header; items=[]} in
        let authority () = value (A.create_task_review ~config ~verification_id ~task_id
            ~producer:keeper ~evidence_access) in
        let projection () =
          match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta:(meta ()) () with
          | Ok (Some authority) -> Keeper_sandbox_remote_lane.read_authority_identity authority
          | Ok None -> fail "Apple authority was missing"
          | Error detail -> fail detail in
        let first_projection = projection () in
        let agent_socket =
          match Keeper_sandbox_remote.carrier first_endpoint with
          | Keeper_sandbox_remote.Guest_agent {host_socket; expected} ->
            `Assoc ["guest", `String (Keeper_sandbox_remote.name first_endpoint);
              "host_socket", `String host_socket;
              "uid", `Int expected.Keeper_guest_socket.uid; "gid", `Int expected.gid]
          | Keeper_sandbox_remote.Local_process _ -> fail "the Apple guest is reached without its agent"
        in
        let remote_root = Keeper_sandbox_remote.workspace_root first_endpoint in
        (* This is the exact pre-change projection. Credential and route
           revalidation are process-local and must not rewrite old originals. *)
        let legacy_identity = `Assoc ["workspace", `String base; "keeper", `String keeper;
          "profile", `String "microvm"; "workspace_root", `String remote_root;
          "agent_socket", agent_socket; "declaration", `Null] in
        check string "Apple authority preserves the legacy identity bytes"
          (Yojson.Safe.to_string legacy_identity) (Yojson.Safe.to_string first_projection);
        let old = authority () in
        let ownership_root = match A.task_review_root old with
          | AR.Producer_namespace {root} -> root
          | AR.Producer_tree _ | AR.Producer_root_absent _ | AR.Producer_evidence_only -> fail "unexpected review namespace" in
        let legacy_route = `Assoc ["kind", `String "keeper"; "name", `String keeper;
          "profile", `String "microvm"; "network", `String "none";
          "route", `Assoc ["kind", `String "microvm"; "agent_socket", agent_socket;
            "root", `String remote_root]] in
        let schema_json (schema : Types_core.tool_schema) =
          `Assoc ["name", `String schema.name; "description", `String schema.description;
            "input_schema", schema.input_schema] in
        let legacy_review = `Assoc ["purpose", `String "task_review_authority";
          "ownership_root", `String ownership_root;
          "route", legacy_route; "read_authority", legacy_identity;
          "schemas", `List (List.map schema_json (A.schemas (A.task_review_tools old)))] in
        let legacy_binding = value (Lane_addon_action.canonical legacy_review)
          |> Yojson.Safe.to_string |> Lane_addon_store.digest in
        check string "review authority binding matches the pre-change projection"
          legacy_binding (A.task_review_authority_binding old);
        let request : AR.review_request =
          {task_title="T"; task_description="D"; completion_notes="N"; agent_name=keeper;
           task_id; evidence_refs=[]; evidence_images=[]} in
        let question : AR.verdict_question =
          {completion_contract=None; required_evidence=[]; evidence_posture=AR.Note_only; few_shot_block=""} in
        let original = value (V.prepare ~generator_runtime:None ~verification_id ~attempt:0
            ~question ~lookup:(V.lookup_of_authority old) request) in
        let store = Lane_addon_store.create
            ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
        (match O.retain ~store ~verification_id ~attempt:0 ~installation_id ~package_id original with
         | Ok () -> () | Error _ -> fail "failed to retain review original");
        let reviewer_calls = ref 0 in
        let previous = Atomic.get AR.run_llm_reviewer_fn in
        let previous_slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
        Fun.protect ~finally:(fun () ->
          Atomic.set AR.run_llm_reviewer_fn previous;
          Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn previous_slots) (fun () ->
          Atomic.set AR.run_llm_reviewer_fn
            (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_
                 ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
                 ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
              incr reviewer_calls;
              Ok {AR.selected_runtime_id="fixture-reviewer"; evaluator_execution=None;
                verdict=Some (AR.Approve "legacy original admitted")});
          let run () = W.run_attempt ~store ~verification_id ~attempt:0 ~installation_id ~package_id
              ~prepare_notes:(fun _ -> "fixture review notes") ~base_path:base
              ~prepare_authority:(fun () -> Ok old) ~provider_rest:(fun _ -> AR.No_stated_rest) () in
          Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
            (fun () -> Error "fixture admission unavailable");
          (match run () with Ok (_, {AR.verdict=None; _}) -> ()
           | Ok _ | Error _ -> fail "legacy captured original could not enter admission wait");
          let retained = match O.load_retained ~store ~verification_id ~attempt:0 ~installation_id ~package_id with
            | Ok retained -> retained | Error _ -> fail "legacy original could not be loaded" in
          (match Lane_addon_request_progress.phase (O.progress retained) with
           | Admission_wait _ -> () | _ -> fail "legacy original did not retain admission wait");
          Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
            (fun () -> Ok ["fixture-reviewer", Types_core.Catalog_slot]);
          (match run () with Ok (_, {AR.verdict=Some (Approve "legacy original admitted"); _}) -> ()
           | Ok _ | Error _ -> fail "legacy original could not re-enter after admission wait");
          check int "legacy original reached its reviewer exactly once" 1 !reviewer_calls);
        let directory = value (Keeper_github_identity.ensure_config_dir ~config ~keeper_name:keeper) in
        write (Filename.concat directory "hosts.yml")
          "github.com:\n    user: fixture\n    oauth_token: second-fixture-token\n    git_protocol: https\n";
        Result.bind (prepare_identity ()) (fun _ ->
        Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun endpoint ->
          let second_projection = projection () in
          check string "credential refresh does not change the legacy projection"
            (Yojson.Safe.to_string first_projection) (Yojson.Safe.to_string second_projection);
          let second = authority () in
          check string "reconstructed authority retains the legacy binding"
            (A.task_review_authority_binding old) (A.task_review_authority_binding second);
          check string "reconstructed authority asks the same question"
            (A.task_review_question_binding old) (A.task_review_question_binding second);
          (* Equality here does not establish which revision the original
             carried; that durable binding gap is tracked separately. *)
          List.iter (fun bytes -> List.iter (fun secret ->
            check bool "durable identity contains no credential bytes" false
              (Astring.String.is_infix ~affix:secret bytes))
            ["first-fixture-token"; "second-fixture-token"])
            [Yojson.Safe.to_string first_projection; Yojson.Safe.to_string second_projection;
             Yojson.Safe.to_string (V.to_json original)];
          (match A.validate_task_review old with
           | Ok () -> () | Error detail -> fail detail);
          let request_count () = read (Filename.concat root "requests") |> String.split_on_char '\n'
            |> List.filter (fun line -> line <> "") |> List.length in
          let before_lookup = request_count () in
          let lookup = A.task_review_lookup old in
          (match lookup.AR.dispatch ~name:"tool_read_file" ~args:(`Assoc ["file_path", `String "fixture.txt"]) with
           | Tool_result.Failed _ as refusal ->
             check bool "old lookup reports its revised credentials" true
               (Astring.String.is_infix
                  ~affix:"captured Apple read authority credential snapshot or route changed"
                  (Tool_result.message refusal))
           | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "old lookup was not refused");
          check int "old lookup sends no guest frame" before_lookup (request_count ());
          (match O.load ~store ~verification_id ~attempt:0 with
           | Ok loaded -> check string "retained original is unchanged"
               (Yojson.Safe.to_string (V.to_json original)) (Yojson.Safe.to_string (V.to_json loaded))
           | Error _ -> fail "retained original could not be reloaded");
          Ok endpoint))))
    | ("review-stopped" | "review-inspect-unavailable") as unavailable ->
      let module A = Verification_authority_tools in
      let module AR = Task.Anti_rationalization in
      let module V = Verifier_review_original in
      let module O = Verifier_review_owner in
      let module W = Verifier_review_worker in
      initialize_review_fixture ();
      Result.bind (prepare_identity ()) (fun _ ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun endpoint ->
        let verification_id = "vrf-offline-guest" and task_id = "task-offline-guest" in
        let installation_id = "masc.verifier" and package_id = "masc.verifier.review" in
        let source = {|{"source":"fusion","run_id":"fixture-run","proof":"frozen-source-evidence"}|} in
        let item = Workspace_verification_store.Evidence_collaboration
            {reference="fusion:fixture-run"; content=source;
             sha256=Agent_core_sha256.(to_hex (digest_string source))} in
        let request_header : Workspace_verification_store.request_header =
          {id=verification_id; task_id; worker=keeper; created_at=1.} in
        let evidence_access = Workspace_verification_store.Evidence_available
            {request=request_header; items=[item]} in
        let authority () = value (A.create_task_review ~config ~verification_id ~task_id
            ~producer:keeper ~evidence_access) in
        let old = authority () in
        let request : AR.review_request =
          {task_title="T"; task_description="D"; completion_notes="frozen-review-note";
           agent_name=keeper; task_id; evidence_refs=["fusion:fixture-run"]; evidence_images=[]} in
        let question : AR.verdict_question =
          {completion_contract=None; required_evidence=[]; evidence_posture=AR.Note_only; few_shot_block=""} in
        let original = value (V.prepare ~generator_runtime:None ~verification_id ~attempt:0
            ~question ~lookup:(V.lookup_of_authority old) request) in
        let store = Lane_addon_store.create
            ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
        (match O.retain ~store ~verification_id ~attempt:0 ~installation_id ~package_id original with
         | Ok () -> () | Error _ -> fail "failed to retain review original");
        let guest_path = Filename.concat root "guest.json" in
        let guest = text (field "id" (json guest_path)) in
        if unavailable = "review-stopped" then
          save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) (json guest_path))
        else write (Filename.concat root "inspect-fails-after-run") "";
        let lines name = read (Filename.concat root name) |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "") in
        let calls_since before = lines "calls" |> List.drop before |> List.map Yojson.Safe.from_string in
        let call_count () = List.length (lines "calls") in
        let request_count () = List.length (lines "requests") in
        let before_capture = call_count () in
        let before_requests = request_count () in
        let prepared = authority () in
        check string "guest availability does not change a retained binding"
          (A.task_review_authority_binding old) (A.task_review_authority_binding prepared);
        check string "guest availability does not change the question"
          (A.task_review_question_binding old) (A.task_review_question_binding prepared);
        value (A.validate_task_review old);
        value (A.validate_task_review prepared);
        check int "capture and review admission do not inspect the guest" before_capture (call_count ());
        let check_guest_refusal label before =
          let calls = calls_since before in
          check bool (label ^ " inspected the named guest") true
            (List.mem (strings ["inspect"; guest]) calls);
          check bool (label ^ " sent no guest exec or agent request") false
            (List.exists (function `List (`String ("exec" | "agent") :: _) -> true | _ -> false) calls) in
        let calls = ref 0 in
        let previous = Atomic.get AR.run_llm_reviewer_fn in
        let previous_slots = Atomic.get Workspace_hooks.get_verifier_exact_lane_slots_fn in
        Fun.protect ~finally:(fun () ->
          Atomic.set AR.run_llm_reviewer_fn previous;
          Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn previous_slots) (fun () ->
          Atomic.set Workspace_hooks.get_verifier_exact_lane_slots_fn
            (fun () -> Ok ["fixture-reviewer", Types_core.Catalog_slot]);
          Atomic.set AR.run_llm_reviewer_fn
            (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt
                 ?system_prompt:_ ?goal_blocks:_ ~report_tool_schema:_ ~lookup ~on_tool_result:_
                 ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
              incr calls;
              check bool "reviewer receives the frozen note" true
                (Astring.String.is_infix ~affix:"frozen-review-note" prompt);
              let before_source = call_count () in
              (match lookup.AR.dispatch ~name:"masc_fusion_status"
                  ~args:(`Assoc ["run_id", `String "fixture-run"]) with
               | Tool_result.Completed _ as result ->
                 check bool "reviewer receives the submitted Fusion snapshot" true
                   (Astring.String.is_infix ~affix:"frozen-source-evidence" (Tool_result.message result))
               | Tool_result.Failed _ | Tool_result.Deferred _ -> fail "submitted non-guest source was unavailable");
              check int "non-guest lookup does not inspect the guest" before_source (call_count ());
              let before_read = call_count () in
              (match lookup.AR.dispatch ~name:"tool_read_file"
                  ~args:(`Assoc ["file_path", `String "fixture.txt"]) with
               | Tool_result.Failed _ -> ()
               | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "unavailable guest Read was accepted");
              check_guest_refusal "Read" before_read;
              let before_grep = call_count () in
              (match lookup.AR.dispatch ~name:"tool_search_files"
                  ~args:(`Assoc ["pattern", `String "fixture"]) with
               | Tool_result.Failed _ -> ()
               | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "unavailable guest Grep was accepted");
              check_guest_refusal "Grep" before_grep;
              Ok {AR.selected_runtime_id="fixture-reviewer"; evaluator_execution=None;
                verdict=Some (AR.Approve "submitted evidence inspected")});
          match W.run_attempt ~store ~verification_id ~attempt:0 ~installation_id ~package_id
              ~prepare_notes:(fun _ -> "fixture review notes") ~base_path:base
              ~prepare_authority:(fun () -> Ok prepared) ~provider_rest:(fun _ -> AR.No_stated_rest) () with
          | Ok (_, {AR.verdict=Some (Approve "submitted evidence inspected"); _}) -> ()
          | Ok _ | Error _ -> fail "reviewer did not complete with submitted evidence");
        check int "reviewer ran once" 1 !calls;
        let captured = match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta:(meta ()) () with
          | Ok (Some captured) -> captured | Ok None -> fail "Apple authority was missing"
          | Error detail -> fail detail in
        let before_layout = call_count () in
        (match Keeper_sandbox_remote_checkouts.discover_layout ~read_authority:captured
            ~timeout_sec:10. ~config ~meta:(meta ()) () with
         | Error (Keeper_playground_checkouts.Root_missing _) when unavailable = "review-stopped" -> ()
         | Error (Keeper_playground_checkouts.Root_unreadable _) when unavailable = "review-inspect-unavailable" -> ()
         | _ -> fail "unavailable guest layout was accepted");
        check_guest_refusal "layout" before_layout;
        check int "unavailable guest lookups send no framed request" before_requests (request_count ());
        let snapshot = Keeper_microvm_github_identity.host_path
            ~base_path:base ~keeper_name:keeper ~backend ~network_mode in
        let held_snapshot = held_snapshot_path snapshot "review-held-snapshot" in
        Unix.rename snapshot held_snapshot;
        Fun.protect ~finally:(fun () -> Unix.rename held_snapshot snapshot) (fun () ->
          let before_missing = call_count () in
          (match A.create_task_review ~config ~verification_id ~task_id ~producer:keeper ~evidence_access with
           | Error detail -> check bool "missing host snapshot refuses a fresh authority" true
               (Astring.String.is_infix ~affix:"host credential snapshot is missing" detail)
           | Ok _ -> fail "fresh authority accepted a missing host snapshot");
          (match A.validate_task_review prepared with
           | Error detail -> check bool "missing host snapshot refuses retained admission" true
               (Astring.String.is_infix ~affix:"host credential snapshot is missing" detail)
           | Ok () -> fail "retained admission accepted a missing host snapshot");
          check int "missing snapshot is rejected before a guest probe" before_missing (call_count ()));
        Ok endpoint))
    | "identity-helper-race" ->
      Result.bind (prepare_identity ()) (fun _ ->
        let directory = value (Keeper_github_identity.ensure_config_dir ~config ~keeper_name:keeper) in
        write (Filename.concat directory "hosts.yml")
          "github.com:\n    user: fixture\n    oauth_token: second-fixture-token\n    git_protocol: https\n";
        save_json (Filename.concat root "list-override")
          (`List [json (Filename.concat root "guest.json");
            `Assoc ["id", `String (Microvm.work_volume_trim_name ~keeper_name:keeper)]]);
        Result.bind (prepare_identity ())
          (fun _ -> Turn.microvm_remote_endpoint ~timeout_sec:10. runtime))
    | "scan-retry" ->
      let next_turn () =
        let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image")
            ~network_mode:effective_network () in
        Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
          Turn.microvm_remote_endpoint ~timeout_sec:10. next) in
      let first = Turn.microvm_remote_endpoint ~timeout_sec:10. runtime in
      let second = next_turn () in
      let third = next_turn () in
      save_json (Filename.concat root "handoff-results")
        (`List (List.map (fun result -> `Bool (Result.is_ok result)) [first; second; third]));
      third
    | ("resource-network-alias" | "resource-base-alias"
      | "resource-link-unknown-network-alias" | "resource-link-unknown-base-alias") as change ->
      let unknown_link = change = "resource-link-unknown-network-alias"
        || change = "resource-link-unknown-base-alias" in
      let first = Turn.microvm_remote_endpoint ~timeout_sec:10. runtime in
      (match first, unknown_link with
       | Error _, true | Ok _, false -> ()
       | Error detail, false -> fail detail
       | Ok _, true -> fail "unresolved symlink application supplied an execution endpoint");
        let later = Filename.concat (fixture_work_root root) "later" in
        Fs_compat.mkdir_p later;
        write (Filename.concat later "dune-project") "(lang dune 3.20)\n";
        if not unknown_link then (
          Fs_compat.mkdir_p (Filename.concat later "_build");
          write (Filename.concat later "_build/new-output") "output after the first handoff");
        List.iter (fun marker -> let path = Filename.concat root marker in
          if Sys.file_exists path then Unix.unlink path)
          ["build-effect-status-2-link"; "apply-before-build-failure"];
        Turn.cleanup runtime;
        (* The old guest is gone while its two named volumes remain. The
           next guest has a different name but the same work resource. *)
        Unix.unlink (Filename.concat root "guest.json");
        let next_config, next_network =
          if change = "resource-base-alias" || change = "resource-link-unknown-base-alias" then (
            let next_base = Filename.concat root "resource-next-workspace" in
            let shim = Config_dir_resolver.microvm_shim_dir ~base_path:next_base in
            Fs_compat.mkdir_p shim;
            let binary = Filename.concat shim Microvm.shim_binary_name in
            write binary shim_fixture; Unix.chmod binary 0o700;
            value (Keeper_microvm_shim_readiness.initialize ~fs ~base_path:next_base
              ~images:(shipped_images ()) |> Result.map_error Keeper_microvm_shim_readiness.error_message);
            Workspace.default_config next_base, network_mode)
          else config, Profile.Network_inherit in
        let old_name = Turn.For_testing_microvm.microvm_container_name
            ~config ~keeper_name:keeper ~network_mode:effective_network in
        let next_name = Turn.For_testing_microvm.microvm_container_name
            ~config:next_config ~keeper_name:keeper ~network_mode:next_network in
        check bool "the new guest uses a different state key" true (old_name <> next_name);
        let next_meta = {(meta ()) with network_mode=next_network} in
        let next = Turn.create ~config:next_config ~meta:next_meta ~image:(Ok "fixture:image")
            ~network_mode:next_network () in
        Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
          let result = Turn.microvm_remote_endpoint ~timeout_sec:10. next in
          if unknown_link then (
            check bool "unresolved symlink application still refuses the alias endpoint" true (Result.is_error result);
            diagnostic_read ~config:next_config ~meta:next_meta);
          result)
    | ("target-retry-same-owner" | "target-retry-next-turn") as operation ->
      check bool "the first target failure withholds execution" true
        (Result.is_error (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime));
      check bool "the work root remains ready while targets are incomplete" true
        (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
      let guest_path = Filename.concat root "guest.json" in
      let original_guest = read guest_path in
      Unix.unlink (Filename.concat root "build-mkdir-fails");
      let later = Filename.concat (fixture_work_root root) "later" in
      Fs_compat.mkdir_p (Filename.concat later "_build");
      write (Filename.concat later "dune-project") "(lang dune 3.20)\n";
      write (Filename.concat later "_build/new-output") "output between target preparation attempts";
      let retry =
        if operation = "target-retry-same-owner" then
          Turn.microvm_remote_endpoint ~timeout_sec:10. runtime
        else (
          Turn.cleanup runtime;
          let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image") ~network_mode () in
          Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
            Turn.microvm_remote_endpoint ~timeout_sec:10. next)) in
      Result.map (fun endpoint ->
        check string "target recovery retains the same running guest" original_guest (read guest_path);
        check bool "target recovery did not invalidate the ready work root" true
          (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
        endpoint) retry
    | "resource-return-scan-retry" ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        let guest_path = Filename.concat root "guest.json" in
        let running = json guest_path in
        save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) running);
        (match Turn.microvm_attached_endpoint ~timeout_sec:10. ~config ~meta:(meta ()) () with
         | Error _ -> () | Ok _ -> fail "the stopped guest supplied an endpoint");
        save_json guest_path running;
        (* Retain this runtime object's Running state, while modeling an
           empty disposable build disk behind its retained work-tree links. *)
        Fs_compat.remove_tree (fixture_build_root root);
        Fs_compat.mkdir_p (fixture_build_root root);
        write (Filename.concat root "scan-fail-first") "";
        check bool "the cached runtime refuses its failed scan" true
          (Result.is_error (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime));
        check bool "work-root readiness alone does not finish build preparation" true
          (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
        Turn.microvm_remote_endpoint ~timeout_sec:10. runtime)
    | ("resource-reboot" | "resource-reboot-target-failure"
      | "resource-reboot-scan-failure") as change ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        let later = Filename.concat (fixture_work_root root) "later" in
        Fs_compat.mkdir_p (Filename.concat later "_build");
        write (Filename.concat later "dune-project") "(lang dune 3.20)\n";
        write (Filename.concat later "_build/new-output") "output after the first handoff";
        write (Filename.concat (fixture_build_root root) "new/compiled") "disposable output";
        let guest_path = Filename.concat root "guest.json" in
        save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) (json guest_path));
        (match Turn.microvm_attached_endpoint ~timeout_sec:10. ~config ~meta:(meta ()) () with
         | Error _ -> ()
         | Ok _ -> fail "the stopped guest was accepted");
        check bool "the stopped observation invalidates root readiness" false
          (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
        Turn.cleanup runtime;
        (match change with
         | "resource-reboot-target-failure" -> write (Filename.concat root "build-mkdir-fails") ""
         | "resource-reboot-scan-failure" -> write (Filename.concat root "scan-fail-first") ""
         | "resource-reboot" -> ()
         | _ -> fail "unknown reboot preparation scenario");
        let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image") ~network_mode () in
        Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
          Turn.microvm_remote_endpoint ~timeout_sec:10. next))
    | "late-link-after-scan" ->
      check bool "the unconfirmed initial link application withholds execution" true
        (Result.is_error (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime));
        (* The first apply was unconfirmed and has not changed the tree.
           Retain its input, then make it visible only after the next scan. *)
        Unix.unlink (Filename.concat root "build-effect-status-2-link");
        write (Filename.concat root "release-pending-link-on-mkdir") "";
        let guest_path = Filename.concat root "guest.json" in
        save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) (json guest_path));
        (match Turn.microvm_attached_endpoint ~timeout_sec:10. ~config ~meta:(meta ()) () with
         | Error _ -> ()
         | Ok _ -> fail "the stopped guest was accepted");
        Turn.cleanup runtime;
        let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image") ~network_mode () in
        Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
          let result = Turn.microvm_remote_endpoint ~timeout_sec:10. next in
          check bool "a late applied link does not resolve its missing receipt" true (Result.is_error result);
          diagnostic_read ~config ~meta:(meta ());
          result)
    | "cleanup-terminal-return" ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        let pending = Filename.concat (fixture_work_root root) ".masc-build-removing" in
        (match Unix.lstat pending with
         | {Unix.st_kind=Unix.S_LNK; _} -> Unix.unlink pending
         | _ -> fail "fixture cleanup blocker changed type"
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ());
        List.iter (fun marker -> let path = Filename.concat root marker in
          if Sys.file_exists path then Unix.unlink path)
          ["cleanup-terminal-timeout"; "cleanup-terminal-refused"];
        let output = Filename.concat (fixture_work_root root) "new/_build/new-output" in
        write output "output after a terminal cleanup failure";
        Turn.forget_microvm_guest_booted ~config ~meta:(meta ()) ();
        Turn.cleanup runtime;
        let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image") ~network_mode () in
        Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
          Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. next) (fun _ ->
            Turn.microvm_remote_endpoint ~timeout_sec:10. next)))
    | "cleanup-unresolved-return" ->
      let refuse ~meta runtime =
        match Turn.microvm_remote_endpoint ~timeout_sec:10. runtime with
        | Error detail ->
          check bool "unknown cleanup does not complete root readiness" false
            (Turn.is_microvm_guest_booted ~config ~meta ());
          detail
        | Ok _ -> fail "an unresolved cleanup handed out a mutating endpoint" in
      ignore (refuse ~meta:(meta ()) runtime);
      let build = Filename.concat (fixture_work_root root) "new/_build" in
      Fs_compat.mkdir_p build;
      write (Filename.concat build "new-output") "external work after the unresolved result";
      Unix.unlink (Filename.concat root "cleanup-missing-receipt");
      ignore (refuse ~meta:(meta ()) runtime);
      Turn.forget_microvm_guest_booted ~config ~meta:(meta ()) ();
      Turn.cleanup runtime;
      let next_meta = {(meta ()) with network_mode=Profile.Network_inherit} in
      let next = Turn.create ~config ~meta:next_meta ~image:(Ok "fixture:image")
          ~network_mode:Profile.Network_inherit () in
      let detail = Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () -> refuse ~meta:next_meta next) in
      write (Filename.concat root "unresolved-handoffs") "3";
      Error detail
    | ("maintenance-unknown-missing" | "maintenance-unknown-transport"
      | "maintenance-terminal-success" | "maintenance-terminal-nonzero"
      | "maintenance-terminal-timeout" | "maintenance-terminal-refused"
      | "maintenance-predispatch-unavailable" | "maintenance-intent-audit-unavailable") as operation ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        let target = Filename.concat (fixture_build_root root) "new" in
        write (Filename.concat target "maintenance-old-output") "output before maintenance";
        let maintenance () = Turn.cleanup_attached_builds ~config ~meta:(meta ()) ~retention_sec:0. () in
        let first =
          if operation = "maintenance-predispatch-unavailable" then (
            let snapshot = Keeper_microvm_github_identity.host_path
                ~base_path:base ~keeper_name:keeper ~backend ~network_mode in
            let held = held_snapshot_path snapshot "maintenance-held-snapshot" in
            Unix.rename snapshot held;
            Fun.protect ~finally:(fun () -> Unix.rename held snapshot) maintenance)
          else if operation = "maintenance-intent-audit-unavailable" then (
            let audit = Filename.concat (Workspace.masc_dir config) Audit_log.store_dirname in
            let held = Filename.concat (Workspace.masc_dir config) "maintenance-held-audit" in
            let existed = Sys.file_exists audit in
            if existed then Unix.rename audit held;
            write audit "fixture audit path conflict";
            Fun.protect ~finally:(fun () ->
              Unix.unlink audit;
              if existed then Unix.rename held audit) (fun () ->
              let result = maintenance () in
              check bool "intent audit failure sent no maintenance frame" false
                (Sys.file_exists (Filename.concat root "maintenance-requests"));
              (match result with
               | Error detail ->
                 check bool "the audit write failed before dispatch" true
                   (Astring.String.is_infix ~affix:"intent audit failed before dispatch" detail)
               | Ok _ -> fail "maintenance proceeded without its intent audit");
              write (Filename.concat root "maintenance-audit-no-send") "verified";
              result))
          else maintenance () in
        (match first with
         | Ok (Some report) ->
           if operation <> "maintenance-terminal-success" then
             fail "the failing maintenance fixture unexpectedly succeeded";
           check int "successful maintenance returned its actual report" 1 report.cleaned
         | Ok None -> fail "maintenance did not observe the recorded running guest"
         | Error _ ->
           if operation = "maintenance-terminal-success" then
             fail "successful maintenance was refused");
        let newer = Filename.concat target "new-output" in
        write newer "new output after maintenance returned";
        List.iter (fun marker -> let path = Filename.concat root marker in
          if Sys.file_exists path then Unix.unlink path)
          ["maintenance-missing-receipt"; "maintenance-transport-failure";
           "maintenance-terminal-nonzero"; "maintenance-terminal-timeout"; "maintenance-terminal-refused"];
        Turn.forget_microvm_guest_booted ~config ~meta:(meta ()) ();
        Turn.cleanup runtime;
        let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image") ~network_mode () in
        Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
          let handoff = Turn.microvm_remote_endpoint ~timeout_sec:10. next in
          let unknown = operation = "maintenance-unknown-missing"
            || operation = "maintenance-unknown-transport" in
          if unknown then (
            let detail = match handoff with
              | Error detail -> detail
              | Ok _ -> fail "unknown maintenance allowed a later mutating handoff" in
            let require_unresolved label = function
              | Error reason -> check bool (label ^ " names the unresolved maintenance") true
                  (Astring.String.is_infix ~affix:"microvm_build_maintenance_effect_unverified" reason)
              | Ok _ -> fail (label ^ " admitted unresolved maintenance") in
            let guest_name = Turn.For_testing_microvm.microvm_container_name
                ~config ~keeper_name:keeper ~network_mode in
            require_unresolved "unrestricted running endpoint"
              (Turn.microvm_remote_endpoint_of_running next ~container_name:guest_name);
            List.iter (fun (alias_config, alias_network) ->
              let alias_meta = {(meta ()) with network_mode=alias_network} in
              let alias = Turn.create ~config:alias_config ~meta:alias_meta ~image:(Ok "fixture:image")
                  ~network_mode:alias_network () in
              Fun.protect ~finally:(fun () -> Turn.cleanup alias) (fun () ->
                require_unresolved "alternate resource alias"
                  (Turn.microvm_remote_endpoint ~timeout_sec:10. alias)))
              [config, Profile.Network_inherit;
               Workspace.default_config (Filename.concat root "maintenance-alias-workspace"), network_mode];
            let diagnostic = value (Turn.microvm_attached_endpoint ~timeout_sec:10. ~config ~meta:(meta ()) ()) in
            let read_only = Keeper_sandbox_remote.runner ~timeout_sec:10. ~mode:Exec_ssh_protocol.Observe diagnostic in
            (match read_only ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
                ~env:[||] ~cwd:None ~argv:["/bin/true"] with
             | Masc_exec.Sandbox_target.Ran {status=Unix.WEXITED 0; _} -> ()
             | _ -> fail "unresolved maintenance blocked the attached diagnostic read");
            (match maintenance () with
             | Error _ -> ()
             | Ok _ -> fail "unknown maintenance allowed another maintenance dispatch");
            check string "refused work leaves newer build output intact"
              "new output after maintenance returned" (read newer);
            write (Filename.concat root "maintenance-refusals-verified") "owner and maintenance";
            Error detail)
          else Result.bind handoff (fun endpoint ->
            check string "handoff does not replay terminal maintenance"
              "new output after maintenance returned" (read newer);
            write (Filename.concat root "maintenance-before-repeat") (read newer);
            (match maintenance () with
             | Ok (Some report) -> check int "explicit new maintenance is admitted" 1 report.cleaned
             | Ok None -> fail "new maintenance lost the running guest"
             | Error detail -> fail ("terminal maintenance left a permanent block: " ^ detail));
            Ok endpoint)))
    | ("effect-stopped-return" | "effect-absent-return" | "effect-replacement"
      | "effect-unknown-return" | "effect-missing-snapshot-return") as change ->
      let first = Turn.microvm_remote_endpoint ~timeout_sec:10. runtime in
      save_json (Filename.concat root "initial-handoff") (`Bool (Result.is_ok first));
        let guest_path = Filename.concat root "guest.json" in
        let saved = json guest_path in
        let snapshot = Keeper_microvm_github_identity.host_path ~base_path:root
            ~keeper_name:keeper ~backend ~network_mode in
        let held = held_snapshot_path snapshot "effect-held-snapshot" in
        (match change with
         | "effect-stopped-return" ->
           save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) saved)
         | "effect-absent-return" | "effect-replacement" -> Unix.unlink guest_path
         | "effect-unknown-return" ->
           write (Filename.concat root "inspect-fails-after-run") "";
           write (Filename.concat root "list-override") "[{}]"
         | "effect-missing-snapshot-return" -> Unix.rename snapshot held
         | _ -> fail "unknown effect retention observation");
        (match Turn.microvm_attached_endpoint ~timeout_sec:10. ~config ~meta:(meta ()) () with
         | Error _ -> ()
         | Ok _ -> fail "unavailable observation accepted the guest");
        let still_ready = change = "effect-unknown-return" || change = "effect-missing-snapshot-return" in
        check bool "only authoritative absence or stop invalidates readiness" still_ready
          (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
        (match change with
         | "effect-unknown-return" ->
           Unix.unlink (Filename.concat root "inspect-fails-after-run");
           Unix.unlink (Filename.concat root "list-override")
         | "effect-missing-snapshot-return" -> Unix.rename held snapshot
         | "effect-stopped-return" | "effect-absent-return" | "effect-replacement" -> ()
         | _ -> fail "unknown effect retention recovery");
        let returning = if change = "effect-replacement" then
            replace "fixture_incarnation" (`String "another-instance-with-the-same-labels") saved
          else saved in
        save_json guest_path returning;
        List.iter (fun marker -> let path = Filename.concat root marker in
          if Sys.file_exists path then Unix.unlink path)
          ["cleanup-missing-receipt"; "build-effect-status-2-mkdir"; "build-effect-status-2-link"];
        Turn.cleanup runtime;
        let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok "fixture:image")
            ~network_mode:effective_network () in
        Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
          Turn.microvm_remote_endpoint ~timeout_sec:10. next)
    | "replace-failed-after-uncertain-build" ->
      check bool "the uncertain preparation refuses its initial handoff" true
        (Result.is_error (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime));
        (* End the first turn without stopping its persistent guest. The build
           effect was sent but its outcome was not confirmed. *)
        Turn.cleanup runtime;
        let guest_path = Filename.concat root "guest.json" in
        let original = read guest_path in
        let run_turn image =
          let next = Turn.create ~config ~meta:(meta ()) ~image:(Ok image)
              ~network_mode:effective_network () in
          Fun.protect ~finally:(fun () -> Turn.cleanup next) (fun () ->
            Turn.microvm_remote_endpoint ~timeout_sec:10. next) in
        let marker = Filename.concat root "replacement-keep-guest" in
        write marker "";
        let replacement = Fun.protect ~finally:(fun () -> Sys.remove marker) (fun () ->
          run_turn "fixture:replacement") in
        (match replacement with
         | Error detail ->
           check bool "replacement reached the failed guest removal" true
             (Astring.String.is_infix ~affix:"microvm_teardown_failed" detail)
         | Ok _ -> fail "replacement unexpectedly removed the guest");
        check string "failed replacement kept the original guest" original (read guest_path);
        run_turn "fixture:image"
    | "identity-foreign" ->
      Result.bind (prepare_identity ()) (fun _ ->
        let directory = value (Keeper_github_identity.ensure_config_dir ~config ~keeper_name:keeper) in
        write (Filename.concat directory "hosts.yml")
          "github.com:\n    user: fixture\n    oauth_token: second-fixture-token\n    git_protocol: https\n";
        let guest_path = Filename.concat root "guest.json" in
        save_json guest_path (foreign_guest (json guest_path) ~state:"running");
        write (Filename.concat root "foreign-expected") (read guest_path);
        let call_count = read (Filename.concat root "calls") |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "") |> List.length in
        write (Filename.concat root "foreign-refresh-start-index") (string_of_int call_count);
        Result.bind (prepare_identity ())
          (fun _ -> Turn.microvm_remote_endpoint ~timeout_sec:10. runtime))
    | "running-foreign" ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        check bool "the first endpoint prepared this guest" true
          (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
        let guest_path = Filename.concat root "guest.json" in
        save_json guest_path (foreign_guest (json guest_path) ~state:"running");
        write (Filename.concat root "foreign-expected") (read guest_path);
        let call_count = read (Filename.concat root "calls") |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "") |> List.length in
        write (Filename.concat root "foreign-running-start-index") (string_of_int call_count);
        Turn.microvm_remote_endpoint ~timeout_sec:10. runtime)
    | "authority-collision" ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun endpoint_a ->
        let other = match other_base with Some base -> base | None -> fail "missing second workspace" in
        let config_b = Workspace.default_config other in
        let apple_meta = meta () in
        let name config = Turn.For_testing_microvm.microvm_container_name
            ~config ~keeper_name:keeper ~network_mode in
        let guest = name config in
        check string "actual shortened guest names collide" guest (name config_b);
        check bool "full workspace hashes differ" true
          (Keeper_sandbox_runtime_setup.base_path_hash base <> Keeper_sandbox_runtime_setup.base_path_hash other);
        let authority config = match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta:apple_meta () with
          | Ok (Some authority) -> authority
          | Ok None -> fail "Apple read authority was missing"
          | Error detail -> fail detail in
        let authority_a = authority config in
        let read_guest authority config meta = Keeper_sandbox_read_backend.run_command_with_status
            ~read_authority:authority ~config ~meta ~command_argv:["/bin/true"]
            ~max_bytes:1024 ~timeout_sec:10. () in
        let layout authority config = Keeper_sandbox_remote_checkouts.discover_layout
            ~read_authority:authority ~timeout_sec:10. ~config ~meta:apple_meta () in
        ignore (value (read_guest authority_a config apple_meta));
        (match layout authority_a config with
         | Ok _ -> ()
         | Error error -> fail (Keeper_playground_checkouts.scan_error_to_string error));
        let call_count () = read (Filename.concat root "calls") |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "") |> List.length in
        let requests () = read (Filename.concat root "requests") |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "") |> List.length in
        let before_drift = call_count () in
        List.iter (fun changed ->
          match read_guest authority_a config changed with
          | Error detail -> check bool "metadata drift is refused" true
              (Astring.String.is_infix ~affix:"captured read authority microVM backend or network changed" detail)
          | Ok _ -> fail "changed backend or network reused captured authority")
          [{apple_meta with microvm_backend=Some Backend.Nerdctl_kata};
           {apple_meta with network_mode=Profile.Network_inherit}];
        check int "metadata drift sends no provider command" before_drift (call_count ());
        let snapshot = Keeper_microvm_github_identity.host_path ~base_path:base ~keeper_name:keeper ~backend ~network_mode in
        let snapshot_files = Sys.readdir snapshot |> Array.to_list
          |> List.map (fun leaf -> leaf, read (Filename.concat snapshot leaf)) in
        let hosts = Filename.concat snapshot "hosts.yml" in
        let original_hosts = read hosts in
        let replace_hosts bytes =
          Unix.chmod snapshot 0o700; Unix.chmod hosts 0o600;
          write hosts bytes; Unix.chmod hosts 0o400; Unix.chmod snapshot 0o500 in
        replace_hosts "github.com:\n    user: fixture\n    oauth_token: second-fixture-token\n    git_protocol: https\n";
        let before_revision = requests () in
        (match read_guest authority_a config apple_meta with
         | Error detail -> check bool "changed identity revision is refused" true
             (Astring.String.is_infix ~affix:"captured Apple read authority credential snapshot or route changed" detail)
         | Ok _ -> fail "changed snapshot reused captured authority");
        check int "changed snapshot sends no frame" before_revision (requests ());
        replace_hosts original_hosts;
        ignore (value (read_guest authority_a config apple_meta));
        value (Turn.teardown_keeper_sandbox_by_name ~timeout_sec:10. ~config ~keeper_name:keeper
            ~backend:Keeper_sandbox.Micro_vm ~microvm_backend:backend ());
        check bool "normal A teardown removed its snapshot" false (Sys.file_exists snapshot);
        let runtime_b = Turn.create ~config:config_b ~meta:apple_meta ~image:(Ok "fixture:image") ~network_mode () in
        let result_b = Turn.microvm_remote_endpoint ~timeout_sec:10. runtime_b in
        Result.bind result_b (fun _ ->
          let before_old = requests () in
          (match read_guest authority_a config apple_meta with
           | Error _ -> () | Ok _ -> fail "A authority read B after normal teardown");
          check int "A with removed snapshot sends no B frame" before_old (requests ());
          Unix.mkdir snapshot 0o700;
          List.iter (fun (leaf, bytes) -> let path = Filename.concat snapshot leaf in
            write path bytes; Unix.chmod path 0o400) snapshot_files;
          Unix.chmod snapshot 0o500;
          let before_owner_check = call_count () in
          (match read_guest authority_a config apple_meta with
           | Error detail -> check bool "A rejects the observed B owner" true
               (Astring.String.is_infix ~affix:"microvm_guest_ownership_unverified" detail)
           | Ok _ -> fail "A authority read B with a retained A snapshot");
          let owner_calls = read (Filename.concat root "calls") |> String.split_on_char '\n'
            |> List.filter (fun line -> line <> "") |> List.drop before_owner_check |> List.map Yojson.Safe.from_string in
          check bool "retained A authority inspected the actual B slot" true
            (List.mem (strings ["inspect"; guest]) owner_calls);
          (match layout authority_a config with
           | Error (Keeper_playground_checkouts.Root_unreadable _) -> ()
           | _ -> fail "A checkout authority accessed or misclassified B");
          let guest_path = Filename.concat root "guest.json" in
          let saved_b = read guest_path in
          save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) (json guest_path));
          (* Inspect mode normally requires a prior process-local handoff.
             Model a stale marker so that both checkout modes reach the
             endpoint and the subsequent absence observation. *)
          Turn.For_testing_microvm.mark_microvm_work_root_ready
            ~base_path:base ~backend ~container_name:guest;
          let check_observations label before =
            let after = read (Filename.concat root "calls") |> String.split_on_char '\n'
              |> List.filter (fun line -> line <> "") |> List.drop before |> List.map Yojson.Safe.from_string in
            check bool (label ^ " performs both endpoint and absence inspection") true
              (List.length (List.filter ((=) (strings ["inspect"; guest])) after) >= 2);
            check bool (label ^ " sends no guest exec or agent request") false
              (List.exists (function `List (`String ("exec" | "agent") :: _) -> true | _ -> false) after) in
          let before_read = call_count () in
          (match Keeper_sandbox_read_backend.run_command_with_status ~config ~meta:apple_meta
              ~command_argv:["/bin/true"] ~max_bytes:1024 ~timeout_sec:10. () with
           | Error detail -> check bool "plain read preserves stopped foreign ownership refusal" true
               (Astring.String.is_infix ~affix:"microvm_guest_ownership_unverified" detail)
           | Ok _ -> fail "plain read accepted a stopped foreign guest");
          check_observations "foreign stopped read" before_read;
          let before_layout = call_count () in
          (match Keeper_sandbox_remote_checkouts.discover_layout ~timeout_sec:10. ~config ~meta:apple_meta () with
           | Error (Keeper_playground_checkouts.Root_unreadable {detail; _}) ->
             check bool "checkout preserves stopped foreign ownership refusal" true
               (Astring.String.is_infix ~affix:"microvm_guest_ownership_unverified" detail)
           | _ -> fail "checkout accepted or hid a stopped foreign guest");
          check_observations "foreign stopped checkout layout" before_layout;
          let before_inspect = call_count () in
          (match Keeper_sandbox_remote_checkouts.discover_and_inspect ~timeout_sec:10.
              ~config ~meta:apple_meta ~catalog:(Ok []) () with
           | Error (Keeper_playground_checkouts.Root_unreadable {detail; _}) ->
             check bool "checkout inspection preserves stopped foreign ownership refusal" true
               (Astring.String.is_infix ~affix:"microvm_guest_ownership_unverified" detail)
           | _ -> fail "checkout inspection accepted or hid a stopped foreign guest");
          check_observations "foreign stopped checkout inspection" before_inspect;
          check bool "foreign observation does not clear A's stale marker" true
            (Turn.is_microvm_guest_booted ~config ~meta:apple_meta ());
          check bool "foreign observation does not clear B's readiness" true
            (Turn.is_microvm_guest_booted ~config:config_b ~meta:apple_meta ());
          write guest_path saved_b;
          check int "retained A snapshot still sends no B frame" before_old (requests ());
          let authority_b = authority config_b in
          ignore (value (read_guest authority_b config_b apple_meta));
          (match layout authority_b config_b with
           | Ok _ -> ()
           | Error error -> fail (Keeper_playground_checkouts.scan_error_to_string error));
          check int "B authority reads and lists the B guest" (before_old + 2) (requests ());
          Turn.cleanup runtime_b;
          Ok endpoint_a))
    | "checkout-race" ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        let guest_path = Filename.concat root "guest.json" in
        let saved_guest = read guest_path in
        let snapshot = Keeper_microvm_github_identity.host_path ~base_path:root ~keeper_name:keeper ~backend ~network_mode in
        let held_snapshot = held_snapshot_path snapshot "race-held-snapshot" in
        save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) (json guest_path));
        Unix.rename snapshot held_snapshot;
        write (Filename.concat root "hold-inspect") "";
        Eio.Switch.run (fun sw ->
          let await promise = Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15.
              (fun () -> Eio.Promise.await promise) in
          let probe_done, resolve_probe = Eio.Promise.create () in
          Eio.Fiber.fork ~sw (fun () ->
            let outcome = Keeper_sandbox_remote_checkouts.discover_and_inspect ~timeout_sec:10.
                ~config ~meta:(meta ()) ~catalog:(Ok []) () in
            Eio.Promise.resolve resolve_probe outcome);
          let rec await_held remaining =
            if Sys.file_exists (Filename.concat root "inspect-held") then ()
            else if remaining = 0 then fail "checkout did not reach the held inspect"
            else (Eio.Time.sleep (Eio.Stdenv.clock env) 0.01; await_held (remaining - 1)) in
          await_held 500;
          (* The fake provider captured a stopped guest. Make the replacement
             available before a same-process handoff can acquire the owner. *)
          write guest_path saved_guest;
          Unix.rename held_snapshot snapshot;
          let started, signal_started = Eio.Promise.create () in
          let turn_done, resolve_turn = Eio.Promise.create () in
          Eio.Fiber.fork ~sw (fun () ->
            Eio.Promise.resolve signal_started ();
            Eio.Promise.resolve resolve_turn (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime));
          await started;
          write (Filename.concat root "release-inspect") "";
          (match await probe_done with
           | Error (Keeper_playground_checkouts.Root_missing _) -> ()
           | _ -> fail "the stopped observation was not reported");
          match await turn_done with
          | Ok endpoint ->
            check bool "successful turn has fresh readiness" true
              (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
            Ok endpoint
          | Error detail ->
            (* The turn can see the old prepared state before waiting for
               the lifecycle owner, then fail the final admission after the
               stopped observation invalidates it. *)
            let unprepared = Astring.String.is_infix
                ~affix:"microvm_build_preparation_unverified:" detail in
            let changed_during_preparation = Astring.String.is_infix
                ~affix:"microvm guest readiness changed" detail in
            check bool ("racing turn fails closed: " ^ detail) true
              (unprepared || changed_during_preparation);
            if unprepared then
              check bool "invalidated guest is not ready at the refused handoff" false
                (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
            Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun endpoint ->
              check bool "successful retry has fresh readiness" true
                (Turn.is_microvm_guest_booted ~config ~meta:(meta ()) ());
              Ok endpoint)))
    | "checkout-absent" | "checkout-stopped" | "checkout-unknown" | "read-stopped"
    | "captured-read-stopped" | "captured-read-absent" | "captured-read-unknown"
    | "endpoint-stopped" | "endpoint-absent" ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        let apple_meta = meta () in
        let kata_meta = {apple_meta with microvm_backend=Some Backend.Nerdctl_kata} in
        let guest = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name:keeper ~network_mode in
        let guest_path = Filename.concat root "guest.json" in
        let saved_guest = read guest_path in
        let snapshot = Keeper_microvm_github_identity.host_path ~base_path:root ~keeper_name:keeper ~backend ~network_mode in
        let held_snapshot = held_snapshot_path snapshot "checkout-held-snapshot" in
        let other_base = Filename.concat root "checkout-other-workspace" in
        let other_shim = Config_dir_resolver.microvm_shim_dir ~base_path:other_base in
        Fs_compat.mkdir_p other_shim;
        let other_binary = Filename.concat other_shim Microvm.shim_binary_name in
        write other_binary shim_fixture; Unix.chmod other_binary 0o700;
        value (Keeper_microvm_shim_readiness.initialize ~fs ~base_path:other_base ~images:(shipped_images ())
          |> Result.map_error Keeper_microvm_shim_readiness.error_message);
        let verify ~base_path ~backend = Keeper_microvm_shim_readiness.verify ~fs ~base_path ~backend ~guest_name:guest in
        value (verify ~base_path:other_base ~backend |> Result.map_error Keeper_microvm_shim_readiness.error_message);
        value (verify ~base_path:root ~backend:Backend.Nerdctl_kata
          |> Result.map_error Keeper_microvm_shim_readiness.error_message);
        Turn.For_testing_microvm.mark_microvm_work_root_ready ~base_path:other_base ~backend ~container_name:guest;
        Turn.For_testing_microvm.mark_microvm_guest_booted ~config ~meta:kata_meta ();
        let size : Keeper_microvm_guest_size.t =
          {memory=value (Keeper_microvm_guest_size.memory_of_string "512m");
           cpus=value (Keeper_microvm_guest_size.cpus_of_int 1)} in
        let kata_boot : Turn.microvm_boot =
          { policy_port = None
          ; image = "kata-fixture"
          ; shim_config_host_dir = Microvm.shim_config_host_dir ~base_path:root ~image:"base"
          ; guest_size = size
          } in
        Turn.For_testing_microvm.record_process_boot ~container_name:guest kata_boot;
        let kata_identity_cleaned = ref false in
        check bool "Kata identity fixture is registered" true
          (Turn.For_testing_microvm.register_process_identity ~container_name:guest
             ~cleanup:(fun () -> kata_identity_cleaned := true));
        let captured_authority =
          if List.mem operation ["captured-read-stopped"; "captured-read-absent"; "captured-read-unknown"] then
            (match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta:apple_meta () with
             | Ok (Some authority) -> Some authority
             | Ok None -> fail "Apple read authority was missing"
             | Error detail -> fail detail)
          else None in
        let stopped = List.mem operation
            ["checkout-stopped"; "read-stopped"; "captured-read-stopped"; "endpoint-stopped"] in
        let absent = List.mem operation ["captured-read-absent"; "endpoint-absent"] in
        if stopped then
          save_json guest_path (replace "status" (`Assoc ["state", `String "stopped"]) (json guest_path))
        else if absent then Unix.unlink guest_path
        else if operation = "captured-read-unknown" then (
          write (Filename.concat root "inspect-fails-after-run") "";
          write (Filename.concat root "list-override") "[{}]")
        else (
          Unix.rename snapshot held_snapshot;
          if operation = "checkout-absent" then Unix.unlink guest_path
          else (
            write (Filename.concat root "inspect-fails-after-run") "";
            write (Filename.concat root "list-override") "[{}]"));
        let before = read (Filename.concat root "calls") |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "") |> List.length in
        if List.mem operation ["captured-read-stopped"; "captured-read-absent"; "captured-read-unknown"] then (
          let authority = match captured_authority with
            | Some authority -> authority
            | None -> fail "expected captured Apple read authority" in
          match Keeper_sandbox_read_backend.run_command_with_status ~read_authority:authority
              ~config ~meta:apple_meta ~command_argv:["/bin/true"] ~max_bytes:1024 ~timeout_sec:10. () with
          | Error detail ->
            if stopped || absent then check bool "captured read observes the unavailable guest" true
                (Astring.String.is_infix ~affix:"microvm guest is not running" detail)
          | Ok _ -> fail "captured read accepted an unavailable guest")
        else if operation = "endpoint-stopped" || operation = "endpoint-absent" then (
          match Turn.microvm_remote_endpoint ~timeout_sec:10. runtime with
          | Error detail -> check bool "cached turn endpoint observes the unavailable guest" true
              (Astring.String.is_infix ~affix:"microvm guest is not running" detail)
          | Ok _ -> fail "cached turn endpoint accepted an unavailable guest")
        else if operation = "read-stopped" then (
          match Keeper_sandbox_read_backend.run_command_with_status ~config ~meta:apple_meta
              ~command_argv:["/bin/true"] ~max_bytes:1024 ~timeout_sec:10. () with
          | Error detail -> check bool "read backend names stopped guest" true
              (Astring.String.is_infix ~affix:"microvm_guest_not_running" detail)
          | Ok _ -> fail "read backend accepted a stopped guest")
        else (
          let outcome = Keeper_sandbox_remote_checkouts.discover_and_inspect ~timeout_sec:10.
              ~config ~meta:apple_meta ~catalog:(Ok []) () in
          match operation, outcome with
          | ("checkout-absent" | "checkout-stopped"), Error (Keeper_playground_checkouts.Root_missing _) -> ()
          | "checkout-unknown", Error (Keeper_playground_checkouts.Root_unreadable _) -> ()
          | _ -> fail "checkout did not preserve the observed absence boundary");
        let unknown = operation = "checkout-unknown" || operation = "captured-read-unknown" in
        let expected_ready = unknown in
        check bool "Apple readiness follows confirmed observation" expected_ready
          (Turn.is_microvm_guest_booted ~config ~meta:apple_meta ());
        check bool "colliding workspace follows confirmed observation" expected_ready
          (Turn.For_testing_microvm.microvm_work_root_ready ~base_path:other_base ~backend ~container_name:guest);
        check bool "Kata readiness survives" true (Turn.is_microvm_guest_booted ~config ~meta:kata_meta ());
        check bool "Kata process boot survives" true
          (Turn.For_testing_microvm.process_boot ~container_name:guest = Some kata_boot);
        check bool "Kata identity registration survives" true
          (Turn.For_testing_microvm.microvm_identity_snapshot_registered ~container_name:guest);
        check bool "Kata identity cleanup was not called" false !kata_identity_cleaned;
        let binary = Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path:root) Microvm.shim_binary_name in
        Unix.chmod binary 0o600; Unix.chmod other_binary 0o600;
        check bool "Apple shim follows confirmed observation" expected_ready (Result.is_ok (verify ~base_path:root ~backend));
        check bool "colliding shim follows confirmed observation" expected_ready (Result.is_ok (verify ~base_path:other_base ~backend));
        check bool "Kata shim survives" true (Result.is_ok (verify ~base_path:root ~backend:Backend.Nerdctl_kata));
        Unix.chmod binary 0o700; Unix.chmod other_binary 0o700;
        let after = read (Filename.concat root "calls") |> String.split_on_char '\n'
          |> List.filter (fun line -> line <> "") |> List.drop before |> List.map Yojson.Safe.from_string in
        check bool "observation has no guest or volume effect" true
          (List.for_all (function `List (`String ("run" | "stop" | "delete" | "exec" | "agent" | "volume") :: _) -> false
            | _ -> true) after);
        if operation = "checkout-absent" || operation = "checkout-unknown" then
          Unix.rename held_snapshot snapshot;
        (* The cached turn must be able to recover when its guest remains
           stopped or absent. Other cases model the same guest returning first. *)
        if operation <> "endpoint-stopped" && operation <> "endpoint-absent" then
          write guest_path saved_guest;
        if unknown then (
          Unix.unlink (Filename.concat root "inspect-fails-after-run");
          Unix.unlink (Filename.concat root "list-override"));
        Turn.microvm_remote_endpoint ~timeout_sec:10. runtime)
    | "absent-reacquire" ->
      Result.bind (Turn.microvm_remote_endpoint ~timeout_sec:10. runtime) (fun _ ->
        let apple_meta = meta () in
        let kata_meta = {apple_meta with microvm_backend=Some Backend.Nerdctl_kata} in
        let guest = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name:keeper ~network_mode in
        let size : Keeper_microvm_guest_size.t =
          { memory=value (Keeper_microvm_guest_size.memory_of_string "512m");
            cpus=value (Keeper_microvm_guest_size.cpus_of_int 1) } in
        let kata_boot : Turn.microvm_boot =
          { policy_port = None
          ; image = "kata-fixture"
          ; shim_config_host_dir = Microvm.shim_config_host_dir ~base_path:root ~image:"base"
          ; guest_size = size
          } in
        Turn.For_testing_microvm.record_process_boot ~container_name:guest kata_boot;
        let kata_identity_cleaned = ref false in
        check bool "same-name Kata identity fixture is registered" true
          (Turn.For_testing_microvm.register_process_identity ~container_name:guest
             ~cleanup:(fun () -> kata_identity_cleaned := true));
        Turn.For_testing_microvm.mark_microvm_guest_booted ~config ~meta:kata_meta ();
        let other_base = Filename.concat root "other-workspace" in
        let ready base_path backend container_name =
          Turn.For_testing_microvm.microvm_work_root_ready ~base_path ~backend ~container_name in
        let mark base_path backend container_name =
          Turn.For_testing_microvm.mark_microvm_work_root_ready ~base_path ~backend ~container_name in
        let other_guest = guest ^ "-other" in
        mark other_base backend guest;
        mark other_base backend other_guest;
        check bool "colliding Apple workspace has stale readiness" true (ready other_base backend guest);
        let other_shim = Config_dir_resolver.microvm_shim_dir ~base_path:other_base in
        Fs_compat.mkdir_p other_shim;
        let other_binary = Filename.concat other_shim Microvm.shim_binary_name in
        write other_binary shim_fixture; Unix.chmod other_binary 0o700;
        let verify_name ~base_path ~backend ~guest_name =
          Keeper_microvm_shim_readiness.verify ~fs ~base_path ~backend ~guest_name in
        let verify ~base_path ~backend = verify_name ~base_path ~backend ~guest_name:guest in
        value (Keeper_microvm_shim_readiness.initialize ~fs ~base_path:other_base ~images:(shipped_images ())
          |> Result.map_error Keeper_microvm_shim_readiness.error_message);
        value (verify ~base_path:other_base ~backend |> Result.map_error Keeper_microvm_shim_readiness.error_message);
        value (verify_name ~base_path:other_base ~backend ~guest_name:other_guest
          |> Result.map_error Keeper_microvm_shim_readiness.error_message);
        value (verify ~base_path:root ~backend:Backend.Nerdctl_kata
          |> Result.map_error Keeper_microvm_shim_readiness.error_message);
        let guest_path = Filename.concat root "guest.json" in
        let saved_guest = read guest_path in
        let snapshot = Keeper_microvm_github_identity.host_path ~base_path:root ~keeper_name:keeper ~backend ~network_mode in
        let held_snapshot = held_snapshot_path snapshot "held-snapshot" in
        Unix.rename snapshot held_snapshot;
        Unix.unlink guest_path;
        let result = Turn.teardown_keeper_sandbox_by_name ~timeout_sec:10. ~config ~keeper_name:keeper
            ~backend:Keeper_sandbox.Micro_vm ~microvm_backend:backend () in
        Result.bind result (fun () ->
          check bool "absent Apple guest loses readiness" false
            (Turn.is_microvm_guest_booted ~config ~meta:apple_meta ());
          check bool "colliding Apple workspace loses readiness" false (ready other_base backend guest);
          check bool "another Apple guest keeps readiness" true (ready other_base backend other_guest);
          check bool "same-name Kata readiness survives" true
            (Turn.is_microvm_guest_booted ~config ~meta:kata_meta ());
          check bool "same-name Kata boot record survives" true
            (Turn.For_testing_microvm.process_boot ~container_name:guest = Some kata_boot);
          check bool "same-name Kata identity survives" true
            (Turn.For_testing_microvm.microvm_identity_snapshot_registered ~container_name:guest);
          check bool "same-name Kata identity cleanup is not called" false !kata_identity_cleaned;
          let binary = Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path:root) Microvm.shim_binary_name in
          Unix.chmod binary 0o600;
          Unix.chmod other_binary 0o600;
          check bool "Apple shim readiness was invalidated" true
            (Result.is_error (verify ~base_path:root ~backend));
          check bool "same-name Kata shim readiness survives" true
            (Result.is_ok (verify ~base_path:root ~backend:Backend.Nerdctl_kata));
          check bool "colliding workspace shim readiness was invalidated" true
            (Result.is_error (verify ~base_path:other_base ~backend));
          check bool "another Apple guest keeps shim readiness" true
            (Result.is_ok (verify_name ~base_path:other_base ~backend ~guest_name:other_guest));
          Unix.chmod binary 0o700;
          Unix.chmod other_binary 0o700;
          value (verify ~base_path:other_base ~backend
            |> Result.map_error Keeper_microvm_shim_readiness.error_message);
          Unix.rename held_snapshot snapshot;
          write guest_path saved_guest;
          Turn.microvm_remote_endpoint ~timeout_sec:10. runtime))
    | "turn" | "override" -> Turn.microvm_remote_endpoint ~timeout_sec:10. runtime
    | _ -> fail "unknown fixture step" in
  (match endpoint with
   | Error detail -> write (Filename.concat root "step-error") detail; prerr_endline detail; exit 2
   | Ok endpoint ->
     if operation = "attached" then (
       let runner = Keeper_sandbox_remote.runner ~timeout_sec:10. endpoint in
       match runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
           ~env:[||] ~cwd:None ~argv:["/bin/true"] with
       | Masc_exec.Sandbox_target.Ran {status=Unix.WEXITED 0; _} -> ()
       | _ -> fail "attached endpoint did not deliver the actual frame"));
  Turn.cleanup runtime

let rec writable path = match (Unix.lstat path).st_kind with
  | Unix.S_DIR -> Unix.chmod path 0o700; Sys.readdir path |> Array.iter (fun leaf -> writable (Filename.concat path leaf))
  | Unix.S_REG | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK | Unix.S_CHR | Unix.S_BLK -> ()

(* The agent socket is [<root>/.masc/microvm/agent/<16 hex>.sock], and a
   socket path holds at most 103 bytes on macOS. macOS's per-user TMPDIR
   (/var/folders/../T/) takes about half of that already, and one step
   works under a base path one level below the root. *)
let fixture_temp_parent = "/tmp"

let with_fixture use =
  let root = Filename.temp_dir ~temp_dir:fixture_temp_parent "masc-gs-" "" in
  let previous_path = Sys.getenv "PATH" in
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" previous_path; writable root; Fs_compat.remove_tree root)
  (fun () ->
    let mkdir path = Unix.mkdir path 0o700 in
    let masc = Config_dir_resolver.masc_root ~base_path:root in mkdir masc;
    let microvm = Filename.concat masc "microvm" in mkdir microvm;
    let shim = Config_dir_resolver.microvm_shim_dir ~base_path:root in mkdir shim;
    write (Filename.concat shim Microvm.shim_binary_name) shim_fixture;
    Unix.chmod (Filename.concat shim Microvm.shim_binary_name) 0o700;
    let bin = Filename.concat root "bin" in mkdir bin;
    write (Filename.concat bin "container") (Printf.sprintf "#!/bin/sh\nexec %s --provider %s \"$@\"\n"
      (Filename.quote (Unix.realpath Sys.executable_name)) (Filename.quote root));
    Unix.chmod (Filename.concat bin "container") 0o700;
    Unix.putenv "PATH" (bin ^ ":" ^ previous_path);
    write (Filename.concat root "calls") ""; write (Filename.concat root "requests") "";
    (* Volume seeding is opt-in: a test that exercises the legacy branch
       calls [seed_legacy_volumes] before booting. Every other boot takes
       the [Workspace_scoped] path production uses on fresh hosts. *)
    use root)

let step root operation =
  let input = Unix.open_process_args_in (Unix.realpath Sys.executable_name)
      [|Sys.executable_name; "--step"; root; operation|] in
  ignore (In_channel.input_all input);
  Unix.close_process_in input

let step_captured root operation =
  let error_path = Filename.temp_file ~temp_dir:root "step-stderr-" ".txt" in
  Fun.protect ~finally:(fun () -> Sys.remove error_path) (fun () ->
    let output = Unix.openfile "/dev/null" [Unix.O_WRONLY] 0 in
    let errors = Unix.openfile error_path [Unix.O_WRONLY; Unix.O_TRUNC] 0o600 in
    let executable = Unix.realpath Sys.executable_name in
    let pid = Fun.protect ~finally:(fun () -> Unix.close output; Unix.close errors) (fun () ->
      Unix.create_process executable [|Sys.executable_name; "--step"; root; operation|]
        Unix.stdin output errors) in
    let deadline = Unix.gettimeofday () +. 45. in
    let rec wait () =
      match Unix.waitpid [Unix.WNOHANG] pid with
      | 0, _ when Unix.gettimeofday () < deadline -> Unix.sleepf 0.05; wait ()
      | 0, _ ->
        (try Unix.kill pid Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
        let rec reap () =
          match Unix.waitpid [] pid with
          | _, status -> status
          | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap () in
        let status = reap () in
        status, "\nfixture process exceeded its 45-second deadline and was killed\n"
      | _, status -> status, ""
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait () in
    let status, timeout = wait () in
    status, read error_path ^ timeout)
let entries root name = read (Filename.concat root name) |> String.split_on_char '\n'
  |> List.filter (fun line -> line <> "") |> List.map Yojson.Safe.from_string
let calls root = entries root "calls" |> List.map (function
  | `List items -> List.map text items | _ -> fail "bad provider log")
let count operation root = calls root |> List.filter (function first :: _ -> first = operation | [] -> false) |> List.length
let count_guest_runs root = calls root |> List.filter (function "run" :: "-d" :: _ -> true | _ -> false) |> List.length
let fixture_claimants root = match json (Filename.concat root "work-volume-claims.json") with
  | `List rows -> List.map text rows
  | _ -> fail "invalid fixture claims"
let maintenance_audit_entries root =
  let directory = Filename.concat (Workspace.masc_dir (Workspace.default_config root)) Audit_log.store_dirname in
  let rec rows path =
    match (Unix.lstat path).st_kind with
    | Unix.S_DIR -> Sys.readdir path |> Array.to_list
      |> List.concat_map (fun leaf -> rows (Filename.concat path leaf))
    | Unix.S_REG when Filename.check_suffix path ".jsonl" ->
      read path |> String.split_on_char '\n' |> List.filter (fun line -> line <> "")
      |> List.map Yojson.Safe.from_string
    | Unix.S_REG | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK | Unix.S_CHR | Unix.S_BLK -> [] in
  let action = Audit_log.action_to_string (Audit_log.Custom "keeper_microvm_build_maintenance") in
  rows directory |> List.filter (fun row -> field "action" row = `String action)

let assert_maintenance_audit_pairs root ~count:expected_count ~resolved =
  let rows = maintenance_audit_entries root in
  let details = List.map (field "details") rows in
  let phase expected = List.filter (fun row -> field "phase" row = `String expected) details in
  let reserved = phase "reserved" and results = phase "result" in
  check int "maintenance intents are persisted" expected_count (List.length reserved);
  check int "maintenance results are persisted" expected_count (List.length results);
  let operation_ids = List.map (fun row -> text (field "operation_id" row)) results in
  check int "maintenance attempts have distinct operation IDs" expected_count
    (List.length (List.sort_uniq String.compare operation_ids));
  let rec no_payload = function
    | `Assoc fields -> List.iter (fun (key, value) ->
      check bool ("audit excludes " ^ key) false
        (List.mem key ["stdout"; "stderr"; "argv"; "env"; "environment"; "stdin"; "stdin_content"; "payload"]);
      no_payload value) fields
    | `List values -> List.iter no_payload values
    | _ -> () in
  List.iter no_payload rows;
  let bytes = Yojson.Safe.to_string (`List rows) in
  List.iter (fun private_value -> check bool "audit retains neither output nor credential bytes" false
    (Astring.String.is_infix ~affix:private_value bytes))
    [fixture_maintenance_stdout; fixture_maintenance_secret; fixture_effect_stderr];
  List.iter (fun result ->
    let operation_id = text (field "operation_id" result) in
    check bool "operation ID is canonical UUIDv7" true (Result.is_ok (Random_id.parse_uuid_v7 operation_id));
    let intent = match List.filter (fun row -> field "operation_id" row = `String operation_id) reserved with
      | [intent] -> intent
      | _ -> fail "a result does not join exactly one reserved operation" in
    check string "the audit identifies its Keeper" keeper (text (field "keeper_name" result));
    check bool "intent and result identify the same guest" true
      (field "guest_name" intent = field "guest_name" result);
    check bool "reservation has no invented receipt" true (field "execution_observation" intent = `Null);
    check bool "reservation has no invented command result" true (field "result" intent = `Null);
    check bool "reservation remains unresolved" true (field "effect_resolved" intent = `Bool false);
    check bool "result records its settlement" true (field "effect_resolved" result = `Bool resolved)) results;
  results

let assert_observed_maintenance_audit results expected =
  let projected = List.map (fun result ->
    let observation = field "execution_observation" result in
    check string "the result has an observed receipt" "observed" (text (field "status" observation));
    let receipt = field "receipt" observation and outcome = field "outcome" observation in
    `List [field "mode" receipt; field "plan" receipt; field "boundary" receipt; field "exit" outcome;
      field "signal" outcome; field "timed_out" outcome; field "shim_error" outcome]
    |> Yojson.Safe.to_string) results |> List.sort String.compare in
  let expected = List.map (fun outcome ->
    let boundary, code, signal, timed_out, shim_error = match outcome with
      | `Success -> "sandbox_applied", `Int 0, `Null, false, `Null
      | `Nonzero -> "sandbox_applied", `Int 2, `Null, false, `Null
      | `Timeout -> "sandbox_applied", `Null, `Int 15, true, `Null
      | `Refused -> "refused", `Null, `Null, false,
          `String (Observability_redact.redact_text fixture_maintenance_refusal) in
    Yojson.Safe.to_string (`List [`String "effect"; `String "unrestricted"; `String boundary;
      code; signal; `Bool timed_out; shim_error])) expected
    |> List.sort String.compare in
  check (list string) "audit preserves full receipt and nullable trailer fields" expected projected

let boot root = check bool "cold process completed real boot path against provider fixture" true (step root "turn" = Unix.WEXITED 0)
let snapshot_path root = Keeper_microvm_github_identity.host_path ~base_path:root ~keeper_name:keeper ~backend ~network_mode
let adoption_read = function
  | ["image"; "inspect"; "fixture:image"] -> true
  | ["list"; "--all"; "--format"; "json"] -> true
  | ("inspect" | "exec" | "agent") :: _ -> true
  | _ -> false

let test_absent_discard_boots_only_the_guest_and_the_claims_helper () = with_fixture @@ fun root ->
  let work = value (Microvm.work_volume_name ~keeper_name:keeper) in
  seed_legacy_volumes ~discard_absent:true root;
  (* The seeded work image encodes the absent discard default the test is
     about. *)
  let read_path = Filename.concat root (work ^ ".img") in
  check bool "the seeded work volume has no discard default" true
    (match Keeper_volume_filesystem.read_discard_default_image ~path:read_path with
     | Ok Keeper_volume_filesystem.Discard_default_absent -> true
     | Ok Keeper_volume_filesystem.Discard_default_set | Error _ -> false);
  write (Filename.concat root "discard-absent") "";
  boot root;
  let operations = calls root in
  let runs = List.filter (function "run" :: _ -> true | _ -> false) operations in
  check int "one persistent guest starts" 1 (count_guest_runs root);
  let claim_name = Microvm.volume_claim_helper_name ~keeper_name:keeper in
  check int "one claims helper starts" 1
    (List.length (List.filter (function
      | "run" :: "--rm" :: "--name" :: name :: _ -> String.equal name claim_name
      | [] | _ :: _ -> false) runs));
  check bool "only the guest and claims helper start" true
    (List.for_all (function
      | "run" :: "-d" :: _ -> true
      | "run" :: "--rm" :: "--name" :: name :: _ -> String.equal name claim_name
      | [] | _ :: _ -> false) runs);
  check (list string) "claim carries the actual workspace"
    [Keeper_sandbox_runtime_setup.normalize_base_path_for_hash root] (fixture_claimants root)

let test_unconfirmed_claim_blocks_guest_and_retains_evidence () = with_fixture @@ fun root ->
  seed_legacy_volumes ~discard_absent:false root;
  let failure = Filename.concat root "claim-report-failure" in
  write failure "";
  let status, stderr = step_captured root "turn" in
  check bool "claim failure is returned from the public boot path" true
    (status = Unix.WEXITED 2
     && Astring.String.is_infix ~affix:"microvm_volume_claim_unconfirmed" stderr);
  let work = value (Microvm.work_volume_name ~keeper_name:keeper) in
  let build = value (Microvm.build_volume_name ~keeper_name:keeper) in
  let attempted = calls root in
  check int "no guest starts on an unconfirmed claim" 0 (count_guest_runs root);
  check bool "no build volume operation follows the failed claim" false
    (List.exists (function "volume" :: _operation :: rest -> List.mem build rest | [] | _ :: _ -> false) attempted);
  check bool "the ensured work volume is not rolled back" true
    (Sys.file_exists (Filename.concat root (work ^ ".img")));
  check bool "no work-volume deletion is issued" false
    (List.mem ["volume"; "delete"; work] attempted);
  check (list string) "the possibly recorded claim is retained"
    [Keeper_sandbox_runtime_setup.normalize_base_path_for_hash root] (fixture_claimants root);
  Unix.unlink failure;
  boot root;
  check int "a later successful helper report permits one guest boot" 1 (count_guest_runs root);
  check (list string) "retry preserves the original claim"
    [Keeper_sandbox_runtime_setup.normalize_base_path_for_hash root] (fixture_claimants root)

let test_postboot_helper_refusal_preserves_the_new_guest () = with_fixture @@ fun root ->
  let marker = Filename.concat root "helper-after-run" in
  write marker "";
  let status, stderr = step_captured root "turn" in
  check bool "postboot helper refuses the first handoff" true (status = Unix.WEXITED 2);
  check bool "the postboot helper gate supplied the refusal" true
    (Astring.String.is_infix ~affix:"microvm_volume_helper_ownership_unverified" stderr);
  let original = read (Filename.concat root "guest.json") in
  let inode = (Unix.lstat (snapshot_path root)).st_ino in
  check int "the guest was started once" 1 (count_guest_runs root);
  check int "no first handoff ran before refusal" 0 (List.length (entries root "requests"));
  check int "the guest was not stopped" 0 (count "stop" root);
  check int "the guest or helper was not deleted" 0 (count "delete" root);
  Sys.remove marker;
  check bool "a later process adopts after helper absence is observed" true
    (step root "turn" = Unix.WEXITED 0);
  check string "the same guest is retained" original (read (Filename.concat root "guest.json"));
  check int "the same credential snapshot is retained" inode (Unix.lstat (snapshot_path root)).st_ino;
  check int "the guest is not booted again" 1 (count_guest_runs root)

let test_fresh_process_adopts_without_boot_effects () = with_fixture @@ fun root ->
  boot root;
  let original = read (Filename.concat root "guest.json") in
  let inode = (Unix.lstat (snapshot_path root)).st_ino in
  let before = calls root in
  check bool "second independent process reconnects" true (step root "turn" = Unix.WEXITED 0);
  check string "provider guest creation is retained" original (read (Filename.concat root "guest.json"));
  check int "durable snapshot inode retained" inode (Unix.lstat (snapshot_path root)).st_ino;
  let after = calls root |> List.drop (List.length before) in
  check bool "adoption performs only guest/image observation, exec and agent requests" true
    (List.for_all adoption_read after);
  check int "one cold run total" 1 (count_guest_runs root);
  check int "one first-handoff frame per process" 2 (List.length (entries root "requests"))

let scan_fixture_output =
  "ready\000symlink\000/masc-build/ready\000new\000absent\000\000"

let assert_build_input root kind expected =
  let matches = entries root "build-inputs" |> List.filter (fun item ->
    field "kind" item = `String kind) in
  match matches with
  | [item] ->
    check int (kind ^ " input byte count") (String.length expected)
      (match field "bytes" item with `Int bytes -> bytes | _ -> fail "bad input byte count");
    check string (kind ^ " input digest") Agent_core_sha256.(digest_string expected |> to_hex)
      (text (field "sha256" item))
  | _ -> fail (kind ^ " input was not received exactly once")

let assert_build_inputs root kind expected =
  let matches = entries root "build-inputs" |> List.filter (fun item ->
    field "kind" item = `String kind) in
  check int (kind ^ " input count") (List.length expected) (List.length matches);
  List.iter2 (fun input item ->
    check int (kind ^ " input byte count") (String.length input)
      (match field "bytes" item with `Int bytes -> bytes | _ -> fail "bad input byte count");
    check string (kind ^ " input digest") Agent_core_sha256.(digest_string input |> to_hex)
      (text (field "sha256" item))) expected matches

let build_scan_calls root =
  let config = Workspace.default_config root in
  let name = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name:keeper ~network_mode in
  let argv = Microvm.build_scan_argv_for backend ~container_name:name
      ~keeper_work_root:(Microvm.keeper_work_root ~keeper_name:keeper)
      ~uid:(Unix.getuid ()) ~gid:(Unix.getgid ()) in
  let expected = match argv with "container" :: args -> args | _ -> fail "expected container scan" in
  List.filter ((=) expected) (calls root)

let assert_modeled_build_link root checkout =
  let link = Filename.concat (Filename.concat (fixture_work_root root) checkout) "_build" in
  let target = "/masc-build/" ^ checkout in
  check string (checkout ^ " retains its guest build link") target (Unix.readlink link);
  check bool (checkout ^ " has a directory on the current build volume") true
    (Sys.is_directory (fixture_build_target root target))

let test_work_resource_alias_does_not_cleanup_later_output () =
  List.iter (fun operation -> with_fixture (fun root ->
    initialize_build_filesystem root;
    seed_legacy_volumes ~discard_absent:false root;
    let status, stderr = step_captured root operation in
    (match status with Unix.WEXITED 0 -> ()
     | _ -> failf "%s: resource alias handoff failed: %s" operation stderr);
    check string "later build output survives the new guest alias"
      "output after the first handoff"
      (read (Filename.concat (fixture_work_root root) "later/_build/new-output"));
    check string "the later checkout source survives" "(lang dune 3.20)\n"
      (read (Filename.concat (fixture_work_root root) "later/dune-project"));
    List.iter (assert_modeled_build_link root) ["ready"; "new"];
    check int "cleanup is sent once for the shared work resource" 1
      (List.length (entries root "requests"));
    let original = Keeper_sandbox_runtime_setup.normalize_base_path_for_hash root in
    let expected = if operation = "resource-base-alias" then
        [original; Keeper_sandbox_runtime_setup.normalize_base_path_for_hash
          (Filename.concat root "resource-next-workspace")]
      else [original] in
    check (list string) "claims retain every actual workspace" expected (fixture_claimants root);
    check int "the alias boots a different guest" 2 (count_guest_runs root)))
    ["resource-network-alias"; "resource-base-alias"]

let test_confirmed_reboot_recreates_targets_without_cleanup_replay () = with_fixture @@ fun root ->
  initialize_build_filesystem root;
  let status, stderr = step_captured root "resource-reboot" in
  (match status with Unix.WEXITED 0 -> () | _ -> failf "reboot failed: %s" stderr);
  List.iter (assert_modeled_build_link root) ["ready"; "new"];
  check bool "the old disposable build output was removed with its volume" false
    (Sys.file_exists (Filename.concat (fixture_build_root root) "new/compiled"));
  check string "later output on the persistent work volume survives reboot"
    "output after the first handoff"
    (read (Filename.concat (fixture_work_root root) "later/_build/new-output"));
  check int "both initial boot and reboot ran" 2 (count_guest_runs root);
  check int "the reboot did not repeat first-handoff cleanup" 1
    (List.length (entries root "requests"));
  check int "the recreated volume triggered a fresh scan" 2 (List.length (build_scan_calls root))

let test_reboot_refuses_unprepared_build_targets () =
  List.iter (fun operation -> with_fixture (fun root ->
    initialize_build_filesystem root;
    let status, stderr = step_captured root operation in
    check bool (operation ^ ": unprepared targets refuse execution: " ^ stderr)
      true (status = Unix.WEXITED 2);
    List.iter (fun checkout ->
      let link = Filename.concat (Filename.concat (fixture_work_root root) checkout) "_build" in
      check string "the persistent build link is preserved" ("/masc-build/" ^ checkout)
        (Unix.readlink link);
      check bool "an absent target is not reported ready" false
        (Sys.file_exists (Filename.concat (fixture_build_root root) checkout))) ["ready"; "new"];
    check string "later work survives refused preparation" "output after the first handoff"
      (read (Filename.concat (fixture_work_root root) "later/_build/new-output"));
    check int "the refused reboot does not replay cleanup" 1
      (List.length (entries root "requests"));
    check int "the failed read or mkdir does not replay symlink application" 1
      (List.length (calls root |> List.filter (List.mem "masc-build-link")))))
    ["resource-reboot-target-failure"; "resource-reboot-scan-failure"]

let test_cached_runtime_retries_an_incomplete_scan () = with_fixture @@ fun root ->
  initialize_build_filesystem root;
  let status, stderr = step_captured root "resource-return-scan-retry" in
  check bool ("the same runtime recovers after its failed scan: " ^ stderr)
    true (status = Unix.WEXITED 0);
  List.iter (assert_modeled_build_link root) ["ready"; "new"];
  check int "the cached runtime re-enters preparation after a failed scan" 3
    (List.length (build_scan_calls root));
  check int "retry does not repeat cleanup" 1 (List.length (entries root "requests"));
  check int "the guest remains the existing running guest" 1 (count_guest_runs root);
  check int "only the initial link application is sent" 1
    (List.length (calls root |> List.filter (List.mem "masc-build-link")))

let test_temporary_target_failure_recovers_without_invalidation () =
  List.iter (fun operation -> with_fixture (fun root ->
    initialize_build_filesystem root;
    write (Filename.concat root "build-mkdir-fails") "";
    let status, stderr = step_captured root operation in
    check bool (operation ^ ": verified target preparation recovers execution: " ^ stderr)
      true (status = Unix.WEXITED 0);
    List.iter (assert_modeled_build_link root) ["ready"; "new"];
    check string "new output survives preparation retry" "output between target preparation attempts"
      (read (Filename.concat (fixture_work_root root) "later/_build/new-output"));
    check int "the failed target preparation and retry each scan" 2 (List.length (build_scan_calls root));
    check int "only idempotent target mkdir is retried" 2
      (List.length (calls root |> List.filter (List.mem "masc-build-mkdir")));
    check int "link creation happens after verified target preparation" 1
      (List.length (calls root |> List.filter (List.mem "masc-build-link")));
    check int "retry does not repeat cleanup" 1 (List.length (entries root "requests"));
    check int "retry keeps the original guest" 1 (count_guest_runs root);
    check int "retry does not stop the guest" 0 (count "stop" root);
    check int "retry does not delete the guest" 0 (count "delete" root)))
    ["target-retry-same-owner"; "target-retry-next-turn"]

let test_unknown_symlink_effect_survives_resource_aliases () =
  List.iter (fun operation -> with_fixture (fun root ->
    initialize_build_filesystem root;
    seed_legacy_volumes ~discard_absent:false root;
    write (Filename.concat root "build-effect-status-2-link") "";
    write (Filename.concat root "apply-before-build-failure") "";
    let status, stderr = step_captured root operation in
    check bool (operation ^ ": unresolved symlink refuses alias handoff: " ^ stderr)
      true (status = Unix.WEXITED 2);
    List.iter (assert_modeled_build_link root) ["ready"; "new"];
    let later = Filename.concat (fixture_work_root root) "later" in
    check string "the later checkout source survives" "(lang dune 3.20)\n"
      (read (Filename.concat later "dune-project"));
    let later_link_exists = match Unix.lstat (Filename.concat later "_build") with
      | _ -> true
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false in
    check bool "the shared unresolved effect prevents a new symlink apply" false later_link_exists;
    check bool "safe absent rows also get a target for a possible late old apply" true
      (Sys.file_exists (Filename.concat (fixture_build_root root) "later"));
    check int "the original symlink application is not replayed" 1
      (List.length (calls root |> List.filter (List.mem "masc-build-link")));
    check int "only cleanup and the diagnostic read send framed requests" 2
      (List.length (entries root "requests"))))
    ["resource-link-unknown-network-alias"; "resource-link-unknown-base-alias"]

let test_late_unknown_link_gets_its_target_without_another_apply () = with_fixture @@ fun root ->
  initialize_build_filesystem root;
  write (Filename.concat root "build-effect-status-2-link") "";
  write (Filename.concat root "retain-unconfirmed-build-link") "";
  let status, stderr = step_captured root "late-link-after-scan" in
  check bool ("the unresolved late link continues withholding execution: " ^ stderr)
    true (status = Unix.WEXITED 2);
  let scanned = value (Microvm.build_scan_rows_of_output (read (Filename.concat root "scan-before-late-link"))) in
  (match List.find_opt (fun (row : Microvm.build_scan_row) -> row.checkout = "new") scanned with
   | Some {state=Microvm.Build_absent; _} -> ()
   | Some {state=(Microvm.Build_real_directory | Microvm.Build_symlink _); _}
   | None -> fail "the returning scan did not observe the pending link as absent");
  check bool "the pending old apply arrived during target preparation" true
    (Sys.file_exists (Filename.concat root "late-build-link-applied"));
  check bool "the old pending input was consumed" false
    (Sys.file_exists (Filename.concat root "pending-build-link-input"));
  List.iter (assert_modeled_build_link root) ["ready"; "new"];
  check int "no symlink application was resent after the absent observation" 1
    (List.length (calls root |> List.filter (List.mem "masc-build-link")));
  check int "the fresh volume gets target preparation" 2
    (List.length (calls root |> List.filter (List.mem "masc-build-mkdir")));
  check int "only cleanup and the diagnostic read send framed requests" 2
    (List.length (entries root "requests"))

let test_unresolved_cleanup_refuses_later_handoffs_without_resending () = with_fixture @@ fun root ->
  initialize_build_filesystem root;
  write (Filename.concat root "cleanup-missing-receipt") "";
  let status, stderr = step_captured root "cleanup-unresolved-return" in
  check bool ("unresolved cleanup refuses execution: " ^ stderr) true (status = Unix.WEXITED 2);
  check string "three owner handoffs were refused" "3" (read (Filename.concat root "unresolved-handoffs"));
  check string "external work survives all unresolved handoffs"
    "external work after the unresolved result"
    (read (Filename.concat (fixture_work_root root) "new/_build/new-output"));
  check int "the unresolved cleanup is never resent" 1 (List.length (entries root "requests"));
  check int "unresolved destructive cleanup prevents build preparation" 0 (List.length (build_scan_calls root))

let test_terminal_cleanup_failure_permits_handoff_without_resending () =
  List.iter (fun outcome -> with_fixture (fun root ->
    initialize_build_filesystem root;
    (match outcome with
     | `Exit ->
       let held = Filename.concat root "held-staging" in
       Unix.mkdir held 0o700;
       Unix.symlink held (Filename.concat (fixture_work_root root) ".masc-build-removing")
     | `Timeout -> write (Filename.concat root "cleanup-terminal-timeout") ""
     | `Refused -> write (Filename.concat root "cleanup-terminal-refused") "");
    let status, stderr = step_captured root "cleanup-terminal-return" in
    (match status with Unix.WEXITED 0 -> ()
     | _ -> failf "terminal cleanup failure blocked a best-effort handoff: %s" stderr);
    check string "new work is preserved after the terminal cleanup failure"
      "output after a terminal cleanup failure"
      (read (Filename.concat (fixture_work_root root) "new/_build/new-output"));
    check string "the uncleaned real build directory is preserved"
      "output before the first handoff"
      (read (Filename.concat (fixture_work_root root) "new/_build/old-output"));
    assert_modeled_build_link root "ready";
    check int "terminal failure consumes the cleanup opportunity" 1
      (List.length (entries root "requests"));
    check int "root invalidation allows a safe build scan" 2 (List.length (build_scan_calls root))))
    [`Exit; `Timeout; `Refused]

let test_unknown_maintenance_refuses_owner_and_another_maintenance () =
  List.iter (fun (operation, marker) -> with_fixture (fun root ->
    initialize_build_filesystem root;
    write (Filename.concat root marker) "";
    let status, stderr = step_captured root operation in
    check bool (operation ^ " refuses a later handoff: " ^ stderr) true (status = Unix.WEXITED 2);
    check string "both new owner and maintenance were refused" "owner and maintenance"
      (read (Filename.concat root "maintenance-refusals-verified"));
    let target = Filename.concat (fixture_build_root root) "new" in
    check bool "the original maintenance did mutate its selected old output" false
      (Sys.file_exists (Filename.concat target "maintenance-old-output"));
    check string "newer output survives every refused action" "new output after maintenance returned"
      (read (Filename.concat target "new-output"));
    check string "checkout source is untouched" "(lang dune 3.20)\n"
      (read (Filename.concat (fixture_work_root root) "new/dune-project"));
    check int "the unknown maintenance request is never resent" 1
      (List.length (entries root "maintenance-requests"));
    let results = assert_maintenance_audit_pairs root ~count:1 ~resolved:false in
    let result = match results with [result] -> result | _ -> fail "missing unknown maintenance audit" in
    let observation = field "execution_observation" result in
    check string "unknown receipt remains unavailable" "unavailable" (text (field "status" observation));
    let reason, result_kind = if operation = "maintenance-unknown-missing"
      then "peer_receipt_missing", "payload_result" else "transport_unavailable", "transport_failure" in
    check string "the audit preserves the actual missing-receipt boundary" reason
      (text (field "reason" observation));
    check string "the audit preserves the runner result kind" result_kind
      (text (field "kind" (field "result" result)));
    check bool "the refusal points to the same audited operation ID" true
      (Astring.String.is_infix ~affix:(text (field "operation_id" result)) (read (Filename.concat root "step-error")))))
    ["maintenance-unknown-missing", "maintenance-missing-receipt";
     "maintenance-unknown-transport", "maintenance-transport-failure"]

let test_terminal_or_predispatch_maintenance_does_not_permanently_block () =
  List.iter (fun (operation, marker, requests, expected_audit) -> with_fixture (fun root ->
    initialize_build_filesystem root;
    Option.iter (fun marker -> write (Filename.concat root marker) "") marker;
    let status, stderr = step_captured root operation in
    (match status with Unix.WEXITED 0 -> ()
     | _ -> failf "%s left a false permanent block: %s" operation stderr);
    check string "handoff preserves output before explicitly requested maintenance"
      "new output after maintenance returned" (read (Filename.concat root "maintenance-before-repeat"));
    check bool "explicit new maintenance cleans the selected newer output" false
      (Sys.file_exists (Filename.concat (fixture_build_root root) "new/new-output"));
    assert_modeled_build_link root "new";
    check string "checkout source is untouched" "(lang dune 3.20)\n"
      (read (Filename.concat (fixture_work_root root) "new/dune-project"));
    check int "only explicitly requested maintenance dispatches" requests
      (List.length (entries root "maintenance-requests"));
    if operation = "maintenance-intent-audit-unavailable" then
      check string "the blocked audit caused no provider send" "verified"
        (read (Filename.concat root "maintenance-audit-no-send"));
    let results = assert_maintenance_audit_pairs root ~count:requests ~resolved:true in
    assert_observed_maintenance_audit results expected_audit))
    ["maintenance-terminal-success", None, 2, [`Success; `Success];
     "maintenance-terminal-nonzero", Some "maintenance-terminal-nonzero", 2, [`Nonzero; `Success];
     "maintenance-terminal-timeout", Some "maintenance-terminal-timeout", 2, [`Timeout; `Success];
     "maintenance-terminal-refused", Some "maintenance-terminal-refused", 2, [`Refused; `Success];
     (* The first call cannot construct an endpoint, so no payload is sent.
        This does not synthesize a runner's Request_not_sent observation. *)
     "maintenance-predispatch-unavailable", None, 1, [`Success];
     "maintenance-intent-audit-unavailable", None, 1, [`Success]]

let test_scan_failure_retries_on_the_next_turn_without_repeating_handoff () = with_fixture @@ fun root ->
  write (Filename.concat root "scan-fail-first") "";
  write (Filename.concat root "scan-output") scan_fixture_output;
  check bool "a later verified scan recovers the handoff" true (step root "scan-retry" = Unix.WEXITED 0);
  check bool "the failed scan withholds only the first endpoint" true
    (json (Filename.concat root "handoff-results") = `List [`Bool false; `Bool true; `Bool true]);
  check int "failed scan and one successful retry" 2 (List.length (build_scan_calls root));
  check int "first-handoff cleanup was sent only once" 1 (List.length (entries root "requests"));
  let mkdirs = calls root |> List.filter (List.mem "masc-build-mkdir") in
  let links = calls root |> List.filter (List.mem "masc-build-link") in
  check int "the successful retry creates the target once" 1 (List.length mkdirs);
  check int "the successful retry sends the link action once" 1 (List.length links);
  assert_build_input root "mkdir" "/masc-build/ready\000/masc-build/new\000";
  assert_build_input root "link" "new\000/masc-build/new\000"

let test_uncertain_link_effect_is_not_replayed_in_the_same_process () = with_fixture @@ fun root ->
  write (Filename.concat root "scan-output") scan_fixture_output;
  write (Filename.concat root "build-mkdir-fails") "";
  check bool "unconfirmed target preparation refuses execution" true (step root "scan-retry" = Unix.WEXITED 2);
  check bool "every unprepared handoff is refused" true
    (json (Filename.concat root "handoff-results") = `List [`Bool false; `Bool false; `Bool false]);
  check int "each failed target preparation can retry its read-only scan" 3 (List.length (build_scan_calls root));
  let mkdirs = calls root |> List.filter (List.mem "masc-build-mkdir") in
  check int "idempotent target creation retries while the fault persists" 3 (List.length mkdirs);
  check int "link application did not follow the failed mkdir" 0
    (List.length (calls root |> List.filter (List.mem "masc-build-link")));
  check int "first-handoff cleanup was not replayed" 1 (List.length (entries root "requests"));
  let targets = "/masc-build/ready\000/masc-build/new\000" in
  assert_build_inputs root "mkdir" [targets; targets; targets]

let test_failed_replacement_keeps_uncertain_build_effect () =
  List.iter (fun (failed_kind, expected_links) -> with_fixture (fun root ->
    write (Filename.concat root "scan-output") scan_fixture_output;
    write (Filename.concat root ("build-effect-status-2-" ^ failed_kind)) "";
    let status, stderr = step_captured root "replace-failed-after-uncertain-build" in
    check bool (failed_kind ^ ": replacement does not authorize unverified preparation: " ^ stderr)
      true (status = Unix.WEXITED 2);
    check bool "the first effect outcome is reported unverified" true
      (Astring.String.is_infix ~affix:"microvm_build_link_effect_unverified" stderr);
    check int "the same guest is booted once" 1 (count_guest_runs root);
    check int "replacement attempted to stop the guest" 1 (count "stop" root);
    check int "replacement attempted to delete the guest" 1 (count "delete" root);
    check int "first-handoff cleanup is not repeated" 1 (List.length (entries root "requests"));
    let preparations = if failed_kind = "mkdir" then 2 else 1 in
    check int "only a target failure allows another scan" preparations (List.length (build_scan_calls root));
    let mkdirs = calls root |> List.filter (List.mem "masc-build-mkdir") in
    let links = calls root |> List.filter (List.mem "masc-build-link") in
    check int "safe target preparation can retry after the failed replacement" preparations (List.length mkdirs);
    check int "link application is not replayed" expected_links (List.length links);
    let targets = "/masc-build/ready\000/masc-build/new\000" in
    assert_build_inputs root "mkdir" (if preparations = 2 then [targets; targets] else [targets]);
    if expected_links = 1 then assert_build_input root "link" "new\000/masc-build/new\000"))
    ["mkdir", 0; "link", 1]

let test_guest_readiness_changes_do_not_replay_work_volume_effects () =
  List.iter (fun operation ->
    List.iter (fun (marker, first_links) -> with_fixture (fun root ->
      write (Filename.concat root "scan-output") scan_fixture_output;
      Option.iter (fun marker -> write (Filename.concat root marker) "") marker;
      let status, stderr = step_captured root operation in
      let invalidated = List.mem operation
          ["effect-stopped-return"; "effect-absent-return"; "effect-replacement"] in
      let recovered = marker = None || marker = Some "build-effect-status-2-mkdir" in
      check bool (operation ^ ": only verified preparation admits execution: " ^ stderr)
        true (status = Unix.WEXITED (if recovered then 0 else 2));
      check bool "the initial failed preparation withheld its endpoint" true
        (json (Filename.concat root "initial-handoff") = `Bool (marker = None));
      check int "cleanup is sent once despite guest readiness loss" 1
        (List.length (entries root "requests"));
      let scans = if invalidated || first_links = 0 then 2 else 1 in
      let links = if first_links = 0 then 1 else first_links in
      check int "readiness changes and retryable target failures permit a fresh scan" scans
        (List.length (build_scan_calls root));
      check int "target preparation can repeat after readiness invalidation" scans
        (List.length (calls root |> List.filter (List.mem "masc-build-mkdir")));
      check int "an unresolved symlink apply is not replayed" links
        (List.length (calls root |> List.filter (List.mem "masc-build-link")));
      let targets = "/masc-build/ready\000/masc-build/new\000" in
      assert_build_inputs root "mkdir" (if scans = 2 then [targets; targets] else [targets]);
      assert_build_inputs root "link" (if links = 0 then [] else ["new\000/masc-build/new\000"]);
      check int "the returning guest is not booted again" 1 (count_guest_runs root);
      check int "recovery does not stop the returning guest" 0 (count "stop" root);
      check int "recovery does not delete the returning guest" 0 (count "delete" root)))
      [Some "build-effect-status-2-mkdir", 0;
       Some "build-effect-status-2-link", 1;
       None, 1])
    ["effect-stopped-return"; "effect-absent-return"; "effect-replacement";
     "effect-unknown-return"; "effect-missing-snapshot-return"]

(* The provider returns a failure after receiving its input. Neither status
   establishes which interpreter or module, if any, was unavailable. *)
let test_build_effect_failure_is_not_replayed_in_the_same_process () =
  List.iter (fun (failed_kind, failure_status, expected_links) -> with_fixture (fun root ->
    write (Filename.concat root "scan-output") scan_fixture_output;
    write (Filename.concat root (Printf.sprintf "build-effect-status-%d-%s" failure_status failed_kind)) "";
    let status, stderr = step_captured root "scan-retry" in
    check bool "unverified preparation withholds execution endpoints" true (status = Unix.WEXITED 2);
    check bool "all subsequent unverified handoffs are refused" true
      (json (Filename.concat root "handoff-results") = `List [`Bool false; `Bool false; `Bool false]);
    let expected_warnings =
      [ (if failed_kind = "mkdir" then "microvm_build_link_mkdir_failed"
         else "microvm_build_link_apply_failed");
        Printf.sprintf "exit=%d" failure_status;
        "microvm_build_link_effect_unverified";
        "Keeper User Manual: Build preparation reports a failure" ]
      @ (if failure_status = 127 then
          [ "/usr/bin/python3"; "/usr/local/bin/python3";
            "exit 127 alone does not establish the cause or effect outcome" ]
         else []) in
    List.iter (fun expected ->
      check bool ("warning includes " ^ expected) true
        (Astring.String.is_infix ~affix:expected stderr)) expected_warnings;
    check bool "raw helper stderr is not included in the warning" false
      (Astring.String.is_infix ~affix:fixture_effect_stderr stderr);
    let preparations = if failed_kind = "mkdir" then 3 else 1 in
    check int "only target failures retry the read-only scan" preparations
      (List.length (build_scan_calls root));
    check int "idempotent target preparation is retryable" preparations
      (List.length (calls root |> List.filter (List.mem "masc-build-mkdir")));
    check int "the link effect is never retried" expected_links
      (List.length (calls root |> List.filter (List.mem "masc-build-link")));
    check int "the first handoff is not replayed" 1 (List.length (entries root "requests"));
    check int "the guest is only started once" 1 (count_guest_runs root);
    check int "the guest is not stopped" 0 (count "stop" root);
    check int "the guest is not deleted" 0 (count "delete" root);
    let targets = "/masc-build/ready\000/masc-build/new\000" in
    assert_build_inputs root "mkdir" (if preparations = 3 then [targets; targets; targets] else [targets]);
    if expected_links = 1 then assert_build_input root "link" "new\000/masc-build/new\000"))
    [ "mkdir", 127, 0; "link", 127, 1; "mkdir", 2, 0; "link", 2, 1 ]

let test_differently_targeted_build_link_is_preserved_without_effects () = with_fixture @@ fun root ->
  let scan_output = "new\000symlink\000/masc-build/old\000" in
  let rows = match Microvm.build_scan_rows_of_output scan_output with
    | Ok rows -> Microvm.build_link_rows_of_scan rows
    | Error detail -> fail detail in
  (match rows with
   | [{ Microvm.checkout = "new";
        plan = Microvm.Link_preserve_symlink
          { existing = "/masc-build/old"; expected = "/masc-build/new" }; _ }] -> ()
   | _ -> fail "different build link target was not preserved");
  write (Filename.concat root "scan-output") scan_output;
  check bool "three turns remain usable" true (step root "scan-retry" = Unix.WEXITED 0);
  check int "the preserved link is scanned once" 1 (List.length (build_scan_calls root));
  check int "first handoff is sent once" 1 (List.length (entries root "requests"));
  let effects = calls root |> List.filter (fun args ->
    List.mem "masc-build-link" args || List.mem "masc-build-mkdir" args) in
  check int "no target directory or link operation is sent" 0 (List.length effects)

let test_real_build_warning_on_the_actual_scan_path () =
  let cases =
    [ "private-valid", "real", "", true
    ; "private:invalid-real", "real", "", true
    ; "private:invalid-absent", "absent", "", false
    ; "private:invalid-link", "symlink", "/private-target", false ] in
  List.iter (fun (checkout, kind, target, has_risk) -> with_fixture (fun root ->
    write (Filename.concat root "scan-output") (checkout ^ "\000" ^ kind ^ "\000" ^ target ^ "\000");
    let status, stderr = step_captured root "scan-retry" in
    check bool "the real scan path reports a usable turn" true (status = Unix.WEXITED 0);
    check bool "the warning is emitted" true
      (Astring.String.is_infix ~affix:"was not changed" stderr);
    List.iter (fun expected ->
      check bool ("warning includes " ^ expected) has_risk
        (Astring.String.is_infix ~affix:expected stderr))
      ["first owned handoff"; "can stage and delete it"; ".masc-keep-build";
       "Keeper User Manual: Inspecting _build entries"];
    check bool "guest checkout and target never enter the warning" false
      (Astring.String.is_infix ~affix:checkout stderr
       || Astring.String.is_infix ~affix:"/private-target" stderr);
    check int "the refusal is scanned once" 1 (List.length (build_scan_calls root));
    let effects = calls root |> List.filter (fun args ->
      List.mem "masc-build-link" args || List.mem "masc-build-mkdir" args) in
    check int "no target directory or link operation is sent" 0 (List.length effects))) cases

let test_invalid_or_oversized_scan_never_dispatches_link_effects () =
  List.iter (fun output -> with_fixture (fun root ->
    write (Filename.concat root "scan-output") output;
    check bool "unverified scan never supplies an execution endpoint" true (step root "scan-retry" = Unix.WEXITED 2);
    check int "each new turn retries only the read" 3 (List.length (build_scan_calls root));
    check int "first handoff is still sent once" 1 (List.length (entries root "requests"));
    let effects = calls root |> List.filter (fun args ->
      List.mem "masc-build-link" args || List.mem "masc-build-mkdir" args) in
    check int "invalid or incomplete output dispatches no link effect" 0 (List.length effects)))
    [ "ready\000absent\000"; String.make (Common.max_process_capture_head_bytes + 1) 'x' ]

let test_forgotten_guest_rejects_old_scan_completion () = with_fixture @@ fun root ->
  let config = Workspace.default_config root in
  let meta = meta () in
  let name = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name:keeper ~network_mode in
  let mark () = Turn.For_testing_microvm.mark_microvm_guest_booted ~config ~meta () in
  let other_base = Filename.concat root "other-workspace" in
  let kata = Backend.Nerdctl_kata in
  let generation ~base_path ~backend =
    match Turn.For_testing_microvm.build_link_generation ~base_path ~backend ~container_name:name with
    | Some generation -> generation | None -> fail "missing root generation" in
  mark ();
  Turn.For_testing_microvm.mark_microvm_work_root_ready ~base_path:other_base ~backend ~container_name:name;
  Turn.For_testing_microvm.mark_microvm_work_root_ready ~base_path:root ~backend:kata ~container_name:name;
  let old = generation ~base_path:root ~backend in
  let other_old = generation ~base_path:other_base ~backend in
  let kata_generation = generation ~base_path:root ~backend:kata in
  Turn.forget_microvm_guest_booted ~config ~meta ();
  check bool "same-name Apple scope is forgotten" true
    (Option.is_none (Turn.For_testing_microvm.build_link_generation ~base_path:other_base ~backend ~container_name:name));
  check bool "same-name Kata generation survives" true
    (Option.is_some (Turn.For_testing_microvm.build_link_generation ~base_path:root ~backend:kata ~container_name:name));
  mark ();
  Turn.For_testing_microvm.mark_microvm_work_root_ready ~base_path:other_base ~backend ~container_name:name;
  let current = generation ~base_path:root ~backend in
  let other_current = generation ~base_path:other_base ~backend in
  check bool "old scan cannot mark the replacement ready" false
    (Turn.For_testing_microvm.complete_build_link_scan ~base_path:root ~backend ~container_name:name old);
  check bool "old colliding workspace scan cannot mark its replacement" false
    (Turn.For_testing_microvm.complete_build_link_scan ~base_path:other_base ~backend ~container_name:name other_old);
  check bool "one workspace scan cannot mark another workspace" false
    (Turn.For_testing_microvm.complete_build_link_scan ~base_path:other_base ~backend ~container_name:name current);
  check bool "another backend scan cannot mark this workspace" false
    (Turn.For_testing_microvm.complete_build_link_scan ~base_path:root ~backend ~container_name:name kata_generation);
  check bool "replacement remains unprepared" false
    (Turn.For_testing_microvm.build_link_scan_prepared ~base_path:root ~backend ~container_name:name);
  check bool "current scan can complete" true
    (Turn.For_testing_microvm.complete_build_link_scan ~base_path:root ~backend ~container_name:name current);
  check bool "current completion is retained" true
    (Turn.For_testing_microvm.build_link_scan_prepared ~base_path:root ~backend ~container_name:name);
  check bool "other workspace scan can complete independently" true
    (Turn.For_testing_microvm.complete_build_link_scan ~base_path:other_base ~backend ~container_name:name other_current);
  Turn.forget_microvm_guest_booted ~config ~meta ();
  Turn.forget_microvm_guest_booted ~config ~meta:{meta with microvm_backend=Some kata} ()

let wrapped_image root = save_json (Filename.concat root "image-entrypoint")
    (strings ["opam"; "exec"; "--"])

let test_wrapped_image_adopts_without_relabelling_or_boot_effects () = with_fixture @@ fun root ->
  wrapped_image root;
  boot root;
  let original = read (Filename.concat root "guest.json") in
  let config = field "configuration" (Yojson.Safe.from_string original) in
  check string "provider identifies the actual image argument" "fixture:image"
    (text (field "reference" (field "image" config)));
  let init = field "initProcess" config in
  check string "the requested entrypoint overrides the image" Microvm.shim_guest_path
    (text (field "executable" init));
  check (list string) "image Cmd is replaced by explicit Keeper argv"
    [Exec_ssh_protocol.Relay.serve_flag; Keeper_microvm_agent_socket.guest_path;
     Printf.sprintf "%d:%d" (Unix.getuid ()) (Unix.getgid ())]
    (match field "arguments" init with `List values -> List.map text values | _ -> fail "missing init argv");
  let inode = (Unix.lstat (snapshot_path root)).st_ino in
  let before = List.length (calls root) in
  check bool "independent process admits the wrapped command" true (step root "turn" = Unix.WEXITED 0);
  check string "image entrypoint comparison preserves the guest and its labelled plan"
    original (read (Filename.concat root "guest.json"));
  check int "same sealed credential snapshot" inode (Unix.lstat (snapshot_path root)).st_ino;
  let after = calls root |> List.drop before in
  check bool "wrapped adoption performs only guest/image observations, exec and agent requests" true
    (List.for_all adoption_read after);
  check int "wrapped guest is never booted twice" 1 (count_guest_runs root);
  check int "each process still performs its first handoff" 2 (List.length (entries root "requests"))

let test_helper_uncertainty_preserves_guest_on_adopt_and_replace () =
  List.iter (fun needs_replace ->
    List.iter (fun helper -> with_fixture (fun root ->
      boot root;
      let original = read (Filename.concat root "guest.json") in
      let row = Yojson.Safe.from_string original in
      let inode = (Unix.lstat (snapshot_path root)).st_ino in
      if needs_replace then (
        let config = field "configuration" row in
        let labels = field "labels" config |> replace Keeper_microvm_boot_plan.label_key (`String "different") in
        let changed = replace "configuration" (replace "labels" labels config) row in
        save_json (Filename.concat root "inspect-override") (`List [changed]));
      let expected_error = match helper with
       | Some name ->
         save_json (Filename.concat root "list-override")
           (`List [row; `Assoc ["id", `String name]]);
         "microvm_volume_helper_ownership_unverified"
       | None ->
         write (Filename.concat root "list-override") "[{}]";
         "microvm_volume_helper_inventory_unverified" in
      let before = List.length (calls root) in
      let status, stderr = step_captured root "turn" in
      check bool "helper presence or unknown inventory refuses the actual start" true
        (status = Unix.WEXITED 2);
      check bool "the helper gate supplied the refusal" true
        (Astring.String.is_infix ~affix:expected_error stderr);
      let after = calls root |> List.drop before in
      check bool "the real helper inventory was requested" true
        (List.mem ["list"; "--all"; "--format"; "json"] after);
      (* A guest that matches its plan gets one agent probe before it is
         adopted; the probe reads
         the shim's answer and changes nothing. *)
      check bool "refusal only reads provider state" true
        (List.for_all (function ["list"; "--all"; "--format"; "json"] -> true
          | ["image"; "inspect"; "fixture:image"] -> true
          | ["agent"; "probe"; _] -> true
          | "inspect" :: _ -> true | _ -> false) after);
      check string "existing guest remains unchanged" original (read (Filename.concat root "guest.json"));
      check int "existing credential snapshot remains" inode (Unix.lstat (snapshot_path root)).st_ino;
      check int "no replacement boot" 1 (count_guest_runs root);
      check int "no guest stop" 0 (count "stop" root);
      check int "no guest or helper deletion" 0 (count "delete" root)))
      [ Some (Microvm.work_volume_trim_name ~keeper_name:keeper)
      ; Some (Microvm.volume_repair_name ~keeper_name:keeper)
      ; None ]) [ false; true ]

let assert_wrapped_refusals_preserve_guest root original inode before =
  List.iter (fun () -> check bool "wrapped refusal repeats without replay" true
    (step root "turn" = Unix.WEXITED 2)) [(); ()];
  let after = calls root |> List.drop before in
  let guest = text (field "id" (Yojson.Safe.from_string original)) in
  check bool "refused wrapped image uses only exact read-only observations" true
    (List.for_all (function ["inspect"; name] -> name = guest
      | ["image"; "inspect"; "fixture:image"] -> true | _ -> false) after);
  check int "each refusal directly re-observes the guest" 2
    (List.length (List.filter ((=) ["inspect"; guest]) after));
  check string "refusal preserves exact guest creation and plan bytes"
    original (read (Filename.concat root "guest.json"));
  check int "refusal preserves the host snapshot inode" inode (Unix.lstat (snapshot_path root)).st_ino;
  check int "no replacement run after either refusal" 1 (count_guest_runs root)

let test_image_prefix_does_not_permit_command_tampering () =
  List.iter (fun changed_init -> with_fixture (fun root ->
    wrapped_image root;
    boot root;
    let path = Filename.concat root "guest.json" in
    let original = read path in
    let row = Yojson.Safe.from_string original in
    let config = field "configuration" row in
    let modified = replace "configuration"
        (replace "initProcess" (changed_init (field "initProcess" config)) config) row in
    save_json (Filename.concat root "inspect-override") (`List [modified]);
    let inode = (Unix.lstat (snapshot_path root)).st_ino in
    assert_wrapped_refusals_preserve_guest root original inode (List.length (calls root))))
    [(fun init -> replace "arguments" (strings ["-f"; "/foreign/file"]) init)
    ; (fun init -> replace "executable" (`String "opam")
        (replace "arguments" (strings ["exec"; "--"; "tail"; "-f"; "/dev/null"]) init))]

let test_unavailable_image_metadata_preserves_wrapped_guest () =
  List.iter (fun unavailable -> with_fixture (fun root ->
    wrapped_image root;
    boot root;
    let original = read (Filename.concat root "guest.json") in
    let inode = (Unix.lstat (snapshot_path root)).st_ino in
    unavailable root;
    assert_wrapped_refusals_preserve_guest root original inode (List.length (calls root))))
    [(fun root -> write (Filename.concat root "image-inspect-override") "not-json")
    ; (fun root -> save_json (Filename.concat root "image-inspect-override")
        (`List [`Assoc ["id", `String (String.make 64 'a');
          "configuration", `Assoc ["name", `String "fixture:image";
          "descriptor", `Assoc ["digest", `String image_digest]]; "variants", `List []]]))
    ; (fun root -> write (Filename.concat root "image-inspect-fails") "")]

let test_attached_endpoint_uses_host_snapshot_without_cleanup () = with_fixture @@ fun root ->
  boot root;
  let original = read (Filename.concat root "guest.json") in
  let before = calls root |> List.length in
  check bool "fresh attached process reaches shim" true (step root "attached" = Unix.WEXITED 0);
  let after = calls root |> List.drop before in
  check bool "attached reader only observes the guest and asks its agent" true
    (List.for_all (function ("inspect" | "agent") :: _ -> true | _ -> false) after);
  check int "attached reader observes the guest once" 1
    (List.length (List.filter (function "inspect" :: _ -> true | _ -> false) after));
  check int "one actual protocol negotiation" 1
    (List.length (List.filter (function ["agent"; "probe"; _] -> true | _ -> false) after));
  check int "one actual requested payload dispatch" 1
    (List.length (List.filter (function ["agent"; "run"; _] -> true | _ -> false) after));
  check string "attached reader preserves guest" original (read (Filename.concat root "guest.json"));
  let last = List.hd (List.rev (entries root "requests")) in
  check (list string) "reader did not run first-handoff cleanup" ["/bin/true"]
    (match field "argv" last with `List values -> List.map text values | _ -> fail "missing request argv")

let test_unknown_or_disagreeing_facts_never_churn () =
  List.iter (fun mutation -> with_fixture (fun root ->
    boot root;
    let original = json (Filename.concat root "guest.json") in
    let override = mutation original in
    save_json (Filename.concat root "inspect-override") override;
    let before = calls root |> List.length in
    List.iter (fun () -> check bool "refusal is repeatable" true (step root "turn" = Unix.WEXITED 2)) [(); ()];
    let after = calls root |> List.drop before in
    let expected = ["inspect"; text (field "id" original)] in
    let inspections = List.filter (function "inspect" :: _ -> true | _ -> false) after in
    check (list (list string)) "both refusals reached the exact guest inspect" [expected; expected] inspections;
    check bool "bad facts cause only reads" true
      (List.for_all (function ["image"; "inspect"; "fixture:image"] -> true
        | "inspect" :: _ -> true | _ -> false) after);
    check bool "original guest survives refusal" true (Sys.file_exists (Filename.concat root "guest.json"))))
    [ (fun row -> `List [match row with `Assoc fields -> `Assoc
        (List.map (fun (key,v) -> if key = "status" then key, `Assoc ["state", `String "unknown"] else key,v) fields)
        | _ -> row])
    ; (fun row -> `List [match row with `Assoc fields -> `Assoc (List.map (fun (key,v) ->
        if key = "configuration" then key, (match v with `Assoc config -> `Assoc (List.map (fun (key,v) ->
          if key = "resources" then key, `Assoc ["cpus", `Int 999; "memoryInBytes", `Int 2147483648] else key,v) config) | _ -> v)
        else key,v) fields) | _ -> row])
    ; (fun row -> `List [match row with `Assoc fields -> `Assoc (List.map (fun (key,v) ->
        if key = "id" then key, `String "foreign"
        else if key = "status" then key, `Assoc ["state", `String "stopped"]
        else if key = "configuration" then key, (match v with `Assoc config ->
          `Assoc (List.map (fun (key,v) -> if key = "id" then key, `String "foreign" else key,v) config)
          | _ -> v)
        else key,v) fields) | _ -> row]) ]

let configure_identity root token =
  let config = Workspace.default_config root in
  let keepers = Workspace.keepers_runtime_dir config in
  if not (Sys.file_exists keepers) then Unix.mkdir keepers 0o700;
  let directory = value (Keeper_github_identity.ensure_config_dir ~config ~keeper_name:keeper) in
  let hosts = "github.com:\n    user: fixture\n    oauth_token: " ^ token ^ "\n    git_protocol: https\n" in
  write (Filename.concat directory "hosts.yml") hosts;
  Unix.chmod (Filename.concat directory "hosts.yml") 0o600;
  directory, hosts

let assert_no_foreign_guest_effects operations =
  check bool "no guest or volume effect followed the foreign observation" true
    (List.for_all (function
      | ("stop" | "delete" | "run" | "exec" | "agent") :: _ -> false
      | "volume" :: ("delete" | "create") :: _ -> false
      | [] | _ :: _ -> true) operations)

let test_foreign_apple_guest_is_preserved () =
  List.iter (fun (operation, state) -> with_fixture (fun root ->
    boot root;
    let guest_path = Filename.concat root "guest.json" in
    save_json guest_path (foreign_guest (json guest_path) ~state);
    let original = read guest_path in
    let snapshot_inode = (Unix.lstat (snapshot_path root)).Unix.st_ino in
    (* The boot above is unmarked, so production resolves to the
       workspace-scoped names and creates their images. *)
    let work =
      value (Microvm.scoped_work_volume_name ~base_path:root ~keeper_name:keeper)
    in
    let build =
      value (Microvm.scoped_build_volume_name ~base_path:root ~keeper_name:keeper)
    in
    let images = List.map (fun name ->
      let path = Filename.concat root (name ^ ".img") in path, read path) [work; build] in
    let before = List.length (calls root) in
    let status, stderr = step_captured root operation in
    check bool (operation ^ " refuses foreign " ^ state) true (status = Unix.WEXITED 2);
    check bool "refusal identifies the guest ownership boundary" true
      (Astring.String.is_infix ~affix:"microvm_guest_ownership_unverified" stderr);
    assert_no_foreign_guest_effects (calls root |> List.drop before);
    check string "foreign guest bytes are preserved" original (read guest_path);
    check int "credential snapshot remains" snapshot_inode (Unix.lstat (snapshot_path root)).Unix.st_ino;
    List.iter (fun (path, bytes) -> check string "volume bytes are preserved" bytes (read path)) images))
    ["turn", "running"; "turn", "stopped"; "teardown", "running";
     "teardown", "stopped"; "attached", "running"; "attached", "stopped";
     "cleanup-attached", "running"; "override", "running"; "override", "stopped"]

let test_unverifiable_apple_guest_labels_are_preserved () =
  let open Keeper_sandbox_runtime_setup in
  let owner_keys =
    [sandbox_component_label_key; sandbox_base_path_hash_label_key;
     sandbox_keeper_label_key; sandbox_kind_label_key; sandbox_network_label_key;
     Microvm.microvm_backend_label_key] in
  let remove key = function
    | `Assoc fields -> `Assoc (List.remove_assoc key fields)
    | _ -> fail "fixture labels are not an object" in
  let duplicate key = function
    | `Assoc fields -> `Assoc ((key, `String "different") :: fields)
    | _ -> fail "fixture labels are not an object" in
  let cases =
    List.concat_map (fun key ->
      ["missing " ^ key, remove key, "microvm_guest_ownership_unverified";
       "different " ^ key, replace key (`String "different"), "microvm_guest_ownership_unverified"]) owner_keys
    @ ["duplicate owner key", duplicate sandbox_base_path_hash_label_key, "container inspect: invalid or missing labels";
       "non-string owner value", replace sandbox_base_path_hash_label_key (`Int 42), "container inspect: invalid or missing labels";
       "non-object labels", (fun _ -> `String "invalid"), "container inspect: invalid or missing labels"] in
  List.iter (fun operation -> with_fixture (fun root ->
    boot root;
    let guest_path = Filename.concat root "guest.json" in
    let pristine_guest = json guest_path in
    let guest = text (field "id" pristine_guest) in
    List.iter (fun (description, change, diagnostic) ->
      save_json guest_path (guest_with_labels pristine_guest change);
      let original = read guest_path in
      let snapshot_inode = (Unix.lstat (snapshot_path root)).Unix.st_ino in
      let before = List.length (calls root) in
      let status, stderr = step_captured root operation in
      check bool (operation ^ " refuses " ^ description) true (status = Unix.WEXITED 2);
      check bool (operation ^ " names the expected ownership boundary for " ^ description) true
        (Astring.String.is_infix ~affix:diagnostic stderr);
      let observed = calls root |> List.drop before in
      check bool (operation ^ " inspects the named guest for " ^ description) true
        (List.mem ["inspect"; guest] observed);
      assert_no_foreign_guest_effects observed;
      check string "guest with unverifiable labels is preserved" original (read guest_path);
      check int "credential snapshot remains" snapshot_inode (Unix.lstat (snapshot_path root)).Unix.st_ino) cases))
    ["turn"; "teardown"; "attached"]

let test_foreign_guest_during_identity_refresh_is_preserved () = with_fixture @@ fun root ->
  ignore (configure_identity root "first-fixture-token");
  boot root;
  let inode = (Unix.lstat (snapshot_path root)).Unix.st_ino in
  let status, stderr = step_captured root "identity-foreign" in
  check bool "identity refresh refuses foreign guest" true (status = Unix.WEXITED 2);
  check bool "identity refresh names the owner boundary" true
    (Astring.String.is_infix ~affix:"microvm_guest_ownership_unverified" stderr);
  let before = int_of_string (read (Filename.concat root "foreign-refresh-start-index")) in
  assert_no_foreign_guest_effects (calls root |> List.drop before);
  check string "foreign guest survives refresh" (read (Filename.concat root "foreign-expected"))
    (read (Filename.concat root "guest.json"));
  check int "original credential snapshot remains" inode (Unix.lstat (snapshot_path root)).Unix.st_ino

let test_running_endpoint_rechecks_foreign_guest () = with_fixture @@ fun root ->
  boot root;
  let inode = (Unix.lstat (snapshot_path root)).Unix.st_ino in
  let status, stderr = step_captured root "running-foreign" in
  check bool "cached runtime refuses foreign guest" true (status = Unix.WEXITED 2);
  check bool "refusal names the owner boundary" true
    (Astring.String.is_infix ~affix:"microvm_guest_ownership_unverified" stderr);
  let before = int_of_string (read (Filename.concat root "foreign-running-start-index")) in
  let after = calls root |> List.drop before in
  let guest = text (field "id" (json (Filename.concat root "guest.json"))) in
  check bool "the cached endpoint observes the current guest" true (List.mem ["inspect"; guest] after);
  assert_no_foreign_guest_effects after;
  check string "foreign guest remains unchanged" (read (Filename.concat root "foreign-expected"))
    (read (Filename.concat root "guest.json"));
  check int "credential snapshot remains" inode (Unix.lstat (snapshot_path root)).Unix.st_ino

let test_absent_teardown_reacquires_with_fresh_scoped_readiness () = with_fixture @@ fun root ->
  let status, stderr = step_captured root "absent-reacquire" in
  (match status with
   | Unix.WEXITED 0 -> ()
   | _ -> failf "same-process absent teardown and reacquisition failed: %s" stderr);
  check int "the provider booted only once" 1 (count_guest_runs root);
  check int "confirmed absence caused no stop" 0 (count "stop" root);
  check int "confirmed absence caused no delete" 0 (count "delete" root);
  check int "readiness recovery does not repeat persistent-work cleanup" 1 (List.length (entries root "requests"))

let test_checkout_observation_invalidates_before_reacquisition () =
  List.iter (fun operation -> with_fixture (fun root ->
    let status, stderr = step_captured root operation in
    (match status with Unix.WEXITED 0 -> () | _ -> failf "%s failed: %s" operation stderr);
    let retries_stopped_guest = operation = "endpoint-stopped" in
    let retries_absent_guest = operation = "endpoint-absent" in
    check int "a still-stopped or absent guest is booted again"
      (if retries_stopped_guest || retries_absent_guest then 2 else 1) (count_guest_runs root);
    check int "only reacquisition may stop the still-stopped guest"
      (if retries_stopped_guest then 1 else 0) (count "stop" root);
    check int "only reacquisition may delete the still-stopped guest"
      (if retries_stopped_guest then 1 else 0) (count "delete" root);
    check int "guest observations do not authorize another persistent-work cleanup" 1
      (List.length (entries root "requests"))))
    ["checkout-absent"; "checkout-stopped"; "checkout-unknown"; "read-stopped";
     "captured-read-stopped"; "captured-read-absent"; "captured-read-unknown";
     "endpoint-stopped"; "endpoint-absent"]

let test_checkout_observation_cannot_late_forget_handoff () = with_fixture @@ fun root ->
  let status, stderr = step_captured root "checkout-race" in
  (match status with Unix.WEXITED 0 -> () | _ -> failf "checkout race failed: %s" stderr);
  check bool "the fake provider held an old inspect" true (Sys.file_exists (Filename.concat root "inspect-held"));
  check int "the newer handoff retains its process-owned cleanup evidence" 1 (List.length (entries root "requests"));
  check int "race does not stop a guest" 0 (count "stop" root);
  check int "race does not delete a guest" 0 (count "delete" root)

let test_captured_authority_rechecks_sequential_replacement () = with_fixture @@ fun root ->
  seed_legacy_volumes ~discard_absent:false root;
  let status, stderr = step_captured root "authority-collision" in
  (match status with Unix.WEXITED 0 -> () | _ -> failf "captured authority fixture failed: %s" stderr);
  check int "both owners boot their own guest" 2 (count_guest_runs root);
  check int "only A is stopped during its normal teardown" 1 (count "stop" root);
  check int "only A is deleted during its normal teardown" 1 (count "delete" root)

let test_legacy_review_binding_and_live_revision_guard () = with_fixture @@ fun root ->
  ignore (configure_identity root "first-fixture-token");
  let status, stderr = step_captured root "authority-revision" in
  (match status with Unix.WEXITED 0 -> () | _ -> failf "review identity fixture failed: %s" stderr);
  check int "identity refresh starts the replacement" 2 (count_guest_runs root);
  check int "identity refresh stops the first guest" 1 (count "stop" root);
  check int "identity refresh deletes the first guest" 1 (count "delete" root)

let test_review_continues_when_guest_is_unavailable () =
  List.iter (fun operation -> with_fixture (fun root ->
    ignore (configure_identity root "first-fixture-token");
    let status, stderr = step_captured root operation in
    (match status with Unix.WEXITED 0 -> () | _ -> failf "%s failed: %s" operation stderr);
    check int "review fixture boots only its own guest" 1 (count_guest_runs root);
    check int "review fixture never stops a guest" 0 (count "stop" root);
    check int "review fixture never deletes a guest" 0 (count "delete" root)))
    ["review-stopped"; "review-inspect-unavailable"]

let test_attached_reader_does_not_reread_central_identity () = with_fixture @@ fun root ->
  let central, hosts = configure_identity root "first-fixture-token" in
  boot root;
  write (Filename.concat central "hosts.yml") "malformed: [central identity is unavailable";
  check bool "attached reader admits validated host snapshot" true (step root "attached" = Unix.WEXITED 0);
  check string "exact host snapshot credential bytes survive central failure" hosts
    (read (Filename.concat (snapshot_path root) "hosts.yml"));
  check int "attached read cannot replace guest" 1 (count_guest_runs root)

let test_identity_refresh_replaces_after_actual_absence () = with_fixture @@ fun root ->
  ignore (configure_identity root "first-fixture-token");
  boot root;
  let _, updated = configure_identity root "second-fixture-token" in
  check bool "authorized turn identity refresh completes" true (step root "prepare-identity" = Unix.WEXITED 0);
  check int "one replacement boot only" 2 (count_guest_runs root);
  check int "one current guest stop" 1 (count "stop" root);
  check string "replacement mounts the refreshed immutable bytes" updated
    (read (Filename.concat (snapshot_path root) "hosts.yml"))

let test_identity_refresh_preserves_guest_if_helper_appears () = with_fixture @@ fun root ->
  ignore (configure_identity root "first-fixture-token");
  boot root;
  let original = read (Filename.concat root "guest.json") in
  let inode = (Unix.lstat (snapshot_path root)).st_ino in
  let status, stderr = step_captured root "identity-helper-race" in
  check bool "refresh refuses a helper appearing after adoption" true (status = Unix.WEXITED 2);
  check bool "the helper gate supplied the refresh refusal" true
    (Astring.String.is_infix ~affix:"microvm_volume_helper_ownership_unverified" stderr);
  check bool "the guest boundary reports it, not the identity" true
    (Astring.String.is_infix ~affix:"sandbox_unavailable: " stderr
     && not (Astring.String.is_infix ~affix:"identity_unavailable: " stderr));
  check bool "fixture reached the second identity revision" true
    (Sys.file_exists (Filename.concat root "list-override"));
  check string "the old guest stays running" original (read (Filename.concat root "guest.json"));
  check int "the old host credential snapshot is preserved" inode (Unix.lstat (snapshot_path root)).st_ino;
  check int "refresh did not stop the guest" 0 (count "stop" root);
  check int "refresh did not delete a guest or helper" 0 (count "delete" root);
  check int "refresh did not start a replacement" 1 (count_guest_runs root)

let test_boot_refused_for_unusable_identity_reports_the_identity () = with_fixture @@ fun root ->
  let central, _ = configure_identity root "first-fixture-token" in
  write (Filename.concat central "hosts.yml") "malformed: [central identity is unavailable";
  let status, stderr = step_captured root "prepare-identity" in
  check bool "a boot with an unusable identity is refused" true (status = Unix.WEXITED 2);
  check bool "the identity reports it, not the guest boundary" true
    (Astring.String.is_infix ~affix:"identity_unavailable: " stderr
     && not (Astring.String.is_infix ~affix:"sandbox_unavailable: " stderr));
  check int "no guest was started for it" 0 (count_guest_runs root)

let test_endpoint_uses_effective_network_override () = with_fixture @@ fun root ->
  check bool "runtime override reaches matching host snapshot" true (step root "override" = Unix.WEXITED 0);
  check bool "second process adopts override guest" true (step root "override" = Unix.WEXITED 0);
  check int "override does not cause repeated boots" 1 (count_guest_runs root);
  let actual = Keeper_microvm_github_identity.host_path ~base_path:root ~keeper_name:keeper
      ~backend ~network_mode:Profile.Network_inherit in
  check bool "effective snapshot exists" true (Sys.file_exists actual);
  check bool "metadata default cannot select a different snapshot" false (Sys.file_exists (snapshot_path root))

let test_uncertain_postboot_retains_guest_and_recovers_without_replay () =
  List.iter (fun inventory_fails -> with_fixture (fun root ->
    write (Filename.concat root "inspect-fails-after-run") "";
    if inventory_fails then write (Filename.concat root "inventory-fails-after-run") "";
    check bool "uncertain boot is refused" true (step root "turn" = Unix.WEXITED 2);
    check bool "possibly mounted immutable snapshot survives" true (Sys.file_exists (snapshot_path root));
    check bool "possibly running guest survives" true (Sys.file_exists (Filename.concat root "guest.json"));
    check int "unknown result causes no stop" 0 (count "stop" root);
    check int "unknown result causes no delete" 0 (count "delete" root);
    Unix.unlink (Filename.concat root "inspect-fails-after-run");
    if inventory_fails then Unix.unlink (Filename.concat root "inventory-fails-after-run");
    check bool "later process adopts after actual facts recover" true (step root "turn" = Unix.WEXITED 0);
    check int "original run is never replayed" 1 (count_guest_runs root))) [false; true]

let test_unreadable_inventory_never_authorizes_a_boot () = with_fixture @@ fun root ->
  write (Filename.concat root "list-override") "[{}]";
  check bool "unknown inventory refuses creation" true (step root "turn" = Unix.WEXITED 2);
  let config = Workspace.default_config root in
  let guest = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name:keeper ~network_mode in
  check (list (list string)) "failure reached actual complete inventory"
    [["inspect"; guest]; ["list"; "--all"; "--format"; "json"]] (calls root);
  check int "no run" 0 (count_guest_runs root);
  check int "no stop" 0 (count "stop" root);
  check int "no delete" 0 (count "delete" root);
  check bool "no credential publication" false (Sys.file_exists (snapshot_path root))

let test_unverified_work_mount_blocks_handoff () =
  List.iter (fun (marker, error) -> List.iter (fun warm -> with_fixture (fun root ->
    let request_count () =
      if Sys.file_exists (Filename.concat root "requests")
      then List.length (entries root "requests") else 0 in
    let original_guest =
      if warm then (boot root; Some (read (Filename.concat root "guest.json"))) else None in
    let before_calls = List.length (calls root) in
    let before_requests = request_count () in
    write (Filename.concat root marker) "";
    check bool "unconfirmed work mount refuses adoption" true (step root "turn" = Unix.WEXITED 2);
    check bool "the refusal identifies the mount observation" true
      (String.starts_with ~prefix:("microvm_start_failed: " ^ error) (read (Filename.concat root "step-error")));
    let config = Workspace.default_config root in
    let guest = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name:keeper ~network_mode in
    let without_cli = function
      | "container" :: arguments -> arguments
      | [] | _ :: _ -> fail "expected Apple Container argv" in
    let probe = Microvm.work_volume_mounted_probe_argv_for backend ~container_name:guest |> without_cli in
    let mkdir = Microvm.keeper_work_root_mkdir_argv_for backend ~container_name:guest ~keeper_name:keeper |> without_cli in
    let operations = calls root |> List.drop before_calls in
    check bool "the exact work mount probe ran" true (List.mem probe operations);
    check bool "no keeper root is created after refusal" false (List.mem mkdir operations);
    check int "no new framed shim request is sent" before_requests (request_count ());
    check bool "the refused guest remains available" true (Sys.file_exists (Filename.concat root "guest.json"));
    Option.iter (fun original -> check string "the existing guest is preserved" original
      (read (Filename.concat root "guest.json"))) original_guest;
    check int "one boot total" 1 (count_guest_runs root);
    check bool "no stop or delete after refusal" true
      (List.for_all (function ("stop" | "delete") :: _ -> false | [] | _ :: _ -> true) operations))) [false; true])
    ["work-mount-absent", "microvm_work_volume_not_mounted:"
    ; "work-mount-unverified", "microvm_work_volume_probe_unverified:"]

(* With no pre-existing volume, a fresh Apple boot resolves to the
   workspace-scoped names and mounts only those. This pins the fresh-host
   default; the mount-probe fixture accepts either naming form, so without
   this a legacy-mounting regression would slip through. *)
let test_plain_boot_mounts_only_the_scoped_workspace_volumes () =
  with_fixture @@ fun root ->
  boot root;
  let scoped_work =
    value (Microvm.scoped_work_volume_name ~base_path:root ~keeper_name:keeper)
  in
  let scoped_build =
    value (Microvm.scoped_build_volume_name ~base_path:root ~keeper_name:keeper)
  in
  let legacy_work = value (Microvm.work_volume_name ~keeper_name:keeper) in
  let legacy_build = value (Microvm.build_volume_name ~keeper_name:keeper) in
  let guest = json (Filename.concat root "guest.json") in
  let mounts =
    match field "configuration" guest |> field "mounts" with
    | `List mounts -> mounts
    | _ -> fail "fixture guest mounts are not an array"
  in
  let mount_name destination =
    let rec find = function
      | [] -> None
      | mount :: rest ->
        (match field "destination" mount with
         | `String name when name = destination ->
           (match field "type" mount with
            | `Assoc ["volume", `Assoc volume] ->
              (match List.assoc_opt "name" volume with
               | Some (`String name) -> Some name
               | Some _ | None -> None)
            | _ -> None)
         | _ -> find rest)
    in
    find mounts
  in
  check (option string) "the work mount uses the workspace-scoped name"
    (Some scoped_work) (mount_name (Microvm.work_volume_guest_root));
  check (option string) "the build mount uses the workspace-scoped name"
    (Some scoped_build) (mount_name (Microvm.build_volume_guest_root));
  let created =
    List.filter_map (function
      | "volume" :: "create" :: rest -> Some (List.hd (List.rev rest))
      | _ -> None) (calls root)
  in
  check bool "only scoped volumes are created" true
    (List.for_all (fun name -> name = scoped_work || name = scoped_build) created);
  check bool "the legacy work volume is never created" false
    (List.mem legacy_work created);
  check bool "the legacy build volume is never created" false
    (List.mem legacy_build created)

let () =
  match Array.to_list Sys.argv with
  | _ :: "--provider" :: root :: arguments -> provider root arguments
  | [_; "--step"; root; operation] -> process_step root operation
  | _ -> run "guest survival runtime against provider process fixture"
      ["process boundaries", [
        test_case "absent discard boots only the guest and the claims helper" `Quick test_absent_discard_boots_only_the_guest_and_the_claims_helper;
        test_case "unconfirmed claim blocks guest and retains evidence" `Quick test_unconfirmed_claim_blocks_guest_and_retains_evidence;
        test_case "postboot helper refusal preserves the new guest" `Quick test_postboot_helper_refusal_preserves_the_new_guest;
        test_case "uncertain postboot recovers without replay" `Quick test_uncertain_postboot_retains_guest_and_recovers_without_replay;
        test_case "unreadable inventory refuses boot" `Quick test_unreadable_inventory_never_authorizes_a_boot;
        test_case "unverified work mount blocks cold and warm handoff" `Quick test_unverified_work_mount_blocks_handoff;
        test_case "effective network override selects its host snapshot" `Quick test_endpoint_uses_effective_network_override;
        test_case "foreign Apple guests are preserved" `Quick test_foreign_apple_guest_is_preserved;
        test_case "unverifiable Apple guest labels are preserved" `Quick test_unverifiable_apple_guest_labels_are_preserved;
        test_case "foreign guest survives identity refresh" `Quick test_foreign_guest_during_identity_refresh_is_preserved;
        test_case "running endpoint rechecks foreign guest" `Quick test_running_endpoint_rechecks_foreign_guest;
        test_case "absent teardown invalidates scoped readiness" `Quick test_absent_teardown_reacquires_with_fresh_scoped_readiness;
        test_case "checkout observations preserve the handoff boundary" `Quick test_checkout_observation_invalidates_before_reacquisition;
        test_case "checkout observation cannot invalidate a newer handoff" `Quick test_checkout_observation_cannot_late_forget_handoff;
        test_case "captured authority rechecks a sequential replacement" `Quick test_captured_authority_rechecks_sequential_replacement;
        test_case "legacy review binding and live revision guard" `Quick test_legacy_review_binding_and_live_revision_guard;
        test_case "review continues when guest observation is unavailable" `Quick test_review_continues_when_guest_is_unavailable;
        test_case "attached reader never rereads central identity" `Quick test_attached_reader_does_not_reread_central_identity;
        test_case "identity refresh follows actual guest absence" `Quick test_identity_refresh_replaces_after_actual_absence;
        test_case "identity refresh preserves guest if helper appears" `Quick test_identity_refresh_preserves_guest_if_helper_appears;
        test_case "boot refused for an unusable identity names the identity" `Quick test_boot_refused_for_unusable_identity_reports_the_identity;
        test_case "fresh process adopts without boot effects" `Quick test_fresh_process_adopts_without_boot_effects;
        test_case "work resource aliases preserve later build output" `Quick test_work_resource_alias_does_not_cleanup_later_output;
        test_case "reboot restores targets without replaying cleanup" `Quick test_confirmed_reboot_recreates_targets_without_cleanup_replay;
        test_case "reboot refuses unprepared build targets" `Quick test_reboot_refuses_unprepared_build_targets;
        test_case "cached runtime retries an incomplete scan" `Quick test_cached_runtime_retries_an_incomplete_scan;
        test_case "temporary target failure recovers without invalidation" `Quick test_temporary_target_failure_recovers_without_invalidation;
        test_case "unknown symlink effect survives work resource aliases" `Quick test_unknown_symlink_effect_survives_resource_aliases;
        test_case "late unknown link gets its disposable target without replay" `Quick test_late_unknown_link_gets_its_target_without_another_apply;
        test_case "unresolved cleanup refuses later owner handoffs" `Quick test_unresolved_cleanup_refuses_later_handoffs_without_resending;
        test_case "terminal cleanup failures permit later owner handoffs" `Quick test_terminal_cleanup_failure_permits_handoff_without_resending;
        test_case "unknown maintenance refuses new owner and cleanup" `Quick test_unknown_maintenance_refuses_owner_and_another_maintenance;
        test_case "terminal or pre-dispatch maintenance does not permanently block" `Quick test_terminal_or_predispatch_maintenance_does_not_permanently_block;
        test_case "failed scan retries next turn without repeating handoff" `Quick test_scan_failure_retries_on_the_next_turn_without_repeating_handoff;
        test_case "uncertain link effect is not replayed" `Quick test_uncertain_link_effect_is_not_replayed_in_the_same_process;
        test_case "failed replacement keeps uncertain build effect" `Quick test_failed_replacement_keeps_uncertain_build_effect;
        test_case "readiness changes never replay work-volume effects" `Quick test_guest_readiness_changes_do_not_replay_work_volume_effects;
        test_case "build effect failure is not replayed" `Quick test_build_effect_failure_is_not_replayed_in_the_same_process;
        test_case "differently targeted build link is preserved without effects" `Quick test_differently_targeted_build_link_is_preserved_without_effects;
        test_case "real build warnings reach the actual scan path" `Quick test_real_build_warning_on_the_actual_scan_path;
        test_case "invalid or oversized scan dispatches no link effects" `Quick test_invalid_or_oversized_scan_never_dispatches_link_effects;
        test_case "plain boot mounts only the scoped workspace volumes" `Quick test_plain_boot_mounts_only_the_scoped_workspace_volumes;
        test_case "forgotten guest rejects old scan completion" `Quick test_forgotten_guest_rejects_old_scan_completion;
        test_case "helper uncertainty preserves guest on adopt and replace" `Quick test_helper_uncertainty_preserves_guest_on_adopt_and_replace;
        test_case "wrapped image adopts without relabelling or boot effects" `Quick test_wrapped_image_adopts_without_relabelling_or_boot_effects;
        test_case "image prefix does not permit command tampering" `Quick test_image_prefix_does_not_permit_command_tampering;
        test_case "unavailable image metadata preserves wrapped guest" `Quick test_unavailable_image_metadata_preserves_wrapped_guest;
        test_case "attached reader never performs handoff cleanup" `Quick test_attached_endpoint_uses_host_snapshot_without_cleanup;
        test_case "uncertain or disagreeing facts preserve guest repeatedly" `Quick test_unknown_or_disagreeing_facts_never_churn]]
