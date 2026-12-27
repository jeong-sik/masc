module Workspace = Env_config_sandbox.Hardening

type memory = string
type tmpfs_size = string
type pids_limit = int
type nofile_limit = int

(* Docker transports these limits as signed 64-bit byte counts. *)
let max_mib = Int64.div Int64.max_int 1_048_576L
let min_memory_mib = 6

let size ~minimum raw =
  match Keeper_guest_quantity.mebibytes_of_string raw with
  | Error detail -> Error detail
  | Ok mib when mib < minimum ->
    Error (Printf.sprintf "expected at least %dm, got %S" minimum raw)
  | Ok mib when Int64.compare (Int64.of_int mib) max_mib > 0 ->
    Error (Printf.sprintf "%S exceeds the Docker byte range" raw)
  | Ok mib ->
    if mib mod 1024 = 0 then Ok (Printf.sprintf "%dg" (mib / 1024))
    else Ok (Printf.sprintf "%dm" mib)
;;

let memory_of_string = size ~minimum:min_memory_mib
let tmpfs_size_of_string = size ~minimum:1

let count ~minimum value =
  if value >= minimum then Ok value
  else Error (Printf.sprintf "expected a count of at least %d, got %d" minimum value)
;;

let pids_limit_of_int = count ~minimum:Workspace.min_pids_limit
let nofile_limit_of_int = count ~minimum:Workspace.min_nofile_limit

type t =
  { memory : memory option
  ; pids_limit : pids_limit option
  ; nofile_limit : nofile_limit option
  ; tmpfs_size : tmpfs_size option
  }

let inherited =
  { memory = None; pids_limit = None; nofile_limit = None; tmpfs_size = None }
;;

type effective =
  { memory_arg : string
  ; max_pids : int
  ; max_open_files : int
  ; tmpfs_size_arg : string
  }

let resolve t =
  let apply override read = match override with Some value -> value | None -> read () in
  { memory_arg = apply t.memory Workspace.memory
  ; max_pids = apply t.pids_limit Workspace.pids_limit
  ; max_open_files = apply t.nofile_limit Workspace.nofile_limit
  ; tmpfs_size_arg = apply t.tmpfs_size Workspace.tmpfs_size
  }
;;
