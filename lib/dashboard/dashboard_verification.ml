(** Dashboard projection for verification requests.

    Reads [<base_path>/.masc/verifications/*.json] via
    {!Verification.list_projected} and emits the Mission detail table row
    structure. No mutation, no network. *)

module V = Verification

(* ── Constants ──────────────────────────────────────── *)

let default_limit = 100
let min_limit = 1
let max_limit = 500

(* ── Helpers ────────────────────────────────────────── *)

let clamp_limit limit =
  let l = match limit with
    | Some n -> n
    | None -> default_limit
  in
  if l < min_limit then min_limit
  else if l > max_limit then max_limit
  else l

(* An offset past the end yields an empty page rather than an error: a reader
   paging forward should land on "nothing further", not on a failure.

   A negative offset lands on the first page. Not for safety -- [List.drop]
   returns the whole list on a negative count in 5.5 (it raised in 5.3 only) --
   but for the numbers beside the page: an unclamped [-5] would be echoed as
   [offset] and would make [truncated = total > offset + returned] compare
   against a place the list does not have. The HTTP boundary refuses a
   negative offset before it arrives; an in-process caller that passes one
   gets the first page, reported as the first page. *)
let clamp_offset offset = match offset with
  | Some n when n > 0 -> n
  | Some _ | None -> 0

(* ── Queue view ─────────────────────────────────────── *)

(** Which question the caller asks of the same directory.

    The store has no removal path, so [verifications/] holds every request
    ever submitted, including those whose task finished weeks ago. Reading it
    as one list answers "what was ever submitted", which is not the question
    an operator looking for work is asking. The two questions are named rather
    than separated by a column the reader has to filter by eye. *)
type requested_view =
  | Ask_awaiting
  | Ask_all
[@@deriving enumerate]

let requested_view_to_string = function
  | Ask_awaiting -> "awaiting"
  | Ask_all -> "all"

(** An unrecognised name is refused rather than defaulted. A caller that
    misspells the parameter and silently receives the whole history has been
    told nothing, and the history is the larger and more misleading of the two
    answers. *)
let requested_view_of_string = function
  | "awaiting" -> Ok Ask_awaiting
  | "all" -> Ok Ask_all
  | other ->
    Error
      (Printf.sprintf
         "unknown view %S: expected %S or %S"
         other
         (requested_view_to_string Ask_awaiting)
         (requested_view_to_string Ask_all))

(** What the backlog is waiting on, read by the caller and handed in.

    This module reads the request store and nothing else, so the join key
    arrives rather than being fetched -- the projection stays a pure function
    of its arguments and its tests need no backlog on disk.

    [Backlog_unreadable] is carried instead of collapsing to an empty list:
    "the backlog names nothing" and "the backlog could not be read" are
    different answers, and only the first one means there is no work. *)
type awaiting_task = { request_id : string }

type awaiting_join =
  | Backlog_read of { live : awaiting_task list }
  | Backlog_recovered of
      { live : awaiting_task list
      ; detail : string
      }
      (** The primary backlog did not read and a [.last-good] snapshot did.
          The queue is computed, and is as old as that snapshot: a task that
          submitted after it is not in this answer. Folded into
          [Backlog_read] this was a queue that looked current and was not. *)
  | Backlog_unreadable of string

(** The view with everything it needs to be answered. [Ask_awaiting] cannot be
    resolved without the backlog, so the resolved form carries it and a caller
    cannot ask for the queue while holding no join. *)
type queue_view =
  | Awaiting_operator of awaiting_join
  | All_requests

let queue_view_requested = function
  | Awaiting_operator _ -> Ask_awaiting
  | All_requests -> Ask_all

(** The request id each awaiting task is waiting on.

    [AwaitingVerification] carries that id, so the queue is a join on identity
    rather than a scan for tasks whose status happens to match. The difference
    is not cosmetic: a task re-submitted N times leaves N records in the store
    and is waiting on exactly one of them. Matching by status alone drew all N.

    Every status is named so a new one has to be given an answer here rather
    than inheriting "not waiting" from a catch-all. *)
let awaiting_tasks (backlog : Masc_domain.backlog) : awaiting_task list =
  List.filter_map
    (fun (task : Masc_domain.task) ->
      match task.Masc_domain.task_status with
      | Masc_domain.AwaitingVerification { verification_id; _ } ->
        Some { request_id = verification_id }
      | Masc_domain.Todo
      | Masc_domain.Claimed _
      | Masc_domain.InProgress _
      | Masc_domain.Done _
      | Masc_domain.Cancelled _ -> None)
    backlog.Masc_domain.tasks

(** The view [requested] asks for, with the backlog join it needs read from
    [config]. A backlog that cannot be read is carried, never replaced by the
    unfiltered store: that would answer "what is waiting on me" with every
    request ever submitted. A queue computed from a [.last-good] snapshot is
    carried as such, since anything submitted after the snapshot is missing
    from it. *)
let queue_view ~config (requested : requested_view) : queue_view =
  match requested with
  | Ask_all -> All_requests
  | Ask_awaiting ->
    Awaiting_operator
      (match Workspace_backlog.read_backlog_observation_with_source_r config with
       | Ok { Workspace_backlog.observed_backlog; recovered_from = None } ->
         Backlog_read { live = awaiting_tasks observed_backlog }
       | Ok { Workspace_backlog.observed_backlog; recovered_from = Some recovery } ->
         Backlog_recovered
           { live = awaiting_tasks observed_backlog
           ; detail =
               Printf.sprintf
                 "read from %s after the primary backlog failed: %s"
                 recovery.Workspace_backlog.recovery_path
                 recovery.Workspace_backlog.primary_error
           }
       | Error detail -> Backlog_unreadable detail)

(** Criteria are the exact completion-contract statements. *)
let completion_contract_of_criteria (criteria : V.criterion list) : string list =
  criteria

(** Read one required current-schema evidence list. Empty arrays are valid;
    missing or malformed fields carry a public projection error and malformed
    arrays are never partially projected. *)
let string_list_of_output field (output : Yojson.Safe.t)
  : string list * string option =
  let missing () =
    [], Some (Printf.sprintf "missing current-schema field %S" field)
  in
  let malformed detail =
    ( [],
      Some (Printf.sprintf
        "malformed current-schema field %S: %s" field detail) )
  in
  let rec strings acc = function
    | [] -> Some (List.rev acc)
    | `String value :: rest -> strings (value :: acc) rest
    | _ -> None
  in
  match output with
  | `Assoc fields ->
      (match List.assoc_opt field fields with
       | Some (`List items) ->
           (match strings [] items with
            | Some values -> values, None
            | None -> malformed "expected an array of strings")
       | Some _ -> malformed "expected an array of strings"
       | None -> missing ())
  | _ -> malformed "verification output must be an object"

(* Pull task_title from the submit envelope so the UI detail cell has a
   fallback when contract/evidence/verdict_reason are all empty. Empty
   string means "nothing to show"; the UI treats it identically to missing. *)
let task_title_of_output (output : Yojson.Safe.t) : string =
  match output with
  | `Assoc fields ->
      (match List.assoc_opt "task_title" fields with
       | Some (`String s) -> s
       | _ -> "")
  | _ -> ""

(** One request as the projection shows it. The two list errors say why a
    list could not be read; [evidence_projection_error] joins them. *)
type request =
  { request_id : string
  ; task_id : string
  ; task_title : string
  ; created_at : float
  ; submitted_by : string
  ; completion_contract : string list
  ; required_artifacts : string list
  ; submitted_evidence : string list
  ; required_artifacts_error : string option
  ; submitted_evidence_error : string option
  ; evidence_projection_error : string option
  }

let request_of_verification (req : V.verification_request) : request =
  let contract = completion_contract_of_criteria req.criteria in
  let required_artifacts, required_artifacts_error =
    string_list_of_output "required_artifacts" req.output
  in
  (* [submitted_evidence] is the materialized snapshot the completion authority
     read, not the producer's raw reference strings: the submit boundary
     replaces the field with resolved items carrying unreadable markers. The
     store owns that shape and projects it to identity lines; reading it as a
     string array rejected every request on the live store. *)
  let submitted_evidence, submitted_evidence_error =
    match req.output with
    | `Assoc fields ->
      (match List.assoc_opt "submitted_evidence" fields with
       | None -> [], Some "missing current-schema field \"submitted_evidence\""
       | Some value ->
         (match
            Workspace_verification_store.submitted_evidence_identity_lines value
          with
          | Ok lines -> lines, None
          | Error detail ->
            ( []
            , Some
                (Printf.sprintf
                   "malformed current-schema field %S: %s"
                   "submitted_evidence"
                   detail) )))
    | _ -> [], Some "verification output must be an object"
  in
  let evidence_projection_error =
    [required_artifacts_error; submitted_evidence_error]
    |> List.filter_map Fun.id
    |> function
    | [] -> None
    | errors -> Some (String.concat "; " errors)
  in
  { request_id = req.id
  ; task_id = req.task_id
  ; task_title = task_title_of_output req.output
  ; created_at = req.created_at
  ; submitted_by = req.worker
  ; completion_contract = contract
  ; required_artifacts
  ; submitted_evidence
  ; required_artifacts_error
  ; submitted_evidence_error
  ; evidence_projection_error
  }

let request_to_json (r : request) : Yojson.Safe.t =
  `Assoc [
    ("request_id", `String r.request_id);
    ("task_id", `String r.task_id);
    ("task_title", `String r.task_title);
    ("created_at", `String (Masc_domain.iso8601_of_unix_seconds r.created_at));
    ("submitted_by", `String r.submitted_by);
    ("completion_contract",
     `List (List.map (fun s -> `String s) r.completion_contract));
    ("required_artifacts",
     `List (List.map (fun s -> `String s) r.required_artifacts));
    ("submitted_evidence",
     `List (List.map (fun s -> `String s) r.submitted_evidence));
    ("required_artifacts_error", Json_util.string_opt_to_json r.required_artifacts_error);
    ("submitted_evidence_error", Json_util.string_opt_to_json r.submitted_evidence_error);
    ("evidence_projection_error",
     Json_util.string_opt_to_json r.evidence_projection_error);
  ]

(* ── Snapshot assembly ──────────────────────────────── *)

(* What a listing keeps from a request: the fields it filters, joins and
   orders the whole store by, and the row a page shows. [request_of_verification]
   reads nothing but the request, so a row stays right for as long as its file
   is the version it was built from, and a listing parses only the files that
   changed since the last one.

   Every readable request is checked, not only those on a page, so a request
   that cannot be shown is reported unreadable rather than failing the
   listing: [created_at] is shown through [Unix.gmtime], which refuses a time
   outside the range it can represent. *)
type listed = {
  listed_id : string;
  listed_task_id : string;
  listed_created_at : float;
  row : request;
}

let listed_of_request (req : V.verification_request) =
  Result.map
    (fun () ->
      { listed_id = req.V.id
      ; listed_task_id = req.V.task_id
      ; listed_created_at = req.V.created_at
      ; row = request_of_verification req
      })
    (V.check_shown req)

let listed_requests : listed V.listing = V.listing ~project:listed_of_request ()

(** Load the request scan from the supplied MASC base_path.

    The directory-level error is returned, since the scan then produced no
    knowledge at all and a projection would be inventing one. A file the
    schema cannot read is not that case: it arrives in [unreadable] and is
    reported alongside the requests that did read. *)
let load_scan ~base_path () : (listed V.scan, string) result =
  V.list_projected listed_requests base_path

(** Filter by task_id when the caller requested a specific task. Empty
    string is treated as "no filter" to match the HTTP contract. *)
let filter_by_task_id (requests : listed list)
    (task_id : string option) : listed list =
  match task_id with
  | None -> requests
  | Some "" -> requests
  | Some id ->
      List.filter (fun (r : listed) ->
        String.equal r.listed_task_id id) requests

let sort_desc (requests : listed list) : listed list =
  List.sort (fun (a : listed) b ->
    Float.compare b.listed_created_at a.listed_created_at) requests

let take = List.take

let fd_pressure_fields () = Keeper_fd_pressure.projection_fields ()

(** What the awaiting view reports beside its rows, and what the join could
    not account for.

    An id the backlog is waiting on that names no record in the store is a
    task waiting on something that is not there. Dropping it would leave a
    task stuck with nothing on any screen to say why, so it is counted and
    listed rather than filtered away.

    [Backlog_unreadable] yields an empty queue carrying the reason. The
    alternative -- falling back to the unfiltered history -- would answer a
    request for "what is waiting on me" with every request ever submitted,
    which reads as work rather than as a failure to look. *)
type awaiting_report =
  { backlog_error : string option
  ; backlog_recovery : string option
  ; unresolved : string list
  }

(* What a view read to answer: the rows it shows before the task filter, the
   files it opened and could not read, and its own fields.

   The queue is a join on identity, so it opens the request file each awaiting
   task names and no other. The store keeps every request ever submitted, and
   walking it to find a handful held a read worker for the whole walk on every
   dashboard refresh. A file that is there but cannot be read is a record, so
   it is reported unreadable with its path, not counted as unresolved. *)
type view_read = {
  rows : listed list;
  read : listed V.scan;
  awaiting : awaiting_report option;
}

let nothing_read : listed V.scan = { V.readable = []; unreadable = [] }

let read_view ~base_path (view : queue_view) : (view_read, string) result =
  let join ~recovery (live : awaiting_task list) =
    let found =
      V.list_projected_ids listed_requests base_path
        (List.map (fun (t : awaiting_task) -> t.request_id) live)
    in
    Ok
      { rows = found.V.named.V.readable
      ; read = found.V.named
      ; awaiting =
          Some
            { backlog_error = None
            ; backlog_recovery = recovery
            ; unresolved = found.V.absent
            }
      }
  in
  match view with
  | All_requests ->
    Result.map
      (fun (scan : listed V.scan) ->
         { rows = scan.V.readable; read = scan; awaiting = None })
      (load_scan ~base_path ())
  | Awaiting_operator (Backlog_unreadable detail) ->
    Ok
      { rows = []
      ; read = nothing_read
      ; awaiting =
          Some
            { backlog_error = Some detail
            ; backlog_recovery = None
            ; unresolved = []
            }
      }
  | Awaiting_operator (Backlog_read { live }) -> join ~recovery:None live
  | Awaiting_operator (Backlog_recovered { live; detail }) ->
    join ~recovery:(Some detail) live

(** What the last observed review attempt of a request says. It describes the
    reviewer, not the Task's terminal state. *)
type review_state =
  | Review_unobserved
  | Review_running
  | Review_approved
  | Review_rejected
  | Review_unavailable
  | Review_not_reviewed
  | Review_commit_failed
  | Review_execution_pending
  | Review_execution_repair_required
  | Review_failed
  | Review_cancelled
  | Review_superseded
[@@deriving enumerate]

let review_state_to_string = function
  | Review_unobserved -> "unobserved"
  | Review_running -> "running"
  | Review_approved -> "approved"
  | Review_rejected -> "rejected"
  | Review_unavailable -> "unavailable"
  | Review_not_reviewed -> "not_reviewed"
  | Review_commit_failed -> "commit_failed"
  | Review_execution_pending -> "execution_pending"
  | Review_execution_repair_required -> "execution_repair_required"
  | Review_failed -> "failed"
  | Review_cancelled -> "cancelled"
  | Review_superseded -> "superseded"

type review = { state : review_state; detail : string; actor : string }

type observed = { request : request; review : review }

(* Attempt observations are joined after paging, never stored in the immutable
   request cache. They describe the reviewer, not the Task's terminal state. *)
let review_observation (listed : listed) : observed =
  let module R = Verification_run_registry in
  let state, detail, actor =
    match R.get (R.global ()) ~verification_id:listed.listed_id with
    | None -> Review_unobserved, "", ""
    | Some run when not (String.equal run.task_id listed.listed_task_id) ->
      Review_unobserved, "Review observation belongs to a different Task", ""
    | Some run ->
      let state, detail = match run.status with
        | R.Running -> Review_running, ""
        | R.Completed { outcome; _ } ->
          match outcome with
          | R.Approved { reason } -> Review_approved, reason
          | R.Rejected { reason } -> Review_rejected, reason
          | R.Infrastructure_unavailable { detail; _ } -> Review_unavailable, detail
          | R.Not_reviewed { detail; _ } -> Review_not_reviewed, detail
          | R.Commit_failed { detail } -> Review_commit_failed, detail
          | R.Execution_pending {detail} -> Review_execution_pending, detail
          | R.Execution_repair_required {detail} -> Review_execution_repair_required, detail
          | R.Raised { detail } -> Review_failed, detail
          | R.Review_cancelled { detail } -> Review_cancelled, detail
          | R.Superseded_by { authority } -> Review_superseded, authority in
      state, detail, run.authority_actor in
  { request = listed.row; review = { state; detail; actor } }

let observed_to_json ({ request; review } : observed) =
  let observation = `Assoc ["state", `String (review_state_to_string review.state);
    "detail", `String review.detail; "actor", `String review.actor] in
  match request_to_json request with
  | `Assoc fields -> `Assoc (("review_observation", observation) :: fields)
  | row -> row

(** One page of the projection: the requests newest first, the counts beside
    them, and what the view and the scan could not account for. *)
type page =
  { view : requested_view
  ; limit : int
  ; total : int
  ; offset : int
  ; truncated : bool
  ; requests : observed list
  ; awaiting : awaiting_report option
  ; unreadable : V.unreadable_request list
  }

let read_page ~base_path ?task_id ?limit ?offset ?view () : (page, string) result =
  let limit = clamp_limit limit in
  let offset = clamp_offset offset in
  let view = match view with Some v -> v | None -> All_requests in
  Result.map
    (fun { rows; read; awaiting } ->
  let sorted = sort_desc (filter_by_task_id rows task_id) in
  let total = List.length sorted in
  let shown = sorted |> List.drop offset |> take limit in
  { view = queue_view_requested view
  ; limit
  ; total
  ; offset
  ; (* Whether a further page exists, computed here so a reader does not have
       to derive it from three numbers and get the boundary wrong. *)
    truncated = total > offset + List.length shown
  ; requests = List.map review_observation shown
  ; awaiting
  ; unreadable = read.V.unreadable
  })
    (read_view ~base_path view)

let page_to_json (page : page) : Yojson.Safe.t =
  let awaiting_fields =
    match page.awaiting with
    | None -> []
    | Some { backlog_error; backlog_recovery; unresolved } ->
      (* One key set for every arm of this view. A reader of
         [awaiting_unresolved_total] used to get a number on success and
         nothing at all in the failure that field exists to describe. *)
      [ ("backlog_error", Json_util.string_opt_to_json backlog_error)
      ; ("backlog_recovery", Json_util.string_opt_to_json backlog_recovery)
      ; ("awaiting_unresolved_total", `Int (List.length unresolved))
        (* The count is exact; the list is one page of it. Unbounded, it rode
           every page of every response -- which is the payload this projection
           grew an offset to bound. *)
      ; ( "awaiting_unresolved"
        , `List (List.map (fun id -> `String id) (take page.limit unresolved)) )
      ]
  in
  `Assoc
    ([ ("updated_at", `String (Masc_domain.now_iso ()))
     ; ("view", `String (requested_view_to_string page.view))
     ; ("total", `Int page.total)
     ; ("offset", `Int page.offset)
     ; ("returned", `Int (List.length page.requests))
     ; ("truncated", `Bool page.truncated)
     ; ("requests", `List (List.map observed_to_json page.requests))
     ]
     @ awaiting_fields
     (* Emitted on every projection that reads the store, so an unreadable
        record is visible without correlating a counter against a log line. *)
     @ [ ("unreadable_total", `Int (List.length page.unreadable))
       ; ("unreadable", `List (List.map V.unreadable_to_yojson page.unreadable))
       ]
     @ fd_pressure_fields ())

(* A directory-level read error raises here, as it did before the page was
   typed; [read_page] returns it for callers that can say more. *)
let requests_json ~base_path ?task_id ?limit ?offset ?view () : Yojson.Safe.t =
  match read_page ~base_path ?task_id ?limit ?offset ?view () with
  | Ok page -> page_to_json page
  | Error detail -> failwith detail
