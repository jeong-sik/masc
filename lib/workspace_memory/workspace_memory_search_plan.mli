(** A Curator search is a request for evidence, never an assignment. Only
    the host supplies the original words, owner filter and source identities.
    Rankings and evidence are always local to the current inventory. *)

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

type expansion
(** Only validated alternate terms and depths, bound to the complete
    ordered search question and its writer-confirmed subject images.
    Contains no original statements, rankings or classification answers. *)

type image =
  Workspace_memory_ledger.fact_ref -> Keeper_memory_commit_notifications.snapshot option

val retain :
  image:image -> prompt:string -> selected:Workspace_memory_ledger.pending_fact list ->
  t -> expansion option
(** [None] on fallback or if any subject lacks a continuous writer read. *)

val revalidate :
  image:image -> prompt:string -> selected:Workspace_memory_ledger.pending_fact list ->
  expansion -> t option
(** Only for the next authorized request of the same lane and prompt
    generation. Require the entire rendered question and every identity
    and image to match. Rebuild original terms from the fresh read. *)

val input : (string * Workspace_memory_ledger.pending_fact) list -> Yojson.Safe.t
(** New statements, request-local IDs and the shared search resource bounds.
    No source paths, ledger IDs, Keeper names or previously classified text. *)

val alternate_queries : searched:string list -> string list Argument_shape.t
(** Alternate descriptions of the subject, event or contrary outcome of a
    Keeper question. Use the Curator's total word and byte allowances before
    removing index-equivalent spellings, including previous searches. *)

val originals : because:(problem * problem list) -> Workspace_memory_ledger.pending_fact list -> t
(** If expansion failed, look up the stored words at the standard depth.
    This differs from the model choosing no alternatives. *)

val response : selected:(string * Workspace_memory_ledger.pending_fact) list -> t Argument_shape.t
(** The schema lists the selected local IDs and sets the exact row count.
    A single [alternative_lines] string holds one phrase per line so a
    client can constrain the word count across the entire row. The reader
    checks every allowance and that each fact occurs only once. *)

type violation =
  | Wrong_count
  | Wrong_shape
  | Repeated_subject
  | Null_character
  | Alternative_bytes
  | Alternative_words
  | Result_limit

val contract
  :  selected:(string * Workspace_memory_ledger.pending_fact) list
  -> Yojson.Safe.t * (Yojson.Safe.t -> (t, violation) result)
(** Schema and reader for one walk. Same validation as [response].
    Report only the first failed check of a decoded JSON answer. No
    response text or request-local identity travels with the reason. *)

val decode
  :  selected:(string * Workspace_memory_ledger.pending_fact) list
  -> Yojson.Safe.t
  -> (t, string) result
(** Exactly one plan per selected fact. Resolve by id, independent of answer
    order. Reject malformed terms, non-positive result counts and plans above
    the host's shared-memory query or result limits before ranking. Count all
    supplied words and bytes of each phrase, excluding the LF separators.
    Charge each distinct index query once per subject. The original and
    then the first spelling take precedence. An empty string requests only
    the original search. Empty lines in a nonempty string are invalid. *)
