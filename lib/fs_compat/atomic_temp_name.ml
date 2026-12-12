let prefix = ".atomic_"
let suffix = ".tmp"

let atomic_prep_prefix = ".prep_atomic_"

let private_jsonl_prep_prefix = ".private_jsonl_prep_"
let private_jsonl_prep_suffix = ".prep"

let private_jsonl_stage_prefix = ".private_jsonl_"
let private_jsonl_stage_suffix = ".stage"

let has_prefix_and_suffix ~prefix ~suffix name =
  String.length name >= String.length prefix + String.length suffix
  && String.starts_with name ~prefix
  && String.ends_with ~suffix name
;;

let is_atomic_tmp_name name =
  has_prefix_and_suffix ~prefix ~suffix name
;;

let is_atomic_prep_name name =
  has_prefix_and_suffix ~prefix:atomic_prep_prefix ~suffix name
;;

let is_private_jsonl_prep_name name =
  has_prefix_and_suffix
    ~prefix:private_jsonl_prep_prefix
    ~suffix:private_jsonl_prep_suffix
    name
;;

let is_private_jsonl_stage_name name =
  has_prefix_and_suffix
    ~prefix:private_jsonl_stage_prefix
    ~suffix:private_jsonl_stage_suffix
    name
;;

let is_name name =
  is_atomic_tmp_name name || is_private_jsonl_stage_name name
;;

(* Uuidm accepts trailing input. Rebuild the whole name with the writer's
   formatter so that only actual stage names and their case aliases match. *)
let is_publication_stage name =
  let module Record = Capability_recovery_record in
  match Uuidm.of_string ~pos:(String.length Record.stage_prefix) name with
  | None -> false
  | Some id -> String.equal (Record.stage_name id) (String.lowercase_ascii name)
;;

let is_unpublished_write_name name =
  is_name name || is_atomic_prep_name name || is_private_jsonl_prep_name name
  || is_publication_stage name
;;
