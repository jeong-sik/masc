(** Boundary mention parser — see the interface.  The tokenization grammar
    is shared with the Board write boundary through [Board_addressing]
    (issue #25601); this module only mints the grammar's raw, case-preserved
    target candidates through [Keeper_identity.Keeper_id.of_string], whose
    documented contract case-folds and canonicalizes.  Equivalence against
    the legacy (pre-folded) decision procedure is pinned by
    test_keeper_lane_mentions. *)

type explicit_address =
  | No_explicit_address
  | Targets of Keeper_identity.Keeper_id.t list
  | Broadcast_all
  | Unsupported_broadcast of string list

let explicit_address_of_content content =
  match Board_addressing.parse content with
  | Board_addressing.Broadcast_all -> Broadcast_all
  | Board_addressing.Unsupported_broadcast selectors ->
    Unsupported_broadcast selectors
  | Board_addressing.No_explicit_address -> No_explicit_address
  | Board_addressing.Raw_targets candidates ->
    (match
       List.filter_map Keeper_identity.Keeper_id.of_string candidates
       |> List.sort_uniq Keeper_identity.Keeper_id.compare
     with
     | [] -> No_explicit_address
     | _ :: _ as targets -> Targets targets)
;;

let mention_ids_of_content content =
  match explicit_address_of_content content with
  | Targets targets -> targets
  | No_explicit_address | Broadcast_all | Unsupported_broadcast _ -> []
;;

let ids_to_json ids : Yojson.Safe.t =
  `List (List.map (fun id -> `String (Keeper_identity.Keeper_id.to_string id)) ids)
;;

let ids_of_json (input : Yojson.Safe.t) =
  let module Id = Keeper_identity.Keeper_id in
  let module Seen = Set.Make (Id) in
  let rec loop seen acc = function
    | [] -> Ok (List.rev acc)
    | `String value :: rest ->
      (match Id.of_string value with
       | None -> Error "mention must not be blank"
       | Some id when Seen.mem id seen -> Error "mentions must be unique"
       | Some id -> loop (Seen.add id seen) (id :: acc) rest)
    | _ :: _ -> Error "mentions must be strings"
  in
  match input with
  | `List values -> loop Seen.empty [] values
  | _ -> Error "mentions must be an array"
;;

let target_ids_of (targets : string list) :
  Keeper_identity.Keeper_id.t list
  =
  List.filter_map Keeper_identity.Keeper_id.of_string targets
  |> List.sort_uniq Keeper_identity.Keeper_id.compare
;;

(* This projection is shared by event-time routing and the public Board UI.
   Callers supply effective metadata, after the profile overlay; a display name
   is not a second address when an explicit target list exists. *)
let effective_target_ids ~keeper_name ~mention_targets =
  target_ids_of (if mention_targets = [] then [ keeper_name ] else mention_targets)
;;

let ids_match ~(target_ids : Keeper_identity.Keeper_id.t list)
      (mentions : Keeper_identity.Keeper_id.t list)
  : bool
  =
  List.exists
    (fun mention ->
      List.exists (Keeper_identity.Keeper_id.equal mention) target_ids)
    mentions
;;
