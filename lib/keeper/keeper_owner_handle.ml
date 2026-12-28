module Chat_operation = Keeper_chat_operation

let mailbox_capacity = 128

type t =
  { keeper_name : string
  ; base_path : string
  ; admission_root : Keeper_registry_types.Registry_base_path.t
  ; mailbox : Keeper_owner_command.packed_command Eio.Stream.t
  ; projection : Keeper_owner_reducer.projection Atomic.t
  ; chat_control_token : string Atomic.t
  ; operation_projection : Keeper_operation_inventory.operation_projection Atomic.t
  ; turn_in_flight : Keeper_turn_slot.turn_in_flight option Atomic.t
        (* The Owner's slot stays occupied through child settlement. The
           drain and external observers read this same publication. *)
  ; shutdown_operation_id : Keeper_shutdown_types.Operation_id.t option Atomic.t
  ; closed : bool Atomic.t
  ; closed_p : unit Eio.Promise.t
  ; resolve_closed : unit Eio.Promise.u
  ; meta_write_unsettled : bool Atomic.t
        (* A meta write of this Owner ended without a known outcome, so
           the file may hold the value that write carried while
           [projection] keeps the one before it. No later commit closes
           the gap: the store is fenced, or the drain is gone. Set before
           the row's readers are told, never cleared. *)
  ; autonomous_offers : int Atomic.t
        (* Names each autonomous offer, so the fiber that made one can
           withdraw exactly that offer when it is cancelled. *)
  ; cut_off_at_start : Chat_operation.Operation_id.t option
        (* The operation whose run the end of a process had cut when this Owner
           opened the store, whatever the Owner then settled it as. Fixed at
           start. *)
  ; failed_at_start : Chat_operation.t list
        (* All durable [Failed] operations, including batch
           members and prior starts, so the transcript and event journal can
           retry incomplete recovery. Fixed at start; settlement identity
           makes repeated recovery idempotent. *)
  }

let create
      ~keeper_name
      ~base_path
      ~admission_root
      ~projection
      ~operation_projection
      ~cut_off_at_start
      ~failed_at_start
  =
  let closed_p, resolve_closed = Eio.Promise.create () in
  { keeper_name
  ; base_path
  ; admission_root
  ; mailbox = Eio.Stream.create mailbox_capacity
  ; projection = Atomic.make projection
  ; chat_control_token = Atomic.make (Random_id.uuid_v7 ())
  ; operation_projection = Atomic.make operation_projection
  ; turn_in_flight = Atomic.make None
  ; shutdown_operation_id = Atomic.make None
  ; closed = Atomic.make false
  ; closed_p
  ; resolve_closed
  ; meta_write_unsettled = Atomic.make false
  ; autonomous_offers = Atomic.make 0
  ; cut_off_at_start
  ; failed_at_start
  }
;;

let projection t = Atomic.get t.projection
let meta_write_unsettled t = Atomic.get t.meta_write_unsettled
let chat_control_token t = Atomic.get t.chat_control_token
let operation_projection t = Atomic.get t.operation_projection
let turn_in_flight t = Atomic.get t.turn_in_flight
let shutdown_operation_id t = Atomic.get t.shutdown_operation_id

let busy t =
  Option.is_some (turn_in_flight t)
  || (operation_projection t).Keeper_operation_inventory.queued_count > 0
;;

let publish_operation_projection t next =
  let previous = Atomic.get t.operation_projection in
  if not (Keeper_operation_inventory.operation_projection_equal previous next)
  then (
    Atomic.set t.operation_projection next;
    (* A fence raised or lifted changes whether the waiting queue can be
       served without any row changing. Clients holding a request whose
       acceptance is unknown wait for this event to read it again (#36205). *)
    if not (Bool.equal previous.Keeper_operation_inventory.store_unavailable next.Keeper_operation_inventory.store_unavailable)
    then
      Keeper_waiting_inventory_broadcast.changed
        ~keeper_name:t.keeper_name
        ~source:Keeper_waiting_inventory_broadcast.Chat_operation)
;;

let publish_turn_in_flight t next =
  let previous = Atomic.get t.turn_in_flight in
  if not (Keeper_turn_slot.turn_in_flight_equal previous next)
  then (
    Atomic.set t.turn_in_flight next;
    Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name)
;;

let publish_shutdown_operation_id t next =
  let previous = Atomic.get t.shutdown_operation_id in
  if not (Keeper_turn_slot.shutdown_operation_id_equal previous next)
  then (
    Atomic.set t.shutdown_operation_id next;
    if Option.is_none next then
      Keeper_lifecycle_reservation.notify_reopened
        ~base_path:(Keeper_registry_types.Registry_base_path.to_string t.admission_root);
    Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name)
;;

let invalidate_chat_control t =
  Atomic.set t.chat_control_token (Random_id.uuid_v7 ());
  Keeper_turn_broadcast.changed ~keeper_name:t.keeper_name
;;

(* [closed_p] is what a caller of {!request} waits on to learn that no
   answer is coming. It used to be set on switch release only, and a
   switch releases when its fibers finish, which the caller is one of. A
   cancelled drain therefore left every in-flight request waiting on a
   promise nobody would resolve, inside the [Cancel.protect] that
   with_durable_lock puts around a persistence transaction, holding the
   keeper manifest lock, the runtime.toml lock and the lifecycle key lock
   for as long as the process ran (#33200). The drain now says so when it
   leaves its loop, which is the moment the owner stops answering.

   [exchange] is the once-guard: exactly one caller sees [false], and only
   that one resolves. Both the drain exit and the switch release call this, in
   whichever order the teardown takes. *)
let stop_answering t =
  if not (Atomic.exchange t.closed true)
  then Eio.Promise.resolve t.resolve_closed ()
;;

(* A command the mailbox took as the owner closed is enqueued: the owner
   has it, so its caller waits for the answer instead of being told the owner
   refused it. *)
let enqueue_unless_closed mailbox command ~closed =
  Watched_work.run
    (fun () ->
       Eio.Stream.add mailbox command;
       `Enqueued)
    ~watcher:(fun () ->
       Eio.Promise.await closed;
       `Closed)
;;

let await_response ~closed response =
  Watched_work.run
    (fun () -> Eio.Promise.await response)
    ~watcher:(fun () ->
       Eio.Promise.await closed;
       Error Keeper_owner_error.Owner_closed)
;;

let request t command =
  let ask () =
    if Atomic.get t.closed
    then Error Keeper_owner_error.Owner_closed
    else (
      let response, resolve = Eio.Promise.create () in
      match
        enqueue_unless_closed t.mailbox (Keeper_owner_command.Command (command, resolve)) ~closed:t.closed_p
      with
      | `Closed -> Error Keeper_owner_error.Owner_closed
      | `Enqueued ->
        (* A response that arrived as the owner closed is the answer: the
           command ran, and its caller must not be told the owner was closed
           to it. [Fiber.first] kept whichever wake-up was queued first, and a
           closing owner queues its close ahead of the response it settled in
           the same pass. *)
        await_response ~closed:t.closed_p response)
  in
  match Keeper_owner_command.answer command with
  | Keeper_owner_command.In_its_drain_step ->
    (* A cancelled caller stays until the owner has answered. Callers change
       the owner inside an authority they release on return:
       [Keeper_owner_registry.apply_meta] holds the keeper's lifecycle key lock
       and reservation across its write. Leaving early would release them while
       the write is still queued, and it would commit after another holder took
       them. The drain records a chat child's row before returning its claim.

       The handover is inside the protected region too. [enqueue_unless_closed]
       races the add against the owner's close with [Fiber.first], and
       [Fiber.first] raises its caller's cancellation even when the add has
       already returned (eio 1.3 fiber.ml [any_gen]: [(OK _ | New), Some ex]).
       Protecting only the wait left that return as a window: the owner took
       the command and ran it while its caller left. Every release build for
       0.35.18 hit it.

       Both waits end when the owner drains or closes, and a drain step never
       waits on a child. A cancelled caller blocked on a full mailbox therefore
       waits for room, and its command then runs. *)
    Eio.Cancel.protect ask
  | Keeper_owner_command.Possibly_when_the_child_finishes ->
    (* A cancelled caller leaves. The answer may wait for the child, and the
       caller can be that child: a turn asking [Await_idle_after_shutdown]
       waits for its own end. Under a protected wait an operator interrupt
       could not unwind it, so the slot was never released. None of these
       callers holds an authority across the wait. A command already handed
       over still runs after its caller left. *)
    ask ()
;;

(* Hand a command over without reading the answer.

   The settle path needs this. A child that an interrupt just cancelled still
   has to tell the owner it finished, and its [Child_finished] answer is
   discarded anyway; asking for that answer would have to survive the child's
   own cancellation. Only the handover is protected here, and the mailbox
   drains continuously, so the protected region ends with the owner's next
   take rather than with its answer. *)
let notify t command =
  if not (Atomic.get t.closed)
  then (
    let _, resolve = Eio.Promise.create () in
    Eio.Cancel.protect (fun () ->
      match
        enqueue_unless_closed t.mailbox (Keeper_owner_command.Command (command, resolve)) ~closed:t.closed_p
      with
      | `Enqueued | `Closed -> ()))
;;
