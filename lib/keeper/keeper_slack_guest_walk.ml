module Conversation = Keeper_slack_guest_conversation
module Parts = Keeper_slack_guest_walk_parts

type answer = string

type refusal =
  | Native_tools_cannot_be_disabled of { runtime_id : string }
  | Guest_sessions_in_server_home
  | Account_refused of Keeper_account_refusal.t

type account_undecided =
  | Zone_uncertain
  | Log_not_bootstrapped

type failure =
  | Walk_base_refused of string
  | Walk_base_unmade of
      { path : string
      ; detail : string
      }
  | Guest_prompt_unavailable of string
  | Conversation_unreadable of Conversation.error
  | Size_refused of Agent_core.Error.t
  | Runtime_refused of refusal
  | Account_busy of { account_id : string }
  | Account_undecided of account_undecided
  | Blank_answer
  | Walk_failed of Agent_core.Error.t

type eviction_failure =
  | Close_raised of string
  | Child_not_reaped
  | Host_folders_left of Runtime_acp_client.folder_left * Runtime_acp_client.folder_left list

type cleanup_failure =
  | Walk_base_unresolved of Parts.removal_error
  | Eviction_failed of eviction_failure
  | Config_folders_left of Parts.removal_error * Parts.removal_error list
  | Walk_base_left of
      { path : string
      ; detail : string
      }

type outcome =
  { result : (answer, failure) result
  ; stopped_at : Conversation.bad_row option
  ; cleanup : (unit, cleanup_failure) result
  }

type sweep_error =
  | Walk_bases_unlisted of string
  | Leftover_left of
      { walk_base : string
      ; failure : cleanup_failure
      }

let refusal_to_string = function
  | Native_tools_cannot_be_disabled { runtime_id } ->
    Printf.sprintf "runtime %s cannot run without its own tools" runtime_id
  | Guest_sessions_in_server_home ->
    Keeper_official_client_session_refusal.(to_string Guest_sessions_in_server_home)
  | Account_refused refusal -> Keeper_account_refusal.to_string refusal
;;

let account_undecided_to_string = function
  | Zone_uncertain -> Keeper_account_refusal.(to_string Authorization_zone_uncertain)
  | Log_not_bootstrapped -> Keeper_account_refusal.(to_string Authorization_not_bootstrapped)
;;

let failure_to_string = function
  | Walk_base_refused detail -> "walk base refused: " ^ detail
  | Walk_base_unmade { path; detail } -> Printf.sprintf "walk base %s not made: %s" path detail
  | Guest_prompt_unavailable detail -> "guest prompt unavailable: " ^ detail
  | Conversation_unreadable error -> "conversation unreadable: " ^ Conversation.error_to_string error
  | Size_refused error -> "input too large: " ^ Agent_core.Error.to_string error
  | Runtime_refused refusal -> "runtime refused: " ^ refusal_to_string refusal
  | Account_busy { account_id } -> "account busy: " ^ account_id
  | Account_undecided undecided -> "account undecided: " ^ account_undecided_to_string undecided
  | Blank_answer -> "the answer was blank"
  | Walk_failed error -> Agent_core.Error.to_string error
;;

let cleanup_failure_to_string = function
  | Walk_base_unresolved error ->
    "walk base not resolved, so nothing was removed: " ^ Parts.removal_error_to_string error
  | Eviction_failed (Close_raised detail) -> "ACP host eviction failed: " ^ detail
  | Eviction_failed Child_not_reaped ->
    "an ACP host of the walk has not ended: its child was not reaped"
  | Eviction_failed (Host_folders_left (first, rest)) ->
    "ACP host folders left: "
    ^ String.concat "; " (List.map Runtime_acp_client.folder_left_to_string (first :: rest))
  | Config_folders_left (first, rest) ->
    "config folders left: "
    ^ String.concat "; " (List.map Parts.removal_error_to_string (first :: rest))
  | Walk_base_left { path; detail } -> Printf.sprintf "walk base %s left: %s" path detail
;;

let sweep_error_to_string = function
  | Walk_bases_unlisted detail -> "walk bases not listed: " ^ detail
  | Leftover_left { walk_base; failure } ->
    Printf.sprintf "%s: %s" walk_base (cleanup_failure_to_string failure)
;;

let unix_failure error operation path =
  Printf.sprintf "%s %s: %s" operation path (Unix.error_message error)
;;

(* The folders above the walk base are made [0o700] where missing. One that
   exists may be a link to a folder, as the rest of a Keeper's folders may.
   The walk base itself must be new: a base that exists may still be
   another walk's. *)
let make_walk_base (walk_base : Parts.walk_base) =
  let walk_base = (walk_base :> string) in
  let unmade path detail = Error (Walk_base_unmade { path; detail }) in
  let rec ensure_directory path =
    match Unix.stat path with
    | { Unix.st_kind = Unix.S_DIR; _ } -> Ok ()
    | { Unix.st_kind = Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
      ; _
      } -> unmade path "not a directory"
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      Result.bind (ensure_directory (Filename.dirname path)) (fun () ->
        match Unix.mkdir path 0o700 with
        | () -> Ok ()
        | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ensure_directory path
        | exception Unix.Unix_error (error, operation, _) ->
          unmade path (unix_failure error operation path))
    | exception Unix.Unix_error (error, operation, _) ->
      unmade path (unix_failure error operation path)
  in
  Systhread_host.run ~label:"slack-guest-walk-base" (fun () ->
    Result.bind (ensure_directory (Filename.dirname walk_base)) (fun () ->
      match Unix.mkdir walk_base 0o700 with
      | () -> Ok ()
      | exception Unix.Unix_error (error, operation, _) ->
        unmade walk_base (unix_failure error operation walk_base)))
;;

let remove_walk_base resolved =
  let path = Parts.canonical_walk_base resolved in
  match Fs_compat.remove_tree path with
  | () -> Ok ()
  | exception Unix.Unix_error (error, operation, failed) ->
    Error (Walk_base_left { path; detail = unix_failure error operation failed })
  | exception Sys_error detail -> Error (Walk_base_left { path; detail })
;;

(* Config folders first, so a base left behind still names them for
   {!sweep_leftovers}. *)
let remove_walk_files ~config_dir resolved =
  match Parts.remove_config_folders ~config_dir resolved with
  | Error (first, rest) -> Error (Config_folders_left (first, rest))
  | Ok () -> remove_walk_base resolved
;;

(* The ACP pool closes a host with its own errors as exceptions, the first
   one raised again after every close ran. A host that did not close, or
   whose child was not reaped, may still write in the config folders, so
   nothing is removed after it. A host whose own folders stayed is a
   failure too, and the walk's files stay with it, as after every eviction
   failure. *)
let evicted evict =
  match evict () with
  | Runtime_acp_client.Closed -> Ok ()
  | Runtime_acp_client.Child_not_reaped -> Error (Eviction_failed Child_not_reaped)
  | Runtime_acp_client.Host_folders_left (first, rest) ->
    Error (Eviction_failed (Host_folders_left (first, rest)))
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Error (Eviction_failed (Close_raised (Printexc.to_string exn)))
;;

let clean_up_with ~evict ~config_dir resolved =
  Eio.Cancel.protect (fun () ->
    Result.bind (evicted evict) (fun () -> remove_walk_files ~config_dir resolved))
;;

let clean_up ~config_dir ~keeper_name resolved =
  clean_up_with
    ~evict:(fun () -> Keeper_acp_runtime.evict_keeper ~keeper_name)
    ~config_dir
    resolved
;;

(* The account check could not decide yet: the next layer writes the
   message back as released, so it is tried again, not refused. *)
let account_failure error =
  match Keeper_account_refusal.of_core_error error with
  | Some Keeper_account_refusal.Authorization_zone_uncertain -> Account_undecided Zone_uncertain
  | Some Keeper_account_refusal.Authorization_not_bootstrapped ->
    Account_undecided Log_not_bootstrapped
  | Some
      (( Keeper_account_refusal.Access_not_published
       | Keeper_account_refusal.Operator_turn_refused
       | Keeper_account_refusal.Channel_not_allowed
       | Keeper_account_refusal.Caller_not_authorized
       | Keeper_account_refusal.Pat_expired
       | Keeper_account_refusal.Pat_scope_not_explicit
       | Keeper_account_refusal.Scope_or_grant_refused
       | Keeper_account_refusal.Owner_inactive
       | Keeper_account_refusal.Provider_account_unavailable
       | Keeper_account_refusal.Runtime_reassigned
       | Keeper_account_refusal.Unknown_keeper
       | Keeper_account_refusal.Account_home_unresolved
       | Keeper_account_refusal.Account_home_invalid
       | Keeper_account_refusal.Key_unusable _
       | Keeper_account_refusal.Host_account_refused ) as refusal) ->
    Runtime_refused (Account_refused refusal)
  | None -> Walk_failed error
;;

let session_failure error =
  match Keeper_official_client_session_refusal.of_core_error error with
  | Some Keeper_official_client_session_refusal.Guest_sessions_in_server_home ->
    Runtime_refused Guest_sessions_in_server_home
  | Some
      ( Keeper_official_client_session_refusal.Gate_continuation_unresumable
      | Keeper_official_client_session_refusal.Gate_context_frontier_missing
      | Keeper_official_client_session_refusal.Gate_canonical_context_changed
      | Keeper_official_client_session_refusal.Claim_held_by_this_process
      | Keeper_official_client_session_refusal.Task_reference_unsupported
      | Keeper_official_client_session_refusal.Task_reference_unbound
      | Keeper_official_client_session_refusal.Continuation_on_other_runtime )
  | None -> account_failure error
;;

let failure_of_error error =
  if Keeper_context_overflow.is_size_refusal error
  then Size_refused error
  else (
    match Keeper_provider_refusal.of_core_error error with
    | Some (Keeper_provider_refusal.Account_busy { account_id; provider = _ }) ->
      Account_busy { account_id }
    | Some (Keeper_provider_refusal.Key_refused _ | Keeper_provider_refusal.Spawn_refused _)
    | None ->
      (match Keeper_required_tools.of_core_error error with
       | Some { runtime_id; reason = Native_tools_cannot_be_disabled } ->
         Runtime_refused (Native_tools_cannot_be_disabled { runtime_id })
       | Some
           { runtime_id = _
           ; reason = Model_tools_disabled | Binding_tools_unsupported | No_tools_supplied
           }
       | None -> session_failure error))
;;

let answer_of_response response =
  let text = Agent_core.Types.visible_text_of_response response in
  match String.trim text with
  | "" -> Error Blank_answer
  | _ -> Ok text
;;

let walk ~base_path ~host ~runtime_id ~persona ~key ~guest ~keeper_name resolved =
  match Parts.load_guest_prompt () with
  | Error detail -> Error (Guest_prompt_unavailable detail), None
  | Ok guest_prompt ->
    (match
       Conversation.recent
         ~base_path
         key
         ~max_exchanges:(Env_config_keeper.KeeperSlackGuests.history_exchanges ())
         ~max_bytes:(Env_config_keeper.KeeperSlackGuests.history_bytes ())
     with
     | Error error -> Error (Conversation_unreadable error), None
     | Ok { Conversation.exchanges; stopped_at } ->
       let walk_base = Parts.canonical_walk_base resolved in
       let result =
         Eio.Switch.run ~name:"slack-guest-walk" (fun sw ->
           Keeper_turn_driver.run_named
             ~runtime_id
             ~keeper_name
             ~walk_owner:(Keeper_turn_driver.Guest_walk host)
             ~base_path:walk_base
             ~media_store:(Tool_blob_media_store.of_base_path ~base_path:walk_base)
             ~goal:guest.Conversation.text
             ~input_source:Keeper_request_source.(Sessionless Slack_guest)
             ~system_prompt:(Parts.system_prompt ~guest_prompt ~persona)
             ~agent_core_tools:[]
             ~required_native_posture:Runtime_native_tools.Native_none
             ~initial_messages:(Parts.initial_messages exchanges)
             ~raw_trace:None
             ~sw
             ())
       in
       ( (match result with
          | Ok named -> answer_of_response named.Keeper_turn_driver.run_result.response
          | Error error -> Error (failure_of_error error))
       , stopped_at ))
;;

(* On an exception the walk's own exception and backtrace are raised again,
   whatever the clean-up did: a clean-up failure, returned or raised, is
   logged. *)
let run_on ~base_path ~config_dir ~host ~runtime_id ~persona ~key ~guest ~walk_id resolved =
  let keeper_name = Parts.throwaway_keeper_name (Parts.resolved_walk_base resolved) in
  match walk ~base_path ~host ~runtime_id ~persona ~key ~guest ~keeper_name resolved with
  | result, stopped_at ->
    { result; stopped_at; cleanup = clean_up ~config_dir ~keeper_name resolved }
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    let left detail =
      Log.Keeper.error
        "slack guest walk %s of %s ended by an exception left %s"
        walk_id
        keeper_name
        detail
    in
    (match clean_up ~config_dir ~keeper_name resolved with
     | Ok () -> ()
     | Error failure -> left (cleanup_failure_to_string failure)
     | exception cleanup_exn ->
       left ("its clean-up raised " ^ Printexc.to_string cleanup_exn));
    Printexc.raise_with_backtrace exn backtrace
;;

let run ~base_path ~config_dir ~host ~runtime_id ~persona ~key ~guest ~walk_id =
  let nothing_made result = { result = Error result; stopped_at = None; cleanup = Ok () } in
  match
    Parts.guest_walk_base
      ~base_path
      ~keeper_name:key.Conversation.engine_name
      ~walk_id
  with
  | Error detail -> nothing_made (Walk_base_refused detail)
  | Ok walk_base ->
    (match make_walk_base walk_base with
     | Error failure -> nothing_made failure
     | Ok () ->
       (match Parts.resolve_walk_base walk_base with
        | Error error ->
          (* The path the walk made no longer reads as its base, so nothing
             there is removed; the sweep refuses it the same way. *)
          { result =
              Error
                (Walk_base_unmade
                   { path = (walk_base :> string)
                   ; detail = Parts.removal_error_to_string error
                   })
          ; stopped_at = None
          ; cleanup = Error (Walk_base_unresolved error)
          }
        | Ok resolved ->
          run_on ~base_path ~config_dir ~host ~runtime_id ~persona ~key ~guest ~walk_id resolved))
;;

let sweep_leftovers ~base_path ~keeper_name ~config_dir =
  match Parts.leftover_walk_bases ~base_path ~keeper_name with
  | Error detail -> Error (Walk_bases_unlisted detail, [])
  | Ok walk_bases ->
    let failures =
      List.filter_map
        (fun walk_base ->
           let removed =
             match Parts.resolve_walk_base walk_base with
             | Error error -> Error (Walk_base_unresolved error)
             | Ok resolved -> remove_walk_files ~config_dir resolved
           in
           match removed with
           | Ok () -> None
           | Error failure ->
             Some (Leftover_left { walk_base = (walk_base :> string); failure }))
        walk_bases
    in
    (match failures with
     | [] -> Ok ()
     | first :: rest -> Error (first, rest))
;;

module For_testing = struct
  let clean_up = clean_up_with
  let failure_of_error = failure_of_error
end
