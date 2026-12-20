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

let same_endpoint left right =
  State.key_equal (key_of_config left) (key_of_config right)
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
let reject_conflict (config : Provider_config.t) = function
  | None -> ()
  | Some (conflict : State.conflict) ->
    invalid_arg
      (Printf.sprintf
         "Provider_admission: conflicting admission allowances for %s %s: one \
          config declares %s, another declares %s. Configs sharing admission \
          capacity must agree on its allowance."
         (Provider_config.string_of_provider_kind config.kind)
         (Complete_common.sanitize_url_for_log config.base_url)
         (allowance_to_string conflict.authoritative)
         (allowance_to_string conflict.declared))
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
let publish (published : published_allowances) =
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
      next) !state prepared)
;;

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
   installed the scheduler is handed no callback and nothing is timed. *)
let on_queue_for ?clock (config : Provider_config.t) =
  match Atomic.get wait_observer with
  | None -> None
  | Some { observe } ->
    Some
      (fun () ->
        let latency = Complete_common.start_latency_counter ?clock () in
        fun outcome ->
          observe
            { kind = Provider_config.string_of_provider_kind config.kind
            ; provider_id = config.provider_id
            ; model_id = config.model_id
            ; admission_class = config.admission_class
            ; waited_ms = Complete_common.latency_ms_float latency
            ; outcome
            })
;;

(* The account queue owns shared capacity. Its physical endpoint also keeps
   its original ceiling for callers using an older or ungrouped binding. *)
type pool =
  { primary : Slot_scheduler.t
  ; endpoint : Slot_scheduler.t option
  }

let pool_for (config : Provider_config.t) ~max =
  let allowance = allowance_of_config config ~max in
  let resolve key current =
    let next, resolution =
      match State.resolve_existing key ~declared:allowance current with
      | Some existing -> existing
      | None -> State.install key ~declared:allowance ~candidate:(new_scheduler allowance) current
    in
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

let other_scheduler pool acquired =
  if acquired == pool.primary then pool.endpoint else Some pool.primary
;;

type 'a acquisition = Done of 'a | Wait_on of Slot_scheduler.t

let run_with_pool pool ~acquire f =
  let rec run scheduler =
    match acquire scheduler (fun () ->
      match other_scheduler pool scheduler with
      | None -> Done (f ())
      | Some other when Slot_scheduler.try_acquire other ->
        Done (Fun.protect ~finally:(fun () -> Slot_scheduler.release other) f)
      | Some other -> Wait_on other) with
    | Done result -> result
    | Wait_on blocked -> run blocked
  in
  run pool.primary
;;

let with_admission ~(config : Provider_config.t) f =
  match config.max_concurrent_requests with
  | None -> f ()
  | Some max ->
    let acquire scheduler work =
      Slot_scheduler.with_permit ?on_queue:(on_queue_for config)
        ~admission_class:config.admission_class scheduler work
    in
    run_with_pool (pool_for config ~max) ~acquire f
;;

type permit_wait = Slot_scheduler.permit_wait =
  | Before_any_wait
  | Waiting_for_permit
  | Wait_settled_at of float

let with_admission_until ?wait ~clock ~deadline_at ~(config : Provider_config.t) f =
  match config.max_concurrent_requests with
  | None -> Ok (f ())
  | Some max ->
    let acquire scheduler work =
      match Slot_scheduler.with_permit_until ?wait ?on_queue:(on_queue_for ~clock config)
              ~clock ~deadline_at ~admission_class:config.admission_class scheduler work with
      | Ok acquired -> acquired
      | Error `Permit_wait_expired -> Done (Error `Permit_wait_expired)
    in
    run_with_pool (pool_for config ~max) ~acquire (fun () -> Ok (f ()))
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

let pool_of (config : Provider_config.t) =
  Option.map (fun max -> pool_for config ~max) config.max_concurrent_requests
;;

type seat_source =
  | Endpoint_seats of Provider_config.t
  | Scheduler_seats of
      { scheduler : Slot_scheduler.t
      ; admission_class : Admission_class.t
      }

(* A source with every permit held: the queue to stand in, the class to
   stand as, and the endpoint a wait reports, when it is one. *)
type full_source =
  { pool : pool
  ; blocked : Slot_scheduler.t
  ; queue_class : Admission_class.t
  ; reported_endpoint : Provider_config.t option
  }

(* Try the other half without waiting while holding the first. A candidate
   waiting on a legacy endpoint leaves the shared account available to others. *)
let finish_acquire pool acquired =
  match other_scheduler pool acquired with
  | None -> Ok ()
  | Some scheduler when Slot_scheduler.try_acquire scheduler -> Ok ()
  | Some scheduler ->
    Slot_scheduler.release acquired;
    Error scheduler
;;

(* Several candidates for the same request can wait on one account. Queue
   once per scheduler and class so an Exact walk consumes one queue position
   and one fairness grant. When it wakes, try the candidates in source order. *)
let wait_for_first_seat first_full rest_full =
  let won = Atomic.make None in
  let rec wait_sources first rest =
    let rec queues ((_, head) as initial) rest =
      let shares_queue (_, full) =
        full.blocked == head.blocked && full.queue_class = head.queue_class
      in
      let sharing, other = List.partition shares_queue rest in
      let wait () = wait_group initial sharing in
      wait :: (match other with [] -> [] | next :: remaining -> queues next remaining)
    in
    Eio.Fiber.any (queues first rest)
  and wait_group ((_, first) as initial) sharing =
    Slot_scheduler.acquire_held
      ?on_queue:(Option.bind first.reported_endpoint (fun config -> on_queue_for config))
      ~admission_class:first.queue_class first.blocked;
    let claim (owner, full) =
      match other_scheduler full.pool first.blocked with
      | Some other when not (Slot_scheduler.try_acquire other) ->
        Error (owner, { full with blocked = other })
      | None | Some _ ->
        let seat = held full.pool in
        if Atomic.compare_and_set won None (Some seat) then Ok (owner, seat)
        else (release_seat seat; Eio.Fiber.await_cancel ())
    in
    match claim initial with
    | Ok taken -> taken
    | Error first_retry ->
      let rec try_rest retries = function
        | [] ->
          Slot_scheduler.release first.blocked;
          wait_sources first_retry (List.rev retries)
        | candidate :: rest ->
          (match claim candidate with
           | Ok taken -> taken
           | Error retry -> try_rest (retry :: retries) rest)
      in
      try_rest [] sharing
  in
  match wait_sources first_full rest_full with
  | taken -> taken
  | exception exn ->
    Option.iter release_seat (Atomic.get won);
    raise exn
;;

(* A seat taken at once, or the full source to wait on. *)
let ask_now (owner, source) =
  let ask pool queue_class reported_endpoint =
    let acquired =
      if Slot_scheduler.try_acquire pool.primary then finish_acquire pool pool.primary
      else Error pool.primary
    in
    match acquired with
    | Ok () -> Ok (owner, held pool)
    | Error blocked -> Error (owner, { pool; blocked; queue_class; reported_endpoint })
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

let take_first_seat_seq first rest =
  match take_first_seat_until first (Seq.map Result.ok rest) with
  | Ok taken -> taken
  | Error (_ : no_refusal) -> .
;;

let take_first_seat first rest = take_first_seat_seq first (List.to_seq rest)

let try_first_seat sources =
  let rec ask = function
    | [] -> None
    | source :: sources ->
      (match ask_now source with
       | Ok taken -> Some taken
       | Error (_, (_ : full_source)) -> ask sources)
  in
  ask sources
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
  State.find_scheduler key snapshot |> Option.map Slot_scheduler.snapshot
;;
