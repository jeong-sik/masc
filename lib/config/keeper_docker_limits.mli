(** Only the Keeper TOML owns overrides. An absent field follows updates
    to that setting in the workspace. *)
type memory = private string
type tmpfs_size = private string
type pids_limit = private int
type nofile_limit = private int

val memory_of_string : string -> (memory, string) result
val tmpfs_size_of_string : string -> (tmpfs_size, string) result
val pids_limit_of_int : int -> (pids_limit, string) result
val nofile_limit_of_int : int -> (nofile_limit, string) result

type t =
  { memory : memory option
  ; pids_limit : pids_limit option
  ; nofile_limit : nofile_limit option
  ; tmpfs_size : tmpfs_size option
  }

val inherited : t

type effective =
  { memory_arg : string
  ; max_pids : int
  ; max_open_files : int
  ; tmpfs_size_arg : string
  }

val resolve : t -> effective
(** Resolve only missing settings from the workspace, at launch or for a
    configuration view. A running container keeps its original values. *)
