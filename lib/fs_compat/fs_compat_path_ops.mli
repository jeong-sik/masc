(** Path operations of [Fs_compat]: the optional loads, [file_size],
    [file_times_settled], the publish, exchange, rename and clone entry
    points, unlink and tree removal, subdirectory names, [realpath], and
    [mkdir_p]. [Fs_compat] includes this module. *)

val load_file_opt : string -> string option

module Optional_read_for_testing :
  sig
    val load_file_opt : before_read:(unit -> 'a) -> string -> string option
  end

type regular_file_read_error =
  | Not_a_regular_file of Unix.file_kind
  | Regular_file_unix_error of
      { error : Unix.error
      ; function_name : string
      ; argument : string
      }
  | Regular_file_unreadable of string

val regular_file_read_error_to_string : regular_file_read_error -> string

val load_regular_file_opt :
  string -> (string option, regular_file_read_error) result

val with_regular_file_opt :
  string -> (Unix.file_descr -> 'a) -> ('a option, regular_file_read_error) result
(** Read through a regular file with [use], or [Ok None] when the path is
    absent at open; otherwise as {!load_regular_file_opt}, with the same
    error. [use] must not close the descriptor: it is closed afterwards, also
    when [use] raises, and what [use] raises is re-raised. Open, [use] and
    close are one blocking job, as in {!load_file_opt}. *)

val file_size : string -> int option

val file_times_settled : now:float -> mtime:float -> ctime:float -> bool

val exchange_paths : string -> string -> unit

val rename_noreplace : string -> string -> unit

val clone_file : string -> string -> unit

val rename : string -> string -> unit

val rename_if_exists : src:string -> dst:string -> bool

val unlink_if_exists : string -> bool

val remove_tree : string -> unit

val subdirectory_names : string -> string list

val realpath : string -> string

val realpath_lenient : string -> string

val same_path : string -> string -> bool

val mkdir_p : string -> unit
