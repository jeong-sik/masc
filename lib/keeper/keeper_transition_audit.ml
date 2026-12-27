(** Keeper Transition Audit — Structured audit trail.

    Types and JSON serialization extracted to [Keeper_transition_audit_types].
    This module retains the ring buffer, the optional file sink, recording and
    queries. *)

include Keeper_transition_audit_types

(* A deliberate stop is typed: shutdown fails a turn with [Stop_active_child]
   or [Operator_interrupt], an operator interrupt with [Operator_interrupt].
   Any other cancellation (an owner fault cancelling its switch, a race leaking
   [Cancelled]) has an unknown cause and stays a failure, the same split the
   runtime adapters make with this classifier. *)
let completed_turn_outcome_of_raised exn =
  match Keeper_owner_signals.is_owner_cancel_reason exn with
  | true -> Turn_cancelled
  | false -> Turn_failed
;;

(* ================================================================ *)

(** Per-keeper ring buffer: stores the last N transition records.
    Thread-safe via non-yielding StringMap + Array mutation in single-domain Eio. *)

type ring =
  { buf : transition_record option array
  ; mutable pos : int
  ; mutable count : int
  }

let ring_capacity = 50
let rings : (string, ring) Hashtbl.t = Hashtbl.create 16

(* Serializes all ring table lookups, ring mutations, snapshots, and resets
   across domains. Ring operations are pure and non-yielding, so a plain
   [Stdlib.Mutex] prevents cross-domain races on [Hashtbl]/[pos]/[count]
   without failing outside an Eio context or risking Eio mutex poisoning. *)
let rings_mutex = Stdlib.Mutex.create ()
let with_rings_lock f = Stdlib.Mutex.protect rings_mutex f

let get_or_create_ring_locked name =
  match Hashtbl.find_opt rings name with
  | Some r -> r
  | None ->
    let r : ring = { buf = Array.make ring_capacity None; pos = 0; count = 0 } in
    Hashtbl.replace rings name r;
    r
;;

(* ================================================================ *)
(* Optional file sink — best-effort jsonl append                    *)
(* ================================================================ *)

(** Path of the transition log, configured via the
    [MASC_KEEPER_TRANSITION_LOG] env var. While it is unset or empty, nothing
    is written. *)
let sink_path () =
  match Sys.getenv_opt "MASC_KEEPER_TRANSITION_LOG" with
  | Some path when String.trim path <> "" -> Some path
  | _ -> None
;;

let observe_append_failure ~site exn =
  match exn with
  | Eio.Cancel.Cancelled _ as e ->
    let bt = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace e bt
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string TransitionAuditFailures)
      ~labels:[ "site", site ]
      ();
    Log.Keeper.warn "transition_audit %s failed: %s" site (Printexc.to_string exn)
;;

(** Append one line to the transition log. The line names the Keeper, so one
    file holds every Keeper. An IO error is observed and suppressed: the ring
    is the live trail, and the log is for a person who asked for it. *)
let append_to_sink ~site ~keeper_name field to_json row =
  match sink_path () with
  | None -> ()
  | Some path ->
    (try
       let line =
         Yojson.Safe.to_string
           (`Assoc [ "keeper", `String keeper_name; field, to_json row ])
       in
       let oc = open_out_gen [ Open_wronly; Open_append; Open_creat ] 0o644 path in
       Eio_guard.protect
         ~finally:(fun () -> close_out_noerr oc)
         (fun () -> output_string oc (line ^ "\n"))
     with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> observe_append_failure ~site exn)
;;

let record_transition ~keeper_name (rec_ : transition_record) =
  with_rings_lock (fun () ->
    let ring = get_or_create_ring_locked keeper_name in
    ring.buf.(ring.pos) <- Some rec_;
    ring.pos <- (ring.pos + 1) mod ring_capacity;
    ring.count <- ring.count + 1);
  append_to_sink ~site:"sink_append" ~keeper_name "record" to_json rec_
;;

let recent_transitions ~keeper_name ~limit : transition_record list =
  with_rings_lock (fun () ->
    match Hashtbl.find_opt rings keeper_name with
    | None -> []
    | Some ring ->
      let n = min limit (min ring.count ring_capacity) in
      let result = ref [] in
      for i = 0 to n - 1 do
        let idx = (ring.pos - 1 - i + ring_capacity) mod ring_capacity in
        match ring.buf.(idx) with
        | Some r -> result := r :: !result
        | None -> ()
      done;
      (* [i = 0] is the newest slot and [::] prepends, so the accumulator ends up
         oldest-first. Reverse it to honour the newest-first contract in the .mli. *)
      List.rev !result)
;;

let record_completed_turn ~keeper_name (rec_ : completed_turn_record) =
  append_to_sink ~site:"sink_completed_append" ~keeper_name "completed_turn"
    completed_turn_to_json rec_
;;

let record_turn_fsm_transition ~keeper_name (rec_ : turn_fsm_transition_record) =
  append_to_sink ~site:"sink_turn_fsm_append" ~keeper_name "turn_fsm_transition"
    turn_fsm_transition_to_json rec_
;;

module For_testing = struct
  let reset_state () = with_rings_lock (fun () -> Hashtbl.clear rings)
  let observe_append_failure = observe_append_failure
end
