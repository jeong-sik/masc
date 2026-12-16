module Store = Keeper_fork_store
module Preference = Keeper_fork_preference
module Laws = Keeper_fork_laws

type effect_result =
  | Confirmed of string
  | Not_applied of string
  | Unconfirmed of string

type capture =
  | Question of Keeper_fork.invitation * string
  | Not_available
  | Refusal of string

type failure =
  | Revalidate_before_model
  | Station_unavailable
  | Reservation_released
  | Reservation_unavailable of string
  | Rejected of string

let request_guard recheck =
  let refused = ref None in
  let lock = Eio.Mutex.create () in
  let check () = match recheck () with Ok () -> None | Error why -> Some why in
  fun () ->
    (* A transport deadline can interrupt the read. The only mutation
       happens after it returns and cannot yield. On exception the old
       observation remains valid and the lock must remain usable. *)
    Eio.Mutex.use_ro lock (fun () ->
      match Laws.before_request !refused check with
      | None -> Ok ()
      | Some why as denial -> refused := denial; Error why)
;;

type plan =
  | Proposal of Keeper_fork.draft
  | Authorized_effect of Keeper_fork.draft * (Store.row -> effect_result)
  | Failed of failure

type preflight = Wait_for_station | Prepared of (Store.row -> plan)

type io = { run : 'a. (unit -> 'a) -> 'a }

type owner = { trace : string; uid : string option; current : unit -> bool }

type hooks =
  { now : unit -> float
  ; io : io
  ; slots : keeper:string -> int
  ; active_owner : keeper:string -> owner option
  ; capture : Store.row -> capture
  ; panel : owner:owner -> same_station:(unit -> bool) -> Store.row -> preflight
  ; prepare : owner:owner -> Store.row -> plan
  ; deliver : Store.row -> receipt:string -> (string, string) result
  ; observe : Store.row -> string option
  ; error : keeper:string option -> string -> unit
  }


module Stations = Map.Make (String)

type t =
  { store : Store.t
  ; hooks : hooks
  ; changed : keeper:string -> unit
  ; released : keeper:string -> unit
  ; requested : bool Atomic.t
  ; sleep : float -> unit
  ; monotonic_ns : unit -> int64
  ; maintenance : int Atomic.t
  ; stations : int Stations.t Atomic.t
  ; work : Eio.Semaphore.t
  }

let store t = t.store

let signal t =
  if Atomic.compare_and_set t.requested false true then Eio.Semaphore.release t.work
;;

(* Only an external readiness hint starts a new attempt for an unavailable
   station. Completing a sibling must never make a tight retry loop. *)
let pulse t = Atomic.incr t.maintenance; signal t

let version changes installation =
  Option.value ~default:0 (Stations.find_opt installation changes)
;;

let station_changed t ~installation =
  let rec update () =
    let before = Atomic.get t.stations in
    let after = Stations.add installation (1 + version before installation) before in
    if not (Atomic.compare_and_set t.stations before after) then update ()
  in
  update ();
  signal t
;;

let inventory t installation = version (Atomic.get t.stations) installation
let generation t installation = Atomic.get t.maintenance,inventory t installation

let notify t ~keeper =
  match t.changed ~keeper with
  | () -> ()
  | exception _ ->
    (try t.hooks.error ~keeper:(Some keeper) "fork observer failed" with _ -> ())
;;

let committed t = function
  | Error _ as result -> result
  | Ok (row : Store.row) as result -> notify t ~keeper:row.input.keeper; result
;;

(* A lost return from the I/O host is not proof of rejection. Only the
   original immutable input in this exact store can recover the receipt.
   Never reissue a write as part of that check. *)
let recover_submit t (input:Keeper_fork.input) error =
  let keeper = input.keeper and id = Keeper_fork.id input in
  match t.hooks.io.run (fun () -> Store.get t.store ~keeper ~id) with
  | Ok (Some row) ->
    if String.equal row.admission_digest (Keeper_fork.digest (Keeper_fork.input_to_json input)) then (
      notify t ~keeper;
      Ok (Store.Existing row))
    else Error Store.Input_conflict
  | Ok None | Error _ -> Error error
  | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
  | exception _ -> Error error
;;

let submit t input =
  let now = t.hooks.now () in
  Fun.protect ~finally:(fun () -> signal t) (fun () ->
    match t.hooks.io.run (fun () -> Store.submit t.store ~now input) with
    | Ok (Created _) as result -> notify t ~keeper:input.keeper; result
    | Error (Unavailable _ as error) -> recover_submit t input error
    | Ok (Existing _) | Error (Invalid _ | Corrupt _ | Input_conflict | Stale_revision
                               | Invalid_transition | Receipt_mismatch) as result -> result
    | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
    | exception _ -> recover_submit t input (Store.Unavailable "fork admission acknowledgement lost"))
;;

let released t (r:Store.row) =
  match r.input.source with
  | Dialogue _ ->
    (match t.released ~keeper:r.input.keeper with
     | () -> ()
     | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
     | exception _ -> t.hooks.error ~keeper:(Some r.input.keeper) "channel release notification failed")
  | Thought _ | Panel _ | Panel_delivery _ -> ()
;;

let change t row c =
  let now = t.hooks.now () in
  let result = t.hooks.io.run (fun () -> Store.change t.store ~now row c) |> committed t in
  (match result with
   | Ok next when Laws.writer_left_room row.phase next.phase ->
     (* A retired writer will never join the new owner's transcript. *)
     (match row.input.source with
      | Dialogue _ ->
        (match t.hooks.active_owner ~keeper:row.input.keeper with
         | Some owner when Keeper_fork.owned ~trace:owner.trace ~uid:owner.uid row.input -> ()
         | Some _ | None -> released t row)
      | Thought _ | Panel _ | Panel_delivery _ -> ())
   | Ok _ | Error _ -> ());
  result
;;

let cancel t row =
  let now = t.hooks.now () in
  let result = t.hooks.io.run (fun () -> Store.request_cancel t.store ~now row) |> committed t in
  signal t;
  result
;;

(* Only the supervisor's domain accesses these reservations. No request
   fiber is an ancestor of an execution, including its ambient bindings. *)
type station = string * string * string

type window =
  { owner : owner
  ; mutable batch : int
  ; preference : Preference.t
  }

type prepared =
  { window : window
  ; same_station : unit -> bool
  ; row : Store.row
  ; run : Store.row -> plan
  ; observed : Preference.duration
  }

module Deliveries = Hashtbl.Make(struct
  type t = string * string * string Laws.conversation_key option
  let equal (a,b,x) (c,d,y) =
    String.equal a c && String.equal b d && Laws.shares_destination String.equal x y
  let hash = Hashtbl.hash
end)

let destination (r : Store.row) =
  let target = match r.input.source with
    | Dialogue d -> Some (Keeper_fork_dialogue.key d.address)
    | Thought _ | Panel _ | Panel_delivery _ -> None in
  r.input.keeper,r.input.trace,target
;;

type handoffs = {waiting:Store.row Queue.t; mutable active:int; mutable capacity:int}

type live =
  { handoffs : (string, handoffs) Hashtbl.t
  ; writers : (string, Store.row * unit Eio.Promise.u) Hashtbl.t
  ; delivering : unit Deliveries.t
  ; observing : (string * string, unit) Hashtbl.t
  ; capturing : (station, unit) Hashtbl.t
  ; querying : (station, unit) Hashtbl.t
  ; prepared : (string, prepared) Hashtbl.t
  ; deferred : (string, string * (int * int)) Hashtbl.t
  ; journal : (string, string * int * Laws.journal_gate) Hashtbl.t
  ; windows : (string * string, window) Hashtbl.t
  ; displaced : (string, string * int64 * Preference.allowance) Hashtbl.t
  }

let deferred t live installation (r : Store.row) =
  Hashtbl.find_opt live.deferred r.id = Some (r.input.keeper,generation t installation)
;;

let defer live generation (r : Store.row) =
  Hashtbl.replace live.deferred r.id (r.input.keeper,generation)
;;

(* Only this supervisor launches children. Mark a key before launch and
   keep it in the scan even if the child exits while the scan is in I/O.
   A stale row can then neither repeat an acknowledgement nor re-read
   an invitation that was already sealed. *)
let reserve_key ~seen ~busy ~mark key =
  let available = Laws.may_launch (seen key) (busy key) in
  if available then mark key ();
  available
;;

let reservation table =
  let seen = Hashtbl.copy table in
  reserve_key ~seen:(Hashtbl.mem seen) ~busy:(Hashtbl.mem table) ~mark:(Hashtbl.add seen)
;;

(* Each read stage gets capacity for one candidate per slot plus one
   lookahead. A single slow installation cannot monopolize the reads
   of a one-slot Keeper. A station still has at most one read per stage. *)
let read_reservation ~keeper ~owner table =
  let reserve = reservation table in
  let active = ref (Hashtbl.fold (fun key _ count ->
      if String.equal keeper (owner key) then count + 1 else count) table 0) in
  fun ~slots key ->
    if !active > slots || not (reserve key) then false
    else (incr active; true)
;;

let report t ?keeper detail =
  match t.hooks.error ~keeper detail with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
  | exception _ -> ()
;;

let protect t ?keeper f =
  match f () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
  | exception exn -> report t ?keeper (Printexc.to_string exn)
;;

let write_error t (r : Store.row) = function
  | Store.Stale_revision ->
    (* A concurrent stop or confirmation won. Reload after this writer leaves. *)
    true
  | (Invalid _ | Unavailable _ | Corrupt _ | Input_conflict
    | Invalid_transition | Receipt_mismatch) as error ->
    report t ~keeper:r.input.keeper (Store.describe error);
    false
;;

let finish t (r : Store.row) update =
  match change t r update with
  | Ok _ -> true
  | Error error -> write_error t r error
;;

(* Journal availability is separate from an unavailable station.
   The ticket keeps its history across new claims and station changes.
   A maintenance pulse permits another observation of the journal. *)
let journal_gate t live (r : Store.row) =
  match Hashtbl.find_opt live.journal r.id with
  | Some (_,epoch,gate) when epoch = Atomic.get t.maintenance -> gate
  | Some _ | None -> Laws.Available
;;

let recover t live (r : Store.row) reason =
  match change t r (Writer_exited reason) with
  | Error error -> write_error t r error
  | Ok row ->
    (* [change] replays and compares the original row before commit.
       A stale revision may wake discovery, but cannot open this gate. *)
    (match Hashtbl.find_opt live.journal row.id with
     | Some (keeper,epoch,gate) ->
       Hashtbl.replace live.journal row.id (keeper,epoch,Laws.recovery_committed gate row.phase)
     | None -> ());
    true
;;

let current t (r : Store.row) =
  Option.exists (fun o -> Keeper_fork.owned ~trace:o.trace ~uid:o.uid r.input && o.current ())
    (t.hooks.active_owner ~keeper:r.input.keeper)
;;

let compute t live ~owner ~same_station run (r : Store.row) stopped =
  let unavailable detail =
    let epoch = Atomic.get t.maintenance in
    let gate = Laws.lost_read (journal_gate t live r) in
    Hashtbl.replace live.journal r.id (r.input.keeper,epoch,gate);
    report t ~keeper:r.input.keeper detail;
    ignore (recover t live r "model reservation could not be read" : bool);
    (* Even when the recovery write failed, departure of this writer
       warrants one discovery. If the journal is still unavailable the
       reconciler cannot signal itself. *)
    true
  in
  (* A station notification arriving while the last read is blocked is
     already grounds to retry. Take its generation before yielding. *)
  let station_generation = match r.input.source with
    | Panel p -> Some (generation t p.installation)
    | Dialogue _ | Panel_delivery _ | Thought _ -> None in
  let prepare () =
    match run r with
    | plan -> Some plan
    | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
    | exception exn -> Some (Failed (Rejected (Printexc.to_string exn)))
  in
  let interrupted () = Eio.Promise.await stopped; None in
  match t.hooks.io.run (fun () -> Store.can_compute t.store r) with
  | Error (Unavailable _ as error) -> unavailable (Store.describe error)
  | Error ((Invalid _ | Corrupt _ | Input_conflict | Stale_revision | Invalid_transition
           | Receipt_mismatch) as error) -> write_error t r error
  | Ok allowed ->
  let owner_valid = current t r && owner.current () in
  match Laws.model_admission allowed owner_valid (same_station ()) with
  | Released -> true
  | Revalidate ->
    finish t r (Writer_exited "owner or station changed before model dispatch")
  | Run ->
  match Eio.Fiber.first prepare interrupted with
  | None -> true
  | Some (Failed Reservation_released) -> true
  | Some (Failed (Reservation_unavailable detail)) -> unavailable detail
  | Some (Failed Station_unavailable) ->
    (match station_generation with
     | Some at_start ->
       defer live at_start r;
       finish t r (Writer_exited "station unavailable at model admission")
     | None -> finish t r (Refused "no station for this reservation"))
  | Some (Failed Revalidate_before_model) ->
    finish t r (Writer_exited "owner or station changed at model admission")
  | Some (Failed (Rejected reason)) -> finish t r (Refused reason)
  | Some (Proposal draft) ->
    (match r.input.source with
     | Dialogue _ -> finish t r (Refused "a channel answer requires delivery")
     | Thought _ | Panel _ | Panel_delivery _ -> finish t r (Propose draft))
  | Some (Authorized_effect _) when not (current t r && owner.current () && same_station ()) ->
    finish t r (Writer_exited "owner or station changed before effect intent")
  | Some (Authorized_effect (draft, issue)) ->
    (match change t r (Begin_effect (draft, Authorized)) with
     | Error error -> write_error t r error
     | Ok sending ->
       let update =
         if not (current t r && owner.current () && same_station ()) then Store.Refused "Keeper lifetime no longer active"
         else match issue sending with
         | Confirmed receipt -> Store.Applied receipt
         | Not_applied reason -> Refused reason
         | Unconfirmed reason -> Outcome_unknown reason
         | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
         | exception exn -> Outcome_unknown (Printexc.to_string exn)
       in
       finish t sending update)
;;

let deliver t (r : Store.row) =
  if not (current t r) then false
  else match Store.receipt r with
  | None -> report t ~keeper:r.input.keeper "ready fork has no receipt"; false
  | Some receipt ->
    let result =
      match t.hooks.deliver r ~receipt with
      | result -> result
      | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
      | exception exn -> Error (Printexc.to_string exn)
    in
    (match result with
     | Ok proof when String.equal receipt proof ->
       let now = t.hooks.now () in
       (match t.hooks.io.run (fun () -> Store.accept_receipt t.store ~now r proof) |> committed t with
        | Ok joined ->
          if not (Store.held joined) then released t joined;
          true
        | Error error -> write_error t r error)
     | Ok _ | Error _ ->
       let detail = match result with
         | Ok _ -> Store.describe Receipt_mismatch
         | Error s -> s in
       report t ~keeper:r.input.keeper detail;
       (match r.last_delivery_failure with
        | Some (_, previous) when String.equal previous detail -> ()
        | None | Some _ -> ignore (finish t r (Delivery_failed detail) : bool));
       false)
;;

let observe t (r : Store.row) =
  if Option.is_none (t.hooks.active_owner ~keeper:r.input.keeper) then false
  else match t.hooks.observe r with
  | None -> false
  | Some evidence ->
    let now = t.hooks.now () in
    match t.hooks.io.run (fun () -> Store.confirm_closed t.store ~now r evidence) |> committed t with
    | Ok _ -> true
    | Error error -> write_error t r error
;;

let launch_reserved t ~sw ~keeper ~release f =
  Eio.Fiber.fork ~sw (fun () ->
    protect t ~keeper (fun () ->
      let again = Fun.protect ~finally:release (fun () ->
        Eio.Fiber.yield ();
        f ()) in
      if again then signal t))
;;

let launch t ~sw ~keeper table key value f =
  Eio.Switch.check sw;
  Hashtbl.add table key value;
  launch_reserved t ~sw ~keeper ~release:(fun () -> Hashtbl.remove table key) f
;;

(* A question lost the last slot during a successful read. Remember
   just the observed allowance for this waiting revision. *)
let allowance live (r : Store.row) =
  match Hashtbl.find_opt live.displaced r.id with
  | Some (_,rev,prior) when Int64.equal rev r.revision -> Some prior
  | Some _ | None -> None
;;

let displaced live (r : Store.row) observed =
  let next = Preference.extend (allowance live r) observed in
  Hashtbl.replace live.displaced r.id (r.input.keeper,r.revision,next)
;;

let lose_capacity live window (rows : Store.row list) =
  window.batch <- window.batch + 1;
  List.iter (fun (r:Store.row) ->
    match Hashtbl.find_opt live.prepared r.id with
    | None -> ()
    | Some checked ->
      if checked.window == window && Int64.equal checked.row.revision r.revision then
        displaced live r checked.observed;
      Hashtbl.remove live.prepared r.id) rows
;;

let fill t ~sw live ~window ~mine ~room ~keeper ~trace ~slots ~blocked candidates =
  let prepared = List.map fst candidates in
  let jobs = Hashtbl.create (List.length candidates) in
  List.iter (fun ((r : Store.row),job) -> Hashtbl.add jobs r.id job) candidates;
  let now = t.hooks.now () in
  match t.hooks.io.run (fun () ->
      Store.claim_pass ?uid:window.owner.uid t.store ~keeper ~trace ~slots ~now ~blocked ~prepared) with
  | Error error ->
    Hashtbl.remove live.windows (keeper,trace);
    List.iter (fun (r:Store.row) -> Hashtbl.remove live.prepared r.id) mine;
    report t ~keeper (Store.describe error)
  | Ok claimed ->
    if not (List.is_empty claimed) then notify t ~keeper;
    (* A preflight is single use. A ready question displaced by an
       earlier ticket must be re-read when there is room. *)
    if List.length claimed >= room then lose_capacity live window mine;
    List.iter (fun (r : Store.row) -> Hashtbl.remove live.prepared r.id) prepared;
    List.iter (fun (r : Store.row) ->
      Hashtbl.remove live.displaced r.id;
      let run,same_station = Hashtbl.find jobs r.id in
      let stopped, stop = Eio.Promise.create () in
      launch t ~sw ~keeper live.writers r.id (r,stop) (fun () ->
        compute t live ~owner:window.owner ~same_station run r stopped))
      claimed
;;

let read_question t ~sw live ~owner ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let station = keeper,r.input.trace,installation in
  if not (deferred t live installation r) && reserve station then
    launch t ~sw ~keeper live.capturing station () (fun () ->
      let generation = generation t installation in
      if not (current t r && owner.current ()) then false
      else
        let result = t.hooks.capture r in
        if not (current t r && owner.current ()) || snd generation <> inventory t installation then true
        else match result with
          | Not_available -> defer live generation r; true
          | Refusal reason -> finish t r (Refused reason)
          | Question (invitation,context) -> finish t r (Capture (invitation,context)))
;;

(* Validate the question outside every slot. No read is launched for a
   second ticket in the same conversation. A slot grant includes the
   validated row revision in the transaction which makes it Running. *)
let preflight t ~sw live ~window ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let station = keeper,r.input.trace,installation in
  if not (deferred t live installation r) && reserve station then (
    (* Take both versions before yielding. Another admission can take
       the last slot before this child even begins its read. *)
    let batch = window.batch and generation = generation t installation in
    let check = Preference.begin_check window.preference ~sw ~sleep:t.sleep
        ~monotonic_ns:t.monotonic_ns ~signal:(fun () -> signal t) ~id:r.id (allowance live r) in
    launch t ~sw ~keeper live.querying station () (fun () ->
      Fun.protect ~finally:(fun () -> Preference.release check) (fun () ->
        let owner = window.owner in
        if not (current t r && owner.current ()) then false
        else
          let same_station () = inventory t installation = snd generation in
          let result = match t.hooks.panel ~owner ~same_station r with
            | result -> result
            | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
            | exception exn ->
              (* Defer before releasing a preference. The release itself
                 signals the next pass, which must not repeat a failed read. *)
              defer live generation r;
              report t ~keeper (Printexc.to_string exn);
              Wait_for_station in
          if not (current t r && owner.current () && Option.exists ((==) window)
              (Hashtbl.find_opt live.windows (keeper,r.input.trace))) then true
          else match result with
            | Wait_for_station ->
              defer live generation r;
              true
            | Prepared run ->
              if snd generation = inventory t installation then (
                let observed = Preference.elapsed check in
                if batch <> window.batch then displaced live r observed
                else Hashtbl.replace live.prepared r.id
                  {window;same_station;row=r;run;observed});
              true)))
;;

let inspect_hold t ~sw live ~reserve ~installation (r : Store.row) =
  let keeper = r.input.keeper in
  let key = keeper,installation in
  if not (deferred t live installation r) && reserve key then
    launch t ~sw ~keeper live.observing key () (fun () ->
      let generation = generation t installation in
      if observe t r then true
      else (
        (* Check each old destination once per readiness generation. The
           next scan can inspect another key on that station. *)
        defer live generation r;
        true))
;;

(* Only the supervisor owns launches. A writer missing from both the
   live and the pre-read set exited in a previous process. *)
let reconcile t live ~absent (r : Store.row) =
  match r.phase with
  | Running | Stopping | Dispatching _ ->
    (match Hashtbl.find_opt live.writers r.id with
     | Some (_,stop) ->
       if r.phase = Stopping then ignore (Eio.Promise.try_resolve stop () : bool)
     | None ->
       if absent r.id && recover t live r "writer exited before settlement" then signal t)
  | Ready _ | Joined _ | Awaiting_snapshot | Waiting -> ()
;;

(* A burst of completed channel replies must not allocate a fiber
   per room. Reservations are still per destination, and the parent
   queue never waits for a channel worker. *)
let enqueue_transcript ~keeper live ~capacity row =
  let jobs = match Hashtbl.find_opt live.handoffs keeper with
    | Some jobs -> jobs
    | None ->
      let jobs = {waiting=Queue.create ();active=0;capacity} in
      Hashtbl.add live.handoffs keeper jobs;
      jobs in
  Queue.add row jobs.waiting
;;

let start_handoffs t ~sw ~keeper live jobs =
  let rec worker () =
    if jobs.active <= jobs.capacity then
      match Queue.take_opt jobs.waiting with
      | None -> ()
      | Some row ->
        protect t ~keeper (fun () ->
          let release () = Deliveries.remove live.delivering (destination row) in
          if Fun.protect ~finally:release (fun () -> Eio.Fiber.yield (); deliver t row)
          then signal t);
        worker () in
  let finish () =
    jobs.active <- jobs.active - 1;
    if jobs.active=0 && Queue.is_empty jobs.waiting then Hashtbl.remove live.handoffs keeper in
  while jobs.active < jobs.capacity && not (Queue.is_empty jobs.waiting) do
    Eio.Switch.check sw;
    jobs.active <- jobs.active + 1;
    Eio.Fiber.fork ~sw (fun () -> Fun.protect ~finally:finish worker)
  done
;;

let discover_keeper t ~sw live ~present ~traces ~unread keeper =
  let station (k,_,_) = k in
  let seen = Deliveries.copy live.delivering in
  let can_deliver = reserve_key ~seen:(Deliveries.mem seen)
      ~busy:(Deliveries.mem live.delivering) ~mark:(Deliveries.add seen) in
  let capture = read_reservation ~keeper ~owner:station live.capturing in
  let query = read_reservation ~keeper ~owner:station live.querying in
  let observe = read_reservation ~keeper ~owner:fst live.observing in
  let starting = Hashtbl.copy live.writers in
  let absent id = Keeper_fork_laws.may_launch
      (Hashtbl.mem starting id) (Hashtbl.mem live.writers id) in
  match t.hooks.io.run (fun () -> Store.pending_for t.store ~keeper) with
  | Error error -> report t ~keeper (Store.describe error)
  | Ok rows ->
    Hashtbl.remove unread keeper;
    List.iter (fun (r : Store.row) ->
      Hashtbl.replace present r.id (r.revision,r.phase = Waiting);
      protect t ~keeper (fun () -> reconcile t live ~absent r)) rows;
    let current = t.hooks.active_owner ~keeper in
    let visible (row : Store.row) =
      Option.exists (fun o -> Keeper_fork.owned ~trace:o.trace ~uid:o.uid row.input) current in
    let mine = List.filter visible rows in
    let slots = if Option.is_some current then t.hooks.slots ~keeper else 0 in
    (* Even a completely reserved backlog must react to a new limit.
       Existing writers finish the row they already own. *)
    let capacity = Laws.handoff_capacity slots in
    Option.iter (fun jobs -> jobs.capacity <- capacity) (Hashtbl.find_opt live.handoffs keeper);
    (* Prepared closures hold a private snapshot and the original live
       export. Never retain them on a pause or across a lifetime change. *)
    List.iter (fun (r : Store.row) ->
      if not (visible r && r.phase = Waiting) then Hashtbl.remove live.prepared r.id) rows;
    (* The journal preserves one settlement order. The first unacknowledged
       row owns its destination until it succeeds. Transcript storage for
       one room cannot prevent the parent queue or another room advancing. *)
    List.iter (fun r ->
      let key = destination r in
      if can_deliver key then (
        Eio.Switch.check sw;
        Deliveries.add live.delivering key ();
        match r.input.source with
        | Dialogue _ -> enqueue_transcript ~keeper live ~capacity r
        | Thought _ | Panel_delivery _ | Panel _ ->
          launch_reserved t ~sw ~keeper ~release:(fun () -> Deliveries.remove live.delivering key)
            (fun () -> deliver t r))) (Store.ready_in_order mine);
    Option.iter (start_handoffs t ~sw ~keeper live) (Hashtbl.find_opt live.handoffs keeper);
    match current with
    | None -> ()
    | Some owner ->
      let trace = owner.trace in
      Hashtbl.replace traces (keeper,trace) ();
      let window = match Hashtbl.find_opt live.windows (keeper,trace) with
        | Some w when w.owner.uid = owner.uid && w.owner.current () -> w
        | Some _ | None ->
          List.iter (fun (r:Store.row) -> Hashtbl.remove live.prepared r.id) mine;
          let w = {owner;batch=0;preference=Preference.create ()} in
          Hashtbl.replace live.windows (keeper,trace) w; w in
      let seen = Hashtbl.create 16 and stations = Hashtbl.create 4 in
      let busy = ref 0 and blocked = ref [] in
      List.iter (fun (r : Store.row) ->
        if Keeper_fork_laws.occupied r.phase then incr busy;
        if Store.held r || Keeper_fork_laws.occupied r.phase || not (absent r.id) then
          blocked := Keeper_fork.resource r.input :: !blocked;
        match r.input.source with
        | Panel p when Store.held r ->
          inspect_hold t ~sw live ~reserve:(observe ~slots) ~installation:p.installation r
        | Dialogue _ | Panel _ | Panel_delivery _ | Thought _ -> ()) rows;
      let room = slots - !busy in
      let candidates = ref [] and offered = ref 0 in
      let offer job = incr offered; candidates := job :: !candidates in
      let consider (r : Store.row) =
        let key = Keeper_fork.resource r.input in
        if !offered < room && not (Hashtbl.mem seen key)
           && not (List.exists (Keeper_fork.same_resource key) !blocked) then (
          Hashtbl.add seen key ();
          (* A parked head cannot be overtaken on the same resource.
             Cancellation, writer recovery and handoff never wait here. *)
          if Laws.can_recheck (journal_gate t live r) then match r.input.source with
          | Thought _ | Dialogue _ -> offer (r,(t.hooks.prepare ~owner,(fun () -> true)))
          | Panel p ->
            (match Hashtbl.find_opt live.prepared r.id with
             | Some checked
               when checked.window == window && checked.same_station ()
                    && Int64.equal checked.row.revision r.revision ->
               offer (checked.row,(checked.run,checked.same_station))
             | None | Some _ ->
               Hashtbl.remove live.prepared r.id;
               preflight t ~sw live ~window ~reserve:(query ~slots)
                   ~installation:p.installation r)
          | Panel_delivery _ -> ())
      in
      if room <= 0 then lose_capacity live window mine;
      if slots > 0 then List.iter (fun (r : Store.row) ->
        match r.input.source,r.phase with
        | Panel_delivery p, Awaiting_snapshot when not (Hashtbl.mem stations p.installation) ->
          Hashtbl.add stations p.installation ();
          read_question t ~sw live ~owner ~reserve:(capture ~slots) ~installation:p.installation r
        | (Thought _ | Panel _ | Panel_delivery _ | Dialogue _), Waiting -> consider r
        | (Thought _ | Panel _ | Panel_delivery _ | Dialogue _),
          (Awaiting_snapshot | Running | Stopping | Dispatching _ | Ready _ | Joined _) -> ()) mine;
      let limit = match Preference.preferred window.preference with
        | Some id when List.exists (fun (r:Store.row) -> r.id = id && r.phase = Waiting) mine ->
          slots - 1
        | Some _ | None -> slots in
      if !candidates <> [] && limit > !busy && window.owner.current () then
        fill t ~sw live ~window ~mine ~room ~keeper ~trace ~slots:limit ~blocked:!blocked
          (List.rev !candidates)
;;

let discover t ~sw live =
  let invalidate () = Hashtbl.clear live.prepared; Hashtbl.clear live.windows in
  match t.hooks.io.run (fun () -> Store.owners t.store) with
  | exception exn -> invalidate (); raise exn
  | Error error -> invalidate (); report t (Store.describe error)
  | Ok owners ->
    let present = Hashtbl.create 32 and traces = Hashtbl.create 16 in
    let unread = Hashtbl.create 16 in
    List.iter (fun keeper ->
      Hashtbl.add unread keeper ();
      protect t ~keeper (fun () -> discover_keeper t ~sw live ~present ~traces ~unread keeper)) owners;
    let retain predicate table =
      Hashtbl.filter_map_inplace (fun k v -> if predicate k v then Some v else None) table in
    (* A failed partition read invalidates private preflights but is
       not evidence of a cancelled ticket or an available station. *)
    retain (fun id item -> Hashtbl.mem present id && item.window.owner.current ()) live.prepared;
    retain (fun id (keeper,_) -> Hashtbl.mem unread keeper || Hashtbl.mem present id) live.deferred;
    retain (fun id (keeper,_,_) ->
      Hashtbl.mem unread keeper || Hashtbl.mem present id) live.journal;
    retain (fun id (keeper,revision,_) ->
      Hashtbl.mem unread keeper || Hashtbl.find_opt present id = Some (revision,true)) live.displaced;
    retain (fun k _ -> Hashtbl.mem traces k) live.windows
;;

(* The supervisor owns this table. A release during a mailbox call
   asks for one new observation after the call, irrespective of how
   many rooms joined in the meantime. Different Keepers never wait
   for the same mailbox. *)
let release_notifier ~sw ~report wake =
  let states = Hashtbl.create 16 in
  let get keeper = Option.value (Hashtbl.find_opt states keeper) ~default:Laws.Dormant in
  let set keeper next = Hashtbl.replace states keeper next in
  let rec drain keeper =
    (match wake ~keeper with
     | () -> ()
     | exception (Eio.Cancel.Cancelled _ as exn) when Eio.Fiber.is_cancelled () -> raise exn
     | exception exn ->
       (try report ~keeper:(Some keeper) (Printexc.to_string exn) with _ -> ()));
    match Laws.finish_release (get keeper) with
    | Dormant -> ()
    | (Notifying | Notify_again) as next -> set keeper next; drain keeper in
  fun ~keeper ->
    let before = get keeper in
    set keeper (Laws.signal_release before);
    if before = Dormant then
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Fun.protect ~finally:(fun () -> Hashtbl.remove states keeper) (fun () -> drain keeper);
        `Stop_daemon)
;;

let start ?(changed=fun ~keeper:_ -> ()) ?(released=fun ~keeper:_ -> ()) ?(sleep=Eio_unix.sleep) ?(monotonic_ns=Mtime_clock.elapsed_ns) ~sw store hooks =
  let released = release_notifier ~sw ~report:hooks.error released in
  let t = { store; hooks; changed; released; sleep; monotonic_ns; requested = Atomic.make false; maintenance = Atomic.make 0;
            stations = Atomic.make Stations.empty;
            work = Eio.Semaphore.make 0 } in
  Eio.Switch.check sw;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run ~name:"keeper-forks" (fun sw ->
      let live = { handoffs = Hashtbl.create 16; writers = Hashtbl.create 16; delivering = Deliveries.create 16;
                   observing = Hashtbl.create 16; capturing = Hashtbl.create 16;
                   querying = Hashtbl.create 16; prepared = Hashtbl.create 16;
                   deferred = Hashtbl.create 16; journal = Hashtbl.create 16; windows = Hashtbl.create 16;
                   displaced = Hashtbl.create 16 } in
      let rec loop () =
        Eio.Semaphore.acquire t.work;
        Atomic.set t.requested false;
        protect t (fun () -> discover t ~sw live);
        loop ()
      in loop ()));
  pulse t;
  t
;;
