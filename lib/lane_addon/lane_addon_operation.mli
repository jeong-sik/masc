(** What a caller can ask of a Lane Add-on instance, and the ways a request ends in an error. *)

type operation = Attach | List_live | Inspect | Inspect_live | Observe | Detach | Restart | Retain | Slice | Evidence | Act | Action_status
(** [List_live] names the instances that run now and the declarations, without
    their packages, rows or detached predecessors: those are read one instance
    at a time with [Inspect].

    [Inspect_live] is [Inspect] without an instance id and without the retained
    instances. It fails where [Inspect] fails.

    [Restart] is the operator's alone. It records on a declared worker that the
    worker is to be replaced, wakes the configuration pass and returns without
    waiting. The pass stops the worker the way it stops one whose declaration
    changed, and a later pass attaches the replacement from the same
    declaration. The declaration file is not changed. Before it stops the
    worker the pass asks whether the declaration is admitted and the package is
    ready. While either is refused the worker keeps running and the request
    waits; it ends with the worker. A check that only the attach makes can
    still refuse after the stop: the declaration then has an issue, and each
    pass tries again. The reply and a live instance carry the request as
    [restart_request]. A live instance also carries [stopping]: a worker that
    is stopping is refused, and its phase can still read [failed]. A worker
    without a declaration is refused: nothing would attach it again.

    [Retain] is the operator's alone. It takes over the resources of a native
    instance that failed because its cleanup was not confirmed, once the host
    confirms its admission and browser child claims settled. The instance
    becomes detached with [Native_retained], its leftover files stay in place
    (files for the Keeper an earlier cleanup moved stay in the store's
    [kept-files]), and its declaration may start a new instance. Any other caller, state or
    authority is refused without a change. *)

type error =
  | Request_rejected of string
  | Policy_rejected of string
      (** A Keeper-access refusal ([Keeper_access] denied or PAT lacks the
          keeper). Carried as its own constructor so classifiers never
          re-derive policy from the rendered message: tool results map it
          to [Policy_rejection] and HTTP to 403 exactly here. *)
  | Runtime_failed of string
  | Authorization_unread of string
      (** Whether the caller has access was not judged, because the
          authorization records cannot be trusted. Nothing was changed.
          HTTP answers 503. *)

val error_to_string : error -> string

val request_result : ('a, string) result -> ('a, error) result

val runtime_result : ('a, string) result -> ('a, error) result
