open Result.Syntax
module Scope = Agent_core.Tool_contract.Resource_scope
module Directory = Keeper_pinned_directory
module Path = Keeper_alerting_path

(* {1 The call it was prepared for} *)

type owner =
  { base_path : string
  ; keeper_name : string
  ; task_id : Keeper_id.Task_id.t option
  ; trace_id : Keeper_id.Trace_id.t
  }

type call =
  { owner : owner
  ; args : Yojson.Safe.t
  ; root : Directory.path
  ; root_path : string
  ; released : bool Atomic.t  (* The switch that held the directories has ended. *)
  }

let owner ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) =
  { base_path = config.base_path
  ; keeper_name = meta.name
  ; task_id = meta.current_task_id
  ; trace_id = meta.runtime.trace_id
  }
;;

let equal_owner left right =
  String.equal left.base_path right.base_path
  && String.equal left.keeper_name right.keeper_name
  && Option.equal Keeper_id.Task_id.equal left.task_id right.task_id
  && Keeper_id.Trace_id.equal left.trace_id right.trace_id
;;

let refusing_io f =
  try f () with
  | (Eio.Io _ | Unix.Unix_error _) as error -> Error (Printexc.to_string error)
  | Sys_error detail -> Error detail
;;

let open_root ~sw ~fs confined =
  let anchor = Directory.open_dir ~sw Eio.Path.(fs / Path.confined_anchor_root confined) in
  let root =
    match Path.confined_root_relative_path confined with
    | "." -> anchor
    | relative -> Directory.open_dir ~sw Eio.Path.(anchor / relative)
  in
  let+ () = Path.verify_confined_root_capability confined root in
  root
;;

(* The entry that the call names, and the file it leads to: two places when the
   entry is a link. *)
let entry_place confined = Directory.split_leaf (Path.confined_relative_components confined)
let file_place confined = Directory.split_leaf (Path.confined_endpoint_components confined)

let prepare_call ~sw ~config ~meta ~args ~confined inspect =
  match Fs_compat.get_fs_opt (), entry_place confined, file_place confined with
  | None, _, _ | _, None, _ | _, _, None -> Ok None
  | Some fs, Some target, Some source ->
    let released = Atomic.make false in
    let+ prepared =
      Directory.hold ~sw (fun held ->
        refusing_io (fun () ->
          try
            let* root = open_root ~sw:held ~fs confined in
            inspect
              ~sw:held
              ~fs
              ~target
              ~source
              { owner = owner ~config ~meta
              ; args
              ; root
              ; root_path = Path.confined_root confined
              ; released
              }
          with
          | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Ok None))
    in
    if Option.is_some prepared
    then Eio.Switch.on_release sw (fun () -> Atomic.set released true);
    prepared
;;

let same_call ~config ~meta ~args ~confined call =
  if Atomic.get call.released
  then Error "prepared file resources were released"
  else if not (equal_owner call.owner (owner ~config ~meta) && Yojson.Safe.equal args call.args)
  then Error "prepared file belongs to a different owner or input"
  else if not (String.equal call.root_path (Path.confined_root confined))
  then Error "prepared file confined root changed"
  else Ok ()
;;

let filesystem () =
  Option.to_result
    ~none:"prepared file filesystem is unavailable"
    (Fs_compat.get_fs_opt ())
;;

let changed what = Error (Printf.sprintf "prepared file confined %s changed" what)

(* {1 An edit} *)

type entry =
  { parent : Directory.t
  ; leaf : string
  }

type t =
  { call : call
  ; target : entry
  ; source : entry
  ; scopes : Scope.t list
  }

let scopes prepared = prepared.scopes

let prepare ~sw ~config ~meta ~args ~confined =
  prepare_call ~sw ~config ~meta ~args ~confined
  @@ fun ~sw ~fs ~target:(target_parents, target_leaf) ~source:(source_parents, source_leaf) call ->
  let pin components =
    Directory.open_below ~sw call.root components |> Directory.pin ~fs ~components
  in
  let* target = pin target_parents in
  let* source = pin source_parents in
  match target, source with
  | None, _ | _, None -> Ok None
  | Some target, Some source ->
    let stat ~follow parent leaf =
      Eio.Path.stat ~follow Eio.Path.(Directory.capability parent / leaf)
    in
    let source_stat = stat ~follow:true source source_leaf in
    (match source_stat.kind with
     | `Regular_file ->
       let target_stat = stat ~follow:false target target_leaf in
       let* target_entry = Directory.claim_entry ~access:Scope.Write target target_leaf in
       let* source_entry = Directory.claim_entry ~access:Scope.Read source source_leaf in
       let* target_object = Directory.claim_object ~access:Scope.Write target target_stat in
       let+ source_object = Directory.claim_object ~access:Scope.Read source source_stat in
       Some
         { call
         ; target = { parent = target; leaf = target_leaf }
         ; source = { parent = source; leaf = source_leaf }
         ; scopes = [ target_entry; source_entry; target_object; source_object ]
         }
     | _ -> Ok None)
;;

let with_parents ~config ~meta ~args ~confined { call; target; source; scopes = _ } continue =
  let leads_to { parent; leaf } place = place = Some (Directory.components parent, leaf) in
  let* () = same_call ~config ~meta ~args ~confined call in
  let* () = if leads_to target (entry_place confined) then Ok () else changed "target" in
  let* () = if leads_to source (file_place confined) then Ok () else changed "source" in
  let* () =
    refusing_io (fun () ->
      let* fs = filesystem () in
      let* () = Path.verify_confined_root_capability confined call.root in
      let* () = Directory.still_there ~fs ~root:call.root target.parent in
      Directory.still_there ~fs ~root:call.root source.parent)
  in
  continue
    ~parent_dir:(Directory.capability target.parent)
    ~parent_components:(Directory.components target.parent)
    ~leaf:target.leaf
    ~source_parent_dir:(Directory.capability source.parent)
    ~source_leaf:source.leaf
;;

(* {1 A whole-file write or an append} *)

module Write = struct
  (* The file and the directories above it may still have to be made. *)
  type entry =
    { nearest : Directory.t
    ; missing : string list
    ; leaf : string
    }

  type t =
    { operation : Keeper_tool_write_mode.t
    ; call : call
    ; target : entry
    ; source : entry
    ; scopes : Scope.t list
    }

  let scopes prepared = prepared.scopes

  (* Only opens what exists. The write itself makes the missing directories, after
     the Gate, and observes each one it commits. *)
  let reach ~sw ~fs root (parents, leaf) =
    let capability, components, missing = Directory.open_nearest ~sw root parents in
    let+ nearest = Directory.pin ~fs ~components capability in
    Option.map (fun nearest -> { nearest; missing; leaf }) nearest
  ;;

  let claim_entry { nearest; missing; leaf } =
    let first_made =
      match missing with
      | [] -> leaf
      | directory :: _ -> directory
    in
    Directory.claim_entry ~access:Scope.Write nearest first_made
  ;;

  let claim_file ~follow { nearest; missing; leaf } =
    match missing with
    | _ :: _ -> Directory.claim_creation nearest
    | [] ->
      (match Eio.Path.stat ~follow Eio.Path.(Directory.capability nearest / leaf) with
       | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Directory.claim_creation nearest
       | stat ->
         (match stat.kind with
          | `Regular_file | `Symbolic_link ->
            Directory.claim_object ~access:Scope.Write nearest stat
          | _ ->
            Error
              "prepared Write target must be a regular file, symbolic link or missing entry"))
  ;;

  let prepare_write ~sw ~operation ~follow_source ~config ~meta ~args ~confined =
    prepare_call ~sw ~config ~meta ~args ~confined
    @@ fun ~sw ~fs ~target ~source call ->
    let* target = reach ~sw ~fs call.root target in
    let* source = reach ~sw ~fs call.root source in
    match target, source with
    | None, _ | _, None -> Ok None
    | Some target, Some source ->
      let* target_entry = claim_entry target in
      let* source_entry = claim_entry source in
      let* target_file = claim_file ~follow:false target in
      let+ source_file = claim_file ~follow:follow_source source in
      Some
        { operation
        ; call
        ; target
        ; source
        ; scopes = [ target_entry; source_entry; target_file; source_file ]
        }
  ;;

  let prepare ~sw ~operation ~config ~meta ~args ~confined =
    let prepare_write = prepare_write ~sw ~operation ~config ~meta ~args ~confined in
    match (operation : Keeper_tool_write_mode.t) with
    | Patch -> Ok None
    | Overwrite -> prepare_write ~follow_source:false
    | Append -> prepare_write ~follow_source:true
  ;;

  (* Where the entry is now. An earlier call may have made some of the directories
     that were missing, so the rest of the way is walked again. It has to stay
     below the directory that was claimed. *)
  let now_at ~sw ~fs ~root ~what entry place =
    match entry.missing with
    | [] ->
      if place = (Directory.components entry.nearest, entry.leaf)
      then
        let+ () = Directory.still_there ~fs ~root entry.nearest in
        entry
      else changed what
    | _ :: _ ->
      let* () = Directory.still_there ~fs ~root entry.nearest in
      let* now = reach ~sw ~fs root place in
      (match now with
       | None -> Error (Printf.sprintf "prepared Write %s parent has no native identity" what)
       | Some now when Directory.is_within ~ancestor:entry.nearest now.nearest -> Ok now
       | Some _ -> Error "prepared Write resolved outside its claimed physical ancestor")
  ;;

  let with_parents ~operation ~config ~meta ~args ~confined prepared consume =
    let { root; _ } = prepared.call in
    let* () = same_call ~config ~meta ~args ~confined prepared.call in
    if operation <> prepared.operation
    then Error "prepared Write operation changed"
    else
      Eio.Switch.run
      @@ fun sw ->
      let* { nearest; missing; leaf } =
        refusing_io (fun () ->
          let* fs = filesystem () in
          let place what = Option.to_result ~none:("prepared Write " ^ what ^ " has no leaf") in
          let* target_place = place "target" (entry_place confined) in
          let* source_place = place "source" (file_place confined) in
          let* () = Path.verify_confined_root_capability confined root in
          let* target = now_at ~sw ~fs ~root ~what:"target" prepared.target target_place in
          match (operation : Keeper_tool_write_mode.t), prepared.source.missing with
          | Append, [] when source_place = target_place ->
            (* The entry may have been a link when the call was prepared. An earlier
               write puts a file in its place, and an append then goes to the entry
               itself. *)
            Ok target
          | (Append | Overwrite | Patch), ([] | _ :: _) ->
            let+ (_ : entry) =
              now_at ~sw ~fs ~root ~what:"source" prepared.source source_place
            in
            target)
      in
      consume
        ~root_dir:root
        ~parent_dir:(Directory.capability nearest)
        ~parent_components:(Directory.components nearest)
        ~missing_parents:missing
        ~leaf
  ;;
end
