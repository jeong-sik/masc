type t = { value : bool Atomic.t; base_path : string; keeper : string }

let subscribers : (base_path:string -> keeper:string -> unit) Subscriber_list.t =
  Subscriber_list.create ()

let subscribe callback = Subscriber_list.add subscribers callback

let changed t =
  Subscriber_list.notify subscribers ~keeper_name:t.keeper ~name:"Keeper wake flags"
    (fun callback -> callback ~base_path:t.base_path ~keeper:t.keeper)

let create ~base_path ~keeper = { value = Atomic.make false; base_path; keeper }
let get t = Atomic.get t.value

let set t value =
  if not (Bool.equal (Atomic.exchange t.value value) value) then changed t

let take t =
  let took = Atomic.compare_and_set t.value true false in
  if took then changed t;
  took
