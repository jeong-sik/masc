(** [keeper_code_query] without a [question], on the sandbox image a Keeper
    gets: the scripts, rg and Ctags are the image's own. *)

open Masc
module Lookup = Keeper_sandbox_code_lookup
module Read = Keeper_sandbox_tree_read

let rec ensure_dir path =
  if not (Sys.file_exists path)
  then (
    ensure_dir (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let write path text =
  ensure_dir (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel text)
;;

let meta name : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
  with
  | Error detail -> Alcotest.fail detail
  | Ok meta ->
    { meta with
      sandbox_profile = Keeper_types_profile_sandbox.Docker
    ; sandbox_image = Some "base"
    }
;;

(* A checkout that is no project any language server would open. Its own
   Ctags options turn OCaml off. *)
let with_checkout f =
  Eio_main.run
  @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Process_eio.init
    ~cwd_default:Eio.Path.(fs / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  let base = Filename.temp_dir "keeper-code-lookup-" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base;
      Process_eio.reset_for_testing ();
      Fs_compat.clear_fs ())
    (fun () ->
       ensure_dir (Filename.concat base Common.masc_dirname);
       let config = Workspace.default_config base in
       Masc_test_deps.write_sandbox_image_catalog
         ~base_path:base
         [ "base", Masc_test_deps.live_sandbox_image_tag ];
       let meta = meta "looker" in
       Keeper_registry.For_testing.clear ();
       ignore (Keeper_registry.For_testing.register ~base_path:base meta.name meta);
       let tree = Keeper_sandbox.host_root_abs_of_meta ~config meta in
       let file name = Filename.concat tree ("repos/demo/" ^ name) in
       write (file ".ctags.d/off.ctags") "--languages=-OCaml\n";
       write (file "lib/a.mli") "val alpha : int ->\n  string\n(** Turns a number into text. *)\n";
       write (file "lib/a.ml") "let alpha n =\n  string_of_int n\n\nlet beta = alpha 1\n";
       write (file "test/test_a.ml") "let () = print_string (A.alpha 3)\n";
       write (file "-dash.ml") "let gamma = \"--version\"\n";
       write (file "notes.unknown") "alpha\n";
       write
         (file "web/shape.ts")
         "/** A closed figure. */\nexport type Shape = { sides: number }\n\nexport type Pair<T> = [T, T]\n";
       write
         (file "web/draw.ts")
         "import { type Shape } from './shape'\nimport {\n  type Pair\n} from './shape'\n\nexport function draw(shape: Shape): Pair<Shape> {\n  return [shape, shape]\n}\n";
       (* A place the sandbox has and this host's tree does not hold. *)
       Unix.symlink "/etc" (Filename.concat tree "away");
       f ~config ~meta)
;;

let ask ~config ~meta fields =
  match
    Keeper_tool_code_query.handle
      ~turn_sandbox_factory:None
      ~config
      ~meta
      ~authorize:(fun ~input:_ ~call_summary:_ _ -> Alcotest.fail "a lookup asked the Gate")
      ~name:"keeper_code_query"
      ~args:(`Assoc (List.map (fun (key, value) -> key, `String value) fields))
  with
  | Some execution -> execution
  | None -> Alcotest.fail "keeper_code_query must be dispatched here"
;;

let answered (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Completed () -> execution.raw_output
  | Tool_result.Failed _ | Tool_result.Deferred () ->
    Alcotest.failf "not answered: %s" execution.raw_output
;;

let refused_as class_ (execution : Keeper_tool_execution.t) =
  Alcotest.(check bool)
    ("refused as expected: " ^ execution.raw_output)
    true
    (execution.disposition = Tool_result.Failed class_)
;;

let in_order text parts =
  let place part =
    match String_util.find_substring text part with
    | Some at -> at
    | None -> Alcotest.failf "%S is not in the answer:\n%s" part text
  in
  let places = List.map place parts in
  Alcotest.(check (list int)) ("in this order:\n" ^ text) (List.sort Int.compare places) places
;;

let test_a_name () =
  with_checkout
  @@ fun ~config ~meta ->
  let ask fields = answered (ask ~config ~meta (("cwd", "repos/demo") :: fields)) in
  in_order
    (ask [ "symbol", "alpha" ])
    [ "repos/demo/lib/a.mli:1 val alpha : int -> string"
    ; "Turns a number into text."
    ; "repos/demo/lib/a.ml:1 let alpha n ="
    ; "repos/demo/lib/a.ml: 4"
    ; "repos/demo/notes.unknown: 1"
    ; "repos/demo/test/test_a.ml: 1"
    ];
  in_order (ask [ "symbol", "alpha"; "path", "lib/a.ml" ]) [ "repos/demo/lib/a.ml:1 let alpha n =" ];
  in_order (ask [ "symbol", "gamma" ]) [ "repos/demo/-dash.ml:1 let gamma =" ];
  in_order (ask [ "symbol", "--version" ]) [ "repos/demo/-dash.ml: 1" ];
  in_order (ask [ "symbol", "nowhere_at_all" ]) [ "repos/demo" ]
;;

(* Ctags tags a type where a file imports it, as well as where it is
   defined. *)
let test_an_imported_type () =
  with_checkout
  @@ fun ~config ~meta ->
  let ask fields = answered (ask ~config ~meta (("cwd", "repos/demo") :: fields)) in
  in_order
    (ask [ "symbol", "Shape" ])
    [ "repos/demo/web/shape.ts:2 export type Shape ="
    ; "A closed figure."
    ; "repos/demo/web/draw.ts: 1, 6"
    ];
  in_order
    (ask [ "symbol", "Pair" ])
    [ "repos/demo/web/shape.ts:4 export type Pair<T> ="; "repos/demo/web/draw.ts: 3, 6" ];
  in_order
    (ask [ "symbol", "draw" ])
    [ "repos/demo/web/draw.ts:6 export function draw(shape: Shape): Pair<Shape> {" ]
;;

let test_a_file () =
  with_checkout
  @@ fun ~config ~meta ->
  let ask path = ask ~config ~meta [ "cwd", "repos/demo"; "path", path ] in
  Alcotest.(check (list string))
    "each definition's line"
    [ "repos/demo/lib/a.ml"; "1: let alpha n ="; "4: let beta = alpha 1" ]
    (String.split_on_char '\n' (answered (ask "lib/a.ml")));
  in_order (answered (ask "-dash.ml")) [ "1: let gamma =" ];
  refused_as Tool_result.Workflow_rejection (ask "notes.unknown");
  refused_as Tool_result.Policy_rejection (ask "lib")
;;

let sandbox_run ~config ~meta = Lookup.run_in_sandbox ~turn_sandbox_factory:None ~config ~meta
let read_sec () = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ()

let sandbox_answer = function
  | Ok answer -> answer
  | Error (Read.Refused refusal) ->
    Alcotest.failf "refused with exit %d" (Lookup.exit_of_refusal refusal)
  | Error (Read.Not_running detail | Read.Unreadable detail) -> Alcotest.fail detail
;;

(* Ctags takes names on its stdin, a line each. The rest of a name that
   breaks the line would be a file or an option of its own. *)
let test_a_name_that_breaks_the_line () =
  with_checkout
  @@ fun ~config ~meta ->
  let tree = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let demo name = Filename.concat tree ("repos/demo/" ^ name) in
  let root = Keeper_sandbox.container_root meta.name in
  let run = sandbox_run ~config ~meta in
  let broken = [ "feed\n.ml"; "return\r.ml"; "last.ml\n" ] in
  List.iteri
    (fun index name ->
       write (demo name) "let broken = 1\n";
       let link = Printf.sprintf "plain%d.ml" index in
       Unix.symlink name (demo link);
       List.iter
         (fun path ->
            match
              Lookup.outline
                ~run
                ~timeout_sec:(read_sec ())
                ~root
                ~path:(String.concat "/" [ root; "repos/demo"; path ])
            with
            | Error (Read.Refused Lookup.Name_breaks_line) -> ()
            | answer ->
              ignore (sandbox_answer answer);
              Alcotest.failf "Ctags was given %S" path)
         [ name; link ])
    broken;
  let { Lookup.files; _ } =
    Lookup.tags
      ~run
      ~timeout_sec:(read_sec ())
      ~root
      ~path:(root ^ "/repos/demo")
      ~files:(broken @ [ "lib/a.ml" ])
    |> sandbox_answer
  in
  Alcotest.(check (list string)) "only the plain name" [ "lib/a.ml" ] (List.map fst files);
  (* The lines are told all the same. *)
  in_order (answered (ask ~config ~meta [ "cwd", "repos/demo"; "symbol", "broken" ])) [ "feed" ]
;;

(* [away] leads to /etc, as a folder may come to after the search. *)
let test_a_link_on_the_way () =
  with_checkout
  @@ fun ~config ~meta ->
  let root = Keeper_sandbox.container_root meta.name in
  let window file = { Lookup.file; first = 1; last = 1 } in
  let lines =
    Lookup.windows
      ~run:(sandbox_run ~config ~meta)
      ~timeout_sec:(read_sec ())
      ~root
      ~path:root
      [ window "away/passwd"; window "repos/demo/lib/a.ml" ]
    |> sandbox_answer
  in
  Alcotest.(check (list (list string)))
    "only the file in the tree"
    [ []; [ "let alpha n =" ] ]
    (List.map (List.filter (fun line -> line <> "")) lines)
;;

(* The host refuses this link by its own reading. The sandbox reads it
   again, where the link leads somewhere that exists. *)
let test_a_link_out_of_the_tree () =
  with_checkout
  @@ fun ~config ~meta ->
  refused_as
    Tool_result.Policy_rejection
    (ask ~config ~meta [ "symbol", "root"; "path", "away" ]);
  let root = Keeper_sandbox.container_root meta.name in
  match
    Lookup.search
      ~run:(sandbox_run ~config ~meta)
      ~timeout_sec:(read_sec ())
      ~root
      ~path:(Filename.concat root "away")
      ~name:"root"
  with
  | Error (Read.Refused Lookup.Outside_root) -> ()
  | Ok _ -> Alcotest.fail "a link led the search out of the Keeper's tree"
  | Error (Read.Refused refusal) ->
    Alcotest.failf "refused with exit %d" (Lookup.exit_of_refusal refusal)
  | Error (Read.Not_running detail | Read.Unreadable detail) -> Alcotest.fail detail
;;

let () =
  Alcotest.run
    "keeper_code_lookup_in_image"
    [ ( "image"
      , [ Alcotest.test_case "a name" `Quick test_a_name
        ; Alcotest.test_case "an imported type" `Quick test_an_imported_type
        ; Alcotest.test_case "a file" `Quick test_a_file
        ; Alcotest.test_case "a name that breaks the line" `Quick test_a_name_that_breaks_the_line
        ; Alcotest.test_case "a link on the way" `Quick test_a_link_on_the_way
        ; Alcotest.test_case "a link out of the tree" `Quick test_a_link_out_of_the_tree
        ] )
    ]
;;
