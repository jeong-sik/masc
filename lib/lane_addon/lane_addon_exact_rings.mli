(** Rings patch walks for the exact requests of one attached worker that no
    [runtime.toml] table answers, and reads how those walks ended.

    A ring sends one Patchbay event, [out.exact:<output>], for one request. The
    walks the event reaches run beside the host. How one ended is read from its
    receipt by the next {!run} of the request. The host runs it when a walk the
    ring reached ends ({!Lane_addon_configuration_pass.walk_settled}), and on its
    maintenance beat ({!Lane_addon_instance.exact_retry_at}).

    Rings are numbered by the request's record
    ({!Lane_addon_exact.without_table}). The event's id comes from the number,
    so a ring that is sent twice runs a walk once. What is kept here is only
    where the current ring stands, in memory: a server or a worker that starts
    again sends the same ring again and finds the same receipts.

    The Lane runtime does not know the Patchbay. The Patchbay installs the two
    calls it answers with ({!install_port}). *)

module Exact = Lane_addon_exact

(** What one ring is about. *)
type asked = {
  config : Workspace.config;
  run_id : string;
  installation_id : string;  (** The declaration the request belongs to. *)
  request_id : string;
  output_id : string;
  request_digest : string;  (** {!Lane_addon_exact.digest}. *)
  ring : int;
}

(** Why a ring was not heard. The same ring is sent again after the next
    maintenance beat ({!release_for_beat}) or a saved patch. *)
type unheard =
  | No_server_fiber  (** No server switch takes the routing pass. *)
  | Server_stopping
  | Patches_unread
      (** A patch file could not be read, and a cable of it may listen. *)
  | Pass_raised
  | No_walk_took
      (** A cable leads to a walk, and the event came to none: a Gate is shut or
          a filter does not match. *)
  | Walk_refused of { walk : Exact.patch_walk_ref; detail : string }
      (** The event came to walks, and none took it. This is the first of them
          and what it said. *)

type ring_result =
  | Reached of Exact.patch_walk_ref * Exact.patch_walk_ref list
      (** The walks that hold a receipt for the event, each once. *)
  | No_walk_listens
      (** No enabled patch leads this output to a walk. Whatever else listens
          has heard the event. *)
  | Unheard of unheard

(** An end that the same input gives again. *)
type unusable =
  | Blocked of Patch_walk_laws.block_reason
  | Many_verdicts
  | Stopped of Patch_walk_laws.model_stop

(** An end that another run of the walk may not give. *)
type again =
  | Walk_error
  | Review_error
  | No_verdict
  | Answer_gone
  | Receipt_gone
  | Store_fault of Patch_walk_store_error.t

type walk_end =
  | Answer of string
  | Unusable of unusable
  | Too_large of Exact.input_refusal
  | Held of { until : float }
      (** Its provider stated when it takes calls again, Unix seconds. *)
  | Refused  (** The walk cannot run as it is set up. *)
  | Again of again

type walk_reading =
  | Still_running
  | Unreadable_now of Patch_walk_store_error.t
      (** The file system refused the read. The next beat reads again. *)
  | Ended of walk_end

type port = {
  ring : asked -> on_done:(ring_result -> unit) -> (unit, unheard) result;
      (** Returns at once. [on_done] is called once, from a fiber of the server,
          unless the answer is [Error] or the server stops first. *)
  read : asked -> Exact.patch_walk_ref -> walk_reading;
      (** How the walk that took this ring's event stands. *)
}

val install_port : port -> unit
val installed_port : unit -> port option

(** What a request waits for before it is rung again. A saved or deleted patch
    ends every rest. *)
type rest =
  | Until_beat of { patch_walks : Exact.patch_walk_ref list }
      (** A walk of the last ring may answer another time. The next ring is sent
          after the maintenance beat ({!release_for_beat}), whatever else wakes the
          host before: a walk that always fails is asked once a beat. *)
  | Held_until of { until : float }
  | Walks_refused
  | Nothing_listens

type ring_wait =
  | Ringing
  | Awaited  (** A walk that took the event is still running. *)
  | Unreadable of { walk : Exact.patch_walk_ref; error : Patch_walk_store_error.t }
  | Not_heard of unheard
  | Resting of rest

val ring_wait_reason : ring_wait -> string
(** The [reason] {!ring_wait_to_json} writes. *)

val ring_wait_to_json : ring_wait -> Yojson.Safe.t
(** The wait as the host shows it. [Resting Nothing_listens] is shown as the
    lane that is not configured, as it is without a Patchbay, and
    [Resting (Until_beat _)] as the [Patch_walk_unanswered] in its record. *)

type t
(** Where the rings of one attached worker stand. *)

val create : unit -> t

val any : t -> bool
(** Whether any request of this worker has been rung and is still open. *)

val awaits : t -> Exact.patch_walk_ref -> bool
(** Whether a ring of an open request reached this walk. A ring whose result has
    not come reached none yet: [heard] tells of it when it does ({!run}). *)

val release_for_beat : t -> unit
(** A maintenance beat came: every ring nobody heard and every [Until_beat] rest is
    over, and the next {!run} of its request sends a ring. *)

val keep_only : t -> string list -> unit
(** Forgets every request but these. For a cycle that read the whole listing: a
    request the worker no longer lists is never run again. *)

type ran =
  | Ran of Exact.attempt
  | Awaiting of ring_wait
      (** The request waits for a ring. Nothing was written to its record, except
          that a request rung for the first time is now retained. *)

val run :
  t ->
  port:port ->
  routes_generation:(unit -> int) ->
  now:(unit -> float) ->
  heard:(unit -> unit) ->
  asked:(ring:int -> asked) ->
  Exact.without_table ->
  (ran, string) result
(** One step of an open request no lane table answers. It does at most one of
    these: sends a ring, reads the walks a ring reached and records what they
    came to, or says what the request waits for.

    [routes_generation] counts the patches saved and deleted. A ring that found
    no walk, and a rest, hold only for the patches of the generation the ring was
    sent in: a later save sends the ring again.

    The walks of a ring are read together:
    - The first usable answer, by patch and walk id, ends the request.
    - Otherwise the request waits while a walk runs or a receipt cannot be read.
    - Otherwise, when a walk may end differently, the ring is closed with
      [Patch_walk_unanswered] and the request rests: until the next beat, or, when
      every such walk waits for a stated time or for its set-up to change, for
      that. A stated time that has passed counts as the next beat.
    - Otherwise every walk ended for good and so does the request:
      [Input_refused] when a walk refused its size, else [Output_limit_reached]
      when one stopped at its output limit, else [Invalid_output].

    [heard] is called when a ring has its result, on the fiber that brings it. *)
