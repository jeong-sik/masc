(* See keeper_ssh_machine_shims.mli for the contract. *)

module Shim = Keeper_sandbox_microvm
open Result.Syntax

type kept =
  | No_own_shim of string
  | Shim_unread of string
  | Config_unread of string
  | Config_refused of string
  | Not_the_same_cpu of
      { folder : string
      ; server : string
      }
  | Not_written of string

type outcome =
  | Already_own
  | Placed
  | Kept of kept

type placement =
  { folder : string
  ; outcome : outcome
  }

let kept_to_string = function
  | No_own_shim detail -> "this server has no shim of its own to give: " ^ detail
  | Shim_unread detail -> "its shim could not be read: " ^ detail
  | Config_unread detail -> "its config could not be read: " ^ detail
  | Config_refused detail -> "the new shim refuses its config: " ^ detail
  | Not_the_same_cpu { folder; server } ->
    Printf.sprintf "its shim is built for %s and this server's is for %s" folder server
  | Not_written detail -> "the new shim could not be written: " ^ detail
;;

(* The CPU a program is built for: [e_machine], 16 bits at offset 18 of the ELF
   header. The two CPUs the shim is built for are little-endian. *)
let elf_magic = "\x7fELF"
let elf_machine_offset = 18
let elf_header_bytes = elf_machine_offset + 2
let elf_machine_amd64 = 62
let elf_machine_arm64 = 183

let elf_machine program =
  if String.starts_with ~prefix:elf_magic program
     && String.length program >= elf_header_bytes
  then Some (String.get_uint16_le program elf_machine_offset)
  else None
;;

let linux_arch machine =
  if machine = elf_machine_amd64 then Some "amd64"
  else if machine = elf_machine_arm64 then Some "arm64"
  else None
;;

let built_for = function
  | None -> "something that is not an ELF program"
  | Some machine ->
    (match linux_arch machine with
     | Some arch -> "linux " ^ arch
     | None -> Printf.sprintf "ELF machine %d" machine)
;;

let read path =
  match In_channel.with_open_bin path In_channel.input_all with
  | contents -> Ok contents
  | exception Sys_error detail -> Error detail
;;

let is_own source =
  match source, Source_identity.current with
  | Source_identity.Declared shim, Some server -> Source_identity.equal shim server
  | Source_identity.Declared _, None
  | (Source_identity.Undeclared | Source_identity.Several _), (Some _ | None) -> false
;;

(* The shim the installer left with this server, as bytes that were checked. *)
let own_shim ~base_path =
  let dir = Config_dir_resolver.microvm_shim_dir ~base_path in
  match Shim.read_shim ~dir with
  | Error detail -> Error (No_own_shim detail)
  | Ok (bytes, inspection) ->
    if is_own inspection.source
    then Ok bytes
    else
      Error
        (No_own_shim
           (Printf.sprintf "%s was not built from this server's source"
              (Filename.concat dir Shim.shim_binary_name)))
;;

(* Every login account on the machine runs the file. *)
let shim_mode = 0o755
let runs_for_every_account = 0o555

let write path bytes =
  match
    Fs_compat.write_file_atomic_strict_staged_blocking path ~write:(fun channel ->
      output_string channel bytes;
      Unix.fchmod (Unix.descr_of_out_channel channel) shim_mode)
  with
  (* After the rename the new shim is in place, and the next start would put
     back one that a power loss took. *)
  | Ok () | Error { Fs_compat.stage = Fs_compat.After_rename; _ } -> Ok ()
  | Error ({ Fs_compat.stage = Fs_compat.Before_rename; _ } as failure) ->
    Error (Not_written (Fs_compat.atomic_replace_failure_to_string failure))
;;

(* The folder's shim is compared with the file this server would put there. A
   copy made by hand can name this server's source and still be cut short,
   closed to the accounts that run it, or built for this host. The source alone
   decides only where the server has no file for that machine. *)
let place_over ~own dir ~path ~mode =
  let* installed = read path |> Result.map_error (fun detail -> Shim_unread detail) in
  let same_source = is_own (Source_identity.scan installed) in
  match Lazy.force own with
  | Error _ when same_source -> Ok Already_own
  | Error kept -> Error kept
  | Ok own ->
    (match elf_machine installed, elf_machine own with
     | Some folder, Some server when Int.equal folder server ->
       if String.equal installed own
          && mode land runs_for_every_account = runs_for_every_account
       then Ok Already_own
       else
         let* config =
           read (Filename.concat dir Shim.shim_config_name)
           |> Result.map_error (fun detail -> Config_unread detail)
         in
         let* (_ : Exec_shim_config.t) =
           Exec_shim_config.parse config
           |> Result.map_error (fun detail -> Config_refused detail)
         in
         let* () = write path own in
         Ok Placed
     | Some _, (Some _ | None) when same_source -> Ok Already_own
     | folder, server ->
       Error (Not_the_same_cpu { folder = built_for folder; server = built_for server }))
;;

(* [None] for a name under [.masc/ssh] that is no machine's folder. *)
let place_in ~own dir =
  let path = Filename.concat dir Shim.shim_binary_name in
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; st_perm = mode; _ } ->
    Some
      (match place_over ~own dir ~path ~mode with
       | Ok outcome -> outcome
       | Error kept -> Kept kept)
  | { Unix.st_kind =
        ( Unix.S_DIR
        | Unix.S_CHR
        | Unix.S_BLK
        | Unix.S_LNK
        | Unix.S_FIFO
        | Unix.S_SOCK )
    ; _
    } -> None
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> None
  | exception Unix.Unix_error (error, _, _) ->
    Some (Kept (Shim_unread (Unix.error_message error)))
;;

(* No [.masc/ssh] is a workspace without SSH machines. *)
let entries root =
  match Sys.readdir root with
  | names -> Ok (List.sort String.compare (Array.to_list names))
  | exception Sys_error detail -> if Sys.file_exists root then Error detail else Ok []
;;

let place_in_all ~base_path =
  let root = Filename.concat base_path Exec_ssh_endpoint.credentials_dir in
  let own = lazy (own_shim ~base_path) in
  entries root
  |> Result.map
       (List.filter_map (fun folder ->
          place_in ~own (Filename.concat root folder)
          |> Option.map (fun outcome -> { folder; outcome })))
;;

let last : (string * placement list) list Atomic.t = Atomic.make []

let placements ~base_path =
  Option.value (List.assoc_opt base_path (Atomic.get last)) ~default:[]
;;

let log_placement { folder; outcome } =
  match outcome with
  | Already_own -> ()
  | Placed ->
    Log.Keeper.info "ssh machine shim placed folder=%s source=%s" folder
      (Option.fold ~none:"not known" ~some:Source_identity.to_string Source_identity.current)
  | Kept kept ->
    Log.Keeper.warn
      "ssh machine shim not placed folder=%s: %s. The machine keeps the shim it has"
      folder (kept_to_string kept)
;;

let place ~base_path =
  match
    Eio_guard.run_in_systhread ~label:"ssh-machine-shims" (fun () -> place_in_all ~base_path)
  with
  | Error detail ->
    Log.Keeper.warn
      "ssh machine shim not placed in any folder: %s. Every machine keeps the shim it has" detail
  | Ok placed ->
    Lockfree_atomic.update last (fun known ->
      (base_path, placed) :: List.remove_assoc base_path known);
    List.iter log_placement placed
;;
