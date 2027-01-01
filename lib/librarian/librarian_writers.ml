module Machine = Librarian_machine
module Registry = Librarian_registry_laws
module Writer = Librarian_writer
module Owner = Registry.Owner
module By_keeper = Map.Make (String)
module StringSet = Set_util.StringSet

type t =
  { sw : Eio.Switch.t
  ; on_world_promotions :
      (keeper_id:string -> Librarian_lifecycle.world_promotion list -> unit) option Atomic.t
  ; now : unit -> float
  ; registered : string -> bool
  ; place : string -> Machine.place
  ; stores : string -> Librarian_unit_content.stores
  ; ask : Librarian_ask.input -> Librarian_read_result.t
  ; ask_room : Librarian_ask.room_input -> Librarian_room_result.t
  ; start_turn_log : string -> (unit, string) result
  ; declared : Machine.declared option Atomic.t
  ; writers : Writer.t By_keeper.t Atomic.t
  ; retiring : StringSet.t Atomic.t
  ; to_run : (string, Writer.t) Owner.work Eio.Stream.t
  ; closed : bool Atomic.t
  }

let is_closed t =
  Atomic.get t.closed || Option.is_some (Eio.Switch.get_error t.sw)
;;

let rec release_retiring t keeper =
  let cur = Atomic.get t.retiring in
  if not (StringSet.mem keeper cur)
  then ()
  else if Atomic.compare_and_set t.retiring cur (StringSet.remove keeper cur)
  then ()
  else release_retiring t keeper
;;

let drop t job =
  match Owner.cleanup job with
  | Either.Right writer -> Writer.abort_unstarted writer
  | Either.Left keeper -> release_retiring t keeper
;;

let drain_unstarted t =
  let rec loop () =
    match Eio.Stream.take_nonblocking t.to_run with
    | None -> ()
    | Some job ->
      drop t job;
      loop ()
  in
  loop ()
;;

let enqueue t job =
  match Eio.Stream.add t.to_run job with
  | () ->
    if is_closed t then (drain_unstarted t; false) else true
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    drop t job;
    Printexc.raise_with_backtrace exn bt
;;

let set_world_promotions_callback t cb = Atomic.set t.on_world_promotions cb

let live_writer writers keeper =
  match By_keeper.find_opt keeper writers with
  | None -> None
  | Some writer ->
    (match Writer.status writer with
     | Retired -> None
     | Booting | Open _ | Stopped _ -> Some writer)
;;

(* Only the writer that retired leaves the table: by now the Keeper may be
   registered again and have another. *)
let rec forget t keeper writer =
  let writers = Atomic.get t.writers in
  let current = By_keeper.find_opt keeper writers in
  if Registry.detach ( == ) writer current
     && not (Atomic.compare_and_set t.writers writers (By_keeper.remove keeper writers))
  then forget t keeper writer
;;

let miss closed : Machine.unavailable =
  match Registry.explain closed with
  | Table_closed -> Writers_closed
  | Not_registered -> Keeper_retired
;;

(* A removal can finish while another domain builds the candidate.
   Publish the reservation before confirming membership. An intervening
   Retire either sees that reservation or prevents this boot. A failed
   callback must also release callers waiting for the new writer. *)
let start_reserved t keeper writer registered =
  let abandon () =
    Writer.abort_unstarted writer;
    (* A sender may already have found the published reservation.
       Keep the sealed payload for the next lookup, without invoking
       the failing registration callback again. *)
    if is_closed t || Pending_molt_lattice.is_bottom (Writer.handoff writer)
    then forget t keeper writer
  in
  let closed = is_closed t in
  match Registry.start closed registered with
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    abandon ();
    Printexc.raise_with_backtrace exn backtrace
  | false ->
    abandon ();
    Error (miss closed)
  | true ->
    if enqueue t (Owner.Start writer) then Ok writer else Error Machine.Writers_closed
;;

let rec reserve t keeper ~initial_read =
  let writers = Atomic.get t.writers in
  let registered () = t.registered keeper in
  let closed = is_closed t in
  match Registry.route closed (live_writer writers keeper) registered with
  | Unavailable -> Error (miss closed)
  | Use writer -> Ok writer
  | Reserve ->
    (* A retired entry has released its lock and cannot accept more
       offers. Only the successful reservation starts with this payload. *)
    let pending = Option.map Writer.handoff (By_keeper.find_opt keeper writers) in
    let writer =
      Writer.create ~initial_read ?pending
        ~on_world_promotions:(fun ~keeper_id promos ->
          Option.iter (fun cb -> cb ~keeper_id promos) (Atomic.get t.on_world_promotions))
        ~now:t.now
        ~registered
        ~declared:(fun () -> Atomic.get t.declared)
        ~stores:(t.stores keeper)
        ~ask:t.ask
        ~ask_room:t.ask_room
        ~start_turn_log:(fun () -> t.start_turn_log keeper)
        (t.place keeper)
    in
    if Atomic.compare_and_set t.writers writers (By_keeper.add keeper writer writers)
    then start_reserved t keeper writer registered
    else reserve t keeper ~initial_read
;;

let prepare_view t keeper =
  ignore (reserve t keeper ~initial_read:Writer.On_demand : (Writer.t, Machine.unavailable) result)
;;

let ensure t keeper =
  let writer = reserve t keeper ~initial_read:Writer.On_boot in
  Result.iter Writer.request_reading writer;
  writer
;;

let rec view t keeper =
  match ensure t keeper with
  | Error _ -> Error `No_writer
  | Ok writer ->
    (match Writer.status writer with
     | Booting -> Error `Booting
     | Open line -> Ok (Writer.view line)
     | Stopped stop -> Error (`Stopped stop)
     (* It ended after it was found. The Keeper's next writer answers. *)
     | Retired -> view t keeper)
;;

let rec asked t keeper ~unavailable ask =
  match ensure t keeper with
  | Error reason -> unavailable reason
  | Ok writer ->
    (match ask writer with
     | Writer.Answered answer -> answer
     | Ended -> asked t keeper ~unavailable ask)
;;

let write t keeper ~by ~trace write =
  asked t keeper ~unavailable:(fun reason -> Machine.Unavailable reason) (fun writer ->
    Writer.write writer ~by ~trace write)
;;

let act_unavailable reason = Machine.Not_done (Act_unavailable reason)
let resume t keeper = asked t keeper ~unavailable:act_unavailable Writer.resume

let adopt t keeper ~by ~observed =
  asked t keeper ~unavailable:act_unavailable (fun writer -> Writer.adopt writer ~by ~observed)
;;

let restart_reading t keeper ~observed =
  asked t keeper ~unavailable:act_unavailable (fun writer ->
    Writer.restart_reading writer ~observed)
;;

let skip_item t keeper ~by ~target =
  asked t keeper ~unavailable:act_unavailable (fun writer -> Writer.skip_item writer ~by ~target)
;;

let skip_line t keeper ~offset =
  asked t keeper ~unavailable:act_unavailable (fun writer -> Writer.skip_line writer ~offset)
;;

let retire_writer t keeper writer =
  let retirement = Writer.retire writer in
  (match retirement with
   | Retired_now ->
     if is_closed t || Pending_molt_lattice.is_bottom (Writer.handoff writer)
        || not (t.registered keeper)
     then forget t keeper writer
     else ignore (ensure t keeper : (Writer.t, Machine.unavailable) result)
   | Still_registered -> ());
  retirement
;;

(* Membership first, then the current entry. A writer can publish and
   boot before the membership check finishes. After waiting for one
   writer, repeat both reads in case its successor took the slot. *)
let rec retire t keeper =
  let registered = t.registered keeper in
  let current = By_keeper.find_opt keeper (Atomic.get t.writers) in
  match Registry.removal registered current with
  | Protected -> Writer.Still_registered
  | Release -> Writer.Retired_now
  | Wait writer ->
    (match retire_writer t keeper writer with
     | Still_registered -> Writer.Still_registered
     | Retired_now -> retire t keeper)
;;

let turn_closed t keeper = Result.iter Writer.turn_closed (ensure t keeper)

(* The value is set before any writer is told, and a writer reads it only
   when it takes a hint. A writer that still awaits its first request
   samples this value or a newer one on that request. *)
let declaration_changed t declared =
  Atomic.set t.declared declared;
  By_keeper.iter
    (fun (_ : string) writer -> Writer.declaration_changed writer)
    (Atomic.get t.writers)
;;

let run_retirement t keeper writer =
  Fun.protect ~finally:(fun () -> release_retiring t keeper) @@ fun () ->
  try ignore (retire_writer t keeper writer : Writer.retirement) with
  | exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    (* The retired entry retains unissued work. A later lookup can
       confirm membership without stopping unrelated owners. *)
    Log.Keeper.warn ~keeper_name:keeper
      "librarian asynchronous retirement interrupted: %s" (Printexc.to_string exn)
;;

let spawn t job =
  let started = ref false in
  let run () =
    started := true;
    (match Owner.route (is_closed t) job with
     | Run writer -> Writer.run writer
     | Wait (keeper, writer) -> run_retirement t keeper writer
     | Abort writer -> Writer.abort_unstarted writer
     | Release keeper -> release_retiring t keeper);
    `Stop_daemon
  in
  match Eio.Fiber.fork_daemon ~sw:t.sw run with
  | () -> if not !started && is_closed t then drop t job
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    if not !started then drop t job;
    Printexc.raise_with_backtrace exn bt
;;

let create ~sw ~now ~registered ~place ~stores ~ask ~ask_room ~start_turn_log =
  let t =
    { sw
    ; on_world_promotions = Atomic.make None
    ; now
    ; registered
    ; place
    ; stores
    ; ask
    ; ask_room
    ; start_turn_log
    ; declared = Atomic.make None
    ; writers = Atomic.make By_keeper.empty
    ; retiring = Atomic.make StringSet.empty
    ; to_run = Eio.Stream.create max_int
    ; closed = Atomic.make (Option.is_some (Eio.Switch.get_error sw))
    }
  in
  if not (Atomic.get t.closed)
  then (
    Eio.Switch.on_release sw (fun () ->
      Atomic.set t.closed true;
      drain_unstarted t);
    (* The callers of [pulse] and [ensure] may be on a different
       domain. Only the owner may fork on [sw]. *)
    let spawner_started = Atomic.make false in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Atomic.set spawner_started true;
      Fun.protect
        ~finally:(fun () ->
          Atomic.set t.closed true;
          drain_unstarted t)
        (fun () ->
          let rec run_next () =
            let job = Eio.Stream.take t.to_run in
            spawn t job;
            run_next ()
          in
          run_next ()));
    if (not (Atomic.get spawner_started)) && Option.is_some (Eio.Switch.get_error sw)
    then Atomic.set t.closed true);
  t
;;

let rec claim_retiring t keeper =
  let cur = Atomic.get t.retiring in
  let claimed = StringSet.mem keeper cur in
  if not (Owner.eligible (is_closed t) claimed (fun () -> t.registered keeper))
  then false
  else if Atomic.compare_and_set t.retiring cur (StringSet.add keeper cur)
  then true
  else claim_retiring t keeper
;;

let pulse t keepers =
  let failed keeper operation exn =
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Log.Keeper.warn ~keeper_name:keeper "librarian pulse %s failed: %s"
      operation (Printexc.to_string exn)
  in
  List.iter
    (fun keeper ->
       match ensure t keeper with
       | Ok writer -> Writer.pulse writer
       | Error _ -> ()
       | exception exn -> failed keeper "lookup" exn)
    keepers;
  By_keeper.iter
    (fun keeper writer ->
       match claim_retiring t keeper with
       | false -> ()
       | true -> ignore (enqueue t (Owner.Retire (keeper, writer)) : bool)
       | exception exn -> failed keeper "retirement lookup" exn)
    (Atomic.get t.writers)
;;

let accepts_molt t keeper = not (is_closed t) && t.registered keeper

let rec request_molt t keeper ~trigger =
  match ensure t keeper with
  | Error _ -> false
  | Ok writer ->
    accepts_molt t keeper
    && (Writer.offer_molt writer ~trigger || request_molt t keeper ~trigger)
;;

let compaction_epoch_advanced t keeper ~epoch_id =
  let trigger = Librarian_lifecycle.Compaction_epoch_advanced { epoch_id } in
  ignore (request_molt t keeper ~trigger : bool)
;;

let is_stopped t keeper =
  match By_keeper.find_opt keeper (Atomic.get t.writers) with
  | None -> false
  | Some writer ->
    (match Writer.status writer with
     | Stopped _ -> true
     | Booting | Open _ | Retired -> false)
;;

let observe t keeper : Writer.observation =
  if is_closed t then Unchecked Offline
  else
    match By_keeper.find_opt keeper (Atomic.get t.writers) with
    | None -> Unchecked Not_started
    | Some writer -> Writer.observe writer
;;

let await_publication t keeper =
  if not (is_closed t) then
    Option.iter Writer.await_publication (By_keeper.find_opt keeper (Atomic.get t.writers))
;;

let statuses t =
  List.map
    (fun (keeper, writer) -> keeper, Writer.status writer)
    (By_keeper.bindings (Atomic.get t.writers))
;;

let held t =
  List.map
    (fun (keeper, writer) -> keeper, Writer.held writer)
    (By_keeper.bindings (Atomic.get t.writers))
;;
