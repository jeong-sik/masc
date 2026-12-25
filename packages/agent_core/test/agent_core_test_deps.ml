(** Test-only dependency bundle for the imported agent core suites. *)

(** One case that passes when [rule ()] is true. *)
let holds name rule =
  Alcotest.test_case name `Quick (fun () -> Alcotest.(check bool) name true (rule ()))
;;

(** Set [name] while [f] runs, then put back what it held. *)
let with_env name value f =
  let original = Sys.getenv_opt name in
  let restore () =
    match original with
    | None -> Unix.unsetenv name
    | Some value -> Unix.putenv name value
  in
  Fun.protect ~finally:restore (fun () ->
    Unix.putenv name value;
    f ())
;;

let admit_catalogs ~models =
  match Llm_provider.Catalog_snapshot.of_model_catalog models with
  | Ok snapshot -> snapshot
  | Error error -> failwith (Llm_provider.Catalog_snapshot.error_to_string error)
