module Types = Keeper_memory_os_types
module Sha256 = Agent_core_sha256

type digest =
  { keeper_id : string
  ; revision : int
  ; digest_sha256 : string
  ; fact_count : int
  ; derived_count : int
  ; rendered : string
  ; emitted_memory_ids : string list
  }

let suffix = ".memory-digest.json"
let default_max_rendered_bytes = 8_192

let path_for_keepers_dir ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ suffix)
;;

let provenance_tag (basis : Types.basis) =
  match basis with
  | Observed Transcript -> ""
  | Observed (Personal _) -> " [personal]"
  | Observed (Board { post_id; comment_id }) ->
    let pid = Board_types.Post_id.to_string post_id in
    (match comment_id with
     | None -> Printf.sprintf " [board:%s]" pid
     | Some cid ->
       Printf.sprintf " [board:%s/%s]" pid (Board_types.Comment_id.to_string cid))
  | Derived derivations ->
    let premise_count =
      List.fold_left
        (fun acc (d : Types.derivation) -> acc + List.length d.premise_ids)
        0
        derivations
    in
    let rules =
      derivations
      |> List.map (fun (d : Types.derivation) -> d.rule_id)
      |> List.sort_uniq String.compare
      |> String.concat ","
    in
    Printf.sprintf " [derived(%s) from %d premise(s)]" rules premise_count
;;

let basis_rank = function
  | Types.Derived _ -> 0
  | Types.Observed _ -> 1
;;

let format_version = 2

let canonical_facts facts =
  facts
  |> List.filter Types.is_ordinary
  |> List.map (fun fact -> Types.memory_id fact, fact)
  |> List.sort (fun (a_id, (a : Types.fact)) (b_id, (b : Types.fact)) ->
    let by_basis = Int.compare (basis_rank a.basis) (basis_rank b.basis) in
    if by_basis <> 0
    then by_basis
    else
      let by_category =
        String.compare (Types.category_to_string a.category) (Types.category_to_string b.category)
      in
      if by_category <> 0 then by_category else String.compare a_id b_id)
;;

let content_sha256 ~max_bytes ~keeper_id ~revision facts =
  let ctx = Sha256.init () in
  let ctx =
    Sha256.feed_string ctx
      (Printf.sprintf "format=%d\n%s\nrev=%d\nmax=%d\n"
         format_version keeper_id revision max_bytes)
  in
  let ctx =
    List.fold_left
      (fun ctx (id, (fact : Types.fact)) ->
         Sha256.feed_string ctx
           (Printf.sprintf "%s|%s|%s\n"
              (Types.category_to_string fact.category)
              id
              (Yojson.Safe.to_string (Types.basis_to_json fact.basis))))
      ctx
      facts
  in
  Sha256.get ctx |> Sha256.to_hex
;;

let render_bounded_lines ~header ~max_bytes facts =
  let footer_reserve = 96 in
  let budget = max (String.length header + footer_reserve) max_bytes in
  let rec loop lines emitted used remaining =
    match remaining with
    | [] -> List.rev lines, List.rev emitted
    | ((id, (fact : Types.fact)) as row) :: rest ->
      let line =
        Printf.sprintf "- [%s memory_id=%s] %s%s"
          (Types.category_to_string fact.category)
          id
          fact.claim
          (provenance_tag fact.basis)
      in
      let next_used = used + 1 + String.length line in
      let reserve_needed = if rest = [] then 0 else footer_reserve in
      if next_used + reserve_needed <= budget
      then loop (line :: lines) (row :: emitted) next_used rest
      else
        let omitted = 1 + List.length rest in
        let overflow_line =
          Printf.sprintf
            "- ... (+%d more fact(s) in this epoch; query with keeper_memory_search)"
            omitted
        in
        List.rev (overflow_line :: lines), List.rev emitted
  in
  let lines, emitted = loop [] [] (String.length header) facts in
  header ^ "\n" ^ String.concat "\n" lines, emitted
;;

let compile_canonical ~max_bytes ~keeper_id ~revision ~digest_sha256 sorted =
  let fact_count = List.length sorted in
  let derived_count =
    List.fold_left
      (fun acc (_, (f : Types.fact)) ->
         match f.basis with
         | Derived _ -> acc + 1
         | Observed _ -> acc)
      0
      sorted
  in
  let short_hash =
    if String.length digest_sha256 >= 12 then String.sub digest_sha256 0 12 else digest_sha256
  in
  let header =
    Printf.sprintf
      "Current ordinary memory digest (epoch revision=%d; %d stored facts; %d derived; sha256=%s; frozen until next Librarian commit):"
      revision fact_count derived_count short_hash
  in
  let rendered, emitted =
    match sorted with
    | [] ->
      ( header
        ^ "\nNo ordinary facts are current; earlier ordinary Recall facts are historical."
      , [] )
    | facts -> render_bounded_lines ~header ~max_bytes facts
  in
  ( { keeper_id
    ; revision
    ; digest_sha256
    ; fact_count
    ; derived_count
    ; rendered
    ; emitted_memory_ids = List.map fst emitted
    }
  , emitted )
;;

let compile_bounded ~max_bytes ~keeper_id ~revision ~facts =
  let canonical = canonical_facts facts in
  let digest_sha256 = content_sha256 ~max_bytes ~keeper_id ~revision canonical in
  fst (compile_canonical ~max_bytes ~keeper_id ~revision ~digest_sha256 canonical)
;;

let compile ~keeper_id ~revision ~facts =
  compile_bounded ~max_bytes:default_max_rendered_bytes ~keeper_id ~revision ~facts
;;

let rendered_projection_sha256 rendered emitted_memory_ids =
  let ctx = Sha256.feed_string (Sha256.init ()) (Printf.sprintf "%d\n" (String.length rendered)) in
  let ctx = Sha256.feed_string ctx rendered in
  (* Each ID has the same width. Bind their order and count to the exact text. *)
  let ctx = List.fold_left (fun ctx id -> Sha256.feed_string ctx id) ctx emitted_memory_ids in
  Sha256.get ctx |> Sha256.to_hex
;;

let to_json (d : digest) =
  `Assoc
    [ "format_version", `Int format_version
    ; "keeper_id", `String d.keeper_id
    ; "revision", `Int d.revision
    ; "digest_sha256", `String d.digest_sha256
    ; "fact_count", `Int d.fact_count
    ; "derived_count", `Int d.derived_count
    ; "rendered", `String d.rendered
    ; "emitted_memory_ids", `List (List.map (fun id -> `String id) d.emitted_memory_ids)
    ; "rendered_projection_sha256", `String (rendered_projection_sha256 d.rendered d.emitted_memory_ids)
    ]
;;

let decode_emitted_ids ~allow_legacy ~rendered fields =
  let rec collect acc = function
    | [] -> Some (List.rev acc)
    | `String id :: rest when Types.is_ordinary_memory_id id -> collect (id :: acc) rest
    | _ :: _ -> None
  in
  match List.assoc_opt "emitted_memory_ids" fields, List.assoc_opt "rendered_projection_sha256" fields with
  | Some (`List ids), Some (`String expected_sha256) ->
    (match collect [] ids with
     | Some ids when String.equal expected_sha256 (rendered_projection_sha256 rendered ids) -> Some ids
     | Some _ | None -> None)
  (* Metadata readers can still read the older cache. Rendering recompiles it
     to obtain the exact emitted IDs without changing the prompt format. *)
  | None, None when allow_legacy -> Some []
  | _ -> None
;;

let of_json ~allow_legacy = function
  | `Assoc fields ->
    (match
       ( List.assoc_opt "format_version" fields
       , List.assoc_opt "keeper_id" fields
       , List.assoc_opt "revision" fields
       , List.assoc_opt "digest_sha256" fields
       , List.assoc_opt "fact_count" fields
       , List.assoc_opt "derived_count" fields
       , List.assoc_opt "rendered" fields )
     with
     | ( Some (`Int version)
       , Some (`String keeper_id)
       , Some (`Int revision)
       , Some (`String digest_sha256)
       , Some (`Int fact_count)
       , Some (`Int derived_count)
       , Some (`String rendered) ) when version = format_version ->
       Option.map
         (fun emitted_memory_ids ->
            { keeper_id
            ; revision
            ; digest_sha256
            ; fact_count
            ; derived_count
            ; rendered
            ; emitted_memory_ids
            })
         (decode_emitted_ids ~allow_legacy ~rendered fields)
     | _ -> None)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None
;;

let load_cached_sync ?(allow_legacy = false) path =
  match Fs_compat.load_regular_file_opt path with
  | Ok (Some bytes) ->
    (match Yojson.Safe.from_string bytes with
     | exception Yojson.Json_error _ -> None
     | json -> of_json ~allow_legacy json)
  | Ok None | Error _ -> None
;;

let save_cached_sync path (d : digest) =
  match Fs_compat.mkdir_p (Filename.dirname path) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Keeper.warn "keeper_memory_digest mkdir failed path=%s: %s"
      path (Printexc.to_string exn)
  | () ->
    let bytes = Yojson.Safe.to_string (to_json d) ^ "\n" in
    (match Fs_compat.save_file_atomic_strict path bytes with
     | Ok () -> ()
     | Error msg ->
       Log.Keeper.warn "keeper_memory_digest save failed path=%s: %s" path msg)
;;

let emitted_prefix ids canonical =
  let rec take acc ids canonical =
    match ids, canonical with
    | [], _ -> Some (List.rev acc)
    | id :: ids, ((expected, _) as row) :: rest when String.equal id expected ->
      take (row :: acc) ids rest
    | _ :: _, _ -> None
  in
  take [] ids canonical
;;

let load_or_compile_with_emitted_facts ~keepers_dir ~keeper_id ~revision ~facts =
  let max_bytes = default_max_rendered_bytes in
  let path = path_for_keepers_dir ~keepers_dir ~keeper_id in
  let canonical = canonical_facts facts in
  let expected_sha = content_sha256 ~max_bytes ~keeper_id ~revision canonical in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let recompile () =
      let fresh, emitted =
        compile_canonical ~max_bytes ~keeper_id ~revision ~digest_sha256:expected_sha canonical
      in
      save_cached_sync path fresh;
      fresh, emitted
    in
    match load_cached_sync path with
    | Some cached
      when String.equal cached.keeper_id keeper_id
           && Int.equal cached.revision revision
           && String.equal cached.digest_sha256 expected_sha ->
      (match emitted_prefix cached.emitted_memory_ids canonical with
       | Some emitted -> cached, emitted
       | None -> recompile ())
    | Some _ | None -> recompile ())
;;

let load_or_compile ~keepers_dir ~keeper_id ~revision ~facts =
  fst (load_or_compile_with_emitted_facts ~keepers_dir ~keeper_id ~revision ~facts)
;;

let render_for_snapshot ~keepers_dir ~keeper_id ~revision ~facts =
  (load_or_compile ~keepers_dir ~keeper_id ~revision ~facts).rendered
;;

type cached_meta =
  { present : bool
  ; revision : int option
  ; digest_sha256 : string option
  ; bytes : int
  ; fact_count : int
  ; derived_count : int
  }

let read_cached_meta ~keepers_dir ~keeper_id =
  let path = path_for_keepers_dir ~keepers_dir ~keeper_id in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match load_cached_sync ~allow_legacy:true path with
    | None ->
      { present = false
      ; revision = None
      ; digest_sha256 = None
      ; bytes = 0
      ; fact_count = 0
      ; derived_count = 0
      }
    | Some cached ->
      { present = true
      ; revision = Some cached.revision
      ; digest_sha256 = Some cached.digest_sha256
      ; bytes = String.length cached.rendered
      ; fact_count = cached.fact_count
      ; derived_count = cached.derived_count
      })
;;
