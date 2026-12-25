module Deliverable = Keeper_check_deliverable
module Record = Keeper_check_run_record
module Slug = Patchbay_first_class
module Store = Workspace_verification_store

type refusal =
  | No_check_record
  | Unknown_run of string
  | Run_not_ended of string
  | Record_unread of string

let refusal_to_string = function
  | No_check_record -> Keeper_check_run_service.not_installed
  | Unknown_run run_id ->
    Printf.sprintf "check_evidence_unknown_run: the record has no check run %S" run_id
  | Run_not_ended run_id ->
    Printf.sprintf
      "check_evidence_run_not_ended: the record has no end for check run %S, so there is no outcome \
       to submit yet; the end wakes the Keeper that started the run"
      run_id
  | Record_unread run_id ->
    Printf.sprintf
      "check_evidence_record_unread: the record of check runs has rows that do not read, and what \
       it says of check run %S may be among them. Start the check again and submit that run"
      run_id
;;

type ended_run =
  { run : Record.run
  ; completion : Record.completion
  }

(* The same two questions the sweep and the comparison of failures ask before
   they rest on the record. *)
let every_row_read record =
  Record.replay_reached_end record && Record.unreadable_rows record = 0
;;

(* The replay reads a run with no end as interrupted, its folder awaiting the
   sweep. *)
let read_without_an_end (completion : Record.completion) =
  match completion.outcome, completion.cleanup with
  | Record.Interrupted, Record.Awaiting_sweep -> true
  | ( ( Record.Judged _
      | Not_judged _
      | Timed_out
      | Box_failed _
      | Command_unreached _
      | Cancelled _
      | Interrupted
      | Run_raised _ )
    , (Record.Removed | Nothing_made | Left _ | Awaiting_sweep) ) -> false
;;

let ended_runs record ~run_ids =
  match record, run_ids with
  | (Some _ | None), [] -> Ok []
  | None, _ :: _ -> Error No_check_record
  | Some record, _ :: _ ->
    let rec read ended = function
      | [] -> Ok (List.rev ended)
      | run_id :: rest ->
        (match Record.find record ~run_id with
         | None ->
           Error (if every_row_read record then Unknown_run run_id else Record_unread run_id)
         | Some run ->
           (match run.Record.status with
            | Record.Running -> Error (Run_not_ended run_id)
            | Record.Ended completion ->
              if read_without_an_end completion && not (every_row_read record)
              then
                (* Its end may be a row that did not read, and a copy would
                   keep the wrong one. *)
                Error (Record_unread run_id)
              else read ({ run; completion } :: ended) rest))
    in
    read [] run_ids
;;

(* Why files of the submission have no content address to compare. *)
type no_address =
  | Never_packed  (** No check packs such a set, so no run saw it. *)
  | No_bytes of
      { reference : string
      ; reason : string
      }

let rec each f = function
  | [] -> Ok []
  | item :: rest ->
    Result.bind (f item) (fun value ->
      Result.map (fun values -> value :: values) (each f rest))
;;

(* The same archive a check makes of the same files, from the copies this
   submission keeps. The sizes are added up first, so files that no check could
   have packed are not read back. *)
let content_address files =
  let open Result.Syntax in
  let no_bytes (file : Store.captured_file) reason =
    Error (No_bytes { reference = file.reference; reason })
  in
  let* copies =
    each
      (fun (file : Store.captured_file) ->
         match file.copy with
         | Ok copy -> Ok (file, copy)
         | Error reason -> no_bytes file reason)
      files
  in
  let total =
    List.fold_left (fun sum (_, (copy : Store.captured_copy)) -> sum + copy.bytes) 0 copies
  in
  if total > Deliverable.max_bytes
  then Error Never_packed
  else
    let* contents =
      each
        (fun ((file : Store.captured_file), (copy : Store.captured_copy)) ->
           match copy.read () with
           | Ok content -> Ok (file.path, content)
           | Error reason -> no_bytes file reason)
        copies
    in
    match Deliverable.pack contents with
    | Ok archive -> Ok (Agent_core_sha256.digest_string archive)
    | Error
        ( Deliverable.No_files
        | Deliverable.Duplicate_path _
        | Deliverable.Path_too_long _
        | Deliverable.Too_large _ ) -> Error Never_packed
;;

(* What the submission keeps of the files one run saw. *)
type kept =
  | Left_out  (** One of them is not submitted. *)
  | Kept of
      { address : (Agent_core_sha256.t, no_address) result
      ; unchecked : string list  (** The other submitted files. *)
      }

(* [artifacts] is in order, as the record keeps it. When one of them is left
   out no file is read back, and an unchecked file never is. *)
let what_is_kept files artifacts =
  let seen, others =
    List.partition (fun (file : Store.captured_file) -> List.mem file.path artifacts) files
  in
  let paths =
    List.sort String.compare (List.map (fun (file : Store.captured_file) -> file.path) seen)
  in
  if List.equal String.equal paths artifacts
  then
    Kept
      { address = content_address seen
      ; unchecked = List.map (fun (file : Store.captured_file) -> file.reference) others
      }
  else Left_out
;;

let compared kept (run : Record.run) =
  match kept with
  | Kept { address = Ok address; unchecked }
    when Agent_core_sha256.equal address run.registration.deliverable_sha256 ->
    (match unchecked with
     | [] -> Store.Same_as_checked
     | first :: rest -> Store.Partly_checked { unchecked = Store.Unchecked (first, rest) })
  | Kept { address = Ok _ | Error Never_packed; unchecked = _ } | Left_out ->
    Store.Differs_from_checked
  | Kept { address = Error (No_bytes { reference; reason }); unchecked = _ } ->
    Store.Not_compared { reference; reason }
;;

(* The run as the verdict authority reads it. The fields that say where its
   folder was on the box, what became of it and whom the end woke are the
   server's own business. *)
let recorded { run; completion } =
  let registration = run.registration in
  let slug value = `String (Slug.slug_to_string value) in
  [ "run_id", `String run.run_id
  ; "check", slug registration.check
  ; "definition_sha256", `String (Agent_core_sha256.to_hex registration.definition_sha256)
  ; "group", slug registration.group
  ; "keeper", `String registration.keeper
  ; "task", `String registration.task
  ; "artifacts", `List (List.map (fun path -> `String path) registration.artifacts)
  ; "deliverable_sha256", `String (Agent_core_sha256.to_hex registration.deliverable_sha256)
  ; "timeout_sec", `Int registration.timeout_sec
  ; "started_at", `Float run.started_at
  ; "ended_at", `Float completion.ended_at
  ; "outcome", Record.outcome_to_yojson completion.outcome
  ]
;;

let evidence ~base_path ~files runs =
  let files = Store.captured_files ~base_path files in
  (* Several checks may have seen the same files. Their copies are read back and
     packed once. *)
  List.fold_left_map
    (fun known ended ->
       let artifacts = ended.run.registration.artifacts in
       let known, kept =
         match List.assoc_opt artifacts known with
         | Some kept -> known, kept
         | None ->
           let kept = what_is_kept files artifacts in
           (artifacts, kept) :: known, kept
       in
       ( known
       , Store.Evidence_check
           { reference = Store.check_reference_of_run_id ended.run.run_id
           ; run = recorded ended
           ; files = compared kept ended.run
           } ))
    [] runs
  |> snd
;;
