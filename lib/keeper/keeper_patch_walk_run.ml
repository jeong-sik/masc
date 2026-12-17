(* See the interface. *)

module Laws = Patch_walk_laws
module Walk = Keeper_isolated_walk
module Tools = Keeper_patch_walk_tools

type answer = string

type host =
  { name : string
  ; runtime_id : string
  ; persona : string
  ; keeper_always_allow : bool
  }

(* Why a host could not be read. Each maps to a walk ending in
   [walk_end_of_host_refusal]. *)
type host_refusal =
  | Not_an_operator_keeper
  | No_runtime_assigned
  | Authorization_undecided
  | Persona_unreadable of string

(* The host as its own turns read it: the persisted meta with the profile
   laid over it, as [Server_slack_guest_host.persona] reads a guest's host. *)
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
  { outcome : answer Laws.outcome
  ; cleanup : (unit, Walk.cleanup_failure) result
  }

type error = Review_not_run

(* The declaration the law reads, with what the run learned of its host. A
   walk that names a reviewer and answers gets [Needs_review]. No review runs
   here yet (§6 layer 2), so that is an error, not an outcome: the draft goes
   nowhere. *)
let decide ~patch_id ~(walk : Patchbay_walks.walk) ~host_is_operator ~cleanup walk_end =
  let decl =
    Patchbay_walks.law_decl
      ~is_operator_keeper:(fun (_ : string) -> host_is_operator)
      ~patch_id
      walk
  in
  match Laws.after_walk decl walk_end with
  | Laws.Decided outcome -> Ok { outcome; cleanup }
  | Laws.Needs_review (_ : answer) -> Error Review_not_run
;;

let log_ending ~patch_id ~(walk : Patchbay_walks.walk) detail =
  Log.Keeper.warn
    "patch walk %s/%s: %s"
    patch_id
    (Patchbay_first_class.slug_to_string walk.id)
    detail
;;

(* Error details can quote the event or a provider's body, so only the
   category is logged. *)
let walk_end_of_result ~patch_id ~walk = function
  | Ok (Some text) -> Laws.Walk_answer text
  | Ok None ->
    log_ending ~patch_id ~walk "ended without a complete visible answer";
    Laws.Walk_crashed
  | Error (failure : Keeper_turn_driver.patch_walk_failure) ->
    log_ending
      ~patch_id
      ~walk
      (Printf.sprintf
         "model request failed (%s); %d candidate(s) tried, %d left waiting"
         Agent_core.Error.(category_label (category failure.error))
         (List.length failure.attempt_errors)
         (List.length failure.held));
    Keeper_patch_walk_ending.of_failure failure
;;

(* [host] came from [resolve_host], or from a test standing in for it, so it
   is a registered operator Keeper. *)
let run_on_host ~drive ~base_path ~config_dir ~patch_id ~(walk : Patchbay_walks.walk) ~memory
    ~event ~record_tool_call host =
  let decide = decide ~patch_id ~walk ~host_is_operator:true in
  let crashed detail =
    log_ending ~patch_id ~walk detail;
    Laws.Walk_crashed
  in
  let context =
    { Tools.workspace_base = base_path
    ; host = host.name
    ; keeper_always_allow = host.keeper_always_allow
    ; record_tool_call
    }
  in
  let system_prompt =
    system_prompt ~instructions:walk.instructions ~persona:host.persona ~memory
  in
  let use workspace =
    match Tools.tools context walk.tools with
    | Error error -> crashed ("tools not built: " ^ Tool_bridge.schema_error_to_string error)
    | Ok tools ->
      walk_end_of_result
        ~patch_id
        ~walk
        (drive ~host ~workspace ~system_prompt ~goal:event ~tools)
  in
  (* Each run gets a base of its own, named by a fresh id. *)
  match Walk.base (Patch_walks { base_path }) ~walk_id:(Random_id.uuid_v7 ()) with
  | Error detail -> decide ~cleanup:(Ok ()) (crashed detail)
  | Ok base ->
    (match Walk.with_workspace ~config_dir Patch base use with
     | Ok (walk_end, cleanup) ->
       (match cleanup with
        | Ok () -> ()
        | Error failure -> log_ending ~patch_id ~walk (Walk.cleanup_failure_to_string failure));
       decide ~cleanup walk_end
     | Error (Walk.Not_created (path, detail)) ->
       decide ~cleanup:(Ok ()) (crashed (path ^ ": " ^ detail))
     | Error (Walk.Unresolved removal) ->
       let failure = Walk.Walk_base_unresolved removal in
       decide ~cleanup:(Error failure) (crashed (Walk.cleanup_failure_to_string failure)))
;;

(* The host is read once the run has its slot: a run can wait long for one,
   and it starts on the runtime, persona and switch the host has then. *)
let run_with ~resolve ~drive ~pool ~base_path ~config_dir ~patch_id ~walk ~memory ~event
    ~record_tool_call =
  with_slot pool (fun () ->
    match resolve () with
    | Ok host ->
      run_on_host ~drive ~base_path ~config_dir ~patch_id ~walk ~memory ~event
        ~record_tool_call host
    | Error refusal ->
      log_ending ~patch_id ~walk (host_refusal_to_string refusal);
      decide
        ~patch_id
        ~walk
        ~host_is_operator:(admitted_as_operator refusal)
        ~cleanup:(Ok ())
        (walk_end_of_host_refusal refusal))
;;

let drive_model ~patch_id ~(walk : Patchbay_walks.walk) ~host ~workspace ~system_prompt ~goal
    ~tools =
  Keeper_turn_driver.run_patch_walk
    ~workspace
    ~patch_id
    ~walk_id:walk.id
    ~host:host.name
    ~runtime_id:host.runtime_id
    ~system_prompt
    ~goal
    ~tools
  |> Result.map Keeper_patch_walk_ending.answer
;;

let run ~pool ~config ~patch_id walk ~memory ~event ~record_tool_call =
  run_with
    ~resolve:(fun () -> resolve_host ~config walk.Patchbay_walks.keeper)
    ~drive:(drive_model ~patch_id ~walk)
    ~pool
    ~base_path:config.Workspace.base_path
    ~config_dir:(Env_config_core.masc_config_dir_opt ())
    ~patch_id
    ~walk
    ~memory
    ~event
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

  let run ?drive ?memory ~pool ~base_path ~config_dir ~patch_id ~host walk ~event
      ~record_tool_call =
    let drive =
      match drive with
      | None -> drive_model ~patch_id ~walk
      | Some drive -> fun ~host:(_ : host) -> drive
    in
    run_with
      ~resolve:(fun () -> Ok (host ()))
      ~drive
      ~pool
      ~base_path
      ~config_dir
      ~patch_id
      ~walk
      ~memory
      ~event
      ~record_tool_call
  ;;
end
