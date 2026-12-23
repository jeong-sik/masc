module FC = Patchbay_first_class
module J = Patch_walk_store_json

open Result.Syntax

type t =
  { patch_id : FC.slug
  ; walk_id : FC.slug
  ; event_id : string
  }

let make ~patch_id ~walk_id ~event_id =
  if String_util.is_blank event_id
  then Error "walk event_id must not be blank"
  else Ok { patch_id; walk_id; event_id }

let of_strings ~patch_id ~walk_id ~event_id =
  let* patch_id = FC.validate_slug patch_id in
  let* walk_id = FC.validate_slug walk_id in
  make ~patch_id ~walk_id ~event_id

let equal a b =
  FC.equal_slug a.patch_id b.patch_id
  && FC.equal_slug a.walk_id b.walk_id
  && String.equal a.event_id b.event_id

let sha256_hex data =
  data |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex

let len_prefixed parts =
  let buf = Buffer.create 96 in
  List.iter
    (fun part -> Printf.bprintf buf "%d:%s" (String.length part) part)
    parts;
  Buffer.contents buf

let digest_fields parts = sha256_hex (len_prefixed parts)

let hex key =
  digest_fields
    [ FC.slug_to_string key.patch_id
    ; FC.slug_to_string key.walk_id
    ; key.event_id
    ]

let receipt_id_prefix = "patch-walk:"
let receipt_id key = receipt_id_prefix ^ hex key
let output_event_id key = "pb-walk-" ^ hex key

let hex_length = 64

let is_hex s =
  String.length s = hex_length
  && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) s

let hex_of_receipt_id id =
  let prefix = String.length receipt_id_prefix in
  if String.length id = prefix + hex_length
     && String.equal (String.sub id 0 prefix) receipt_id_prefix
  then
    let hex = String.sub id prefix hex_length in
    if is_hex hex then Some hex else None
  else None

let hex_json_stems names =
  List.filter_map
    (fun name ->
      match Filename.chop_suffix_opt ~suffix:".json" name with
      | Some stem when is_hex stem -> Some stem
      | Some _ | None -> None)
    names

type policy =
  { decl_hash : string
  ; tools : Patch_walk_laws.walk_tool list
  ; memory_rev : string option
  ; review : policy option
  }

let make_policy ~decl_hash ~tools ~memory_rev ~review =
  let blank_memory_rev =
    match memory_rev with
    | Some rev -> String_util.is_blank rev
    | None -> false
  in
  let reviewer_is_reviewed =
    match review with
    | Some reviewer -> Option.is_some reviewer.review
    | None -> false
  in
  if String_util.is_blank decl_hash
  then Error "walk policy decl_hash must not be blank"
  else if blank_memory_rev
  then Error "walk policy memory_rev must not be blank"
  else if reviewer_is_reviewed
  then Error "walk policy review must not name a reviewer of its own"
  else
    Ok { decl_hash; tools = Patch_walk_laws.run_tools tools; memory_rev; review }

let rec equal_policy a b =
  String.equal a.decl_hash b.decl_hash
  && List.equal Patch_walk_laws.walk_tool_eqb a.tools b.tools
  && Option.equal String.equal a.memory_rev b.memory_rev
  && Option.equal equal_policy a.review b.review

(* JSON has [null] for a walk without memory. A walk without a reviewer has
   no [review] member. Receipts are never deleted, and one written when no
   walk named a reviewer has no such member either: it reads as what it is,
   the receipt of a walk without a reviewer. *)
let rec policy_to_yojson p =
  `Assoc
    ([ ("decl_hash", `String p.decl_hash)
     ; ( "tools"
       , `List
           (List.map (fun t -> `String (Patch_walk_names.walk_tool_name t)) p.tools) )
     ; ( "memory_rev"
       , match p.memory_rev with
         | Some rev -> `String rev
         | None -> `Null )
     ]
     @
     match p.review with
     | Some reviewer -> [ ("review", policy_to_yojson reviewer) ]
     | None -> [])

let rec policy_of ~context json =
  let* fields =
    J.fields ~context ~allowed:[ "decl_hash"; "tools"; "memory_rev"; "review" ] json
  in
  let* decl_hash = J.req_non_blank ~context fields "decl_hash" in
  let* items = J.req_list ~context fields "tools" in
  let* tools =
    J.map_result
      (fun item ->
        let* name = J.string ~context "tools" item in
        J.named ~context ~what:"walk tool" Patch_walk_names.walk_tool_of_name name)
      items
  in
  let* memory_rev = J.req_non_blank_option ~context fields "memory_rev" in
  let* review =
    match List.assoc_opt "review" fields with
    | None -> Ok None
    | Some reviewer ->
      Result.map Option.some (policy_of ~context:(context ^ ".review") reviewer)
  in
  let* policy = make_policy ~decl_hash ~tools ~memory_rev ~review in
  (* A stored list that is not in the laws' order was not written here. *)
  if List.equal Patch_walk_laws.walk_tool_eqb policy.tools tools
  then Ok policy
  else Error (context ^ ".tools: not in the walk laws' order")

let policy_of_yojson json = policy_of ~context:"policy" json

let to_fields key =
  [ ("patch_id", `String (FC.slug_to_string key.patch_id))
  ; ("walk_id", `String (FC.slug_to_string key.walk_id))
  ; ("event_id", `String key.event_id)
  ]

let of_fields ~context fields =
  let* patch_id = J.req_string ~context fields "patch_id" in
  let* walk_id = J.req_string ~context fields "walk_id" in
  let* event_id = J.req_string ~context fields "event_id" in
  Result.map_error
    (fun detail -> Printf.sprintf "%s: %s" context detail)
    (of_strings ~patch_id ~walk_id ~event_id)
