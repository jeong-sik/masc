(** Dashboard projection for verification requests.

    Writes the JSON of [GET /api/v1/verification/requests] from the typed page
    {!Verification_requests_page.read_page}. No mutation, no network. *)

module P = Verification_requests_page

let take = List.take

let fd_pressure_fields () = Keeper_fd_pressure.projection_fields ()


let request_to_json (r : P.request) : Yojson.Safe.t =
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

let observed_to_json ({ request; review } : P.observed) =
  let observation = `Assoc ["state", `String (P.review_state_to_string review.state);
    "detail", `String review.detail; "actor", `String review.actor] in
  match request_to_json request with
  | `Assoc fields -> `Assoc (("review_observation", observation) :: fields)
  | row -> row

let page_to_json (page : P.page) : Yojson.Safe.t =
  let awaiting_fields =
    match page.awaiting with
    | None -> []
    | Some { P.backlog_error; backlog_recovery; unresolved } ->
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
     ; ("view", `String (P.requested_view_to_string page.view))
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
       ; ("unreadable", `List (List.map Verification.unreadable_to_yojson page.unreadable))
       ]
     @ fd_pressure_fields ())

(* A directory-level read error raises here, as it did before the page was
   typed; [read_page] returns it for callers that can say more. *)
let requests_json ~base_path ?task_id ?limit ?offset ?view () : Yojson.Safe.t =
  match P.read_page ~base_path ?task_id ?limit ?offset ?view () with
  | Ok page -> page_to_json page
  | Error detail -> failwith detail
