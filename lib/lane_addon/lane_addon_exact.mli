(** A package's exact-output requests (RFC operator-quiz §4.3, K1): the request
    a worker lists, the host's retained record of it, and the result the
    package receives.

    The record is keyed by the declaration id and the request id. A call runs
    in three steps. The runner first resolves the add-on lane; a lane that is
    unconfigured, off or without admitted slots is retained as a not-final
    attempt (or ends as [Not_allowed] when the request sets [unconfigured] to
    [Refuse_when_unconfigured]), and nothing was sent. Then the request is retained and the call
    is entered. The call may wait for a provider admission permit; when it
    reaches a generation dispatch, one attempt is marked as started and
    written, and the request is sent. When that slot fails and the call goes on
    to another, the marker is taken back until the next dispatch: the call may
    wait for a permit without a limit, and nothing is in flight meanwhile. The
    outcome of the call is written after. So a request listed again after a
    restart gets the retained final result. A request whose call was cancelled,
    or whose process stopped, while the record held no marker is tried again. A
    request whose attempt is marked but has no outcome gets [Outcome_unknown]:
    the host cannot tell whether the provider received it, so it does not call
    again. A call that raises an exception while the marker is written ends its
    request as [Outcome_unknown]. A call that raises without one has no
    generation request in flight: [run] is an [Error] and writes no attempt, so
    the next run reads the record as it was.

    The Lane store lives under the base path, and only the server process that
    holds the base-path lease ([Server_startup_takeover.acquire_base_path_lock])
    calls [run]. So the requests this process is running are every request
    being run, and a started attempt this process is not running was cut off by
    a crash or a cancellation. *)

type image = private { media_type : string; data : string }
(** Inline canonical Base64. The declared image MIME type agrees with the
    signature and a readable dimension header. No path or URL is resolved. *)

type message =
  | User of { text : string; images : image list }
  | Assistant of string
(** User turns carry their text followed by any images, in order. The CLI
    one-shot path can only represent a sequence of text-only user turns. *)

type unconfigured_policy =
  | Wait_when_unconfigured
  | Refuse_when_unconfigured
(** What [run] does when the add-on lane is unconfigured, turned off, or has no
    admitted model slots. Temporary slot holds and an unpublished lane registry
    always wait as [Not_final]. *)

type request = private
  { request_id : string
  ; output : string  (** A [world.exact_outputs] name. *)
  ; system : string option
  ; messages : message list  (** Original roles and order are retained. *)
  ; schema : Yojson.Safe.t option
      (** Canonical request schema. Only an explicitly granted package output
          may use it; the package baseline remains mandatory. *)
  ; unconfigured : unconfigured_policy
      (** Defaults to [Wait_when_unconfigured] when omitted, [null], or ["wait"]. *)
  }

val request_of_json : Yojson.Safe.t -> (request, string) result
(** Exactly [kind = "exact_output"], [request_id], [output], [messages] and an
    optional [system], [schema] and [unconfigured]. A request schema must be a canonical JSON
    object; its dialect belongs to the consumer. A message requires [role]
    and [text]. Only a user message may add [images], a nonempty list of
    [{media_type, data}] objects. [unconfigured] is ["wait"], [null] or omitted for
    [Wait_when_unconfigured], and ["refuse"] for [Refuse_when_unconfigured].
    Unknown roles, unknown [unconfigured] values, extra or duplicate keys, a
    blank id or no message are refused. Roles, ordered image bytes and
    [Refuse_when_unconfigured] participate in the retained request digest. *)

val request_to_json : request -> Yojson.Safe.t
(** Omits ["unconfigured"] when [Wait_when_unconfigured] so existing request
    bytes and SHA-256 digests remain unchanged; emits ["unconfigured": "refuse"]
    when [Refuse_when_unconfigured]. *)

val digest : request -> string
(** SHA-256 of the request's canonical JSON. The same request id with a
    different digest is [Request_id_reused]. *)

type checked
(** An answer that matched the package's declared baseline schema. The [run]
    and [validate_answer] paths additionally check a supplied request schema's
    partial required shape. This does not prove full compliance with a
    consumer's request-schema dialect. Constructed by the
    [validate] function [run] hands to a call, or strict [final_of_json] decoding. *)

val checked_json : checked -> Yojson.Safe.t

val retained_request :
  store:Lane_addon_store.t -> declaration_id:string -> request_id:string ->
  ((request * string) option, string) result
(** The request the host keeps under [request_id], with its {!digest}. [None]
    when there is no record. [Error] when the record does not hold the request
    its id and digest name. Blocks on the file. *)

val schema_for_request : output:Lane_addon_types.exact_output -> request -> (Yojson.Safe.t, string) result
(** Check the exact output name and its request-schema grant, then return the
    provider requirement. Does not resolve a route or call a provider. *)
val validate_answer : output:Lane_addon_types.exact_output -> request -> Yojson.Safe.t -> (checked, string) result
(** Recheck the request-schema grant and the package baseline, plus the same
    partial shape check for new and retained results. The request cannot
    weaken the baseline. *)

type input_refusal =
  | Input_capacity
  | Context_overflow
  | Invalid_request
  | Request_body_refused

type usage = { input_tokens : int; output_tokens : int }

type patch_walk_ref = { patch_id : string; walk_id : string }
(** A named Keeper walk of a patch ({!Patchbay_walks}). In this module a walk
    otherwise means the visit of a lane's slots in order. *)

type answered_by =
  | Slot of string  (** The lane slot whose model answered the call. *)
  | Patch_walk of patch_walk_ref

(** How the request ended: by a call the host sent, or by the patch walks that
    were asked instead. Only a call's answer names a slot, and only a patch
    walk's answer names a walk. *)
type call_final =
  | Answered of { output : checked; answered_by : answered_by; usage : usage option }
  | Invalid_output of { detail : string }
      (** Every slot answered and no answer matched the schema. *)
  | Input_refused of input_refusal
      (** A provider refused this input itself; the same input cannot pass. *)
  | Output_limit_reached of { detail : string }
      (** The admitted candidates exhausted the provider's output limit.
          Kept distinct from invalid JSON, incomplete output and schema/domain
          rejection. This final never permits replay of the original request;
          any smaller successor is a separate consumer-owned decision. *)

(** What a package receives. Each one ends the request. *)
type final =
  | Call_final of call_final
  | Outcome_unknown
      (** A call may have been sent and no outcome was retained. *)
  | Not_allowed of { reason : string }
      (** The effective package does not permit this output or its request
          schema, or a request that asked for [Refuse_when_unconfigured] has
          no lane to run on. A newly refused request retains this final
          result, even after the selection changes. A refusal to deliver an
          already retained answer leaves that original answer intact; it can
          be delivered when the output is selected again. [reason] is text for
          a person. *)
  | Request_id_reused

(** Why the add-on lane could not take a call. Nothing was sent. *)
type lane_unavailable =
  | Lane_unconfigured
  | Lane_off
  | No_admitted_slots
  | Lane_registry_unavailable of { detail : string }
      (** The host has no published lane registry right now: before startup
          published one, or while a replacement is being committed. *)
  | Every_slot_held of { until : float }
      (** No slot of the lane may be sent this request now and at least one
          waits for a time its provider stated -- its account's stated reset,
          or the end of its own Retry-After -- so none was called. Any other
          slot is one whose provider refused this request for its size
          (RFC-exact-request-skips-a-slot-that-refused-its-input 3.2).
          [until] is the earliest stated time, Unix epoch seconds; the next
          host event after it walks the lane again. *)

(** A provider refusal of a sent call that may pass without changing the
    input. *)
type provider_refusal =
  | Provider_unavailable of { detail : string }
      (** Rate limit, overload, network or timeout. *)
  | Provider_auth_refused of { detail : string }
  | Provider_configuration_refused of { detail : string }
      (** A slot's runtime, quota, billing or the host could not take the
          call. It may pass after the operator changes one of them. *)

(** Why an attempt did not end the request. It stays listed and is tried
    again on the next host event; each attempt is retained as evidence. *)
type not_final =
  | Lane_unavailable of lane_unavailable
  | Provider_refused of provider_refusal
  | Patch_walk_unanswered of { patch_walks : patch_walk_ref list }
      (** Every patch walk that was asked has ended, none with an answer that
          counts, and at least one may end otherwise if it is asked again. The
          list is never empty. *)
  | Attempt_in_progress
      (** This process is running the same request now. *)

type attempt =
  | Final of final
  | Not_final of not_final

val final_status : final -> string
(** The [status] value {!final_to_json} writes. *)

val final_to_json : final -> Yojson.Safe.t
(** The result body a package receives. *)
val final_of_json : schema:Yojson.Safe.t -> Yojson.Safe.t -> (final, string) result
(** Strict host-result decoding, including the declared schema check for an
    answer. It never constructs a checked answer from unchecked wire JSON. *)

val not_final_reason : not_final -> string
(** The [reason] value {!not_final_to_json} writes. *)

val not_final_to_json : not_final -> Yojson.Safe.t
(** The reason an attempt did not end the request, as the host shows it. *)

val not_final_of_json : Yojson.Safe.t -> (not_final, string) result
(** Exactly what {!not_final_to_json} writes; any other reason or field is an error.
    A held [until] is also read as an integer, which is how the store writes
    a whole second. *)

(** What a sent call can end in. *)
type call_outcome =
  | Call_ended of call_final
  | Call_refused of provider_refusal

type execution_result = {
  outcome : call_outcome;
  receipt : Keeper_exact_walk_receipt.t;
}
(** Host-created evidence of the original call. It is retained separately from
    the unchanged worker outcome and cannot be supplied through worker JSON. *)

type call = validate:(Yojson.Safe.t -> (checked, string) result) -> execution_result
(** Sends the call. [validate] checks one answer against the package's
    declared schema. Raising other than [Eio.Cancel.Cancelled] while a
    generation request may be in flight is recorded as [Outcome_unknown]. *)

type dispatch = Measurement | Generation
(** What a call is about to send. [Measurement] is a token-count request: it
    returns no answer, so it leaves no started attempt. [Generation] is the
    request whose answer ends the call, over HTTP or through an official
    client. An official client's own admission, its account authorization and
    subscription probe, runs after [before_dispatch], so a client cut off
    there leaves a started attempt. *)

type runner = before_dispatch:(dispatch -> (unit, string) result) ->
  after_failed_call:(string -> unit) ->
  lane_key:string -> schema:Yojson.Safe.t ->
  size_refused:Keeper_exact_walk_receipt.http_slot list -> request -> (call, lane_unavailable) result
(** Resolves the add-on lane [lane_key] for the permitted provider [schema]
    (package baseline or request schema). The supplied [validate] still checks
    the package baseline independently. [size_refused] names the HTTP slots
    whose provider refused this request for its size while sending [schema],
    as {!run} read them from the request's retained proofs; the runner sends
    such a slot this request again only when no slot is held
    (RFC-exact-request-skips-a-slot-that-refused-its-input 3.2).
    It sends nothing and does not call [before_dispatch]; the returned [call]
    does both. The call must invoke the supplied [before_dispatch] after any
    provider admission wait, before every measurement, generation or
    official-client dispatch, naming which one it is. {!run} writes the
    started marker inside a [Generation] one, unless it is written already.
    An error of [before_dispatch] stops candidate progression; it is not a
    provider/input refusal.
    The call must invoke [after_failed_call] with what the slot said when a
    slot failed and it goes on to another, before it waits for that one: it has
    no request in flight then, and {!run} takes the started marker back. If the
    run ends without a proof, {!run} logs what the failed slots said, because
    the request's record names none of them. *)

module Retained_key : sig
  type t = private { declaration_id : string; request_id : string; digest : string }

  val of_record : Yojson.Safe.t -> (t, string) result
  (** The declaration, request ID and request digest a retained record of the
      Exact store names, read without decoding the rest of the record. *)

  val proof_path : t -> string
  (** The proof link of that request, below {!Lane_addon_store.root}. *)
end

val proof_store_roots : Yojson.Safe.t -> string list
(** The store roots the entries of a proof link name, read without decoding
    the link. *)

val check_retained_record : store:Lane_addon_store.t -> first:Yojson.Safe.t ->
  proof:Yojson.Safe.t option -> second:Yojson.Safe.t -> (unit, string) result
(** Decode one retained record of the Exact store and its proof link with the
    reads {!run} applies before reusing them: the record envelope, its
    original request, the declaration and request identity it names, every
    attempt and final, and every proof of the link against [store] and its
    attempt. Started markers are exactly [{"started":"<32 lowercase hex>"}]
    and only occur last in an open record. Unknown terminal attempts require
    their cause, and [raised] requires nonblank exception evidence. Old null
    markers and cause-less unknown attempts are refused: deployment requires a
    hard cut of those records and their consumer originals.

    [first] is the record as read before the link, [proof] the link ([None]
    when the request has none) and [second] the record read again after it.
    Both records are bound to the request and digest [first] names; the link
    is bound to the attempts of [second]. The server writes attempt n before
    proof n, so a link read between two reads of a live record matches the
    second one. Reads nothing and writes nothing. *)

type latest_execution =
  | Not_retained  (** The host holds no record of the request. *)
  | Without_proof
      (** The last attempt has no proof: none was made, or it is open, was
          deferred before its call, or ended as unknown. *)
  | Executed of { attempt_ordinal : int; schema : Yojson.Safe.t; execution : execution_result }

val read_latest_execution : store:Lane_addon_store.t -> declaration_id:string ->
  schema:Yojson.Safe.t -> request -> (latest_execution, string) result
(** What the last attempt of a request did, with the receipt of its walk.
    [schema] is the one the request was sent under. The whole original record
    and all its proofs are validated first. A refusal to deliver a retained
    final is not an execution, so it does not count as the last attempt. An
    attempt without a proof never borrows an earlier one. Reads only, on the
    calling thread. *)

val read_latest_slot_observations : store:Lane_addon_store.t -> declaration_id:string ->
  schema:Yojson.Safe.t -> request -> (Exact_lane_slot_observation.t list option,string) result
(** Read what {!read_latest_execution} does, then only the passive companion
    bound to the digest of that proof. Without a proof there is [None]. Old
    originals have [None]; current config, another attempt or another request
    never fills a missing endpoint/time.
    Diagnostic errors must not change dispatch, final delivery or domain ACK.
    Offload the whole read to a system thread in Eio contexts. *)
val proof_directory : declaration_id:string -> string
(** The Store directory below {!Lane_addon_store.root} that holds the original
    execution link of every request [declaration_id] ran. *)

(** An open request whose output has no lane table in [runtime.toml], held by
    the {!run_with} that found it. Each of the last four writes one attempt or
    the final to the request's record. *)
type without_table = {
  ring : int;
      (** 1, and one more for each retained [Patch_walk_unanswered]. *)
  keep : unit -> (unit, string) result;
      (** Retains the request if no record holds it yet. *)
  leave : unit -> (attempt, string) result;
      (** What {!run} does: a request that asked for [Refuse_when_unconfigured]
          ends [Not_allowed], any other is deferred. *)
  check : Yojson.Safe.t -> (checked, string) result;
      (** What an answer must match, as a slot's answer must. *)
  unanswered : patch_walk_ref list -> (attempt, string) result;
      (** Every walk of this ring ended, none with an answer that counts. *)
  filled : patch_walk_ref list -> call_final -> (attempt, string) result;
      (** The walks ended the request with this. An answer is of the one walk it
          names. *)
}

val run_with :
  ended:(attempt -> 'ran) ->
  without_table:(without_table -> ('ran, string) result) ->
  store:Lane_addon_store.t ->
  declaration_id:string ->
  package:Lane_addon_types.package ->
  runner:runner ->
  request ->
  ('ran, string) result
(** {!run}, which hands an open request over to [without_table] when the runner
    answers [Lane_unconfigured]. The request's claim is held until
    [without_table] returns, so no other run of it reads or writes the record
    meanwhile. *)

val run :
  store:Lane_addon_store.t ->
  declaration_id:string ->
  package:Lane_addon_types.package ->
  runner:runner ->
  request ->
  (attempt, string) result
(** Request-schema permission is checked before dispatch and delivery without
    replacing an already retained final. A retained [Answered] is checked against
    the current package baseline and the original request's partial required
    shape before delivery. The same pure checks are supplied inside the
    original HTTP/CLI candidate walk before acceptance. One that no longer
    matches is delivered as [Invalid_output] and the provider is not called
    again.

    Request identity is checked before output selection. A refused output
    cannot reuse a retained id with another body. New refusals are retained;
    refusing delivery of an existing final records the refusal without
    replacing the original final. A started attempt without an outcome or
    confirmed execution proof is retained as [Outcome_unknown] before selection is checked, so disabling an
    output cannot erase that uncertainty. Cancellation is checked after the
    request is retained and before the call is entered, and again after the
    started marker is written and before the generation request is sent.

    [Error] when [declaration_id] cannot own an add-on lane or when the
    record cannot be read or written. Nothing is delivered then. A returned
    call's original host proof is saved and strictly confirmed before outcome
    publication. Confirmed proof plus its original started marker permits
    publication-only recovery without resolving or invoking a runner. Missing
    proof keeps [Outcome_unknown]; invalid or unreadable proof refuses recovery.
    A call cancelled after a generation dispatch wrote the marker leaves its
    attempt started, even when the request was not sent yet. A call cancelled
    while no marker is on the record, before its first dispatch or once a slot
    failed, leaves the request retained with no started attempt, and the next
    run tries it again from its first slot. A call that ends with no marker on
    the record writes one before its proof. A marker save that reports a
    failure stops the call before its dispatch and is an [Error]. A marker that
    cannot be taken back stays, and the call goes on. An exception
    from the runner's resolution step propagates; nothing was sent and no
    attempt was written for it. *)
