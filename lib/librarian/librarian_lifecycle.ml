open Keeper_memory_os_types

type lifecycle =
  | Ephemeral
  | Working
  | Consolidated
  | Canonical
  | Superseded_by of string
  | Molted_to_archive

type invalid_transition =
  { from : lifecycle
  ; to_ : lifecycle
  ; reason : string
  }

let lifecycle_to_string = function
  | Ephemeral -> "ephemeral"
  | Working -> "working"
  | Consolidated -> "consolidated"
  | Canonical -> "canonical"
  | Superseded_by id -> "superseded_by:" ^ id
  | Molted_to_archive -> "molted_to_archive"
;;

let lifecycle_of_string raw =
  match raw with
  | "ephemeral" -> Some Ephemeral
  | "working" -> Some Working
  | "consolidated" -> Some Consolidated
  | "canonical" -> Some Canonical
  | "molted_to_archive" -> Some Molted_to_archive
  | _ ->
    let prefix = "superseded_by:" in
    let plen = String.length prefix in
    if String.length raw > plen && String.equal (String.sub raw 0 plen) prefix
    then (
      let target = String.sub raw plen (String.length raw - plen) in
      if String.equal (String.trim target) "" then None else Some (Superseded_by target))
    else None
;;

let invalid_transition_to_string { from; to_; reason } =
  Printf.sprintf "invalid lifecycle transition %s -> %s: %s"
    (lifecycle_to_string from) (lifecycle_to_string to_) reason
;;

let transition ~from ~to_ =
  match from, to_ with
  | (Superseded_by _ | Molted_to_archive), _ ->
    Error { from; to_; reason = "terminal lifecycle state cannot transition" }
  | _, Superseded_by target when String.equal (String.trim target) "" ->
    Error { from; to_; reason = "superseding target id must be non-blank" }
  | Ephemeral, (Working | Consolidated | Superseded_by _ | Molted_to_archive) -> Ok to_
  | Ephemeral, Ephemeral ->
    Error { from; to_; reason = "no-op self-transition" }
  | Ephemeral, Canonical ->
    Error { from; to_; reason = "ephemeral fact must consolidate or enter working before canonical" }
  | Working, (Consolidated | Canonical | Superseded_by _ | Molted_to_archive) -> Ok to_
  | Working, (Ephemeral | Working) ->
    Error { from; to_; reason = "lifecycle cannot regress or self-transition" }
  | Consolidated, (Canonical | Superseded_by _ | Molted_to_archive) -> Ok to_
  | Consolidated, (Ephemeral | Working | Consolidated) ->
    Error { from; to_; reason = "consolidated fact cannot regress or self-transition" }
  | Canonical, (Superseded_by _ | Molted_to_archive) -> Ok to_
  | Canonical, (Ephemeral | Working | Consolidated | Canonical) ->
    Error { from; to_; reason = "canonical fact can only be superseded or molted" }
;;

type molt_trigger =
  | Compaction_epoch_advanced of { epoch_id : int }
  | Synthesis_cycle_completed
  | Memory_growth_molt_requested of
      { current_bytes : int
      ; threshold_bytes : int
      }

let f_kind = wire_field_kind
let f_epoch_id = "epoch_id"
let f_current_bytes = "current_bytes"
let f_threshold_bytes = "threshold_bytes"

let molt_trigger_to_json = function
  | Compaction_epoch_advanced { epoch_id } ->
    `Assoc [ f_kind, `String "compaction_epoch_advanced"; f_epoch_id, `Int epoch_id ]
  | Synthesis_cycle_completed ->
    `Assoc [ f_kind, `String "synthesis_cycle_completed" ]
  | Memory_growth_molt_requested { current_bytes; threshold_bytes } ->
    `Assoc
      [ f_kind, `String "memory_growth_molt_requested"
      ; f_current_bytes, `Int current_bytes
      ; f_threshold_bytes, `Int threshold_bytes
      ]
;;

let ( let* ) = Result.bind

let molt_trigger_of_json = function
  | `Assoc fields ->
    let* kind = wire_string_field f_kind fields in
    (match kind with
     | "compaction_epoch_advanced" ->
       let* () = exact_field_names_result [ f_kind; f_epoch_id ] fields in
       let* epoch_id = wire_int_field f_epoch_id fields in
       if epoch_id < 0
       then wire_fail [ Wire_field f_epoch_id ] Negative
       else Ok (Compaction_epoch_advanced { epoch_id })
     | "synthesis_cycle_completed" ->
       let* () = exact_field_names_result [ f_kind ] fields in
       Ok Synthesis_cycle_completed
     | "memory_growth_molt_requested" ->
       let* () =
         exact_field_names_result [ f_kind; f_current_bytes; f_threshold_bytes ] fields
       in
       let* current_bytes = wire_int_field f_current_bytes fields in
       let* () =
         if current_bytes < 0 then wire_fail [ Wire_field f_current_bytes ] Negative else Ok ()
       in
       let* threshold_bytes = wire_int_field f_threshold_bytes fields in
       if threshold_bytes < 0
       then wire_fail [ Wire_field f_threshold_bytes ] Negative
       else Ok (Memory_growth_molt_requested { current_bytes; threshold_bytes })
     | other -> wire_fail [ Wire_field f_kind ] (Unknown_token other))
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;

module Digest = Agent_core.Checkpoint_objects

type world_promotion_source =
  { memory_id : string
  ; fact_version : string
  ; turn_refs : Ids.Turn_ref.t list
  ; formation : Keeper_memory_formation_proof.t option
  }

type world_promotion_receipt =
  { question_id : Librarian_question_id.t
  ; snapshot_sha256 : Digest.digest
  ; snapshot_revision : int
  ; journal_seq : int
  ; journal_basis : Digest.digest
  ; journal_after : Digest.digest
  ; effect_index : int
  ; sources : world_promotion_source list
  }

type world_promotion =
  { source_fact_ids : string list
  ; claim : string
  ; category : category
  ; facets : string list
  ; scope : string
  ; receipt : world_promotion_receipt option
  }

let f_question_id = "question_id"
let f_snapshot_sha256 = "snapshot_sha256"
let f_snapshot_revision = "snapshot_revision"
let f_journal_seq = "journal_seq"
let f_journal_basis = "journal_basis"
let f_journal_after = "journal_after"
let f_effect_index = "effect_index"
let f_sources = "sources"
let f_memory_id = "memory_id"
let f_fact_version = "fact_version"
let f_turn_refs = "turn_refs"
let f_formation = "formation"
let f_receipt = "receipt"

let world_promotion_receipt_to_json (receipt : world_promotion_receipt) =
  let digest (value : Digest.digest) = `String (value :> string) in
  let source (value : world_promotion_source) =
    let fields =
      [ f_memory_id, `String value.memory_id
      ; f_fact_version, `String value.fact_version
      ; f_turn_refs, `List (List.map Ids.Turn_ref.to_yojson value.turn_refs)
      ]
    in
    match value.formation with
    | None -> `Assoc fields
    | Some proof -> `Assoc ((f_formation, Keeper_memory_formation_proof.to_json proof) :: fields)
  in
  `Assoc
    [ f_question_id, `List [ `String receipt.question_id.front; `String receipt.question_id.back ]
    ; f_snapshot_sha256, digest receipt.snapshot_sha256
    ; f_snapshot_revision, `Int receipt.snapshot_revision
    ; f_journal_seq, `Int receipt.journal_seq
    ; f_journal_basis, digest receipt.journal_basis
    ; f_journal_after, digest receipt.journal_after
    ; f_effect_index, `Int receipt.effect_index
    ; f_sources, `List (List.map source receipt.sources)
    ]
;;

let ordinary_id_field name fields =
  let* value = wire_string_field name fields in
  if is_ordinary_memory_id value then Ok value
  else wire_fail [ Wire_field name ] (Not_a_memory_id value)
;;

let world_promotion_source_of_json = function
  | `Assoc fields ->
    let formation = List.assoc_opt f_formation fields in
    let names = [ f_memory_id; f_fact_version; f_turn_refs ] in
    let* () =
      exact_field_names_result (if Option.is_some formation then f_formation :: names else names) fields
    in
    let* memory_id = ordinary_id_field f_memory_id fields in
    let* fact_version = ordinary_id_field f_fact_version fields in
    let* turn_refs = wire_list_field f_turn_refs fields in
    let rec parse_refs index acc = function
      | [] -> Ok (List.rev acc)
      | `String raw :: rest ->
        (match Ids.Turn_ref.of_string raw with
         | Some turn -> parse_refs (index + 1) (turn :: acc) rest
         | None -> wire_at_element f_turn_refs index (wire_here (Not_a_turn_ref raw)))
      | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) :: _ ->
        wire_at_element f_turn_refs index (wire_here Expected_string)
    in
    let* turn_refs = parse_refs 0 [] turn_refs in
    let* formation =
      match formation with
      | None -> Ok None
      | Some raw ->
        let* proof = wire_at (Wire_field f_formation) (Keeper_memory_formation_proof.of_json raw) in
        if String.equal (memory_id_of_claim proof.claim) memory_id then Ok (Some proof)
        else wire_fail [Wire_field f_formation; Wire_field wire_field_claim]
            (Unknown_token "source claim does not match its memory ID")
    in
    Ok { memory_id; fact_version; turn_refs; formation }
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;

let world_promotion_receipt_of_json = function
  | `Assoc fields ->
    let* () =
      exact_field_names_result
        [ f_question_id; f_snapshot_sha256; f_snapshot_revision; f_journal_seq
        ; f_journal_basis; f_journal_after; f_effect_index; f_sources
        ] fields
    in
    let* halves = wire_list_field f_question_id fields in
    let* question_id =
      match halves with
      | [ `String front; `String back ] ->
        (match Librarian_question_id.of_halves ~front ~back with
         | Some id -> Ok id
         | None -> wire_fail [ Wire_field f_question_id ] (Unknown_token "invalid question ID"))
      | [] | _ :: _ -> wire_fail [ Wire_field f_question_id ] (Unknown_token "expected two question ID halves")
    in
    let digest_field name =
      let* value = wire_string_field name fields in
      match Digest.digest_of_hex value with
      | Ok digest -> Ok digest
      | Error (_ : string) -> wire_fail [ Wire_field name ] (Unknown_token value)
    in
    let integer name ~valid ~reason =
      let* value = wire_int_field name fields in
      if valid value then Ok value else wire_fail [ Wire_field name ] reason
    in
    let* snapshot_sha256 = digest_field f_snapshot_sha256 in
    let* snapshot_revision = integer f_snapshot_revision ~valid:(fun n -> n >= 0) ~reason:Negative in
    let* journal_seq = integer f_journal_seq ~valid:(fun n -> n > 0) ~reason:Not_positive in
    let* journal_basis = digest_field f_journal_basis in
    let* journal_after = digest_field f_journal_after in
    let* effect_index = integer f_effect_index ~valid:(fun n -> n >= 0) ~reason:Negative in
    let* sources = wire_list_field f_sources fields in
    let rec parse_sources index acc = function
      | [] -> Ok (List.rev acc)
      | raw :: rest ->
        let* source = wire_at_element f_sources index (world_promotion_source_of_json raw) in
        parse_sources (index + 1) (source :: acc) rest
    in
    (match sources with
     | [] -> wire_fail [ Wire_field f_sources ] Empty_list
     | _ :: _ ->
       let* sources = parse_sources 0 [] sources in
       Ok { question_id; snapshot_sha256; snapshot_revision; journal_seq; journal_basis
          ; journal_after; effect_index; sources })
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;

let f_source_fact_ids = "source_fact_ids"
let f_claim = wire_field_claim
let f_category = wire_field_category
let f_facets = "facets"
let f_scope = "scope"

let world_promotion_fields = [ f_source_fact_ids; f_claim; f_category; f_facets; f_scope ]

let world_promotion_to_json (p : world_promotion) =
  `Assoc
    ([ f_source_fact_ids, `List (List.map (fun id -> `String id) p.source_fact_ids)
     ; f_claim, `String p.claim
     ; f_category, `String (category_to_string p.category)
     ; f_facets, `List (List.map (fun f -> `String f) p.facets)
     ; f_scope, `String p.scope
     ]
     @ (match p.receipt with
        | None -> []
        | Some receipt -> [ f_receipt, world_promotion_receipt_to_json receipt ]))
;;

let decode_string_list field ~validate fields =
  let* items = wire_list_field field fields in
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | `String s :: rest ->
      let* v = wire_at_element field idx (validate s) in
      loop (idx + 1) (v :: acc) rest
    | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) :: _ ->
      wire_at_element field idx (wire_here Expected_string)
  in
  loop 0 [] items
;;

let world_promotion_of_json = function
  | `Assoc fields ->
    let has_receipt = List.mem_assoc f_receipt fields in
    let expected = if has_receipt then f_receipt :: world_promotion_fields else world_promotion_fields in
    let* () = exact_field_names_result expected fields in
    let* source_fact_ids =
      decode_string_list f_source_fact_ids
        ~validate:(fun id -> if is_memory_id id then Ok id else wire_here (Not_a_memory_id id))
        fields
    in
    let* () =
      match source_fact_ids with
      | [] -> wire_fail [ Wire_field f_source_fact_ids ] Empty_list
      | _ :: _ -> Ok ()
    in
    let* claim = wire_string_field f_claim fields in
    let* () =
      if String.equal (String.trim claim) ""
      then wire_fail [ Wire_field f_claim ] Blank_string
      else Ok ()
    in
    let* category_token = wire_string_field f_category fields in
    let* category =
      match category_of_string category_token with
      | Some c -> Ok c
      | None -> wire_fail [ Wire_field f_category ] (Unknown_token category_token)
    in
    let* facets =
      decode_string_list f_facets
        ~validate:(fun f ->
          if String.equal (String.trim f) "" then wire_here Blank_string else Ok f)
        fields
    in
    let* scope = wire_string_field f_scope fields in
    let* () =
      if String.equal (String.trim scope) ""
      then wire_fail [ Wire_field f_scope ] Blank_string
      else Ok ()
    in
    let* receipt =
      if has_receipt then
        let* raw = wire_json_field f_receipt fields in
        let* receipt = wire_at (Wire_field f_receipt) (world_promotion_receipt_of_json raw) in
        let captured_source_ids = List.map (fun source -> source.memory_id) receipt.sources in
        if not (List.equal String.equal source_fact_ids captured_source_ids)
        then wire_fail [ Wire_field f_receipt; Wire_field f_sources ]
               (Unknown_token "source IDs do not match the promotion")
        else Ok (Some receipt)
      else Ok None
    in
    Ok { source_fact_ids; claim; category; facets; scope; receipt }
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;
