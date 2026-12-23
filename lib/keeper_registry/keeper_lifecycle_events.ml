(** The [event] names {!Keeper_event_publisher.publish_keeper_lifecycle} sends:
    {!to_string} of each of {!all_custom_events}, and
    {!Keeper_state_machine.phase_to_string} of a phase sent as {!Phase_event}. *)

(** Custom (non-phase-derived) keeper lifecycle events. Each verb
    captures an action distinct from a phase noun:

    - [Started]            : keeper began executing (Running phase as side-effect)
    - [Reconciled]         : durable keeper re-picked up after restart
    - [Restarted]          : supervisor relaunched a crashed lane
    - [Supervisor_cleaned] : supervisor removed an absent Keeper's metadata
    - [Purged]             : dashboard purge completed all durable artifacts
    - [Admission_denied]   : spawn/admission guard refused to launch a keeper *)
type t =
  | Started
  | Reconciled
  | Restarted
  | Supervisor_cleaned
  | Purged
  | Admission_denied

let to_string = function
  | Started -> "started"
  | Reconciled -> "reconciled"
  | Restarted -> "restarted"
  | Supervisor_cleaned -> "supervisor_cleaned"
  | Purged -> "purged"
  | Admission_denied -> "admission_denied"

(* Inverse of [to_string] over the closed custom-event sum. Strings outside the
   vocabulary (phase-derived names, legacy/operator strings, garbage) map to
   [None] so callers parse-then-exhaustive-match instead of reverse-classifying
   the variant by raw string literals. *)
let event_of_string = function
  | "started" -> Some Started
  | "reconciled" -> Some Reconciled
  | "restarted" -> Some Restarted
  | "supervisor_cleaned" -> Some Supervisor_cleaned
  | "purged" -> Some Purged
  | "admission_denied" -> Some Admission_denied
  | _ -> None

let all_custom_events : t list =
  [ Started; Reconciled; Restarted; Supervisor_cleaned; Purged; Admission_denied ]

(** {1 Unified lifecycle event sum type (#8856 / #8605 family)}

    {!Keeper_event_publisher.publish_keeper_lifecycle} takes this type and
    computes the wire string from it, so a misspelt event name does not
    compile. *)
(* The legacy [?phase:_ ~event:_] surface allowed a Custom verb to
   carry a phase context (e.g. ~event:"started" ~phase:Running emits
   event="started" phase="running" on the wire). The [Custom_event]
   constructor preserves this; [Phase_event] is the case where the
   wire event name IS the phase. The two cases produce different JSON
   payloads (Phase_event emits the phase string in BOTH "event" and
   "phase" fields; Custom_event emits the verb in "event" and the
   optional phase in "phase"). *)
type lifecycle_event =
  | Custom_event of { verb : t; phase : Keeper_state_machine.phase option }
  | Phase_event of Keeper_state_machine.phase

let lifecycle_event_to_string = function
  | Custom_event { verb; _ } -> to_string verb
  | Phase_event p -> Keeper_state_machine.phase_to_string p

let lifecycle_event_phase = function
  | Custom_event { phase; _ } -> phase
  | Phase_event p -> Some p

let lifecycle_event_of_wire ~event ~phase =
  match event_of_string event, phase with
  | Some verb, None -> Some (Custom_event { verb; phase = None })
  | Some verb, Some phase ->
    Option.map
      (fun phase -> Custom_event { verb; phase = Some phase })
      (Keeper_state_machine.phase_of_string phase)
  | None, Some phase when String.equal event phase ->
    Option.map
      (fun phase -> Phase_event phase)
      (Keeper_state_machine.phase_of_string phase)
  | None, None | None, Some _ -> None
