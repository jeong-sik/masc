module Report = Keeper_fork_report
module Log = Keeper_turn_log
module Memory = Keeper_memory_recall

let add_opening turn_ref at openings = function
  | Log.Fork {fork; receipt} ->
    Report.{fork; receipt; trace=Ids.Turn_ref.trace_id turn_ref;
            turn=Ids.Turn_ref.absolute_turn turn_ref; at} :: openings
  | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
  | Schedule _ | Connector _ | Hitl _ | Ask _ | Completion_rejected _
  | Completion_approved _ | Task_cancelled _ | Workspace_message _ | Delegate _
  | Patchbay_event _ | Check_run _ -> openings
;;

(* Use the same bounded tail as the Keeper pulse. This is positive evidence
   only. Neither a tail miss nor a missing log can disprove an opening. *)
let evidence path =
  match Memory.read_file_tail_lines_with_completion path
          ~max_bytes:(4 * 1024 * 1024) ~max_lines:10_000 with
  | Error _ -> Report.Unavailable
  | Ok {lines=[]; _} -> Report.Unavailable
  | Ok {lines; completion; from_file_start} ->
    let lines, incomplete = match List.rev lines, completion with
      | _ :: older, Memory.Partial_last_line -> older,true
      | [], Partial_last_line -> [],true
      | all, Complete -> all,false in
    let collect (openings,partial) line =
      match Keeper_turn_log_decode.row line with
      | Ok (Log.Opened {at;turn_ref;_})
        when not (Float.is_finite at) || Ids.Turn_ref.absolute_turn turn_ref < 0 ->
        openings,true
      | Ok (Log.Opened {at;turn_ref;stimuli;_}) ->
        List.fold_left (add_opening turn_ref at) openings stimuli, partial
      | Ok (Log.Log_started _ | Closed _ | Reset _) -> openings,partial
      | Error _ -> openings,true in
    let openings,partial = List.fold_left collect ([],incomplete) lines in
    Report.Sample {openings; from_start=from_file_start; partial}
;;

type error = Identity_changed | Journal_unavailable

let observe ~(config:Workspace.config) ~name read =
  let keeper = Keeper_id.Keeper_name.to_string name in
  let base_path = config.base_path in
  let directory = Common.masc_dir_from_base_path ~base_path in
  let keepers_dir = Workspace.keepers_runtime_dir config in
  let metadata = Filename.concat keepers_dir
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name:keeper Metadata) in
  let identity () = match Keeper_meta_store.read_meta_file_path_read_only
      ~ownership_root:directory metadata with
    | Ok (Some meta) when String.equal meta.name keeper ->
      meta.keeper_id, Some (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
    | Ok (Some _ | None) | Error _ -> None,None in
  let uid,trace = identity () in
  let evidence () =
    Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper |> evidence in
  match read ~directory ~keeper ~trace ~evidence with
  | Error _ -> Error Journal_unavailable
  | Ok report ->
    let current_uid,current_trace = identity () in
    if Option.equal Keeper_id.Uid.equal uid current_uid && Option.equal String.equal trace current_trace
    then Ok report else Error Identity_changed
;;

let read ~config ~name ~view ~before ~limit =
  observe ~config ~name (fun ~directory ~keeper ~trace ~evidence ->
    Report.dashboard ~directory ~keeper ~view ~before ~limit ~trace ~evidence ~now:Unix.gettimeofday)
;;

let read_parent ~config ~name ~turn_ref ~before ~limit =
  observe ~config ~name (fun ~directory ~keeper ~trace:_ ~evidence ->
    Report.for_parent ~directory ~keeper ~trace:(Ids.Turn_ref.trace_id turn_ref)
      ~parent:(Ids.Turn_ref.to_string turn_ref) ~before ~limit ~evidence)
;;
