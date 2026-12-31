(* See the interface. *)

module Laws = Patch_walk_laws
module Walk = Keeper_isolated_walk
module Tools = Keeper_patch_walk_tools
module Look = Keeper_patch_walk_look
module Ending = Keeper_patch_walk_ending
module Verdict = Keeper_patch_walk_verdict

type answer = string
type outcome = (answer, float) Laws.outcome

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
  | Named_runtime_missing of string
  | Authorization_undecided
  | Persona_unset of string
  | Persona_unreadable of string

(* The models a walk runs on: the order its patch names, or its host's. *)
let runtime_of (walk : Patchbay_walks.walk) =
  match walk.runtime with
  | Some name ->
    (match Runtime.resolve_assignment name with
     | `Lane (_ : Runtime_lane.t) -> Ok name
     | `Missing -> Error (Named_runtime_missing name))
  | None ->
    Option.to_result
      ~none:No_runtime_assigned
      (Keeper_meta_contract.runtime_route_of_keeper_name walk.keeper)
;;

(* A settings file that could not be read may be read by the next run. The
   other refusals stand until somebody edits the file. *)
let host_refusal_of_profile (refusal : Keeper_unified_turn_pre_dispatch.profile_refusal) =
  match refusal with
  | Profile_not_overlaid detail -> Persona_unset detail
  | Profile_not_loaded error ->
    let detail = Keeper_types_profile.keeper_toml_load_error_to_string error in
    (match error.kind with
     | Read_error -> Persona_unreadable detail
     | Parse_error | Profile_error _ | Invalid_name | Invalid_file_name
     | Declaration_not_found _ | Unknown_allow_tool _ | Unknown_deny_tool _ -> Persona_unset detail)
;;

(* The host as its own turns read it: the persisted meta with the profile
   laid over it. *)
let resolve_host ~(config : Workspace.config) (walk : Patchbay_walks.walk) =
  let name = walk.keeper in
  match Runtime_account_access.engine_keeper_admission name with
  | Runtime_account_access.Authz_uncertain -> Error Authorization_undecided
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper -> Error Not_an_operator_keeper
  | Runtime_account_access.Registered_operator_keeper ->
    (match runtime_of walk with
     | Error refusal -> Error refusal
     | Ok runtime_id ->
       (match Keeper_meta_store.read_meta_presence config name with
        | Error detail -> Error (Persona_unreadable detail)
        | Ok Keeper_meta_store.Meta_absent -> Error (Persona_unset "the Keeper has no meta")
        | Ok (Keeper_meta_store.Meta_not_current detail) ->
          Error (Persona_unset ("the Keeper's meta is not the current schema: " ^ detail))
        | Ok (Keeper_meta_store.Meta_present entry_meta) ->
          (match
             Keeper_unified_turn_pre_dispatch.profile_and_meta
               ~base_path:config.Workspace.base_path
               ~entry_meta
           with
           | Error refusal -> Error (host_refusal_of_profile refusal)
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

type pool =
  { answering : Eio.Semaphore.t
  ; browsing : Eio.Semaphore.t
  }

let make_pool ~max_concurrent ~max_browsing =
  { answering = Eio.Semaphore.make max_concurrent; browsing = Eio.Semaphore.make max_browsing }
;;

let pool () =
  make_pool
    ~max_concurrent:(Env_config_keeper.KeeperPatchWalks.max_concurrent ())
    ~max_browsing:(Env_config_keeper.KeeperPatchWalks.browser_max_concurrent ())
;;

let opens_pages (walk : Patchbay_walks.walk) = List.exists Laws.opens_sites walk.tools

(* A walk that opens pages can go on for long, and a guest's answer waits for
   its review in the other slots. *)
let slots pool walk = if opens_pages walk then pool.browsing else pool.answering

(* A run past the bound waits here; the slot is given back however the run
   ends, cancellation included. *)
let with_slot slots f =
  Eio.Semaphore.acquire slots;
  Fun.protect ~finally:(fun () -> Eio.Semaphore.release slots) f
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

let walk_end_of_host_refusal : host_refusal -> (answer, float) Laws.walk_end = function
  | Not_an_operator_keeper | No_runtime_assigned | Named_runtime_missing _ | Persona_unset _ ->
    Laws.Walk_refused
  | Authorization_undecided | Persona_unreadable _ -> Laws.Walk_crashed
;;

let review_end_of_host_refusal : host_refusal -> float Laws.review_end = function
  | Not_an_operator_keeper | No_runtime_assigned | Named_runtime_missing _ | Persona_unset _ ->
    Laws.Review_refused
  | Authorization_undecided | Persona_unreadable _ -> Laws.Review_crashed
;;

(* Whether the admission check found the host a registered operator Keeper
   before the refusal. *)
let admitted_as_operator = function
  | No_runtime_assigned | Named_runtime_missing _ | Persona_unset _ | Persona_unreadable _ -> true
  | Not_an_operator_keeper | Authorization_undecided -> false
;;

let host_refusal_to_string = function
  | Not_an_operator_keeper -> "the host is not a registered operator Keeper"
  | No_runtime_assigned -> "the host has no runtime assigned"
  | Named_runtime_missing name -> Printf.sprintf "the walk names the runtime %S, which is not set up" name
  | Authorization_undecided -> "the authorization zone is uncertain"
  | Persona_unset detail -> "the host's persona is not set up: " ^ detail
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

let stop_summary = function
  | Ending.Window_full -> "the context window was full"
  | Ending.Model_stop Laws.Stop_output_limit -> "the model reached its output limit"
  | Ending.Model_stop Laws.Stop_withheld -> "the provider declined or filtered the answer"
  | Ending.Model_stop Laws.Stop_repeating -> "the provider cut output that repeated itself"
  | Ending.Unfinished -> "the turn was not finished"
;;

let walk_end_of_result ~log = function
  | Ok (Ending.Walk_text text) -> Laws.Walk_answer text
  | Ok (Ending.Walk_cut stop) ->
    log ("ended without a complete visible answer: " ^ stop_summary stop);
    (match stop with
     | Ending.Window_full -> Laws.Walk_too_large Laws.Size_context_overflow
     | Ending.Model_stop stop -> Laws.Walk_stopped stop
     | Ending.Unfinished -> Laws.Walk_crashed)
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
  | Ok (Ending.Turn_cut stop) ->
    log ("ended before its turn was done: " ^ stop_summary stop);
    (match stop with
     | Ending.Window_full -> Laws.Review_too_large Laws.Size_context_overflow
     | Ending.Model_stop _ | Ending.Unfinished -> Laws.Review_crashed)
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

let tool_context ~base_path ~(walk : Patchbay_walks.walk) ~browse ~record_tool_call host =
  { Tools.workspace_base = base_path
  ; host = host.name
  ; keeper_always_allow = host.keeper_always_allow
  ; sites = walk.sites
  ; browse
  ; record_tool_call
  }
;;

(* The browser of a run that opens no pages. *)
let no_browser =
  { Look.ready = (fun () -> ())
  ; browse = (fun (_ : string) -> Error (Look.No_browser "this run opens no pages"))
  ; finish = (fun () -> ())
  }
;;

let run_id_shown = 8

(* The name a person reads at the tabs: whose walk, which, and which run of it.
   The run's id is its receipt's, so a run that a new server starts again has
   the task space the stopped one left, and closes it. *)
let space_name ~(walk : Patchbay_walks.walk) ~run_id =
  Printf.sprintf
    "%s %s %s"
    walk.keeper
    (Patchbay_first_class.slug_to_string walk.id)
    (String.sub run_id 0 (min run_id_shown (String.length run_id)))
;;

(* A run that the server's stop cancels keeps what it opened for the run that
   takes its place. *)
let finishing (session : Look.session) f =
  match f () with
  | ended ->
    session.finish ();
    ended
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    session.finish ();
    raise exn
;;

(* The model takes a while to ask for its first page, and the browser to get
   ready, so both begin together. What [f] raised waits for the browser, so
   that what was opened is there to be closed. *)
let beside_its_browser ~walk (session : Look.session) f =
  if not (opens_pages walk)
  then f ()
  else (
    match
      Eio.Switch.run (fun sw ->
        Eio.Fiber.fork ~sw session.ready;
        match f () with
        | ended -> Ok ended
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn -> Error (exn, Printexc.get_raw_backtrace ()))
    with
    | Ok ended -> ended
    | Error (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace)
;;

(* [host] came from [resolve_host], or from a test standing in for it, so it
   is a registered operator Keeper. *)
let walk_on_host ~drive ~session ~base_path ~config_dir ~patch_id ~(walk : Patchbay_walks.walk)
    ~memory ~event ~record_tool_call host =
  let log = log_ending ~patch_id ~walk in
  finishing session @@ fun () ->
  beside_its_browser ~walk session @@ fun () ->
  let context =
    tool_context ~base_path ~walk ~browse:session.Look.browse ~record_tool_call host
  in
  let system_prompt =
    system_prompt ~instructions:walk.instructions ~persona:host.persona ~memory
  in
  in_fresh_base ~base_path ~config_dir ~log ~crash:Laws.Walk_crashed (fun workspace ->
    match Tools.tools context walk.tools with
    | Error error ->
      log ("tools not built: " ^ Tool_bridge.schema_error_to_string error);
      Laws.Walk_refused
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
  let refused detail =
    log detail;
    Laws.Review_refused
  in
  match Verdict.make (), review_message ~event ~draft with
  | Error error, (Ok _ | Error _) ->
    refused ("verdict tool not built: " ^ Tool_bridge.schema_error_to_string error), Ok ()
  | Ok (_ : Verdict.t), Error reason -> refused ("review message not rendered: " ^ reason), Ok ()
  | Ok verdict, Ok goal ->
    let context =
      tool_context
        ~base_path
        ~walk:reviewer.walk
        ~browse:no_browser.browse
        ~record_tool_call
        host
    in
    let system_prompt =
      system_prompt
        ~instructions:reviewer.walk.instructions
        ~persona:host.persona
        ~memory:reviewer.memory
    in
    in_fresh_base ~base_path ~config_dir ~log ~crash:Laws.Review_crashed (fun workspace ->
      match offered_tools context verdict offered with
      | Error error -> refused ("tools not built: " ^ Tool_bridge.schema_error_to_string error)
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
    Laws.Review_refused, Ok ()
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
          Laws.Review_refused, Ok ()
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
let run_with ~resolve ~resolve_reviewer ~drive ~review_drive ~session ~pool ~base_path ~config_dir
    ~patch_id ~walk ~memory ~reviewer ~event ~record_tool_call =
  with_slot (slots pool walk) (fun () ->
    let host_is_operator, (walk_end, cleanup) =
      match resolve () with
      | Ok host ->
        ( true
        , walk_on_host ~drive ~session ~base_path ~config_dir ~patch_id ~walk ~memory ~event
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
  with_slot (slots pool reviewer.walk) (fun () ->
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
           Laws.Review_refused, Ok ()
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

let run ~pool ~config ~patch_id ~run_id (walk : Patchbay_walks.walk) ~memory ~reviewer ~event ~record_tool_call =
  run_with
    ~resolve:(fun () -> resolve_host ~config walk)
    ~resolve_reviewer:(resolve_host ~config)
    ~drive:(drive_walk ~patch_id)
    ~review_drive:(drive_review ~patch_id)
    ~session:
      (Look.session ~config ~keeper:walk.keeper ~space:(space_name ~walk ~run_id) ~sites:walk.sites)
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
    ~resolve_reviewer:(resolve_host ~config)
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

  let pool ~max_concurrent = make_pool ~max_concurrent ~max_browsing:max_concurrent

  let space_name = space_name

  let run ?drive ?review_drive ?(session = no_browser) ?memory ?reviewer ?reviewer_host ~pool
      ~base_path ~config_dir ~patch_id ~host walk ~event ~record_tool_call =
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
      ~session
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
