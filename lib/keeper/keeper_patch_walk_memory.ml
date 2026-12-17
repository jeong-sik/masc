(* See the interface. *)

module Types = Keeper_memory_os_types

type t =
  { text : string
  ; rev : string
  }

let fragment = Keeper_memory_os_render.fragment

type line =
  | Fact of string
  | More of string

let line_text = function
  | Fact claim -> "- " ^ claim
  | More text -> text
;;

(* The bound is measured on the claims as they are, before escaping. The
   overflow line keeps room for itself while a later fact is left: the
   longest it can be is with every fact counted. *)
let lines ~max_bytes ~header claims =
  let values omitted = [ "omitted", string_of_int omitted ] in
  let wording =
    Keeper_memory_os_render.resolve_fragment
      ~required_variables:[ "omitted" ]
      ~variables:(List.map fst (values 0))
      Prompt_names.keeper_patch_walk_memory_more
  in
  (* Only measured: this line may never be sent, so nothing is logged. *)
  let longest =
    match
      Keeper_memory_os_render.resolved_fragment_line wording (values (List.length claims))
    with
    | Ok line | Error line -> line
  in
  let reserve = 1 + String.length longest in
  let rec loop acc used = function
    | [] -> List.rev acc
    | claim :: rest ->
      let next = used + 1 + String.length (line_text (Fact claim)) in
      let needed = if rest = [] then 0 else reserve in
      if next + needed <= max_bytes
      then loop (Fact claim :: acc) next rest
      else
        List.rev
          (More
             (Keeper_memory_os_render.render_resolved_fragment
                wording
                (values (1 + List.length rest)))
           :: acc)
  in
  loop [] (String.length header) claims
;;

let escaped = function
  | Fact claim -> "- " ^ String_util.escape_xml claim
  | More text -> text
;;

let render ~facts =
  let claims =
    Keeper_memory_digest.in_digest_order facts
    |> List.map (fun ((_ : string), (fact : Types.fact)) -> fact.claim)
  in
  let text =
    match claims with
    | [] -> fragment Prompt_names.keeper_patch_walk_memory_empty []
    | _ :: _ ->
      let header =
        fragment Prompt_names.keeper_patch_walk_memory_header
          [ "fact_count", string_of_int (List.length claims) ]
      in
      lines ~max_bytes:Keeper_memory_digest.default_max_rendered_bytes ~header claims
      |> List.map escaped
      |> String.concat "\n"
      |> Printf.sprintf "%s\n%s" header
  in
  { text; rev = Agent_core_sha256.(to_hex (digest_string text)) }
;;

(* The snapshot is where the Librarian commits it: the folder the memory
   writers of this workspace are bound to, as a normal turn's digest reads
   it. *)
let read ~(config : Workspace.config) ~keeper =
  let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
  match
    Keeper_memory_os_current.read_classified
      ~keepers_dir:binding.keepers_dir
      ~keeper_id:keeper
  with
  | Keeper_memory_os_current.No_snapshot -> Ok (render ~facts:[])
  | Keeper_memory_os_current.Readable snapshot -> Ok (render ~facts:snapshot.facts)
  | Keeper_memory_os_current.Undecodable { rejection } ->
    Error ("the memory snapshot does not decode: " ^ rejection)
  | Keeper_memory_os_current.Io_unreadable { detail } ->
    Error ("the memory snapshot is unreadable: " ^ detail)
;;
