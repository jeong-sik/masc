open Keeper_tool_memory_validation
module Answer = Keeper_memory_writer_answer
module Os_current = Keeper_memory_os_current
module Os_types = Keeper_memory_os_types
module Source_current = Keeper_memory_source_current

(* The keys of a receipt. Those of a [write] receipt that say what the write
   did are in [answer], and [answer_of_output] keeps exactly these: a receipt
   and the repeat guard cannot drift apart without the compiler seeing it. *)
module Receipt_key = struct
  let ok = "ok"
  let error_kind = "error_kind"
  let effect_disposition = "effect_disposition"
  let detail = "detail"
  let outcome = "outcome"
  let store = "store"
  let memory_id = "memory_id"
  let identity_disposition = "identity_disposition"
  let basis = "basis"
  let superseded_memory_id = "superseded_memory_id"
  let supersedes = "supersedes"
  let unwritable = "unwritable"
  let source_path = "source_path"
  let source_sha256 = "source_sha256"
  let missing_premise_ids = "missing_premise_ids"
  let removed_memory_ids = "removed_memory_ids"
  let support_invalidations = "support_invalidations"

  (* These say when a write landed and how much of it there was, or tell the
     model about it. They are not what the write did. *)
  let revision = "revision"
  let recorded_at = "recorded_at"
  let rows_written = "rows_written"
  let working_state_retained = "working_state_retained"
  let what_committed = "what_committed"
  let rechecked_replacement = "rechecked_replacement"

  (* [revision] and [recorded_at] move on every write, including a
     re-observation that changed nothing, so the repeat guard reads the answer
     without them (2026-10-05: twelve claims rewritten 1,861 times, each
     receipt different only there). A key this list does not name stays out
     of the answer: a new stamp then cannot hide a loop, and a new field that
     does carry a change costs at most one resume. *)
  let answer =
    [ ok
    ; error_kind
    ; effect_disposition
    ; detail
    ; outcome
    ; store
    ; memory_id
    ; identity_disposition
    ; basis
    ; superseded_memory_id
    ; supersedes
    ; unwritable
    ; source_path
    ; source_sha256
    ; missing_premise_ids
    ; removed_memory_ids
    ; support_invalidations
    ]
  ;;
end

let answer_of_output output_text =
  let names_answer (key, _) = List.exists (String.equal key) Receipt_key.answer in
  match Yojson.Safe.from_string output_text with
  | `Assoc fields when List.mem_assoc Receipt_key.ok fields ->
    Some (`Assoc (List.filter names_answer fields))
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  | exception Yojson.Json_error _ -> None
;;

let memory_ids ids = `List (List.map (fun id -> `String id) ids)

(* What a commit took out of Memory: every fact that left, and the derived
   facts among them that left because a premise did. Only the direct
   target determines whether to report the ordinary working summary. *)
let removal_receipt (commit : Librarian_log.commit) =
  let effects = commit.effects in
  let summary =
    match commit.cause with
    | Direct { write = (Retract { id; _ } | Supersede { old = id; _ }); _ } ->
      if Os_types.is_ordinary_memory_id id then
        let work = Librarian_log.stated_working_state commit.working_state in
        [ Receipt_key.working_state_retained, `Bool (Option.is_some work) ]
      else []
    | Direct { write = Remember _; _ }
    | Read _ | Adopt _ | Make_room _ | Skip _ | Molt_and_synthesize _ | Checkpoint _ -> []
  in
  let lost_support
        ((fact : Os_types.fact), (removal : Librarian_effects.removal))
    =
    match removal with
    | Support_lost { missing } ->
      Some
        (`Assoc
            [ Receipt_key.memory_id, `String (Os_types.memory_id fact)
            ; Receipt_key.missing_premise_ids, memory_ids missing
            ])
    | Dropped _ | Merged_into _ | Revised_into _ | Superseded_by _ | Retracted _ | Molted _ -> None
  in
  [ ( Receipt_key.removed_memory_ids
    , memory_ids
        (List.map
           (fun (fact, (_ : Librarian_effects.removal)) -> Os_types.memory_id fact)
           effects.removed) )
  ; ( Receipt_key.support_invalidations
    , `List (List.filter_map lost_support effects.removed) )
  ]
  @ summary
;;

(* --- Receipts --- *)

(* A receipt names its error kind either way: a write that landed has none. *)
let receipt ~ok ~error_kind fields =
  Yojson.Safe.to_string
    (`Assoc
        ((Receipt_key.ok, `Bool ok) :: (Receipt_key.error_kind, `String error_kind) :: fields))
;;

let succeeded fields = Keeper_tool_execution.success (receipt ~ok:true ~error_kind:"" fields)

let failed ~error_kind ~class_ ~failure_effect:(effect_disposition, what_committed) fields =
  Keeper_tool_execution.failure
    ~class_
    ~effect_disposition
    (receipt
       ~ok:false
       ~error_kind
       (( Receipt_key.effect_disposition
        , `String (Tool_result.failure_effect_disposition_to_string effect_disposition) )
        :: (Receipt_key.what_committed, `String what_committed)
        :: fields))
;;

(* Which field to change follows from the kind, so no failure site states it. *)
let write_failed kind fields =
  failed
    ~error_kind:(memory_write_error_kind_to_string kind)
    ~class_:(class_of_memory_write_error_kind kind)
    ~failure_effect:(memory_write_failure_effect kind)
    (fields @ memory_write_rejection_fields kind)
;;

let retract_failed kind fields =
  failed
    ~error_kind:(memory_retract_error_kind_to_string kind)
    ~class_:(class_of_memory_retract_error_kind kind)
    ~failure_effect:(memory_retract_failure_effect kind)
    fields
;;

(* Why Memory took no write. [about] says which write it was: a recovery needs
   it to look for the line. *)
let unwritable_fields ~about (reason : Answer.unwritable) =
  (Receipt_key.unwritable, `String (Answer.unwritable_to_string reason))
  ::
  (match reason with
   | Recovery_required evidence -> about @ Answer.recovery_fields evidence
   | Store_stopped _
   | Keeper_not_registered
   | No_writer_in_process
   | Refused_past_validation _
   | Not_a_snapshot _
   | Answer_of_another_write -> [])
;;

(* --- A claim bound to a file --- *)

let write_source_bound
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~keepers_dir
      ~body
      { path = source_path; expected_sha256 }
  =
  let ordinary_facts ~keepers_dir =
    Os_current.read_for_keepers_dir ~keepers_dir ~keeper_id:meta.name
    |> Result.map (function
      | None -> []
      | Some (snapshot : Os_current.t) -> snapshot.facts)
  in
  match
    Source_current.upsert_file_fact_with_outcome
      ?expected_sha256
      ~ordinary_facts
      ~config
      ~meta
      ~keepers_dir
      ~now:(Time_compat.now ())
      ~claim:body
      ~source_path
      ()
  with
  | Ok snapshot ->
    let written (fact : Source_current.fact) =
      if String.equal fact.source.path source_path then Some fact.source.sha256 else None
    in
    (match List.find_map written snapshot.facts with
     | Some source_sha256 ->
       succeeded
         [ Receipt_key.rows_written, `Int 1
         ; Receipt_key.revision, `Int snapshot.revision
           (* The stamp the snapshot was saved with, as an ordinary write
              answers with its commit's. *)
         ; Receipt_key.recorded_at, Keeper_memory_time.json snapshot.updated_at
         ; Receipt_key.outcome, `String "persisted_source_bound_current"
         ; Receipt_key.store, `String Source_current.store_wire_name
         ; Receipt_key.source_path, `String source_path
         ; Receipt_key.source_sha256, `String source_sha256
         ]
     | None ->
       let detail =
         Printf.sprintf
           "source-bound memory commit omitted its written path: %s"
           source_path
       in
       Log.Keeper.warn
         "explicit source-bound memory write invariant failed keeper=%s: %s"
         meta.name
         detail;
       write_failed
         Commit_receipt_inconsistent
         [ Receipt_key.revision, `Int snapshot.revision; Receipt_key.detail, `String detail ])
  | Error (Source_current.Source_read_failed failure, _) ->
    write_failed
      (Source_read_failed failure)
      [ Receipt_key.detail, `String (Source_current.source_read_failure_to_string failure) ]
  | Error (Source_current.Source_changed_since_read, _) ->
    write_failed Source_changed_since_read [ Receipt_key.source_path, `String source_path ]
  | Error (Source_current.Store_write_failed detail, evidence) ->
    Log.Keeper.warn
      "explicit source-bound memory write failed keeper=%s: %s"
      meta.name
      detail;
    let revision =
      match evidence with
      | Pre | Unknown -> []
      | Post revision -> [ Receipt_key.revision, `Int revision ]
    in
    write_failed
      (Source_persistence_failed evidence)
      ((Receipt_key.detail, `String detail) :: revision)
;;

(* --- A claim or a retraction through the Keeper's writer --- *)

(* An explicit write is a claim a later turn reads back. It goes to the
   Keeper's Memory writer, which commits it in one line and answers with
   that line (RFC librarian-call-only-proposes §8.5). No local importance,
   recency, or echo heuristic participates.

   With [supersedes] the named fact leaves in the commit the claim arrives
   in. Whose fact it was does not matter: one the Librarian put there is
   superseded like one the Keeper wrote. A [supersedes] that names no
   current fact is refused unless the claim is already current. *)
let through_writer
      ~read
      ~(binding : Keeper_memory_writers.binding)
      ~(meta : Keeper_meta_contract.keeper_meta)
      (write : Librarian_direct.write)
  =
  match binding.table with
  | None -> Error Answer.No_writer_in_process
  | Some writers ->
    Librarian_writers.write
      writers
      meta.name
      ~by:Librarian_effects.Keeper
      ~trace:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      write
    |> read
;;

(* The id's past: re-inserting a claim retracted a minute ago reads like a
   first insert, and the history says it is not (task-1644). *)
let id_history ~keepers_dir ~(meta : Keeper_meta_contract.keeper_meta) ~memory_id =
  Keeper_memory_id_history.receipt_field
    (Keeper_memory_id_history.read ~keepers_dir ~keeper_id:meta.name ~memory_id)
;;

type identity_disposition =
  | Inserted of Os_types.fact
  | Reobserved

(* What the commit did with the claim it states: added it, or moved the
   [last_seen] of the fact that already said it. [None]: the commit names
   the claim in neither list. *)
let identity_disposition ~memory_id (effects : Librarian_effects.t) =
  let is_the_claim fact = String.equal (Os_types.memory_id fact) memory_id in
  match List.find_opt is_the_claim effects.added with
  | Some fact -> Some (Inserted fact)
  | None -> if List.exists (String.equal memory_id) effects.touched then Some Reobserved else None
;;

(* The basis is the receipt's only for a fact the commit added. A fact seen
   again keeps the basis it had, which the commit does not carry. *)
let identity_receipt = function
  | Inserted fact ->
    [ Receipt_key.identity_disposition, `String "inserted"
    ; ( Receipt_key.what_committed
      , `String
          "One current fact was inserted. Its memory_id identifies the exact claim bytes; \
           writing those bytes again reuses this identity, without creating another copy." )
    ; Receipt_key.basis, memory_write_basis_receipt fact.basis
    ]
  | Reobserved ->
    [ Receipt_key.identity_disposition, `String "reobserved"
    ; ( Receipt_key.what_committed
      , `String
          "The existing current fact was seen again: only its last_seen moved. No duplicate \
           copy was created. Retracting this memory_id would remove the current fact." )
    ]
;;

let write_committed
      ~keepers_dir
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~memory_id
      ~supersedes
      (commit : Librarian_log.commit)
  =
  match identity_disposition ~memory_id commit.effects with
  | None ->
    let detail = "the commit names the written claim in neither added nor touched" in
    Log.Keeper.warn
      "explicit current Memory write invariant failed keeper=%s revision=%d: %s"
      meta.name
      commit.revision
      detail;
    write_failed
      Commit_receipt_inconsistent
      [ Receipt_key.revision, `Int commit.revision; Receipt_key.detail, `String detail ]
  | Some disposition ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string MemoryOsExplicitFactWrite)
      ~labels:[ "keeper", meta.name ]
      ();
    let superseded =
      match supersedes with
      | None -> []
      | Some old ->
        (Receipt_key.superseded_memory_id, `String old) :: removal_receipt commit
    in
    succeeded
      (identity_receipt disposition
       @ [ Receipt_key.rows_written, `Int 1
         ; Receipt_key.revision, `Int commit.revision
           (* The commit line's stamp rather than a second read of the clock:
              the receipt and the stored fact cannot disagree, and the
              authoring model gets an authoritative UTC time at the exact
              moment it writes prose claims — hand-typed timestamps in claims
              have drifted by whole hours (2026-09-01: a 02:42Z event
              recorded as "03:42Z"). *)
         ; Receipt_key.recorded_at, Keeper_memory_time.json commit.at
         ; Receipt_key.outcome, `String "persisted_current_snapshot"
         ; Receipt_key.store, `String Keeper_memory_os_fact_version.store_wire_name
         ; Receipt_key.memory_id, `String memory_id
         ; id_history ~keepers_dir ~meta ~memory_id
         ]
       @ superseded)
;;

let write_ordinary
      ~(binding : Keeper_memory_writers.binding)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~body
      ~basis
      ~supersedes
  =
  let memory_id = Os_types.memory_id_of_claim body in
  let category = Os_types.Fact in
  let named_supersedes =
    match supersedes with
    | None -> []
    | Some old -> [ Receipt_key.supersedes, `String old ]
  in
  let unwritable reason =
    let about = (Receipt_key.memory_id, `String memory_id) :: named_supersedes in
    write_failed (Memory_unwritable reason) (unwritable_fields ~about reason)
  in
  (* The claim is current and this call changed nothing. *)
  let unchanged ~outcome ~what_committed =
    succeeded
      ([ Receipt_key.rows_written, `Int 0
       ; Receipt_key.outcome, `String outcome
       ; Receipt_key.store, `String Keeper_memory_os_fact_version.store_wire_name
       ; Receipt_key.memory_id, `String memory_id
       ; Receipt_key.what_committed, `String what_committed
       ]
       @ named_supersedes)
  in
  let refused : Librarian_direct.refusal -> Keeper_tool_execution.t = function
    | Unknown_fact ->
      let rechecked =
        Option.bind supersedes (fun memory_id ->
          Keeper_memory_observation.latest_replacement ~binding ~keeper_id:meta.name ~memory_id)
      in
      let comparison =
        match rechecked with
        | None -> []
        | Some { into; revision } ->
          [ Receipt_key.rechecked_replacement,
            `Assoc
              [ "into", `String into
              ; Receipt_key.revision, `Int revision
              ; "guidance", `String
                  "After refusal, the latest commit linked the old claim to this new ID. \
                   Compare its current wording and evidence before deciding whether to correct it. \
                   Never retry by substituting the ID alone."
              ] ]
      in
      write_failed Supersedes_not_current (named_supersedes @ comparison)
    | Supersedes_itself -> write_failed Supersedes_self named_supersedes
    | Blank_claim -> write_failed Content_empty []
    | (Blank_trace | Malformed_derivation) as refusal ->
      unwritable (Refused_past_validation refusal)
    | Premises_missing missing ->
      (* A premise that is missing because this write removes it is the
         fact [supersedes] names. *)
      let kind =
        match supersedes with
        | Some old when List.exists (String.equal old) missing ->
          Supersedes_premise_of_successor
        | Some _ | None -> Unsupported_derivation
      in
      write_failed
        kind
        ((Receipt_key.missing_premise_ids, memory_ids missing) :: named_supersedes)
  in
  let write : Librarian_direct.write =
    match supersedes with
    | None -> Remember { claim = body; category; basis }
    | Some old -> Supersede { old; claim = body; category; basis }
  in
  match through_writer ~read:Answer.stated ~binding ~meta write with
  | Ok (Committed commit) ->
    write_committed ~keepers_dir:binding.keepers_dir ~meta ~memory_id ~supersedes commit
  | Ok Already_held ->
    unchanged
      ~outcome:"already_held"
      ~what_committed:
        "Nothing was written. This claim is already a current fact with another \
         category or basis, and that fact is as it was. To state it this way, \
         retract its memory_id and write the claim again."
  | Ok Already_done ->
    unchanged
      ~outcome:"already_superseded"
      ~what_committed:
        "Nothing was written. The claim is current and the fact supersedes names \
         is not."
  | Ok (Refused refusal) -> refused refusal
  | Error reason -> unwritable reason
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    (* The writer did not answer, so whether its line was appended is
       not known. Presenting the claim as saved would lose it
       silently. *)
    let detail = Printexc.to_string exn in
    Log.Keeper.warn "explicit current Memory write failed keeper=%s: %s" meta.name detail;
    write_failed Ordinary_persistence_failed [ Receipt_key.detail, `String detail ]
;;

let write ~(config : Workspace.config) ~meta ~args =
  match validate_memory_write_args args with
  | Error kind -> write_failed kind []
  | Ok written ->
    let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
    (match written with
     | Source_bound { body; source } ->
       write_source_bound ~config ~meta ~keepers_dir:binding.keepers_dir ~body source
     | Ordinary { body; basis; supersedes } ->
       write_ordinary ~binding ~meta ~body ~basis ~supersedes)
;;

let retract
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~args
  =
  match validate_memory_retract_args args with
  | Error kind -> retract_failed kind []
  | Ok { memory_id; reason } ->
    let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
    let about = [ Receipt_key.memory_id, `String memory_id ] in
    (match
       through_writer
         ~read:Answer.retracted
         ~binding
         ~meta
         (Retract { id = memory_id; reason })
     with
     | Ok (Retracted commit) ->
       (* The fact is gone from the snapshot. The commit line keeps it with
          the reason, so it stays in the history if the same claim is later
          stored again. *)
       Log.Keeper.info
         "explicit current Memory retracted keeper=%s revision=%d memory_id=%s removed=%d"
         meta.name
         commit.revision
         memory_id
         (List.length commit.effects.removed);
       succeeded
         ([ Receipt_key.revision, `Int commit.revision
          ; Receipt_key.recorded_at, Keeper_memory_time.json commit.at
          ; Receipt_key.outcome, `String "retracted_current_fact"
          ; Receipt_key.store, `String Keeper_memory_os_fact_version.store_wire_name
          ; Receipt_key.memory_id, `String memory_id
          ; "reason", `String reason
          ; id_history ~keepers_dir:binding.keepers_dir ~meta ~memory_id
          ]
          @ removal_receipt commit)
     | Ok Not_current -> retract_failed Fact_not_found about
     | Error why -> retract_failed (Retract_unwritable why) (unwritable_fields ~about why)
     | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
     | exception exn ->
       let detail = Printexc.to_string exn in
       Log.Keeper.warn
         "explicit current Memory retraction failed keeper=%s memory_id=%s: %s"
         meta.name
         memory_id
         detail;
       retract_failed Retract_persistence_failed [ Receipt_key.detail, `String detail ])
;;
