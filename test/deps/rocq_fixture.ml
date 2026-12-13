let registry = "proofs/demo\tMascDemo\tDemo.v\tdemo_laws\tlib/demo\t2\n"
let digest = "ac33f49c3e0485615f0e363fd57af79a9d491ac24aefe1681846208442afbe14"
let files =
  [ "lib/demo/demo_laws.ml"; "lib/demo/demo_laws.mli"; "proofs/demo/Assumptions.v"
  ; "proofs/demo/Composition.v"; "proofs/demo/Demo.v"; "proofs/demo/Extract.v"
  ; "proofs/proof_inventory.py"; "proofs/verification_report.py"; "proofs/verify.sh" ]
;;

let entry =
  [ "suite", `String "demo"; "namespace", `String "MascDemo"; "proof", `String "proofs/demo/Demo.v"
  ; "extraction", `String "lib/demo/demo_laws"; "listed", `Int 2; "closed", `Int 3 ]
;;

let receipt =
  [ "schema", `String "masc.rocq.verification.v1"; "verified_at", `Int 100
  ; "coqc", `String "Coq 8.20.1"; "ocaml", `String "5.3.0"; "inputs_sha256", `String digest
  ; "suites", `List [`Assoc entry] ]
;;

let report = Yojson.Safe.to_string (`Assoc receipt)

let create ~root =
  let file = Filename.concat root in
  List.iter (fun name -> Unix.mkdir (file name) 0o700)
    ["proofs"; "proofs/demo"; "lib"; "lib/demo"];
  List.iter (fun name -> Fs_compat.save_file (file name) name) files
;;
