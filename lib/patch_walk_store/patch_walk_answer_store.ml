module E = Patch_walk_store_error
module J = Patch_walk_store_json
module K = Patch_walk_key

open Result.Syntax

let schema_version = 1

type answer_ref =
  { key : K.t
  ; digest : string
  }

let answer_ref ~key ~digest =
  if String_util.is_lowercase_sha256_hex digest
  then Ok { key; digest }
  else Error (Printf.sprintf "answer digest %S is not 64 lowercase hex" digest)

let equal_answer_ref a b = K.equal a.key b.key && String.equal a.digest b.digest

type review =
  | Unreviewed
  | Passed

type answer =
  { answer_ref : answer_ref
  ; input_rev : string
  ; policy : K.policy
  ; body : string
  ; sources : string list
  ; review : review
  }

let passed_name = "pass"

(* An answer of a walk that names a reviewer is stored only once its one
   verdict is [Pass]; an answer of a walk that names none was never
   reviewed. *)
let review_fits ~(policy : K.policy) review =
  match (review, policy.review) with
  | Unreviewed, None | Passed, Some _ -> true
  | Unreviewed, Some _ | Passed, None -> false

let answers_dir ~masc_dir =
  Filename.concat (Filename.concat masc_dir Masc_entry.(name Patchbay)) "walk-answers"

let key_dir ~masc_dir ~key_hex = Filename.concat (answers_dir ~masc_dir) key_hex

let answer_path ~masc_dir r =
  Filename.concat (key_dir ~masc_dir ~key_hex:(K.hex r.key)) (r.digest ^ ".json")

(* The bytes are the canonical form: the same answer always serialises to
   the same bytes, so its digest names it. *)
let encode ~key ~input_rev ~policy ~body ~sources ~review =
  Yojson.Safe.to_string
    (`Assoc
      ((("schema_version", `Int schema_version) :: K.to_fields key)
       @ [ ("input_rev", `String input_rev)
         ; ("policy", K.policy_to_yojson policy)
         ; ("body", `String body)
         ]
       @ (match sources with
          | [] -> []
          | _ :: _ -> [ ("sources", `List (List.map (fun host -> `String host) sources)) ])
       @
       match review with
       | Passed -> [ ("review", `String passed_name) ]
       | Unreviewed -> []))
  ^ "\n"

let allowed_keys =
  [ "schema_version"; "patch_id"; "walk_id"; "event_id"; "input_rev"; "policy"
  ; "body"; "sources"; "review" ]

let decode ~path (r : answer_ref) raw =
  let context = "walk_answer" in
  let parsed =
    let* json = J.parse ~context raw in
    let* fields = J.fields ~context ~allowed:allowed_keys json in
    let* () = J.check_schema ~context ~expected:schema_version fields in
    let* key = K.of_fields ~context fields in
    let* input_rev = J.req_non_blank ~context fields "input_rev" in
    let* policy_json = J.field ~context fields "policy" in
    let* policy = K.policy_of_yojson policy_json in
    let* body = J.req_string ~context fields "body" in
    let* sources =
      if List.mem_assoc "sources" fields
      then
        let* hosts = J.req_list ~context fields "sources" in
        J.map_result (J.string ~context "sources") hosts
      else Ok []
    in
    let* review =
      match List.assoc_opt "review" fields with
      | None -> Ok Unreviewed
      | Some value ->
        let* name = J.string ~context "review" value in
        if String.equal name passed_name
        then Ok Passed
        else Error (Printf.sprintf "%s.review: unknown verdict %S" context name)
    in
    if review_fits ~policy review
    then Ok (key, { answer_ref = r; input_rev; policy; body; sources; review })
    else Error (context ^ ".review: not what the policy's reviewer allows")
  in
  match parsed with
  | Error detail -> Error (E.Corrupt { path; detail })
  | Ok (key, answer) ->
    if K.equal key r.key
    then Ok answer
    else
      Error
        (E.Identity_mismatch
           { path; detail = "the answer names " ^ K.receipt_id key })

let read ~masc_dir r =
  let path = answer_path ~masc_dir r in
  E.guard_io ~path (fun () ->
      match Fs_compat.load_file_opt path with
      | None -> Error (E.Answer_missing { path })
      | Some raw ->
        let actual = Agent_core_sha256.hex raw in
        if String.equal actual r.digest
        then decode ~path r raw
        else Error (E.Digest_mismatch { path; expected = r.digest; actual }))

let write ~masc_dir ~key ~input_rev ~policy ~body ~sources ~review =
  if String_util.is_blank input_rev
  then Error (E.Bad_input "walk answer input_rev must not be blank")
  else if not (review_fits ~policy review)
  then
    Error
      (E.Bad_input
         "walk answer review must be Passed for a walk that names a reviewer \
          and Unreviewed for one that names none")
  else
    let sources = List.sort_uniq String.compare sources in
    let bytes = encode ~key ~input_rev ~policy ~body ~sources ~review in
    let r = { key; digest = Agent_core_sha256.hex bytes } in
    let path = answer_path ~masc_dir r in
    let* created = Patch_walk_store_write.create ~path bytes in
    match created with
    | Patch_walk_store_write.Created -> Ok r
    | Patch_walk_store_write.Name_taken ->
      (* A rerun wrote the same answer before, or the file holds bytes that
         do not hash to its name. *)
      E.guard_io ~path (fun () ->
          match Fs_compat.load_file_opt path with
          | Some existing when String.equal existing bytes -> Ok r
          | Some _ -> Error (E.Answer_conflict { path })
          | None ->
            Error
              (E.Io { path; detail = "the answer vanished after its name was taken" }))

let find_complete ~masc_dir ~key ~input_rev ~policy =
  let dir = key_dir ~masc_dir ~key_hex:(K.hex key) in
  let* names = E.list_dir ~path:dir in
  let* answers =
    J.map_result
      (fun digest -> read ~masc_dir { key; digest })
      (K.hex_json_stems names)
  in
  let matching =
    List.filter
      (fun a -> String.equal a.input_rev input_rev && K.equal_policy a.policy policy)
      answers
  in
  (* Several can be left by runs that each wrote an answer before any of
     them settled. Nothing was sent from any of them, as the receipt is
     still Claimed, so every restart takes the same one: the least digest. *)
  match
    List.sort
      (fun a b -> String.compare a.answer_ref.digest b.answer_ref.digest)
      matching
  with
  | [] -> Ok None
  | least :: _ -> Ok (Some least)
