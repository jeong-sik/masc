(** The native GitHub pull request wire format. Only the public GitHub
    adapter constructs URLs. A webhook never chooses a host or credential. *)

type repository
val repository : Lane_webhook_condition.t -> (repository, string) result
(** Requires an exact repository name and an action constrained by the
    operator's delivery policy. *)

type get = Github_http.public_get
type batch
val batch : ?get:get -> unit -> batch
(** One snapshot per repository and PR number within a single intake.
    An unreadable answer is shared only within that intake too. *)

val describe :
  batch -> repository -> after_read:(unit -> unit) -> event:Lane_webhook_github_event.t option ->
  payload:Yojson.Safe.t -> Yojson.Safe.t
(** The facts in the signed public PR and, separately, the current GitHub
    answer. Checks immutable repository and PR IDs as well as the number.
    No title, body, login, branch name or response text is forwarded. *)
