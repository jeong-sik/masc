(** Exports for the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).

    [units] writes every unit of one Keeper's turn log as a reading question
    shows it, one JSON row each, in log order with its ordinal [index].
    Probes name their evidence by the unit's line, and the row keeps the
    content after the stores that hold it are cleaned.

    [received] writes the memory blocks the named turns received, read from
    the Keeper's prompt captures: what the current system gave each probe
    turn. Each row also names where the current Librarian had read to when
    the turn opened, which replay keeps.

    Both read a live workspace and write only [--out], created 0600. The rows
    hold conversation content, so [--out] belongs in the operator's private
    evaluation directory, never in the repository. Standard output carries
    counts only. *)

open Masc
module Turn_log = Keeper_turn_log
module Turn_store = Keeper_turn_log_store
module Int_map = Map.Make (Int)
module String_map = Map.Make (String)

let usage =
  "keeper_knowledge_eval units --base-path DIR --keeper NAME --out FILE\n\
   keeper_knowledge_eval received --base-path DIR --keeper NAME --out FILE TURN_REF..."
;;

let units_schema = "keeper_knowledge_eval.units.v1"
let received_schema = "keeper_knowledge_eval.received.v1"

(* The blocks that carry the Keeper's own memory into a turn. Every
   constructor is listed so a new block needs a decision here. *)
let is_memory_block : Prompt_block_id.t -> bool = function
  | Memory_os_recall | Librarian_working_context | Recalled_memory | Recalled_memory_status ->
    true
  | Keeper_instructions
  | Dynamic_context
  | Active_goals
  | Direct_input_source
  | Completion_authority
  | Goals_awaiting_proof
  | Constitution_amendments
  | Temporal_summary
  | Operator_note
  | Skill_compositions
  | Arrived_stimuli
  | Meter -> false
;;

let sha256_hex text = Digestif.SHA256.(to_hex (digest_string text))

let with_private_out path f =
  let channel = open_out_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o600 path in
  Fun.protect ~finally:(fun () -> close_out_noerr channel) (fun () -> f channel)
;;

let write_row channel json =
  output_string channel (Yojson.Safe.to_string json);
  output_char channel '\n'
;;

(* {1 Units} *)

let turn_refs turns_path =
  Turn_store.fold turns_path ~init:Int_map.empty ~f:(fun refs (scanned : Turn_store.scanned) ->
    match scanned.line with
    | Ok (Opened { turn_ref; _ }) -> Int_map.add scanned.at turn_ref refs
    | Ok (Log_started _ | Closed _ | Reset _) | Error (_ : Turn_store.undecodable) -> refs)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

(* The line a Librarian holds before it reads anything. Reading checks the
   file's id, the offset and the covered mark. It does not look at [snapshot]
   or [revision], which name Memory, and this export reads no Memory. *)
let started turns_path =
  match Turn_store.read_start turns_path with
  | Error error -> Error (Turn_store.read_error_to_string error)
  | Ok None -> Error ("no turn log at " ^ turns_path)
  | Ok (Some { id; at; mark }) ->
    Ok
      ( id
      , Librarian_log.Started
          { at
          ; turn_log = id
          ; snapshot = Agent_core.Checkpoint_objects.digest_of_bytes ""
          ; revision = 0
          ; turn_log_offset = 0
          ; covered = mark
          } )
;;

let input_fault_text : Librarian_unit.input_fault -> string = function
  | Line_unreadable { offset } -> Printf.sprintf "line unreadable at %d" offset
  | Turn_log_replaced { expected = _; observed = _ } -> "turn log replaced"
  | Position_lost { offset; length } -> Printf.sprintf "position %d lost in %d bytes" offset length
  | Content_unreadable { line } -> Printf.sprintf "content unreadable at %d" line
;;

let read_error_text : Librarian_unread.read_error -> string = function
  | Fault fault -> input_fault_text fault
  | Unread { detail } -> detail
;;

let stop_text : Librarian_unread.stop -> string = function
  | Log_end -> "log_end"
  | Limit_reached -> "limit_reached"
  | Unannounced_reset { line; past_line = _; before = _; after = _ } ->
    Printf.sprintf "unannounced_reset at %d" line
  | Unreadable_line { offset; past_line = _; from = _; sha = _; reason = _ } ->
    Printf.sprintf "unreadable_line at %d" offset
;;

type counts =
  { written : int
  ; unreadable : int
  ; unread : int
  }

let unit_row ~stores ~refs index (span : Librarian_unread.span) =
  let turn_ref =
    match span.source with
    | Turn { turn; _ } -> Int_map.find_opt turn refs
    | Announced_reset _ -> None
  in
  let identity =
    [ "index", `Int index
    ; "line", `Int span.line
    ; "at", `Float span.at
    ; ( "turn_ref"
      , match turn_ref with
        | Some turn_ref -> `String (Ids.Turn_ref.to_string turn_ref)
        | None -> `Null )
    ]
  in
  match Librarian_unit_content.read stores span ~take:Rest_of_unit with
  | Ok { unit; ends = _ } ->
    let shown = Librarian_question.unit_json 0 unit in
    `Shown, `Assoc (identity @ [ "sha256", `String (sha256_hex (Yojson.Safe.to_string shown)); "unit", shown ])
  | Error (Unreadable { line = _ }) -> `Unreadable, `Assoc (identity @ [ "content", `String "unreadable" ])
  | Error (Unread { detail }) -> `Unread, `Assoc (identity @ [ "content", `String "unread"; "detail", `String detail ])
;;

let export_units ~config ~keeper ~out =
  let turns_path =
    Turn_store.path_for_keepers_dir ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper
  in
  let stores : Librarian_unit_content.stores =
    { session_dir = (fun ~session -> Keeper_types_support.keeper_session_dir config session)
    ; base_path = config.base_path
    ; keeper_name = keeper
    }
  in
  match started turns_path, turn_refs turns_path with
  | Error detail, _ | _, Error detail -> Error detail
  | Ok (log_id, from), Ok refs ->
    (match Librarian_unread.read ~turns_path ~until:To_end from with
     | Error error -> Error (read_error_text error)
     | Ok { spans; stop; bytes = _ } ->
       let counts =
         with_private_out out (fun channel ->
           write_row channel
             (`Assoc
                 [ "schema", `String units_schema
                 ; "keeper", `String keeper
                 ; "log_id", `String (Turn_log.Log_id.to_string log_id)
                 ; "stop", `String (stop_text stop)
                 ]);
           List.fold_left
             (fun (index, counts) span ->
                let kind, row = unit_row ~stores ~refs index span in
                write_row channel row;
                ( index + 1
                , match kind with
                  | `Shown -> { counts with written = counts.written + 1 }
                  | `Unreadable -> { counts with unreadable = counts.unreadable + 1 }
                  | `Unread -> { counts with unread = counts.unread + 1 } ))
             (0, { written = 0; unreadable = 0; unread = 0 })
             spans
           |> snd)
       in
       Ok
         (Printf.sprintf "units %d, unreadable %d, unread %d, stop %s" counts.written
            counts.unreadable counts.unread (stop_text stop)))
;;

(* {1 Received} *)

let opened_times turns_path =
  Turn_store.fold turns_path ~init:String_map.empty ~f:(fun opened (scanned : Turn_store.scanned) ->
    match scanned.line with
    | Ok (Opened { turn_ref; at; _ }) -> String_map.add (Ids.Turn_ref.to_string turn_ref) at opened
    | Ok (Log_started _ | Closed _ | Reset _) | Error (_ : Turn_store.undecodable) -> opened)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

type position =
  { written_at : float
  ; turn_log : Turn_log.Log_id.t
  ; offset : int
  }

(* The commit log's lines, newest first. A line that does not decode names
   no position and is passed. *)
let positions log_path =
  Librarian_log_store.fold log_path ~init:[] ~f:(fun newest_first (scanned : Librarian_log_store.scanned) ->
    match scanned.line with
    | Ok (Started { at; turn_log; turn_log_offset; _ }) ->
      { written_at = at; turn_log; offset = turn_log_offset } :: newest_first
    | Ok (Committed { at; turn_log; turn_log_offset; _ }) ->
      { written_at = at; turn_log; offset = turn_log_offset } :: newest_first
    | Error (_ : Librarian_log_store.undecodable) -> newest_first)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

(* Where the current Librarian had read to when the turn opened: the last
   commit-log line written at or before the turn's [Opened]. Replay writes
   only that far, so both systems meet the same lag (RFC §5.1). [`Null] when
   no line is that old, as after the log was compacted. *)
let read_to_json positions ~opened =
  match List.find_opt (fun { written_at; _ } -> Float.compare written_at opened <= 0) positions with
  | Some { written_at; turn_log; offset } ->
    `Assoc
      [ "log_id", `String (Turn_log.Log_id.to_string turn_log)
      ; "offset", `Int offset
      ; "written_at", `Float written_at
      ]
  | None -> `Null
;;

let received_row ~config ~keeper ~opened ~positions turn_ref =
  let opened = String_map.find_opt (Ids.Turn_ref.to_string turn_ref) opened in
  let id =
    [ "turn_ref", `String (Ids.Turn_ref.to_string turn_ref)
    ; ( "opened_at"
      , match opened with
        | Some at -> `Float at
        | None -> `Null )
    ; ( "librarian_read_to"
      , match opened with
        | Some opened -> read_to_json positions ~opened
        | None -> `Null )
    ]
  in
  match Keeper_prompt_capture.read_turn ~config ~keeper ~turn_ref with
  | Ok capture ->
    let blocks =
      List.filter_map
        (fun ({ id; text } : Keeper_prompt_capture.block) ->
           if is_memory_block id
           then
             Some
               (`Assoc
                   [ "id", `String (Prompt_block_id.to_string id)
                   ; "sha256", `String (sha256_hex text)
                   ; "text", `String text
                   ])
           else None)
        capture.blocks
    in
    `Captured, `Assoc (id @ [ "captured_at", `Float capture.captured_at; "blocks", `List blocks ])
  | Error (Turn_not_captured _) -> `Missing, `Assoc (id @ [ "captured", `Bool false ])
  | Error
      (( Unknown_keeper _
       | Not_captured
       | Store_read_failed _
       | Malformed _
       | Invalid_artifact_reference _
       | Artifact_read_failed _
       | Artifact_missing _
       | Artifact_length_mismatch _ ) as error) ->
    `Failed, `Assoc (id @ [ "error", `String (Keeper_prompt_capture.read_error_to_string error) ])
;;

let export_received ~config ~keeper ~out turn_refs =
  let turns_path =
    Turn_store.path_for_keepers_dir ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper
  in
  let log_path =
    Librarian_log_store.path_for_keepers_dir
      ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path)
      ~keeper_id:keeper
  in
  match opened_times turns_path, positions log_path with
  | Error detail, _ | _, Error detail -> Error detail
  | Ok opened, Ok positions ->
  let captured, missing, failed =
    with_private_out out (fun channel ->
      write_row channel (`Assoc [ "schema", `String received_schema; "keeper", `String keeper ]);
      List.fold_left
        (fun (captured, missing, failed) turn_ref ->
           let kind, row =
             match Ids.Turn_ref.of_string turn_ref with
             | Some turn_ref -> received_row ~config ~keeper ~opened ~positions turn_ref
             | None -> `Failed, `Assoc [ "turn_ref", `String turn_ref; "error", `String "not a turn ref" ]
           in
           write_row channel row;
           match kind with
           | `Captured -> captured + 1, missing, failed
           | `Missing -> captured, missing + 1, failed
           | `Failed -> captured, missing, failed + 1)
        (0, 0, 0) turn_refs)
  in
  Ok (Printf.sprintf "turns captured %d, not captured %d, failed %d" captured missing failed)
;;

(* {1 Command line} *)

type command =
  | Units
  | Received

let () =
  let command, rest =
    match Array.to_list Sys.argv with
    | _ :: "units" :: rest -> Some Units, rest
    | _ :: "received" :: rest -> Some Received, rest
    | _ -> None, []
  in
  let base_path = ref "" in
  let keeper = ref "" in
  let out = ref "" in
  let positional = ref [] in
  let spec =
    [ "--base-path", Arg.Set_string base_path, "Workspace base path (the folder that holds .masc)"
    ; "--keeper", Arg.Set_string keeper, "Keeper name"
    ; "--out", Arg.Set_string out, "Output JSONL, created 0600"
    ]
  in
  match command with
  | None ->
    prerr_endline usage;
    exit 2
  | Some command ->
    (try
       Arg.parse_argv ~current:(ref 0) (Array.of_list ("keeper_knowledge_eval" :: rest)) spec
         (fun arg -> positional := arg :: !positional)
         usage
     with
     | Arg.Bad message | Arg.Help message ->
       prerr_string message;
       exit 2);
    if String.equal !base_path "" || String.equal !keeper "" || String.equal !out ""
    then (
      prerr_endline usage;
      exit 2);
    let result =
      Eio_main.run
      @@ fun env ->
      if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
      let config = Workspace.default_config !base_path in
      match command with
      | Units -> export_units ~config ~keeper:!keeper ~out:!out
      | Received -> export_received ~config ~keeper:!keeper ~out:!out (List.rev !positional)
    in
    (match result with
     | Ok summary -> print_endline summary
     | Error detail ->
       prerr_endline detail;
       exit 1)
;;
