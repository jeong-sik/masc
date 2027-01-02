type t = {
  lock : Mutex.t;
  rests : Condition.t;
  mutable moving : int;
  mutable over : bool;
  mutable borrowed : (unit -> unit) option;
}

exception Over

let create () = { lock = Mutex.create (); rests = Condition.create (); moving = 0; over = false; borrowed = None }

let unless_over ending what = Mutex.protect ending.lock (fun () -> if ending.over then raise Over; what ())

let until_its_end ending move =
  Fun.protect move ~finally:(fun () ->
      Mutex.protect ending.lock (fun () ->
          ending.moving <- ending.moving - 1;
          Condition.broadcast ending.rests))

let movement ending move =
  unless_over ending (fun () -> ending.moving <- ending.moving + 1);
  until_its_end ending move

let borrow ending return = unless_over ending (fun () -> ending.borrowed <- Some return)

let give_back ending =
  let return = Mutex.protect ending.lock (fun () ->
      let borrowed = ending.borrowed in
      ending.borrowed <- None;
      if Option.is_some borrowed then ending.moving <- ending.moving + 1;
      borrowed) in
  Option.iter (until_its_end ending) return

let is_over ending = Mutex.protect ending.lock (fun () -> ending.over)

let now ending =
  Mutex.protect ending.lock (fun () ->
      ending.over <- true;
      while ending.moving > 0 do Condition.wait ending.rests ending.lock done);
  give_back ending
