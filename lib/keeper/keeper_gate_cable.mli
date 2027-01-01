(** Who decides a tool call when a patch wires a tool cable for its Keeper (RFC
    a-patch-chooses-what-sits-in-an-agent-core-hook §2.3).

    {!Keeper_gate} asks here before its mode answers, and
    {!Tool_cable_laws.decide} decides. A call that no cable takes stays the
    Gate's own. A call that one takes waits here, in the caller's fiber, for the
    judge that the cable names. The patches are read here, so no caller of the
    Gate can leave the cable out.

    What needs the accounts, the models or the passage record lives above the
    Gate and comes from the installed {!host}. *)

(** A tool cable as one reading of the patches found it. *)
type cable =
  { patch_id : string
  ; patch_revision : Agent_core_sha256.t Lazy.Mutexed.t
        (** Reading that selected the cable. This is evidence only, not
            part of the cable identity checked after the judge replies. *)
  ; cable_id : string  (** Unique within its patch only. *)
  ; ends : Patchbay_signal.cable_ends
  }

type judgment =
  (Patch_walk_laws.block_reason, string, Patchbay_judges.silence) Tool_cable_laws.judgment

(** The approval that is open about a call, or why the queue cannot say whether
    there is one. *)
type open_question =
  ( Keeper_approval_queue_result.pending_submission
    , Keeper_approval_queue_result.storage_error )
    result

(** What became of a call that a cable took. *)
type ended =
  ( Patchbay_passage.not_delivered
    , Patch_walk_laws.block_reason
    , string
    , Patchbay_judges.silence
    , open_question )
    Tool_cable_laws.taken_end

type host =
  { closed :
      base_path:string ->
      keeper_name:string ->
      Patchbay_tool_path.t ->
      Patchbay_passage.not_delivered option
      (** Why the cable lets nothing through as things stand now. Asked at each
          reading, for a call that the cable takes. *)
  ; judge :
      base_path:string ->
      keeper_name:string ->
      patch_id:string ->
      judge:Patchbay_judges.judge ->
      call_id:string ->
      tells_place:bool ->
      tells_results:bool ->
      turn:string ->
      call:string ->
      judgment
      (** Asks [judge] about [call], made in [turn], and answers once a model gave
          a verdict or none is left to ask. [tells_place]: whether [call] says where
          it leaves its words. [tells_results]: whether [turn] holds what its finished
          calls gave back. *)
  ; record :
      base_path:string ->
      keeper_name:string ->
      cable ->
      Patchbay_signal.trigger_envelope ->
      ended ->
      unit
      (** Writes what became of a taken call in the cable's passage record. *)
  }

val install : host -> unit -> unit
(** [install host] has [host] answer from now on, and returns its removal.
    Without a host a call that a cable takes does not run, because nobody can ask
    its judge. *)

type 'permission answer =
  | Permitted of 'permission
      (** A permission for this very call lets it run. Nobody judged it. *)
  | Not_taken  (** No cable takes the call. The Gate decides as without patches. *)
  | Patches_unread
      (** Nobody can say whether a cable takes the call, so a person is asked. *)
  | Waits_unread of open_question
      (** Nor can anybody here, but the call was asked about before, and whoever
          was asked then may still answer. *)
  | Taken of Keeper_gate_types.taken_call * ended

val decide :
  ?destination:Keeper_gate_types.destination_look ->
  permitted:(unit -> 'permission option) ->
  waiting:(unit -> open_question option) ->
  Keeper_gate_types.request ->
  'permission answer
(** [permitted] looks for a permission that was given for this very call, and
    [waiting] for an open question that the same request asked about it. Each is
    asked only when the answer depends on it: [permitted] once, for a call that a
    cable takes or may take, and [waiting] for one whose cable is open or could not
    be read, and once more for a call that its judge let run.

    The judge is shown the call and the turn it belongs to, the turn as the Auto
    Judge is. It is told when a person refused this very call, and why, and the
    [destination] of the call. Secret values are masked in all of it. A judgment
    that is cancelled with the caller's fiber has no answer and leaves no passage
    line. *)
