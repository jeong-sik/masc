open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

let native_claims_directory = "native-claims"
let native_claim_root store = Filename.concat (Lane_addon_store.root store) native_claims_directory
(* Every directory under [native_claim_root] is one installation's claim
   slot, named by the digest of the installation id. *)
let native_claim_directory store ~id =
  Filename.concat (native_claim_root store) (Lane_addon_store.digest id)
let is_installation_slot name = Result.is_ok (Agent_core_sha256.of_hex name)
let native_directories store installation_id =
  [native_claim_directory store ~id:installation_id]
let native_result result = Result.map_error (fun error ->
  Lifecycle.Cleanup_unconfirmed (Native_addon_lease.error_to_string error)) result
(* Where a released browser allocation's files for the Keeper go, one folder
   per instance. The host never removes them. *)
let kept_files_dirname = "kept-files"
let native_kept_root store = Filename.concat (Lane_addon_store.root store) kept_files_dirname
type browser_cleanup = admission:Native_addon_lease.t -> directory:string -> kept_root:string ->
  (Browser_addon_socket.cleanup_result, string) result
let browser_cleanup_key : browser_cleanup Eio.Fiber.key = Eio.Fiber.create_key ()
let native_settlement ~store claim =
  let cleanup = Option.value ~default:Browser_addon_socket.cleanup (Eio.Fiber.get browser_cleanup_key) in
  let* status = Lane_addon_instance.offload (fun () -> Native_addon_lease.status claim) |> native_result in
  match status with
  | Native_addon_lease.Settled ->
      (match Native_addon_lease.directories claim with
       | directory::_ ->
           let* result = Lane_addon_instance.offload (fun () -> cleanup ~admission:claim ~directory
               ~kept_root:(native_kept_root store))
             |> Result.map_error (fun detail -> Lifecycle.Cleanup_unconfirmed detail) in
           (match result with
            | Browser_addon_socket.Cleanup_kept {directory;files} ->
                Log.Misc.warn "Lane Add-on instance %s left %d file(s) for the Keeper; they were \
                  moved to %s and its allocation was released" (Native_addon_lease.instance_id claim) files directory
            | Cleanup_released | Cleanup_retained -> ());
           Ok (match result with
             | Browser_addon_socket.Cleanup_released | Cleanup_kept _ -> Browser_addon_socket.Allocation_released
             | Cleanup_retained -> Allocation_retained)
       | [] -> Error (Lifecycle.Cleanup_unconfirmed "native claim has no host slot"))
  | Awaiting_exec | Live _ | Cleanup_pending _ ->
      Error (Lifecycle.Cleanup_unconfirmed "native claim has not settled")
(* For the callers that only need the claim settled: a retained allocation is
   settled as well, and it is never removed by them. *)
let native_settled ~store claim =
  Result.map (fun (_ : Browser_addon_socket.settlement) -> ()) (native_settlement ~store claim)
(* An allocation the operator retained is never reported as released, even
   when the binding still says Failed because its own write did not land. *)
let native_release ~installation_id ~instance_id = function
  | Browser_addon_socket.Allocation_released -> Lifecycle.Native_released {installation_id;instance_id}
  | Allocation_retained -> Lifecycle.Native_retained {installation_id;instance_id}
let native_recover ~store ~installation_id ~instance_id =
  let* claim = Lane_addon_instance.offload (fun () -> Native_addon_lease.reopen
    ~directories:(native_directories store installation_id) ~instance_id) |> native_result in
  let* () = Lane_addon_instance.offload (fun () -> Native_addon_lease.request_termination claim) |> native_result in
  let* settlement = native_settlement ~store claim in
  Ok (native_release ~installation_id ~instance_id settlement)
(* What the host still confirms before the operator takes an instance's
   resources over: the admission is Settled (its process and process group are
   gone), each browser child claim is already Settled, and the allocation keeps
   its recorded identity. Nothing here retires a claim or signals a process. *)
let native_retain ~store ~installation_id ~instance_id =
  let refused detail = Error (Browser_addon_socket.Retain_refused detail) in
  let lease result = Result.map_error (fun error ->
    Browser_addon_socket.Retain_refused (Native_addon_lease.error_to_string error)) result in
  let* claim = Lane_addon_instance.offload (fun () -> Native_addon_lease.reopen
    ~directories:(native_directories store installation_id) ~instance_id) |> lease in
  let* status = Lane_addon_instance.offload (fun () -> Native_addon_lease.status claim) |> lease in
  match status, Native_addon_lease.directories claim with
  | Native_addon_lease.Settled, directory::_ ->
      let* settlement = Lane_addon_instance.offload (fun () -> Browser_addon_socket.retain ~admission:claim ~directory) in
      Ok (native_release ~installation_id ~instance_id settlement)
  | Native_addon_lease.Settled, [] -> refused "native claim has no host slot"
  | (Native_addon_lease.Awaiting_exec | Live _ | Cleanup_pending _), _ ->
      refused "native claim has not settled; its process or process group may still run"
let native_claim_root_requirement =
  {Resource_requirement.kind=Unix.S_DIR;owner=Effective_user;mode=Clear 0o077;links=Any_count}
let prepare_native ~store ~installation_id ~instance_id ~cleanup_context ~is_live_instance =
  let* () = Lane_addon_instance.offload (fun () ->
    try
      let root = native_claim_root store in
      (try Unix.mkdir root 0o700 with Unix.Unix_error (Unix.EEXIST,_,_) -> ());
      let stat = Unix.lstat root in
      Resource_requirement.check ~label:"native claim root" native_claim_root_requirement ~path:root stat
      |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail)
    with (Unix.Unix_error _ | Sys_error _) as exn -> Error (Lifecycle.Worker_failed (Printexc.to_string exn))) in
  let directories = native_directories store installation_id in
  let* old = Lane_addon_instance.offload (fun () ->
    match directories with
    | [directory] -> (match Unix.lstat directory with
        | _ -> Native_addon_lease.recover_preparation ~directory |> Result.map (function
            | Native_addon_lease.Unpublished -> None
            | Current claim -> Some claim)
        | exception Unix.Unix_error (Unix.ENOENT,_,_) -> Ok None)
    | [] | _::_::_ -> Error (Native_addon_lease.Invalid_claim "native installation must have one host-selected slot"))
    |> native_result in
  let* () = match old with
    | None -> Ok ()
    | Some claim ->
        if is_live_instance (Native_addon_lease.instance_id claim) then
          Error (Lifecycle.Worker_failed "native installation still belongs to a live incarnation")
        else
          (* This also recovers an orphan reservation if the server stopped
             between preparing it and saving its binding. Never re-admit it. *)
          let* () = Lane_addon_instance.offload (fun () -> Native_addon_lease.request_termination claim) |> native_result in
          native_settled ~store claim in
  Lane_addon_instance.offload (fun () -> Native_addon_lease.prepare ~directories ~instance_id ~cleanup_context) |> native_result
(* The executable the worker starts from: its command's first word, found as
   [command_lookup] says (RFC server-carries-its-machine-addon-packages 3.4). *)
let native_package_ready ~command_lookup (package : package) =
  let* () = match package.model_access with
    | Model_disabled -> Ok ()
    | Host_sampling -> Error "native observation sampling is not connected to the host broker" in
  let* _launcher = Native_addon_program.(locate Launcher) in
  let* () = match Eio_context.get_clock_opt (),Fs_compat.get_fs_opt () with
    | Some _,Some _ -> Ok ()
    | None,_ | _,None -> Error "native Add-ons require the server Eio clock and filesystem" in
  match package.command with
  | [] -> Error "native Add-on command is empty"
  | command::_ ->
      Native_addon_program.executable ~package_directory:package.directory command_lookup command
