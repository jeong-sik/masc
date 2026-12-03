type 'a t = {
  queue : 'a Queue.t;
  lock : Mutex.t;
  wake_read : Unix.file_descr;
  wake_write : Unix.file_descr;
}

let create () =
  let wake_read, wake_write = Unix.pipe ~cloexec:true () in
  Unix.set_nonblock wake_read;
  Unix.set_nonblock wake_write;
  { queue = Queue.create (); lock = Mutex.create (); wake_read; wake_write }

let wake_byte = Bytes.make 1 '!'
let drain_size = 256

let push t value =
  Mutex.protect t.lock (fun () -> Queue.push value t.queue);
  match Unix.single_write t.wake_write wake_byte 0 1 with
  | _ -> ()
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) ->
    (* The pipe is full of wake bytes the reader has not read yet. *)
    ()

let wake_fd t = t.wake_read

let rec drain_wake_bytes t buffer =
  match Unix.read t.wake_read buffer 0 drain_size with
  | 0 -> ()
  | _ -> drain_wake_bytes t buffer
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) -> ()

(* The bytes go first: a push after this point leaves a byte for the next
   wake, so no value waits without one. *)
let take_all t =
  drain_wake_bytes t (Bytes.create drain_size);
  Mutex.protect t.lock (fun () ->
      let values = List.of_seq (Queue.to_seq t.queue) in
      Queue.clear t.queue;
      values)

let close t =
  Unix.close t.wake_read;
  Unix.close t.wake_write
