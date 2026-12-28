(* What a Keeper's Owner keeps for itself while it drains its mailbox. The
   drain fiber reads and writes these values and nothing else does, so the
   mutable fields need no lock. [child_cancel] and [chat_claim_open] are atomic
   because the running child's fiber writes them too. What callers read is in
   {!Keeper_owner_handle}. *)

module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id
module Call_id_set = Set.Make (String)

type cooling_retry_wake =
  { at : float
  ; superseded : unit Eio.Promise.t
  ; supersede : unit Eio.Promise.u
  }

type retry_witness =
  { retry : Keeper_semantic_execution.runtime_retry
  ; revalidate : Keeper_owner_command.runtime_retry_wait
  }

type preparation_wait_intent =
  { preparation_operation:Operation_id.t; preparation_digest:string;
    preparation_checkpoint:Keeper_semantic_execution.gate_checkpoint;
    preparation_failure:Agent_core.Error.t; preparation_child:Keeper_interrupt_token.t }

(* An autonomous turn requested while its line could not take the slot. The
   request is the autonomous line's input (RFC
   a-keeper-takes-every-waiting-message-in-one-turn 4.1-3): the Owner holds
   the turn itself and starts it when the line's turn comes, without asking
   the requesting fiber or reading the line's stores. *)
type parked_autonomous_turn =
  | Parked_autonomous_turn :
      { offer : int
      ; run : unit -> 'a
      ; resolve : ('a Keeper_turn_slot.autonomous_response, Keeper_owner_error.error) result Eio.Promise.u
      }
      -> parked_autonomous_turn

type child_cancel =
  { stop : unit -> unit
  ; interrupt : unit -> unit
  }

(* The metadata snapshot store and the chat operation store fail on their own
   terms and recover on their own terms, so each keeps its own fault slot.
   One shared slot coupled a chat-store outage to metadata commits: an
   operation fault refused the keeper's own pause and turn-runtime writes even
   though the metadata store was healthy (msx-retro-mania, 2026-09-14, #36203).
   A metadata persistence failure needs a process restart or an operator; it
   does not clear on a wake. *)
type metadata_fault = Metadata_persistence_failure of string

(* Why the Owner refuses operation-store work. Only
   [Operation_availability_failure] is retried: a stale SQLite handle heals by
   close+reopen at an idle wake. An integrity failure needs a process restart
   or an operator, so a wake must not churn the handle for it. *)
type operation_fault =
  | Operation_availability_failure of string
  | Operation_integrity_failure of string

(* What the drain does once a command is run. *)
type next =
  | Take_next
  | Stop_draining

type t =
  { owner : Keeper_owner_handle.t
  ; keeper_sw : Eio.Switch.t
  ; meta_store : Keeper_meta_commit.store
  ; session_root : string
        (* The session root of this workspace: a retained checkpoint lives
           under [<session_root>/<scope>/<trace id>]. *)
  ; now : unit -> float
  ; operation_runner : Keeper_operation_runner.operation_runner option
        (* Kept here for the rows that store recovery fails outside any
           child: their failure reaches the transcript, the journal and a
           waiting stream through the same hook as a child's. *)
  ; stored_answer : Chat_operation.t list -> Keeper_operation_runner.answer_place
        (* From {!Keeper_owner.start_supervised}. Handed in, because telling the
           Keeper that asked needs modules that depend on the Owner. *)
  ; mutable state : Keeper_owner_reducer.state
  ; mutable operation_store : Keeper_chat_operation_store.t
  ; mutable metadata_error : metadata_fault option
  ; mutable operation_error : operation_fault option
  ; mutable pending_projection : Operation_id.t option
        (* The only leader whose final batch could not be read before an
           operation store availability fence. *)
  ; mutable pending_restart_calls : Keeper_chat_operation_settlement.restart_native_call list
  ; mutable inherited_calls : Call_id_set.t
        (* Calls Active in the store when this Owner started, before it claimed
           anything, and not bound by a claim since: the Running rows in
           [pending_restart_calls] and the rows an earlier restart requeued
           that nothing claimed. Restart settlement empties it. *)
  ; mutable writer_exited_calls : Call_id_set.t
        (* Inherited calls the restart settlement did not close, admitted
           while every earlier writer had exited and not bound by a claim
           since. Process memory on purpose: "the writer exited" is a fact
           about this process image, and the next image settles again from the
           store. *)
  ; child_cancel : child_cancel option Atomic.t
  ; chat_claim_open : bool Atomic.t
        (* Only the mailbox drain writes the publishing identity. A callback
           cannot take another row after deferral, during child teardown, or
           from the next executor, even if the old closure is still reachable. *)
  ; mutable publishing_chat_operation : Operation_id.t option
        (* A deferred child can still publish the turn's last frames after its
           operation goes back to the queue. Do not commit cancellation while
           that same execution can still write: replay and the heartbeat both
           derive the run's end from the committed operation. *)
  ; mutable cancels_after_child : (unit -> unit) list
  ; mutable stopping_waiters : (unit, Keeper_owner_error.error) result Eio.Promise.u list
  ; mutable shutdown_idle_waiters : (unit, Keeper_owner_error.error) result Eio.Promise.u list
  ; mutable unpersisted_preparation_wait : preparation_wait_intent option
        (* Only an exact child request carrying the positive preparation marker
           can retry a failed wait write during that child's settlement. *)
  ; mutable parked_autonomous : parked_autonomous_turn option
        (* The autonomous turn the Owner holds until that line's turn comes. *)
  ; mutable last_line : Keeper_scheduling_laws.slot_line option
        (* The line the last turn went to. A maintenance run takes the slot only
           when it is free and belongs to neither line. It comes from this
           process's own starts and is not stored: a restarted Owner starts with
           no line owed a turn, and no durable record depends on which line went
           last. *)
  ; mutable contended_slot : Keeper_scheduling_laws.contended_slot
        (* Who a free slot goes to when both lines have a turn to start. An
           operator who runs a message next -- run-next, or a message that
           interrupts the running turn -- chooses the chat line for the next
           turn. The chat line claims in its own queue order, which only
           run-next changes. Otherwise the lines alternate. The choice lasts
           until the next chat child starts. *)
  ; mutable retry_waits : (Operation_id.t * retry_witness * retry_witness option) list
        (* Live witnesses are owned by this actor and tied to the exact durable
           retry. Restart loses the witness, never treating lost provider
           evidence as recovery; the persisted deadline still schedules its
           wake. *)
  ; mutable cooling_wake : cooling_retry_wake option
  }

let create
      ~owner
      ~keeper_sw
      ~meta_store
      ~session_root
      ~now
      ~operation_runner
      ~stored_answer
      ~state
      ~operation_store
      ~pending_restart_calls
      ~inherited_calls
  =
  { owner
  ; keeper_sw
  ; meta_store
  ; session_root
  ; now
  ; operation_runner
  ; stored_answer
  ; state
  ; operation_store
  ; metadata_error = None
  ; operation_error = None
  ; pending_projection = None
  ; pending_restart_calls
  ; inherited_calls =
      Call_id_set.of_list
        (List.map (fun (call : Keeper_native_call.t) -> call.call_id) inherited_calls)
  ; writer_exited_calls = Call_id_set.empty
  ; child_cancel = Atomic.make None
  ; chat_claim_open = Atomic.make false
  ; publishing_chat_operation = None
  ; cancels_after_child = []
  ; stopping_waiters = []
  ; shutdown_idle_waiters = []
  ; unpersisted_preparation_wait = None
  ; parked_autonomous = None
  ; last_line = None
  ; contended_slot = Keeper_scheduling_laws.Cs_lines_alternate
  ; retry_waits = []
  ; cooling_wake = None
  }
;;

let keeper_name a = a.owner.Keeper_owner_handle.keeper_name
let meta a = (Keeper_owner_reducer.projection a.state).meta
let stopping a = (Keeper_owner_reducer.projection a.state).stopping
let turn_in_flight a = Keeper_owner_handle.turn_in_flight a.owner
let inventory a = Keeper_owner_handle.operation_projection a.owner
let running_operation_id a = (inventory a).Keeper_operation_inventory.running_operation_id
let shutdown_operation_id a = Keeper_owner_handle.shutdown_operation_id a.owner

let turn_admission_open a =
  match meta a with
  | Some meta -> not meta.Keeper_meta_contract.paused
  | None -> false
;;

(* A stopping Owner takes no new work. *)
let unless_stopping a f =
  if stopping a then Error Keeper_owner_error.Owner_stopping else f ()
;;

(* Nor does one whose shutdown is reserved. *)
let unless_leaving a f =
  if stopping a || Option.is_some (shutdown_operation_id a)
  then Error Keeper_owner_error.Owner_stopping
  else f ()
;;

let refuse detail =
  Error (Keeper_owner_error.Operation_rejected (Keeper_chat_operation_store.Invalid_input detail))
;;

(* The running child that [token] names, with the Keeper's metadata, while its
   body still runs. A held slot with an empty [child_cancel] means the child
   returned and only its settlement is pending. *)
let running_child a ~token =
  match meta a, turn_in_flight a, Atomic.get a.child_cancel with
  | Some meta, Some { Keeper_turn_slot.lane; interrupt_token; _ }, Some _
    when Keeper_interrupt_token.equal token interrupt_token -> Some (meta, lane)
  | (Some _ | None), (Some _ | None), (Some _ | None) -> None
;;

(* Whether [token] names the chat child that claimed [operation_id]. *)
let chat_child_runs a ~token operation_id =
  match turn_in_flight a, running_operation_id a with
  | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Chat_operation; interrupt_token; _ }, Some running ->
    Keeper_interrupt_token.equal token interrupt_token && Operation_id.equal operation_id running
  | Some { lane = Keeper_turn_slot.Chat_operation; _ }, None
  | Some { lane = Keeper_turn_slot.Autonomous | Keeper_turn_slot.Maintenance; _ }, (Some _ | None)
  | None, (Some _ | None) -> false
;;
