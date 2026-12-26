type decision =
  | Approve
  | Deny
[@@deriving enumerate]

let decision_to_string = function
  | Approve -> "approve"
  | Deny -> "deny"

let decision_of_string s = List.find_opt (fun v -> String.equal (decision_to_string v) s) all_of_decision

type verification = Outside_text_laws.verification = Slack_verification | Authority_snapshot

type reviewer_status = Outside_text_laws.reviewer_status =
  | Authorized
  | Unauthorized
  | Verification_pending of verification
  | Obsolete

type outcome =
  | Answered of decision
  | Timed_out
  | Invalidated
  | Displaced

(* Reused provider call IDs displace the old wait within the same workspace.
   Decisions additionally name the immutable approval ID of the question the
   operator saw. *)
type key =
  { key_base_path : string option
  ; key_keeper_name : string
  ; key_tool_call_id : string
  }

type pending = Keeper_tool_question.pending =
  { keeper_name : string
  ; tool_call_id : string
  ; approval_id : string
  ; tool_name : string
  ; args : string
  ; question : string
  ; because : string
  ; asked_at : float
  ; timeout_sec : float option
  }

type waiter =
  { key : key
  ; entry : pending
  ; ask : Keeper_tool_question.ask option
  ; resolve : outcome Eio.Promise.u
  ; check_reviewer : (Outside_text_writer.identity -> reviewer_status) option
  ; reviewed_by : Outside_text_writer.identity option ref
  }

type settlement =
  | Settled
  | Reviewer_unauthorized
  | Review_pending
  | Claim_lost
  | Question_obsolete
  | No_waiter

type elsewhere =
  { questions : unit -> pending list
  ; settle :
      reviewer:Outside_text_writer.identity option
      -> tool_call_id:string
      -> approval_id:string
      -> decision
      -> settlement
  }

(* The process of one Keeper that asks outside this one. *)
type asker =
  { asker_base_path : string
  ; asker_keeper_name : string
  ; elsewhere : elsewhere
  }

type timing_out_entry =
  { to_key : key
  ; to_approval_id : string
  ; to_ready : unit Eio.Promise.t
  }

(* Waiters are held oldest-first so [pending] reads in the order the calls were
   made without sorting. A turn has at most one call awaiting an answer and an
   operator watches a handful of keepers, so the list is short and a linear
   scan is the whole cost. *)
type t =
  { mutable waiters : waiter list
  ; mutable timing_out : timing_out_entry list
  ; mutable askers : asker list
  ; mutex : Stdlib.Mutex.t
  ; mutable answered_total : int
  ; mutable timed_out_total : int
  }

let create () =
  { waiters = []
  ; timing_out = []
  ; askers = []
  ; mutex = Stdlib.Mutex.create ()
  ; answered_total = 0
  ; timed_out_total = 0 }

(* Created at load, so there is no moment where a wait or an answer arrives
   before the registry exists. *)
let shared_registry = create ()
let shared () = shared_registry

let same_key (left : key) (right : key) =
  Option.equal String.equal left.key_base_path right.key_base_path
  && String.equal left.key_keeper_name right.key_keeper_name
  && String.equal left.key_tool_call_id right.key_tool_call_id

let ask_elsewhere t ~base_path ~keeper_name elsewhere =
  let asker = { asker_base_path = base_path; asker_keeper_name = keeper_name; elsewhere } in
  Stdlib.Mutex.protect t.mutex (fun () -> t.askers <- t.askers @ [ asker ]);
  fun () ->
    Stdlib.Mutex.protect t.mutex (fun () ->
      t.askers <- List.filter (fun current -> current != asker) t.askers)

let askers t ~matches =
  Stdlib.Mutex.protect t.mutex (fun () -> List.filter matches t.askers)

let matches_base_path ~requested ~waiter =
  match requested, waiter with
  | Some req, Some bp -> String.equal req bp
  | Some _, None | None, _ -> true

(* Take the matching waiter out of the list, returning it. Under the mutex;
   the promise is resolved by the caller outside it, because resolving can
   schedule the waiting fiber and nothing should run holding this lock. *)
let take_locked t matches =
  let taken = ref None in
  t.waiters <-
    List.filter
      (fun waiter ->
        if Option.is_none !taken && matches waiter then begin
          taken := Some waiter;
          false
        end
        else true)
      t.waiters;
  !taken

let wait ~reviewed_by ?ask ?base_path ?check_reviewer ?(on_timed_out = Fun.id) ?timeout_sec t ~clock ~on_registered ~keeper_name
    ~tool_call_id ~approval_id ~tool_name ~args ~question ~because =
  let key =
    { key_base_path = base_path
    ; key_keeper_name = keeper_name
    ; key_tool_call_id = tool_call_id
    }
  in
  let entry : pending =
    { keeper_name
    ; tool_call_id
    ; approval_id
    ; tool_name
    ; args
    ; question
    ; because
    ; asked_at = Eio.Time.now clock
    ; timeout_sec
    }
  in
  let promise, resolve = Eio.Promise.create () in
  let displaced =
    Stdlib.Mutex.protect t.mutex (fun () ->
        let displaced = take_locked t (fun waiter -> same_key waiter.key key) in
        t.waiters <- t.waiters @ [ { key; entry; ask; resolve; check_reviewer; reviewed_by } ];
        displaced)
  in
  (* A second wait on the same id means the id is not naming one call. The
     first waiter is told so rather than left to time out, and never shares the
     new one's answer: that would approve a call its operator never saw. *)
  Option.iter
    (fun waiter -> Eio.Promise.resolve waiter.resolve Displaced)
    displaced;
  let remove_self () =
    Stdlib.Mutex.protect t.mutex (fun () ->
        t.waiters <-
          List.filter (fun waiter -> waiter.resolve != resolve) t.waiters)
  in
  (* Claim timeout atomically under [t.mutex] so a concurrent [settle] or
     displacement cannot win the same wait after the timer fires. If our
     waiter was already removed, a winner is resolving [promise] and its
     outcome stands. Otherwise register a brief [timing_out] barrier while
     [on_timed_out] runs outside the mutex so racing [settle] calls wait for
     late-approval recording before returning [false]. *)
  let claim_timeout () =
    Stdlib.Mutex.protect t.mutex (fun () ->
        match take_locked t (fun waiter -> waiter.resolve == resolve) with
        | None -> `Already_taken
        | Some _ ->
          t.timed_out_total <- t.timed_out_total + 1;
          let ready_promise, ready_resolve = Eio.Promise.create () in
          let to_entry =
            { to_key = key
            ; to_approval_id = approval_id
            ; to_ready = ready_promise
            }
          in
          t.timing_out <- to_entry :: t.timing_out;
          `Timed_out (to_entry, ready_resolve))
  in
  (* A decision settled as the wait's timeout passed is the decision: the
     operator was told it applied, and the call must run under it rather
     than be reported as timed out. An answer and a displacement announce
     the change where they take the wait out; a timeout and a turn that ends
     while waiting are announced once [remove_self] has run. *)
  match Fun.protect ~finally:remove_self (fun () ->
      Keeper_tool_approval_broadcast.waits_changed ~keeper_name;
      on_registered ();
      match
        match timeout_sec with
        | None -> Eio.Promise.await promise
        | Some secs ->
          Watched_work.run
            (fun () -> Eio.Promise.await promise)
            ~watcher:(fun () ->
              Eio.Time.sleep clock secs;
              Timed_out)
      with
      | Timed_out ->
        (match claim_timeout () with
         | `Already_taken -> Eio.Promise.await promise
         | `Timed_out (to_entry, ready_resolve) ->
           Fun.protect
             ~finally:(fun () ->
               Stdlib.Mutex.protect t.mutex (fun () ->
                 t.timing_out <-
                   List.filter (fun item -> item != to_entry) t.timing_out);
               Eio.Promise.resolve ready_resolve ())
             on_timed_out;
           Timed_out)
      | (Displaced | Invalidated | Answered _) as outcome -> outcome)
  with
  | Timed_out ->
    Keeper_tool_approval_broadcast.waits_changed ~keeper_name;
    Timed_out
  | (Displaced | Invalidated | Answered _) as outcome -> outcome
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      Keeper_tool_approval_broadcast.waits_changed ~keeper_name);
    Printexc.raise_with_backtrace exn backtrace

let await_reviewed ?ask ?base_path ?check_reviewer ?on_timed_out ?timeout_sec t ~clock ~on_registered
    ~keeper_name ~tool_call_id ~approval_id ~tool_name ~args ~question ~because =
  let reviewed_by = ref None in
  let outcome =
    wait ~reviewed_by ?ask ?base_path ?check_reviewer ?on_timed_out ?timeout_sec t ~clock
      ~on_registered ~keeper_name ~tool_call_id ~approval_id ~tool_name ~args ~question ~because
  in
  outcome, !reviewed_by

let await ?base_path ?on_timed_out ?timeout_sec t ~clock ~on_registered
    ~keeper_name ~tool_call_id ~approval_id ~tool_name ~args ~question ~because =
  wait ~reviewed_by:(ref None) ?base_path ?on_timed_out ?timeout_sec t ~clock
    ~on_registered ~keeper_name ~tool_call_id ~approval_id ~tool_name ~args ~question ~because

let settle_here ?base_path ?reviewer ~claim t ~keeper_name ~tool_call_id ~approval_id decision =
  let matches_key (key : key) =
    matches_base_path ~requested:base_path ~waiter:key.key_base_path
    && String.equal key.key_keeper_name keeper_name
    && String.equal key.key_tool_call_id tool_call_id
  in
  let matches waiter =
    matches_key waiter.key && String.equal waiter.entry.approval_id approval_id
  in
  (* The check can read the authorization log or session record. Never hold
     the registry lock across those reads. Only the exact waiter we checked
     can be removed, even if the provider reuses a tool call id. *)
  let candidate =
    Stdlib.Mutex.protect t.mutex (fun () -> List.find_opt matches t.waiters)
  in
  let status =
    match candidate with
    | None -> None
    | Some { check_reviewer = None; _ } -> Some Authorized
    | Some { check_reviewer = Some check; _ } ->
      Some (Option.fold ~none:Unauthorized ~some:check reviewer)
  in
  let take plan =
    let checked waiter =
      let same = Option.exists (fun current -> waiter == current) candidate in
      Outside_text_laws.may_take_waiter plan same
    in
    (* The deadline and the prompt cannot each win the same wait. All
       reviewer I/O is complete. Only the prompt's atomic transition is
       allowed in [claim]. The late journal has its own reviewer check. *)
    Stdlib.Mutex.protect t.mutex (fun () ->
      match List.find_opt checked t.waiters with
      | Some _ when not (claim ()) -> `Claim_lost
      | Some waiter ->
        t.waiters <- List.filter (fun current -> current != waiter) t.waiters;
        if plan = Outside_text_laws.Try_claim Retire_waiter then `Invalidated waiter
        else (
          t.answered_total <- t.answered_total + 1;
          `Taken waiter)
      | None ->
        (match
           List.find_opt
             (fun item ->
                matches_key item.to_key
                && String.equal item.to_approval_id approval_id)
             t.timing_out
         with
         | Some item -> `Timing_out item.to_ready
         | None -> `Absent))
  in
  let action =
    match Outside_text_laws.plan_review status with
    | Decline_reviewer -> `Unauthorized
    | Defer_review -> `Pending
    | (Consult_timeout | Try_claim _) as plan -> take plan
  in
  match action with
  | `Unauthorized -> Reviewer_unauthorized
  | `Pending -> Review_pending
  | `Claim_lost -> Claim_lost
  | `Absent -> No_waiter
  | `Timing_out ready ->
    Eio.Promise.await ready;
    No_waiter
  | `Invalidated waiter ->
    Eio.Promise.resolve waiter.resolve Invalidated;
    Keeper_tool_approval_broadcast.waits_changed ~keeper_name;
    Question_obsolete
  | `Taken waiter ->
    waiter.reviewed_by := reviewer;
    Eio.Promise.resolve waiter.resolve (Answered decision);
    Keeper_tool_approval_broadcast.waits_changed ~keeper_name;
    Settled

let is_question ~tool_call_id ~approval_id (shown : pending) =
  String.equal shown.tool_call_id tool_call_id && String.equal shown.approval_id approval_id

let asker_of t ?base_path ~keeper_name ~tool_call_id ~approval_id () =
  askers t ~matches:(fun asker ->
    matches_base_path ~requested:base_path ~waiter:(Some asker.asker_base_path)
    && String.equal asker.asker_keeper_name keeper_name)
  |> List.find_opt (fun asker ->
    List.exists (is_question ~tool_call_id ~approval_id) (asker.elsewhere.questions ()))

(* The process that asked decides which answer wins its wait, so a prompt is
   claimed after it. *)
let settle_elsewhere t ?reviewer ~claim asker ~tool_call_id ~approval_id decision =
  let settlement = asker.elsewhere.settle ~reviewer ~tool_call_id ~approval_id decision in
  (match settlement with
   | Settled ->
     Stdlib.Mutex.protect t.mutex (fun () -> t.answered_total <- t.answered_total + 1);
     ignore (claim () : bool)
   | Question_obsolete -> ignore (claim () : bool)
   | Reviewer_unauthorized | Review_pending | Claim_lost | No_waiter -> ());
  settlement

let settle_reviewed ?base_path ?reviewer ~claim t ~keeper_name ~tool_call_id ~approval_id decision =
  match asker_of t ?base_path ~keeper_name ~tool_call_id ~approval_id () with
  | Some asker -> settle_elsewhere t ?reviewer ~claim asker ~tool_call_id ~approval_id decision
  | None ->
    settle_here ?base_path ?reviewer ~claim t ~keeper_name ~tool_call_id ~approval_id decision

let settle ?base_path ?reviewer t ~keeper_name ~tool_call_id ~approval_id decision =
  match settle_reviewed ?base_path ?reviewer ~claim:(fun () -> true)
          t ~keeper_name ~tool_call_id ~approval_id decision with
  | Settled -> true
  | Reviewer_unauthorized | Review_pending | Claim_lost | Question_obsolete | No_waiter -> false

let is_pending t ~base_path ~keeper_name ~tool_call_id ~approval_id =
  let key =
    { key_base_path = Some base_path
    ; key_keeper_name = keeper_name
    ; key_tool_call_id = tool_call_id
    }
  in
  Stdlib.Mutex.protect t.mutex (fun () ->
    List.exists (fun waiter ->
      same_key waiter.key key && String.equal waiter.entry.approval_id approval_id)
      t.waiters)
  || Option.is_some (asker_of t ~base_path ~keeper_name ~tool_call_id ~approval_id ())

let pending ?base_path t =
  let here =
    Stdlib.Mutex.protect t.mutex (fun () ->
      List.filter
        (fun waiter -> matches_base_path ~requested:base_path ~waiter:waiter.key.key_base_path)
        t.waiters)
    |> List.map (fun waiter -> waiter.entry)
  in
  match
    askers t ~matches:(fun asker ->
      matches_base_path ~requested:base_path ~waiter:(Some asker.asker_base_path))
    |> List.concat_map (fun asker -> asker.elsewhere.questions ())
  with
  | [] -> here
  | elsewhere ->
    List.stable_sort
      (fun (left : pending) (right : pending) -> Float.compare left.asked_at right.asked_at)
      (here @ elsewhere)

let questions t ~base_path ~keeper_name : Keeper_tool_question.t list =
  Stdlib.Mutex.protect t.mutex (fun () -> t.waiters)
  |> List.filter_map (fun waiter ->
    if matches_base_path ~requested:(Some base_path) ~waiter:waiter.key.key_base_path
       && String.equal waiter.key.key_keeper_name keeper_name
    then
      Option.map
        (fun ask : Keeper_tool_question.t -> { pending = waiter.entry; ask })
        waiter.ask
    else None)

let timed_out_elsewhere (t : t) =
  Stdlib.Mutex.protect t.mutex (fun () -> t.timed_out_total <- t.timed_out_total + 1)

type outcome_totals =
  { answered_total : int
  ; timed_out_total : int
  }

let outcome_totals t =
  Stdlib.Mutex.protect t.mutex (fun () ->
      { answered_total = t.answered_total
      ; timed_out_total = t.timed_out_total
      })
