type t = { value : bool Atomic.t; base_path : string; keeper : string }
type listener = { notify : base_path:string -> keeper:string -> unit }

let listeners : listener list Atomic.t = Atomic.make []
let failures = Atomic.make 0

let rec update f =
  let old = Atomic.get listeners in
  if not (Atomic.compare_and_set listeners old (f old)) then update f

let subscribe notify =
  let listener = { notify } in
  update (fun old -> listener :: old);
  fun () -> update (List.filter (fun current -> current != listener))

let changed t =
  List.iter
    (fun listener ->
      match listener.notify ~base_path:t.base_path ~keeper:t.keeper with
      | () -> ()
      | exception _ ->
          (* cancel-guard-ok: the write has happened; a subscriber does not
             undo it or keep the others from being told. *)
          ignore (Atomic.fetch_and_add failures 1))
    (Atomic.get listeners)

let create ~base_path ~keeper = { value = Atomic.make false; base_path; keeper }
let get t = Atomic.get t.value

let set t value =
  if not (Bool.equal (Atomic.exchange t.value value) value) then changed t

let take t =
  let took = Atomic.compare_and_set t.value true false in
  if took then changed t;
  took

let failed_notifications () = Atomic.get failures
