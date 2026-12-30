(* What an official-client turn left in the history files of its trace (RFC
   librarian-lifecycle §10-3). See the interface for the contract. *)

module W = Keeper_memory_os_types
module H = Keeper_context_core_history

open Result.Syntax

type observed_message =
  { turn_ref : Ids.Turn_ref.t
  ; recorded_at : float
  ; source : string option
  ; message : Agent_core.Types.message
  }

type fragment =
  | Message of observed_message
  | Tool_observation of
      { turn_ref : Ids.Turn_ref.t
      ; recorded_at : float
      ; observation : Keeper_librarian.tool_observation
      }

let fragment_turn_ref = function
  | Message { turn_ref; _ } | Tool_observation { turn_ref; _ } -> turn_ref
;;

type line =
  | Fragment of fragment
  | Untagged

type read_error =
  | Not_json of string
  | Malformed of W.wire_error
  | Message_rejected of string

let read_error_to_string = function
  | Not_json message -> "history line is not valid JSON: " ^ message
  | Malformed error -> "history line rejected: " ^ W.wire_error_to_string error
  | Message_rejected detail -> "history line's message rejected: " ^ detail
;;

type file =
  | Main
  | Internal

let path ~session_dir = function
  | Main -> H.main_history_path ~session_dir
  | Internal -> H.internal_history_path ~session_dir
;;

(* The keys a message line may carry: the writer's own three, the routing
   source, and the message's fields. *)
let message_line_required = [ H.key_ts_unix; H.key_turn_ref; H.key_kind; "role"; "origin"; "content_blocks" ]
let message_line_optional = [ H.key_source; "name"; "tool_call_id"; "metadata" ]
let tool_observation_fields =
  [ H.key_ts_unix; H.key_turn_ref; H.key_kind; H.key_tool_name; H.key_outcome ]
;;

(* Required keys all present, and no key outside required and optional. The
   exact-fields check of the wire module cannot say "optional", so the
   mismatch is built the same way it would. *)
let message_field_names_result assoc =
  let names = List.map fst assoc in
  let missing = List.filter (fun name -> not (List.mem name names)) message_line_required in
  let unexpected =
    List.filter
      (fun name ->
         not (List.mem name message_line_required || List.mem name message_line_optional))
      names
  in
  if missing = [] && unexpected = []
  then Ok ()
  else W.wire_here (W.Field_set_mismatch { missing; unexpected })
;;

let turn_ref_field assoc =
  let* text = W.wire_string_field H.key_turn_ref assoc in
  match Ids.Turn_ref.of_string text with
  | Some turn_ref -> Ok turn_ref
  | None -> W.wire_fail [ W.Wire_field H.key_turn_ref ] (W.Not_a_turn_ref text)
;;

let outcome_of_token token =
  if String.equal token (Tool_result.string_of_tool_call_outcome Tool_result.Ok)
  then Ok Keeper_librarian.Succeeded
  else if String.equal token (Tool_result.string_of_tool_call_outcome Tool_result.Error)
  then Ok Keeper_librarian.Failed
  else if String.equal token (Tool_result.string_of_tool_call_outcome Tool_result.Unknown)
  then Ok Keeper_librarian.Unknown
  else W.wire_fail [ W.Wire_field H.key_outcome ] (W.Unknown_token token)
;;

let decode_tagged ~turn_ref json assoc : (fragment, read_error) result =
  let wire result = Result.map_error (fun error -> Malformed error) result in
  let* kind = wire (W.wire_string_field H.key_kind assoc) in
  let* recorded_at = wire (W.wire_number_field H.key_ts_unix assoc) in
  if String.equal kind H.kind_message
  then (
    let* () = wire (message_field_names_result assoc) in
    let* source =
      match List.assoc_opt H.key_source assoc with
      | None -> Ok None
      | Some _ -> wire (Result.map Option.some (W.wire_string_field H.key_source assoc))
    in
    match Keeper_context_core.message_of_json json with
    | message -> Ok (Message { turn_ref; recorded_at; source; message })
    | exception Invalid_argument detail -> Error (Message_rejected detail)
    | exception Failure detail -> Error (Message_rejected detail)
    | exception Yojson.Safe.Util.Type_error (detail, _) -> Error (Message_rejected detail))
  else if String.equal kind H.kind_tool_observation
  then (
    let* tool_name = wire (W.wire_string_field H.key_tool_name assoc) in
    let command = Keeper_command_result.of_evidence ~tool:tool_name (Some json) in
    let fields =
      match command with
      | Some _ when List.mem_assoc Keeper_command_result.key assoc ->
        Keeper_command_result.key :: tool_observation_fields
      | None | Some _ -> tool_observation_fields
    in
    let* () = wire (W.exact_field_names_result fields assoc) in
    let* token = wire (W.wire_string_field H.key_outcome assoc) in
    let* outcome = wire (outcome_of_token token) in
    (* Older accepted calls cannot prove a child exit. A deferred or
       refused call without command evidence need not have started at all. *)
    let command_result =
      match outcome with
      | Keeper_librarian.Succeeded -> command
      | Keeper_librarian.Failed | Keeper_librarian.Unknown -> Keeper_command_result.observed command
    in
    let observation = { Keeper_librarian.tool_name; outcome; command_result } in
    Ok (Tool_observation { turn_ref; recorded_at; observation }))
  else wire (W.wire_fail [ W.Wire_field H.key_kind ] (W.Unknown_token kind))
;;

let decode_json : Yojson.Safe.t -> (line, read_error) result = function
  | `Assoc assoc as json ->
    if not (List.mem_assoc H.key_turn_ref assoc)
    then Ok Untagged
    else (
      match turn_ref_field assoc with
      | Error error -> Error (Malformed error)
      | Ok turn_ref -> Result.map (fun fragment -> Fragment fragment) (decode_tagged ~turn_ref json assoc))
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Result.map_error (fun error -> Malformed error) (W.wire_here W.Expected_object)
;;

let decode_line text =
  match Yojson.Safe.from_string text with
  | json -> decode_json json
  | exception Yojson.Json_error message -> Error (Not_json message)
;;

(* [read] goes on to the end, so its scan has no value to stop with. *)
type never = |

(* How many lines one locked read takes. No append waits for it: a Keeper's
   history files are written by its own turns, which read them between their
   writes. A read waits for its turn at the file host far longer than it
   reads, so the lines a turn's start needs should come in one. *)
let rows_per_read = 4096

let read ~session_dir ~from file =
  let path = path ~session_dir file in
  let unread detail = Error (Printf.sprintf "history store unreadable path=%s: %s" path detail) in
  match
    Private_jsonl_scan.fold_from_decoded path ~from ~rows_per_read
      ~decode:(fun ~at row -> at, decode_line row)
      ~init:[]
      ~f:(fun lines_rev line ->
        (Continue (line :: lines_rev) : (_, never) Private_jsonl_scan.step))
  with
  | Ok (Reached_end lines_rev) -> Ok (List.rev lines_rev)
  | Ok (Stopped _) -> .
  | Error (Scan_failed error) -> unread (Private_jsonl_scan.error_to_string error)
  | Error (Not_a_row_start { from; length }) ->
    unread (Printf.sprintf "no line starts at byte %d of its %d" from length)
;;

type recent_messages =
  { messages : observed_message list
  ; prefix_omitted : bool
  }

(* [rows] is empty or ends with a line break: nothing follows the last one. *)
let decode_rows rows =
  let complete =
    match List.rev (String.split_on_char '\n' rows) with
    | [] -> []
    | (_ : string) :: complete_rev -> List.rev complete_rev
  in
  Private_jsonl_scan.decode_rows
    ~decode:(fun (_ : int) row -> decode_line row)
    (List.mapi (fun index row -> index, row) complete)
;;

let read_recent_messages ~conversation ~session_dir ~roles ~limit file =
  let file_path = path ~session_dir file in
  let of_tail = function
    | Fs_compat.Private_jsonl_tail.Tail_missing -> Ok { messages=[]; prefix_omitted=false }
    | Tail_present { incomplete_tail=true; _ } ->
      Error "history ends with an incomplete append"
    | Tail_present { rows; prefix_omitted; incomplete_tail=false; _ } ->
      (* A row of an earlier conversation in the window means the window
         reaches past the start of this one. *)
      let own fragment =
        Keeper_session_record.holds_row conversation
          ~turn:(Some (fragment_turn_ref fragment)) ~chat_at:None in
      let* messages, start_seen = List.fold_left (fun acc line ->
        let* messages, start_seen = acc in
        match line with
        | Error error -> Error (read_error_to_string error)
        | Ok (Fragment fragment) when not (own fragment) -> Ok (messages, true)
        | Ok (Fragment (Message ({message;_} as observed))) when List.mem message.role roles ->
          Ok (observed :: messages, start_seen)
        | Ok (Fragment (Message _ | Tool_observation _)) | Ok Untagged -> Ok (messages, start_seen))
          (Ok ([], false)) (decode_rows rows) in
      let omitted = (prefix_omitted && not start_seen) || List.length messages > limit in
      Ok { messages=List.rev (List.filteri (fun i _ -> i < limit) messages); prefix_omitted=omitted }
  in
  if limit <= 0 then Ok {messages=[]; prefix_omitted=true} else
  (* Same physical history observation window as Keeper status. This bounds
     read work, not Keeper execution; an omitted prefix is explicit below. *)
  match Fs_compat.read_private_jsonl_tail_locked_result file_path
      ~max_bytes:Keeper_status_options_defaults.max_tail_bytes with
  | Fs_compat.Private_file_succeeded tail -> of_tail tail
  | Private_file_succeeded_with_cleanup_failure {value;cleanup_failure} ->
    Log.Keeper.warn "recent history descriptor cleanup: %s"
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    of_tail value
  | Private_file_failed error -> Error (Fs_compat.Private_jsonl_tail.error_to_string error)
  | Private_file_failed_with_cleanup_failure {error;cleanup_failure} ->
    Error (Fs_compat.Private_jsonl_tail.error_to_string error ^ "; " ^
           Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;

(* Keyed by [Ids.Turn_ref.to_string]. Two refs print the same text exactly
   when [Ids.Turn_ref.equal] holds: the turn number prints with no '#', so
   the last '#' always ends the trace id. *)
type by_turn = (string, fragment list) Hashtbl.t

let initial_turn_slots = 16

let group_by_turn lines =
  let grouped = Hashtbl.create initial_turn_slots in
  List.iter
    (fun (_, read) ->
       match read with
       | Ok (Fragment fragment) ->
         let key = Ids.Turn_ref.to_string (fragment_turn_ref fragment) in
         let earlier_rev = Option.value (Hashtbl.find_opt grouped key) ~default:[] in
         Hashtbl.replace grouped key (fragment :: earlier_rev)
       | Ok Untagged | Error _ -> ())
    lines;
  Hashtbl.filter_map_inplace (fun _ fragments_rev -> Some (List.rev fragments_rev)) grouped;
  grouped
;;

let fragments_of_turn grouped turn_ref =
  Option.value (Hashtbl.find_opt grouped (Ids.Turn_ref.to_string turn_ref)) ~default:[]
;;

let first_refused lines =
  List.find_map
    (fun (offset, read) ->
       match read with
       | Error error -> Some (offset, error)
       | Ok (_ : line) -> None)
    lines
;;
