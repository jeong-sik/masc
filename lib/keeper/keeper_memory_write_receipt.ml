module Memory = Keeper_memory_os_types

(* The keys of a receipt. Those of a [write] receipt that say what the write
   did are in [answer], and [answer_of_output] keeps exactly these: a receipt
   and the repeat guard cannot drift apart without the compiler seeing it. *)
module Key = struct
  let ok = "ok"
  let error_kind = "error_kind"
  let effect_disposition = "effect_disposition"
  let detail = "detail"
  let outcome = "outcome"
  let store = "store"
  let memory_id = "memory_id"
  let identity_disposition = "identity_disposition"
  let basis = "basis"
  let superseded_memory_id = "superseded_memory_id"
  let supersedes = "supersedes"
  let unwritable = "unwritable"
  let source_path = "source_path"
  let source_sha256 = "source_sha256"
  let missing_premise_ids = "missing_premise_ids"
  let removed_memory_ids = "removed_memory_ids"
  let support_invalidations = "support_invalidations"

  (* These say when a write landed and how much of it there was, or tell the
     model about it. They are not what the write did. *)
  let revision = "revision"
  let recorded_at = "recorded_at"
  let rows_written = "rows_written"
  let working_state_retained = "working_state_retained"
  let what_committed = "what_committed"
  let rechecked_replacement = "rechecked_replacement"

  (* [revision] and [recorded_at] move on every write, including a
     re-observation that changed nothing, so the repeat guard reads the answer
     without them (2026-10-05: twelve claims rewritten 1,861 times, each
     receipt different only there). A key this list does not name stays out
     of the answer: a new stamp then cannot hide a loop, and a new field that
     does carry a change costs at most one resume. *)
  let answer =
    [ ok
    ; error_kind
    ; effect_disposition
    ; detail
    ; outcome
    ; store
    ; memory_id
    ; identity_disposition
    ; basis
    ; superseded_memory_id
    ; supersedes
    ; unwritable
    ; source_path
    ; source_sha256
    ; missing_premise_ids
    ; removed_memory_ids
    ; support_invalidations
    ]
  ;;
end

let answer_of_output output_text =
  let names_answer (key, _) = List.exists (String.equal key) Key.answer in
  match Yojson.Safe.from_string output_text with
  | `Assoc fields when List.mem_assoc Key.ok fields ->
    Some (`Assoc (List.filter names_answer fields))
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  | exception Yojson.Json_error _ -> None
;;

type disposition = Inserted | Reobserved

type replacement =
  { before : string
  ; after : string
  ; revision : int
  ; disposition : disposition
  ; invalidations : (string * string list) list
  ; summary_retained : bool option
  ; recorded_at : string option
  }

type outcome =
  | Committed of replacement
  | Unchanged
  | Refused
  | Unconfirmed

let disposition_name = function Inserted -> "inserted" | Reobserved -> "reobserved"
let persisted = "persisted_current_snapshot"
let already_superseded = "already_superseded"
let already_held = "already_held"

let ( let* ) = Option.bind
let guard condition = if condition then Some () else None
let unique fields = Result.is_ok (Memory.exact_field_names_result (List.map fst fields) fields)
let field fields key = List.assoc_opt key fields

let rec complete (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    unique fields && not (List.mem_assoc "_truncated" fields)
    && List.for_all (fun (_, value) -> complete value) fields
  | `List items -> List.for_all complete items
  | `String _ | `Int _ | `Bool _ | `Intlit _ | `Null | `Float _ -> true
;;

let ordinary = function
  | Some (`String id) when Memory.is_ordinary_memory_id id -> Some id
  | _ -> None
;;

let rec collect read acc = function
  | [] -> Some (List.rev acc)
  | item :: rest ->
    let* value = read item in
    collect read (value :: acc) rest
;;

let identities = function
  | Some (`List values) ->
    let* ids = collect (fun id -> ordinary (Some id)) [] values in
    let* () = guard (Int.equal (List.length ids) (List.length (List.sort_uniq String.compare ids))) in
    Some ids
  | _ -> None
;;

let lost_support = function
  | `Assoc fields ->
    let* () = Result.to_option
        (Memory.exact_field_names_result [Key.memory_id; Key.missing_premise_ids] fields)
    in
    let* id = ordinary (field fields Key.memory_id) in
    let* missing = identities (field fields Key.missing_premise_ids) in
    let* () = guard (not (List.is_empty missing)) in
    Some (id, missing)
  | _ -> None
;;

let matches_request input before after =
  match input with
  | `Null | `String _ -> true
  | `Assoc fields when unique fields ->
    if List.mem_assoc "_blob" fields || List.mem_assoc "_truncated" fields then
      (* A preview cannot identify a target. Do not ignore a competing target. *)
      not (List.mem_assoc Key.source_path fields)
      && (not (List.mem_assoc Key.supersedes fields)
          || field fields Key.supersedes = Some (`String before))
    else
      (match Keeper_tool_memory_validation.validate_memory_write_args input with
       | Ok (Ordinary { body; supersedes = Some old; _ }) ->
         String.equal before old && String.equal after (Memory.memory_id_of_claim body)
       | Ok (Ordinary { supersedes = None; _ } | Source_bound _) | Error _ -> false)
  | `Assoc _ | `Bool _ | `List _ | `Intlit _ | `Int _ | `Float _ -> false
;;

let committed input fields =
  let get = field fields in
  let* before = ordinary (get Key.superseded_memory_id) in
  let* after = ordinary (get Key.memory_id) in
  let* () = guard (not (String.equal before after) && matches_request input before after) in
  let* revision = match get Key.revision with Some (`Int n) when n > 0 -> Some n | _ -> None in
  let* disposition =
    List.find_opt (fun d -> get Key.identity_disposition = Some (`String (disposition_name d)))
      [Inserted; Reobserved]
  in
  let* summary_retained =
    match get Key.working_state_retained with
    | None -> Some None
    | Some (`Bool value) -> Some (Some value)
    | Some _ -> None
  in
  let* recorded_at =
    match get Key.recorded_at with
    | None | Some `Null -> Some None
    | Some (`String at) when not (String.equal at "") -> Some (Some at)
    | Some _ -> None
  in
  let* removed = identities (get Key.removed_memory_ids) in
  let* invalidations =
    match get Key.support_invalidations with
    | Some (`List losses) -> collect lost_support [] losses
    | _ -> None
  in
  let sorted = List.sort String.compare in
  let* () = guard (
      not (List.mem after removed)
      && List.equal String.equal (sorted removed) (sorted (before :: List.map fst invalidations)))
  in
  Some (Committed {before; after; revision; disposition; invalidations; summary_retained; recorded_at})
;;

let decode ~succeeded ~input fields =
  let get = field fields in
  let has key = List.mem_assoc key fields in
  if succeeded then (
    let* () = guard (get Key.ok = Some (`Bool true) && get Key.error_kind = Some (`String "")
                     && get Key.store = Some (`String Keeper_memory_os_fact_version.store_wire_name)
                     && not (List.exists has [Key.rechecked_replacement; Key.effect_disposition;
                                              Key.source_path; Key.source_sha256; Key.unwritable])) in
    match get Key.rows_written, get Key.outcome with
    | Some (`Int 1), Some (`String name) when String.equal name persisted && not (has Key.supersedes) ->
      committed input fields
    | Some (`Int 0), Some (`String name)
      when (String.equal name already_superseded || String.equal name already_held)
           && not (List.exists has [Key.superseded_memory_id; Key.removed_memory_ids;
                                     Key.support_invalidations; Key.identity_disposition]) ->
      Some Unchanged
    | _ -> None)
  else
    match get Key.ok, get Key.error_kind, get Key.effect_disposition with
    | Some (`Bool false), Some (`String kind), Some (`String wire_effect)
      when not (String.equal kind "") && not (has Key.superseded_memory_id)
           && not (has Key.rows_written)
           && Tool_result.failure_effect_disposition_of_string wire_effect = Some Tool_result.Proven_pre_effect ->
      Some Refused
    | _ -> None
;;

let replacement ~succeeded ~input ~output =
  match Yojson.Safe.from_string output with
  | `Assoc fields as json when complete json ->
    Option.value (decode ~succeeded ~input fields) ~default:Unconfirmed
  | _ -> Unconfirmed
  | exception Yojson.Json_error _ -> Unconfirmed
;;
