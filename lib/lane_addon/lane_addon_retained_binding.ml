open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
open Result.Syntax

type configuration_owner = { id : string; source_path : string; revision : string }
(* Why one retained binding record cannot be read. [Store_unreadable] is a
   file or directory the store could not read; the others describe a record
   that was read and does not parse. *)
type retained_fault_reason =
  | Store_unreadable of string
  | Read_authority_absent
  | Visibility_invalid
  | Source_access_invalid
  | Record_invalid of string
(* Whose record it is, as far as the record says. [Unowned] is a record whose
   configuration is null: a manual attach, which belongs to no declaration.
   [Owner_unreadable] is a record whose configuration cannot be read, so it
   could belong to any declaration. *)
type retained_owner = Owned_by of configuration_owner | Unowned | Owner_unreadable
let retained_runtime fields = match List.assoc_opt "runtime" fields with
  | Some (`String "host_process") -> Ok None
  | Some (`String value) -> Option.to_result ~none:"invalid retained runtime" (runtime_of_string value) |> Result.map Option.some
  | None -> Ok (Some Docker)
  | Some _ -> Error "invalid retained runtime"
let configuration_owner_json (owner : configuration_owner) =
  `Assoc ["id", `String owner.id; "source_path", `String owner.source_path;
    "revision", `String owner.revision]
let configuration_of_fields fields =
  match List.assoc_opt "configuration" fields with
  | None | Some `Null -> Ok None
  | Some value ->
      let* fields = Lane_addon_json.object_ value in
      let* id = Lane_addon_json.text fields "id" in let* source_path = Lane_addon_json.text fields "source_path" in
      let* revision = Lane_addon_json.text fields "revision" in Ok (Some {id; source_path; revision})
(* A retained binding names its own readers: [visibility] and [source_access]
   are written together by [entry_json]. A record that carries neither names
   no reader and is not read, retired or cleaned up. One unreadable record is
   a fault of that record; it never changes what any other record means. *)
let retained_fault_message = function
  | Store_unreadable detail | Record_invalid detail -> detail
  | Read_authority_absent -> "retained binding records neither read visibility nor source access"
  | Visibility_invalid -> "retained binding read visibility is missing, duplicated or unrecognized"
  | Source_access_invalid -> "retained binding source access is missing or unrecognized"
type retained_binding = {
  binding_fields : (string * Yojson.Safe.t) list;
  instance_id : string;
  run_id : string;
  committed : int;
  max_reply_bytes : int;
  read_visibility : Lane_addon_visibility.visibility;
  binding_owner : configuration_owner option;
  superseded : (Lane_addon_visibility.visibility, runtime option) Lane_addon_superseded.binding;
}
(* [fault_fields] are the record's own fields, empty when the file was not an
   object. They stay readable so a record that is a terminal history of a
   declaration can still be checked for persistent state. *)
type retained_fault = {
  fault_instance : string option;
  fault_owner : retained_owner;
  fault_fields : (string * Yojson.Safe.t) list;
  fault_reason : retained_fault_reason;
}
type retained_reading = { readable : retained_binding list; faults : retained_fault list }
(* The lifecycle field is the typed state the runtime acts on; "phase" beside
   it is only its display projection. A record without the current lifecycle
   shape cannot be read as detached or as anything else. *)
let lifecycle_of_fields fields = match List.assoc_opt "lifecycle" fields with
  | Some json -> Lifecycle.state_of_json json
  | None -> Error "missing retained lifecycle"
let record_is_detached fields = match lifecycle_of_fields fields with
  | Ok (Lifecycle.Detached _) -> true
  | Ok (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Failed _ | Lifecycle.Detaching _) | Error _ -> false
let record_is_failed fields = match lifecycle_of_fields fields with
  | Ok (Lifecycle.Failed _) -> true
  | Ok (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching _ | Lifecycle.Detached _) | Error _ -> false
(* Cleanup authority is persisted before creating a container or starting a
   native payload. An observation of a resource does not grant authority. *)
let authority_of_fields fields = match List.assoc_opt "execution_authority" fields with
  | Some `Null -> Ok None
  | Some json -> Result.map Option.some (Lifecycle.authority_of_json json)
  | None -> Error "missing retained execution authority"
let resource_of_fields fields = match List.assoc_opt "resource" fields with
  | Some `Null -> Ok None
  | Some json -> Lifecycle.resource_of_json json |> Result.map Option.some
  | None -> Error "missing retained execution resource"
let retained_execution fields =
  let* authority = authority_of_fields fields in
  let* resource = resource_of_fields fields in
  let* () = match authority,resource with
    | None,None | Some _,None
    | Some (Lifecycle.Container_authority _),Some (Lifecycle.Container_resource _)
    | Some (Lifecycle.Native_admission _),Some (Lifecycle.Native_resource _) -> Ok ()
    | None,Some _ -> Error "retained resource has no execution authority"
    | Some (Lifecycle.Container_authority _),Some (Lifecycle.Native_resource _)
    | Some (Lifecycle.Native_admission _),Some (Lifecycle.Container_resource _) ->
        Error "retained resource differs from its execution authority" in
  Ok (authority,resource)
let failed_in fields = match lifecycle_of_fields fields with
  | Ok (Lifecycle.Failed failed) | Ok (Lifecycle.Detaching (Some failed)) -> Some failed
  | Ok (Lifecycle.Attached | Lifecycle.Observing | Lifecycle.Detaching None | Lifecycle.Detached _)
  | Error _ -> None
(* A record's next failure keeps the earliest different cause it already named. *)
let failed_after fields cause = Lifecycle.Failed (match failed_in fields with
  | Some previous -> Lifecycle.fail_again previous cause
  | None -> Lifecycle.failed cause)
let replace_state fields state =
  `Assoc (("phase", phase_to_json (Lifecycle.project state))
    :: ("lifecycle", Lifecycle.state_to_json state)
    :: List.remove_assoc "phase" (List.remove_assoc "lifecycle" fields))
(* A record belongs to a declaration when it names that installation id or
   that declaration file, the same identity [configuration_json] uses to
   attribute a worker. A record whose owner cannot be read could belong to any
   declaration; a record with no owner belongs to none. *)
let owner_concerns ~id ~source_path = function
  | Owned_by owner -> String.equal owner.id id || String.equal owner.source_path source_path
  | Owner_unreadable -> true
  | Unowned -> false
(* A record that names its declaration and is detached holds no worker and no
   container, so nothing waits on it even when it cannot be read. *)
let owner_is_terminal owner fields = match owner with
  | Owned_by _ -> record_is_detached fields
  | Unowned | Owner_unreadable -> false
let read_authority fields =
  match List.mem_assoc "visibility" fields, List.mem_assoc "source_access" fields with
  | false, false -> Error Read_authority_absent
  | true, true | true, false | false, true ->
      (match Lane_addon_visibility.effective_visibility fields with
       | Error _ -> Error Visibility_invalid
       | Ok visibility ->
           (match List.assoc_opt "source_access" fields with
            | None -> Error Source_access_invalid
            | Some json -> (match Lane_addon_sources.access_of_json json with
                | Ok _ -> Ok visibility
                | Error _ -> Error Source_access_invalid)))
(* The owner of an unreadable record is read only to say whose declaration it
   belongs to. A configuration that is absent or null names no declaration; one
   that cannot be parsed could name any. *)
let owner_of_fields fields = match configuration_of_fields fields with
  | Ok (Some owner) -> Owned_by owner
  | Ok None -> Unowned
  | Error _ -> Owner_unreadable
let fault_of_fields fields reason = { fault_instance = Result.to_option (Lane_addon_json.text fields "instance_id");
  fault_owner = owner_of_fields fields; fault_fields = fields; fault_reason = reason }
(* One retained binding as RFC-0497 section 4.1 reads it. *)
let superseded_binding fields ~instance_id ~visibility ~(owner : configuration_owner option) =
  let identity = match Random_id.uuid_v7_time_ms instance_id with
    | Ok minted_ms -> Lane_addon_superseded.Minted { instance_id; minted_ms }
    | Error _ -> Lane_addon_superseded.Unminted in
  let release = match lifecycle_of_fields fields with
    | Ok (Lifecycle.Detached (Lifecycle.Never_created | Lifecycle.Released _ | Lifecycle.Native_released _)) ->
        Lane_addon_superseded.Released
    | Ok (Lifecycle.Detached (Lifecycle.Native_retained _) | Lifecycle.Attached | Lifecycle.Observing
         | Lifecycle.Failed _ | Lifecycle.Detaching _)
    | Error _ -> Lane_addon_superseded.Not_released in
  let persistence =
    let package = match List.assoc_opt "package" fields with
      | Some json -> Lane_addon_json.object_ json | None -> Error "missing retained package" in
    match package with
    | Error _ -> Lane_addon_superseded.Package_unreadable
    | Ok package -> (match List.assoc_opt "state_storage" package with
        | Some (`String "ephemeral") -> Lane_addon_superseded.Ephemeral
        | Some (`String "persistent") -> (match Lane_addon_json.text package "id", retained_runtime package with
            | Ok package_id, Ok runtime -> Lane_addon_superseded.Persistent { package_id; runtime }
            | Error _, (Ok _ | Error _) | Ok _, Error _ -> Lane_addon_superseded.Package_unreadable)
        | Some _ | None -> Lane_addon_superseded.Package_unreadable) in
  { Lane_addon_superseded.identity; release; persistence;
    owner = Option.map (fun (o : configuration_owner) ->
      { Lane_addon_superseded.id = o.id; source_path = o.source_path; revision = o.revision }) owner;
    visibility }
let unattributed reason = { fault_instance = None; fault_owner = Owner_unreadable;
  fault_fields = []; fault_reason = reason }
(* The one reader of a saved record. A record that lacks what a reading of its
   evidence needs is a fault here, so no reader behind this meets it. *)
let parse_retained_binding json =
  match Lane_addon_store.binding_sequence json, json with
  | Error detail, `Assoc fields -> Error (fault_of_fields fields (Record_invalid detail))
  | Error detail, _ -> Error (unattributed (Record_invalid detail))
  | Ok (_, committed, fields), _ ->
      let fault result = Result.map_error (fault_of_fields fields) result in
      let invalid result = fault (Result.map_error (fun detail -> Record_invalid detail) result) in
      let* read_visibility = fault (read_authority fields) in
      (* The store takes any string for an id; a blank one names no instance. *)
      let* instance_id = invalid (Lane_addon_json.text fields "instance_id") in
      let* binding_owner = invalid (configuration_of_fields fields) in
      let* (_ : Lifecycle.state) = invalid (lifecycle_of_fields fields) in
      let* (_ : Lifecycle.authority option * Lifecycle.resource option) = invalid (retained_execution fields) in
      let* run_id = invalid (Lane_addon_json.text fields "run_id") in
      let* max_reply_bytes = invalid (Lane_addon_store.binding_reply_limit fields) in
      Ok { binding_fields = fields; instance_id; run_id; committed; max_reply_bytes; read_visibility; binding_owner;
        superseded = superseded_binding fields ~instance_id ~visibility:read_visibility ~owner:binding_owner }
(* A manual worker has no subscription address. A malformed declaration
   could be a second producer, so never drop it as though it were manual.
   Only identity fields need to be unique to locate a damaged record. *)
let subscription_identity value =
  let* fields = Lane_addon_json.object_ value in
  let identity = List.filter (function
    | ("instance_id" | "run_id" | "configuration"), _ -> true
    | _ -> false) fields in
  let* () = Lane_addon_json.unique identity in
  let* instance = Lane_addon_json.text identity "instance_id" in
  match List.assoc_opt "configuration" identity with
  | None | Some `Null -> Ok (instance, None)
  | Some owner ->
      let* run = Lane_addon_json.text identity "run_id" in
      let* owner = Lane_addon_json.object_ owner in
      let ids = List.filter (fun (key, _) -> String.equal key "id") owner in
      let* () = Lane_addon_json.unique ids in
      let* id = Lane_addon_json.text ids "id" in
      Ok (instance, Some (run, id))

(* Judged the way configuration application judges a fault: a record that names
   its declaration and is detached holds nothing anyone waits on, so it is kept
   as evidence and refuses nothing. *)
let check_retained_binding json =
  let* _ = subscription_identity json in
  match parse_retained_binding json with
  | Ok (_ : retained_binding) -> Ok ()
  | Error fault when owner_is_terminal fault.fault_owner fault.fault_fields -> Ok ()
  | Error fault -> Error (retained_fault_message fault.fault_reason)
let fault_of_unreadable (unreadable : Lane_addon_store.unreadable_binding) =
  let located = unreadable.path ^ ": " ^ unreadable.detail in
  match unreadable.contents with
  | Some (`Assoc fields) -> fault_of_fields fields (Record_invalid located)
  | Some _ -> unattributed (Record_invalid located)
  | None -> unattributed (Store_unreadable located)
let split_retained values =
  let readable, faults = List.fold_left (fun (readable, faults) value ->
    match parse_retained_binding value with
    | Ok binding -> binding :: readable, faults
    | Error fault -> readable, fault :: faults) ([], []) values in
  { readable = List.rev readable; faults = List.rev faults }
module Installation_map = Map.Make (struct
  type t = string * string
  let compare = Stdlib.compare
end)
(* Instance ids sort by their time, so the greatest that has observed is the
   latest. *)
let last_observed bindings =
  List.fold_left (fun last (binding : retained_binding) ->
    match binding.binding_owner, binding.superseded.Lane_addon_superseded.identity with
    | Some owner, Lane_addon_superseded.Minted _ when binding.committed > 0 ->
        Installation_map.update (binding.run_id, owner.id) (function
          | Some (latest : retained_binding) as kept
              when String.compare latest.instance_id binding.instance_id >= 0 -> kept
          | Some _ | None -> Some binding) last
    | (Some _ | None), (Lane_addon_superseded.Minted _ | Lane_addon_superseded.Unminted) -> last)
    Installation_map.empty bindings
let delivery_origin_field = "host_result_origin"
let delivery_origin (owner : configuration_owner) records =
  let latest = List.fold_left (fun best (record : retained_binding) ->
    match record.binding_owner, record.superseded.Lane_addon_superseded.identity with
    | Some prior, Lane_addon_superseded.Minted _
      when prior.id = owner.id && prior.revision = owner.revision ->
        (match best with
         | Some (id, _, _) when String.compare id record.instance_id >= 0 -> best
         | Some _ | None -> Some (record.instance_id, prior.source_path, record.binding_fields))
    | (None | Some _), (Lane_addon_superseded.Unminted | Minted _) -> best) None records in
  match latest with
  | None -> Ok owner.source_path
  | Some (_, path, fields) ->
      if List.mem_assoc delivery_origin_field fields
      then Lane_addon_json.text fields delivery_origin_field
      else Ok path

let authorize_retained_read ~keeper_caller ~bindings ~access json =
  let* fields = Lane_addon_operation.runtime_result (Lane_addon_json.object_ json) in
  let* id = Lane_addon_operation.runtime_result (Lane_addon_json.text fields "instance_id") in
  match List.filter (function `Assoc f -> List.assoc_opt "instance_id" f = Some (`String id) | _ -> false) bindings with
  | [`Assoc stored] ->
      (match read_authority stored with
       | Ok visibility ->
           Lane_addon_visibility.require_visibility_for_caller
             ~access ~keeper_caller ~scope:Keeper_access_scope.Private_read visibility
       | Error reason -> Error (Lane_addon_operation.Authorization_unread (retained_fault_message reason)))
  | _ -> Error (Lane_addon_operation.Runtime_failed "retained instance identity is ambiguous or absent")

(* A terminal fault holds no worker, but its own fields still say which
   runtime wrote persistent state, so [preserve_state_owner] reads them. *)
let fault_is_terminal fault = owner_is_terminal fault.fault_owner fault.fault_fields
(* Unreadable records that may hold this declaration's worker or its privacy
   owner and cannot be checked. *)
let blocking_faults ~id ~source_path faults =
  List.filter (fun fault -> owner_concerns ~id ~source_path fault.fault_owner
    && not (fault_is_terminal fault)) faults
(* What a refusal says about one record: why it cannot be read and, when the
   record names it, its instance id. Without this the operator sees only a
   count and has to read every file of the store to find the one. *)
let blocking_fault_detail fault =
  let reason = retained_fault_message fault.fault_reason in
  match fault.fault_instance with
  | Some instance -> Printf.sprintf "instance %s: %s" instance reason
  | None -> reason
let terminal_fault_records ~id ~source_path faults =
  List.filter_map (fun fault ->
    if owner_concerns ~id ~source_path fault.fault_owner && fault_is_terminal fault
    then Some (`Assoc fault.fault_fields) else None) faults
