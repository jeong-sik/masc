(* Keeper tool dispatch — ops + cache + start/stop + repair extracted to
   [Keeper_tool_surface_ops] (godfile decomp). *)

open Tool_args
open Keeper_types
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile

include Keeper_tool_surface_ops

type list_error =
  | List_rejected of string
  | Roster_unavailable of string

type 'page list_answer = {
  page : 'page;
  portrait : string -> Keeper_portrait_equipment.reading;
  cache_bypassed : bool;
}

type list_request = {
  fresh : bool;
  named : Keeper_id.Keeper_name.t option;
  limit : int;
}

let parse_list_flags args =
  let fresh =
    match args with
    | `Assoc fields ->
        (match List.filter (fun (key, _) -> String.equal key "fresh") fields with
         | [] -> Ok false
         | [ (_, `Bool value) ] -> Ok value
         | _ -> Error "fresh must be one boolean value")
    | _ -> Ok false
  in
  (* [name] narrows the listed names to one Keeper, so a reader told that one
     Keeper changed rereads only that row. The roster's
     [limit] window does not hide it: a Keeper sorted past the window still
     answers its row. *)
  let named =
    match args with
    | `Assoc fields ->
        (match List.filter (fun (key, _) -> String.equal key "name") fields with
         | [] -> Ok None
         | [ (_, `String raw) ] ->
             Result.map Option.some
               (Keeper_id.Keeper_name.of_string (String.trim raw))
         | _ -> Error "name must be one keeper name")
    | _ -> Ok None
  in
  match fresh, named with
  | Error detail, _ | Ok _, Error detail -> Error (List_rejected detail)
  | Ok fresh, Ok named -> Ok (fresh, named)

(* Read before consulting the projection cache: a previously readable
   roster cannot certify a directory that has since become unreadable.
   The census also raises when the roster path cannot even be ensured
   (e.g. occupied by a file); that failure is typed here, like the
   fleet-health projections do, instead of escaping the tool. *)
let read_census config =
  try keeper_names_result config with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

(* A narrowed answer is read for a change that just happened, so it never
   comes from the list cache and never replaces it. *)
let cache_bypassed ~offset (request : list_request) =
  request.fresh || Option.is_some request.named || Option.is_some offset

let list_cache_key ?observer_instance ~(config : Workspace.config) ~limit ~detailed () =
  let path_key = Printf.sprintf "%s:%d:%b" config.base_path limit detailed in
  match observer_instance with
  | None -> path_key
  | Some instance -> instance ^ "\000" ^ path_key

let cached_page cache ~bypassed ~key compute =
  if bypassed then compute ()
  else cached_by_key cache ~key ~ttl_s:(keeper_list_cache_ttl_s ()) compute

(* The Keepers that have started, sorted: a registry entry or metadata names
   each. Every one is a Keeper name. Stored names are those of metadata files
   named as Keepers ([Keeper_meta_store.persisted_keeper_names_result]) and a
   registry entry is registered from such metadata, so reading each as a
   Keeper name drops none of them. *)
let started_names ~(config : Workspace.config) persisted_names =
  let registry_names =
    Keeper_registry.all ~base_path:config.base_path ()
    |> List.map (fun (entry : Keeper_registry.registry_entry) -> entry.name)
  in
  registry_names @ persisted_names
  |> List.filter_map (fun name -> Result.to_option (Keeper_id.Keeper_name.of_string name))
  |> List.sort_uniq Keeper_id.Keeper_name.compare

let never_started ~(config : Workspace.config) (started : Keeper_id.Keeper_name.t list) =
  Keeper_declared_roster.missing ~base_path:config.base_path
    ~persisted_names:(started :> string list)

let is_named name (declaration : Keeper_declared_roster.t) =
  Keeper_id.Keeper_name.equal declaration.name name

(* The names a whole-row read lists, sorted, with the declarations among
   them. A Keeper declared in config that has never started has no registry
   entry and no metadata (#55725). It is listed by name like the rest, and its
   row says it has not started and what it still needs. A short roster row is
   a runtime reading (health, runtime_path_rest) that native clients decode
   field by field (keeper_chat_wire.atd keeper_roster_row); a declaration has
   no runtime reading to put in it, so the short roster lists the started
   Keepers only.

   The declarations are read from every Keeper's settings file, so a read of
   one Keeper reads them only for a name no Keeper has started under. The
   dashboard reads one Keeper each time it changes. *)
let listed_names ~config ~named persisted_names =
  let started = started_names ~config persisted_names in
  let names_of = List.map (fun (declaration : Keeper_declared_roster.t) -> declaration.name) in
  match named with
  | None ->
      let declarations = never_started ~config started in
      ( List.sort_uniq Keeper_id.Keeper_name.compare (started @ names_of declarations)
      , declarations )
  | Some name when List.exists (Keeper_id.Keeper_name.equal name) started -> [ name ], []
  | Some name ->
      let declarations = List.filter (is_named name) (never_started ~config started) in
      names_of declarations, declarations

let started_row ~config name = keeper_detail_list_row ~runtime_class:"keeper" config name

(* A listed name with no metadata has nothing to put in a row, so a
   whole-row page can hold fewer rows than names. *)
let whole_row ~config ~declarations name =
  match List.find_opt (is_named name) declarations with
  | Some declaration -> Some (Keeper_roster_row.Declared declaration)
  | None -> started_row ~config name

let whole_rows ~config ~declarations names =
  List.filter_map (whole_row ~config ~declarations) names

(* Equipment bypasses the metadata TTL; one immutable ledger read serves
   all rows, including failures, for this response. A short page carries no
   portrait, so the read is lazy and a short answer never makes it. *)
let portrait_reader ?candle ~(config : Workspace.config) () =
  let equipment = lazy (
    match candle with
    | Some observation -> Candle_observe.equipment (Lazy.force observation)
    | None -> Candle_equipment.reader ~now:Time_compat.now ~base_path:config.base_path ())
  in
  fun keeper ->
    match (Lazy.force equipment) ~keeper with
    | Ok value -> Keeper_portrait_equipment.Ready value
    | Error reason -> Keeper_portrait_equipment.Unavailable reason

(* [total] is measured before [limit] is applied, so a caller can tell a
   short answer from a complete one. Without it [count] reports the
   post-truncation size and reads as "that is all of them" — the shape behind
   masc#29077, where a 129-keeper workspace answered 50 and the operational
   keepers, sorting after ~90 benchmark ones, all fell off the end.
   [truncated] answers "are there names after this page". *)
let first_names ~limit all_names =
  let total = List.length all_names in
  take limit all_names, total, limit < total

let short_page ?observer_instance ?candle ?offset ~config (request : list_request)
    persisted_names : Keeper_roster_row.short_body Keeper_roster_row.page list_answer =
  let bypassed = cache_bypassed ~offset request in
  let compute () : Keeper_roster_row.short_body Keeper_roster_row.page =
    let all_names = started_names ~config persisted_names in
    let names, total, truncated = first_names ~limit:request.limit all_names in
    { body =
        { names
        ; short_rows =
            List.filter_map (keeper_short_list_row ~runtime_class:"keeper" config) names
        }
    ; total; limit = request.limit; truncated
    }
  in
  let key = list_cache_key ?observer_instance ~config ~limit:request.limit ~detailed:false () in
  { page = cached_page short_list_cache ~bypassed ~key compute
  ; portrait = portrait_reader ?candle ~config ()
  ; cache_bypassed = bypassed
  }

(* A named read is never cached. *)
let named_page ?candle ?offset ~config (request : list_request) named persisted_names
  : Keeper_roster_row.named_body Keeper_roster_row.page list_answer =
  let names, declarations = listed_names ~config ~named:(Some named) persisted_names in
  { page =
      { body = { name = named; listed = names; rows = whole_rows ~config ~declarations names }
      ; total = List.length names; limit = request.limit; truncated = false
      }
  ; portrait = portrait_reader ?candle ~config ()
  ; cache_bypassed = cache_bypassed ~offset request
  }

let detailed_page ?observer_instance ?candle ?offset ~config (request : list_request)
    persisted_names : Keeper_roster_row.detailed list_answer =
  let bypassed = cache_bypassed ~offset request in
  let compute () =
    let all_names, declarations =
      listed_names ~config ~named:request.named persisted_names
    in
    let names, total, truncated, scope =
      match request.named, observer_instance with
      | Some named, (Some _ | None) ->
          all_names, List.length all_names, false, Keeper_roster_row.Detailed_named named
      | None, Some _ ->
          let page = Keeper_roster_page.select ~offset ~limit:request.limit all_names in
          page.names, page.total, page.truncated, Detailed_listed page.window
      | None, None ->
          let names, total, truncated = first_names ~limit:request.limit all_names in
          names, total, truncated, Detailed_listed None
    in
    Keeper_roster_row.detailed
      { body = { scope; listed_rows = whole_rows ~config ~declarations names }
      ; total; limit = request.limit; truncated
      }
  in
  let key = list_cache_key ?observer_instance ~config ~limit:request.limit ~detailed:true () in
  { page = cached_page detailed_list_cache ~bypassed ~key compute
  ; portrait = portrait_reader ?candle ~config ()
  ; cache_bypassed = bypassed
  }

(* ctx-free body for keeper_dispatch_ref path.  Uses
   [Workspace.config] only (no Eio fields), letting Keeper_tool_surface register
   masc_keeper_list with [Keeper_dispatch_ref] at module load. *)
let keeper_list_body ?observer_instance ?candle ?offset ~(config : Workspace.config) args : tool_result =
  let answer =
    let open Result.Syntax in
    let* fresh, named = parse_list_flags args in
    let* persisted_names =
      Result.map_error (fun detail -> Roster_unavailable detail) (read_census config)
    in
    let limit = max 0 (get_int args "limit" 50) in
    let request = { fresh; named; limit } in
    (* A list without [detailed] carries one roster row per Keeper. A read
       that names a Keeper is a read of that one Keeper, so it keeps the
       whole row whatever [detailed] says. *)
    match get_bool args "detailed" false, named with
    | false, None ->
        let { page; portrait = _; cache_bypassed } =
          short_page ?observer_instance ?candle ?offset ~config request persisted_names
        in
        Ok (Keeper_roster_row.short_page_to_json ~cache_bypassed page)
    | false, Some named ->
        let { page; portrait; cache_bypassed } =
          named_page ?candle ?offset ~config request named persisted_names
        in
        Ok (Keeper_roster_row.named_page_to_json ~portrait ~cache_bypassed page)
    | true, (None | Some _) ->
        let { page; portrait; cache_bypassed } =
          detailed_page ?observer_instance ?candle ?offset ~config request persisted_names
        in
        Ok (Keeper_roster_row.detailed_page_to_json ~portrait ~cache_bypassed page)
  in
  match answer with
  | Ok data -> tool_result_ok_data data
  | Error (List_rejected detail) ->
      tool_result_error ~class_:Tool_result.Policy_rejection detail
  | Error (Roster_unavailable detail) ->
      tool_result_error ~class_:Tool_result.Runtime_failure detail

let observer_detailed_page ?candle ?offset ~instance ~config request =
  Result.map
    (detailed_page ~observer_instance:instance ?candle ?offset ~config request)
    (read_census config)

type keeper_answer = {
  keeper_row : Keeper_roster_row.row;
  keeper_portrait : string -> Keeper_portrait_equipment.reading;
}

(* Whole rows by name, for [node(id:)] and the edges to a Keeper. The names
   are listed once: the started ones here, and the declarations when a name
   is asked for that none started under. Like a named list read, a row is
   never cached. *)
let observer_keepers ?candle ~config () =
  Result.map
    (fun persisted_names ->
       let started = started_names ~config persisted_names in
       let declarations = lazy (never_started ~config started) in
       let keeper_portrait = portrait_reader ?candle ~config () in
       let row_of name =
         if List.exists (Keeper_id.Keeper_name.equal name) started
         then started_row ~config name
         else
           List.find_opt (is_named name) (Lazy.force declarations)
           |> Option.map (fun declaration -> Keeper_roster_row.Declared declaration)
       in
       fun name ->
         Option.map (fun keeper_row -> { keeper_row; keeper_portrait }) (row_of name))
    (read_census config)

let observer_list ?candle ?offset ~instance ~config args =
  keeper_list_body ~observer_instance:instance ?candle ?offset ~config args
  |> tool_result_with_tool_name ~tool_name:"masc_keeper_list"

let handle_keeper_list ctx args : tool_result =
  keeper_list_body ~config:ctx.config args

let handle_keeper_audit ctx args =
  Keeper_tool_keeper_audit.handle ~config:ctx.config args

let parse_network_mode_or_error raw =
  match network_mode_of_string raw with
  | Some mode -> Ok mode
  | None ->
      Error
        (Printf.sprintf "invalid network_mode %S (allowed: %s)" raw
           (String.concat ", " valid_network_mode_strings))

let validation_error_data message =
  error_assoc
    [ "error_code", `String (error_code_to_string Validation_error)
    ; "message", `String message
    ]

(* ctx-free body for keeper_dispatch_ref path. *)
let keeper_sandbox_start_body ?judged_keeper ~(config : Workspace.config) args : tool_result =
  match resolve_keeper_meta_config ?judged_keeper ~config args with
  | Error err -> tool_result_error ~class_:Tool_result.Workflow_rejection err
  | Ok meta ->
      let timeout_sec = get_float args "timeout_sec" nan in
      let ttl_sec = Option.value ~default:0.0 (get_float_opt args "ttl_sec") in
      if (not (Float.is_finite timeout_sec)) || timeout_sec <= 0.0
      then tool_result_error ~class_:Tool_result.Policy_rejection "timeout_sec must be a positive finite number"
      else if (not (Float.is_finite ttl_sec)) || ttl_sec < 0.0
      then tool_result_error ~class_:Tool_result.Policy_rejection "ttl_sec must be a non-negative finite number"
      else
      let network_mode_raw =
        String.trim
          (get_string args "network_mode"
             (network_mode_to_string meta.network_mode))
      in
      (match parse_network_mode_or_error network_mode_raw with
       | Error err -> tool_result_error ~class_:Tool_result.Policy_rejection err
       | Ok network_mode -> (
           match
             Keeper_sandbox_control.start_managed_container
               ~config ~meta ~network_mode ~ttl_sec ~timeout_sec ()
           with
           | Error err -> tool_result_error ~class_:Tool_result.Dependency_unavailable err
           | Ok result ->
               tool_result_ok_data
                 (`Assoc
                    [
                      ("keeper", `String meta.name);
                      ("action", `String "start");
                      ("sandbox", result);
                    ])))

let handle_keeper_sandbox_start ?judged_keeper ctx args : tool_result =
  keeper_sandbox_start_body ?judged_keeper ~config:ctx.config args

(* ctx-free body for keeper_dispatch_ref path. *)
let keeper_sandbox_stop_body ?keeper_caller ~(config : Workspace.config) args : tool_result =
  let timeout_sec = get_float args "timeout_sec" nan in
  if (not (Float.is_finite timeout_sec)) || timeout_sec <= 0.0
  then tool_result_error ~class_:Tool_result.Policy_rejection "timeout_sec must be a positive finite number"
  else
  let container_kind_raw =
    get_string args "container_kind"
      (Keeper_sandbox_runtime_classify.container_kind_to_string
         Keeper_sandbox_control.managed_kind)
  in
  let parsed_name =
    match args with
    | `Assoc fields ->
      (match List.filter (fun (key, _) -> String.equal key "name") fields with
       | [] | [ (_, `Null) ] | [ (_, `String "") ] -> Ok None
       | [ (_, `String raw) ] ->
         (match Keeper_id.Keeper_name.of_string raw with
          | Ok k -> Ok (Some (Keeper_id.Keeper_name.to_string k))
          | Error detail -> Error (Printf.sprintf "invalid keeper name %S: %s" raw detail))
       | [ (_, (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _)) ] ->
         Error "argument \"name\" must be a keeper name string"
       | _ :: _ :: _ -> Error "duplicate argument \"name\"")
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Ok None
  in
  let policy_err msg =
    Keeper_tool_access.policy_refusal
      ~tool_name:"" ~start_time:(Tool_timing.start ()) msg
  in
  let judge_sandbox_keeper ~caller ~keeper =
    match
      Keeper_access.judge_named_keeper
        ~caller
        ~scope:Keeper_access_scope.Sandbox_or_stop
        ~allow_unregistered_for_admin:false
        ~keeper
    with
    | Keeper_access.Allowed -> Ok ()
    | Keeper_access.Denied_access -> Error "caller is not authorized for this Keeper"
    | Keeper_access.Denied_pat_lacks_own_keeper ->
      Error (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)
  in
  let respond_stop ~scope ~keeper_name (stop_result : Keeper_sandbox_runtime.stop_result) =
    let stop_json =
      `Assoc
        [
          ("matched", `Int stop_result.matched);
          ("removed", `Int stop_result.removed);
          ("errors", `List (List.map (fun err -> `String err) stop_result.errors));
        ]
    in
    tool_result_ok_data
      (`Assoc
         [
           ("action", `String "stop");
           ("keeper", Json_util.string_opt_to_json keeper_name);
           ("container_kind", `String (Keeper_sandbox_control.stop_scope_to_string scope));
           ("stop_result", stop_json);
         ])
  in
  match Keeper_sandbox_control.parse_stop_scope container_kind_raw with
  | Error err -> tool_result_error_data ~class_:Tool_result.Policy_rejection (validation_error_data err)
  | Ok scope ->
    (match parsed_name with
     | Error msg -> policy_err msg
     | Ok keeper_name ->
       let effective_caller = Keeper_access.default_in_process_caller keeper_caller in
       (match keeper_name with
        | Some k ->
          (match judge_sandbox_keeper ~caller:effective_caller ~keeper:k with
           | Error msg -> policy_err msg
           | Ok () ->
             Keeper_sandbox_control.stop_containers
               ~keeper_name:k ~scope ~config ~timeout_sec ()
             |> respond_stop ~scope ~keeper_name)
        | None ->
          let preflight =
            match Runtime_account_access.keeper_access_environment () with
            | Runtime_account_access.No_keeper_access ->
              Error "caller is not authorized for this Keeper"
            | Runtime_account_access.Test_operator_access
            | Runtime_account_access.Multi_account_zone _ ->
              (match effective_caller with
               | Keeper_access.Unresolved_turn | Keeper_access.Slack_linked_person _ ->
                 Error "caller is not authorized for this Keeper"
               | Keeper_access.Caller _
               | Keeper_access.Person_keeper_turn _
               | Keeper_access.Operator_keeper_turn ->
                 if
                   Keeper_access.caller_lacks_own_keeper_pat
                     ~caller:effective_caller
                     ~scope:Keeper_access_scope.Sandbox_or_stop
                 then
                   Error
                     (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper)
                 else Ok ())
          in
          (match preflight with
           | Error msg -> policy_err msg
           | Ok () ->
             let authorize_keeper = function
               | Some raw_keeper ->
                 (match Keeper_id.Keeper_name.of_string raw_keeper with
                  | Error _ -> Error "caller is not authorized for this Keeper"
                  | Ok k ->
                    judge_sandbox_keeper
                      ~caller:effective_caller
                      ~keeper:(Keeper_id.Keeper_name.to_string k))
               | None ->
                 if Keeper_access.holds_admin ~caller:effective_caller
                 then Ok ()
                 else Error "caller is not authorized for this Keeper"
             in
             (match
                Keeper_sandbox_control.stop_all_containers_authorized
                  ~authorize_keeper ~scope ~config ~timeout_sec ()
              with
              | Error msg -> policy_err msg
              | Ok stop_result -> respond_stop ~scope ~keeper_name:None stop_result))))

let handle_keeper_sandbox_stop ?keeper_caller ctx args : tool_result =
  keeper_sandbox_stop_body ?keeper_caller ~config:ctx.config args

(** Keeper tools are scoped to the caller's current base_path.
    Do not retarget requests across other base_path registries. *)
let resolve_ctx ctx ~name:_ = ctx

(* ctx-free body for keeper_dispatch_ref path. *)
let keeper_reset_body ?judged_keeper ~(config : Workspace.config) args : tool_result =
  match resolve_keeper_meta_config ?judged_keeper ~config args with
  | Error err -> tool_result_error ~class_:Tool_result.Workflow_rejection err
  | Ok meta ->
    (match
       Keeper_owner_registry.apply_meta
         ~base_path:config.base_path
         ~keeper_name:meta.name
         (Keeper_owner_reducer.Reset_latch
            { updated_at = Keeper_meta_contract.now_iso () })
     with
     | Ok (Some _) ->
       tool_result_ok
         (Printf.sprintf
            "Reset lifecycle latch for %s: pause and blocker state cleared."
            meta.name)
     | Ok None ->
       tool_result_error ~class_:Tool_result.Runtime_failure
         (Printf.sprintf "Failed to reset %s: owner metadata missing" meta.name)
     | Error error ->
       tool_result_error ~class_:Tool_result.Runtime_failure
         (Printf.sprintf
            "Failed to reset %s: %s"
            meta.name
            (Keeper_owner_registry.command_error_to_string error)))

let handle_keeper_reset ?judged_keeper ctx args : tool_result =
  keeper_reset_body ?judged_keeper ~config:ctx.config args

(* A clear the store did not report as saved. [effect_disposition] says what is
   known of the checkpoint on disk: untouched, or not known. *)
let keeper_clear_failure
      ~class_
      ~effect_disposition
      ~(code : Tool_args.error_code)
      ~message
      fields
  : tool_result
  =
  tool_result_error_data
    ~class_
    ~effect_disposition
    (error_assoc
       (("error_code", `String (error_code_to_string code))
        :: ("message", `String message)
        :: fields))
;;

(* RFC a-turn-that-read-others-text-asks-before-acting-outward §3.3: the last
   write of a clear. The saved messages, the chat and the tool-call log keep
   their rows under the Keeper's name, and this one line keeps those rows out
   of the next turn. No turn starts while a clear runs, so the next turn's
   number is the one after the last. *)
let end_conversation ~base_path ~(meta : Keeper_meta_contract.keeper_meta) ~history_went =
  let open Result.Syntax in
  let keeper_name = meta.name in
  let* transcript =
    Keeper_chat_store.open_transcript ~base_dir:base_path ~keeper_name
    |> Result.map_error (fun detail -> Keeper_session_record.Line_not_written detail)
  in
  let chat_end =
    match transcript with
    | None -> 0
    | Some (transcript : Keeper_chat_store.transcript) -> transcript.rows_end
  in
  Keeper_session_record.clear
    (Keeper_session_record.place ~base_path ~keeper_name)
    ~next_turn:
      (Ids.Turn_ref.make
         ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
         ~absolute_turn:(meta.runtime.last_turn_id + 1))
    ~chat_end
    ~everything_went:(fun () ->
      history_went
      &&
      match Keeper_client_tool_outbox.holds_nothing ~base_path ~keeper_name with
      | Ok nothing -> nothing
      | Error detail ->
        Log.Keeper.warn ~keeper_name
          "history clear keeps the writers on record: undelivered results not listed: %s"
          detail;
        false)
;;

(** Explicit operator clear. The original maintenance child owns preparation,
    official-session reset, retained/canonical installation and input publication.
    The stores commit separately; no partial effect is reported as success. *)
let keeper_clear_body ?judged_keeper ~(config : Workspace.config) args : tool_result =
  match resolve_keeper_name_config ?judged_keeper ~config args with
  | Error err -> tool_result_error ~class_:Tool_result.Workflow_rejection err
  | Ok name ->
    let reason = String.trim (get_string args "reason" "") in
    if String.equal reason "" then
      tool_result_error_data ~class_:Tool_result.Policy_rejection
        (validation_error_data "reason is required for masc_keeper_clear (audit trail)")
    else
    let preserve_system = get_bool args "preserve_system_prompt" false in
    let failure ~class_ ~effect_disposition ~code ~message fields =
      keeper_clear_failure ~class_ ~effect_disposition ~code ~message (("name",`String name)::fields) in
    let before_effect ?(class_=Tool_result.Workflow_rejection) ?(code=Tool_args.Precondition_failed) detail fields =
      failure ~class_ ~effect_disposition:Tool_result.Proven_pre_effect
        ~code ~message:("history not cleared: " ^ detail) fields in
    let after_effect detail =
      failure ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Effect_outcome_unknown
        ~code:Tool_args.Internal_error
        ~message:("the official-client session was cleared, but history/input publication was not confirmed: "
          ^ detail ^ ". Preserve the evidence and run a fresh explicit masc_keeper_clear to reconcile.")
        ["official_client_session_cleared",`Bool true] in
    let not_finished detail fields =
      failure ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Proven_post_effect
        ~code:Tool_args.Internal_error ~message:("the saved messages were cleared, but " ^ detail) fields in
    let still_comes_back causes =
      "text from before can still come into the next turn: " ^ String.concat "; " causes
      ^ ". Remove the cause and run masc_keeper_clear again." in
    (* The restored file does not know of this clear, so it takes one more. *)
    let record_does_not_read path =
      "the session record " ^ path ^ " does not read, so nobody can say where the conversation starts. \
       No saved message, answered chat or call is shown until it reads, and running masc_keeper_clear \
       again does not mend it. Restore the file from a backup and clear once more, or start a Keeper under \
       a new name." in
    let clear_idle () =
      match Keeper_registry.get ~base_path:config.base_path name with
      | None -> before_effect "the Keeper disappeared from the registry" []
      | Some entry ->
        let phase_before = Keeper_state_machine.phase_to_string entry.phase in
        match read_meta_resolved config name with
        | Error detail -> before_effect ~class_:Tool_result.Runtime_failure ~code:Tool_args.Internal_error
            ("Keeper metadata could not be read: " ^ detail) []
        | Ok None -> before_effect "Keeper metadata disappeared after name resolution" []
        | Ok (Some (_,meta)) ->
          match Keeper_owner_registry.begin_history_clear ~base_path:config.base_path ~keeper_name:name with
          | Error error -> before_effect (Keeper_owner_registry.command_error_to_string error) []
          | Ok writer ->
            let authority = Keeper_owner.history_clear_authority writer in
            if not (Keeper_id.Trace_id.equal meta.runtime.trace_id (Keeper_history_clear.trace_id authority)) then
              before_effect "Keeper trace changed before clear admission" []
            else
            let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
            let session = Keeper_context_runtime.create_session ~session_id:trace_id
              ~base_dir:(Keeper_types_profile.session_base_dir config) in
            let path = Keeper_checkpoint_store.agent_core_checkpoint_path
              ~session_dir:session.session_dir ~session_id:trace_id in
            let prepare_refused error =
              let fields = match error with
                | Keeper_history_clear.Canonical_unreadable
                    (Keeper_checkpoint_store.Ref_read_failed (Keeper_checkpoint_store.Newer_version {expected;got})) ->
                  ["checkpoint_version",`Int got;"readable_version",`Int expected]
                | Canonical_unreadable (Keeper_checkpoint_store.Ref_read_failed
                    (Keeper_checkpoint_store.Read_failed {cause;_})) ->
                  ["read_failure",`String (match cause with
                    | Keeper_checkpoint_store.Os_error errno -> "os_error: " ^ Unix.error_message errno
                    | Changed_while_read -> "changed_while_read" | Read_raised -> "read_raised")]
                | Canonical_unreadable (Keeper_checkpoint_store.Ref_not_found
                    | Ref_identity_invalid _ | Ref_session_mismatch _ | Ref_lock_failed _
                    | Ref_read_failed (Not_found | Store_error _ | Parse_error _
                      | Superseded_version _ | Io_error _ | Agent_core_error _ | Objects_invalid _))
                | Invalid_clear _ | Retained_unavailable _
                | Installation_unconfirmed _ | Removal_unconfirmed _ -> [] in
              let class_,code = match error with
                | Keeper_history_clear.Invalid_clear _
                | Canonical_unreadable (Keeper_checkpoint_store.Ref_read_failed (Newer_version _)) ->
                  Tool_result.Workflow_rejection,Tool_args.Precondition_failed
                | Canonical_unreadable (Keeper_checkpoint_store.Ref_not_found
                    | Ref_identity_invalid _ | Ref_session_mismatch _ | Ref_lock_failed _
                    | Ref_read_failed (Not_found | Store_error _ | Parse_error _ | Read_failed _
                      | Superseded_version _ | Io_error _ | Agent_core_error _ | Objects_invalid _))
                | Retained_unavailable _ | Installation_unconfirmed _ | Removal_unconfirmed _ ->
                  Tool_result.Runtime_failure,Tool_args.Internal_error in
              before_effect ~class_ ~code (Keeper_history_clear.error_to_string error) (("checkpoint_path",`String path)::fields) in
            (* No official-session mutation occurs until both owned input and
               canonical state have been checked by this immutable plan. *)
            let change plan =
              match Keeper_official_client_session_store.clear_then ~base_path:config.base_path ~keeper_name:name (fun () ->
                match Keeper_history_clear.execute plan with
                | Error error -> after_effect (Keeper_history_clear.error_to_string error)
                | Ok receipt ->
                  match Keeper_owner_registry.commit_history_clear ~base_path:config.base_path ~keeper_name:name ~writer ~receipt with
                  | Error error -> after_effect (Keeper_owner_registry.command_error_to_string error)
                  | Ok () ->
                    let turn_store_reset =
                      let keepers_dir =
                        Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
                      in
                      Keeper_canonical_turn_store.record_history_reset ~keepers_dir ~keeper_id:name
                      |> Result.map_error Keeper_canonical_turn_store.store_error_to_string in
                    let ended =
                      end_conversation ~base_path:config.base_path ~meta
                        ~history_went:(Result.is_ok turn_store_reset
                          && Keeper_history_clear.nothing_left receipt) in
                    Keeper_context_runtime.dispatch_keeper_phase_event ~config ~keeper_name:name
                      (Keeper_state_machine.Operator_clear_requested {preserve_system;reason});
                    ignore (Keeper_turn_failure_streak.reset ~base_path:config.base_path ~keeper_name:name);
                    let history_fields = match Keeper_history_clear.history receipt with
                      | Emptied {cleared_message_count;kept_message_count=(_ : int);checkpoint_found} ->
                        ["cleared_message_count",`Int cleared_message_count;
                         "checkpoint_found",`Bool checkpoint_found;"preserve_system_prompt",`Bool preserve_system]
                      | Removed {checkpoint_path;undecodable} ->
                        ["checkpoint_found",`Bool true;
                         "undecodable_checkpoint_removed",`Assoc ["checkpoint_path",`String checkpoint_path;
                           "decode_error",`String (Keeper_checkpoint_store.checkpoint_load_error_to_string undecodable)]] in
                    let fields = history_fields @
                      ["phase_before",`String phase_before;
                       "phase_after",`String (match Keeper_registry.get ~base_path:config.base_path name with
                         | Some entry -> Keeper_state_machine.phase_to_string entry.phase | None -> "unknown");
                       "official_client_session_cleared",`Bool true;"reason",`String reason] in
                    let stored_turns = match turn_store_reset with
                      | Ok () -> []
                      | Error detail -> ["stored turns: " ^ detail] in
                    match stored_turns, ended with
                    | [], Ok writers_kept ->
                      Log.Keeper.warn "%s: operator confirmed history and input clear (reason=%s)" name reason;
                      tool_result_ok_data (`Assoc (("name",`String name) :: fields @
                        ["writers_kept",`List (List.map Outside_text_writer.identity_to_json writers_kept)]))
                    | (_ : string) :: _, Ok (_ : Outside_text_writer.identity list) ->
                      not_finished (still_comes_back stored_turns) fields
                    | (_ : string list), Error (Line_not_written rows) ->
                      not_finished
                        (still_comes_back (stored_turns @ ["saved messages, chat and calls: " ^ rows])) fields
                    | [], Error (Does_not_read {path}) -> not_finished (record_does_not_read path) fields
                    | (_ : string) :: _, Error (Does_not_read {path}) ->
                      not_finished (record_does_not_read path ^ " Also, " ^ still_comes_back stored_turns) fields) with
              | Ok result -> result
              | Error detail ->
                failure ~class_:Tool_result.Runtime_failure ~effect_disposition:Tool_result.Effect_outcome_unknown
                  ~code:Tool_args.Internal_error
                  ~message:("history was left untouched, but the official-client session reset was not confirmed: " ^ detail)
                  ["official_client_session_clear",`String "unknown"] in
            (* RFC librarian-call-only-proposes §5.2: the turn log line goes
               before the official-client session clear, the first thing the
               change touches. Read all retained System messages from zero. *)
            let emptied (mark : Keeper_turn_log.mark) = { mark with trace = trace_id; closed_messages = 0 } in
            let line plan : Keeper_turn_log_reset.line =
              match Keeper_history_clear.head_change plan with
              | Empties_history -> Announce { cause = Cleared; after = emptied }
              | Removes_undecodable_head -> Drop { after = emptied; ends_conversation = true } in
            let place : Keeper_turn_log_recorder.place =
              { keepers_dir = Workspace.keepers_runtime_dir config; base_path = config.base_path
              ; keeper_name = name; session_dir = session.session_dir; session_id = trace_id } in
            match Keeper_turn_log_reset.run ~at:(Time_compat.now ())
              ~new_log_id:(Keeper_turn_log.Log_id.fresh ()) place
              ~prepare:(fun () ->
                Keeper_history_clear.prepare ~authority ~session_dir:session.session_dir ~preserve_system)
              ~line ~change with
            | Ok result -> result
            | Error (Path_refused error) -> prepare_refused error
            | Error ((Open_not_closed _ | Line_not_written _ | Line_not_planned) as refusal) ->
              before_effect ~class_:Tool_result.Runtime_failure ~code:Tool_args.Internal_error
                (Keeper_turn_log_reset.refusal_to_string Keeper_history_clear.error_to_string refusal)
                ["checkpoint_path",`String path]
    in
    let result = match Keeper_owner_registry.run_maintenance_if_idle
      ~base_path:config.base_path ~keeper_name:name clear_idle with
    | Ok (`Ran result) -> result
    | Ok (`Busy block) ->
      failure ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect
        ~code:Tool_args.Conflict
        ~message:("history not cleared: " ^ Keeper_turn_slot.autonomous_block_to_string block
          ^ ". Wait for or stop the current turn, then retry the clear.") []
    | Error error ->
      let effect_disposition = match error with
        | Keeper_owner_registry.Command_lookup_failed _ | Command_lifecycle_reserved _ -> Tool_result.Proven_pre_effect
        | Command_rejected _ -> Tool_result.Effect_outcome_unknown in
      failure ~class_:Tool_result.Dependency_unavailable ~effect_disposition ~code:Tool_args.Precondition_failed
        ~message:("history clear was not confirmed: " ^ Keeper_owner_registry.command_error_to_string error) [] in
    Otel_metric_store.inc_counter Keeper_metrics.(to_string OperatorClear)
      ~labels:["keeper",name;"preserve_system",Bool.to_string preserve_system] ();
    result

let handle_keeper_clear ?judged_keeper ctx args : tool_result =
  keeper_clear_body ?judged_keeper ~config:ctx.config args

let dispatch ?invocation_ref ?judged_keeper ?keeper_caller ctx ~name ~args : tool_result option =
  let ctx = resolve_ctx ctx ~name in
  (* Routing reads Tool_name.Keeper_name, so a constructor added there is a
     compile error here rather than a tool that is advertised and answers
     nothing. Unknown names keep returning None. *)
  match Keeper_tool_name.of_string name with
  | None -> None
  | Some keeper_name ->
    (match keeper_name with
    | Keeper_tool_name.Keeper_up -> Some (tool_result_with_tool_name ~tool_name:name (handle_keeper_up ?judged_keeper ctx args))
    | Keeper_tool_name.Keeper_status -> Some (tool_result_with_tool_name ~tool_name:name (handle_keeper_status ?keeper_caller ctx args))
    | Keeper_tool_name.Keeper_delegate ->
        Some
          (tool_result_with_tool_name
             ~tool_name:name
             (Keeper_tool_surface_ops.handle_keeper_delegate
                ?invocation_ref
                ?judged_keeper
                ~submitter:(Keeper_tool_surface_ops.Named_caller ctx.agent_name)
                ctx
                args))
    | Keeper_tool_name.Keeper_msg ->
        Some
          (tool_result_with_tool_name
             ~tool_name:name
             (Keeper_tool_surface_ops.handle_keeper_msg_from_args
                ?judged_keeper
                ~submitter:(Keeper_tool_surface_ops.Named_caller ctx.agent_name)
                ctx
                args))
    | Keeper_tool_name.Keeper_delegate_status ->
        Some
          (tool_result_with_tool_name ~tool_name:name
             (Keeper_tool_surface_ops.keeper_delegate_status_body
                ?judged_keeper ~config:ctx.config ~caller:ctx.agent_name args))
    | Keeper_tool_name.Keeper_delegate_status_many ->
        Some
          (tool_result_with_tool_name ~tool_name:name
             (Keeper_tool_surface_ops.keeper_delegate_status_many_body
                ?keeper_caller ~config:ctx.config ~caller:ctx.agent_name args))
    | Keeper_tool_name.Keeper_delegate_cancel ->
        Some
          (tool_result_with_tool_name ~tool_name:name
             (Keeper_tool_surface_ops.keeper_delegate_cancel_body
                ?judged_keeper ~config:ctx.config ~caller:ctx.agent_name args))
    | Keeper_tool_name.Keeper_delegate_targets ->
        Some
          (tool_result_with_tool_name ~tool_name:name
             (keeper_delegate_targets_body ~config:ctx.config args))
    | Keeper_tool_name.Keeper_down -> Some (tool_result_with_tool_name ~tool_name:name (handle_keeper_down ?judged_keeper ctx args))
    | Keeper_tool_name.Keeper_list -> Some (tool_result_with_tool_name ~tool_name:name (handle_keeper_list ctx args))
    | Keeper_tool_name.Keeper_audit ->
      Some
        (tool_result_with_tool_name
           ~tool_name:name
           (handle_keeper_audit ctx args))
    | Keeper_tool_name.Keeper_reset -> Some (tool_result_with_tool_name ~tool_name:name (handle_keeper_reset ?judged_keeper ctx args))
    | Keeper_tool_name.Keeper_runtime_assign ->
      Some
        (tool_result_with_tool_name
           ~tool_name:name
           (Keeper_runtime_assign.handle
              ~judged_keeper
              ~config:ctx.config
              ~agent_name:ctx.agent_name
              args))
    | Keeper_tool_name.Keeper_clear -> Some (tool_result_with_tool_name ~tool_name:name (handle_keeper_clear ?judged_keeper ctx args))
    | Keeper_tool_name.Keeper_sandbox_start ->
      Some
        (tool_result_with_tool_name
           ~tool_name:name
           (handle_keeper_sandbox_start ?judged_keeper ctx args))
    | Keeper_tool_name.Keeper_sandbox_stop ->
      Some
        (tool_result_with_tool_name
           ~tool_name:name
           (handle_keeper_sandbox_stop ?keeper_caller ctx args))
    )

let dispatch_keeper_msg ~submitted_by ?continuation_channel ctx ~message : tool_result =
  let name = Keeper_tool_name.(to_string Keeper_msg) in
  let ctx = resolve_ctx ctx ~name in
  tool_result_with_tool_name
    ~tool_name:name
    (handle_keeper_msg
       ?continuation_channel
       ~submitter:(Keeper_tool_surface_ops.Named_caller submitted_by)
       ctx
       message)
;;

let dispatch_keeper_msg_stream_admitted
      ~operation_id
      ~admission_token
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?continuation_channel
      ~chat_writer
      ctx
      ~message
      ~input_speaker
      ~input_writers
      ~input_marker
  =
  let name = Keeper_tool_name.(to_string Keeper_msg) in
  let ctx = resolve_ctx ctx ~name in
  let dispatch =
    handle_keeper_msg_stream_admitted
      ~operation_id
      ~admission_token
      ~input_speaker
      ~input_writers
      ~input_marker
      ?on_text_delta
      ?on_event
      ?on_tool_stream_observation
      ?on_tool_result_ready
      ?approval_gate
      ?continuation_channel
      ~chat_writer
      ctx
      message
  in
  Some
    (match dispatch with
     | Keeper_turn.Turn_settled { result; reply_capture } ->
       Keeper_turn.Turn_settled
         { result = tool_result_with_tool_name ~tool_name:name result; reply_capture }
     | Keeper_turn.Turn_failed { result; failure; turn_ref } ->
       Keeper_turn.Turn_failed
         { result = tool_result_with_tool_name ~tool_name:name result
         ; failure
         ; turn_ref
         })

(* ================================================================ *)
(* Tool_spec registration                                           *)
(* ================================================================ *)

exception Keeper_surface_registration_error of Tool_catalog.execution_policy_error

let () =
  Printexc.register_printer (function
    | Keeper_surface_registration_error error ->
      Some (Tool_catalog.execution_policy_error_to_string error)
    | _ -> None)
;;

let register_keeper_surface_schema (s : Masc_domain.tool_schema) =
  let metadata = Tool_catalog.metadata s.name in
  let policy =
    match Tool_catalog.execution_policy_of_metadata ~tool_name:s.name metadata with
    | Ok policy -> policy
    | Error error -> raise (Keeper_surface_registration_error error)
  in
  Tool_spec.register
    (Tool_spec.create
       ~name:s.name
       ~description:s.description
       ~module_tag:Tool_dispatch.Mod_external
       ~input_schema:s.input_schema
       ~handler_binding:Tag_dispatch
       ~is_read_only:policy.is_read_only
       ~mcp_context_required:policy.mcp_context_required
       ~is_idempotent:policy.is_idempotent
       ~visibility:metadata.visibility
       ?reason:metadata.reason
       ~allow_direct_call_when_hidden:metadata.allow_direct_call_when_hidden
       ())
let () =
  List.iter register_keeper_surface_schema schemas

(* Register keeper handlers with [Keeper_dispatch_ref].  Most run
   without the keeper Eio context; [masc_keeper_down],
   [masc_keeper_delegate], [masc_keeper_msg] and [masc_keeper_up] need
   it, and the caller passes it as [?sw] / [?clock]. *)
(* [eio_context_missing] returns a typed "Eio context required" failure
   when masc_keeper_msg / masc_keeper_up etc. are invoked from a path that
   lacks ?sw / ?clock (e.g. AGENT_CORE handler). Production keeper
   dispatch from [Mcp_server_eio_execute] always provides them. *)
let eio_context_missing tool_name =
  Some
    (tool_result_error_data ~class_:Tool_result.Dependency_unavailable
       ~tool_name
       (`Assoc
          [ ( "error"
            , `String
                (Printf.sprintf
                   "%s requires Eio context (sw + clock); call via Mcp_server_eio_execute"
                   tool_name) ) ]))
;;

let () =
  Keeper_dispatch_ref.dispatch
  := fun ~config ~caller:turn_caller ~publication_recovery_provider ?sw ?clock ?proc_mgr ?net ?mcp_session_id:_ ?authorize_external_effect ~name ~args () ->
    let agent_name = Keeper_dispatch_ref.Turn_caller.keeper_name turn_caller in
    let run_external_effect continue =
      match authorize_external_effect with
      | None -> continue ()
      | Some authorize -> authorize ~operation:name ~input:args ~continue
    in
    let with_eio_context continue =
      match sw, clock with
      | Some sw, Some clock ->
        let ctx : _ Keeper_types_profile.context =
          { config
          ; agent_name
          ; sw
          ; clock
          ; proc_mgr
          ; net
          ; publication_recovery_provider
          }
        in
        continue ctx
      | _ -> eio_context_missing name
    in
    (* Enforce RFC keeper-events-reach-their-readers D7 layer 9c before any
       handler or external-effect hook runs. *)
    let dispatch_with_keeper ~judged_keeper =
      (* Same vocabulary as [dispatch]; this path is the one that has the Eio
         context. Both read Tool_name.Keeper_name, so a constructor cannot be
         handled on one path and silently dropped on the other. *)
      match Keeper_tool_name.of_string name with
      | None -> None
      | Some keeper_name ->
        (match keeper_name with
        | Keeper_tool_name.Keeper_list ->
          Some (tool_result_with_tool_name ~tool_name:name (keeper_list_body ~config args))
        | Keeper_tool_name.Keeper_delegate_status ->
          Some
            (tool_result_with_tool_name
               ~tool_name:name
               (Keeper_tool_surface_ops.keeper_delegate_status_body
                  ?judged_keeper
                  ~config
                  ~caller:agent_name
                  args))
        | Keeper_tool_name.Keeper_delegate_status_many ->
          Some
            (tool_result_with_tool_name
               ~tool_name:name
               (Keeper_tool_surface_ops.keeper_delegate_status_many_body
                  ~keeper_caller:(Keeper_dispatch_ref.Turn_caller.access_caller turn_caller)
                  ~config
                  ~caller:agent_name
                  args))
        | Keeper_tool_name.Keeper_delegate_cancel ->
          Some
            (tool_result_with_tool_name
               ~tool_name:name
               (Keeper_tool_surface_ops.keeper_delegate_cancel_body
                  ?judged_keeper
                  ~config
                  ~caller:agent_name
                  args))
        | Keeper_tool_name.Keeper_delegate_targets ->
          Some
            (tool_result_with_tool_name
               ~tool_name:name
               (keeper_delegate_targets_body ~config args))
        | Keeper_tool_name.Keeper_clear ->
          run_external_effect (fun () ->
            Some (tool_result_with_tool_name ~tool_name:name (keeper_clear_body ?judged_keeper ~config args)))
        | Keeper_tool_name.Keeper_reset ->
          Some (tool_result_with_tool_name ~tool_name:name (keeper_reset_body ?judged_keeper ~config args))
        (* MCP clients only: an operator Keeper's turn passes Operator_admin on
           every operator Keeper, so a turn could move any of them onto another
           paid account. Its descriptor is Operator_only, so the model is never
           offered it; a turn that names it anyway is refused before anything is
           read. *)
        | Keeper_tool_name.Keeper_runtime_assign ->
          Some
            (tool_result_error_data
               ~tool_name:name
               ~effect_disposition:Tool_result.Proven_pre_effect
               ~class_:Tool_result.Policy_rejection
               (`Assoc
                  [ ( "error"
                    , `String
                        "masc_keeper_runtime_assign is for an operator's MCP client; a \
                         Keeper turn cannot change runtime assignments" )
                  ]))
        | Keeper_tool_name.Keeper_audit ->
          Some
            (tool_result_with_tool_name
               ~tool_name:name
               (Keeper_tool_keeper_audit.handle ~config args))
        | Keeper_tool_name.Keeper_status ->
          Some
            (tool_result_with_tool_name
               ~tool_name:name
               (Keeper_tool_surface_ops.keeper_status_body
                  ~keeper_caller:(Keeper_dispatch_ref.Turn_caller.access_caller turn_caller)
                  ~config ~agent_name args))
        | Keeper_tool_name.Keeper_sandbox_start ->
          run_external_effect (fun () ->
            Some
              (tool_result_with_tool_name
                 ~tool_name:name
                 (keeper_sandbox_start_body ?judged_keeper ~config args)))
        | Keeper_tool_name.Keeper_sandbox_stop ->
          run_external_effect (fun () ->
            Some
              (tool_result_with_tool_name
                 ~tool_name:name
                 (keeper_sandbox_stop_body
                    ~keeper_caller:(Keeper_dispatch_ref.Turn_caller.access_caller turn_caller)
                    ~config args)))
        | Keeper_tool_name.Keeper_down ->
          with_eio_context (fun ctx ->
             run_external_effect (fun () ->
               Keeper_tool_surface_ops.invalidate_keeper_list_cache ();
               Some
                 (tool_result_with_tool_name
                    ~tool_name:name
                    (Keeper_turn_lifecycle.handle_keeper_down ?judged_keeper ctx args))))
        | Keeper_tool_name.Keeper_delegate ->
          with_eio_context (fun ctx ->
            Some
              (Keeper_tool_surface_ops.handle_keeper_delegate
                 ?judged_keeper
                 ~submitter:(Keeper_tool_surface_ops.Own_turn turn_caller)
                 ctx
                 args))
        | Keeper_tool_name.Keeper_msg ->
          with_eio_context (fun ctx ->
            Some
              (tool_result_with_tool_name
                 ~tool_name:name
                 (Keeper_tool_surface_ops.handle_keeper_msg_from_args
                    ?judged_keeper
                    ~submitter:(Keeper_tool_surface_ops.Own_turn turn_caller)
                    ctx
                    args)))
        | Keeper_tool_name.Keeper_up ->
          (match sw, clock with
           | Some sw, Some clock ->
             Some
               (Keeper_tool_surface_ops.keeper_up_body
                  ?judged_keeper
                  ~config
                  ~agent_name
                  ~sw
                  ~clock
                  ~publication_recovery_provider
                  ?proc_mgr
                  ?net
                  args)
           | _ -> eio_context_missing Keeper_tool_name.(to_string Keeper_up))
        )
    in
    match
      Keeper_tool_access.judge_tool_call
        ~config
        ~caller:(Keeper_dispatch_ref.Turn_caller.access_caller turn_caller)
        ~tool_name:name
        ~start_time:(Tool_timing.start ())
        ~args
    with
    | Keeper_tool_access.Refused refusal -> Some refusal
    | Keeper_tool_access.Judged_keeper k -> dispatch_with_keeper ~judged_keeper:(Some k)
    | Keeper_tool_access.No_keeper_named | Keeper_tool_access.Judged_timeline _ ->
      dispatch_with_keeper ~judged_keeper:None
;;
