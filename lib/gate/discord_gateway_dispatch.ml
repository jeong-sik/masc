(* See discord_gateway_dispatch.mli for module rationale. *)

type 'a item =
  | Batch of 'a list
  | Stop

type 'a t =
  { items : 'a item Eio.Stream.t
  ; capacity : int
  ; mutable busy : (unit Eio.Promise.t * unit Eio.Promise.u) option
      (* From the first batch admitted until the queue is empty again. *)
  }

(* One place more than the batches may take, so [stop] never waits. *)
let create ~capacity =
  { items = Eio.Stream.create (capacity + 1); capacity; busy = None }

(* The caller is the only producer. Between the check and [add] the consumer can
   only make more room. *)
let try_add t batch =
  let has_room = Eio.Stream.length t.items < t.capacity in
  if has_room then begin
    if Option.is_none t.busy then t.busy <- Some (Eio.Promise.create ());
    Eio.Stream.add t.items (Batch batch)
  end;
  has_room

let stop t = Eio.Stream.add t.items Stop

let drained t =
  match t.busy with
  | None -> Eio.Promise.create_resolved ()
  | Some (drained, _) -> drained

let rest t =
  let busy = t.busy in
  t.busy <- None;
  Option.iter (fun (_, resolve) -> Eio.Promise.resolve resolve ()) busy

let rec run t deliver =
  match Eio.Stream.take t.items with
  | Stop -> rest t
  | Batch batch ->
    List.iter deliver batch;
    if Eio.Stream.is_empty t.items then rest t;
    run t deliver
