(* See the interface. *)

module Laws = Patch_walk_laws
module Walk = Keeper_isolated_walk
module Tools = Keeper_patch_walk_tools
module Ending = Keeper_patch_walk_ending
module Verdict = Keeper_patch_walk_verdict

type answer = string
type outcome = answer Laws.outcome

type reviewer =
  { walk : Patchbay_walks.walk
  ; memory : Keeper_patch_walk_memory.t option
  }

type host =
  { name : string
  ; runtime_id : string
  ; persona : string
  ; keeper_always_allow : bool
  }

(* Why a host could not be read. Each maps to a walk ending in
   [walk_end_of_host_refusal], and to a review ending in
   [review_end_of_host_refusal] when the host is a reviewer's. *)
type host_refusal =
  | Not_an_operator_keeper
  | No_runtime_assigned
  | Authorization_undecided
  | Persona_unreadable of string

(* The host as its own turns read it: the persisted meta with the profile
   laid over it. *)
let resolve_host ~(config : Workspace.config) name =
  match Runtime_account_access.engine_keeper_admission name with
  | Runtime_account_access.Authz_uncertain -> Error Authorization_undecided
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper -> Error Not_an_operator_keeper
  | Runtime_account_access.Registered_operator_keeper ->
    (match Keeper_meta_contract.runtime_route_of_keeper_name name with
     | None -> Error No_runtime_assigned
     | Some runtime_id ->
       (match Keeper_meta_store.read_meta config name with
        | Error detail -> Error (Persona_unreadable detail)
        | Ok None -> Error (Persona_unreadable "the Keeper has no meta")
        | Ok (Some entry_meta) ->
          (match
             Keeper_unified_turn_pre_dispatch.turn_profile_and_meta
               ~base_path:config.Workspace.base_path
               ~entry_meta
           with
           | Error error -> Error (Persona_unreadable (Agent_core.Error.to_string error))
           | Ok (profile_defaults, meta) ->
             let keeper_always_allow =
               match meta.Keeper_meta_contract.always_allow with
               | Some allowed -> allowed
               | None -> false
             in
             Ok
               { name
               ; runtime_id
               ; persona = Keeper_unified_prompt.effective_instructions ~meta ~profile_defaults ()
               ; keeper_always_allow
               })))
;;

type pool = Eio.Semaphore.t

let make_pool ~max_concurrent = Eio.Semaphore.make max_concurrent
let pool () = make_pool ~max_concurrent:(Env_config_keeper.KeeperPatchWalks.max_concurrent ())

(* A run past the bound waits here; the slot is given back however the run
   ends, cancellation included. *)
let with_slot pool f =
  Eio.Semaphore.acquire pool;
  Fun.protect ~finally:(fun () -> Eio.Semaphore.release pool) f
;;

let system_prompt ~instructions ~persona ~memory =
  let part text =
    match String.trim text with
    | "" -> None
    | text -> Some text
  in
  let tagged tag text = Printf.sprintf "<%s>\n%s\n</%s>" tag text tag in
  let persona = Option.map (tagged "persona") (part persona) in
  let memory =
    Option.map
      (fun (memory : Keeper_patch_walk_memory.t) -> tagged "keeper_memory" memory.text)
      memory
  in
  String.concat "\n\n" (List.filter_map Fun.id [ part instructions; persona; memory ])
;;

let walk_end_of_host_refusal : host_refusal -> answer Laws.walk_end = function
  | Not_an_operator_keeper | No_runtime_assigned -> Laws.Walk_refused
  | Authorization_undecided | Persona_unreadable _ -> Laws.Walk_crashed
;;

let review_end_of_host_refusal : host_refusal -> Laws.review_end = function
  | Not_an_operator_keeper | No_runtime_assigned -> Laws.Review_refused
  | Authorization_undecided | Persona_unreadable _ -> Laws.Review_crashed
;;

(* Whether the admission check found the host a registered operator Keeper
   before the refusal. *)
let admitted_as_operator = function
  | No_runtime_assigned | Persona_unreadable _ -> true
  | Not_an_operator_keeper | Authorization_undecided -> false
;;

let host_refusal_to_string = function
  | Not_an_operator_keeper -> "the host is not a registered operator Keeper"
  | No_runtime_assigned -> "the host has no runtime assigned"
  | Authorization_undecided -> "the authorization zone is uncertain"
  | Persona_unreadable detail -> "the host's persona is unreadable: " ^ detail
;;

type finished =
  { outcome : outcome
  ; cleanup : (unit, Walk.cleanup_failure) result
  }

let log_ending ~patch_id ~(walk : Patchbay_walks.walk) detail =
  Log.Keeper.warn
    "patch walk %s/%s: %s"
    patch_id
    (Patchbay_first_class.slug_to_string walk.id)
    detail
;;

let log_review ~patch_id ~(walk : Patchbay_walks.walk) ~(reviewer : Patchbay_walks.walk) detail =
  log_ending
    ~patch_id
    ~walk
    (Printf.sprintf
       "review by %s: %s"
       (Patchbay_first_class.slug_to_string reviewer.id)
       detail)
;;

(* Error details can quote the event, the draft or a provider's body, so
   only the category is said. *)
let failure_summary (failure : Keeper_turn_driver.patch_walk_failure) =
  Printf.sprintf
    "model request failed (%s); %d candidate(s) tried, %d left waiting"
    Agent_core.Error.(category_label (category failure.error))
    (List.length failure.attempt_errors)
    (List.length failure.held)
;;

let walk_end_of_result ~log = function
  | Ok (Some text) -> Laws.Walk_answer text
  | Ok None ->
    log "ended without a complete visible answer";
    Laws.Walk_crashed
  | Error failure ->
    log (failure_summary failure);
    Ending.of_failure failure
;;

(* The verdicts stand only for a review that ended its turn. One that was
   cut, or whose lane failed, may have been about to record another.

   Every verdict here is the turn-ending candidate's own. The lane gives a
   run to its next candidate only while no candidate has collected an
   assistant turn ([Keeper_checkpoint_progress.same_run_retry_allowed]), and
   a verdict call comes after one. An official client that entered the
   verdict tool is fenced the same way ([Effect_attempted]: the tool has no
   descriptor, so its effect counts as possible). So a candidate that
   recorded a verdict and then failed ends the lane, which is the [Error]
   below. *)
let review_end_of_result ~log verdict = function
  | Ok Ending.Turn_ended -> Laws.Review_verdicts (Verdict.verdicts verdict)
  | Ok Ending.Turn_cut ->
    log "ended before its turn was done";
    Laws.Review_crashed
  | Error failure ->
    (* A reviewer that recorded its verdict and then closed its turn with
       nothing to add is done. An Agent Core run reports that empty turn as
       a failure; with a verdict recorded it is the end of the turn. With
       none, the model answered nothing at all, which stays a failure. *)
    (match Verdict.verdicts verdict with
     | _ :: _ as verdicts when Ending.ended_saying_nothing failure ->
       Laws.Review_verdicts verdicts
     | [] | _ :: _ ->
       log (failure_summary failure);
       Ending.review_of_failure failure)
;;

(* One model run on a base of its own, named by a fresh id and removed when
   [use] returns. [crash] is how the stage ends when it has no base. *)
let in_fresh_base ~base_path ~config_dir ~log ~crash use =
  let crashed detail =
    log detail;
    crash
  in
  match Walk.base (Patch_walks { base_path }) ~walk_id:(Random_id.uuid_v7 ()) with
  | Error detail -> crashed detail, Ok ()
  | Ok base ->
    (match Walk.with_workspace ~config_dir Patch base use with
     | Ok (ended, cleanup) ->
       (match cleanup with
        | Ok () -> ()
        | Error failure -> log (Walk.cleanup_failure_to_string failure));
       ended, cleanup
     | Error (Walk.Not_created (path, detail)) -> crashed (path ^ ": " ^ detail), Ok ()
     | Error (Walk.Unresolved removal) ->
       let failure = Walk.Walk_base_unresolved removal in
       crashed (Walk.cleanup_failure_to_string failure), Error failure)
;;

let tool_context ~base_path ~record_tool_call host =
  { Tools.workspace_base = base_path
  ; host = host.name
  ; keeper_always_allow = host.keeper_always_allow
  ; record_tool_call
  }
;;

(* [host] came from [resolve_host], or from a test standing in for it, so it
   is a registered operator Keeper. *)
let walk_on_host ~drive ~base_path ~config_dir ~patch_id ~(walk : Patchbay_walks.walk) ~memory
    ~event ~record_tool_call host =
  let log = log_ending ~patch_id ~walk in
  let context = tool_context ~base_path ~record_tool_call host in
  let system_prompt =
    system_prompt ~instructions:walk.instructions ~persona:host.persona ~memory
  in
  in_fresh_base ~base_path ~config_dir ~log ~crash:Laws.Walk_crashed (fun workspace ->
    match Tools.tools context walk.tools with
    | Error error ->
      log ("tools not built: " ^ Tool_bridge.schema_error_to_string error);
      Laws.Walk_crashed
    | Ok tools ->
      walk_end_of_result ~log (drive ~host ~walk ~workspace ~system_prompt ~goal:event ~tools))
;;

(* What a reviewer is told: the event and the draft in the wording of
   [config/prompts]. Both are escaped, so neither closes the tag around it.
   A wording that leaves either out is refused: a reviewer is not asked
   about a draft it was not shown. *)
let review_message ~event ~draft =
  Result.map
    (fun ((_ : Prompt_registry.prompt_resolution), text) -> text)
    (Prompt_registry.resolve_and_render_prompt_template
       ~required_variables:[ "event"; "draft" ]
       Prompt_names.keeper_patch_walk_review_message
       [ "event", String_util.escape_xml event
       ; "draft", String_util.escape_xml draft
       ; "verdict_tool", Verdict.name
       ])
;;

(* The tools the laws offer a stage, in the laws' order. *)
let offered_tools context verdict offered =
  List.fold_right
    (fun offer rest ->
       Result.bind rest (fun rest ->
         match offer with
         | Laws.Offer_verdict -> Ok (Verdict.tool verdict :: rest)
         | Laws.Offer_lookup tool ->
           Result.map (fun tools -> tools @ rest) (Tools.tools context [ tool ])))
    offered
    (Ok [])
;;

(* A walk that got this far ran on a resolved host, and so does the
   reviewer below: both are operator Keepers. *)
let decl_on_operator ~patch_id walk =
  Patchbay_walks.law_decl ~is_operator_keeper:(fun (_ : string) -> true) ~patch_id walk
;;

let review_on_host ~review_drive ~base_path ~config_dir ~log ~offered ~(reviewer : reviewer) ~event
    ~draft ~record_tool_call host =
  let crashed detail =
    log detail;
    Laws.Review_crashed
  in
  match Verdict.make (), review_message ~event ~draft with
  | Error error, (Ok _ | Error _) ->
    crashed ("verdict tool not built: " ^ Tool_bridge.schema_error_to_string error), Ok ()
  | Ok (_ : Verdict.t), Error reason -> crashed ("review message not rendered: " ^ reason), Ok ()
  | Ok verdict, Ok goal ->
    let context = tool_context ~base_path ~record_tool_call host in
    let system_prompt =
      system_prompt
        ~instructions:reviewer.walk.instructions
        ~persona:host.persona
        ~memory:reviewer.memory
    in
    in_fresh_base ~base_path ~config_dir ~log ~crash:Laws.Review_crashed (fun workspace ->
      match offered_tools context verdict offered with
      | Error error -> crashed ("tools not built: " ^ Tool_bridge.schema_error_to_string error)
      | Ok tools ->
        review_end_of_result
          ~log
          verdict
          (review_drive ~host ~walk:reviewer.walk ~workspace ~system_prompt ~goal ~tools))
;;

(* The review of [draft]. The reviewer is the one [walk] names: the laws
   offer the review stage its tools only when the walk given as reviewer
   carries the id [walk]'s [review] names. Its host is read now, as the
   walk's was when the walk began. *)
let review ~resolve_reviewer ~review_drive ~base_path ~config_dir ~patch_id
    ~(walk : Patchbay_walks.walk) ~reviewer ~event ~draft ~record_tool_call =
  match reviewer with
  | None ->
    log_ending ~patch_id ~walk "the walk names a reviewer and was given none";
    Laws.Review_crashed, Ok ()
  | Some (reviewer : reviewer) ->
    let log = log_review ~patch_id ~walk ~reviewer:reviewer.walk in
    (match resolve_reviewer reviewer.walk with
     | Error refusal ->
       log (host_refusal_to_string refusal);
       review_end_of_host_refusal refusal, Ok ()
     | Ok host ->
       (match
          Laws.stage_tools
            Patchbay_walks.equal_law_walk
            [ decl_on_operator ~patch_id reviewer.walk ]
            (decl_on_operator ~patch_id walk)
            Laws.Stage_review
        with
        | None ->
          log "the walk does not name this reviewer";
          Laws.Review_crashed, Ok ()
        | Some offered ->
          review_on_host ~review_drive ~base_path ~config_dir ~log ~offered ~reviewer ~event
            ~draft ~record_tool_call host))
;;

(* Both bases are removed by the time this is asked. The first one left is
   reported; each was logged where it was left, and the startup sweep takes
   every one. *)
let both_removed walk_cleanup review_cleanup =
  match walk_cleanup with
  | Ok () -> review_cleanup
  | Error (_ : Walk.cleanup_failure) -> walk_cleanup
;;

(* The host is read once the run has its slot: a run can wait long for one,
   and it starts on the runtime, persona and switch the host has then. The
   review runs in the same slot, after the walk's own base is gone.

   Every outcome is the laws': [after_walk] decides a walk that names no
   reviewer or did not answer, and [after_review] the rest, so
   [Answered_reviewed] comes only from a review. *)
let run_with ~resolve ~resolve_reviewer ~drive ~review_drive ~pool ~base_path ~config_dir ~patch_id
    ~walk ~memory ~reviewer ~event ~record_tool_call =
  with_slot pool (fun () ->
    let host_is_operator, (walk_end, cleanup) =
      match resolve () with
      | Ok host ->
        ( true
        , walk_on_host ~drive ~base_path ~config_dir ~patch_id ~walk ~memory ~event
            ~record_tool_call host )
      | Error refusal ->
        log_ending ~patch_id ~walk (host_refusal_to_string refusal);
        admitted_as_operator refusal, (walk_end_of_host_refusal refusal, Ok ())
    in
    let decl =
      Patchbay_walks.law_decl
        ~is_operator_keeper:(fun (_ : string) -> host_is_operator)
        ~patch_id
        walk
    in
    match Laws.after_walk decl walk_end with
    | Laws.Decided outcome -> { outcome; cleanup }
    | Laws.Needs_review draft ->
      let review_end, review_cleanup =
        review ~resolve_reviewer ~review_drive ~base_path ~config_dir ~patch_id ~walk ~reviewer
          ~event ~draft ~record_tool_call
      in
      { outcome = Laws.after_review draft review_end
      ; cleanup = both_removed cleanup review_cleanup
      })
;;

(* The review of an answer no walk wrote: a Keeper's turn wrote it, and the
   cable it leaves by names the reviewer. The slot and the reviewer's host are
   taken as a walk's are, and the laws offer it what they offer a review
   stage. The Keeper's queue waits for both, so the log says how long each
   was. *)
let review_connector_answer_with ~resolve_reviewer ~review_drive ~pool ~base_path ~config_dir
    ~patch_id ~(reviewer : reviewer) ~event ~draft ~record_tool_call =
  let log detail =
    log_ending ~patch_id ~walk:reviewer.walk ("review of a connector answer: " ^ detail)
  in
  let asked_at = Time_compat.now () in
  with_slot pool (fun () ->
    let began_at = Time_compat.now () in
    let review_end, cleanup =
      match resolve_reviewer reviewer.walk with
      | Error refusal ->
        log (host_refusal_to_string refusal);
        review_end_of_host_refusal refusal, Ok ()
      | Ok host ->
        let decl = decl_on_operator ~patch_id reviewer.walk in
        (match Laws.review_tools Patchbay_walks.equal_law_walk [ decl ] decl.Laws.wd_id with
         | None ->
           log "the laws offer this reviewer no tools";
           Laws.Review_crashed, Ok ()
         | Some offered ->
           review_on_host ~review_drive ~base_path ~config_dir ~log ~offered ~reviewer ~event
             ~draft ~record_tool_call host)
    in
    Log.Keeper.info
      "patch walk %s/%s: a connector answer was reviewed in %.1fs, after %.1fs waiting for a slot"
      patch_id
      (Patchbay_first_class.slug_to_string reviewer.walk.id)
      (Time_compat.now () -. began_at)
      (began_at -. asked_at);
    { outcome = Laws.connector_answer_outcome (Some reviewer) draft (fun (_ : answer) -> review_end)
    ; cleanup
    })
;;

(* The model run of a walk, or of a reviewer: [walk] is the one that runs. *)
let drive_model ~patch_id ~host ~(walk : Patchbay_walks.walk) ~workspace ~system_prompt ~goal ~tools =
  Keeper_turn_driver.run_patch_walk
    ~workspace
    ~patch_id
    ~walk_id:walk.id
    ~host:host.name
    ~runtime_id:host.runtime_id
    ~system_prompt
    ~goal
    ~tools
;;

let drive_walk ~patch_id ~host ~walk ~workspace ~system_prompt ~goal ~tools =
  Result.map
    Ending.answer
    (drive_model ~patch_id ~host ~walk ~workspace ~system_prompt ~goal ~tools)
;;

let drive_review ~patch_id ~host ~walk ~workspace ~system_prompt ~goal ~tools =
  Result.map
    Ending.review_turn
    (drive_model ~patch_id ~host ~walk ~workspace ~system_prompt ~goal ~tools)
;;

let run ~pool ~config ~patch_id walk ~memory ~reviewer ~event ~record_tool_call =
  run_with
    ~resolve:(fun () -> resolve_host ~config walk.Patchbay_walks.keeper)
    ~resolve_reviewer:(fun (reviewer : Patchbay_walks.walk) ->
      resolve_host ~config reviewer.keeper)
    ~drive:(drive_walk ~patch_id)
    ~review_drive:(drive_review ~patch_id)
    ~pool
    ~base_path:config.Workspace.base_path
    ~config_dir:(Env_config_core.masc_config_dir_opt ())
    ~patch_id
    ~walk
    ~memory
    ~reviewer
    ~event
    ~record_tool_call
;;

let review_connector_answer ~pool ~config ~patch_id ~reviewer ~event ~draft ~record_tool_call =
  review_connector_answer_with
    ~resolve_reviewer:(fun (reviewer : Patchbay_walks.walk) ->
      resolve_host ~config reviewer.keeper)
    ~review_drive:(drive_review ~patch_id)
    ~pool
    ~base_path:config.Workspace.base_path
    ~config_dir:(Env_config_core.masc_config_dir_opt ())
    ~patch_id
    ~reviewer
    ~event
    ~draft
    ~record_tool_call
;;

let sweep ~base_path =
  let config_dir = Env_config_core.masc_config_dir_opt () in
  Result.bind (Walk.leftover_walk_bases (Patch_walks { base_path })) (fun leftovers ->
    let failure base =
      match Walk.resolve_walk_base base with
      | Error error -> Some (Walk.removal_error_to_string error)
      | Ok resolved ->
        (match Walk.remove_walk_files ~config_dir resolved with
         | Ok () -> None
         | Error failure -> Some (Walk.cleanup_failure_to_string failure))
    in
    match List.filter_map failure leftovers with
    | [] -> Ok ()
    | errors -> Error (String.concat "\n" errors))
;;

module For_testing = struct
  type nonrec host = host

  let host ~name ~runtime_id ~persona ~keeper_always_allow =
    { name; runtime_id; persona; keeper_always_allow }
  ;;

  let pool = make_pool

  let run ?drive ?review_drive ?memory ?reviewer ?reviewer_host ~pool ~base_path ~config_dir
      ~patch_id ~host walk ~event ~record_tool_call =
    let drive =
      match drive with
      | None -> drive_walk ~patch_id
      | Some drive -> fun ~host:(_ : host) ~walk:(_ : Patchbay_walks.walk) -> drive
    in
    let review_drive =
      match review_drive with
      | None -> drive_review ~patch_id
      | Some drive -> fun ~host:(_ : host) ~walk:(_ : Patchbay_walks.walk) -> drive
    in
    let reviewer_host =
      match reviewer_host with
      | None -> host
      | Some reviewer_host -> reviewer_host
    in
    run_with
      ~resolve:(fun () -> Ok (host ()))
      ~resolve_reviewer:(fun (_ : Patchbay_walks.walk) -> Ok (reviewer_host ()))
      ~drive
      ~review_drive
      ~pool
      ~base_path
      ~config_dir
      ~patch_id
      ~walk
      ~memory
      ~reviewer
      ~event
      ~record_tool_call
  ;;

  let review_connector_answer ~review_drive ~reviewer ~reviewer_host ~pool ~base_path ~config_dir
      ~patch_id ~event ~draft ~record_tool_call =
    review_connector_answer_with
      ~resolve_reviewer:(fun (_ : Patchbay_walks.walk) -> Ok (reviewer_host ()))
      ~review_drive:(fun ~host:(_ : host) ~walk:(_ : Patchbay_walks.walk) -> review_drive)
      ~pool
      ~base_path
      ~config_dir
      ~patch_id
      ~reviewer
      ~event
      ~draft
      ~record_tool_call
  ;;
end
