(** A temporary folder that must not outlive the server that made it.

    Its maker removes it when the work ends. A server that is killed cannot,
    so the folder's name holds the process id, and the next server's startup
    sweep removes the folder of a process that is gone. The name is written
    and read here alone: a folder made by {!create} is one the sweep knows. *)

val create : purpose:string -> string
(** Make an empty [0700] folder under the temporary folder. [purpose] is for a
    person who reads the name. Raises [Sys_error] as [Filename.temp_dir]
    does. *)

val owner : string -> int option
(** The process that made the folder of this name, or [None] for a name
    {!create} does not write. *)
