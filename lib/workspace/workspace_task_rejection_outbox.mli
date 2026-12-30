(** Rejection delivery obligations committed with the Task verdict. *)
val pending :
  Workspace_utils_backend_setup.config ->
  (Masc_domain.pending_completion_rejection list, string) result

type delivery =
  | Queued
  | Release_refused of { still_unroutable : unit -> (bool, string) result }

type acknowledgement = Acknowledged | Already_retired

val acknowledge :
  Workspace_utils_backend_setup.config -> item:Masc_domain.pending_completion_rejection ->
  delivery:delivery -> (acknowledgement, string) result
(** [Queued] moves the exact pending observation to delivered after rechecking
    its current owner. A permanent, still unroutable refusal ends only that
    unusable obligation without creating a delivery receipt. Neither case
    can retire a replacement. Count only [Acknowledged]. *)

type standing = Current | Obsolete

val standing_in_backlog :
  Masc_domain.backlog ->
  task_id:string -> verification_id:string -> producer:string -> reason:string ->
  authority:Masc_domain.completion_authority -> (standing, string) result
(** Classify an exact payload against the current typed relation and Task
    owner in one authoritative snapshot. An absent or replaced relation is
    obsolete whatever the Task's state: the write that ends a rejection drops
    its relation, and a backlog without either list does not decode. The
    current relation requires a unique Task in progress under its producer.
    Conflicting payloads or an inconsistent Task are errors, so the intake
    keeps its source. *)

val current_rejection :
  Masc_domain.backlog -> task_id:string ->
  Masc_domain.pending_completion_rejection option Masc_domain.masc_result
(** The unique pending or delivered rejection whose producer still owns
    this Task. A predecessor retained across release is not current.
    Ambiguity and inconsistent ownership are errors. *)

val submission_predecessor :
  Masc_domain.backlog -> Masc_domain.task -> string option Masc_domain.masc_result
(** For the Task selected under the backlog lock, identify the rejection
    preceding its next submission. A current delivery relation and an ID
    kept across a release are mutually exclusive. Neither a release note
    nor the producer's identity establishes a predecessor. *)

val retire : Masc_domain.backlog -> task_id:string -> Masc_domain.backlog
(** Remove both delivery records for this Task. A retained predecessor can
    never authorize delivery, acknowledgement or automatic release. *)

val standing :
  Workspace_utils_backend_setup.config ->
  task_id:string -> verification_id:string -> producer:string -> reason:string ->
  authority:Masc_domain.completion_authority -> (standing, string) result
(** An authoritative read at intake, not a grant for later Task mutations.
    Unreadable or recovered storage is an error, never an obsolete result. *)

val pending_in_backlog :
  Masc_domain.backlog -> item:Masc_domain.pending_completion_rejection ->
  (standing, string) result
(** The pending row must still match the entire observation, including
    [committed_at]. A delivered relation may still authorize intake, but
    cannot authorize another delivery or a release. *)

val is_retired :
  Workspace_utils_backend_setup.config -> item:Masc_domain.pending_completion_rejection -> bool
(** A fresh authoritative snapshot positively retires this submission.
    An unreadable or conflicting source never suppresses a retry. *)

type 'a publication = Published of 'a | Superseded

val deliver_if_pending :
  Workspace_utils_backend_setup.config ->
  item:Masc_domain.pending_completion_rejection ->
  deliver:(unit -> ('a, string) result) -> ('a publication, string) result
(** Under the backlog lock and its lease fence, reread authority and publish
    only a still-pending exact rejection. The caller must acquire the Keeper
    intake token before this call and must not reacquire it in [deliver].
    [deliver] performs only durable queue publication; notifications, wakeup
    and source acknowledgement run after this function releases its locks.
    A delivered receipt or absent exact pending identity never authorizes a new
    queue publication: it returns [Superseded] before consumer standing checks.
    This cannot be used as evidence to discard an existing queued source. *)
