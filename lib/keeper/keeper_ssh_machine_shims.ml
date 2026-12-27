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
let elf_machine_amd64 = 62
let elf_machine_arm64 = 183

let built_for program =
  if String.starts_with ~prefix:elf_magic program
     && String.length program >= elf_machine_offset + 2
  then (
    let machine = String.get_uint16_le program elf_machine_offset in
    if machine = elf_machine_amd64
    then "linux amd64"
    else if machine = elf_machine_arm64
    then "linux arm64"
    else Printf.sprintf "ELF machine %d" machine)
  else "something that is not an ELF program"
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

let place_in ~own dir =
  let path = Filename.concat dir Shim.shim_binary_name in
  let placed =
    let* installed = read path |> Result.map_error (fun detail -> Shim_unread detail) in
    if is_own (Source_identity.scan installed)
    then Ok Already_own
    else
      let* own = Lazy.force own in
      let* config =
        read (Filename.concat dir Shim.shim_config_name)
        |> Result.map_error (fun detail -> Config_unread detail)
      in
      let* (_ : Exec_shim_config.t) =
        Exec_shim_config.parse config |> Result.map_error (fun detail -> Config_refused detail)
      in
      let folder = built_for installed and server = built_for own in
      let* () =
        if String.equal folder server then Ok () else Error (Not_the_same_cpu { folder; server })
      in
      let* () = write path own in
      Ok Placed
  in
  match placed with
  | Ok outcome -> outcome
  | Error kept -> Kept kept
;;

let holds_shim dir =
  match (Unix.lstat (Filename.concat dir Shim.shim_binary_name)).Unix.st_kind with
  | Unix.S_REG -> true
  | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> false
  | exception Unix.Unix_error _ -> false
;;

(* No [.masc/ssh] is a workspace without SSH machines. *)
let entries root =
  match Sys.readdir root with
  | names -> List.sort String.compare (Array.to_list names)
  | exception Sys_error _ -> []
;;

let place_in_all ~base_path =
  let root = Filename.concat base_path Exec_ssh_endpoint.credentials_dir in
  let own = lazy (own_shim ~base_path) in
  entries root
  |> List.filter (fun folder -> holds_shim (Filename.concat root folder))
  |> List.map (fun folder ->
    { folder; outcome = place_in ~own (Filename.concat root folder) })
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
  let placed =
    Eio_guard.run_in_systhread ~label:"ssh-machine-shims" (fun () -> place_in_all ~base_path)
  in
  Lockfree_atomic.update last (fun known ->
    (base_path, placed) :: List.remove_assoc base_path known);
  List.iter log_placement placed
;;
