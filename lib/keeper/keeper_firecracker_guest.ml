(* The launcher owns Firecracker processes. Only a complete, scoped answer
   identifies a guest or its generation-specific vsock endpoint. *)
module Setup = Keeper_sandbox_runtime_setup
module Backend = Keeper_microvm_backend
module Profile = Keeper_types_profile_sandbox
module Microvm = Keeper_sandbox_microvm

let backend = Backend.Firecracker
let command = Backend.cli_name backend
let workspace_args base_path = [ "--workspace"; Setup.base_path_hash base_path ]

let labels ~base_path ~keeper_name ~network_mode =
  let network_label = Profile.network_mode_to_string network_mode in
  (Microvm.microvm_backend_label_key, Backend.to_string backend)
  :: Setup.stable_labels ~base_path ~keeper_name
       ~container_kind:Microvm.keeper_vm_container_kind ~network_label
;;

type state = Running | Stopped

type t =
  { name : string
  ; keeper_name : string
  ; network_mode : Profile.network_mode
  ; generation : string
  ; host_socket : string
  ; owner_pid : int
  ; owner_alive : bool
  ; image : string
  ; revision : string
  ; memory_bytes : int
  ; cpus : int
  ; state : state
  }

let invalid field = Error ("invalid Firecracker guest " ^ field)

let fields key = function
  | `Assoc pairs ->
    let names = List.map fst pairs in
    if List.length names = List.length (List.sort_uniq String.compare names)
    then Ok pairs else invalid (key ^ " with duplicate fields")
  | _ -> invalid key
;;

let field pairs key =
  match List.assoc_opt key pairs with
  | Some value -> Ok value
  | None -> invalid key
;;

let obj pairs key = Result.bind (field pairs key) (fields key)

let string pairs key =
  match List.assoc_opt key pairs with
  | Some (`String text) when String.trim text <> "" && not (String.contains text '\000') -> Ok text
  | Some _ | None -> invalid key
;;

let number pairs key =
  match List.assoc_opt key pairs with
  | Some (`Int n) when n > 0 -> Ok n
  | Some _ | None -> invalid key
;;

let decode ~base_path value =
  let open Result.Syntax in
  let* row = fields "row" value in
  let* name = string row "id" in
  let* generation = string row "generation" in
  let* owner_alive = match List.assoc_opt "owner_alive" row with
    | Some (`Bool value) -> Ok value
    | Some _ | None -> invalid "owner liveness" in
  let* host_socket = string row "vsock" in
  let* () =
    if Filename.is_relative host_socket then invalid "vsock path" else Ok () in
  let* status = obj row "status" in
  let* state = match List.assoc_opt "state" status with
    | Some (`String "running") -> Ok Running
    | Some (`String "stopped") -> Ok Stopped
    | Some _ | None -> invalid "state" in
  let* config = obj row "configuration" in
  let* source = obj config "image" in
  let* image = string source "reference" in
  let* revision = string config "identity_revision" in
  let* resources = obj config "resources" in
  let* cpus = number resources "cpus" in
  let* memory_bytes = number resources "memoryInBytes" in
  let* actual = obj config "labels" in
  let* keeper_name = string actual Setup.sandbox_keeper_label_key in
  let* owner = string actual Setup.sandbox_owner_pid_label_key in
  let* owner_pid = match int_of_string_opt owner with
    | Some pid when pid > 0 && string_of_int pid = owner -> Ok pid
    | Some _ | None -> invalid "server PID" in
  let* network = string actual Setup.sandbox_network_label_key in
  let* network_mode = match Profile.network_mode_of_string network with
    | Some mode -> Ok mode
    | None -> invalid "network" in
  let expected_name =
    Keeper_sandbox_container_name.make
      (Keeper_sandbox_container_name.Micro_vm_persistent
         {base_path; keeper_name; network_mode})
    |> Keeper_sandbox_container_name.to_string in
  let matches (key, text) = List.assoc_opt key actual = Some (`String text) in
  if not (String.equal expected_name name
          && List.for_all matches (labels ~base_path ~keeper_name ~network_mode))
  then invalid "workspace, name or ownership"
  else Ok { name; keeper_name; network_mode; generation; host_socket; owner_pid; owner_alive;
            image; revision; memory_bytes; cpus; state }
;;

let rows raw =
  match Yojson.Safe.from_string raw with
  | `List rows -> Ok rows
  | _ -> invalid "inventory"
  | exception Yojson.Json_error _ -> invalid "JSON"
;;

let read ~timeout_sec argv =
  Fd_accountant.observe ~kind:Fd_accountant.Docker_spawn (fun () ->
    Keeper_microvm_cli_output.read_with_environment ~timeout_sec
      ~stdout_limit:Common.max_process_capture_head_bytes
      ~env:(Env_keeper_scrub.filter_environment (Unix.environment ()))
      ~cwd:(Config_dir_resolver.current_working_dir ()) ~argv ()
    |> Result.map_error Keeper_microvm_cli_output.error_message)
;;

let failed status =
  Error ("Firecracker launcher " ^ Process_exit_text.short status)
;;

let inventory ~base_path ~timeout_sec filter =
  let open Result.Syntax in
  let* status, stdout = read ~timeout_sec ([command; "list"] @ workspace_args base_path @ filter) in
  match status with
  | Unix.WEXITED 0 ->
    let* entries = rows stdout in
    let rec loop seen acc = function
      | [] -> Ok (List.rev acc)
      | entry :: rest ->
        let* guest = decode ~base_path entry in
        if List.mem guest.keeper_name seen then invalid "duplicate Keeper"
        else loop (guest.keeper_name :: seen) (guest :: acc) rest in
    loop [] [] entries
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> failed status
;;

let list ~base_path ~timeout_sec = inventory ~base_path ~timeout_sec []

let current ~base_path ~timeout_sec ~keeper_name =
  let open Result.Syntax in
  let* guests = inventory ~base_path ~timeout_sec ["--keeper"; keeper_name] in
  match guests with
  | [] -> Ok None
  | [guest] when guest.keeper_name = keeper_name -> Ok (Some guest)
  | [_] | _ :: _ :: _ -> invalid "Keeper inventory"

let inspect ~base_path ~timeout_sec ~keeper_name ~name =
  let open Result.Syntax in
  let* observed = current ~base_path ~timeout_sec ~keeper_name in
  match observed with
  | Some guest when guest.name = name -> Ok observed
  | Some _ | None -> Ok None
;;

(* A controller mutation cannot be replayed through a fallback spawn. The
   launcher receives credentials only on stdin and returns non-secret metadata. *)
let invoke ~timeout_sec ~stdin_content args =
  let open Result.Syntax in
  let* (status, stderr), capture =
    Process_output_capture.with_reserved_stdout_bytes
      ~stdout_limit:Common.max_process_capture_head_bytes
      ~capture_dir:(Filename.get_temp_dir_name ()) (fun output_capture ->
        Fd_accountant.observe ~kind:Fd_accountant.Docker_spawn (fun () ->
          let status, _, stderr =
            Process_eio.run_argv_with_stdin_and_status_split ~timeout_sec
              ~env:(Env_keeper_scrub.filter_environment (Unix.environment ()))
              ~cwd:(Config_dir_resolver.current_working_dir ())
              ~fallback_policy:Process_eio.Eio_only ~output_capture ~stdin_content
              (command :: args) in
          status, stderr))
    |> Result.map_error Process_output_capture.stdout_error_message in
  let said () =
    Keeper_sandbox_runtime.docker_failure_output_for_log
      (Observability_redact.redact_text stderr)
  in
  match status with
  | Unix.WEXITED 0 ->
    (* The launcher did what was asked and has something to tell, such as a
       work disk it could not save before it ended the VM. *)
    if String.trim stderr <> "" then Log.Keeper.warn "Firecracker launcher: %s" (said ());
    Result.map_error Process_output_capture.stdout_error_message capture
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
    Error (Printf.sprintf "Firecracker launcher %s: %s" (Process_exit_text.short status) (said ()))
;;

(* Before a running VM ends, its agent puts what programs wrote since the last
   command on the work disk. One that was just found silent is not asked. *)
type last_save = Ask_to_save | Found_silent

(* The launcher waits for that save as long as for any other answer of a
   sandbox. The rest of its work has [timeout_sec] of its own, so a VM that turns
   out to be silent does not take the time in which the next one starts. *)
let ending ~timeout_sec last_save =
  let save_sec =
    match last_save with
    | Ask_to_save -> Env_config_sandbox.Runtime.answer_timeout_sec ()
    | Found_silent -> 0.
  in
  timeout_sec +. save_sec, [ "--save-within-sec"; Printf.sprintf "%g" save_sec ]
;;

type launch = Reconcile | Replace of t * last_save

(* Trace the two launcher mutations, including replacement and orphan
   cleanup. Neither the launch plan nor the launcher's output is public. *)
let with_guest_span ~name f =
  Otel_spans.with_span ~name @@ fun _ ->
  let result = f () in
  if Result.is_error result then Otel_spans.mark_error ~error_type:"guest_lifecycle_failed";
  result
;;

let ensure ~timeout_sec ~base_path ~plan ~launch =
  with_guest_span ~name:"firecracker.ensure" @@ fun () ->
  let open Result.Syntax in
  let last_save, replaced = match launch with
    | Reconcile -> Ask_to_save, []
    | Replace (previous, last_save) ->
      last_save, ["--replace-generation"; previous.generation] in
  let timeout_sec, save = ending ~timeout_sec last_save in
  let* response = invoke ~timeout_sec ~stdin_content:(Yojson.Safe.to_string plan)
      (["ensure"] @ replaced @ save) in
  let* entries = rows response in
  match entries with
  | [entry] ->
    let* guest = decode ~base_path entry in
    let* row = fields "row" entry in
    (match List.assoc_opt "fresh" row with
     | Some (`Bool fresh) ->
       (match launch with
        | Replace (previous, _) when not fresh || previous.generation = guest.generation ->
          invalid "replacement generation"
        | Replace _ | Reconcile ->
          Otel_spans.add_attrs ~attrs:[ "masc.firecracker.fresh", `Bool fresh ] ();
          Ok (guest, fresh))
     | Some _ | None -> invalid "launch outcome")
  | [] | _ :: _ :: _ -> invalid "launch row count"
;;

let delete ~timeout_sec ~base_path ~last_save guest =
  with_guest_span ~name:"firecracker.delete" @@ fun () ->
  let open Result.Syntax in
  let ending_sec, save = ending ~timeout_sec last_save in
  let* _ = invoke ~timeout_sec:ending_sec ~stdin_content:""
      (["delete"; "--force"] @ save @ workspace_args base_path
       @ ["--keeper"; guest.keeper_name; "--owner-pid"; string_of_int (Unix.getpid ()); "--generation"; guest.generation; guest.name]) in
  let* remaining = current ~timeout_sec ~base_path ~keeper_name:guest.keeper_name in
  match remaining with
  | None -> Ok ()
  | Some _ -> Error "Firecracker guest still present after removal"
;;

type candidate = Orphan of { keeper_name : string; generation : string } | Unreadable of string

(* A broken API or a damaged record belongs to one guest. Only a failure to
   enumerate the workspace itself prevents recovery of all its guests. *)
let orphans ~base_path ~timeout_sec =
  let open Result.Syntax in
  let* status, stdout = read ~timeout_sec ([command; "orphans"] @ workspace_args base_path) in
  match status with
  | Unix.WEXITED 0 ->
    let* entries = rows stdout in
    let parse entry =
      match fields "candidate" entry with
      | Error _ -> Unreadable "invalid record"
      | Ok pairs ->
        match pairs with
        | ["unreadable_slot", `String slot] -> Unreadable slot
        | _ ->
          (match string pairs "keeper", string pairs "generation" with
           | Ok keeper_name, Ok generation when List.length pairs = 2 ->
             Orphan {keeper_name; generation}
           | (Error _ | Ok _), (Error _ | Ok _) -> Unreadable "invalid candidate") in
    Ok (List.map parse entries)
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> failed status
;;

let remove_work ~timeout_sec ~base_path ~keeper_name =
  if not (String.equal keeper_name (Playground_paths.sanitize_keeper_name keeper_name))
  then invalid "work volume owner"
  else
    invoke ~timeout_sec ~stdin_content:""
      (["volume"; "delete"] @ workspace_args base_path @ ["--keeper"; keeper_name])
    |> Result.map (fun _ -> ())
;;
