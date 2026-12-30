module StringMap = Set_util.StringMap

(** Eval_calibration — Verdict logging and evaluator calibration loop.

    Persists every anti-rationalization verdict to a date-partitioned JSONL
    store ([.masc/verdicts/YYYY-MM/DD.jsonl]).  Supports human-label
    attachment for ground-truth tracking and divergence analysis to
    generate few-shot calibration examples for prompt improvement.

    @since #3068 — Harness Design evaluator calibration loop *)

(* ================================================================ *)
(* Types                                                             *)
(* ================================================================ *)

type record_type =
  | Verdict_record
  | Label_record
[@@deriving enumerate]

type label_verdict =
  | Approve_label
  | Reject_label
[@@deriving enumerate]

let record_type_to_string = function
  | Verdict_record -> "verdict"
  | Label_record -> "label"

let record_type_of_string s = List.find_opt (fun v -> String.equal (record_type_to_string v) s) all_of_record_type

let label_verdict_to_string = function
  | Approve_label -> "approve"
  | Reject_label -> "reject"

let label_verdict_of_string s = List.find_opt (fun v -> String.equal (label_verdict_to_string v) s) all_of_label_verdict

let verdict_to_string = function
  | Task.Anti_rationalization.Approve "" -> "approve"
  | Task.Anti_rationalization.Approve reason -> "approve:" ^ reason
  | Task.Anti_rationalization.Reject { reason = ""; flaws = _ } -> "reject"
  | Task.Anti_rationalization.Reject { reason; flaws = _ } -> "reject:" ^ reason

(* Machine verdicts preserve stated reasons for both outcomes:
   "approve" / "approve:<reason>" and "reject" / "reject:<reason>". A
   rejection's flaws are not in the text, so one reads back without them. *)
let verdict_of_string raw =
  match String.split_on_char ':' raw with
  | "approve" :: reason_parts ->
      Some (Task.Anti_rationalization.Approve (String.concat ":" reason_parts))
  | "reject" :: reason_parts ->
      Some
        (Task.Anti_rationalization.Reject
           { reason = String.concat ":" reason_parts; flaws = None })
  | _ -> None

let label_verdict_of_verdict = function
  | Task.Anti_rationalization.Approve _ -> Approve_label
  | Task.Anti_rationalization.Reject _ -> Reject_label

type notes_hash = string

type review_source = { verification_id : string; attempt : int }

type verdict_record = {
  record_type : record_type;
  notes_hash : notes_hash;
  review_source : review_source option;
  task_id : string;
  task_title : string;
  agent_name : string;
  verdict : Task.Anti_rationalization.verdict;
  evaluator_runtime : string;
  generator_runtime : string option;
  producer_execution : Runtime_response_identity.t option;
  evaluator_execution : Runtime_response_identity.t option;
  timestamp : float;
}

type label_record = {
  record_type : record_type;
  notes_hash : notes_hash;
  human_verdict : label_verdict;
  labeler : string;
  reason : string;
  shared_note : Harness_note.t option;
  timestamp : float;
}

type divergence = {
  notes_hash : notes_hash;
  evaluator_verdict : Task.Anti_rationalization.verdict;
  human_verdict : label_verdict;
  task_title : string;
  shared_note : Harness_note.t option;
}

type stored_record =
  | Verdict of verdict_record
  | Label of label_record

type window = {
  verdicts : verdict_record list;
  labels : label_record list;
  unreadable_rows : int;
}

type divergence_scan = {
  divergences : divergence list;
  unreadable_rows : int;
}

type examples_unavailable =
  | Read_failed of Dated_jsonl.read_error
  | Incomplete_history of int

type correct_verdict =
  | Verdict_approve
  | Verdict_reject of string

let correct_verdict_to_string = function
  | Verdict_approve -> "APPROVE"
  | Verdict_reject label -> label

type calibration_example = {
  task_title : string;
  notes_excerpt : Harness_note.t option;
  correct_verdict : correct_verdict;
}

(* ================================================================ *)
(* Store                                                             *)
(* ================================================================ *)

(* Appends to one directory share the mutex [Dated_jsonl.open_store] keeps
   per store directory, so opening the store on each call keeps them
   serialized. *)
let store ~base_path =
  Dated_jsonl.open_store
    Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Verdicts)


(* ================================================================ *)
(* Hashing                                                           *)
(* ================================================================ *)

let notes_hash_of_string value =
  if String_util.is_lowercase_sha256_hex value then Ok value
  else Error "notes_hash must be 64 lowercase hex characters"

let notes_hash ~(task_title : string) ~(notes : string) : notes_hash =
  let input = task_title ^ "\n" ^ notes in
  Agent_core_sha256.hex input

(* ================================================================ *)
(* JSON serialization                                                *)
(* ================================================================ *)

let verdict_record_to_json (r : verdict_record) : Yojson.Safe.t =
  let source =
    match r.review_source with
    | None -> []
    | Some { verification_id; attempt } ->
        [ "review_source", `Assoc [ "verification_id", `String verification_id; "attempt", `Int attempt ] ]
  in
  `Assoc (source @ [
    ("record_type", `String (record_type_to_string r.record_type));
    ("notes_hash", `String r.notes_hash);
    ("task_id", `String r.task_id);
    ("task_title", `String r.task_title);
    ("agent_name", `String r.agent_name);
    ("verdict", `String (verdict_to_string r.verdict));
    ("evaluator_runtime", `String r.evaluator_runtime);
    ("generator_runtime", Json_encode.string_opt r.generator_runtime);
    ("producer_execution", (match r.producer_execution with None -> `Null | Some value -> Runtime_response_identity.to_yojson value));
    ("evaluator_execution", (match r.evaluator_execution with None -> `Null | Some value -> Runtime_response_identity.to_yojson value));
    ("timestamp", `Float r.timestamp);
  ])

let label_record_to_json (r : label_record) : Yojson.Safe.t =
  let quoted =
    match r.shared_note with
    | None -> []
    | Some text -> [ "shared_note", `String (text :> string) ]
  in
  `Assoc (quoted @ [
    ("record_type", `String (record_type_to_string r.record_type));
    ("notes_hash", `String r.notes_hash);
    ("human_verdict", `String (label_verdict_to_string r.human_verdict));
    ("labeler", `String r.labeler);
    ("reason", `String r.reason);
    ("timestamp", `Float r.timestamp);
  ])

(* ================================================================ *)
(* Record writing                                                    *)
(* ================================================================ *)

(* The observer is called after every appended verdict or label record, with
   the workspace the store belongs to, under no lock of this module. *)
let written_observer : (base_path:string -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ -> ())

let install_written_observer observer = Atomic.set written_observer observer

let identity_matching predicate identity =
  Option.bind identity (fun identity -> if predicate identity then Some identity else None)

let append_verdict
    ~review_source
    ~(base_path : string)
    ~(task_id : string)
    ~(req : Task.Anti_rationalization.review_request)
    ~(result : Task.Anti_rationalization.review_result)
    () : unit =
  match result.verdict with
  | None -> ()
  | Some verdict ->
    let hash = notes_hash ~task_title:req.task_title ~notes:req.completion_notes in
    let record =
      { record_type = Verdict_record
      ; notes_hash = hash
      ; review_source
      ; task_id
      ; task_title = req.task_title
      ; agent_name = req.agent_name
      ; verdict
      ; evaluator_runtime = result.evaluator_runtime
      ; generator_runtime = result.generator_runtime
      ; producer_execution = None
      ; evaluator_execution = identity_matching
          (fun identity -> String.equal identity.Runtime_response_identity.runtime_id result.evaluator_runtime) result.evaluator_execution
      ; timestamp = Unix.gettimeofday ()
      }
    in
    Dated_jsonl.append (store ~base_path) (verdict_record_to_json record);
    (Atomic.get written_observer) ~base_path

let record_verdict = append_verdict ~review_source:None

let record_review_verdict ~base_path ~original ~result =
  let module Original = Verifier_review_original in
  let req = Original.review_request original in
  let source =
    { verification_id = Original.verification_id original; attempt = Original.attempt original }
  in
  append_verdict ~review_source:(Some source) ~base_path ~task_id:req.task_id ~req ~result ()

let record_human_label_with_commit ~on_committed
    ~(base_path : string)
    ~shared_note
    ~(notes_hash : notes_hash)
    ~(human_verdict : label_verdict)
    ~(labeler : string)
    ~(reason : string) : unit =
  let record = {
    record_type = Label_record;
    notes_hash;
    human_verdict;
    labeler;
    reason;
    shared_note;
    timestamp = Unix.gettimeofday ();
  } in
  let committed = ref false in
  Fun.protect
    ~finally:(fun () ->
      if !committed then (Atomic.get written_observer) ~base_path)
    (fun () ->
      Dated_jsonl.append_notifying_commit ~ts:record.timestamp
        (store ~base_path) (label_record_to_json record)
        ~on_committed:(fun () ->
          committed := true;
          on_committed record))

let record_human_label = record_human_label_with_commit ~on_committed:ignore

(* ================================================================ *)
(* JSON deserialization                                              *)
(* ================================================================ *)

(* [stored_record_of_json] is the inverse of [verdict_record_to_json] and
   [label_record_to_json], and the only way a stored row becomes a record. A
   standalone verdict has no review source. Only an operator who shares
   a note writes the quotation. A source, when present, needs
   both keys. Nullable keys are [null] for [None]. A row missing a required key or carrying
   another shape under it is an [Error] naming the first such key. *)

open Result.Syntax

let field fields name =
  match List.filter (fun (key, _) -> String.equal key name) fields with
  | [ _, value ] -> Ok (Some value)
  | [] -> Ok None
  | _ :: _ :: _ -> Error (Printf.sprintf "%s: written more than once" name)

let required_field fields name =
  let* value = field fields name in
  match value with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s: missing" name)

let string_field fields name =
  let* value = required_field fields name in
  match value with
  | `String text -> Ok text
  | _ -> Error (Printf.sprintf "%s: not a string" name)

let notes_hash_field fields =
  let* text = string_field fields "notes_hash" in
  notes_hash_of_string text

let timestamp_field fields =
  let* value = required_field fields "timestamp" in
  match value with
  | `Float seconds when Float.is_finite seconds -> Ok seconds
  | _ -> Error "timestamp: expected a finite float"

let nullable_string_field fields name =
  let* value = required_field fields name in
  match value with
  | `Null -> Ok None
  | `String text -> Ok (Some text)
  | _ -> Error (Printf.sprintf "%s: neither null nor a string" name)

let nullable_identity_field fields name =
  let* value = required_field fields name in
  match value with
  | `Null -> Ok None
  | json ->
    (match Runtime_response_identity.of_yojson json with
     | Ok identity -> Ok (Some identity)
     | Error detail -> Error (Printf.sprintf "%s: %s" name detail))

let review_source_field fields =
  let* source = field fields "review_source" in
  match source with
  | None -> Ok None
  | Some json ->
      let* fields = Json_decode_fields.object_fields ~context:"review_source"
          ~required:[ "verification_id"; "attempt" ] json in
      let* verification_id = string_field fields "verification_id" in
      let* attempt = required_field fields "attempt" in
      (match attempt with
       | `Int attempt when attempt >= 0 && String.trim verification_id <> "" ->
           Ok (Some { verification_id; attempt })
       | _ -> Error "review_source needs a verification id and a non-negative attempt")

let verdict_record_of_fields fields : (verdict_record, string) result =
  let* notes_hash = notes_hash_field fields in
  let* review_source = review_source_field fields in
  let* task_id = string_field fields "task_id" in
  let* task_title = string_field fields "task_title" in
  let* agent_name = string_field fields "agent_name" in
  let* raw_verdict = string_field fields "verdict" in
  let* verdict =
    match verdict_of_string raw_verdict with
    | Some verdict -> Ok verdict
    | None -> Error (Printf.sprintf "verdict: unknown value %S" raw_verdict)
  in
  let* evaluator_runtime = string_field fields "evaluator_runtime" in
  let* generator_runtime = nullable_string_field fields "generator_runtime" in
  let* producer_execution = nullable_identity_field fields "producer_execution" in
  let* evaluator_execution = nullable_identity_field fields "evaluator_execution" in
  let* timestamp = timestamp_field fields in
  Ok
    { record_type = Verdict_record
    ; notes_hash
    ; review_source
    ; task_id
    ; task_title
    ; agent_name
    ; verdict
    ; evaluator_runtime
    ; generator_runtime
    ; producer_execution
    ; evaluator_execution
    ; timestamp
    }

let label_record_of_fields fields : (label_record, string) result =
  let* notes_hash = notes_hash_field fields in
  let* raw_verdict = string_field fields "human_verdict" in
  let* human_verdict =
    match label_verdict_of_string raw_verdict with
    | Some verdict -> Ok verdict
    | None -> Error (Printf.sprintf "human_verdict: unknown value %S" raw_verdict)
  in
  let* labeler = string_field fields "labeler" in
  let* reason = string_field fields "reason" in
  let* shared_note =
    let* quoted = field fields "shared_note" in
    match quoted with
    | None -> Ok None
    | Some (`String text) -> Result.map Option.some (Harness_note.of_string text)
    | Some _ -> Error "shared_note must be a submission excerpt"
  in
  let* timestamp = timestamp_field fields in
  Ok { record_type = Label_record; notes_hash; human_verdict; labeler; reason; shared_note; timestamp }

let stored_record_of_json (json : Yojson.Safe.t) : (stored_record, string) result =
  match json with
  | `Assoc fields ->
    let* raw_type = string_field fields "record_type" in
    (match record_type_of_string raw_type with
     | Some Verdict_record ->
       Result.map (fun record -> Verdict record) (verdict_record_of_fields fields)
     | Some Label_record ->
       Result.map (fun record -> Label record) (label_record_of_fields fields)
     | None -> Error (Printf.sprintf "record_type: unknown value %S" raw_type))
  | _ -> Error "row is not an object"

(* ================================================================ *)
(* Window reader                                                     *)
(* ================================================================ *)

(* Row bound of the divergence scan. *)
let divergence_scan_rows = 1000

(* Newest first. Keep every physical position until the caller has selected
   its window. The recent list and the statistics then use the same read. *)
type history = (stored_record, string) result list

let read_history ?since ?until ~base_path ~max_rows () =
  let range =
    match since, until with
    | None, None -> None
    | Some first, Some last -> Some (first, last)
    | None, Some last -> Some ("0000-01-01", last)
    | Some first, None -> Some (first, "9999-12-31")
  in
  let* rows =
    Dated_jsonl.map_recent_entries_result ?range (store ~base_path) max_rows
      ~f:(function
        | Dated_jsonl.Parsed json -> stored_record_of_json json
        | Dated_jsonl.Malformed_json { detail; _ } -> Error detail)
  in
  Ok (List.rev rows)

let window ?max_rows (history : history) : window =
  let rows =
    match max_rows with None -> history | Some count -> List.take count history
  in
  let verdicts, labels, unreadable_rows =
    List.fold_left
      (fun (verdicts, labels, unreadable_rows) row ->
         match row with
         | Ok (Verdict record) -> record :: verdicts, labels, unreadable_rows
         | Ok (Label record) -> verdicts, record :: labels, unreadable_rows
         | Error (_ : string) -> verdicts, labels, unreadable_rows + 1)
      ([], [], 0)
      rows
  in
  { verdicts; labels; unreadable_rows }

(* Later rows replace earlier ones under the same hash: the window is
   chronological, so each hash keeps its newest record. *)
let newest_by_hash (type a) (hash_of : a -> string) (records : a list) : a StringMap.t =
  List.fold_left
    (fun newest record -> StringMap.add (hash_of record) record newest)
    StringMap.empty
    records

(* ================================================================ *)
(* Divergence analysis                                               *)
(* ================================================================ *)

let read_evaluator_window ?since ?until ~base_path () =
  let* history = read_history ?since ?until ~base_path ~max_rows:divergence_scan_rows () in
  Ok (window history)

let latest_judgments (window : window) =
  let verdicts =
    newest_by_hash (fun (record : verdict_record) -> record.notes_hash) window.verdicts
  in
  let labels =
    newest_by_hash (fun (record : label_record) -> record.notes_hash) window.labels
  in
  StringMap.fold
    (fun hash verdict acc -> (verdict, StringMap.find_opt hash labels) :: acc)
    verdicts []

let find_divergences ?since ?until ~base_path () =
  let* window = read_evaluator_window ?since ?until ~base_path () in
  let divergences =
    List.filter_map
      (fun ((verdict : verdict_record), label) ->
         match label with
         | Some (label : label_record)
           when label_verdict_of_verdict verdict.verdict <> label.human_verdict ->
           Some {
             notes_hash = verdict.notes_hash;
             evaluator_verdict = verdict.verdict;
             human_verdict = label.human_verdict;
             task_title = verdict.task_title;
             shared_note = label.shared_note;
           }
         | None | Some _ -> None)
      (latest_judgments window)
  in
  Ok { divergences; unreadable_rows = window.unreadable_rows }

(* ================================================================ *)
(* Few-shot example selection                                        *)
(* ================================================================ *)

let examples_of_divergences divs ~max_examples =
  (* Prioritize false positives: evaluator approved but human rejected *)
  let false_positives, others = List.partition (fun d ->
    match d.evaluator_verdict, d.human_verdict with
    | Task.Anti_rationalization.Approve _, Reject_label -> true
    | Task.Anti_rationalization.Approve _, Approve_label -> false
    | Task.Anti_rationalization.Reject _, Reject_label -> false
    | Task.Anti_rationalization.Reject _, Approve_label -> false
  ) divs in
  let sorted = false_positives @ others in
  let limited =
    if List.length sorted <= max_examples then sorted
    else List.filteri (fun i _ -> i < max_examples) sorted
  in
  List.map
    (fun d ->
       let correct =
         match d.human_verdict with
         | Approve_label -> Verdict_approve
         | Reject_label ->
           (* The label a divergence example carries is prompt prose; it lives in
              eval.calibration.few_shot.md beside the template that renders it. *)
           Verdict_reject
             (match
                Prompt_registry.render_prompt_template
                  Prompt_names.eval_calibration_few_shot_rejected_label
                  []
              with
              | Ok text -> String.trim text
              | Error detail ->
                invalid_arg
                  (Printf.sprintf
                     "missing or invalid calibration prompt %s: %s"
                     Prompt_names.eval_calibration_few_shot_rejected_label
                     detail))
       in
       { task_title = d.task_title
       ; notes_excerpt = d.shared_note
       ; correct_verdict = correct
       })
    limited
;;

let select_examples ~base_path ~max_examples =
  match find_divergences ~base_path () with
  | Error error -> Error (Read_failed error)
  | Ok { unreadable_rows = 0; divergences } ->
    Ok (examples_of_divergences divergences ~max_examples)
  | Ok { unreadable_rows; _ } ->
    (* An unreadable row may supersede the label we would otherwise teach. *)
    Error (Incomplete_history unreadable_rows)
;;

let format_few_shot_block (examples : calibration_example list) : string =
  if examples = [] then ""
  else
    let render key vars =
      match Prompt_registry.render_prompt_template key vars with
      | Ok prompt -> String.trim prompt
      | Error detail ->
          invalid_arg (Printf.sprintf "missing or invalid calibration prompt %s: %s" key detail)
    in
    let examples =
      examples
      |> List.mapi (fun i ex ->
             (* A title is sent even without a quotation. A stored quotation
                was checked for length, but its text can still name a secret. *)
             let title = Harness_note.mask_for_review ex.task_title in
             let note =
               Option.map Harness_note.mask_for_review
                 (ex.notes_excerpt : Harness_note.t option :> string option)
             in
             render Prompt_names.eval_calibration_few_shot_example
               [ "index", string_of_int (i + 1)
               ; "task_title", Yojson.Safe.to_string (`String title)
               ; "notes_excerpt", Yojson.Safe.to_string (Json_encode.string_opt note)
               ; "correct_verdict", correct_verdict_to_string ex.correct_verdict ])
      |> String.concat "\n\n"
    in
    render Prompt_names.eval_calibration_few_shot [ "examples", examples ]
