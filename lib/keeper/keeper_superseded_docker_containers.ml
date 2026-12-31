module Runtime = Keeper_sandbox_runtime
module Record = Keeper_turn_sandbox_runtime_record
module Start = Keeper_turn_sandbox_runtime_start

type failure =
  { container_name : string
  ; detail : string
  }

type report =
  { removed : string list
  ; in_use : string list
  ; failures : failure list
  }

type wanted =
  | No_such_keeper
  | Names of string list

(* The label holds the Keeper's name as Docker labels spell it, and two names
   can share a spelling. A container that either of them uses is kept. *)
let wanted_for_label ~config ~keepers label =
  let open Result.Syntax in
  List.fold_left
    (fun wanted keeper ->
       if not (String.equal (Runtime.sanitize_label_value keeper) label)
       then wanted
       else
         let* wanted = wanted in
         let* presence = Keeper_meta_store.read_effective_meta_presence config keeper in
         match presence with
         | Keeper_meta_store.Meta_absent -> Ok wanted
         | Keeper_meta_store.Meta_not_current detail -> Error detail
         | Keeper_meta_store.Meta_present meta ->
           let+ name = Record.next_docker_container_name ~config ~meta in
           let names =
             match wanted with
             | No_such_keeper -> []
             | Names names -> names
           in
           Names (Option.to_list name @ names))
    (Ok No_such_keeper)
    keepers
;;

let settle ~timeout_sec ~wanted report (container : Runtime.live_container) =
  let failed detail =
    { report with
      failures = { container_name = container.name; detail } :: report.failures
    }
  in
  match wanted container with
  | Error detail -> failed detail
  | Ok No_such_keeper -> report
  | Ok (Names names) when List.exists (String.equal container.name) names -> report
  | Ok (Names _) ->
    (match
       Start.remove_docker_container_unless_used
         ~timeout_sec
         ~container_name:container.name
         ~container_id:container.id
     with
     | Start.In_use -> { report with in_use = container.name :: report.in_use }
     | Start.Removed -> { report with removed = container.name :: report.removed }
     | Start.Not_removed detail -> failed detail)
;;

let sweep ~(config : Workspace.config) ~timeout_sec =
  let open Result.Syntax in
  let nothing = { removed = []; in_use = []; failures = [] } in
  let* containers =
    Runtime.list_containers
      ~container_kind:Runtime.persistent_container_kind
      ~base_path:config.base_path
      ~timeout_sec
      ()
  in
  match containers with
  | [] -> Ok nothing
  | _ :: _ ->
    let+ keepers = Keeper_meta_store.keeper_names_result config in
    let wanted (container : Runtime.live_container) =
      match container.keeper_name with
      | None -> Ok No_such_keeper
      | Some label -> wanted_for_label ~config ~keepers label
    in
    let report = List.fold_left (settle ~timeout_sec ~wanted) nothing containers in
    { removed = List.rev report.removed
    ; in_use = List.rev report.in_use
    ; failures = List.rev report.failures
    }
;;
