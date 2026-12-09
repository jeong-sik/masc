open Patchbay_strict_json

type kind =
  | Task
  | Board_post
  | Measurement

let kind_to_string = function
  | Task -> "task"
  | Board_post -> "board_post"
  | Measurement -> "measurement"

(* Every kind once: a row's tag is read back by the kind that writes it. *)
let kinds = [ Task; Board_post; Measurement ]

let kind_of_string tag =
  List.find_opt (fun kind -> String.equal (kind_to_string kind) tag) kinds

let compare_kind a b =
  let rank = function
    | Task -> 0
    | Board_post -> 1
    | Measurement -> 2
  in
  Int.compare (rank a) (rank b)

(* Whether the last content of a kind is kept. A Board post id is new every
   time, so its content can never come again. *)
let keeps_content = function
  | Task | Measurement -> true
  | Board_post -> false

module String_map = Map.Make (String)

(* (Keeper, kind, ref id) of a kept content. *)
module Content_key = struct
  type t = string * kind * string

  let compare (k1, kind1, r1) (k2, kind2, r2) =
    let c = String.compare k1 k2 in
    if c <> 0 then
      c
    else
      let c = compare_kind kind1 kind2 in
      if c <> 0 then c else String.compare r1 r2
end

module Content_map = Map.Make (Content_key)

type t = {
  keepers : string String_map.t;
  contents : string Content_map.t;
}

let empty = { keepers = String_map.empty; contents = Content_map.empty }

(* Length-prefixed parts, so no two part lists hash the same input. *)
let digest_parts parts =
  let buf = Buffer.create 128 in
  List.iter
    (fun part ->
      Buffer.add_string buf (string_of_int (String.length part));
      Buffer.add_char buf ':';
      Buffer.add_string buf part;
      Buffer.add_char buf ';')
    parts;
  Agent_core_sha256.(digest_string (Buffer.contents buf) |> to_hex)

let empty_digest = digest_parts [ "patchbay-progress"; "empty" ]

let keeper_digest t ~keeper_name =
  match String_map.find_opt keeper_name t.keepers with
  | Some digest -> digest
  | None -> empty_digest

let group_digest t ~members =
  members
  |> List.sort_uniq String.compare
  |> List.concat_map (fun keeper_name ->
         [ keeper_name; keeper_digest t ~keeper_name ])
  |> List.cons "patchbay-group-progress"
  |> digest_parts

let is_blank s = String.equal (String.trim s) ""

let content_seen t ~keeper_name ~kind ~ref_id ~content_digest :
    Patchbay_wake_laws.content_seen =
  match Content_map.find_opt (keeper_name, kind, ref_id) t.contents with
  | None -> Patchbay_wake_laws.Content_unseen
  | Some last ->
      if String.equal last content_digest then
        Patchbay_wake_laws.Content_same
      else
        Patchbay_wake_laws.Content_changed

let record t ~keeper_name ~kind ~ref_id ~content_digest =
  if is_blank keeper_name || is_blank ref_id || is_blank content_digest then
    Error
      (Printf.sprintf
         "patchbay progress: blank keeper %S, ref id %S or content digest %S"
         keeper_name ref_id content_digest)
  else
    let step =
      Patchbay_wake_laws.progress_of
        (content_seen t ~keeper_name ~kind ~ref_id ~content_digest)
    in
    match step with
    | Patchbay_wake_laws.Skip_progress -> Ok (t, step)
    | Patchbay_wake_laws.Count_progress ->
        let next =
          digest_parts
            [
              "patchbay-progress-step";
              keeper_digest t ~keeper_name;
              kind_to_string kind;
              ref_id;
              content_digest;
            ]
        in
        let contents =
          if keeps_content kind then
            Content_map.add (keeper_name, kind, ref_id) content_digest
              t.contents
          else
            t.contents
        in
        Ok
          ( { keepers = String_map.add keeper_name next t.keepers; contents },
            step )

let forget_keeper t ~keeper_name =
  {
    keepers = String_map.remove keeper_name t.keepers;
    contents =
      Content_map.filter
        (fun (keeper, _, _) _ -> not (String.equal keeper keeper_name))
        t.contents;
  }

let forget_task t ~task_id =
  {
    t with
    contents =
      Content_map.filter
        (fun (_, kind, ref_id) _ ->
          match kind with
          | Task -> not (String.equal ref_id task_id)
          | Board_post | Measurement -> true)
        t.contents;
  }

(* The content last counted for each (Keeper, kind, ref id). The kind is a
   tag in the row, so a kind added later needs no new state version. *)
let contents_field = "last_contents"

let to_yojson t : Yojson.Safe.t =
  `Assoc
    [
      ( "keepers",
        `List
          (String_map.bindings t.keepers
          |> List.map (fun (keeper_name, digest) ->
                 `Assoc
                   [
                     ("keeper_name", `String keeper_name);
                     ("digest", `String digest);
                   ])) );
      ( contents_field,
        `List
          (Content_map.bindings t.contents
          |> List.map (fun ((keeper_name, kind, ref_id), digest) ->
                 `Assoc
                   [
                     ("keeper_name", `String keeper_name);
                     ("kind", `String (kind_to_string kind));
                     ("ref_id", `String ref_id);
                     ("digest", `String digest);
                   ])) );
    ]

let decode_keeper_row i row =
  let ctx = Printf.sprintf "progress.keepers[%d]" i in
  let* fields = expect_assoc ~ctx row in
  let* () =
    check_allowed_fields ~ctx ~allowed:[ "keeper_name"; "digest" ] fields
  in
  let* keeper_name = require_non_blank_string ~ctx fields "keeper_name" in
  let+ digest = require_sha256_hex ~ctx fields "digest" in
  (keeper_name, digest)

let decode_content_row i row =
  let ctx = Printf.sprintf "progress.%s[%d]" contents_field i in
  let* fields = expect_assoc ~ctx row in
  let* () =
    check_allowed_fields ~ctx
      ~allowed:[ "keeper_name"; "kind"; "ref_id"; "digest" ]
      fields
  in
  let* keeper_name = require_non_blank_string ~ctx fields "keeper_name" in
  let* kind_tag = require_string ~ctx fields "kind" in
  let* kind =
    match kind_of_string kind_tag with
    | None -> Error (Printf.sprintf "%s.kind: unknown kind '%s'" ctx kind_tag)
    | Some kind ->
        if keeps_content kind then
          Ok kind
        else
          Error
            (Printf.sprintf "%s.kind: a %s content is never kept" ctx kind_tag)
  in
  let* ref_id = require_non_blank_string ~ctx fields "ref_id" in
  let+ digest = require_non_blank_string ~ctx fields "digest" in
  ((keeper_name, kind, ref_id), digest)

let of_yojson json =
  let ctx = "progress" in
  let* fields = expect_assoc ~ctx json in
  let* () =
    check_allowed_fields ~ctx ~allowed:[ "keepers"; contents_field ] fields
  in
  let* keeper_rows = require_list ~ctx fields "keepers" in
  let* keeper_entries = map_result_indexed decode_keeper_row keeper_rows in
  let* content_rows = require_list ~ctx fields contents_field in
  let* content_entries = map_result_indexed decode_content_row content_rows in
  let* keepers =
    List.fold_left
      (fun acc (keeper_name, digest) ->
        let* map = acc in
        if String_map.mem keeper_name map then
          Error
            (Printf.sprintf "progress.keepers: duplicate keeper '%s'" keeper_name)
        else
          Ok (String_map.add keeper_name digest map))
      (Ok String_map.empty) keeper_entries
  in
  let+ contents =
    List.fold_left
      (fun acc (((keeper_name, kind, ref_id) as key), digest) ->
        let* map = acc in
        if Content_map.mem key map then
          Error
            (Printf.sprintf "progress.%s: duplicate (%s, %s, %s)" contents_field
               keeper_name (kind_to_string kind) ref_id)
        else if not (String_map.mem keeper_name keepers) then
          Error
            (Printf.sprintf
               "progress.%s: keeper '%s' has counted content but no digest"
               contents_field keeper_name)
        else
          Ok (Content_map.add key digest map))
      (Ok Content_map.empty) content_entries
  in
  { keepers; contents }
