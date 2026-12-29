(** Host decisions for one resumed input. These identify how the prompt was
    composed, independently of any cache reads the model service reports. *)

type system_refresh = No_refresh | Observations_only | Full_system
(** The extra System packet in Developer context. The thread configuration
    is separate, as are retained tool results. *)

type action = Whole | Partial | Held
(** [Partial] replaces already delivered sections or facts with notices.
    [Held] omits the block from this prompt. *)

type t =
  { system_refresh : system_refresh
  ; blocks : (Prompt_block_id.t * action) list
  }
(** Only individually identified blocks in the current User prompt plan.
    Opaque messages have no block labels. No content or digests are retained. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Reject duplicate block identities and unknown decisions. *)
