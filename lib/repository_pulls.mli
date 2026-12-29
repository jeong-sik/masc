(** The server's latest reading of the open pull requests of the registered
    GitHub repositories, as plain data (RFC
    keeper-world-state-shows-open-work S1).

    The reader that fills it stays in [masc_server]
    ([Server_repository_pulls]: GraphQL, the server's own token file, one
    refresh every 60 seconds). The data types, the JSON projection and the current
    value live here so that code in [masc], such as a Keeper tool, reads the
    same snapshot the HTTP route shows. Nothing here is persisted: GitHub is
    the source of these facts, so a restart starts at {!initial} and the next
    refresh replaces it. *)

(** {1 Pull request facts} *)

type check_state =
  | Checks_passing
  | Checks_failing
      (** A check run or status on the head commit failed. A cancelled run is
          no verdict and does not count. *)
  | Checks_running
  | Checks_none
      (** The head commit has no status check rollup, or the pull request
          reported no commit, or the head commit has no check run or commit
          status other than cancelled runs. *)

type review_state =
  | Review_approved
  | Review_changes_requested
  | Review_waiting
  | Review_none
      (** GitHub reports no review decision: the base branch requires no
          review. *)

type mergeable =
  | Mergeable
  | Conflicting
  | Mergeable_unknown
      (** GitHub has not computed mergeability yet (its [UNKNOWN]). *)

type actor =
  | Actor_user of string  (** A GitHub user's login. *)
  | Actor_bot of string  (** A bot account's login. *)
  | Actor_other of
      { typename : string option
      ; login : string option
      }
      (** An actor type this reader does not name (an organization, a
          mannequin), with GitHub's [__typename] and login as sent.
          [typename] is [None] when the answer carried none. *)
  | Actor_absent  (** GitHub gave [null]: the account was deleted. *)

type review_verdict =
  | Verdict_approved
  | Verdict_changes_requested
  | Verdict_commented
  | Verdict_dismissed
  | Verdict_pending
  | Verdict_unrecognized of string
      (** A review state GitHub sent that this build does not know, as sent.
          It is shown, never branched on. *)

type latest_review =
  { reviewer : actor
  ; verdict : review_verdict
  ; commit_oid : string option
      (** The commit the review was submitted against; [None] when GitHub
          reports no commit for it. *)
  }
(** The last review one account left on a pull request (GitHub's
    [latestReviews]). *)

type latest_reviews =
  | Reviews_not_read
      (** The answer carried no readable review list. This is not "no
          reviews". *)
  | Reviews_read of
      { reviews : latest_review list
      ; truncated : bool
          (** GitHub holds more accounts than the page read
              ([pageInfo.hasNextPage]). *)
      }

type pull_request =
  { repo_slug : string  (** [owner/repo] *)
  ; number : int
  ; draft : bool
  ; checks : check_state
  ; review : review_state
  ; mergeable : mergeable
  ; author : string option
      (** The git author name of the newest commit with one parent among
          the pull request's latest commits: a merge commit
          is skipped because its author brought the base in. [None] when
          that window holds no such commit, or GitHub gives its author or
          name as [null]. *)
  ; title : string option  (** [None] when the answer carried no title. *)
  ; head_oid : string option
      (** The head commit's object id ([headRefOid]); [None] when the answer
          carried none. *)
  ; reviews : latest_reviews
  ; opened_by : actor
      (** GitHub's PR account, separate from the displayed commit author. *)
  ; writer_verdicts : latest_reviews
      (** GitHub's latestOpinionatedReviews, restricted to writers. A later
          comment by the same account leaves its verdict in this connection. *)
  }

type head_review =
  | Reviewed_on_head
      (** The last review of some account is on the current head commit. *)
  | Not_reviewed_on_head
      (** The review list was read in full and none of it is on the head commit. *)
  | Review_history_incomplete
      (** The list was cut ([truncated]) and the part read has none on the head
          commit, so the part not read may. *)
  | Head_review_unknown  (** The head commit or the review list was not read. *)

type failure =
  | Repository_not_visible
      (** GitHub answered [NOT_FOUND] on the repository: the reader's account cannot see
          this repository (a private repository it has no access to, or a
          remote that no longer exists). *)
  | Token_rejected
      (** 401: the token was refused. The token file is still read on every
          refresh, but GitHub is asked again only once it holds a different
          token; until then this failure stands with its first
          [observed_at]. *)
  | Rate_limited of { reset_at : float option }
      (** GitHub's rate limit. With [Some t], GitHub's own time to wait
          until ([retry-after] from the moment of the answer, else
          [x-ratelimit-reset]), no
          request is sent before [t] and this failure stands until then. With
          [None] (GitHub sent no reset header, or curl older than 7.84 could
          not read it) there is no time to wait for that would be GitHub's
          rather than a number of ours, so the next refresh asks again at the
          normal 60 s pace. *)
  | Forbidden of { status : int }
      (** 403 with neither an exhausted rate limit nor [retry-after], e.g.
          organisation policy. *)
  | Http_status of { status : int }
  | Graphql_errors of { messages : string list }
  | Transport_failed of string
  | Response_unreadable of string
      (** The body was not the GraphQL shape this reader asks for. *)

type repository_pulls =
  | Pulls_not_read  (** Not read since this server started. *)
  | Pulls_read of
      { observed_at : float
      ; pulls : pull_request list
      ; undecodable : int
          (** Pull request rows carrying a value this build does not know
              (a new GitHub enum member, a missing field). They are counted,
              never folded into [Checks_none] or [Review_none]. *)
      }
  | Pulls_failed of
      { observed_at : float
      ; failure : failure
      }
  | Pulls_not_github
      (** The remote is not one of the three spellings for the configured
          host that [Server_repository_pulls.github_slug_of_remote] reads; not read. *)

(** {1 Reader} *)

type reader =
  | Reader_not_declared
      (** runtime.toml declares no [\[repositories\] github_token_file]. *)
  | Reader_declaration_invalid of string
      (** runtime.toml is unreadable, [\[repositories\]] has a key this
          build does not know, [github_token_file] is not a string,
          [github_host] is not a bare hostname, [graphql_url] is not an
          [https://] URL, or a non-default [github_host] has no
          [graphql_url]. *)
  | Reader_token_unreadable of Runtime_api_key_file.file_error
      (** The declared token file fails the check of every credential file
          ({!Runtime_api_key_file.read_file}). *)
  | Reader_ready

(** {1 Snapshot} *)

type keeper_names =
  | Keepers_not_listed  (** Before the first refresh. *)
  | Keepers_listed of string list
      (** The persisted Keeper names ({!Keeper_meta_store.keeper_names_result}),
          read once per refresh. *)
  | Keepers_list_failed of string
      (** The Keeper list could not be read, or reading it raised (the
          exception text). No pull request is then said to be a Keeper's or
          not, and the GitHub reads of the same refresh still publish. *)

type repository_entry =
  { repository_id : string
  ; url : string
  ; slug : string option  (** [owner/repo] when the remote is on the configured host. *)
  ; pulls : repository_pulls
  }

type rejected_token =
  { token_digest : string  (** BLAKE256 hex of the token, never the token itself. *)
  ; graphql_url : string  (** The endpoint that refused it. *)
  }
(** The token GitHub last refused and where. The same token posted to another
    [graphql_url] has not been refused yet. *)

type snapshot =
  { reader : reader
  ; repositories_error : string option
      (** The rows are from an earlier refresh, and why: the registered
          repository list could not be read, or the refresh raised. A
          sentence for the operator, not a code to match on. [None] after
          any refresh that read the list. *)
  ; repositories : repository_entry list
  ; keepers : keeper_names
  ; rejected_token : rejected_token option
      (** The token GitHub last refused, and the endpoint that refused it.
          No read answers with it. *)
  }

val initial : snapshot
(** Before the first refresh: no reader resolved, no repository read. *)

val resolved_reader : snapshot -> reader option
(** The reader as a refresh resolved it. [None] before the first refresh has
    returned: the [Reader_not_declared] in {!initial} is a starting value and
    not something the server found out. *)

val keeper_of_author : keepers:string list -> pull_request -> string option
(** [Some author] when the pull request's [author] (its newest single-parent
    commit's author name) is exactly one of [keepers] (case counts); [None]
    otherwise. A Keeper leaves the branch after opening a pull request, so the
    join is by who wrote the last commit, not by which checkout has the
    branch. The result is for display
    only and is not an identity for authority: any committer can set the
    author name. *)

val review_on_head : head:string -> latest_review -> bool
(** Whether the review was submitted against the commit with object id [head].
    A review that reports no commit is not on it. *)

val head_review_of : pull_request -> head_review
(** Whether some account's last review sits on the head commit. Only the
    review's commit and the head's object id are compared: who wrote the
    review, what it said and the pull request's comments do not count, and
    a review of an older commit does not either. *)

val head_approved : pull_request -> bool option
(** Whether the complete review evidence contains a current approval from
    another GitHub account with write access. [None] means the evidence is
    incomplete. The branch-wide decision remains a separate condition. *)

val check_state_to_string : check_state -> string
(** [passing] | [failing] | [running] | [none]. *)

val review_state_to_string : review_state -> string
(** [approved] | [changes_requested] | [waiting] | [none]. *)

val mergeable_to_string : mergeable -> string
(** [mergeable] | [conflicting] | [unknown]. *)

val verdict_to_string : review_verdict -> string
(** [approved] | [changes_requested] | [commented] | [dismissed] | [pending]
    | [unrecognized]. A {!Verdict_unrecognized} keeps its text in the
    constructor, not here. *)

val head_review_to_string : head_review -> string
(** [reviewed_on_head] | [not_reviewed_on_head] | [review_history_incomplete]
    | [unknown]. *)

val actor_to_yojson : actor -> Yojson.Safe.t
(** [{"kind": "user", "login": ...}], the same with ["bot"],
    [{"kind": "other", "typename": ..., "login": ...}] (each a string or
    [null]) and [{"kind": "absent"}]. *)

val failure_to_yojson : failure -> Yojson.Safe.t
(** [{"kind": ...}] plus the fields of that failure. The Lane
    Add-on GitHub read and the pull request tool report a failure this way. *)

val token_file_error_to_string : Runtime_api_key_file.file_error -> string
(** [relative_path] | [not_an_owned_regular_file] | [missing] | [not_private]
    | [empty] | [control_character] | [json_document]. Neither the path nor
    the content is in it. *)

val reader_to_yojson : reader -> Yojson.Safe.t
(** [{"state": ...}] plus the fields of that state.
    [{"state": "token_unreadable", "error": e}] names the file check that
    failed with {!token_file_error_to_string}. *)

(** {1 Projection} *)

val publish : snapshot -> unit
(** Stores the snapshot a refresh ended with. Readers see it from their next
    {!current}. *)

val current : unit -> snapshot
(** The latest published snapshot, or {!initial} before the first one. *)
