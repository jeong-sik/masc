(** The temporary files and folders of the programs that masc starts.

    The temporary folder is not masc's alone: the commands of a Codex Keeper
    with every built-in tool write in it. There such a command may read a
    sign-in, change what a program is about to read, or put a link where
    masc or a program it started is about to write. So what masc makes for a
    program lies in {!private_dir}, in a folder this process made for itself.

    A client reads instructions and settings from its cwd and HOME, and some
    read the folders above. The folder of the process is an empty repository
    ({!Runtime_empty_repository}), so a client that walks up reads nothing of
    what lies above it.

    A file or folder must not outlive the process that made it. Its maker
    removes it when the work ends. A process that is killed cannot, and the
    folder a process made for itself stays when it ends, so its name holds the
    process id, and the next server's startup sweep removes the folders of a
    process that is gone. The names are written and read here alone. *)

val private_dir : unit -> (string, string) result
(** [masc-<user id>] in the temporary folder, for every masc process of this
    user, made [0700] when it is missing. Its real path. [Error] names it when
    it is a link, no folder or another user's. *)

val private_dirs : unit -> (string list, string) result
(** {!private_dir}, and the one in [/tmp] that a masc program of this user takes
    when it has no [TMPDIR]: a command of a Keeper may write in [/tmp] too. The
    second is not in the list when it is not this user's or cannot be made. A
    masc program with another [TMPDIR] than this process has its folder where
    this process does not know it. [Error] as {!private_dir}. *)

val private_dir_in : string -> string
(** Where {!private_dir} lies in this temporary folder: the folder itself when
    it is one. Nothing is made or checked. *)

val environment : string array -> (string array, string) result
(** These variables with {!private_dir} as the temporary folder, for a program
    that names its temporary files itself. What it keeps there for a person
    stays: the startup sweep removes only what {!temp_dir} made. A browser does
    not get it, because it puts a socket in the temporary folder and the path
    would be too long. [Error] as {!private_dir}. *)

val temp_dir : unit -> string
(** The folder this process made for itself, made again when it is gone. It is
    the [~temp_dir] of [Filename.temp_file] and [Filename.open_temp_file] for
    a file a program reads or writes. Raises [Sys_error] when there is no
    {!private_dir} or the folder cannot be made. *)

val create : purpose:string -> string
(** Make an empty [0700] folder in {!temp_dir}. [purpose] is for a person who
    reads the name. Raises [Sys_error] as [Filename.temp_dir] does, and as
    {!temp_dir} does. *)

val owner : string -> int option
(** The process that made the folder of this name in {!private_dir} for
    itself, or [None] for a name this module does not write. *)
