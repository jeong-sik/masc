type check_state =
  | Checks_passing
  | Checks_failing
  | Checks_running
  | Checks_none

type review_state =
  | Review_approved
  | Review_changes_requested
  | Review_waiting
  | Review_none

type mergeable =
  | Mergeable
  | Conflicting
  | Mergeable_unknown

type actor =
  | Actor_user of string
  | Actor_bot of string
  | Actor_other of
      { typename : string option
      ; login : string option
      }
  | Actor_absent

type review_verdict =
  | Verdict_approved
  | Verdict_changes_requested
  | Verdict_commented
  | Verdict_dismissed
  | Verdict_pending
  | Verdict_unrecognized of string

type latest_review =
  { reviewer : actor
  ; verdict : review_verdict
  ; commit_oid : string option
  }

type latest_reviews =
  | Reviews_not_read
  | Reviews_read of
      { reviews : latest_review list
      ; truncated : bool
      }

type pull_request =
  { repo_slug : string
  ; number : int
  ; draft : bool
  ; checks : check_state
  ; review : review_state
  ; mergeable : mergeable
  ; author : string option
  ; title : string option
  ; head_oid : string option
  ; reviews : latest_reviews
  ; opened_by : actor
  ; writer_verdicts : latest_reviews
  }

type head_review =
  | Reviewed_on_head
  | Not_reviewed_on_head
  | Review_history_incomplete
  | Head_review_unknown

type failure =
  | Repository_not_visible
  | Token_rejected
  | Rate_limited of { reset_at : float option }
  | Forbidden of { status : int }
  | Http_status of { status : int }
  | Graphql_errors of { messages : string list }
  | Transport_failed of string
  | Response_unreadable of string

type repository_pulls =
  | Pulls_not_read
  | Pulls_read of
      { observed_at : float
      ; pulls : pull_request list
      ; undecodable : int
      }
  | Pulls_failed of
      { observed_at : float
      ; failure : failure
      }
  | Pulls_not_github

type reader =
  | Reader_not_declared
  | Reader_declaration_invalid of string
  | Reader_token_unreadable of Runtime_api_key_file.file_error
  | Reader_ready

type repository_entry =
  { repository_id : string
  ; url : string
  ; slug : string option
  ; pulls : repository_pulls
  }

type keeper_names =
  | Keepers_not_listed
  | Keepers_listed of string list
  | Keepers_list_failed of string

type rejected_token =
  { token_digest : string
  ; graphql_url : string
  }

type snapshot =
  { reader : reader
  ; repositories_error : string option
  ; repositories : repository_entry list
  ; keepers : keeper_names
  ; rejected_token : rejected_token option
  }

let initial =
  { reader = Reader_not_declared
  ; repositories_error = None
  ; repositories = []
  ; keepers = Keepers_not_listed
  ; rejected_token = None
  }

let resolved_reader snapshot =
  match snapshot.keepers with
  | Keepers_not_listed -> None
  | Keepers_listed _ | Keepers_list_failed _ -> Some snapshot.reader

(* Exact match: git records the author name as the runtime exported it, and
   a Keeper name that differs in case is another name. *)
let keeper_of_author ~keepers pull =
  match pull.author with
  | Some author when List.exists (String.equal author) keepers -> Some author
  | Some _ | None -> None

(* Only the review's commit and the head's object id are compared. *)
let review_on_head ~head (review : latest_review) =
  Option.equal String.equal review.commit_oid (Some head)

let head_review_of pull =
  match pull.head_oid, pull.reviews with
  | None, (Reviews_not_read | Reviews_read _) | Some _, Reviews_not_read -> Head_review_unknown
  | Some head, Reviews_read { reviews; truncated } ->
    if List.exists (review_on_head ~head) reviews
    then Reviewed_on_head
    else if truncated
    then Review_history_incomplete
    else Not_reviewed_on_head

let account = function
  | Actor_user login | Actor_bot login ->
    let trimmed = String.trim login in
    if String.equal trimmed "" || not (String.equal trimmed login) then None
    else Some (String.lowercase_ascii login)
  | Actor_other _ | Actor_absent -> None

(* A decision on the PR can survive a push. A later comment can also be
   the account's latest review without superseding its approval. Keep the
   two GitHub connections separate and qualify the opinion on its own SHA. *)
let head_approved pull =
  match pull.head_oid, account pull.opened_by, pull.reviews, pull.writer_verdicts with
  | Some head, Some author, Reviews_read { truncated = false; reviews = activity },
    Reviews_read { truncated = false; reviews }
    when String.trim head <> "" && String.equal head (String.trim head) ->
    let rec inspect approved = function
      | [] -> Some approved
      | review :: remaining ->
        match review.verdict with
        | Verdict_unrecognized _ | Verdict_changes_requested -> None
        | Verdict_dismissed | Verdict_pending | Verdict_commented ->
          inspect approved remaining
        | Verdict_approved ->
          match review.commit_oid, account review.reviewer with
          | None, _ | Some "", _ -> None
          | Some oid, _ when not (String.equal oid head) -> inspect approved remaining
          | Some _, None -> None
          | Some _, Some login when String.equal login author -> inspect approved remaining
          | Some _, Some login ->
            (* Disagreement between the two connections cannot prove approval.
               A comment may have followed the still-current decision. *)
            let same_actor latest = account latest.reviewer = Some login in
            match List.filter same_actor activity with
            | [] | _ :: _ :: _ -> None
            | [ latest ] ->
              match latest.verdict with
              | Verdict_commented -> inspect true remaining
              | Verdict_approved ->
                if review_on_head ~head latest then inspect true remaining else None
              | Verdict_unrecognized _ | Verdict_changes_requested
              | Verdict_dismissed | Verdict_pending -> None
    in
    inspect false reviews
  | (None | Some _), _, (Reviews_not_read | Reviews_read _),
    (Reviews_not_read | Reviews_read _) -> None

(* --- JSON --- *)

let check_state_to_string = function
  | Checks_passing -> "passing"
  | Checks_failing -> "failing"
  | Checks_running -> "running"
  | Checks_none -> "none"

let review_state_to_string = function
  | Review_approved -> "approved"
  | Review_changes_requested -> "changes_requested"
  | Review_waiting -> "waiting"
  | Review_none -> "none"

let mergeable_to_string = function
  | Mergeable -> "mergeable"
  | Conflicting -> "conflicting"
  | Mergeable_unknown -> "unknown"

let actor_to_yojson = function
  | Actor_user login -> `Assoc [ "kind", `String "user"; "login", `String login ]
  | Actor_bot login -> `Assoc [ "kind", `String "bot"; "login", `String login ]
  | Actor_other { typename; login } ->
    `Assoc
      [ "kind", `String "other"; "typename", Json_encode.string_opt typename; "login", Json_encode.string_opt login ]
  | Actor_absent -> `Assoc [ "kind", `String "absent" ]

let verdict_to_string = function
  | Verdict_approved -> "approved"
  | Verdict_changes_requested -> "changes_requested"
  | Verdict_commented -> "commented"
  | Verdict_dismissed -> "dismissed"
  | Verdict_pending -> "pending"
  | Verdict_unrecognized _ -> "unrecognized"

let head_review_to_string = function
  | Reviewed_on_head -> "reviewed_on_head"
  | Not_reviewed_on_head -> "not_reviewed_on_head"
  | Review_history_incomplete -> "review_history_incomplete"
  | Head_review_unknown -> "unknown"

let failure_to_yojson = function
  | Repository_not_visible -> `Assoc [ "kind", `String "repository_not_visible" ]
  | Token_rejected -> `Assoc [ "kind", `String "token_rejected" ]
  | Rate_limited { reset_at } ->
    `Assoc
      [ "kind", `String "rate_limited"
      ; ("reset_at", match reset_at with Some at -> `Float at | None -> `Null)
      ]
  | Forbidden { status } -> `Assoc [ "kind", `String "forbidden"; "status", `Int status ]
  | Http_status { status } -> `Assoc [ "kind", `String "http_status"; "status", `Int status ]
  | Graphql_errors { messages } ->
    `Assoc
      [ "kind", `String "graphql_errors"
      ; "messages", `List (List.map (fun m -> `String m) messages)
      ]
  | Transport_failed message ->
    `Assoc [ "kind", `String "transport_failed"; "message", `String message ]
  | Response_unreadable message ->
    `Assoc [ "kind", `String "response_unreadable"; "message", `String message ]

let token_file_error_to_string = function
  | Runtime_api_key_file.Relative_path -> "relative_path"
  | Runtime_api_key_file.Not_an_owned_regular_file -> "not_an_owned_regular_file"
  | Runtime_api_key_file.Missing -> "missing"
  | Runtime_api_key_file.Not_private -> "not_private"
  | Runtime_api_key_file.Empty -> "empty"
  | Runtime_api_key_file.Control_character -> "control_character"
  | Runtime_api_key_file.Json_document -> "json_document"

let reader_to_yojson = function
  | Reader_not_declared -> `Assoc [ "state", `String "not_declared" ]
  | Reader_declaration_invalid reason ->
    `Assoc [ "state", `String "declaration_invalid"; "reason", `String reason ]
  | Reader_token_unreadable error ->
    `Assoc [ "state", `String "token_unreadable"; "error", `String (token_file_error_to_string error) ]
  | Reader_ready -> `Assoc [ "state", `String "ready" ]

(* --- Projection --- *)

let projection = Atomic.make initial
let publish snapshot = Atomic.set projection snapshot
let current () = Atomic.get projection
