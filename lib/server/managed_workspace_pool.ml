open Result.Syntax
module Config = Runtime_config_text
module Paths = Managed_workspace_paths

let receipt text =
  match Yojson.Safe.from_string text with
  | `Assoc fields ->
    (match List.assoc_opt "port" fields with
     | Some (`Int port) when port >= 1024 && port <= 65535 -> Ok port
     | _ -> Error "the worker installer returned no usable SSH port")
  | _ -> Error "invalid worker setup receipt"
  | exception Yojson.Json_error _ -> Error "the worker installer returned no receipt"
;;

type worker_record = Missing | Observed of string | Unreadable of string

let worker_record ~base_path =
  let path = Filename.concat base_path Paths.worker_record in
  match Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true
          ~owner_uid:(Unix.geteuid ()) ~ownership_root:(Common.masc_dir_from_base_path ~base_path) path with
  | Ok None -> Missing
  | Ok (Some file) -> Observed (Server_dashboard_http_v2_envelope.sha256_hex file.content)
  | Error error -> Unreadable (Fs_compat.owned_regular_file_read_error_to_string error)
;;

let record_token = function
  | Missing -> "absent"
  | Observed digest -> digest
  | Unreadable _ -> "unreadable"
;;

module Settings = Env_config_sandbox.Runtime
module Size = Keeper_microvm_guest_size

type worker_memory =
  | Declared of Size.memory
  | For_a_new_worker of Size.memory

let worker_memory text =
  let key = Settings.firecracker_worker_memory_toml_key in
  let* declared =
    let* toml = Otoml.Parser.from_string_result text in
    match Otoml.find_opt toml Otoml.get_string (String.split_on_char '.' key) with
    | None -> Ok None
    | Some raw ->
      Settings.firecracker_worker_memory_configured raw
      |> Result.map_error (fun detail -> key ^ ": " ^ detail)
    | exception Otoml.Type_error detail -> Error (key ^ ": " ^ detail)
  in
  match declared with
  | Some memory -> Ok (Declared memory)
  | None ->
    Result.map (fun memory -> For_a_new_worker memory)
      (Settings.firecracker_worker_memory_default ())
;;

let runtime_text ~base_path =
  Runtime_config_file.load_file_result
    (Config_dir_resolver.runtime_toml_path_for_base_path ~base_path)
;;

(* Only what may start the worker is told its size. *)
let memory_arguments ~base_path =
  let* text = runtime_text ~base_path in
  let* memory = worker_memory text in
  let argument memory = [ "--memory-mib"; string_of_int (Size.memory_mib memory) ] in
  Ok
    (match memory with
     | Declared memory -> argument memory @ [ "--declared-memory" ]
     | For_a_new_worker memory -> argument memory)
;;

type web_task = Check_guest | Replace_shim | Replace_worker | Turn_internet of bool
type helper =
  | Prepare | Resume | Inspect | Console of web_task * worker_record
  | Terminal of { worker : string; keeper : string; generation : string; record : worker_record }

let switch_word on = if on then "on" else "off"

(* The worker keeps its own copy of the internet switch. A check tells it the
   saved one: a person can edit the file, and an answer to a press can be lost. *)
let check_arguments ~base_path =
  let* memory = memory_arguments ~base_path in
  let* text = runtime_text ~base_path in
  let* pool = Config.workspace_pool text in
  Ok
    (match pool with
     | Operator_pool _ -> memory
     | No_pool -> memory @ [ "--saved-internet"; switch_word false ]
     | Managed_pool { internet; _ } -> memory @ [ "--saved-internet"; switch_word internet ])
;;

let with_command ~base_path ~expected_port purpose run =
  let* mode =
    match purpose with
    | Prepare -> check_arguments ~base_path
    | Resume ->
      let* memory = memory_arguments ~base_path in
      Ok ("--resume" :: memory)
    | Inspect -> Ok [ "--inspect" ]
    | Terminal { record = (Unreadable _ | Missing); _ } -> Error "managed worker not registered"
    | Terminal { worker; keeper; generation; record = Observed digest } ->
      Ok [ "--expected-record"; digest; "--terminal"; worker; keeper; generation ]
    | Console (_, Unreadable detail) -> Error detail
    | Console (task, ((Missing | Observed _) as record)) ->
      let* flags = match task with
        | Check_guest ->
          let* arguments = check_arguments ~base_path in
          Ok ("--events" :: arguments)
        | Replace_shim -> Ok [ "--update-shim" ]
        | Replace_worker -> Ok [ "--update-worker" ]
        | Turn_internet on -> Ok [ "--internet"; switch_word on ]
      in
      Ok (flags @ [ "--expected-record"; record_token record ])
  in
  let* python =
    Runtime_setup_login_session.python ~binary:(Unix.realpath Sys.executable_name)
    |> Option.to_result ~none:"workspace setup needs Python 3"
  in
  let* source =
    Source_identity.current
    |> Option.map Source_identity.to_string
    |> Option.to_result ~none:"workspace setup needs a build identity"
  in
  let path, out = Filename.open_temp_file ~temp_dir:(Runtime_process_folder.temp_dir ())
      ~perms:0o600 "masc-workspace-" ".pyz" in
  Fun.protect ~finally:(fun () ->
    close_out_noerr out;
    try Sys.remove path with Sys_error _ -> ()) (fun () ->
    output_string out Embedded_workspace_pool.script;
    close_out out;
    run ([ python; "-I"; "-B"; path; "--base-path"; base_path; "--source"; source
         ; "--expected-port"; string_of_int expected_port
         ; "--answer-timeout-sec"; Printf.sprintf "%.17g" (Settings.answer_timeout_sec ())
         ; "--worker-files"; Paths.worker_record; Paths.identity_file; Paths.known_hosts_file ]
         @ mode))
;;

let with_selection_lock disabled run =
  match File_lock_eio.with_durable_lock_observed ~lock_path:(disabled ^ ".lock") run with
  | Lock_not_acquired error -> Error (File_lock_eio.durable_lock_error_to_string error)
  | Body_completed { value; release_error } ->
    Option.iter (fun error ->
      prerr_endline (File_lock_eio.durable_lock_error_to_string error)) release_error;
    value
;;

let opt_out_revision path =
  match Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true
          ~owner_uid:(Unix.geteuid ()) ~ownership_root:(Filename.dirname path) path with
  | Ok None -> Ok None
  | Ok (Some marker) when String.equal marker.content "off\n" -> Ok (Some marker.snapshot)
  | Ok (Some _) ->
    Error (Printf.sprintf
      "Unrecognized workspace pool opt-out file %s. Inspect its contents and move it aside before retrying."
      path)
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
;;

type local_endpoint =
  { name : string
  ; user : string
  ; port : int
  ; pin : string
  }

let local_endpoint (ep : Exec_ssh_endpoint.t) =
  if String.equal ep.host "127.0.0.1"
     && not (String.equal ep.name Config.workspace_pool_name)
     && Option.is_none ep.tenant
  then Some { name = ep.name; user = ep.user; port = ep.port; pin = ep.known_hosts_file }
  else None
;;

type selection =
  { pool : Config.workspace_pool
  ; marker : Fs_compat.owned_regular_file_snapshot option
  ; local_endpoints : local_endpoint list
  ; managed_endpoint : Exec_ssh_endpoint.t option
  ; worker_record : worker_record
  ; worker_memory : (worker_memory, string) result
  }

let resume_port ~base_path =
  let path = Filename.concat base_path Paths.worker_record in
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (error, _, _) ->
      Error (Printf.sprintf "Cannot inspect worker record %s (%s)" path (Unix.error_message error))
  | stat when stat.st_kind <> Unix.S_REG ->
      Error (Printf.sprintf "Worker record %s is not a regular file" path)
  | _ ->
      let* text = runtime_text ~base_path in
      Config.managed_workspace_pool_port text
;;

let read ~base_path =
  let* marker = opt_out_revision (Paths.preference ~base_path) in
  let* text = runtime_text ~base_path in
  let* pool, endpoints = Config.workspace_pool_and_endpoints text in
  let managed_endpoint = match pool with
    | Config.No_pool | Operator_pool _ -> None
    | Managed_pool _ ->
      List.find_opt (fun (ep : Exec_ssh_endpoint.t) -> String.equal ep.name Config.workspace_pool_name)
        endpoints
  in
  Ok { pool; marker; managed_endpoint; local_endpoints = List.filter_map local_endpoint endpoints
     ; worker_record = worker_record ~base_path; worker_memory = worker_memory text }
;;

let revision { pool; marker; worker_record; _ } =
  let endpoint =
    match pool with
    | No_pool -> "none"
    | Managed_pool { port; selected; internet = _ } -> Printf.sprintf "pool:%d:%b" port selected
    | Operator_pool name -> "operator:" ^ name
  in
  let opt =
    match marker with
    | None -> "none"
    | Some m ->
      Printf.sprintf "%d:%d:%d:%d:%d:%h:%h"
        m.device m.inode m.owner_uid m.permissions m.file_size m.modified_at m.changed_at
  in
  Server_dashboard_http_v2_envelope.sha256_hex
    (String.concat "\000" [ endpoint; opt; record_token worker_record ])
;;

let expected_port { pool; _ } =
  match pool with Managed_pool p -> p.port | No_pool | Operator_pool _ -> 0
;;

let internet { pool; _ } =
  match pool with Managed_pool p -> p.internet | No_pool | Operator_pool _ -> false
;;

type change = Enable_verified of int | Disable | Internet of bool

let select ~base_path ~expected ~publish action =
  let disabled = Paths.preference ~base_path in
  with_selection_lock disabled (fun () ->
    let* current = read ~base_path in
    let save ~port ~selected =
      publish ~edit:(fun text -> Config.set_workspace_pool text ~expected:current.pool ~port ~selected)
    in
    let changed preview =
      current.pool <> preview.pool
      || not (Option.equal Fs_compat.equal_owned_regular_file_snapshot current.marker preview.marker)
    in
    if Option.fold ~none:false ~some:changed expected
    then Error "workspace pool preference changed during setup. Preserved the selection."
    else
      match current.pool, action with
      | Operator_pool name, _ -> Error ("preserved the operator's default workspace pool " ^ name)
      | (Managed_pool _ | No_pool), Internet internet ->
        publish ~edit:(fun text -> Config.set_workspace_internet text ~expected:current.pool ~internet)
      | (Managed_pool _ | No_pool), Disable ->
        (* Before the first install there is no endpoint on which to remember off. *)
        let* () = match current.pool with
          | Managed_pool { port; _ } -> save ~port ~selected:false
          | No_pool -> Ok ()
          | Operator_pool _ -> Error "operator-managed pool"
        in
        Fs_compat.save_file_atomic_strict disabled "off\n"
      | (Managed_pool _ | No_pool), Enable_verified port ->
        let* () = save ~port ~selected:true in
        if Option.is_some current.marker then ignore (Fs_compat.unlink_if_exists disabled : bool);
        let* after = read ~base_path in
        if after.pool = Managed_pool { port; selected = true; internet = internet current }
           && Option.is_none after.marker
        then Ok ()
        else Error "could not confirm the new default or the opt-out file")
;;

let change ~base_path ~expected ~publish action =
  select ~base_path ~expected:(Some expected) ~publish action
;;

let disable_current ~base_path ~publish =
  select ~base_path ~expected:None ~publish Disable
;;
