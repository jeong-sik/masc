type t =
  { mutex : Stdlib.Mutex.t
  ; pending : unit Eio.Stream.t
  }

let create () = { mutex = Stdlib.Mutex.create (); pending = Eio.Stream.create 1 }

(* The check and the add are one step, so the add never finds the stream full
   and never waits. *)
let announce t =
  Stdlib.Mutex.protect t.mutex (fun () ->
    if Eio.Stream.is_empty t.pending then Eio.Stream.add t.pending ())
;;

let await t = Eio.Stream.take t.pending
let clear t = ignore (Eio.Stream.take_nonblocking t.pending : unit option)
