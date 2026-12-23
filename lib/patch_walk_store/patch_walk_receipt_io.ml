(* Reading and writing one walk receipt file, and asking the walk laws about
   a step. The steps themselves are in [Patch_walk_receipt] and
   [Patch_walk_restart]; each runs these inside [Patch_walk_store_lock]. *)

module A = Patch_walk_answer_store
module R = Patch_walk_receipt_record
module E = Patch_walk_store_error
module J = Patch_walk_store_json
module K = Patch_walk_key
module L = Patch_walk_laws

open Result.Syntax

(* A time is written to JSON as a number; NaN and the infinities have no
   JSON form, so they are refused before anything is written. *)
let check_time ~what t =
  if Float.is_finite t
  then Ok ()
  else Error (E.Bad_input (Printf.sprintf "walk %s must be a finite time" what))

let rank = function
  | L.Receipt_absent -> 0
  | L.Receipt_claimed -> 1
  | L.Receipt_settled -> 2
  | L.Receipt_emitted -> 3

(* Every step is taken only when the laws move [at] to the stage the step
   writes. *)
let ask_law ~receipt_id ~at ~step ~expect =
  match L.receipt_next at step with
  | None -> Error (E.Step_refused { receipt_id; at; step })
  | Some next when rank next = rank expect -> Ok ()
  | Some next ->
    Error
      (E.Law_disagrees
         { receipt_id
         ; detail =
             Printf.sprintf "%s on %s gave %s, not %s" (J.step_to_string step)
               (J.receipt_to_string at) (J.receipt_to_string next)
               (J.receipt_to_string expect)
         })

let disagrees ~receipt_id detail = Error (E.Law_disagrees { receipt_id; detail })

let path_of ~masc_dir key = R.path_of_hex ~masc_dir (K.hex key)
let encode r = Yojson.Safe.to_string (R.to_yojson r) ^ "\n"

let read_hex ~masc_dir hex =
  let path = R.path_of_hex ~masc_dir hex in
  if not (String_util.is_lowercase_sha256_hex hex)
  then Error (E.Bad_input (Printf.sprintf "%S is not a receipt hex" hex))
  else
    E.guard_io ~path (fun () ->
        match Fs_compat.load_file_opt path with
        | None -> Ok None
        | Some raw -> (
          match Result.bind (J.parse ~context:"walk_receipt" raw) R.of_yojson with
          | Error detail -> Error (E.Corrupt { path; detail })
          | Ok r ->
            if String.equal (K.hex r.key) hex
            then Ok (Some r)
            else
              Error
                (E.Identity_mismatch
                   { path; detail = "the receipt names " ^ K.receipt_id r.key })))

let read ~masc_dir key =
  let* found = read_hex ~masc_dir (K.hex key) in
  match found with
  | None -> Ok None
  | Some r when K.equal r.key key -> Ok (Some r)
  | Some r ->
    Error
      (E.Identity_mismatch
         { path = path_of ~masc_dir key
         ; detail = "the receipt names " ^ K.receipt_id r.key
         })

let current ~masc_dir key =
  let* found = read ~masc_dir key in
  match found with
  | Some r -> Ok r
  | None -> Error (E.Receipt_missing { receipt_id = K.receipt_id key })

(* A stored answer says whether its review passed it; the result must say
   the same. *)
let kind_agrees (answer : A.answer) result =
  match result with
  | R.Answered _ -> (
    match answer.review with
    | A.Unreviewed -> true
    | A.Passed -> false)
  | R.Answered_reviewed _ -> (
    match answer.review with
    | A.Passed -> true
    | A.Unreviewed -> false)
  | R.Blocked _ | R.Failed _ -> false

(* An answered result names an answer of this key, written for the claim's
   input and policy, whose bytes still hash to the ref. A walk that names a
   reviewer has only passed answers stored for its policy, so its receipt
   never takes a plain [Answered]. *)
let check_answer ~masc_dir ~receipt_id (current : R.t) result =
  match R.answer_of result with
  | None -> Ok ()
  | Some r ->
    if not (K.equal r.A.key current.key)
    then
      Error
        (E.Identity_mismatch
           { path = path_of ~masc_dir current.key
           ; detail = "the answer ref names " ^ K.receipt_id r.A.key
           })
    else
      let* answer = A.read ~masc_dir r in
      if String.equal answer.A.input_rev (R.input_rev current.claim.input)
         && K.equal_policy answer.A.policy current.claim.policy
         && kind_agrees answer result
      then Ok ()
      else Error (E.Answer_off_claim { receipt_id })

let replace ~masc_dir (r : R.t) =
  Patch_walk_store_write.replace ~path:(path_of ~masc_dir r.key) (encode r)

let create ~masc_dir (r : R.t) =
  Patch_walk_store_write.create ~path:(path_of ~masc_dir r.key) (encode r)
