type teller =
  | Nobody
  | Somebody of unit Eio.Promise.u list (* resolved when they stop *)

type 'notice t =
  { lock : Stdlib.Mutex.t
  ; queued : 'notice Queue.t
  ; mutable teller : teller
  ; tell : 'notice -> unit
  }

let create ~tell =
  { lock = Stdlib.Mutex.create (); queued = Queue.create (); teller = Nobody; tell }
;;

let step t change =
  Stdlib.Mutex.protect t.lock (fun () ->
    let notices, answer = change () in
    List.iter (fun notice -> Queue.add notice t.queued) notices;
    answer)
;;

let stop_locked t =
  match t.teller with
  | Nobody -> ()
  | Somebody waiting ->
    t.teller <- Nobody;
    List.iter (fun stopped -> Eio.Promise.resolve stopped ()) waiting
;;

let becomes_teller t =
  Stdlib.Mutex.protect t.lock (fun () ->
    match t.teller with
    | Somebody _ -> false
    | Nobody when Queue.is_empty t.queued -> false
    | Nobody ->
      t.teller <- Somebody [];
      true)
;;

(* Finding the line empty and stopping are one change: a notice queued after it
   finds nobody telling, and the fiber that queued it delivers. *)
let next t =
  Stdlib.Mutex.protect t.lock (fun () ->
    let notice = Queue.take_opt t.queued in
    if Option.is_none notice then stop_locked t;
    notice)
;;

let rec tell_all t =
  match next t with
  | None -> ()
  | Some notice ->
    (match t.tell notice with
     | () -> tell_all t
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       Stdlib.Mutex.protect t.lock (fun () -> stop_locked t);
       Printexc.raise_with_backtrace exn backtrace)
;;

let deliver t = if becomes_teller t then tell_all t

let rec settle t =
  deliver t;
  let stopped =
    Stdlib.Mutex.protect t.lock (fun () ->
      match t.teller with
      | Nobody -> None
      | Somebody waiting ->
        let promise, stopped = Eio.Promise.create () in
        t.teller <- Somebody (stopped :: waiting);
        Some promise)
  in
  match stopped, Fs_compat.execution_context () with
  | Some stopped, Fs_compat.Eio_fiber ->
    Eio.Promise.await stopped;
    settle t
  | Some _, Fs_compat.Non_eio | None, (Fs_compat.Eio_fiber | Fs_compat.Non_eio) -> ()
;;
