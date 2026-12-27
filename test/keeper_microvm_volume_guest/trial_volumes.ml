(* Only a successful create in this invocation confers permission to mount or
   delete. The live test takes an image name, never an existing volume name. *)
module Vm = Masc.Keeper_sandbox_microvm
module Probe = Masc.Keeper_sandbox_microvm_volume_probe
module Inventory = Masc.Keeper_microvm_guest_inventory
module Backend = Masc.Keeper_microvm_backend
module Helper = Masc.Keeper_sandbox_microvm_volume_copy
module Marker = Masc.Keeper_sandbox_microvm_volume_claim_scripts
module Record = Masc.Keeper_microvm_volume_record

let ok = function Ok value -> value | Error detail -> Alcotest.fail detail
let timeout_sec = 120.
let size = string_of_int (256 * 1024 * 1024)
let at = "2026-12-26T00:00:00Z"

(* Reporting a failed cleanup must not hide the operation which failed first. *)
let with_cleanup ~finally work =
  match work () with
  | result -> finally (); result
  | exception cause ->
    let trace = Printexc.get_raw_backtrace () in
    (match finally () with
     | () -> Printexc.raise_with_backtrace cause trace
     | exception cleanup ->
       let cleanup_trace = Printexc.get_raw_backtrace () in
       raise (Eio.Exn.Multiple [ cause, trace; cleanup, cleanup_trace ]))
;;

let require_success operation = function
  | Unix.WEXITED 0, _, _ -> ()
  | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, detail ->
    Alcotest.failf "%s failed: %s" operation detail
;;

type storage = Folders of string | Apple

type t =
  { keeper_name : string
  ; storage : storage
  ; base_path : string
  ; image : string
  ; source : string
  ; copy : string
  ; other : string
  ; mutable created : string list
  }

let names t = [ t.source; t.copy; t.other ]

let plan ~base_path ~second ~keeper_name ~image ~storage =
  { keeper_name
  ; storage
  ; base_path
  ; image
  ; source = ok (Vm.work_volume_name ~keeper_name)
  ; copy = ok (Vm.copy_work_volume_name ~keeper_name ~base_path ~number:1)
  ; other = ok (Vm.scoped_work_volume_name ~keeper_name ~base_path:second)
  ; created = []
  }
;;

let command t action ~timeout_sec argv =
  match t.storage with
  | Apple -> Process_eio.run_argv_with_status_split ~timeout_sec argv
  | Folders root -> Trial_folders.run root action ~timeout_sec argv
;;

let listed t () =
  ok (Probe.list_apple_volumes ~run:(command t Trial_folders.List_volumes) ~timeout_sec)
;;
let owned t volume = List.mem volume t.created

let reserve t ~listed =
  let volumes = names t in
  List.sort_uniq String.compare volumes = List.sort String.compare volumes
  && not (List.exists (fun name -> List.mem name listed) volumes)
;;

let create t ~list ~exec volume_name =
  if not (List.mem volume_name (names t)) || owned t volume_name || List.mem volume_name (list ())
  then Error ("refusing to create or adopt " ^ volume_name)
  else (
    match exec ~timeout_sec (Vm.apple_volume_create_argv ~volume_name ~size) with
    | (Unix.WEXITED 0, _, _) as result ->
      t.created <- volume_name :: t.created;
      Ok result
    | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, detail ->
      (* A timeout followed by a positive listing cannot prove who created it. *)
      Error (Printf.sprintf "creation of %s not confirmed: %s" volume_name detail))
;;

let removable t ~allow argv =
  List.find_opt
    (fun volume_name ->
      List.mem volume_name allow && argv = Vm.apple_volume_delete_argv ~volume_name)
    t.created
;;

let require_absent t guest_name =
  match t.storage with
  | Folders _ -> ()
  | Apple ->
    (match Inventory.read ~backend:Backend.Apple_container ~guest_name ~timeout_sec with
     | Ok Inventory.Absent -> ()
     | Ok Inventory.Present -> Alcotest.failf "guest %s already exists" guest_name
     | Error error -> Alcotest.fail (Inventory.error_message error))
;;

let require_owned t volume =
  if not (owned t volume && List.mem volume (listed t ()))
  then Alcotest.failf "refusing a mount without a confirmed test volume: %s" volume
;;

let create_new t name =
  create t ~list:(listed t) ~exec:(command t (Trial_folders.Create (name, size))) name
;;

let run ?leaving_at t ~allow ~timeout_sec argv =
  let { keeper_name; base_path; image; source = volume_name; copy; _ } = t in
  let claimant = Record.workspace_of ~base_path in
  let helper = Helper.helper_name ~base_path ~keeper_name in
  let exec action = command t action ~timeout_sec argv in
  match removable t ~allow argv with
  | Some name ->
    let result = exec (Trial_folders.Delete name) in
    (* The product checks the resulting inventory. Even a lost reply retires
       our permission, so cleanup cannot retry against a replacement. *)
    t.created <- List.filter (fun volume -> not (String.equal volume name)) t.created;
    result
  | None ->
    if argv = Vm.apple_volume_list_argv () then exec Trial_folders.List_volumes
    else if argv = Vm.apple_container_list_argv () then exec Trial_folders.List_guests
    else if argv = Vm.delete_force_argv_for Backend.Apple_container ~container_name:helper
    then (
      (* The helper runs synchronously with --rm. Never stop an existing guest. *)
      require_absent t helper;
      Unix.WEXITED 1, "", "no helper to stop")
    else if argv = Vm.apple_volume_create_argv ~volume_name:copy ~size
    then ok (create_new t copy)
    else if argv = Vm.apple_volume_inspect_argv ~volume_name:copy
    then (
      require_owned t copy;
      exec (Trial_folders.Inspect copy))
    else (
      let allowed =
        [ Vm.apple_volume_inspect_argv ~volume_name, Trial_folders.Inspect volume_name
        ; Marker.apple_volume_workspaces_read_argv ~keeper_name ~volume_name ~image
          , Trial_folders.Claim (volume_name, Marker.volume_workspaces_read_script_with)
        ; Marker.apple_volume_claim_add_argv ~keeper_name ~volume_name ~image ~claimant
          , Trial_folders.Claim (volume_name, Marker.volume_claim_add_script_with)
        ]
        @ (match leaving_at with
           | None -> []
           | Some at ->
             [ Marker.apple_volume_leave_argv ~keeper_name ~volume_name ~image ~claimant
                 ~reason:(Record.answer_to_string Record.Copy) ~at,
               Trial_folders.Claim (volume_name, Marker.volume_leave_script_with) ])
      in
      match List.assoc_opt argv allowed, argv with
      | Some action, _ -> require_owned t volume_name; exec action
      | None, [ "du"; "-k"; _ ] -> exec (Trial_folders.Usage t.created)
      | None, _ -> Alcotest.fail "unexpected command in the volume trial")
;;

let copy_helper t argv =
  let { keeper_name; base_path; source; copy; image; _ } = t in
  if argv <> Helper.apple_volume_copy_argv ~base_path ~keeper_name ~source ~copy ~image
  then Alcotest.fail "unexpected copy helper";
  require_owned t source;
  require_owned t copy;
  require_absent t (Helper.helper_name ~base_path ~keeper_name);
  command t (Trial_folders.Copy_to (source, copy)) ~timeout_sec argv
;;

(* Keeper exec uses the launching user's uid:gid. Only preparing a new work
   directory needs chown. All Keeper reads and writes have no capabilities. *)
type operation = Prepare | Leave_partial | Read of string | Write of string

let keeper_identity () = Printf.sprintf "%d:%d" (Unix.getuid ()) (Unix.getgid ())

let guest t ~volume operation =
  require_owned t volume;
  let keeper = keeper_identity () in
  let user, extra, mode, script =
    match operation with
    | Prepare ->
      "0", [ "--cap-add"; "CAP_CHOWN" ], "",
      "mkdir -m 700 work\nchown " ^ keeper ^ " work\nprintf retained > .masc-volume-notes\nchmod 644 .masc-volume-notes"
    | Leave_partial -> "0", [], "", "printf partial > unfinished"
    | Read script -> keeper, [], ":ro", script
    | Write script -> keeper, [], "", script
  in
  let argv =
    Masc.Keeper_sandbox_microvm_base.command_argv_for Backend.Apple_container
    @ [ "run"; "--rm"; "--user"; user; "--cap-drop"; "ALL" ] @ extra
    @ [ "--network"; "none"; "--read-only"; "--entrypoint"; "/bin/sh"
      ; "--volume"; volume ^ ":/trial" ^ mode
      ; t.image; "-eu"; "-c"; "cd /trial\n" ^ script ]
  in
  require_success ("guest on " ^ volume)
    (command t (Trial_folders.In_volume (volume, script)) ~timeout_sec argv)
;;

let with_volumes t use =
  (match t.storage with
   | Apple -> ok (Vm.image_present_for Backend.Apple_container ~name:None ~image:t.image ~timeout_sec)
   | Folders _ -> ());
  if not (reserve t ~listed:(listed t ())) then Alcotest.fail "test volume collision";
  let cleanup () =
    let volume_names = t.created in
    ok (Vm.remove_apple_volumes_by_names ~run:(run t ~allow:volume_names) ~timeout_sec ~volume_names);
    if not (reserve t ~listed:(listed t ())) then Alcotest.fail "test volumes remain"
  in
  with_cleanup ~finally:cleanup (fun () ->
    List.iter
      (fun name -> ignore (ok (create_new t name)))
      [ t.source; t.other ];
    use ())
;;
