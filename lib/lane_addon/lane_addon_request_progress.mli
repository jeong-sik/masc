(** Host-owned facts about one retained request. Recording a fact does not
    dispatch a worker, validate a model answer, authorize an effect or save a
    domain state. The original host adapter owns all of those boundaries.

    Which fact may follow which is proven ([proofs/request_progress]). The
    types are those of the proof, with the JSON and the approvals that a host
    keeps in them. *)
type 'json observation_of = 'json Request_progress_laws.sighting =
  | Waiting of 'json
  | Outcome_unknown of 'json
  | Absent of 'json
type observation = Yojson.Safe.t observation_of
type refusal_stage = Request_progress_laws.refusal_stage = Before_dispatch | Execution
type 'json refusal_of = 'json Request_progress_laws.no_answer =
  { stage : refusal_stage; evidence : 'json }
type refusal = Yojson.Safe.t refusal_of
type 'json change_of = 'json Request_progress_laws.edit = { before : 'json; after : 'json }
type change = Yojson.Safe.t change_of
type 'json commit_of = 'json Request_progress_laws.settling =
  { judgment : 'json; change : 'json change_of }
type commit = Yojson.Safe.t commit_of
type 'text successor_of = 'text Request_progress_laws.child =
  { request_id : 'text; request_digest : 'text }
type successor = string successor_of
(** The child request by its original request ID and the digest its owner
    record names it by; the child's body is stored once, by its own record. *)
type ('intent, 'wait) approval_of = ('intent, 'wait) Request_progress_laws.approval_fact =
  | Intent_pending of 'intent
  | Waiting_for_approval of 'intent * 'wait
type approval = (Lane_addon_request_approval.intent, Lane_addon_request_approval.wait) approval_of
type ('json, 'text, 'intent, 'wait, 'receipt) event_of =
      ('json, 'text, 'intent, 'wait, 'receipt) Request_progress_laws.fact =
  | Approval_intended of 'intent
  | Approval_wait_retained of 'wait
  | Transport_observed of 'json
  | Dispatch_intended
  | Admission_declined of 'json
  | Execution_observed of 'json observation_of
  | Judgment_retained of 'json
  | Commit_intended of 'json change_of
  | Commit_uncertain of 'json
  | Commit_retry_observed of 'json
  | Commit_observed of 'json
  | Commit_conflicted of 'json
  | Refused of 'json refusal_of
  | Successor_intended of 'text successor_of
  | Successor_observed of 'text
  | Observer of ('receipt, 'text) Lane_addon_request_receipt.event_of
type event =
  ( Yojson.Safe.t, string, Lane_addon_request_approval.intent, Lane_addon_request_approval.wait
  , Lane_addon_request_receipt.receipt ) event_of
type ('json, 'text) phase_of = ('json, 'text) Request_progress_laws.standing =
  | Captured
  | Admission_wait of 'json
  | Dispatch_pending of 'json observation_of option
  | Judged of 'json
  | Committing of 'json commit_of
  | Commit_unknown of 'json commit_of * 'json
  | Finished of 'json commit_of
  | Conflicted of 'json commit_of * 'json
  | Rejected of 'json refusal_of
  | Subdividing of 'json refusal_of * 'text successor_of
  | Subdivided of 'json refusal_of * 'text successor_of
type phase = (Yojson.Safe.t, string) phase_of
type owed = Request_progress_laws.owed = Nothing_owed | The_change | The_report
type t
val captured : t
val phase : t -> phase
val events : t -> event list
val transport_observation : t -> Yojson.Safe.t option
(** One immutable domain-owned transport evidence link, independent of phase.
    The host validates its original identity and actual evidence. Recording it
    performs no effect and claims neither a successful result nor a commit.
    Duplicate facts are rejected; all other transitions preserve it. *)
val approval : t -> approval option
(** Optional immutable approval facts, independent of the execution phase.
    [None] means no approval intent was recorded, not that an approval is
    absent from its queue. One intent and its exact wait link may be appended
    only while [Captured]; neither changes that phase. The wait must match
    the intent digest and complete request input hash. Duplicate or rebound
    intents/links are rejected, and every later phase preserves these facts.
    No intent is required for generic dispatch: each domain owner validates
    its own original binding and authorization. A retained wait is not Allow,
    an execution observation, or the [Admission_wait] refusal phase. *)
val observer : t -> Lane_addon_request_receipt.t
(** Orthogonal immutable observer intents/acknowledgements. Execution and commit
    transitions preserve them. Completion intent requires an original Finished,
    Conflicted or Refused (including its successor-link phases) fact. The domain
    owner must additionally validate the entire receipt against its original
    capture/judgment and confirm registry durability before recording an ACK. *)
val owes : t -> owed
(** What the host still has to do for the request: bring its judgment to the
    Task or the Goal, or tell the registry how it ended. [Nothing_owed] also
    covers a request that has no judgment yet and one that was refused. *)
val append : t -> event -> (t, string) result
(** Canonicalize payloads and validate the next transition. Dispatch is recorded
    before each admission RPC. Only an admission declined because it was not
    sent allows a later admission of the same captured request. Waiting,
    unknown and worker absence never permit redispatch. A declined admission is
    accepted only immediately after dispatch intent, before any execution
    observation.
    A late original judgment preserves earlier observations in the history.
    Commit retry requires a fresh exact before-state observation; confirmation
    requires the exact captured after-state. An execution or before-dispatch
    refusal can retain one immutable successor intent and acknowledge that same
    child's ID. The refusal itself remains terminal; neither fact permits
    redispatch or establishes that this consumer may narrow. The host checks
    that policy, whole-child derivation and durable parent acknowledgement
    before admission. Neither observation performs I/O. *)
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Strictly decode and fold the complete ordered history from Captured.
    Decode each event once, then fold its validated value without encoding and
    decoding it again. Unknown fields/events, invalid JSON, receipt digest
    mismatches and invalid transitions are errors. *)
