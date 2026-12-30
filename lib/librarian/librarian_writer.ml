module Digest = Agent_core.Checkpoint_objects
module Machine = Librarian_machine
module Mailbox = Pending_molt_lattice.Mailbox
module Store = Librarian_store
module Log_line = Librarian_log

type view =
  { turn_log : Keeper_turn_log.Log_id.t
  ; turn_log_offset : int
  ; covers_through : Log_line.position
  ; covered : Keeper_turn_log.mark
  ; working_state : string option
  }

let view : Log_line.line -> view = function
  | Started { turn_log; turn_log_offset; covered; _ } ->
    { turn_log; turn_log_offset; covers_through = Before_first; covered; working_state = None }
  | Committed { turn_log; turn_log_offset; covers_through; covered; working_state; _ } ->
    { turn_log; turn_log_offset; covers_through; covered
    ; working_state = Log_line.stated_working_state working_state }
;;

type status =
  | Booting
  | Open of Log_line.line
  | Stopped of Store.stop
  | Retired

type held =
  | Held_booting
  | Held of Machine.t
  | Held_retired

type retirement =
  | Retired_now
  | Still_registered

type 'answer asked =
  | Answered of 'answer
  | Ended

type event =
  | Turn_closed
  | Pulse
  | Declaration_changed
  | Molt_wake
  (* The writer reads the declaration when it takes this: of two that come
     close together, the one taken last carries the newer value. *)
  | Ask_ended of
      { ask : Machine.Ticket.t
      ; result : Machine.ended
      }
  | Write of
      { by : Librarian_effects.actor
      ; trace : string
      ; write : Librarian_direct.write
      ; reply : Machine.write_answer Eio.Promise.u
      }
  | Resume of Machine.act_answer Eio.Promise.u
  | Adopt of
      { by : string
      ; observed : Digest.digest
      ; reply : Machine.act_answer Eio.Promise.u
      }
  | Restart_reading of
      { observed : Keeper_turn_log.Log_id.t
      ; reply : Machine.act_answer Eio.Promise.u
      }
  | Skip_item of
      { by : string
      ; target : Machine.skip_target
      ; reply : Machine.act_answer Eio.Promise.u
      }
  | Skip_line of
      { offset : int
      ; reply : Machine.act_answer Eio.Promise.u
      }
  | Retire of retirement Eio.Promise.u

(* The cell is never mutated. Its identity names a quiet interval,
   its value is the expected byte end of the published journal. *)
type interval = int ref
type observation =
  (Store.stop, interval * Log_line.line) Librarian_observation_laws.observation

type initial_read = On_boot | On_demand

type t =
  { place : Machine.place
  ; on_world_promotions : (keeper_id:string -> Librarian_lifecycle.world_promotion list -> unit) option
  ; now : unit -> float
  ; registered : unit -> bool
  ; declared : unit -> Machine.declared option
  ; stores : Librarian_unit_content.stores
  ; ask : Librarian_ask.input -> Librarian_read_result.t
  ; ask_room : Librarian_ask.room_input -> Librarian_room_result.t
  ; start_turn_log : unit -> (unit, string) result
  ; mailbox : event Eio.Stream.t
  ; first_read : Stdlib.Mutex.t option Atomic.t
  ; pending_molt_mailbox : Mailbox.mailbox
  ; held : held Atomic.t
  ; between : observation option Atomic.t
  (* The observation while the fiber waits for its next event; [None] while it
     takes one. *)
  ; settled : Eio.Condition.t (* Broadcast when [between] is set. *)
  ; gone : unit Eio.Promise.t
  ; ended : unit Eio.Promise.u
  }

let held t =
  if Mailbox.sealed t.pending_molt_mailbox then Held_retired else Atomic.get t.held
;;

let handoff t = Mailbox.carry t.pending_molt_mailbox

let lock_suffix = ".memory.lock"

let lock_path_for_keepers_dir ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ lock_suffix)
;;

let lock_path (place : Machine.place) =
  lock_path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id:place.keeper_id
;;

let lock_file_permissions = 0o600

(* The lock is taken on a file that exists. It is made once and never
   replaced: a second file under the same name would be a second lock. *)
let ensure_lock_file path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match
      Fs_compat.mkdir_p (Filename.dirname path);
      (* Create only a missing lock. The existing descriptor must be
         opened and checked by the nonblocking liveness operation. *)
      (match Unix.openfile path [ O_WRONLY; O_CREAT; O_EXCL; O_CLOEXEC ] lock_file_permissions with
       | fd -> Unix.close fd
       | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ())
    with
    | () -> Ok ()
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception Unix.Unix_error (error, operation, (_ : string)) ->
      Error (operation ^ ": " ^ Unix.error_message error)
    | exception Sys_error detail -> Error detail)
;;

let stop_text : Store.stop -> string = function
  | Log_diverged { expected; observed } ->
    Printf.sprintf "log_diverged expected=%s observed=%s" (expected :> string) (observed :> string)
  | Memory_unreadable -> "memory_unreadable"
  | Log_unreadable -> "log_unreadable"
  | Store_unwritable -> "store_unwritable"
  | Raised { detail } -> "raised: " ^ detail
;;

let store_of : Machine.state -> (Store.t, Store.stop) result = function
  | Idle { store; seen_turns = (_ : Machine.turn_version option) }
  | Asking { store; asking = (_ : Machine.asking) }
  | Resting store
  | Refused_at_bottom store -> Ok store
  | Stopped stop -> Error stop
;;

let status_of state =
  match store_of state with
  | Ok store -> Open (Store.tail store)
  | Error stop -> Stopped stop
;;

let publish_interval state : observation =
  match store_of state with
  | Ok store -> Published (ref (Store.log_end store), Store.tail store)
  | Error stop -> Unchecked (Stopped stop)
;;

(* The status is what the writer holds, read through [status_of]: one
   value, so the two never disagree. *)
let status t =
  match held t with
  | Held_booting -> Booting
  | Held machine -> status_of machine.state
  | Held_retired -> Retired
;;

let same_interval (a : interval) b = a == b
let journal_end (a : interval) = !a

let observe t : observation =
  match status t with
  | Booting -> Unchecked Booting
  | Stopped stop -> Unchecked (Stopped stop)
  | Retired -> Unchecked Retired
  | Open _ ->
    (match Atomic.get t.between with
     | Some observation -> observation
     | None -> Unchecked Busy)
;;

(* The state after an event, made visible before the event is answered: the
   caller that is woken reads the status the answer is about. *)
let publish t ~(was : Machine.t) (next : Machine.t) =
  (match was.state, next.state with
   | (Idle _ | Asking _ | Resting _ | Refused_at_bottom _), Stopped stop ->
     Log.Keeper.error ~keeper_name:t.place.keeper_id "librarian memory store stopped: %s"
       (stop_text stop)
   | ( (Idle _ | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _)
     , (Idle _ | Asking _ | Resting _ | Refused_at_bottom _) )
   | Stopped _, Stopped _ -> ());
  Atomic.set t.held (Held next)
;;

let safe_realpath dir =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    try Unix.realpath dir with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Unix.Unix_error _ | Sys_error _ -> dir)
;;

let store_of_machine (value : Machine.t) =
  match value.state with
  | Idle { store; seen_turns = (_ : Machine.turn_version option) }
  | Asking { store; asking = (_ : Machine.asking) }
  | Resting store
  | Refused_at_bottom store -> Some store
  | Stopped (_ : Store.stop) -> None
;;

let tail_promotions (value : Machine.t) =
  Option.bind (store_of_machine value) Store.last_promotions
;;

let tail_promo_seq (value : Machine.t) = Option.map fst (tail_promotions value)

let image value =
  Option.map (fun store -> (Store.memory store).revision, Log_line.snapshot_after (Store.tail store))
    (store_of_machine value)
;;

(* A rewrite applies exactly the logged effects to its basis. With no
   removals every ordinary fact survives, and a touch only moves last_seen.
   Only this writer has both the prior image and the installed line. *)
let notify_snapshot ~keepers_dir ~keeper_id ~was store =
  let module Commits = Keeper_memory_commit_notifications in
  let revision = (Store.memory store).revision in
  match was, Store.tail store with
  | Some ((_, digest) as before), Committed c
    when revision = c.revision && digest = c.basis && List.is_empty c.effects.removed
         && Option.is_some (Librarian_rewrite.source c.cause c.effects) ->
    Commits.notify_retained ~keepers_dir ~keeper_id ~before ~after:(revision, c.after)
  | None, _ | Some _, (Started _ | Committed _) ->
    Commits.notify_committed { keepers_dir; keeper_id; store = Ordinary; revision }
;;

(* Announce a new snapshot, including one installed by adoption or boot.
   [was] is the writer's exact image before this step. A store that was
   not open has no basis on which a subscriber can retain its input. *)
let announce t ~was ~was_promo_seq (value : Machine.t) =
  (match store_of_machine value with
   | Some store when Option.map fst was <> Some (Store.memory store).revision ->
     (match
        Keeper_memory_search_index.sync_snapshot
          ~keepers_dir:t.place.memory_dir
          ~keeper_id:t.place.keeper_id
          (Store.memory store)
      with
      | Ok (_ : int) -> ()
      | Error err ->
        Log.Keeper.warn ~keeper_name:t.place.keeper_id
          "persistent memory FTS5 sync failed: %s"
          (Keeper_memory_search_index.error_to_string err));
     notify_snapshot ~keepers_dir:(safe_realpath t.place.memory_dir)
       ~keeper_id:t.place.keeper_id ~was store
   | Some _ | None -> ());
  match t.on_world_promotions, tail_promotions value with
  | Some cb, Some (seq, promos) when not (Option.equal Int.equal was_promo_seq (Some seq)) ->
    (try cb ~keeper_id:t.place.keeper_id promos with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Log.Keeper.warn ~keeper_name:t.place.keeper_id
         "world memory promotion callback failed: %s" (Printexc.to_string exn))
  | _ -> ()
;;

let take_lock t ~sw =
  let path = lock_path t.place in
  let refused detail =
    Log.Keeper.error ~keeper_name:t.place.keeper_id "librarian memory lock not taken: %s" detail;
    false
  in
  match ensure_lock_file path with
  | Error detail -> refused detail
  | Ok () ->
    (match File_lock_eio.acquire_liveness_lock ~sw ~lock_path:path with
     | Ok () -> true
     | Error error -> refused (File_lock_eio.durable_lock_error_to_string error))
;;

(* The tail an open writer shows while it waits for its next event: what an
   ask reads Memory under (§7.1). A read while it takes an event waits for
   the event to end. A commit appends its line and then replaces the
   snapshot file, and the status names the new line only after both: read
   in between, the old line would name the new bytes, and the ask would end
   as [Memory_diverged]. *)
let tail t () =
  Eio.Condition.loop_no_mutex t.settled (fun () ->
    match Atomic.get t.between with
    | None -> None
    | Some (Published (_, line)) -> Some (Some line)
    | Some (Unchecked _) -> Some None)
;;

(* What one event leaves the loop with. *)
type step =
  | Next of Machine.t
  | Retiring of retirement Eio.Promise.u

(* §9.2: the caller of an event that raised is told the store stopped. An
   answer it already has stays, since [try_resolve] keeps the first one.
   Whether the event's line landed is what the commit log holds, and the
   next boot reads it. Whether a retiring Keeper is still registered was not
   learnt, so its writer stays, and the next pulse asks again. *)
let answer_stopped event (stop : Store.stop) =
  let tell reply answer = ignore (Eio.Promise.try_resolve reply answer : bool) in
  match event with
  | Turn_closed | Pulse | Declaration_changed | Molt_wake | Ask_ended _ -> ()
  | Write { reply; _ } -> tell reply (Machine.Recovery_required (Append_unconfirmed stop))
  | Resume reply
  | Adopt { reply; _ }
  | Restart_reading { reply; _ }
  | Skip_item { reply; _ }
  | Skip_line { reply; _ } -> tell reply (Machine.Not_done (Act_unavailable (Store_stopped stop)))
  | Retire reply -> tell reply Still_registered
;;

(* [sw] lives as long as the writer does and owns the lock. The loop returns
   the retirement it has to answer once the lock is released. *)
let live t ~sw =
  let locked = ref false in
  (* Resolving it cancels the ask that is out. Only this fiber reads or sets
     it. *)
  let out : unit Eio.Promise.u option ref = ref None in
  let cancel () =
    Option.iter (fun cancel -> ignore (Eio.Promise.try_resolve cancel () : bool)) !out;
    out := None
  in
  (* The ask runs in a fiber of its own and its result comes back through the
     mailbox. A daemon, so a writer that ends does not wait for it. An ask
     that ended before its cancel posts its result: the machine drops it as
     late. *)
  let start (asking : Machine.asking) =
    let cancelled, cancelling = Eio.Promise.create () in
    out := Some cancelling;
    (* The result comes back with what was asked, so the machine reads a
       reading result as the reading it asked for. *)
    let asked () : Machine.ended =
      match asking.asked with
      | Read asked ->
        Read_ended
          { asked
          ; result =
              t.ask
                { place = t.place
                ; stores = t.stores
                ; tail = tail t
                ; lane = asking.lane.value
                ; resolved = asking.lane.resolved
                ; asked
                ; bottom = asking.bottom
                }
          }
      | Room asked ->
        Room_ended
          (t.ask_room
             { place = t.place
             ; tail = tail t
             ; lane = asking.lane.value
             ; resolved = asking.lane.resolved
             ; asked
             })
    in
    (* Resolve the worker inside the cancellation race. Losing a ticket
       still cancels its worker. An ordinary callback exception must not
       cancel the switch shared with the writer's owner. *)
    let finish () =
      let module Completion = Librarian_progress_laws.Completion in
      let reserved (exn, _) = Llm_provider.Reserved_exn.contains_reserved exn in
      let failed () : Machine.ended =
        match asking.asked with
        | Read asked -> Read_ended { asked; result = Ask_failed Raised }
        | Room _ -> Room_ended (Room_failed Raised)
      in
      let outcome =
        match asked () with
        | result -> Completion.Returned result
        | exception exn -> Completion.Threw (exn, Printexc.get_raw_backtrace ())
      in
      match Completion.resolve reserved failed outcome with
      | Send result -> Some result
      | Interrupt (exn, trace) -> Printexc.raise_with_backtrace exn trace
    in
    (* A cancelled switch silently skips the fork. Keep the wake on the
       unissued side of the boundary if shutdown already won. *)
    Eio.Switch.check sw;
    Eio.Fiber.fork_daemon ~sw (fun () ->
      (match
         Eio.Fiber.first
           (fun () ->
              Eio.Promise.await cancelled;
              None)
           finish
       with
       | Some result -> Eio.Stream.add t.mailbox (Ask_ended { ask = asking.ask; result })
       | None -> ());
      `Stop_daemon)
  in
  let follow ~before ~after =
    match Machine.fiber_change ~before ~after with
    | Keep -> ()
    | Start asking -> start asking
    | Cancel -> cancel ()
    | Cancel_then_start asking ->
      cancel ();
      start asking
  in
  let boot () =
    Atomic.set t.held Held_booting;
    Eio.Cancel.protect (fun () ->
      if not !locked then locked := take_lock t ~sw;
      let opened : (Store.t, Store.stop) result =
        if not !locked
        then Error Store_unwritable
        else
          Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.boot" (fun () ->
            (* §8.6: the store start is the turn log's first line, then the
               boot. A first boot and a resume both do the two. *)
            match t.start_turn_log () with
            | Ok () -> Machine.boot t.place ~at:(t.now ())
            | Error detail ->
              Log.Keeper.error ~keeper_name:t.place.keeper_id
                "librarian memory store start: the turn log's first line was not written: %s"
                detail;
              Error Store_unwritable)
      in
      (match opened with
       | Error stop ->
         Log.Keeper.error ~keeper_name:t.place.keeper_id "librarian memory store did not open: %s"
           (stop_text stop)
       | Ok (_ : Store.t) -> ());
      opened)
  in
  (* One event. The caller has its answer before anyone is told to read
     Memory. All synchronous store/turn-log I/O runs off the main Eio domain
     via [Domain_pool_ref.submit_io_or_inline]. *)
  let step (state : Machine.t) event ~taken ~phase =
    let dispatch next =
      follow ~before:state ~after:next;
      phase := Pending_molt_lattice.Followed
    in
    let settle next reply answer =
      (* This result is final once the new state is published. A closing
         switch can prevent the next question from being dispatched. *)
      publish t ~was:state next;
      Eio.Promise.resolve reply answer;
      dispatch next;
      announce t ~was:(image state) ~was_promo_seq:(tail_promo_seq state) next;
      Next next
    in
    (* A commit and the reads before the next ask are not cancelled. *)
    let decided (event : Machine.event) =
      let next =
        Eio.Cancel.protect (fun () ->
          Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.decide" (fun () ->
            Machine.decide t.place state ~at:(t.now ()) event))
      in
      publish t ~was:state next;
      dispatch next;
      announce t ~was:(image state) ~was_promo_seq:(tail_promo_seq state) next;
      Next next
    in
    match event with
    | Turn_closed -> decided Machine.Turn_closed
    | Pulse -> decided Machine.Pulse
    | Declaration_changed -> decided (Machine.Declaration_changed (t.declared ()))
    | Molt_wake ->
      if Pending_molt_lattice.is_bottom taken
      then Next state
      else decided (Machine.Molts_requested taken)
    | Ask_ended { ask; result } -> decided (Machine.Ask_ended { ask; result })
    | Write { by; trace; write; reply } ->
      let next, answer =
        Eio.Cancel.protect (fun () ->
          Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.write" (fun () ->
            Machine.write t.place state ~at:(t.now ()) ~by ~trace write))
      in
      settle next reply answer
    | Resume reply ->
      let next, answer = Machine.resume ~declared:t.declared t.place ~boot state ~at:(t.now ()) in
      settle next reply answer
    | Adopt { by; observed; reply } ->
      let next, answer =
        Eio.Cancel.protect (fun () ->
          Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.adopt" (fun () ->
            Machine.adopt t.place state ~at:(t.now ()) ~by ~observed))
      in
      settle next reply answer
    | Restart_reading { observed; reply } ->
      let next, answer =
        Eio.Cancel.protect (fun () ->
          Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.restart_reading" (fun () ->
            Machine.restart_reading t.place state ~at:(t.now ()) ~observed))
      in
      settle next reply answer
    | Skip_item { by; target; reply } ->
      let next, answer =
        Eio.Cancel.protect (fun () ->
          Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.skip_item" (fun () ->
            Machine.skip_item t.place ~stores:t.stores state ~at:(t.now ()) ~by ~target))
      in
      settle next reply answer
    | Skip_line { offset; reply } ->
      let next, answer =
        Eio.Cancel.protect (fun () ->
          Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.skip_line" (fun () ->
            Machine.skip_line t.place state ~at:(t.now ()) ~offset))
      in
      settle next reply answer
    | Retire reply ->
      if t.registered ()
      then (
        Eio.Promise.resolve reply Still_registered;
        Next state)
      else Retiring reply
  in
  (* §9.2: an exception that is not reserved stops this writer and no other.
     [stopped] makes the value it stops at, the ask that is out is
     cancelled, and [answer] tells the caller of the event. The fiber goes
     on taking events, so nothing makes the writer again but a [Resume].
     Cancellation and the reserved exceptions go on up. *)
  let stop_on exn ~stopped ~answer =
    let backtrace = Printexc.get_raw_backtrace () in
    (* Once taken, this request must never be replayed by [Writers].
       Wake its waiter before [run] publishes [gone], even when the
       original exception must propagate out of this switch. *)
    if Llm_provider.Reserved_exn.contains_reserved exn
    then (
      let stop = Store.Raised { detail = "writer interrupted during event" } in
      Atomic.set t.held (Held (stopped stop));
      answer stop;
      Printexc.raise_with_backtrace exn backtrace);
    let raised : Store.raised = { detail = Printexc.to_string exn } in
    let next : Machine.t = stopped (Store.Raised raised) in
    cancel ();
    Atomic.set t.held (Held next);
    answer (Store.Raised raised);
    Log.Keeper.error ~keeper_name:t.place.keeper_id "librarian memory writer raised: %s\n%s"
      raised.detail
      (Printexc.raw_backtrace_to_string backtrace);
    next
  in
  let rec loop (state : Machine.t) =
    Atomic.set t.between (Some (publish_interval state.state));
    Eio.Condition.broadcast t.settled;
    let event = Eio.Stream.take t.mailbox in
    (* A ready mailbox does not suspend. Before starting an event whose
       write is protected from cancellation, let shutdown win. The caller
       observes [gone] as it would for a request still in the queue. *)
    Eio.Fiber.check ();
    Atomic.set t.between None;
    (* Keep a drained wake available to the stop path. Offers racing
       after the exchange own their own wake and remain in the mailbox. *)
    let taken =
      match event with
      | Molt_wake -> Mailbox.take t.pending_molt_mailbox
      | Turn_closed | Pulse | Declaration_changed | Ask_ended _ | Write _ | Resume _
      | Adopt _ | Restart_reading _ | Skip_item _ | Skip_line _ | Retire _ ->
        Pending_molt_lattice.bottom
    in
    let phase = ref Pending_molt_lattice.Before_follow in
    match step state event ~taken ~phase with
    | Next next -> loop next
    | Retiring reply -> reply
    | exception exn ->
      loop
        (stop_on exn
           ~stopped:(fun stop ->
             let published =
               match Atomic.get t.held with
               | Held latest -> latest
               | Held_booting | Held_retired -> state
             in
             Machine.interrupted !phase ~before:state ~taken ~published stop)
           ~answer:(answer_stopped event))
  in
  (* A writer boots with no lane value, so the boot does not ask. The
     declaration follows any inherited wake, on boot or on first use. *)
  let first () =
    let opened = boot () in
    let state =
      Domain_pool_ref.submit_io_or_inline ~name:"librarian_writer.booted" (fun () ->
        Machine.booted t.place ~at:(t.now ()) ~lane:None ~last_ask:0 opened)
    in
    Atomic.set t.held (Held state);
    announce t ~was:None ~was_promo_seq:None state;
    state
  in
  match first () with
  | state -> loop state
  | exception exn ->
    loop
      (stop_on exn
         ~stopped:(Machine.stopped ~lane:None ~last_ask:0)
         ~answer:(fun (_ : Store.stop) -> ()))
;;

let create ?(initial_read = On_boot) ?(pending = Pending_molt_lattice.bottom) ?on_world_promotions
    ~now ~registered ~declared ~stores ~ask ~ask_room ~start_turn_log place =
  let gone, ended = Eio.Promise.create () in
  let mailbox = Eio.Stream.create max_int in
  let pending_molt_mailbox, wake = Mailbox.create pending in
  if wake then Eio.Stream.add mailbox Molt_wake;
  let first_read =
    match initial_read with
    | On_boot ->
      Eio.Stream.add mailbox Declaration_changed;
      None
    | On_demand -> Some (Stdlib.Mutex.create ())
  in
  { place
  ; on_world_promotions
  ; now
  ; registered
  ; declared
  ; stores
  ; ask
  ; ask_room
  ; start_turn_log
  ; mailbox
  ; first_read = Atomic.make first_read
  ; pending_molt_mailbox
  ; held = Atomic.make Held_booting
  ; between = Atomic.make None
  ; settled = Eio.Condition.create ()
  ; gone
  ; ended
  }
;;

(* The switch has released the file lock before the mailbox becomes
   sealed. An offer that won first is in the handoff, even if its wake
   has not yet been enqueued. Do not reissue an ask already launched. *)
let finish t =
  let pending =
    match Atomic.get t.held with
    | Held state -> state.pending_molt
    | Held_booting | Held_retired -> Pending_molt_lattice.bottom
  in
  Mailbox.seal t.pending_molt_mailbox ~pending;
  Atomic.set t.held Held_retired;
  ignore (Eio.Promise.try_resolve t.ended ())
;;

let abort_unstarted = finish

let run t =
  let retiring =
    Fun.protect
      ~finally:(fun () -> finish t)
      (fun () -> Eio.Switch.run (fun sw -> live t ~sw))
  in
  Eio.Promise.resolve retiring Retired_now
;;

(* A writer that has ended takes nothing from its mailbox, so the caller
   also waits for the end. An answer the writer gave before it ended is the
   answer. *)
let ask t event =
  let reply, resolver = Eio.Promise.create () in
  Eio.Stream.add t.mailbox (event resolver);
  let won =
    Eio.Fiber.first
      (fun () -> Some (Eio.Promise.await reply))
      (fun () ->
         Eio.Promise.await t.gone;
         None)
  in
  match Librarian_registry_laws.first_answer won (fun () -> Eio.Promise.peek reply) with
  | Some answer -> Answered answer
  | None -> Ended
;;

let turn_closed t = Eio.Stream.add t.mailbox Turn_closed
let pulse t = Eio.Stream.add t.mailbox Pulse
(* The first demand and a change of the table's declaration can race.
   Serialize just the enqueue to the unbounded mailbox. Once that event is
   in the queue every demand can proceed without the mutex. A notification
   before it is redundant: the writer samples the table at dequeue. *)
let send_declaration t ~first =
  let send () = Eio.Stream.add t.mailbox Declaration_changed in
  match Atomic.get t.first_read with
  | None -> if not first then send ()
  | Some lock ->
    Stdlib.Mutex.protect lock (fun () ->
      match Atomic.get t.first_read with
      | None -> if not first then send ()
      | Some _ ->
        if first then (
          send ();
          Atomic.set t.first_read None))
;;

let request_reading t = send_declaration t ~first:true
let declaration_changed t = send_declaration t ~first:false

let offer_molt t ~trigger =
  match Mailbox.send t.pending_molt_mailbox trigger with
  | None -> false
  | Some wake ->
    if wake then Eio.Stream.add t.mailbox Molt_wake;
    true
;;

let request_molt t ~trigger = ignore (offer_molt t ~trigger : bool)

let compaction_epoch_advanced t ~epoch_id =
  request_molt t ~trigger:(Librarian_lifecycle.Compaction_epoch_advanced { epoch_id })
;;
let write t ~by ~trace write = ask t (fun reply -> Write { by; trace; write; reply })
let resume t = ask t (fun reply -> Resume reply)
let adopt t ~by ~observed = ask t (fun reply -> Adopt { by; observed; reply })
let restart_reading t ~observed = ask t (fun reply -> Restart_reading { observed; reply })
let skip_item t ~by ~target = ask t (fun reply -> Skip_item { by; target; reply })
let skip_line t ~offset = ask t (fun reply -> Skip_line { offset; reply })

let retire t =
  if Mailbox.sealed t.pending_molt_mailbox then Retired_now
  else
    match ask t (fun reply -> Retire reply) with
    | Answered retirement -> retirement
    | Ended -> Retired_now
;;
