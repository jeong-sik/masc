(** Host decisions for one client input. These identify how the prompt was
    composed, independently of any cache reads the model service reports. *)

type system_refresh = No_refresh | Observations_only | Full_system
(** The extra System packet in Developer context. The thread configuration
    is separate, as are retained tool results. *)

type action = Whole | Partial | Held
(** [Partial] replaces already delivered sections or facts with notices.
    [Held] omits the block from this prompt. *)

type blocks = (Prompt_block_id.t * action) list

type t =
  { system_refresh : system_refresh
  ; blocks : blocks
  }
(** Only individually identified blocks in the current User prompt plan.
    Opaque messages have no block labels. No content or digests are retained. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Reject duplicate block identities and unknown decisions. *)

type claude_mode = Start | Start_unsaved | Resume of blocks

type claude = { mode : claude_mode; compacted : bool }
(** Only a resumed Claude Code turn can report individual User blocks.
    [compacted] records an observed boundary during this turn. It affects
    the next settlement, never the choices that produced this input. *)

val claude_to_json : claude -> Yojson.Safe.t
val claude_of_json : Yojson.Safe.t -> (claude, string) result
(** Reject blocks on starts and missing or ambiguous decisions on resumes. *)

type acp = Acp_start | Acp_resume of blocks
(** An ACP session can start over after an attempted resume. Only the
    delta that actually went to a resumed session has block decisions. *)

val acp_to_json : acp -> Yojson.Safe.t
val acp_of_json : Yojson.Safe.t -> (acp, string) result
(** No block list on a start. Require one on a resume. *)
