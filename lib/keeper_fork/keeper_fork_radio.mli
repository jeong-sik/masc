(** Protocol for one invited guest at one station. The host obtains the
    event under the current Keeper principal before calling this module.
    A question and an eventual acknowledgement come from the worker. *)
type question
val question : string -> question option
(** Decode a panel question notice at the station boundary. This notice
    can be shared. It grants no permission to read or answer a question. *)

type wire
val wire :
  keeper:string -> guest:string -> installation:string -> output:string ->
  event:string -> question -> wire option
(** [keeper] owns the receipt and [guest] comes from its private line.
    [None] when they differ. The output is an opaque return address. *)

val inbox : wire -> Yojson.Safe.t

val inbox_unavailable : Yojson.Safe.t option -> bool
(** Only for a failed read. Recognize the worker's structured error,
    never prose or fields from a possibly completed mutation. *)

type snapshot = private
  { invitation : Keeper_fork.invitation
  ; context : string
  ; review : bool
  }

val snapshot : wire -> Yojson.Safe.t -> (snapshot, string) result
(** Requires the exact recipient, an open invitation and the worker's
    whole question. A pending script is not a fresh invitation. *)

val revalidate : wire -> Keeper_fork_store.row -> Yojson.Safe.t -> (unit, string) result
(** Pass the worker's fresh inbox observation at the model release boundary.
    A preflight response cannot authorize a send after a wait. The worker
    owns question revisions across ordinary changes of the on-air clock. *)

type rejection = Before_effect of string | Unknown of string

val prepare :
  wire -> Keeper_fork_store.row ->
  read:(unit -> (Yojson.Safe.t, string) result) ->
  compute:(unit -> (Keeper_fork.draft, Keeper_fork_runner.failure) result) ->
  send:(Keeper_fork_store.row -> Yojson.Safe.t -> (Yojson.Safe.t, rejection) result) ->
  Keeper_fork_runner.plan
(** Recheck the invitation before using the isolated model. Only a
    well-formed decision can produce an effect closure. [send] must
    revalidate live authority after the supervisor persists intent. *)

val closure_evidence :
  wire -> Keeper_fork_store.row -> Yojson.Safe.t -> string option
(** A read can establish that the old invitation no longer admits a reply,
    including a handoff to the script desk. It cannot establish who sent
    a particular answer or overwrite the original outcome. *)

type disposition = In_review | Recorded | Declined

val disposition : Keeper_fork.invitation -> string -> disposition option
(** Interpret an internal receipt for this invitation. A confirmed
    recording does not establish that the station has aired it. *)
