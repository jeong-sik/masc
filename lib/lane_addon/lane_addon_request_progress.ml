open Result.Syntax
module Approval = Lane_addon_request_approval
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
type ('intent, 'wait) approval_of = ('intent, 'wait) Request_progress_laws.approval_fact =
  | Intent_pending of 'intent
  | Waiting_for_approval of 'intent * 'wait
type approval = (Approval.intent, Approval.wait) approval_of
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
  ( Yojson.Safe.t, string, Approval.intent, Approval.wait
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
type t =
  ( Yojson.Safe.t, string, Approval.intent, Approval.wait
  , Lane_addon_request_receipt.receipt ) Request_progress_laws.kept
let captured : t = Request_progress_laws.captured
let phase (t : t) = t.phase
let events (t : t) = List.rev t.events_rev
let transport_observation (t : t) = t.transport
let approval (t : t) = t.approval
let observer (t : t) = t.observer
let owes : t -> owed = Request_progress_laws.owes
let envelope kind fields = `Assoc (("event", `String kind) :: fields)
let evidence_event kind evidence = envelope kind ["evidence",evidence]
let event_to_json = function
  | Transport_observed evidence -> evidence_event "transport_observed" evidence
  | Approval_intended intent -> envelope "approval_intended" ["intent",Approval.intent_to_json intent]
  | Approval_wait_retained wait -> envelope "approval_wait_retained" ["wait",Approval.wait_to_json wait]
  | Observer event -> Lane_addon_request_receipt.event_to_json event
  | Dispatch_intended -> envelope "dispatch_intended" []
  | Admission_declined evidence -> evidence_event "admission_declined" evidence
  | Execution_observed (Waiting evidence) -> evidence_event "waiting" evidence
  | Execution_observed (Outcome_unknown evidence) -> evidence_event "execution_unknown" evidence
  | Execution_observed (Absent evidence) -> evidence_event "worker_absent" evidence
  | Judgment_retained judgment -> envelope "judgment_retained" ["judgment",judgment]
  | Commit_intended change -> envelope "commit_intended" ["before",change.before;"after",change.after]
  | Commit_uncertain evidence -> evidence_event "commit_unknown" evidence
  | Commit_retry_observed before -> envelope "commit_retry_observed" ["before",before]
  | Commit_observed after -> envelope "commit_observed" ["after",after]
  | Commit_conflicted observed -> envelope "commit_conflicted" ["observed",observed]
  | Successor_intended successor -> envelope "successor_intended"
      ["request_id",`String successor.request_id;"request_digest",`String successor.request_digest]
  | Successor_observed request_id -> envelope "successor_observed" ["request_id",`String request_id]
  | Refused {stage;evidence} ->
    let stage = match stage with Before_dispatch -> "before_dispatch" | Execution -> "execution" in
    envelope "refused" ["stage",`String stage;"evidence",evidence]
let event_of_json json =
  let* json = Lane_addon_action.canonical json in
  let* kind = match json with
    | `Assoc fields -> (match List.assoc_opt "event" fields with
        | Some (`String kind) -> Ok kind | _ -> Error "missing request progress event")
    | _ -> Error "request progress event must be an object" in
  let fields names =
    Json_decode_fields.object_fields ~context:"request progress event" ~required:("event" :: names) json in
  let evidence ctor = let* fields = fields ["evidence"] in Ok (ctor (List.assoc "evidence" fields)) in
  let value key ctor = let* fields = fields [key] in Ok (ctor (List.assoc key fields)) in
  match kind with
  | "approval_intended" ->
    let* fields = fields ["intent"] in
    let+ intent = Approval.intent_of_json (List.assoc "intent" fields) in
    Approval_intended intent
  | "approval_wait_retained" ->
    let* fields = fields ["wait"] in
    let+ wait = Approval.wait_of_json (List.assoc "wait" fields) in
    Approval_wait_retained wait
  | "observer_registration_intended" | "observer_registration_recorded"
  | "observer_completion_intended" | "observer_completion_recorded" ->
    let* event = Lane_addon_request_receipt.event_of_json json in Ok (Observer event)
  | "transport_observed" -> evidence (fun value -> Transport_observed value)
  | "dispatch_intended" -> let* _ = fields [] in Ok Dispatch_intended
  | "admission_declined" -> evidence (fun value -> Admission_declined value)
  | "waiting" -> evidence (fun value -> Execution_observed (Waiting value))
  | "execution_unknown" -> evidence (fun value -> Execution_observed (Outcome_unknown value))
  | "worker_absent" -> evidence (fun value -> Execution_observed (Absent value))
  | "judgment_retained" -> value "judgment" (fun value -> Judgment_retained value)
  | "commit_intended" -> let* fields = fields ["before";"after"] in
    Ok (Commit_intended {before=List.assoc "before" fields;after=List.assoc "after" fields})
  | "commit_unknown" -> evidence (fun value -> Commit_uncertain value)
  | "commit_retry_observed" -> value "before" (fun value -> Commit_retry_observed value)
  | "commit_observed" -> value "after" (fun value -> Commit_observed value)
  | "commit_conflicted" -> value "observed" (fun value -> Commit_conflicted value)
  | "successor_intended" ->
    let* fields = fields ["request_id";"request_digest"] in
    (match List.assoc "request_id" fields, List.assoc "request_digest" fields with
     | `String request_id, `String request_digest
       when String.trim request_id <> "" && Result.is_ok (Agent_core_sha256.of_hex request_digest) ->
       Ok (Successor_intended {request_id;request_digest})
     | _ -> Error "successor intent requires a nonblank child ID and its request digest")
  | "successor_observed" ->
    let* fields = fields ["request_id"] in
    (match List.assoc "request_id" fields with
     | `String request_id when String.trim request_id <> "" -> Ok (Successor_observed request_id)
     | _ -> Error "successor observation requires a nonblank child ID")
  | "refused" -> let* fields = fields ["stage";"evidence"] in
    let* stage = match List.assoc "stage" fields with
      | `String "before_dispatch" -> Ok Before_dispatch
      | `String "execution" -> Ok Execution
      | _ -> Error "unknown request refusal stage" in
    Ok (Refused {stage;evidence=List.assoc "evidence" fields})
  | _ -> Error "unknown request progress event"
let misfit_to_string : Request_progress_laws.misfit -> string = function
  | Out_of_order -> "event does not follow the original request progress"
  | Not_where_the_change_starts ->
    "commit retry observation does not establish the original before-state"
  | Not_where_the_change_leads -> "commit observation does not match the original expected state"
  | No_other_state -> "the state a change starts from or leads to is not a conflict"
  | Another_child -> "successor acknowledgement differs from its original intent"
  | Not_over -> "observer completion requires an original terminal domain fact"
  | Transport_known -> "transport observation is immutable and may be retained only once"
  | Approval_unlinked ->
    "approval wait does not follow its exact immutable intent, or approval fact is duplicated"
  | Note_out_of_order ->
    "observer event does not follow its original registration or completion intent"
(* Private fold boundary. Callers below have either decoded the wire event or
   validated a public event; repeating its wire codec here rehashes receipts. *)
let append_validated (t : t) (event : event) : (t, string) result =
  let digest_of (receipt : Lane_addon_request_receipt.receipt) = receipt.digest in
  match
    Request_progress_laws.add Yojson.Safe.equal String.equal Approval.wait_matches_intent digest_of
      t event
  with
  | Taken t -> Ok t
  | Left_out misfit -> Error (misfit_to_string misfit)
let append t (event : event) =
  let* event = match event with
    (* Receipt and approval construction are opaque. Their append boundaries
       check linkage and ordering; other public payloads still need codecs. *)
    | Observer _ | Approval_intended _ | Approval_wait_retained _ -> Ok event
    | Transport_observed _ | Dispatch_intended | Admission_declined _ | Execution_observed _ | Judgment_retained _
    | Commit_intended _ | Commit_uncertain _ | Commit_retry_observed _ | Commit_observed _
    | Commit_conflicted _ | Refused _ | Successor_intended _ | Successor_observed _ ->
      event_of_json (event_to_json event) in
  append_validated t event
let to_json t = `List (List.map event_to_json (events t))
let of_json = function
  | `List events -> List.fold_left (fun state json ->
      let* state = state in let* event = event_of_json json in
      append_validated state event) (Ok captured) events
  | _ -> Error "request progress must be an ordered event array"
