(** A native response can later identify its archived input. For the first
    response, the final archive may instead belong to a later tool round.
    Compare the live input with a candidate previous archive while both are
    available. Only the ledger reader can decide whether these are the two
    requests it needs. *)

type t

val unpaired : Keeper_reply_capture.id -> t
val id : t -> Keeper_reply_capture.id

val observe :
  config:Workspace.config ->
  keeper:string ->
  runtime_id:string ->
  turn_ref:Ids.Turn_ref.t ->
  system_prompt:string ->
  messages:Agent_core.Types.message list ->
  tools:Agent_core.Tool.t list ->
  Keeper_reply_capture.id ->
  t
(** Called once on the first eligible native response, after the serialized
    input is bound and private context excluded. Reads at most one archive
    row and runs the comparison on the CPU pool. A missing or unusable
    candidate leaves only the current reservation. *)

val for_pair :
  earlier:Keeper_cache_outcome_reading.request ->
  earlier_capture:t ->
  current:Keeper_cache_outcome_reading.request ->
  current_capture:t ->
  Keeper_cache_outcome_reading.prefix option
(** Both identities, turn references, runtime and request scopes must match.
    The comparison is about the request parts, never a provider cache verdict. *)

val fields : t -> (string * Yojson.Safe.t) list
val of_fields : (string * Yojson.Safe.t) list -> (t option, string) result
(** A raw row retains the identities and structural change only. No text
    or content digests are added to the ledger. Invalid optional comparison
    evidence cannot replace a valid reservation or remove measured usage. *)

type digests

val digests_of_parts :
  Keeper_provider_input_snapshot.part list -> (digests, string) result

val compare_archives : earlier:digests -> current:digests -> Keeper_cache_outcome_reading.prefix
(** For an exact archive pair the reader uses the same comparison. *)
