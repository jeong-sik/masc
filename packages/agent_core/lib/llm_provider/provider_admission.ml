(** Per-endpoint admission of concurrent provider requests. See the .mli for
    the contract. *)

module State = Provider_admission_state

(* Stdlib.Mutex rather than Eio.Mutex: the critical section only swaps an
   immutable registry state and never switches fibers. A published allowance
   change also reconfigures its scheduler inside it, taking that scheduler's
   own short mutex and waking the waiters it grants, so schedulers take
   allowances in the order the registry records them. Scheduler creation,
   diagnostics, snapshots, and permit waiting remain outside it. *)
let state : Slot_scheduler.t State.t ref = ref State.empty
let state_mutex = Stdlib.Mutex.create ()

let endpoint_key (config : Provider_config.t) =
  State.key
    ~kind:(Provider_config.string_of_provider_kind config.kind)
    ~base_url:config.base_url
    ~secret:(Secret.identity config.api_key)
;;

let key_of_config (config : Provider_config.t) =
  match config.admission_account with
  | Some account -> State.account_key account
      ~kind:(Provider_config.string_of_provider_kind config.kind) ~base_url:config.base_url
  | None -> endpoint_key config
;;

let allowance_to_string (allowance : State.allowance) =
  match allowance.priority_run_limit with
  | None -> Printf.sprintf "max_concurrent_requests=%d" allowance.max
  | Some limit ->
    Printf.sprintf
      "max_concurrent_requests=%d admission_priority_run_limit=%d"
      allowance.max
      limit
;;

(* Two configs naming the same endpoint identity with different allowances
   have no precedence between them, so neither may run under the other's.
   The disagreement is a configuration error, raised here: before the permit
   is taken and therefore before any provider I/O. *)
let conflict_to_string ~kind ~base_url (conflict : State.conflict) =
  Printf.sprintf
    "Provider_admission: conflicting admission allowances for %s %s: one \
     config declares %s, another declares %s. Configs sharing admission \
     capacity must agree on its allowance."
    kind
    (Complete_common.sanitize_url_for_log base_url)
    (allowance_to_string conflict.authoritative)
    (allowance_to_string conflict.declared)
;;

let reject_conflict (config : Provider_config.t) =
  Option.iter (fun conflict ->
    invalid_arg
      (conflict_to_string
         ~kind:(Provider_config.string_of_provider_kind config.kind)
         ~base_url:config.base_url
         conflict))
;;

(* Set once, in a process whose permits another process counts. The schedulers
   are the pools it asked for. *)
type borrowing =
  { lender_of : State.key -> Slot_scheduler.lender
  ; schedulers : (State.key * Slot_scheduler.t) list Atomic.t
  }

let borrowing : borrowing option Atomic.t = Atomic.make None

let borrow_from lender_of =
  Slot_scheduler.hold_elsewhere ();
  Atomic.set borrowing (Some { lender_of; schedulers = Atomic.make [] })
;;

(* One scheduler per pool, so that requests of one pool share a queue here and
   one seat is known to be of the same pool as another. *)
let rec borrowed ({ lender_of; schedulers } as borrowing) key =
  let known = Atomic.get schedulers in
  match List.find_opt (fun (other, _) -> State.key_equal key other) known with
  | Some (_, scheduler) -> scheduler
  | None ->
    let scheduler = Slot_scheduler.borrowed (lender_of key) in
    if Atomic.compare_and_set schedulers known ((key, scheduler) :: known)
    then scheduler
    else borrowed borrowing key
;;

let new_scheduler (allowance : State.allowance) =
  Slot_scheduler.create ~max_slots:allowance.max ~priority_run_limit:allowance.priority_run_limit
;;

(* max >= 1 and a declared run limit >= 1 are enforced by
   Complete_common.validate_all before any dispatch reaches this point;
   Slot_scheduler.create re-checks and raises on a bypassing caller rather
   than admitting silently. *)
let allowance_of_config (config : Provider_config.t) ~max : State.allowance =
  { max; priority_run_limit = config.admission_priority_run_limit }
;;

type disagreement_reason =
  | Different_allowances
  | Different_account_assignments of (string * Provider_config.Admission_account.t option) list

type allowance_disagreement =
  { reason : disagreement_reason
  ; kind : string
  ; base_url : string
  ; declarations : (string * State.allowance) list
  }

type published_allowances = (State.key * State.allowance) list

(* A physical endpoint may have several model bindings, and a named account
   may span several physical endpoints. Both declarations must be coherent
   before any scheduler is published. Preserve labels and their source order. *)
let group_by key_of declarations =
  List.fold_left
    (fun groups ((_, config, _) as declaration) ->
      let key = key_of config in
      let rec add = function
        | [] -> [ key, [ declaration ] ]
        | (other, rows) :: rest when State.key_equal key other ->
          (other, declaration :: rows) :: rest
        | group :: rest -> group :: add rest
      in
      add groups)
    [] declarations
  |> List.map (fun (key, rows) -> key, List.rev rows)
;;

let allowances_of_configs labelled =
  let admitted =
    List.filter_map
      (fun (label, (config : Provider_config.t)) ->
        Option.map (fun max -> label, config, allowance_of_config config ~max)
          config.max_concurrent_requests)
      labelled
  in
  let disagreement reason (config : Provider_config.t) rows =
    { reason
    ; kind = Provider_config.string_of_provider_kind config.kind
    ; base_url = Complete_common.sanitize_url_for_log config.base_url
    ; declarations = List.map (fun (label, _, allowance) -> label, allowance) rows
    }
  in
  let account_conflicts =
    if List.exists (fun (_, (c : Provider_config.t), _) -> Option.is_some c.admission_account) admitted
    then
      group_by endpoint_key admitted
      |> List.filter_map (function
        | _, ((_, (first : Provider_config.t), _) :: rest as rows)
          when List.exists (fun (_, (c : Provider_config.t), _) ->
            not (Option.equal Provider_config.Admission_account.equal
                   first.admission_account c.admission_account)) rest ->
          let owners = List.map (fun (label, (c : Provider_config.t), _) ->
            label, c.admission_account) rows in
          Some (disagreement (Different_account_assignments owners) first rows)
        | _ -> None)
    else []
  in
  let groups = group_by key_of_config admitted in
  let allowance_conflicts =
    List.filter_map (function
      | _, ((_, config, first) :: rest as rows)
        when List.exists (fun (_, _, allowance) -> not (State.allowance_equal allowance first)) rest ->
        Some (disagreement Different_allowances config rows)
      | _ -> None) groups
  in
  match account_conflicts @ allowance_conflicts with
  | [] ->
    let allowances groups =
      List.filter_map (function
        | key, (_, _, allowance) :: _ -> Some (key, allowance)
        | _, [] -> None) groups
    in
    let named = List.filter (fun (_, (config : Provider_config.t), _) ->
      Option.is_some config.admission_account) admitted in
    Ok (allowances groups @ allowances (group_by endpoint_key named))
  | errors -> Error errors
;;

(* The registry entry and its scheduler change under one hold of the
   registry mutex, so two loads publishing at once leave every scheduler on
   the allowance the registry records. *)
let publish_here (published : published_allowances) =
  let prepared = List.map (fun (key, allowance) ->
    key, allowance, new_scheduler allowance) published in
  Stdlib.Mutex.protect state_mutex (fun () ->
    state := List.fold_left (fun current (key, (allowance : State.allowance), candidate) ->
      let next, change = State.publish key ~declared:allowance ~candidate current in
      (match change with
       | State.Published_new _ | State.Published_unchanged _ -> ()
       | State.Published_changed scheduler ->
         Slot_scheduler.reconfigure scheduler ~max_slots:allowance.max
           ~priority_run_limit:allowance.priority_run_limit);
      next) (State.withdraw_others ~published:(List.map fst published) !state) prepared)
;;

(* The process that counts the permits publishes its own allowances. *)
let publish published = if Option.is_none (Atomic.get borrowing) then publish_here published

type wait_outcome = Slot_scheduler.wait_end =
  | Wait_granted
  | Wait_expired

type wait =
  { kind : string
  ; provider_id : string option
  ; model_id : string
  ; admission_class : Admission_class.t
  ; waited_ms : float option
  ; outcome : wait_outcome
  }

(* Boxed so an installation is compared by identity: the remover an
   install returns clears only that installation. *)
type installed_observer = { observe : wait -> unit }

let wait_observer : installed_observer option Atomic.t = Atomic.make None

let install_wait_observer observe =
  let installed = Some { observe } in
  Atomic.set wait_observer installed;
  fun () -> ignore (Atomic.compare_and_set wait_observer installed None : bool)
;;

(* The observer is read once, as the request is admitted: with none
   installed the scheduler is handed no callback and nothing is timed.
   Dual-scheduler admission may queue on the shared account, then on the
   physical endpoint and the account again; one tracker spans every step so a
   single request reports at most one [wait] with its full queued duration. *)
let make_wait_tracker ?clock (config : Provider_config.t) =
  match Atomic.get wait_observer with
  | None -> None, ignore, ignore
  | Some { observe } ->
    let started = ref None in
    let reported = ref false in
    let report outcome =
      match !started with
      | Some latency when not !reported ->
        reported := true;
        observe
          { kind = Provider_config.string_of_provider_kind config.kind
          ; provider_id = config.provider_id
          ; model_id = config.model_id
          ; admission_class = config.admission_class
          ; waited_ms = Complete_common.latency_ms_float latency
          ; outcome
          }
      | Some _ | None -> ()
    in
    let on_queue () =
      if Option.is_none !started
      then started := Some (Complete_common.start_latency_counter ?clock ());
      fun outcome ->
        match outcome with
        | Slot_scheduler.Wait_expired -> report Wait_expired
        | Slot_scheduler.Wait_granted -> ()
    in
    let finish_granted () = report Wait_granted in
    let finish_expired () = report Wait_expired in
    Some on_queue, finish_granted, finish_expired
;;

(* The account queue owns shared capacity. Its physical endpoint also keeps
   its original ceiling for callers using an older or ungrouped binding. *)
type pool =
  { primary : Slot_scheduler.t
  ; endpoint : Slot_scheduler.t option
  }

let resolve_in key ~declared current =
  match State.resolve_existing key ~declared current with
  | Some existing -> existing
  | None -> State.install key ~declared ~candidate:(new_scheduler declared) current
;;

let pool_for (config : Provider_config.t) ~max =
  let allowance = allowance_of_config config ~max in
  let resolve key current =
    let next, resolution = resolve_in key ~declared:allowance current in
    reject_conflict config resolution.conflict;
    next, resolution.scheduler
  in
  let primary_key = key_of_config config in
  let physical_key = Option.map (fun _ -> endpoint_key config) config.admission_account in
  let rec choose () =
    let original = Stdlib.Mutex.protect state_mutex (fun () -> !state) in
    let after_primary, primary = resolve primary_key original in
    let next, endpoint = match physical_key with
      | None -> after_primary, None
      | Some key ->
        let next, endpoint = resolve key after_primary in
        next, Some endpoint
    in
    (* Lookups keep the same immutable registry. Only installing a new pool
       needs a write. A concurrent installer wins both halves together. *)
    if next == original || Stdlib.Mutex.protect state_mutex (fun () ->
      if !state != original then false else (state := next; true))
    then { primary; endpoint }
    else choose ()
  in
  choose ()
;;

(* What a request on [config] counts against, or [None] when it runs without a
   permit. A borrowing process cannot tell: the counting process may have taken
   an allowance since this one read its configuration. *)
let pool_of (config : Provider_config.t) =
  match Atomic.get borrowing with
  | Some borrowing ->
    Some
      { primary = borrowed borrowing (key_of_config config)
      ; endpoint =
          Option.map
            (fun (_ : Provider_config.Admission_account.t) ->
               borrowed borrowing (endpoint_key config))
            config.admission_account
      }
  | None -> Option.map (fun max -> pool_for config ~max) config.max_concurrent_requests
;;

let lend key = State.limiting key (Stdlib.Mutex.protect state_mutex (fun () -> !state))

(* Queue on the account first: that is where every key sharing it meets, so
   its queue decides [Priority > Standard > Background] among them. A request
   holding an endpoint while it waits there would hide later requests for the
   same endpoint from that queue.

   Only when an older or ungrouped binding still occupies the endpoint does
   the request give the account permit back, so other keys can use it, and
   wait again in the order [endpoint, account]. It moves there once and never
   back. A holder of the account permit only tries the endpoint and never
   waits for it, so the two orders cannot deadlock. *)
let run_with_pool pool ~acquire ~on_granted f =
  let run () =
    on_granted ();
    f ()
  in
  match pool.endpoint with
  | None -> acquire pool.primary run
  | Some endpoint ->
    (* Local to this call, so one raised by a nested admission inside [f]
       cannot be taken for this one. *)
    let exception Endpoint_busy in
    (match
       acquire pool.primary (fun () ->
         if Slot_scheduler.try_acquire endpoint
         then Fun.protect ~finally:(fun () -> Slot_scheduler.release endpoint) run
         else raise_notrace Endpoint_busy)
     with
     | result -> result
     | exception Endpoint_busy ->
       acquire endpoint (fun () -> acquire pool.primary run))
;;

let with_admission ~(config : Provider_config.t) f =
  match pool_of config with
  | None -> f ()
  | Some pool ->
    let on_queue, finish_granted, _finish_expired = make_wait_tracker config in
    let acquire scheduler work =
      Slot_scheduler.with_permit ?on_queue ~admission_class:config.admission_class scheduler work
    in
    run_with_pool pool ~acquire ~on_granted:finish_granted f
;;

type permit_wait = Slot_scheduler.permit_wait =
  | Before_any_wait
  | Waiting_for_permit
  | Wait_settled_at of float

let with_admission_until ?wait ~clock ~deadline_at ~(config : Provider_config.t) f =
  match pool_of config with
  | None -> Ok (f ())
  | Some pool ->
    let on_queue, finish_granted, finish_expired = make_wait_tracker ~clock config in
    let acquire scheduler work =
      match
        Slot_scheduler.with_permit_until ?wait ?on_queue ~clock ~deadline_at
          ~admission_class:config.admission_class scheduler work
      with
      | Ok result -> result
      | Error `Permit_wait_expired -> Error `Permit_wait_expired
    in
    let result =
      run_with_pool pool ~acquire ~on_granted:finish_granted (fun () ->
        Ok (f ()))
    in
    (match result with
     | Ok value -> Ok value
     | Error `Permit_wait_expired ->
       finish_expired ();
       Error `Permit_wait_expired)
;;

type deadline_expiry =
  | Permit_wait_expired
  | Permit_granted_as_deadline_passed
  | Work_expired

let with_admission_and_work_until ?wait ~clock ~deadline_at ~config f =
  match
    with_admission_until ?wait ~clock ~deadline_at ~config (fun () ->
      let remaining = deadline_at -. Eio.Time.now clock in
      if Float.compare remaining 0.0 <= 0
      then Error Permit_granted_as_deadline_passed
      else (
        match Under_deadline.run clock remaining f with
        | Ok value -> Ok value
        | Error `Timeout -> Error Work_expired))
  with
  | Ok result -> result
  | Error `Permit_wait_expired -> Error Permit_wait_expired
;;

type seat =
  | Unadmitted
  | Held of { pool : pool; returned : bool Atomic.t }

let held pool = Held { pool; returned = Atomic.make false }

let release_pool pool =
  Option.iter Slot_scheduler.release pool.endpoint;
  Slot_scheduler.release pool.primary
;;

let release_seat = function
  | Unadmitted -> ()
  | Held { pool; returned } ->
    if Atomic.compare_and_set returned false true then release_pool pool
;;

type seat_source =
  | Endpoint_seats of Provider_config.t
  | Scheduler_seats of
      { scheduler : Slot_scheduler.t
      ; admission_class : Admission_class.t
      }

(* Which scheduler a full candidate is queued on. Dual-scheduler candidates
   transition monotonically: [Blocked_on_primary] may fall back to
   [Blocked_on_endpoint] (releasing the shared account while a physical holder
   occupies the endpoint), and once granted [endpoint] they keep it and
   acquire [primary] in strict [endpoint < primary] order, never flipping back
   to [Blocked_on_primary]. *)
type blocked_scheduler =
  | Blocked_on_primary
  | Blocked_on_endpoint of Slot_scheduler.t

(* A source with every permit held: the queue to stand in, the class to
   stand as, the endpoint a wait reports when it is one, and any latency
   timer started by an earlier step of the same wait. *)
type full_source =
  { pool : pool
  ; blocked : blocked_scheduler
  ; queue_class : Admission_class.t
  ; reported_endpoint : Provider_config.t option
  ; waited_since : Complete_common.latency_counter option
  }

let blocked_scheduler_of full =
  match full.blocked with
  | Blocked_on_primary -> full.pool.primary
  | Blocked_on_endpoint endpoint -> endpoint
;;

(* Several candidates for the same request can wait on one account. Queue
   once per scheduler and class so an Exact walk consumes one queue position
   and one fairness grant. When it wakes, try the candidates in source order.
   If every candidate on a shared account finds its physical endpoint busy,
   release the shared account and move those candidates to their physical
   endpoints. Once a waiter holds a physical endpoint, keep it and acquire
   the shared account in strict [endpoint < primary] order. *)
let wait_for_first_seat first_full rest_full =
  let observer = Atomic.get wait_observer in
  let won = Atomic.make None in
  let rec wait_sources first rest =
    let rec queues ((_, head) as initial) rest =
      let head_scheduler = blocked_scheduler_of head in
      let shares_queue (_, full) =
        blocked_scheduler_of full == head_scheduler && full.queue_class = head.queue_class
      in
      let sharing, other = List.partition shares_queue rest in
      let wait () = wait_group initial sharing in
      wait :: (match other with [] -> [] | next :: remaining -> queues next remaining)
    in
    Eio.Fiber.any (queues first rest)
  and wait_group ((_, first) as initial) sharing =
    let blocked_sched = blocked_scheduler_of first in
    let started = Atomic.make first.waited_since in
    let make_on_queue reported_endpoint =
      match observer, reported_endpoint with
      | Some _, Some _ ->
        Some
          (fun () ->
            if Option.is_none (Atomic.get started)
            then
              ignore
                (Atomic.compare_and_set started None
                   (Some (Complete_common.start_latency_counter ()))
                 : bool);
            fun (_ : Slot_scheduler.wait_end) -> ())
      | None, _ | Some _, None -> None
    in
    Slot_scheduler.acquire_held
      ?on_queue:(make_on_queue first.reported_endpoint)
      ~admission_class:first.queue_class
      blocked_sched;
    let released = ref false in
    let release_blocked () =
      if not !released then (
        released := true;
        Slot_scheduler.release blocked_sched)
    in
    let claim_seat owner full =
      released := true;
      let seat = held full.pool in
      if Atomic.compare_and_set won None (Some seat)
      then owner, seat, full.reported_endpoint, Atomic.get started
      else (
        release_seat seat;
        Eio.Fiber.await_cancel ())
    in
    let acquire_primary_while_holding_endpoint first_need more_needs =
      let rec group_primaries (_, head) rest =
        let same_primary (_, full) =
          full.pool.primary == head.pool.primary && full.queue_class = head.queue_class
        in
        let _sharing, other = List.partition same_primary rest in
        match other with
        | [] -> []
        | next :: remaining -> next :: group_primaries next remaining
      in
      match group_primaries first_need more_needs with
      | [] ->
        let owner, full = first_need in
        Slot_scheduler.acquire_held
          ?on_queue:(make_on_queue full.reported_endpoint)
          ~admission_class:full.queue_class
          full.pool.primary;
        owner, full
      | more_distinct ->
        let distinct = first_need :: more_distinct in
        let won_primary = Atomic.make None in
        let wait_primary (owner, full) () =
          Slot_scheduler.acquire_held
            ?on_queue:(make_on_queue full.reported_endpoint)
            ~admission_class:full.queue_class
            full.pool.primary;
          if Atomic.compare_and_set won_primary None (Some (owner, full))
          then owner, full
          else (
            Slot_scheduler.release full.pool.primary;
            Eio.Fiber.await_cancel ())
        in
        (match Eio.Fiber.any (List.map wait_primary distinct) with
         | taken -> taken
         | exception exn ->
           Option.iter
             (fun (_, full) -> Slot_scheduler.release full.pool.primary)
             (Atomic.get won_primary);
           raise exn)
    in
    let step =
      Fun.protect ~finally:release_blocked (fun () ->
        match first.blocked, first.pool.endpoint with
        | Blocked_on_primary, None ->
          `Claimed (claim_seat (fst initial) first)
        | Blocked_on_primary, Some first_endpoint ->
          if Slot_scheduler.try_acquire first_endpoint
          then `Claimed (claim_seat (fst initial) first)
          else
            let first_retry =
              ( fst initial
              , { first with
                  blocked = Blocked_on_endpoint first_endpoint
                ; waited_since = Atomic.get started
                } )
            in
            let rec try_rest retries = function
              | [] ->
                release_blocked ();
                `Retry_endpoints (first_retry, List.rev retries)
              | (owner, full) :: rest ->
                (match full.pool.endpoint with
                 | None -> `Claimed (claim_seat owner full)
                 | Some endpoint ->
                   if Slot_scheduler.try_acquire endpoint
                   then `Claimed (claim_seat owner full)
                   else
                     let next =
                       ( owner
                       , { full with
                           blocked = Blocked_on_endpoint endpoint
                         ; waited_since = Atomic.get started
                         } )
                     in
                     try_rest (next :: retries) rest)
            in
            try_rest [] sharing
        | Blocked_on_endpoint _, _ ->
          if Slot_scheduler.try_acquire first.pool.primary
          then `Claimed (claim_seat (fst initial) first)
          else
            let rec try_rest needs = function
              | [] ->
                let owner, full =
                  acquire_primary_while_holding_endpoint initial (List.rev needs)
                in
                `Claimed (claim_seat owner full)
              | (owner, full) :: rest ->
                (match full.blocked with
                 | Blocked_on_primary ->
                   (* Ungrouped legacy candidate sharing this physical endpoint. *)
                   `Claimed (claim_seat owner full)
                 | Blocked_on_endpoint _ ->
                   if Slot_scheduler.try_acquire full.pool.primary
                   then `Claimed (claim_seat owner full)
                   else try_rest ((owner, full) :: needs) rest)
            in
            try_rest [] sharing)
    in
    match step with
    | `Claimed taken -> taken
    | `Retry_endpoints (first_retry, more_retries) ->
      wait_sources first_retry more_retries
  in
  let owner, seat, reported_endpoint, waited_since =
    match wait_sources first_full rest_full with
    | taken -> taken
    | exception exn ->
      Option.iter release_seat (Atomic.get won);
      raise exn
  in
  (match observer, reported_endpoint, waited_since with
   | Some { observe }, Some config, Some latency ->
     (try
        observe
          { kind = Provider_config.string_of_provider_kind config.kind
          ; provider_id = config.provider_id
          ; model_id = config.model_id
          ; admission_class = config.admission_class
          ; waited_ms = Complete_common.latency_ms_float latency
          ; outcome = Wait_granted
          }
      with
      | exn ->
        release_seat seat;
        raise exn)
   | None, _, _ | Some _, None, _ | Some _, Some _, None -> ());
  owner, seat
;;

(* A seat taken at once, or the full source to wait on. *)
let ask_now (owner, source) =
  let ask pool queue_class reported_endpoint =
    match pool.endpoint with
    | None ->
      if Slot_scheduler.try_acquire pool.primary
      then Ok (owner, held pool)
      else
        Error
          ( owner
          , { pool
            ; blocked = Blocked_on_primary
            ; queue_class
            ; reported_endpoint
            ; waited_since = None
            } )
    | Some endpoint ->
      if not (Slot_scheduler.try_acquire pool.primary)
      then
        Error
          ( owner
          , { pool
            ; blocked = Blocked_on_primary
            ; queue_class
            ; reported_endpoint
            ; waited_since = None
            } )
      else if
        (* Borrowing the endpoint can wait, and be cancelled while it does. *)
        match Slot_scheduler.try_acquire endpoint with
        | taken -> taken
        | exception exn ->
          Slot_scheduler.release pool.primary;
          raise exn
      then Ok (owner, held pool)
      else (
        Slot_scheduler.release pool.primary;
        Error
          ( owner
          , { pool
            ; blocked = Blocked_on_endpoint endpoint
            ; queue_class
            ; reported_endpoint
            ; waited_since = None
            } ))
  in
  match source with
  | Endpoint_seats config ->
    (match pool_of config with
     | None -> Ok (owner, Unadmitted)
     | Some pool -> ask pool config.admission_class (Some config))
  | Scheduler_seats { scheduler; admission_class } ->
    ask { primary = scheduler; endpoint = None } admission_class None
;;

(* Resolve and try one endpoint at a time. Only the all-full case needs
   a wait set. A refusal is an explicit stopping point, distinct from the
   end of the sources. No resolver runs while a seat is held. *)
let take_first_seat_until first rest =
  match ask_now first with
  | Ok taken -> Ok taken
  | Error first_full ->
    let rec ask more sources =
      match sources () with
      | Seq.Nil -> Ok (wait_for_first_seat first_full (List.rev more))
      | Seq.Cons (Error reason, _) -> Error reason
      | Seq.Cons (Ok source, tail) ->
        match ask_now source with
        | Ok taken -> Ok taken
        | Error full -> ask (full :: more) tail
    in
    ask [] rest
;;

type no_refusal = |

let take_first_seat first rest =
  match take_first_seat_until first (Seq.map Result.ok rest) with
  | Ok taken -> taken
  | Error (_ : no_refusal) -> .
;;

let seat_is_of_endpoint seat (config : Provider_config.t) =
  match seat, pool_of config with
  | Unadmitted, None -> true
  | Held { pool; _ }, Some target ->
    pool.primary == target.primary && Option.equal ( == ) pool.endpoint target.endpoint
  | Unadmitted, Some _ | Held _, None -> false
;;

let snapshot_for ~(config : Provider_config.t) =
  let key = key_of_config config in
  let snapshot = Stdlib.Mutex.protect state_mutex (fun () -> !state) in
  Option.bind (State.find_scheduler key snapshot) Slot_scheduler.snapshot_here
;;
