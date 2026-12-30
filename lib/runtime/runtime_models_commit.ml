open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_instance
open Result.Syntax

type models_edit =
  { receipt : Runtime_config_projection.config_commit_receipt
  ; undo : Runtime_models_edit.change list option
  ; comments_lost : bool
  ; unapplied : string list
  ; before : Runtime_schema.config
  ; after : Runtime_schema.config
  }

type models_edit_error =
  | Models_refused of Runtime_models_edit.refusal list
  | Models_source_conflict of Runtime_config_projection.config_observation
  | Models_edit_failed of string

(* Jobs may call several models of one account, and one number of the account
   answers for all of them. *)
let refused_once_an_account ~account ~refusal lacking =
  match
    List.sort_uniq (fun left right -> String.compare (account left) (account right)) lacking
  with
  | [] -> Ok ()
  | _ :: _ as lacking -> Error (Models_refused (List.map refusal lacking))
;;

(* What the catalog and the runtimes say of the new settings, where a screen can
   point at it: a step with its fault, an order with nobody left, or an account
   that does not say what a job needs of it. The commit judges the rest. *)
let admit_change ~on_disk ~order_names (config : Runtime_schema.config) =
  let runtimes, dropped = partition_bindings config config.bindings in
  let* (passed : Runtime_order_admission.passed) =
    Runtime_order_admission.check_change
      ~on_disk:(fun () -> Runtime_order_admission.under_names order_names (Runtime_config_check.judged_orders on_disk))
      ~dropped
      config
      runtimes
    |> Result.map_error (fun (stop : Runtime_order_admission.stop) ->
      Models_refused
        (match stop with
         | More_faults refusals ->
           List.map (fun refusal -> Runtime_models_edit.Step_at_fault refusal) refusals
         | Orders_emptied orders ->
           List.concat_map
             (fun (order, refusals) ->
                Runtime_models_edit.Nobody_answers { place = Order order; step = None }
                :: List.map (fun refusal -> Runtime_models_edit.Step_at_fault refusal) refusals)
             orders))
  in
  let runtimes = Runtime_config_load.still_called passed runtimes in
  (* The loader refuses a client without a number whoever asks for the file, so
     one the file on disk has already is named here like a new one. Of an account
     nothing can call it asks no number. *)
  let* () =
    refused_once_an_account
      ~account:(fun (lack : exact_lane_cli_slot_seats_undeclared) -> lack.provider_id)
      ~refusal:(fun lack -> Runtime_models_edit.Count_missing lack)
      (Runtime_config_check.undeclared_seats ~runtimes:(Runtime_config_load.of_read_accounts runtimes) passed.jobs)
  in
  let known =
    let runtimes, _ = partition_bindings on_disk on_disk.bindings in
    Runtime_config_load.exact_slot_body_deadline_gaps_of runtimes on_disk.exact_output_lane_decls
  in
  Runtime_config_load.exact_slot_body_deadline_gaps_of runtimes passed.jobs
  |> List.filter (fun gap -> not (List.exists (Runtime_config_load.same_exact_slot_body_deadline_gap gap) known))
  |> refused_once_an_account
       ~account:(fun (gap : exact_slot_body_deadline_gap) -> gap.provider_id)
       ~refusal:(fun gap -> Runtime_models_edit.Deadline_missing gap)
;;

type asked_step =
  { account : string
  ; runtime : t
  ; in_use : t list
  }

type unasked_step =
  | Cannot_be_asked of Runtime_models_edit.refusal list
  | Account_unread of
      { account : string
      ; why : Runtime_account_fault.unread
      }

type check_plan =
  { content : string
  ; config : Runtime_schema.config
  ; revision : config_source_revision
  ; routing : Runtime.Routing.snapshot option
  }

let plan_checks ~content config =
  let revision = config_source_revision_of_text content in
  let routing = Runtime.Routing.capture_for_revision revision in
  { content; config; revision; routing }
;;

let checked_revision plan = plan.revision

(* An order may set a window of its own. Its routing id can differ from
   that of this trial, while the provider, account and model still agree.
   Conversely, the same id need not mean the same account after a reload. *)
let same_target (trial : t) (loaded : t) =
  Runtime_schema.equal_provider trial.provider loaded.provider
  && String.equal trial.model.api_name loaded.model.api_name
  && Runtime_execution.same_account_selection trial.execution loaded.execution
  && Runtime_quota_window.scope_equal trial.quota_scope loaded.quota_scope
  && Runtime_candidate_backpressure.same_candidate_binding
       trial.candidate_backpressure
       loaded.candidate_backpressure
;;

let runtimes_in_use { config; routing; _ } ~account ~runtime step =
  let visit snapshot =
    List.concat_map snd (Runtime_schema.steps_by_place config)
    |> List.concat_map (fun (answered : Runtime_schema.answered_step) ->
      if Runtime_schema.same_question step answered.step then answered.calls else [])
    |> List.filter_map (fun (call : Runtime_schema.step_call) ->
      if String.equal call.account account
      then (
        match Runtime.Routing.get_runtime_by_id snapshot call.runtime_id with
        | Some loaded when same_target runtime loaded -> Some loaded
        | Some _ | None -> None)
      else None)
  in
  Option.fold ~none:[] ~some:visit routing
;;

let note_answered ~started_at { runtime; in_use; account = _ } =
  let observe quota_scope (target : t) =
    Runtime_candidate_standing.observe
      ~candidate:(Some target.candidate_backpressure)
      ~quota_scope
      (Answered { started_at = Some started_at })
  in
  observe (Some (quota_scope_of_runtime runtime)) runtime;
  List.iter (observe None) in_use
;;

let runtime_of_step ({ content; config; _ } as plan) step =
  let refused refusals = Cannot_be_asked refusals in
  let* account, alone =
    Runtime_models_edit.trial ~content config step |> Result.map_error refused
  in
  let runtimes, dropped = partition_bindings alone alone.bindings in
  let* () =
    match List.find_map Runtime_instance.unread runtimes with
    | None -> Ok ()
    | Some why -> Error (Account_unread { account; why })
  in
  let* () =
    Runtime_order_admission.check ~dropped alone runtimes
    |> Result.map_error (fun refusals ->
      refused (List.map (fun refusal -> Runtime_models_edit.Step_at_fault refusal) refusals))
  in
  let invalid message = refused [ Runtime_models_edit.Invalid { path = ""; message } ] in
  match Runtime_config_load.runtimes_of_config alone with
  | Ok [ runtime ] -> Ok { account; runtime; in_use = runtimes_in_use plan ~account ~runtime step }
  | Ok ([] | _ :: _ :: _) -> Error (invalid "the step comes to no runtime")
  | Error failure -> Error (invalid (to_diagnostic_text ~config_path:"the step" failure))
;;

(* A step may wait in the file for its account or for a catalog that takes it,
   and a save that writes such a step is refused. So the changes that take a
   save back can be ones the server refuses. A save is judged against the file
   on disk, and [text] has to be there by now. *)
let undo_that_saves ~path ~text config undo =
  match undo with
  | None | Some [] -> undo
  | Some (_ :: _ as changes) ->
    let tried =
      let* { Runtime_models_edit.text = back; order_names; _ } =
        Runtime_models_edit.plan ~content:text config changes |> Result.map_error ignore
      in
      Runtime_config_commit.prepare_config_text ~runtime_config_path:path ~order_names back |> Result.map_error ignore
    in
    if Result.is_ok tried then undo else None
;;

(* [plan] also answers with what only it knows of the change. *)
let commit_models_plan ?replace_file ?runtime_config_path ~expected_source_revision plan =
  let failed detail = Models_edit_failed detail in
  let* path = Runtime_config_file.runtime_config_path_result ?runtime_config_path () |> Result.map_error failed in
  let* locked =
    Runtime_config_file.with_runtime_config_lock_using File_lock_eio.with_durable_lock_observed path (fun () ->
      let* content = Runtime_config_file.load_file_result path |> Result.map_error failed in
      let current = config_observation ~path content in
      let* () =
        if equal_config_source_revision expected_source_revision current.source_revision
        then Ok ()
        else Error (Models_source_conflict current)
      in
      let* () =
        Keeper_config_journal.require_resolved ~runtime_config_path:path
        |> Result.map_error failed
      in
      let* config =
        Runtime_toml.parse_string content
        |> Result.map_error (fun errors -> failed (Runtime_config_file.runtime_parse_errors_to_string errors))
      in
      let* { Runtime_models_edit.text; config = after; undo; comments_lost; order_names }, made =
        plan ~content config |> Result.map_error (fun refusals -> Models_refused refusals)
      in
      let* () = admit_change ~on_disk:config ~order_names after in
      let+ receipt =
        Runtime_config_commit.commit_checked_text_locked
          ?replace_file
          ~called:(Filename.basename path)
          ~order_names
          ~runtime_config_path:path
          text
        |> Result.map_error (function
          | Config_commit_refused message ->
            Models_refused [ Runtime_models_edit.Invalid { path = ""; message } ]
          | Config_commit_write_failed failure ->
            failed (Fs_compat.atomic_replace_failure_to_string failure))
      in
      ( { receipt
        ; undo = undo_that_saves ~path ~text after undo
        ; comments_lost
        ; unapplied = Runtime_config_commit.unapplied_exact_lanes receipt.exact_output_registry
        ; before = config
        ; after
        }
      , made ))
    |> Result.map_error failed
  in
  match locked.Runtime_config_file.value with
  | Ok (edit, made) ->
    Ok ({ edit with receipt = Runtime_config_projection.attach_lock_warnings locked.Runtime_config_file.warnings edit.receipt }, made)
  | Error error ->
    List.iter
      (function Config_lock_release_unconfirmed detail ->
        Log.Misc.warn "model settings edit lock release unconfirmed: %s" detail)
      locked.Runtime_config_file.warnings;
    Error error
;;

let edit_models ?replace_file ?runtime_config_path ~expected_source_revision changes =
  commit_models_plan ?replace_file ?runtime_config_path ~expected_source_revision (fun ~content config ->
    Runtime_models_edit.plan ~content config changes |> Result.map (fun plan -> plan, ()))
  |> Result.map fst
;;

let connect_accounts ?runtime_config_path ~expected_source_revision connections changes =
  commit_models_plan ?runtime_config_path ~expected_source_revision (fun ~content config ->
    Runtime_models_edit.connect ~content config connections changes)
;;
