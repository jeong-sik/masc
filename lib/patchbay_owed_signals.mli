(** The signals a host's receipts still owe, as this server process knows
    them: a deliberation's end ({!Patchbay_fusion_host}), an Add-on action's
    completion ({!Patchbay_addon_host}) or a group check run's end
    ({!Keeper_check_run_service}, whose receipt is the run's record).

    A signal is listed when its receipt comes to owe it. It leaves the list
    once a publish answers [Ok] (it was marked sent, or the receipt owes
    nothing), or when its host forgets it because the receipt closed. A
    maintenance tick reads only listed receipts, and publishes again each one
    that failed. A receipt is a source that keeps its event until a routing
    pass answers [Ok], as a Task outbox row does. The receipts on disk stay
    the truth: each host lists the open receipts it can read again at the
    next start. Each host keeps one {!t}.

    @stability Evolving *)

type 'id t
(** ['id] is what the host names its receipts by. *)

val create : compare:('id -> 'id -> int) -> 'id t
(** [compare] gives the order of {!listed}. *)

val note : 'id t -> masc_dir:string -> 'id -> unit
(** Lists the request id as owed in [masc_dir]. A listed one is left as it
    is. *)

val forget : 'id t -> masc_dir:string -> 'id -> unit
(** Takes the request id off the list: its receipt closed, or is gone. *)

val listed : 'id t -> masc_dir:string -> 'id list
(** The request ids listed for [masc_dir], in order. *)

val publish_once :
  'id t ->
  masc_dir:string ->
  request_id:'id ->
  (unit -> (unit, string) result) ->
  (unit, string) result
(** Runs the publish function for a listed signal that no other fiber is
    publishing. A signal that is not listed, or is being published, answers
    [Ok] without it. The function reads the receipt as it stands when it runs.

    The signal leaves the list after [Ok] only. After an [Error] or an
    exception it waits in the list for the next maintenance tick, and
    [Error] carries the detail or the exception. [Eio.Cancel.Cancelled] is
    raised again and leaves the signal listed too. *)
