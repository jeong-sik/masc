open Keeper_sandbox_microvm_base
open Keeper_sandbox_microvm_work_volume
open Keeper_sandbox_microvm_volume_claim_scripts

(* Strict decode of marker content. Empty output means no marker (the read
   helper prints nothing for an absent file); anything else must be a JSON
   array of valid claimants, or it is invalid -- never a default. *)
type volume_claims_read =
  | Marker_absent
  | Claims_read of string list
  | Claims_invalid of string

let volume_claims_of_output output =
  let trimmed = String.trim output in
  if String.equal trimmed ""
  then Marker_absent
  else
    match Yojson.Safe.from_string trimmed with
    | exception Yojson.Json_error detail -> Claims_invalid ("invalid JSON: " ^ detail)
    | `List elements ->
      let rec claimants_of elements acc =
        match elements with
        | [] -> Ok (List.rev acc)
        | `String claimant :: rest when valid_volume_claimant claimant ->
          claimants_of rest (claimant :: acc)
        | `String claimant :: _ ->
          Error (Printf.sprintf "claimant %S is not a valid base-path claim" claimant)
        | _ :: _ -> Error "a claims element is not a string"
      in
      (match claimants_of elements [] with
       | Ok claimants -> Claims_read claimants
       | Error detail -> Claims_invalid detail)
    | _ -> Claims_invalid "the claims marker is not a JSON array"
;;

type missing_workspace =
  { workspace : string
  ; at : string
  }

type volume_workspaces =
  { claimed : string list
  ; left : string list
  ; gone : missing_workspace list
  }

let volume_workspaces_of_output output =
  let open Result.Syntax in
  let departure (left, gone) = function
    | `Assoc fields ->
      (match String_assoc.unique "workspace" fields, String_assoc.unique "reason" fields with
       | Some (`String workspace), Some (`String reason) when valid_volume_claimant workspace ->
         (match reason with
          | "copy" | "start_empty" | "keep" | "keeper_removed" -> Ok (workspace :: left, gone)
          | "workspace_gone" ->
            (match String_assoc.unique "at" fields with
             | Some (`String at) when at <> "" -> Ok (left, { workspace; at } :: gone)
             | Some _ | None -> Error "a missing workspace has no confirmation time")
          | _ -> Error "unknown volume departure reason")
       | _ -> Error "an entry needs a workspace and a reason")
    | _ -> Error "an entry is not an object"
  in
  match Yojson.Safe.from_string output with
  | exception Yojson.Json_error detail -> Error ("invalid JSON: " ^ detail)
  | `Assoc fields ->
    let* claimed =
      match String_assoc.unique "claims" fields with
      | Some `Null -> Ok []
      | Some claims ->
        (match volume_claims_of_output (Yojson.Safe.to_string claims) with
         | Claims_read claimants -> Ok claimants
         | Marker_absent -> Error "the claims marker is empty"
         | Claims_invalid detail -> Error detail)
      | None -> Error "the claims are missing"
    in
    let* left, gone =
      match String_assoc.unique "left" fields with
      | Some (`List entries) ->
        List.fold_right
          (fun entry rest -> Result.bind rest (fun seen -> departure seen entry))
          entries (Ok ([], []))
      | Some _ | None -> Error "the workspaces that left are missing"
    in
    let paths = List.map (fun entry -> entry.workspace) gone @ left in
    if List.length (List.sort_uniq String.compare paths) <> List.length paths
    then Error "a workspace has more than one departure"
    else Ok { claimed; left; gone }
  | _ -> Error "the answer is not an object"
;;

(* A confirmation belongs to a claim. A 0.92 client can release the
   claim without erasing the confirmation. Retire it before another
   claim at that path could inherit it, even if the disk is absent. *)
let departures ~base_path { claimed; left; gone } =
  let module Record = Keeper_microvm_volume_record in
  let open Result.Syntax in
  List.fold_left
    (fun result entry ->
       let* departed, withdraw = result in
       if not (List.mem entry.workspace claimed)
       then Ok (departed, entry :: withdraw)
       else (
         match Record.at_path ~base_path entry.workspace with
         | Record.No_folder -> Ok (entry.workspace :: departed, withdraw)
         | Record.Another_folder | Record.This_folder -> Ok (departed, entry :: withdraw)
         | Record.Not_known detail -> Error detail))
    (Ok (left, [])) gone
;;

(* The release helper's stdout protocol: one outcome word, and for [kept]
   the marker content that remains. Pure, so the mapping is testable
   without a container runtime. *)
type apple_volume_claim_helper_report =
  | Claims_marker_absent
  | Claimant_not_present
  | Released_last_claim
  | Kept_with_claimants of string list
  | Report_unrecognized of string

let volume_claim_helper_report_of_output output =
  match output with
  | "absent\n" -> Claims_marker_absent
  | "not-claimed\n" -> Claimant_not_present
  | "released-last\n" -> Released_last_claim
  | _ ->
    (match String.index_opt output '\n' with
     | None -> Report_unrecognized (String.trim output)
     | Some index ->
       let first = String.sub output 0 index in
       let rest = String.sub output (index + 1) (String.length output - index - 1) in
       match first with
       | "kept" ->
         (match volume_claims_of_output rest with
          | Claims_read claimants -> Kept_with_claimants claimants
          | Marker_absent | Claims_invalid _ ->
            Report_unrecognized "kept without a readable claims array")
       | other -> Report_unrecognized other)
;;

(* One container listing answers every presence question here. The strict
   inventory decoder rejects malformed rows wholesale, and unlabelled rows
   never prove a keeper's absence. *)
let apple_claims_inventory ~run ~timeout_sec =
  match run ~timeout_sec (apple_container_list_argv ()) with
  | Unix.WEXITED 0, stdout, _ ->
    (match Keeper_microvm_inventory_json.of_apple_json stdout with
     | Ok inventory -> Ok inventory
     | Error error ->
       Error
         ("microvm_volume_claims_inventory_invalid: "
          ^ Keeper_microvm_inventory_json.invalid_inventory_message error))
  | ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status), _, _ ->
    Error
      ("microvm_volume_claims_inventory_failed: container list "
       ^ Process_exit_text.label status)
;;

let apple_claims_helper_absent ~run ~timeout_sec ~keeper_name =
  let helper_name = volume_claim_helper_name ~keeper_name in
  match apple_claims_inventory ~run ~timeout_sec with
  | Error _ as error -> error
  | Ok inventory ->
    (match Keeper_microvm_inventory_json.presence ~guest_name:helper_name inventory with
     | Ok Keeper_microvm_inventory_json.Absent -> Ok ()
     | Ok Keeper_microvm_inventory_json.Present ->
       Error
         (Printf.sprintf
            "microvm_volume_claim_helper_present: claims helper %s is present; its \
             workspace owner is unknown, so this claim is not written"
            helper_name)
     | Error Keeper_microvm_inventory_json.Invalid_guest_name ->
       Error ("microvm_volume_claim_helper_unnamed: " ^ helper_name))
;;

(* Every observed container that references this keeper: guests carry the
   keeper's scoping label, and the three volume helpers carry its name. Any
   one of them present means a workspace may hold the volume right now --
   a live guest mounting it, or a helper mid-operation -- so a release
   refuses rather than race it. Unlabelled foreign rows prove nothing and
   are not treated as owners. *)
let apple_keeper_owner_containers_with ?(helpers = []) ~matches_labels ~run ~timeout_sec ~keeper_name () =
  match apple_claims_inventory ~run ~timeout_sec with
  | Error _ as error -> error
  | Ok inventory ->
    let module Inventory = Keeper_microvm_inventory_json in
    let guests =
      List.filter_map
        (fun (row : Inventory.row) ->
           match row.scoping_labels with
           | Some labels when matches_labels labels -> Some row.name
           | Some _ | None -> None)
        (Inventory.rows inventory)
    in
    let helpers =
      helpers
      @ [ work_volume_trim_name ~keeper_name
        ; volume_repair_name ~keeper_name
        ; volume_claim_helper_name ~keeper_name
        ]
      |> List.filter_map
        (fun name ->
           match Inventory.presence ~guest_name:name inventory with
           | Ok Inventory.Present -> Some name
           | Ok Inventory.Absent | Error Inventory.Invalid_guest_name -> None)
    in
    Ok (guests @ helpers)
;;

let apple_keeper_owner_containers ~run ~timeout_sec ~keeper_name =
  apple_keeper_owner_containers_with
    ~matches_labels:(fun (labels : Keeper_microvm_inventory_json.scoping_labels) ->
      String.equal labels.keeper keeper_name)
    ~run ~timeout_sec ~keeper_name ()
;;

let apple_keeper_workspace_owner_containers ?helpers ~run ~timeout_sec ~workspace_hash ~keeper_name
      ()
  =
  apple_keeper_owner_containers_with
    ?helpers
    ~matches_labels:(fun (labels : Keeper_microvm_inventory_json.scoping_labels) ->
      String.equal labels.keeper keeper_name
      && String.starts_with ~prefix:workspace_hash labels.base_path_hash)
    ~run ~timeout_sec ~keeper_name ()
;;

let apple_work_volume_users ~run ~timeout_sec ~base_path ~keeper_name ~volume_name =
  let of_the_volume =
    match volume_workspace_hash volume_name with
    | None -> fun _ -> true
    | Some hash -> fun base_path_hash -> String.starts_with ~prefix:hash base_path_hash
  in
  apple_keeper_owner_containers_with
    ~helpers:[ Keeper_sandbox_microvm_volume_copy.helper_name ~base_path ~keeper_name ]
    ~matches_labels:(fun (labels : Keeper_microvm_inventory_json.scoping_labels) ->
      String.equal labels.keeper keeper_name && of_the_volume labels.base_path_hash)
    ~run ~timeout_sec ~keeper_name ()
;;

(* Record one workspace's claim, idempotently. Fresh Apple provisioning stops
   on an error. This does not establish that legacy or adopted users of an
   existing shared volume were recorded. *)
let add_apple_work_volume_claim ~run ~timeout_sec ~keeper_name ~volume_name ~image ~claimant
  : (unit, string) result
  =
  if not (valid_volume_claimant claimant)
  then
    Error
      (Printf.sprintf
         "microvm_volume_claimant_invalid: base path %S cannot be recorded as a claim"
         claimant)
  else
    match apple_claims_helper_absent ~run ~timeout_sec ~keeper_name with
    | Error _ as error -> error
    | Ok () ->
      let status, stdout, stderr =
        run ~timeout_sec (apple_volume_claim_add_argv ~keeper_name ~volume_name ~image ~claimant)
      in
      match status, stdout with
      | Unix.WEXITED 0, ("added\n" | "present\n") -> Ok ()
      | Unix.WEXITED 0, _ ->
        Error
          (Printf.sprintf
             "microvm_volume_claim_helper_unrecognized: %s returned %S"
             (volume_claim_helper_name ~keeper_name)
             (output_for_log ~stdout ~stderr))
      | ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status), _ ->
        Error
          (Printf.sprintf
             "microvm_volume_claim_helper_failed: %s (%s; %s)"
             (volume_claim_helper_name ~keeper_name)
             (Process_exit_text.label status)
             (output_for_log ~stdout ~stderr))
;;

let run_volume_helper ~run ~timeout_sec ~keeper_name argv ~read =
  match run ~timeout_sec argv with
  | Unix.WEXITED 0, stdout, _ -> read stdout
  | ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status), stdout, stderr ->
    Error
      (Printf.sprintf "microvm_volume_claim_helper_failed: %s (%s; %s)"
         (volume_claim_helper_name ~keeper_name)
         (Process_exit_text.label status)
         (output_for_log ~stdout ~stderr))
;;

let read_apple_volume_workspaces ~run ~timeout_sec ~keeper_name ~volume_name ~image =
  run_volume_helper ~run ~timeout_sec ~keeper_name
    (apple_volume_workspaces_read_argv ~keeper_name ~volume_name ~image)
    ~read:(fun stdout ->
      volume_workspaces_of_output stdout
      |> Result.map_error (fun detail -> "microvm_volume_claims_unreadable: " ^ detail))
;;

let leave_apple_volume ~run ~timeout_sec ~keeper_name ~volume_name ~image ~claimant ~reason ~at =
  run_volume_helper ~run ~timeout_sec ~keeper_name
    (apple_volume_leave_argv ~keeper_name ~volume_name ~image ~claimant ~reason ~at)
    ~read:(function
      | "left\n" -> Ok ()
      | other -> Error (Printf.sprintf "microvm_volume_claim_helper_unrecognized: %S" other))
;;

let withdraw_gone_workspace ~run ~timeout_sec ~keeper_name ~volume_name ~image { workspace; at } =
  run_volume_helper ~run ~timeout_sec ~keeper_name
    (apple_volume_withdraw_gone_argv ~keeper_name ~volume_name ~image ~claimant:workspace ~at)
    ~read:(function
      | "withdrawn\n" -> Ok ()
      | "changed\n" -> Error "the missing-folder decision could not be confirmed"
      | other -> Error (Printf.sprintf "microvm_volume_claim_helper_unrecognized: %S" other))
;;

type observation_error =
  | Claims_unreadable of string
  | Withdrawal_failed of string

(* A boot may be the only observation before a disk is disconnected or
   a claim made again. Withdraw only the exact decision we read. *)
let observe_apple_volume_workspaces ~run ~timeout_sec ~base_path ~keeper_name ~volume_name ~image =
  let open Result.Syntax in
  let unreadable detail = Claims_unreadable detail in
  let read () =
    read_apple_volume_workspaces ~run ~timeout_sec ~keeper_name ~volume_name ~image
    |> Result.map_error unreadable
  in
  let withdraw entry =
    match withdraw_gone_workspace ~run ~timeout_sec ~keeper_name ~volume_name ~image entry with
    | Ok () -> None
    | Error detail -> Some (Printf.sprintf "%s: %s" entry.workspace detail)
  in
  let rec observe observed =
    let* departed, retired = departures ~base_path observed |> Result.map_error unreadable in
    match retired with
    | [] -> Ok { Keeper_microvm_volume_choice.paths = observed.claimed; departed }
    | _ :: _ ->
      (match List.filter_map withdraw retired with
       | _ :: _ as failures -> Error (Withdrawal_failed (String.concat "; " failures))
       | [] ->
         (* Another disk can return while a helper runs. Check its path again
            only after confirming that the marker lost exactly these entries.
            Each pass removes at least one pending confirmation. *)
         let gone = List.filter (fun entry -> not (List.mem entry retired)) observed.gone in
         let* current = read () in
         if current <> { observed with gone }
         then Error (Claims_unreadable "the volume's claims changed during withdrawal")
         else observe current)
  in
  let* observed = read () in
  observe observed
;;

type apple_volume_claim_release =
  | Kept_for_claimants of string list
  | Kept_for_containers of string list
  | Kept_unclaimed
  | Skipped_unverified of string

(* Release one workspace's claim and always keep the volumes. The last
   recorded claim plus an empty owner listing cannot prove exclusive
   ownership: a legacy, adopted, or paused-unrecorded owner in another
   workspace is absent from both the marker and the container listing, and
   no host-side enumeration can complete the owner set, so deletion on
   those signals could destroy another keeper's resume data. A concurrent
   boot between the listing and a deletion is likewise unfenced. This call
   therefore never deletes; it only releases the caller's claim. The
   release helper runs even when owner containers are present or the owner
   listing fails. A dissolved workspace should release its claim:
   dissolution is one-shot, and a workspace that never comes back would
   keep the marker naming it forever. A helper failure does not prove that
   the release took effect. One helper reads the marker, filters our claim
   out and rewrites it: the read and the write are one container, so no
   other helper can land a claim between them. It also writes on the volume
   that this workspace left. When ours was the last recorded claim the helper
   removes the marker and the volumes stay: the operator can delete them. *)
let release_apple_work_volume_claim ~run ~timeout_sec ~keeper_name ~volume_name ~image ~claimant ~at
  : apple_volume_claim_release
  =
  let skipped detail = Skipped_unverified detail in
  if not (valid_volume_claimant claimant)
  then
    skipped
      (Printf.sprintf
         "microvm_volume_claimant_invalid: base path %S cannot be matched against claims"
         claimant)
  else
    let status, stdout, stderr =
      run ~timeout_sec
        (apple_volume_claim_release_argv ~keeper_name ~volume_name ~image ~claimant ~at)
    in
    let report = volume_claim_helper_report_of_output stdout in
    match apple_keeper_owner_containers ~run ~timeout_sec ~keeper_name with
    | Error listing_detail ->
      let unverified detail =
        skipped
          (Printf.sprintf
             "microvm_volume_release_owner_unverified: the owner listing failed (%s); %s"
             listing_detail detail)
      in
      (match (status, report) with
       | Unix.WEXITED 0, Claims_marker_absent ->
         unverified "no claims marker, so no claim of this workspace remained anyway"
       | Unix.WEXITED 0, Claimant_not_present ->
         unverified
           (Printf.sprintf
              "%s held no recorded claim on the volume"
              claimant)
       | Unix.WEXITED 0, Kept_with_claimants claimants ->
         unverified
           (Printf.sprintf
              "this workspace's claim was released; %d other claimant(s) remain: %s"
              (List.length claimants)
              (String.concat ", " claimants))
       | Unix.WEXITED 0, Released_last_claim ->
         unverified
           "this workspace's claim was the last one and the marker was removed; the \
            volumes are kept because no owner evidence could be read"
       | Unix.WEXITED 0, Report_unrecognized word ->
         unverified
           (Printf.sprintf
              "the claims helper reported %S, so the claim's release is unconfirmed (%s)"
              word
              (output_for_log ~stdout ~stderr))
       | ( ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as failure_status)
         , ( Claims_marker_absent
           | Claimant_not_present
           | Released_last_claim
           | Kept_with_claimants _
           | Report_unrecognized _ ) ) ->
         unverified
           (Printf.sprintf
              "the claims helper failed (%s; %s), so the claim's release is unconfirmed"
              (Process_exit_text.label failure_status)
              (output_for_log ~stdout ~stderr)))
    | Ok owners ->
      (match (status, report) with
       | Unix.WEXITED 0, Claims_marker_absent ->
         skipped
           "microvm_volume_claims_absent: legacy volume without a claims marker; ownership \
            is not provable"
       | Unix.WEXITED 0, Claimant_not_present ->
         skipped
           (Printf.sprintf
              "microvm_volume_claims_not_claimed: %s holds no recorded claim on %s"
              claimant volume_name)
       | Unix.WEXITED 0, Kept_with_claimants claimants -> Kept_for_claimants claimants
       | Unix.WEXITED 0, Released_last_claim ->
         (match owners with
          | [] -> Kept_unclaimed
          | _ :: _ -> Kept_for_containers owners)
       | Unix.WEXITED 0, Report_unrecognized word ->
         skipped
           (Printf.sprintf
              "microvm_volume_claims_unrecognized: claims helper %s reported %S (%s)"
              (volume_claim_helper_name ~keeper_name)
              word
              (output_for_log ~stdout ~stderr))
       | ( ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status)
         , ( Claims_marker_absent
           | Claimant_not_present
           | Released_last_claim
           | Kept_with_claimants _
           | Report_unrecognized _ ) ) ->
         skipped
           (Printf.sprintf
              "microvm_volume_claim_helper_failed: %s (%s; %s)"
              (volume_claim_helper_name ~keeper_name)
              (Process_exit_text.label status)
              (output_for_log ~stdout ~stderr)))
;;
