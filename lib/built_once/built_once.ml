type 'a t =
  { build : unit -> 'a
  ; built : 'a option Atomic.t
  ; building : Mutex.t
  }

let make build = { build; built = Atomic.make None; building = Mutex.create () }

let get t =
  match Atomic.get t.built with
  | Some value -> value
  | None ->
    Mutex.protect t.building (fun () ->
      match Atomic.get t.built with
      | Some value -> value
      | None ->
        let value = t.build () in
        Atomic.set t.built (Some value);
        value)
;;
