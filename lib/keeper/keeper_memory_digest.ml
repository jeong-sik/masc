module Types = Keeper_memory_os_types
module Sha256 = Agent_core_sha256

type digest =
  { keeper_id : string
  ; revision : int
  ; digest_sha256 : string
  ; fact_count : int
  ; derived_count : int
  ; inline_memory_ids : string list
  ; rendered : string
  }

type inline =
  { inline_head : string
  ; inline_rows : (string * string) list
  ; inline_foot : string
  }

let inline_text { inline_head; inline_rows; inline_foot } =
  inline_head ^ String.concat "" (List.map snd inline_rows) ^ inline_foot
;;

let suffix = ".memory-digest.json"
let max_rendered_bytes = Env_config.KeeperMemoryOs.digest_max_bytes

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

(* Versions what the cached fields mean, the inputs of the hash included. *)
let format_version = 5

(* A block is filled from the front of this list, so the order decides what a
   turn is told. A group that always came first, such as the derived facts, could fill
   the bound by itself and keep every other fact out for good. Ordered by the
   time a fact was last seen, no group does. *)
let canonical_facts facts =
  facts
  |> List.filter Types.is_ordinary
  |> List.map (fun fact -> Types.memory_id fact, fact)
  |> List.sort (fun (a_id, (a : Types.fact)) (b_id, (b : Types.fact)) ->
    let latest_first = Float.compare b.last_seen a.last_seen in
    if latest_first <> 0 then latest_first else String.compare a_id b_id)
;;

let in_digest_order = canonical_facts

(* The digest's own lines -- the header, the overflow pointer and the empty
   state -- are fragments under config/prompts. One compilation reads each of
   them once, against the variables its line supplies. What a reading holds
   decides the digest's bytes as the facts do, so it enters the hash: a digest
   with other wording, or with another reason in place of a wording, shows
   another hash.

   The revision and the hash are the digest's identity and the count is why
   the overflow pointer exists: wording that leaves one of them out is no
   wording for its line, and the line then carries the value itself. *)
type line_fragments =
  { header : Keeper_memory_os_render.resolved_fragment
  ; more : Keeper_memory_os_render.resolved_fragment
  ; empty : Keeper_memory_os_render.resolved_fragment
  }

(* The values of a line, with their names. A reading is decided against the
   names of the same list its line is later rendered with. *)
let header_values ~revision ~fact_count ~derived_count ~short_hash =
  [ "revision", string_of_int revision
  ; "fact_count", string_of_int fact_count
  ; "derived_count", string_of_int derived_count
  ; "sha256", short_hash
  ]
;;

let overflow_values omitted = [ "omitted", string_of_int omitted ]
let empty_state_key = Prompt_names.keeper_context_memory_os_recall_ordinary_empty
let empty_state_values = []
let names values = List.map fst values

let resolve_line_fragments () =
  { header =
      Keeper_memory_os_render.resolve_fragment
        ~required_variables:[ "revision"; "sha256" ]
        ~variables:
           (names (header_values ~revision:0 ~fact_count:0 ~derived_count:0 ~short_hash:""))
        Prompt_names.keeper_context_memory_os_recall_digest_header
  ; more =
      Keeper_memory_os_render.resolve_fragment
        ~required_variables:[ "omitted" ]
        ~variables:(names (overflow_values 0))
        Prompt_names.keeper_context_memory_os_recall_digest_more
  ; empty =
      Keeper_memory_os_render.resolve_fragment
        ~variables:(names empty_state_values)
        empty_state_key
  }
;;

let content_sha256 ~fragments ~max_bytes ~keeper_id ~revision facts =
  let ctx = Sha256.init () in
  let ctx =
    Sha256.feed_string ctx
      (Printf.sprintf "format=%d\n%s\nrev=%d\nmax=%d\n"
         format_version keeper_id revision max_bytes)
  in
  let ctx =
    List.fold_left
      (fun ctx line ->
         let identity = Keeper_memory_os_render.fragment_identity line in
         Sha256.feed_string ctx
           (Printf.sprintf "line=%d\n%s\n" (String.length identity) identity))
      ctx
      [ fragments.header; fragments.more; fragments.empty ]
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

(* Room for the line that counts the rows left out is kept only when a row is,
   so rows that fit together are all shown. A row that does not fit is passed
   over: stopping at it would let one claim longer than the bound keep every
   row after it out. *)
let rows_that_fit ~max_bytes ~reserve ~header_bytes ~row_bytes rows =
  let after used row = used + 1 + row_bytes row in
  let room =
    if List.fold_left after header_bytes rows <= max_bytes
    then max_bytes
    else max_bytes - reserve
  in
  let (_ : int), shown =
    List.fold_left
      (fun (used, shown) row ->
         let next = after used row in
         if next <= room then next, row :: shown else used, shown)
      (header_bytes, [])
      rows
  in
  List.rev shown, List.length rows - List.length shown
;;

(* What the default overflow pointer and its newline have always been given.
   Keeping it keeps the listed facts the same. *)
let minimum_footer_reserve = 96

let render_bounded_lines ~fragments ~header ~max_bytes facts =
  let overflow_line omitted =
    Keeper_memory_os_render.render_resolved_fragment fragments.more (overflow_values omitted)
  in
  (* A longer wording, or the line a missing fragment leaves, reserves its own
     length. An omitted count has no more digits than the number of facts.
     This rendering only measures: the line may never be sent. *)
  let longest_overflow_line =
    match
      Keeper_memory_os_render.resolved_fragment_line
        fragments.more
        (overflow_values (List.length facts))
    with
    | Ok line | Error line -> line
  in
  let footer_reserve =
    max minimum_footer_reserve (1 + String.length longest_overflow_line)
  in
  let budget = max (String.length header + footer_reserve) max_bytes in
  let text_of (id, (fact : Types.fact)) =
    Printf.sprintf "- [%s memory_id=%s] %s%s"
      (Types.category_to_string fact.category)
      id
      fact.claim
      (provenance_tag fact.basis)
  in
  let shown, omitted =
    List.map (fun row -> row, text_of row) facts
    |> rows_that_fit
         ~max_bytes:budget
         ~reserve:footer_reserve
         ~header_bytes:(String.length header)
         ~row_bytes:(fun (_, text) -> String.length text)
  in
  ( { inline_head = header
    ; inline_rows = List.map (fun ((id, _), text) -> id, "\n" ^ text) shown
    ; inline_foot = (if omitted = 0 then "" else "\n" ^ overflow_line omitted)
    }
  , List.map fst shown )
;;

(* An epoch without facts has no rows to leave out, so the sentence under the
   header is the only line the bound can refuse. A digest that is its header
   alone still reads as an empty epoch: it has neither rows nor an overflow
   pointer. The first rendering only measures. A line that is left out is
   named in the log: the fragment whose wording is too long, or the failure
   line with the reason it would have given the keeper. *)
let render_empty_state ~fragments ~header ~max_bytes ~keeper_id =
  let measured =
    Keeper_memory_os_render.resolved_fragment_line fragments.empty empty_state_values
  in
  let bytes =
    match measured with
    | Ok line | Error line -> String.length header + 1 + String.length line
  in
  if bytes <= max_bytes
  then
    header
    ^ "\n"
    ^ Keeper_memory_os_render.render_resolved_fragment fragments.empty empty_state_values
  else (
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "memory digest left out its empty-state line (%s): %d bytes with the header, bound %d"
      (match measured with
       | Ok (_ : string) -> empty_state_key
       | Error failure_line -> failure_line)
      bytes
      max_bytes;
    header)
;;

let compile_canonical ~fragments ~max_bytes ~keeper_id ~revision ~digest_sha256 sorted =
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
    Keeper_memory_os_render.render_resolved_fragment
      fragments.header
      (header_values ~revision ~fact_count ~derived_count ~short_hash)
  in
  let inline, emitted =
    match sorted with
    | [] ->
      ( { inline_head = render_empty_state ~fragments ~header ~max_bytes ~keeper_id
        ; inline_rows = []
        ; inline_foot = ""
        }
      , [] )
    | facts -> render_bounded_lines ~fragments ~header ~max_bytes facts
  in
  ( { keeper_id
    ; revision
    ; digest_sha256
    ; fact_count
    ; derived_count
    ; inline_memory_ids = List.map fst emitted
    ; rendered = inline_text inline
    }
  , inline
  , emitted )
;;

let compile_bounded_with_emitted_facts ~max_bytes ~keeper_id ~revision ~facts =
  let fragments = resolve_line_fragments () in
  let canonical = canonical_facts facts in
  let digest_sha256 = content_sha256 ~fragments ~max_bytes ~keeper_id ~revision canonical in
  compile_canonical ~fragments ~max_bytes ~keeper_id ~revision ~digest_sha256 canonical
;;

let compile_bounded ~max_bytes ~keeper_id ~revision ~facts =
  let digest, _, _ =
    compile_bounded_with_emitted_facts ~max_bytes ~keeper_id ~revision ~facts
  in
  digest
;;

let compile ~keeper_id ~revision ~facts =
  compile_bounded ~max_bytes:(max_rendered_bytes ()) ~keeper_id ~revision ~facts
;;

let to_json (d : digest) =
  `Assoc
    [ "format_version", `Int format_version
    ; "keeper_id", `String d.keeper_id
    ; "revision", `Int d.revision
    ; "digest_sha256", `String d.digest_sha256
    ; "fact_count", `Int d.fact_count
    ; "derived_count", `Int d.derived_count
    ; "inline_memory_ids", `List (List.map (fun id -> `String id) d.inline_memory_ids)
    ; "rendered", `String d.rendered
    ]
;;

let of_json = function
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
       let make inline_memory_ids =
         { keeper_id; revision; digest_sha256; fact_count; derived_count; rendered; inline_memory_ids }
       in
       (match List.assoc_opt "inline_memory_ids" fields with
        | None -> Some (make [], false)
        | Some (`List values) ->
          let rec decode ids = function
            | [] -> Some (make (List.rev ids), true)
            | `String id :: rest when Types.is_ordinary_memory_id id -> decode (id :: ids) rest
            | _ :: _ -> None
          in
          decode [] values
        | Some _ -> None)
     | _ -> None)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None
;;

let load_cached_sync path =
  match Fs_compat.load_regular_file_opt path with
  | Ok (Some bytes) ->
    (match Yojson.Safe.from_string bytes with
     | exception Yojson.Json_error _ -> None
     | json -> of_json json)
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

let load_or_compile_with_emitted_facts_if_current ~should_cache
      ~keepers_dir ~keeper_id ~revision ~facts =
  let path = path_for_keepers_dir ~keepers_dir ~keeper_id in
  let max_bytes = max_rendered_bytes () in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let digest, inline, emitted =
      compile_bounded_with_emitted_facts ~max_bytes ~keeper_id ~revision ~facts
    in
    (* The epoch hash identifies the source snapshot and the wording of the
       digest's own lines. Inclusion depends on
       which formatted rows fit, so return both observations from that render.
       The rows are this read's facts, so their versions are the ones the
       prompt showed. *)
    if should_cache ()
    then (
      match load_cached_sync path with
      | Some (cached, true) when cached = digest -> ()
      | Some _ | None ->
        if should_cache () then save_cached_sync path digest);
    digest, inline, emitted)
;;

let load_or_compile_with_emitted_facts ~keepers_dir ~keeper_id ~revision ~facts =
  let digest, _, emitted =
    load_or_compile_with_emitted_facts_if_current
      ~should_cache:(fun () -> true)
      ~keepers_dir
      ~keeper_id
      ~revision
      ~facts
  in
  digest, emitted
;;

let load_or_compile ~keepers_dir ~keeper_id ~revision ~facts =
  fst (load_or_compile_with_emitted_facts ~keepers_dir ~keeper_id ~revision ~facts)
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
    match load_cached_sync path with
    | None ->
      { present = false
      ; revision = None
      ; digest_sha256 = None
      ; bytes = 0
      ; fact_count = 0
      ; derived_count = 0
      }
    | Some (cached, _) ->
      { present = true
      ; revision = Some cached.revision
      ; digest_sha256 = Some cached.digest_sha256
      ; bytes = String.length cached.rendered
      ; fact_count = cached.fact_count
      ; derived_count = cached.derived_count
      })
;;
