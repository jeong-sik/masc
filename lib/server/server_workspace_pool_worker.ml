module Pool = Managed_workspace_pool
open Result.Syntax

type stage =
  | Preflight | Busy | Assets | Firecracker | Kernel | Debian | Disk
  | Worker | Image | Identity | Idle | Updating | Guest | Saving | Replaced | Restored

type progress = { stage : stage; transfer : (int * int) option }

let initial = { stage = Preflight; transfer = None }

let wire = function
  | Preflight -> "preflight"
  | Busy -> "busy"
  | Assets -> "assets"
  | Firecracker -> "firecracker"
  | Kernel -> "kernel"
  | Debian -> "debian"
  | Disk -> "disk"
  | Worker -> "worker"
  | Image -> "image"
  | Identity -> "identity"
  | Idle -> "idle"
  | Updating -> "updating"
  | Guest -> "guest"
  | Saving -> "saving"
  | Replaced -> "replaced"
  | Restored -> "restored"
;;

let progress_json { stage; transfer } : Yojson.Safe.t =
  let counts =
    match transfer with
    | None -> []
    | Some (received, total) -> ["received", `Int received; "total", `Int total]
  in
  `Assoc (("step", `String (wire stage)) :: counts)
;;

let parse_progress line =
  let simple stage = Some { stage; transfer = None } in
  let download fields stage =
    match List.assoc_opt "received" fields, List.assoc_opt "total" fields with
    | Some (`Int n), Some (`Int total) when n >= 0 && n <= total && total > 0 ->
      Some { stage; transfer = Some (n, total) }
    | _ -> None
  in
  match Yojson.Safe.from_string line with
  | `Assoc fields ->
    (match List.assoc_opt "step" fields with
     | Some (`String "preflight") -> simple Preflight
     | Some (`String "busy") -> simple Busy
     | Some (`String "replaced") -> simple Replaced
     | Some (`String "restored") -> simple Restored
     | Some (`String "assets") -> simple Assets
     | Some (`String "firecracker") -> download fields Firecracker
     | Some (`String "kernel") -> download fields Kernel
     | Some (`String "debian") -> download fields Debian
     | Some (`String "disk") -> simple Disk
     | Some (`String "worker") -> simple Worker
     | Some (`String "image") -> simple Image
     | Some (`String "identity") -> simple Identity
     | Some (`String "idle") -> simple Idle
     | Some (`String "updating") -> simple Updating
     | Some (`String "guest") -> simple Guest
     | Some _ | None -> None)
  | _ | exception Yojson.Json_error _ -> None
;;

(* The final installer-owned summary is suitable for the server log.
   Nested command output, terminal prompts and credentials stay private. *)
let failure_detail stderr =
  let fallback = "worker helper did not complete the check" in
  let text = String.trim stderr in
  let start = match String.rindex_opt text '\n' with None -> 0 | Some pos -> pos + 1 in
  let length = String.length text - start in
  if length > 512 then fallback
  else
    let last = String.sub text start length in
    if String.starts_with ~prefix:"worker setup failed" last
       || String.starts_with ~prefix:"worker setup timed out" last
    then String.escaped last
    else fallback
;;

let helper_environment () =
  let env = Env_keeper_scrub.filter_environment (Unix.environment ()) in
  (* Use the same instance registry as the host CLI, even when the
     operator keeps Lima disks on a separate volume. *)
  match Sys.getenv_opt "LIMA_HOME" with
  | None -> env
  | Some dir -> Array.append [| "LIMA_HOME=" ^ dir |] env
;;

type terminal_exit = Shell_closed | Guest_time_limit

let with_terminal ~base_path ~(selection : Pool.selection) ~worker ~keeper ~generation use =
  let purpose = Pool.Terminal
      { worker; keeper; generation; record = selection.worker_record; internet = Pool.internet selection } in
  Pool.with_command ~base_path ~expected_port:(Pool.expected_port selection) purpose (fun argv ->
    match Process_eio.with_stdio ~env:(helper_environment ()) ~on_stderr_chunk:ignore
            ~on_stdout_tail:ignore argv use with
    | Ok ((), Unix.WEXITED 0) -> Ok Shell_closed
    | Ok ((), Unix.WEXITED 124) -> Ok Guest_time_limit
    | Ok ((), (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _)) | Error _ ->
      Error "the selected workspace terminal was not available")
;;

let invoke ~base_path ~expected_port purpose ?(stdin_content = "") ?timeout_sec ~line () =
  (* Read the event stream, not the bounded preview or human stderr. *)
  let pending = Buffer.create 256 in
  let on_stdout_chunk chunk =
    let rec append start =
      match String.index_from_opt chunk start '\n' with
      | None -> Buffer.add_substring pending chunk start (String.length chunk - start)
      | Some stop ->
        Buffer.add_substring pending chunk start (stop - start);
        let value = Buffer.contents pending in
        Buffer.clear pending;
        line value;
        append (stop + 1)
    in
    append 0
  in
  Pool.with_command ~base_path ~expected_port purpose (fun argv ->
    let env = helper_environment () in
    match Process_eio.run_argv_observed ~env ~stdin_content ~fallback_policy:Eio_only
            ~on_stdout_chunk ?timeout_sec argv with
    | Ok (Child_status (Unix.WEXITED 0), _, _) when Buffer.length pending = 0 -> Ok ()
    | Ok (Child_status (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, stderr) ->
      Error (failure_detail stderr)
    | Ok (Deadline_expired _, _, _) -> Error "worker inspection timed out"
    | Ok (Runner_failed, _, _) | Error _ -> Error "worker helper could not run")
;;

let inspect ~base_path ~(selection : Pool.selection) =
  let expected_port = Pool.expected_port selection in
  let local (ep : Pool.local_endpoint) =
    `Assoc [ "endpoint", `String ep.name; "user", `String ep.user
           ; "port", `Int ep.port; "pin", `String ep.pin ]
  in
  let managed =
    match selection.pool with
    | Runtime_config_text.Operator_pool _ -> false
    | No_pool | Managed_pool _ -> true
  in
  let stdin_content =
    Yojson.Safe.to_string
      (`Assoc [ "managed", `Bool managed; "local", `List (List.map local selection.local_endpoints) ])
  in
  let view = ref None in
  let line text = view := Some text in
  (* A non-mutating SSH inspection has no reason to wait on a wedged limactl. *)
  let* () = invoke ~base_path ~expected_port Inspect ~stdin_content ~timeout_sec:30. ~line () in
  match !view with
  | None -> Error "worker inspection returned no data"
  | Some text ->
    (match Yojson.Safe.from_string text with
     | `Assoc _ as report ->
       Ok (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         Server_workspace_requests.project ~base_path ~endpoint:selection.managed_endpoint report))
     | _ | exception Yojson.Json_error _ -> Error "worker inspection returned invalid data")
;;

let prepare ~task ~base_path ~(selection : Pool.selection) ~update =
  let expected_port = Pool.expected_port selection in
  let final = ref None in
  let line text =
    match parse_progress text with
    | Some next -> final := None; update next
    | None -> final := Some text
  in
  let* () = invoke ~base_path ~expected_port (Console (task, selection.worker_record)) ~line () in
  match !final with
  | Some text -> Pool.receipt text
  | None -> Error "missing guest receipt"
;;
