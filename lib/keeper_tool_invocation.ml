(* See keeper_tool_invocation.mli for module rationale. *)

module Invocation = Agent_core.Tool_contract.Invocation

module Table = Ephemeron.K1.Make (struct
    type t = Invocation.t

    let equal = ( == )
    let hash = Hashtbl.hash
  end)

(* {1 Execution identity} *)

let execution_ids : Ids.Execution_id.t Table.t = Table.create 8
let execution_ids_mutex = Stdlib.Mutex.create ()

let execution_id invocation =
  match Invocation.occurrence invocation with
  | Some occurrence ->
    Ids.Execution_id.of_string (Agent_core.Tool_contract.Occurrence.node_id occurrence)
  | None ->
    Stdlib.Mutex.protect execution_ids_mutex (fun () ->
      match Table.find_opt execution_ids invocation with
      | Some execution_id -> execution_id
      | None ->
        let execution_id = Ids.Execution_id.generate () in
        Table.add execution_ids invocation execution_id;
        execution_id)
;;

(* {1 What the tool's side carries} *)

type carried =
  { output_bytes : int option
  ; disposition :
      (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition option
  ; board_action : (Board_tool_evidence.t, string) result option
  ; execution_evidence : Yojson.Safe.t option
  ; file_change : Keeper_file_change_evidence.t option
  ; file_snapshots : Tool_output.artifact_ref list
  ; file_target : Keeper_file_target.t option
  ; artifacts : Tool_output.artifact_ref list
  ; mcp_view : Keeper_mcp_view.t option
  ; mcp_images : Tool_output.artifact_ref list
  ; made_attachments : Agent_core_sha256.t list
  }

let nothing =
  { output_bytes = None
  ; disposition = None
  ; board_action = None
  ; execution_evidence = None
  ; file_change = None
  ; file_snapshots = []
  ; file_target = None
  ; artifacts = []
  ; mcp_view = None
  ; mcp_images = []
  ; made_attachments = []
  }
;;

let entries : carried Table.t = Table.create 8
let entries_mutex = Stdlib.Mutex.create ()

let find invocation =
  match Table.find_opt entries invocation with
  | Some carried -> carried
  | None -> nothing
;;

let carried invocation =
  Stdlib.Mutex.protect entries_mutex (fun () -> find invocation)
;;

let carry invocation add =
  Stdlib.Mutex.protect entries_mutex (fun () ->
    Table.replace entries invocation (add (find invocation)))
;;

let release invocation =
  Stdlib.Mutex.protect entries_mutex (fun () -> Table.remove entries invocation)
;;

module For_testing = struct
  let reset () =
    Stdlib.Mutex.protect execution_ids_mutex (fun () -> Table.reset execution_ids);
    Stdlib.Mutex.protect entries_mutex (fun () -> Table.reset entries)
  ;;

  let carrying () =
    Stdlib.Mutex.protect entries_mutex (fun () ->
      Table.clean entries;
      Table.length entries)
  ;;
end
