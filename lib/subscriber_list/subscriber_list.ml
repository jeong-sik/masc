(* A callback is boxed so that removal compares the addition, not the
   closure. *)
type 'callback entry = { callback : 'callback }
type 'callback t = 'callback entry list Atomic.t

let create () = Atomic.make []

let add t callback =
  let entry = { callback } in
  Lockfree_atomic.update t (fun entries -> entry :: entries);
  fun () -> Lockfree_atomic.update t (List.filter (fun current -> current != entry))
;;

let current t = List.map (fun entry -> entry.callback) (Atomic.get t)

(* A subscriber belongs to another lifecycle, so its cancellation is no more
   the owner's than its failure is: both are logged. The log is the last word
   here, so a log that raises is let go. *)
let report ?keeper_name ~name exn =
  match
    Log.Misc.warn ?keeper_name "a subscriber of %s raised: %s" name (Printexc.to_string exn)
  with
  | () -> ()
  | exception _ -> ()
;;

let notify ?keeper_name t ~name tell =
  List.iter
    (fun entry ->
       match tell entry.callback with
       | () -> ()
       | exception exn -> report ?keeper_name ~name exn)
    (Atomic.get t)
;;
