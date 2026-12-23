(* A callback is boxed so that removal compares the addition, not the
   closure. *)
type 'callback entry = { callback : 'callback }

type 'callback t =
  { mutex : Stdlib.Mutex.t
  ; mutable entries : 'callback entry list
  }

let create () = { mutex = Stdlib.Mutex.create (); entries = [] }

let add t callback =
  let entry = { callback } in
  Stdlib.Mutex.protect t.mutex (fun () -> t.entries <- entry :: t.entries);
  fun () ->
    Stdlib.Mutex.protect t.mutex (fun () ->
      t.entries <- List.filter (fun current -> current != entry) t.entries)
;;

let current t =
  Stdlib.Mutex.protect t.mutex (fun () -> t.entries)
  |> List.map (fun entry -> entry.callback)
;;
