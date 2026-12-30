(** A Curator search is a request for evidence, never an assignment. Only
    the host supplies the original words, owner filter and source identities.
    Plans are scoped to one captured inventory and prompt generation. *)

(** Evidence from the failed search, with no request text, model identity
    or provider detail. A plan with no alternatives is still a valid plan. *)
type rejection = Empty_or_partial | Not_json | Invalid_plan

type problem =
  | Template_unavailable
  | Walk_unavailable
  | Walk_stopped
  | No_candidate
  | Http_429
  | Candidate of rejection Exact_lane_slot_outcome.unanswered

module Problems : Set.S with type elt = problem

type query = private
  { original : string
  ; alternatives : string list
  ; per_query : int
  ; problems : Problems.t
  }
(** Index inputs in lookup order. Unicode whitespace separates words in
    both the original query and the alternatives. The subject itself
    remains the exact stored statement. *)

type t = query Workspace_memory_ledger.Fact_map.t

val input : (string * Workspace_memory_ledger.pending_fact) list -> Yojson.Safe.t
(** New statements, request-local IDs and the shared search resource bounds.
    No source paths, ledger IDs, Keeper names or previously classified text. *)

val originals : because:(problem * problem list) -> Workspace_memory_ledger.pending_fact list -> t
(** If expansion failed, look up the stored words at the standard depth.
    This differs from the model choosing no alternatives. *)

val response : selected:(string * Workspace_memory_ledger.pending_fact) list -> t Argument_shape.t
(** The schema lists only the selected local IDs and sets the exact row
    count. The reader also checks that each fact occurs only once. *)

val decode
  :  selected:(string * Workspace_memory_ledger.pending_fact) list
  -> Yojson.Safe.t
  -> (t, string) result
(** Exactly one plan per selected fact. Resolve by id, independent of answer
    order. Reject malformed terms, non-positive result counts and plans above
    the host's shared-memory query or result limits before ranking. Count all
    supplied words and bytes, but charge each distinct index query once per
    subject. The original and then the first spelling take precedence. An explicit
    empty alternatives list still requests the original search. *)
