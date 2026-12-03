(** Values handed from one domain to another (RFC-native-keeper-chat-clients
    D6 rule 2): a queue under a mutex, and one byte on a pipe for each
    push, so the reader waits on the pipe's file descriptor. The GTK side
    watches it with [GMain.Io], the Eio side with
    [Eio_unix.await_readable]; the spike carried 10,000 frames this way
    with no loss, duplicate or reorder. *)

type 'a t

val create : unit -> 'a t
(** Both ends of the pipe are non-blocking and close on exec. *)

val push : 'a t -> 'a -> unit
(** Never blocks: when the pipe is full the reader already has a byte to
    wake on, and the value is in the queue. *)

val wake_fd : 'a t -> Unix.file_descr
(** Readable when a push may have happened since the last [take_all]. *)

val take_all : 'a t -> 'a list
(** Every value pushed so far, oldest first, and the pending wake bytes.
    A wake with an empty queue is possible and harmless. *)

val close : 'a t -> unit
