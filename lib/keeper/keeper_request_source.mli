(** An input with no durable Keeper history: no turn log, continuity, request
    start, compaction anchor or outbox carrier. The request carries its seed
    whole, once: an input over the runtime's limit ends in a size refusal and
    nothing in it is shortened, so the caller bounds the seed it builds.

    The constructor does not isolate the walk. Receipts, official-client
    sessions and the native working folder are still written under the
    [base_path] and [keeper_name] the caller passes, so a sessionless walk runs
    under a base path and name that no Keeper owns. *)
type sessionless =
  | Completion_review
      (** Program-owned completion evidence. Its admission checks that the
          runtime consumes the submitted media even under the provider's
          default output. *)
  | Fork_snapshot
      (** A single sealed snapshot. Only a disposable [Fork_walk] may take
          this input, with neither native tools nor the parent session. *)
  | Patch_walk
      (** The event a patch cable plugged into a walk's [in.run]. Only a
          [Patch_walk] owner may take this input, with no native tools and
          only the lookup tools its walk declares. *)
  | Slack_guest
      (** A Slack guest's message, answered without the Keeper's session. *)

(** The owner of an input, stated before dispatch. A missing trace never
    selects a completion-review policy. *)
type t =
  | Keeper_history of { trace_id : string }
  | Sessionless of sessionless

val trace_id : t -> string option
(** [None] only for a {!sessionless} input, which has no durable Keeper history or
    Librarian boundary. *)

val before_fork_write :
  t -> (unit -> (unit, 'error) result) -> (unit -> (unit, string) result) option
(** Fork admission is repeatable. Ordinary checkpoint admission is one-shot
    and must not be called again by a transport. Keep the refusal private. *)
