(** The workspace of a test that starts Keeper processes.

    A Keeper process outlives the server that started it, and so also a test
    that is interrupted. *)

val create : prefix:string -> string
(** A new directory under the temporary one. When this process ends, however it
    ends, every process with the directory in its command line is killed and the
    directory is removed. Nothing is left to do for the test. *)
