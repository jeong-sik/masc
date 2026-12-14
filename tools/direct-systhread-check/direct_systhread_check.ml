(* Refuses a direct Eio_unix.run_in_systhread, or a use of the Eio_unix thread
   pool, in code under ROOT.

   [Eio_unix.run_in_systhread], and the thread pool under [Eio_unix.Private]
   that it calls, start the thread on the domain that calls them. On the
   server's main domain that thread holds the domain lock while it runs
   OCaml, and HTTP accept and every request handler wait for it
   (docs/rfc/RFC-main-domain-scheduler-latency.md, section 7.7). Server code
   starts its threads on the host domain through [Systhread_host.run].

   A module expression that names [Eio_unix], [Eio_unix.Private] or the pool
   is refused too: after an open, an include, an alias or a functor argument
   of one of them, the call no longer shows its module path. A path whose
   first name starts with "Eio_unix" counts as [Eio_unix], which covers
   dune's alias module [Eio_unix__] and the wrapped units behind it.

   [Thread.create], and the threads Eio's own backend starts for its file
   calls, are not looked at.

   Usage: direct_systhread_check.exe ROOT [--allow PATH]...
   PATH is relative to ROOT, and one that ends in "/" allows a directory. An
   allowed PATH that holds no such call any more is an error, so the list
   shrinks with the code. *)

type finding =
  | Starts_thread of string
  | Names_module of string

type located = { file : string; loc : Location.t; finding : finding }

let is_eio_unix name = String.starts_with ~prefix:"Eio_unix" name

(* [Eio_unix.Private.Thread_pool] by any of its names. *)
let reaches_pool = function
  | first :: rest when is_eio_unix first ->
    String.ends_with ~suffix:"Thread_pool" first || List.mem "Thread_pool" rest
  | _ -> false

let starts_thread path =
  (match path with
   | [ first; "run_in_systhread" ] -> is_eio_unix first
   | _ -> false)
  || reaches_pool path

let names_module path =
  (match path with
   | [ first ] | [ first; "Private" ] -> is_eio_unix first
   | _ -> false)
  || reaches_pool path

let findings_in ~file structure =
  let found = ref [] in
  let note ({ txt; loc } : Longident.t Location.loc) ~refused ~finding =
    let path = Longident.flatten txt in
    if refused path then
      found := { file; loc; finding = finding (String.concat "." path) } :: !found
  in
  let expr iterator (expression : Parsetree.expression) =
    (* Parsetree is the compiler's type with 34 expression cases; only the two
       that name a value or a constructor matter here. *)
    ((match expression.pexp_desc with
      | Pexp_ident ident | Pexp_construct (ident, _) ->
        note ident ~refused:starts_thread ~finding:(fun path -> Starts_thread path)
      | _ -> ())
     [@warning "-fragile-match"]);
    Ast_iterator.default_iterator.expr iterator expression
  in
  let module_expr iterator (module_expr : Parsetree.module_expr) =
    (match module_expr.pmod_desc with
     | Pmod_ident ident ->
       note ident ~refused:names_module ~finding:(fun path -> Names_module path)
     | Pmod_structure _ | Pmod_functor _ | Pmod_apply _ | Pmod_apply_unit _
     | Pmod_constraint _ | Pmod_unpack _ | Pmod_extension _ -> ());
    Ast_iterator.default_iterator.module_expr iterator module_expr
  in
  let iterator = { Ast_iterator.default_iterator with expr; module_expr } in
  iterator.structure iterator structure;
  List.rev !found

(* Paths of the .ml files under [root], relative to it, in sorted order. *)
let rec ml_files ~root relative =
  let directory = if String.equal relative "" then root else Filename.concat root relative in
  Sys.readdir directory
  |> Array.to_list
  |> List.sort String.compare
  |> List.concat_map (fun name ->
    let path = if String.equal relative "" then name else Filename.concat relative name in
    if Sys.is_directory (Filename.concat root path) then ml_files ~root path
    else if Filename.check_suffix name ".ml" then [ path ]
    else [])

(* Every refused path starts with the text "Eio_unix" in the file that names
   it, so a file without that text holds no finding and is not parsed. Few
   files in lib/ have it. *)
let mentions_eio_unix source =
  let needle = "Eio_unix" in
  let length = String.length needle in
  let rec from index =
    match String.index_from_opt source index 'E' with
    | None -> false
    | Some at ->
      (at + length <= String.length source && String.equal (String.sub source at length) needle)
      || from (at + 1)
  in
  from 0

let findings_of_file ~root ~display relative =
  let source = In_channel.with_open_bin (Filename.concat root relative) In_channel.input_all in
  if not (mentions_eio_unix source) then Ok []
  else
    let lexbuf = Lexing.from_string source in
    Location.init lexbuf display;
    match Parse.implementation lexbuf with
    | structure -> Ok (findings_in ~file:display structure)
    | exception exn -> Error exn

let allows allowed relative =
  if String.ends_with ~suffix:"/" allowed then String.starts_with ~prefix:allowed relative
  else String.equal allowed relative

let print_finding { file; loc; finding } =
  let start = loc.loc_start and stop = loc.loc_end in
  Printf.eprintf "File %S, line %d, characters %d-%d:\n" file start.pos_lnum
    (start.pos_cnum - start.pos_bol) (stop.pos_cnum - start.pos_bol);
  match finding with
  | Starts_thread path ->
    Printf.eprintf
      "Error: %s starts its thread on the caller's domain. Call Systhread_host.run, which \
       starts it on the host domain (RFC-main-domain-scheduler-latency, section 7.7).\n"
      path
  | Names_module path ->
    Printf.eprintf
      "Error: this names %s, after which Eio_unix.run_in_systhread can be called without its \
       module path. Name the submodule it uses instead.\n"
      path

let () =
  let root = ref None and allowed = ref [] in
  Arg.parse
    [ "--allow", Arg.String (fun path -> allowed := path :: !allowed), "PATH allow PATH" ]
    (fun anonymous -> root := Some anonymous)
    "direct_systhread_check.exe ROOT [--allow PATH]...";
  match !root with
  | None ->
    prerr_endline "direct_systhread_check: ROOT is required";
    exit 2
  | Some root ->
    let allowed = List.rev !allowed in
    let label = Filename.basename root in
    let outcomes =
      List.map
        (fun relative ->
          let display = Filename.concat label relative in
          relative, findings_of_file ~root ~display relative)
        (ml_files ~root "")
    in
    let unparsed =
      List.filter_map
        (fun (_, outcome) -> match outcome with Ok _ -> None | Error exn -> Some exn)
        outcomes
    in
    let found =
      List.concat_map
        (fun (relative, outcome) ->
          match outcome with
          | Ok findings -> List.map (fun finding -> relative, finding) findings
          | Error _ -> [])
        outcomes
    in
    let refused =
      List.filter_map
        (fun (relative, finding) ->
          if List.exists (fun allowed -> allows allowed relative) allowed then None
          else Some finding)
        found
    in
    let stale =
      List.filter
        (fun allowed -> not (List.exists (fun (relative, _) -> allows allowed relative) found))
        allowed
    in
    List.iter (Location.report_exception Format.err_formatter) unparsed;
    List.iter print_finding refused;
    List.iter
      (fun allowed ->
        Printf.eprintf
          "Error: --allow %s holds no direct system-thread call any more; drop it from the rule.\n"
          allowed)
      stale;
    if not (List.is_empty unparsed && List.is_empty refused && List.is_empty stale) then exit 1
