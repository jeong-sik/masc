(** The native GitHub pull request wire format. Only the public GitHub
    adapter constructs URLs. A webhook never chooses a host or credential. *)

type repository
val repository : Lane_webhook_condition.t -> (repository, string) result
(** Requires an exact repository name and an action constrained by the
    operator's delivery policy. *)

type request
val request :
  repository -> event:Lane_webhook_github_event.t option ->
  payload:Yojson.Safe.t -> request option
(** Validate the signed receipt before exposing a PR or selecting a lookup.
    [None] if the event, action, repository or public pull identity does
    not match. *)

val receipt : request -> Yojson.Safe.t
(** Only the validated facts at delivery. [current.status] is [not_requested].
    No PR observation or cached result is needed. *)

val target : request -> string * int
(** Configured repository and positive PR number. *)

type observation
val observation : request -> observed_at:float -> Github_http.public_read -> observation
(** Decode a transport result. No clock, network, cache or recipient lookup. *)

val describe : request -> observation -> Yojson.Safe.t
(** The facts in the signed public PR and, separately, the current GitHub
    answer. Checks immutable repository and PR IDs as well as the number.
    No title, body, login, branch name or response text is forwarded. *)
