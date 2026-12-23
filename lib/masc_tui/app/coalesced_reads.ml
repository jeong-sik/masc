type 'a slot = { key : string; follow_up : 'a option ref }
type 'a t = { mu : Stdlib.Mutex.t; running : (string, 'a option ref) Hashtbl.t }

let create () = { mu = Stdlib.Mutex.create (); running = Hashtbl.create 32 }

let admit t ~key request =
  Stdlib.Mutex.protect t.mu (fun () ->
      match Hashtbl.find_opt t.running key with
      | Some follow_up ->
          follow_up := Some request;
          None
      | None ->
          let follow_up = ref None in
          Hashtbl.add t.running key follow_up;
          Some { key; follow_up })

let finish t slot =
  Stdlib.Mutex.protect t.mu (fun () ->
      match Hashtbl.find_opt t.running slot.key with
      | Some follow_up when follow_up == slot.follow_up ->
          Hashtbl.remove t.running slot.key;
          !follow_up
      | Some _ | None -> None)

let clear t = Stdlib.Mutex.protect t.mu (fun () -> Hashtbl.clear t.running)
