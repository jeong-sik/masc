(** The one audit row a Skill package write leaves, whoever asked for it: the
    operator editor route or a Keeper's [keeper_skill_publish]. *)

(** Line count for the audit [lines] metric. A final ['\n'] ends the last line
    rather than starting a new one (["a\nb\n"] -> 2). *)
val line_count : string -> int

(** What the row is about. [Published] names the exact reference the editor
    created. [Attempted] names the package a write began on when the editor
    cannot prove whether it committed: a [SKILL.md] may still be on disk and
    reach the catalog at the next refresh, so the attempt is recorded too. *)
type subject =
  | Published of Skill_reference.t
  | Attempted of
      { source_id : string
      ; package_id : string
      }

(** Attempt a [skill_write] row. [evidence] is the Keeper's own list and is
    recorded as given; the operator route passes none. [previous_revision] is
    the revision an update overwrote. A non-cancellation
    exception is logged and returned as [Audit_unconfirmed]: it can happen
    before or after append. A completed call is not a durable transaction
    with the Skill write. Cancellation is propagated. *)
val record :
  Workspace.config ->
  agent_id:string ->
  subject:subject ->
  source_text:string ->
  status:string ->
  ?evidence:string list ->
  ?previous_revision:string ->
  outcome:Audit_log.outcome ->
  unit ->
  Workspace_skill_publish.audit_observation
