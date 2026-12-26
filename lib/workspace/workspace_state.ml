(** Workspace State - Workspace state I/O and sequence.

    After responsibility split (Epic #7261 Step 5), this module retains:
    - State read/write/update with file locking
    - Sequence counter (next_seq)
    - State observation and recovery (observe_state, update_state)
    - Shared string utilities (String_util.option_trim, normalized_string_list)

    Extracted owner modules:
    - Workspace_bootstrap: default_workspace_state, reconcile_message_seq
    - Workspace_identity: generate_session_id, get_hostname, get_tty, resolve_agent_name
    - Workspace_task_id: archive management, next_task_number
    - Workspace_backlog: read_backlog, write_backlog
    - Workspace_broadcast: broadcast, emit_message_activity *)

open Masc_domain
open Workspace_utils

(* ============================================ *)
(* Shared String Utilities                      *)
(* ============================================ *)

let normalized_string_list values =
  let module String_set = Set.Make (String) in
  let _seen, rev_acc =
    List.fold_left
      (fun (seen, acc) raw ->
         match String_util.trim_nonempty raw with
         | None -> seen, acc
         | Some value ->
           if String_set.mem value seen
           then seen, acc
           else String_set.add value seen, value :: acc)
      (String_set.empty, [])
      values
  in
  List.rev rev_acc

(* ============================================ *)
(* State Recovery                               *)
(* ============================================ *)

let recover_active_agent_name = function
  | `String name -> String_util.trim_nonempty name
  | _ -> None

let recover_members ~default json =
  match Safe_ops.json_list_opt "active_agents" json with
  | Some agents -> List.filter_map recover_active_agent_name agents
  | None -> default

let recover_started_at ~default json =
  String_util.option_trim (Safe_ops.json_string_opt "started_at" json)
  |> Option.value ~default

let recover_workspace_state ~defaults json =
  {
    protocol_version =
      String_util.option_trim (Safe_ops.json_string_opt "protocol_version" json)
      |> Option.value ~default:defaults.protocol_version;
    project =
      String_util.option_trim (Safe_ops.json_string_opt "project" json)
      |> Option.value ~default:defaults.project;
    started_at = recover_started_at ~default:defaults.started_at json;
    (* Another invalid field can force recovery even with a readable
       counter. Preserve its high-water mark and every filed number. *)
    message_seq = Workspace_state_document.recover_sequence ~floor:defaults.message_seq json;
    active_agents = recover_members ~default:defaults.active_agents json;
  }

(* ============================================ *)
(* State Observation (read only)                *)
(* ============================================ *)

type state_read_fault =
  | State_document_fault of json_doc_error
  | State_schema_fault of
      { reason : string
      ; document : Yojson.Safe.t
      }

type state_observation =
  | State_absent of workspace_state
  | State_decoded of workspace_state
  | State_recovered of
      { state : workspace_state
      ; fault : state_read_fault
      }

let state_read_fault_to_string = function
  | State_document_fault error -> json_doc_error_to_string error
  | State_schema_fault { reason; document = _ } -> "schema mismatch: " ^ reason

let state_of_observation = function
  | State_absent state | State_decoded state | State_recovered { state; fault = _ } ->
    state

let state_observation_to_yojson = function
  | State_absent _ -> `Assoc [ "outcome", `String "absent" ]
  | State_decoded _ -> `Assoc [ "outcome", `String "decoded" ]
  | State_recovered { state = _; fault } ->
    `Assoc
      [ "outcome", `String "recovered"
      ; "fault", `String (state_read_fault_to_string fault)
      ]

(* Cache and decode the stored document before choosing what to recover.
   Membership does not need the message counter. Only a reader of the full
   state may have to enumerate message files to reconstruct it. *)
let decode_document = function
  | Ok None -> Ok None
  | Ok (Some document) ->
    (match Workspace_state_document.decode document with
     | Ok state -> Ok (Some state)
     | Error reason -> Error (State_schema_fault { reason; document }))
  | Error error -> Error (State_document_fault error)

let full_state ~defaults = function
  | Ok None -> State_absent (defaults ())
  | Ok (Some state) -> State_decoded state
  | Error (State_schema_fault { document; _ } as fault) ->
      State_recovered { state = recover_workspace_state ~defaults:(defaults ()) document; fault }
  | Error (State_document_fault _ as fault) ->
      State_recovered { state = defaults (); fault }

let decoded_states : workspace_state File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:64 ()

let read_document_uncached config =
  decode_document (read_json_doc config (state_path config))

let full_state_for config =
  full_state ~defaults:(fun () -> Workspace_bootstrap.default_workspace_state config)

let observe_state_uncached config = full_state_for config (read_document_uncached config)

(* [state.json] is what [is_initialized] reads, so a read never creates it:
   a workspace without one gets the declared default, unwritten. A document
   that is there but does not decode is not rewritten either: the caller gets
   the recovered value together with the fault. *)
let read_document config =
  match config.backend with
  | Memory _ -> read_document_uncached config
  | FileSystem _ ->
    (match
       File_version_cache.Strict.load_lstat_regular decoded_states (state_path config)
         ~decode:(fun () ->
           match read_document_uncached config with
           | Ok (Some state) -> Ok state
           | (Ok None | Error _) as unkept -> Error unkept)
     with
     | Ok state -> Ok (Some state)
     | Error unkept -> unkept)

let observe_state config = full_state_for config (read_document config)

type membership =
  { members : string list
  ; workspace_started_at : string
  ; recovered : bool
  }

let observe_membership config =
  match read_document config with
  | Ok None -> None
  | Ok (Some state) ->
      Some { members = state.active_agents; workspace_started_at = state.started_at; recovered = false }
  | Error (State_schema_fault { document; _ }) ->
      Some { members = recover_members ~default:[] document
           ; workspace_started_at = recover_started_at ~default:(now_iso ()) document
           ; recovered = true }
  | Error (State_document_fault _) ->
      Some { members = []; workspace_started_at = now_iso (); recovered = true }

let read_state config =
  match observe_state config with
  | State_absent state | State_decoded state -> state
  | State_recovered { state; fault } ->
    Log.Misc.warn
      "read_state: state.json did not decode (%s); answering with recovered values"
      (state_read_fault_to_string fault);
    state

(* ============================================ *)
(* State Write / Update                         *)
(* ============================================ *)

let write_state config state =
  let path = state_path config in
  let json = workspace_state_to_yojson state in
  Workspace_state_document.commit config path json;
  File_version_cache.Strict.forget decoded_states path

let raw_snippet_max_bytes = 500

(* The one place an undecodable document is about to be replaced, so the one
   place its bytes are worth logging. *)
let state_to_overwrite = function
  | State_absent state | State_decoded state -> state
  | State_recovered { state; fault } ->
    let raw_snippet =
      match fault with
      | State_document_fault (Json_doc_unreadable detail) ->
        (* The original document can contain a higher counter and members
           that no surviving message can reconstruct. *)
        raise (Sys_error ("workspace state is unreadable: " ^ detail))
      | State_document_fault (Json_doc_unparsable _ | Json_doc_blank) -> ""
      | State_schema_fault { reason = _; document } ->
        Workspace_state_document.require_writable document;
        let s = Yojson.Safe.to_string document in
        if String.length s <= raw_snippet_max_bytes
        then s
        else
          String_util.utf8_prefix ~max_bytes:raw_snippet_max_bytes s ^ "...(truncated)"
    in
    Log.Misc.warn
      "workspace state: state.json did not decode (%s), raw=%s — replacing it with \
       recovered values"
      (state_read_fault_to_string fault)
      raw_snippet;
    state

let update_state config f =
  match with_file_lock_r config (state_path config) (fun () ->
    let state = state_to_overwrite (observe_state_uncached config) in
    let new_state = f state in
    write_state config new_state;
    new_state) with
  | Ok state -> state
  | Error error -> raise (Sys_error (Masc_domain.masc_error_to_string error))

(* ============================================ *)
(* Sequence Numbers                             *)
(* ============================================ *)

let next_seq config =
  let state = update_state config (fun s ->
    if s.message_seq = max_int then raise (Sys_error "workspace message sequence exhausted");
    { s with message_seq = s.message_seq + 1 }) in
  state.message_seq

(* Broadcast moved to Workspace_broadcast (exported via Workspace aggregator).
   Cannot re-export here — broadcast depends on next_seq, which would
   create a circular dep workspace_state <-> workspace_broadcast. *)
